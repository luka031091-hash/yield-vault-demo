// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {IAaveV3Pool} from "./interfaces/IAaveV3Pool.sol";
import {IStrategy} from "./interfaces/IStrategy.sol";

/// @title AaveV3Strategy
/// @notice Supplies the vault's asset to Aave V3. No borrowing, no leverage, no reward tokens.
contract AaveV3Strategy is IStrategy {
    using SafeERC20 for IERC20;

    uint256 private constant ACTIVE_BIT = 1 << 56;
    uint256 private constant PAUSED_BIT = 1 << 60;

    address public immutable asset;
    address public immutable vault;
    IAaveV3Pool public immutable pool;
    IERC20 public immutable aToken;

    error OnlyVault();
    error ReserveNotListed();

    modifier onlyVault() {
        if (msg.sender != vault) revert OnlyVault();
        _;
    }

    constructor(address vault_, address asset_, IAaveV3Pool pool_) {
        vault = vault_;
        asset = asset_;
        pool = pool_;
        aToken = IERC20(pool_.getReserveAToken(asset_));
        if (address(aToken) == address(0)) revert ReserveNotListed();
    }

    function totalAssets() public view returns (uint256) {
        return aToken.balanceOf(address(this));
    }

    function maxWithdraw() external view returns (uint256) {
        uint256 config = pool.getConfiguration(asset);
        if (config & ACTIVE_BIT == 0 || config & PAUSED_BIT != 0) return 0;
        // Borrowers may have taken most of the pool: only the unborrowed part can be withdrawn.
        return Math.min(totalAssets(), pool.getVirtualUnderlyingBalance(asset));
    }

    function deposit(uint256 assets) external onlyVault {
        IERC20(asset).forceApprove(address(pool), assets);
        pool.supply(asset, assets, address(this), 0);
    }

    function withdraw(uint256 assets) external onlyVault {
        // `max` tells Aave to close the position, so no rounding dust stays behind.
        uint256 amount = assets == totalAssets() ? type(uint256).max : assets;
        // slither-disable-next-line unused-return
        pool.withdraw(asset, amount, vault);
    }
}
