// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IStrategy} from "../../src/interfaces/IStrategy.sol";

contract MockUSDC is ERC20("Mock USDC", "mUSDC") {
    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function burn(address from, uint256 amount) external {
        _burn(from, amount);
    }
}

/// @dev Takes 1% of every transfer.
contract FeeToken is MockUSDC {
    function _update(address from, address to, uint256 value) internal override {
        super._update(from, to, value);
        if (from != address(0) && to != address(0)) super._update(to, address(0), value / 100);
    }
}

/// @dev Calls the vault back in the middle of a transfer, like an ERC-777 hook would.
contract HookToken is MockUSDC {
    address public target;
    bytes public data;
    bool public blocked;

    function arm(address target_, bytes calldata data_) external {
        target = target_;
        data = data_;
    }

    function _update(address from, address to, uint256 value) internal override {
        super._update(from, to, value);
        if (target != address(0) && from != address(0) && to != address(0)) {
            address t = target;
            target = address(0);
            (bool ok,) = t.call(data);
            blocked = !ok;
        }
    }
}

contract MockStrategy is IStrategy {
    address public immutable asset;
    address public immutable vault;
    uint256 public liquidityLimit = type(uint256).max;
    bool public broken;
    uint256 public shortBy;
    bool public halted;
    bool public liquidityUnknown;

    constructor(address vault_, address asset_) {
        vault = vault_;
        asset = asset_;
    }

    function setLiquidityLimit(uint256 limit) external {
        liquidityLimit = limit;
    }

    function setBroken(bool broken_) external {
        broken = broken_;
    }

    /// @dev Even the view functions revert, as if the protocol was destroyed.
    function setHalted(bool halted_) external {
        halted = halted_;
    }

    function setLiquidityUnknown(bool unknown) external {
        liquidityUnknown = unknown;
    }

    function setShortBy(uint256 amount) external {
        shortBy = amount;
    }

    function totalAssets() public view returns (uint256) {
        require(!halted, "halted");
        return IERC20(asset).balanceOf(address(this));
    }

    function maxWithdraw() external view returns (uint256) {
        require(!liquidityUnknown, "unknown");
        uint256 total = totalAssets();
        return total < liquidityLimit ? total : liquidityLimit;
    }

    function deposit(uint256) external view {
        require(msg.sender == vault, "only vault");
    }

    function withdraw(uint256 assets) external {
        require(msg.sender == vault, "only vault");
        require(!broken, "broken");
        require(assets <= liquidityLimit, "illiquid");
        IERC20(asset).transfer(vault, assets - shortBy);
    }
}

/// @dev Just enough of the Aave pool to construct the strategy.
contract MockPool {
    function getReserveAToken(address) external view returns (address) {
        return address(this);
    }
}
