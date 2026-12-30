// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {YieldVault} from "../src/YieldVault.sol";
import {MockStrategy, MockUSDC} from "./mocks/Mocks.sol";

/// @dev Random users, yield, losses, donations and liquidity shortages. With `fail_on_revert` on, every call here
///      must succeed, so maxWithdraw and maxRedeem are also proven to be honest.
contract Handler is Test {
    MockUSDC public token;
    YieldVault public vault;
    MockStrategy public strategy;
    address[] public actors;

    uint256 public paidIn;
    uint256 public paidOut;
    uint256 public earned;
    uint256 public lost;
    bool public userActionLoweredPrice;

    constructor(MockUSDC token_, YieldVault vault_, MockStrategy strategy_) {
        token = token_;
        vault = vault_;
        strategy = strategy_;
        for (uint256 i; i < 4; i++) {
            address a = makeAddr(vm.toString(i));
            actors.push(a);
            vm.prank(a);
            token.approve(address(vault), type(uint256).max);
        }
    }

    /// @dev No user action may lower the value of a share for the others.
    modifier priceHolds() {
        uint256 assetsBefore = vault.totalAssets() + 1;
        uint256 supplyBefore = vault.totalSupply() + 1e6;
        _;
        if ((vault.totalAssets() + 1) * supplyBefore < assetsBefore * (vault.totalSupply() + 1e6)) {
            userActionLoweredPrice = true;
        }
    }

    function _actor(uint256 seed) internal view returns (address) {
        return actors[seed % actors.length];
    }

    function deposit(uint256 seed, uint256 assets) external priceHolds {
        address a = _actor(seed);
        assets = bound(assets, 0, 1e13);
        if (vault.previewDeposit(assets) == 0) return;
        token.mint(a, assets);
        vm.prank(a);
        vault.deposit(assets, a);
        paidIn += assets;
    }

    function mint(uint256 seed, uint256 shares) external priceHolds {
        address a = _actor(seed);
        shares = bound(shares, 0, vault.previewDeposit(1e13));
        uint256 assets = vault.previewMint(shares);
        token.mint(a, assets);
        vm.prank(a);
        vault.mint(shares, a);
        paidIn += assets;
    }

    function withdraw(uint256 seed, uint256 assets) external priceHolds {
        address a = _actor(seed);
        assets = bound(assets, 0, vault.maxWithdraw(a));
        vm.prank(a);
        vault.withdraw(assets, a, a);
        paidOut += assets;
    }

    function withdrawMax(uint256 seed) external priceHolds {
        address a = _actor(seed);
        uint256 assets = vault.maxWithdraw(a);
        vm.prank(a);
        vault.withdraw(assets, a, a);
        paidOut += assets;
    }

    function redeemMax(uint256 seed) external priceHolds {
        address a = _actor(seed);
        uint256 shares = vault.maxRedeem(a);
        vm.prank(a);
        paidOut += vault.redeem(shares, a, a);
    }

    function allocate(uint256 assets) external priceHolds {
        vault.allocate(bound(assets, 0, vault.idleAssets()));
    }

    function deallocate(uint256 assets) external priceHolds {
        vault.deallocate(bound(assets, 0, strategy.maxWithdraw()));
    }

    function earn(uint256 assets) external {
        assets = bound(assets, 0, 1e12);
        token.mint(address(strategy), assets);
        earned += assets;
    }

    function donate(uint256 assets) external {
        assets = bound(assets, 0, 1e12);
        token.mint(address(vault), assets);
        earned += assets;
    }

    function lose(uint256 assets) external {
        assets = bound(assets, 0, strategy.totalAssets() / 10);
        token.burn(address(strategy), assets);
        lost += assets;
    }

    function limitLiquidity(uint256 limit) external {
        strategy.setLiquidityLimit(limit % 3 == 0 ? type(uint256).max : bound(limit, 0, 1e13));
    }

    function sumOfClaims() external view returns (uint256 assets, uint256 shares) {
        for (uint256 i; i < actors.length; i++) {
            uint256 s = vault.balanceOf(actors[i]);
            shares += s;
            assets += vault.convertToAssets(s);
        }
    }
}

contract YieldVaultInvariantTest is Test {
    YieldVault vault;
    Handler handler;

    function setUp() public {
        MockUSDC token = new MockUSDC();
        vault = new YieldVault(token, "Demo Yield USDC", "dyUSDC", address(this));
        MockStrategy strategy = new MockStrategy(address(vault), address(token));
        vault.setStrategy(strategy, 0);
        handler = new Handler(token, vault, strategy);
        vault.grantRole(vault.MANAGER_ROLE(), address(handler));
        targetContract(address(handler));
    }

    /// @dev Everybody can be paid in full from what the vault owns.
    function invariant_VaultIsSolvent() public view {
        (uint256 claims, uint256 shares) = handler.sumOfClaims();
        assertLe(claims, vault.totalAssets());
        assertEq(shares, vault.totalSupply());
    }

    /// @dev Not a single unit appears or disappears.
    function invariant_MoneyIsConserved() public view {
        assertEq(vault.totalAssets() + handler.paidOut() + handler.lost(), handler.paidIn() + handler.earned());
    }

    function invariant_UsersCannotLowerSharePrice() public view {
        assertFalse(handler.userActionLoweredPrice());
    }
}
