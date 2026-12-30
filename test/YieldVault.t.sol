// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";

import {YieldVault} from "../src/YieldVault.sol";
import {IStrategy} from "../src/interfaces/IStrategy.sol";
import {FeeToken, HookToken, MockStrategy, MockUSDC} from "./mocks/Mocks.sol";

contract YieldVaultTest is Test {
    uint256 constant USDC = 1e6;

    address admin = makeAddr("admin");
    address manager = makeAddr("manager");
    address guardian = makeAddr("guardian");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    MockUSDC token;
    YieldVault vault;
    MockStrategy strategy;

    function setUp() public {
        token = new MockUSDC();
        vault = _newVault(token);
        strategy = new MockStrategy(address(vault), address(token));
        vm.prank(admin);
        vault.setStrategy(strategy, 0);
    }

    function _newVault(MockUSDC token_) internal returns (YieldVault v) {
        v = new YieldVault(token_, "Demo Yield USDC", "dyUSDC", admin);
        vm.startPrank(admin);
        v.grantRole(v.MANAGER_ROLE(), manager);
        v.grantRole(v.GUARDIAN_ROLE(), guardian);
        vm.stopPrank();
    }

    function _deposit(address who, uint256 assets) internal returns (uint256 shares) {
        token.mint(who, assets);
        vm.startPrank(who);
        token.approve(address(vault), assets);
        shares = vault.deposit(assets, who);
        vm.stopPrank();
    }

    function _allocate(uint256 assets) internal {
        vm.prank(manager);
        vault.allocate(assets);
    }

    // ------------------------------------------------------------ accounting

    function test_YieldIsSplitByShares() public {
        _deposit(alice, 900 * USDC);
        _deposit(bob, 100 * USDC);
        _allocate(1000 * USDC);
        token.mint(address(strategy), 100 * USDC);

        assertApproxEqAbs(vault.maxWithdraw(alice), 990 * USDC, 1);
        assertApproxEqAbs(vault.maxWithdraw(bob), 110 * USDC, 1);
    }

    function test_LateDepositorGetsNoPastYield() public {
        _deposit(alice, 1000 * USDC);
        _allocate(1000 * USDC);
        token.mint(address(strategy), 500 * USDC);
        _deposit(bob, 1000 * USDC);

        assertApproxEqAbs(vault.maxWithdraw(bob), 1000 * USDC, 1);
        assertLe(vault.maxWithdraw(bob), 1000 * USDC);
    }

    function test_LossIsSplitByShares() public {
        _deposit(alice, 900 * USDC);
        _deposit(bob, 100 * USDC);
        _allocate(1000 * USDC);
        token.burn(address(strategy), 500 * USDC);

        assertApproxEqAbs(vault.maxWithdraw(alice), 450 * USDC, 1);
        assertApproxEqAbs(vault.maxWithdraw(bob), 50 * USDC, 1);
    }

    /// @dev The classic attack: the first depositor buys 1 wei and then donates to inflate the share price.
    function testFuzz_InflationAttackLosesMoney(uint256 victimAssets, uint256 donation) public {
        victimAssets = bound(victimAssets, 1 * USDC, 1_000_000 * USDC);
        donation = bound(donation, 1 * USDC, 1_000_000 * USDC);

        _deposit(alice, 1);
        token.mint(address(vault), donation);
        _deposit(bob, victimAssets);

        uint256 attackerLoss = donation + 1 - vault.maxWithdraw(alice);
        uint256 victimLoss = victimAssets - vault.maxWithdraw(bob);
        // The victim can lose one share at most, and that costs the attacker at least 100 000 times more.
        assertLe(victimLoss, donation / 1e6 + 2);
        assertGe(attackerLoss, victimLoss * 100_000);
    }

    function testFuzz_RoundTripNeverProfits(uint256 seed, uint256 assets, uint256 yield_) public {
        seed = bound(seed, 1, 1e15);
        assets = bound(assets, 1, 1e15);
        yield_ = bound(yield_, 0, 1e15);
        _deposit(alice, seed);
        token.mint(address(vault), yield_);

        if (vault.previewDeposit(assets) == 0) return;
        uint256 shares = _deposit(bob, assets);
        vm.prank(bob);
        uint256 back = vault.redeem(shares, bob, bob);
        assertLe(back, assets);
    }

    function testFuzz_PreviewsMatchActions(uint256 seed, uint256 yield_, uint256 amount) public {
        seed = bound(seed, 1 * USDC, 1e15);
        yield_ = bound(yield_, 0, 1e15);
        _deposit(alice, seed);
        _allocate(seed / 2);
        token.mint(address(strategy), yield_);

        amount = bound(amount, 1, vault.maxWithdraw(alice));
        uint256 expectedShares = vault.previewWithdraw(amount);
        vm.prank(alice);
        assertEq(vault.withdraw(amount, alice, alice), expectedShares);
        assertEq(token.balanceOf(alice), amount);

        uint256 expectedMint = vault.previewDeposit(amount);
        if (expectedMint == 0) return;
        assertEq(_deposit(bob, amount), expectedMint);
    }

    function test_FeeOnTransferTokenIsRejected() public {
        FeeToken fee = new FeeToken();
        YieldVault v = _newVault(fee);
        fee.mint(alice, 100 * USDC);
        vm.startPrank(alice);
        fee.approve(address(v), 100 * USDC);
        vm.expectRevert(YieldVault.UnsupportedToken.selector);
        v.deposit(100 * USDC, alice);
        vm.stopPrank();
    }

    // ------------------------------------------------------------ withdrawals

    function test_WithdrawPullsShortfallFromStrategy() public {
        _deposit(alice, 1000 * USDC);
        _allocate(800 * USDC);
        vm.prank(alice);
        vault.withdraw(500 * USDC, alice, alice);

        assertEq(token.balanceOf(alice), 500 * USDC);
        assertEq(vault.idleAssets(), 0);
        assertEq(strategy.totalAssets(), 500 * USDC);
    }

    function test_IlliquidStrategyLimitsWithdrawals() public {
        _deposit(alice, 1000 * USDC);
        _allocate(800 * USDC);
        strategy.setLiquidityLimit(100 * USDC);

        assertEq(vault.maxWithdraw(alice), 300 * USDC);
        vm.expectRevert(
            abi.encodeWithSelector(ERC4626.ERC4626ExceededMaxWithdraw.selector, alice, 300 * USDC + 1, 300 * USDC)
        );
        vm.prank(alice);
        vault.withdraw(300 * USDC + 1, alice, alice);

        uint256 shares = vault.maxRedeem(alice);
        vm.prank(alice);
        assertApproxEqAbs(vault.redeem(shares, alice, alice), 300 * USDC, 1);
    }

    function test_StrategyThatReturnsLessIsCaught() public {
        _deposit(alice, 1000 * USDC);
        _allocate(1000 * USDC);
        strategy.setShortBy(1);
        vm.expectRevert(abi.encodeWithSelector(YieldVault.StrategyShortfall.selector, 10 * USDC, 10 * USDC - 1));
        vm.prank(alice);
        vault.withdraw(10 * USDC, alice, alice);
    }

    function test_ThirdPartyNeedsAllowance() public {
        uint256 shares = _deposit(alice, 1000 * USDC);
        vm.prank(bob);
        vm.expectRevert();
        vault.redeem(shares, bob, alice);

        vm.prank(alice);
        vault.approve(bob, shares);
        vm.prank(bob);
        vault.redeem(shares, bob, alice);
        assertApproxEqAbs(token.balanceOf(bob), 1000 * USDC, 1);
    }

    function test_ReentrancyIsBlocked() public {
        HookToken hook = new HookToken();
        YieldVault v = _newVault(hook);
        hook.mint(alice, 100 * USDC);
        hook.mint(address(hook), 100 * USDC);
        vm.prank(address(hook));
        hook.approve(address(v), type(uint256).max);
        vm.startPrank(alice);
        hook.approve(address(v), type(uint256).max);
        hook.arm(address(v), abi.encodeCall(v.deposit, (50 * USDC, address(hook))));
        v.deposit(100 * USDC, alice);
        vm.stopPrank();

        assertTrue(hook.blocked());
        assertEq(v.balanceOf(address(hook)), 0);
        assertEq(v.totalAssets(), 100 * USDC);
    }

    // ------------------------------------------------------------ strategy changes

    function test_SetStrategyEmptiesTheOldOne() public {
        _deposit(alice, 1000 * USDC);
        _allocate(1000 * USDC);
        MockStrategy next = new MockStrategy(address(vault), address(token));
        vm.prank(admin);
        vault.setStrategy(next, 0);

        assertEq(vault.idleAssets(), 1000 * USDC);
        assertEq(address(vault.strategy()), address(next));
    }

    function test_SetStrategyRefusesToLeaveFundsBehind() public {
        _deposit(alice, 1000 * USDC);
        _allocate(1000 * USDC);
        strategy.setLiquidityLimit(400 * USDC);
        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(YieldVault.StrategyNotEmpty.selector, 600 * USDC));
        vault.setStrategy(IStrategy(address(0)), 0);
    }

    function test_SetStrategyChecksAssetAndVault() public {
        MockStrategy wrongVault = new MockStrategy(address(this), address(token));
        MockStrategy wrongAsset = new MockStrategy(address(vault), address(this));
        vm.startPrank(admin);
        vm.expectRevert(YieldVault.StrategyMismatch.selector);
        vault.setStrategy(wrongVault, 0);
        vm.expectRevert(YieldVault.StrategyMismatch.selector);
        vault.setStrategy(wrongAsset, 0);
        vm.stopPrank();
    }

    // ------------------------------------------------------------ roles and emergency

    function _expectDenied(address who, bytes32 role) internal {
        vm.expectRevert(abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, who, role));
    }

    function test_EachRoleCanOnlyDoItsOwnJob() public {
        bytes32 adminRole = vault.DEFAULT_ADMIN_ROLE();
        bytes32 managerRole = vault.MANAGER_ROLE();
        bytes32 guardianRole = vault.GUARDIAN_ROLE();

        vm.startPrank(guardian);
        _expectDenied(guardian, adminRole);
        vault.setStrategy(IStrategy(address(0)), 0);
        _expectDenied(guardian, adminRole);
        vault.unpause();
        _expectDenied(guardian, managerRole);
        vault.allocate(1);
        vm.stopPrank();

        vm.startPrank(manager);
        _expectDenied(manager, adminRole);
        vault.setStrategy(IStrategy(address(0)), 0);
        _expectDenied(manager, guardianRole);
        vault.emergencyExit();
        _expectDenied(manager, guardianRole);
        vault.pause();
        vm.stopPrank();

        vm.startPrank(alice);
        _expectDenied(alice, managerRole);
        vault.allocate(1);
        _expectDenied(alice, managerRole);
        vault.deallocate(1);
        _expectDenied(alice, guardianRole);
        vault.emergencyExit();
        vm.stopPrank();
    }

    function test_EmergencyExitStopsDepositsButNotWithdrawals() public {
        _deposit(alice, 1000 * USDC);
        _allocate(1000 * USDC);
        vm.prank(guardian);
        vault.emergencyExit();

        assertEq(vault.idleAssets(), 1000 * USDC);
        assertEq(vault.maxDeposit(bob), 0);
        assertEq(vault.maxMint(bob), 0);
        token.mint(bob, 1);
        vm.startPrank(bob);
        token.approve(address(vault), 1);
        vm.expectRevert();
        vault.deposit(1, bob);
        vm.stopPrank();
        vm.prank(manager);
        vm.expectRevert();
        vault.allocate(1);

        uint256 amount = vault.maxWithdraw(alice);
        vm.prank(alice);
        vault.withdraw(amount, alice, alice);
        assertApproxEqAbs(token.balanceOf(alice), 1000 * USDC, 1);

        vm.prank(admin);
        vault.unpause();
        assertGt(vault.maxDeposit(bob), 0);
    }

    function test_EmergencyExitCollectsInSeveralSteps() public {
        _deposit(alice, 1000 * USDC);
        _allocate(1000 * USDC);
        strategy.setLiquidityLimit(300 * USDC);
        vm.startPrank(guardian);
        vault.emergencyExit();
        assertEq(vault.idleAssets(), 300 * USDC);
        strategy.setLiquidityLimit(type(uint256).max);
        vault.emergencyExit();
        vm.stopPrank();
        assertEq(vault.idleAssets(), 1000 * USDC);
    }

    function test_EmergencyExitStillStopsDepositsWhenStrategyFails() public {
        _deposit(alice, 1000 * USDC);
        _allocate(600 * USDC);
        strategy.setBroken(true);
        vm.expectEmit(address(vault));
        emit YieldVault.EmergencyWithdrawFailed();
        vm.prank(guardian);
        vault.emergencyExit();

        assertTrue(vault.paused());
        vm.prank(alice);
        vault.withdraw(400 * USDC, alice, alice);
        assertEq(token.balanceOf(alice), 400 * USDC);
    }

    function test_EmergencyExitPausesEvenWhenStrategyIsDead() public {
        _deposit(alice, 1000 * USDC);
        _allocate(600 * USDC);
        strategy.setHalted(true);
        vm.expectEmit(address(vault));
        emit YieldVault.EmergencyExit(0, type(uint256).max);
        vm.prank(guardian);
        vault.emergencyExit();
        assertTrue(vault.paused());
    }

    /// @dev Known limitation, see README: without a price for the strategy nobody can be paid fairly.
    function test_DeadStrategyBlocksWithdrawals() public {
        _deposit(alice, 1000 * USDC);
        _allocate(600 * USDC);
        strategy.setHalted(true);
        vm.prank(alice);
        vm.expectRevert("halted");
        vault.withdraw(1, alice, alice);
    }

    function test_VaultWorksWithoutStrategy() public {
        vm.prank(admin);
        vault.setStrategy(IStrategy(address(0)), 0);
        _deposit(alice, 1000 * USDC);

        vm.startPrank(manager);
        vm.expectRevert(YieldVault.NoStrategy.selector);
        vault.allocate(1);
        vm.expectRevert(YieldVault.NoStrategy.selector);
        vault.deallocate(1);
        vm.stopPrank();

        vm.prank(guardian);
        vault.emergencyExit();
        assertTrue(vault.paused());
        assertEq(vault.maxWithdraw(alice), 1000 * USDC);
    }

    function test_PauseAloneLeavesFundsInvested() public {
        _deposit(alice, 1000 * USDC);
        _allocate(1000 * USDC);
        vm.prank(guardian);
        vault.pause();
        assertEq(strategy.totalAssets(), 1000 * USDC);
        assertEq(vault.maxDeposit(alice), 0);
        vm.prank(manager);
        vault.deallocate(400 * USDC);
        assertEq(vault.idleAssets(), 400 * USDC);
    }

    function test_ConstructorRejectsZeroAdmin() public {
        vm.expectRevert(YieldVault.ZeroAddress.selector);
        new YieldVault(token, "x", "x", address(0));
    }

    function test_UnknownLiquidityStillPaysFromIdle() public {
        _deposit(alice, 1000 * USDC);
        _allocate(600 * USDC);
        strategy.setLiquidityUnknown(true);

        assertEq(vault.maxWithdraw(alice), 400 * USDC);
        vm.prank(alice);
        vault.withdraw(400 * USDC, alice, alice);
        assertEq(token.balanceOf(alice), 400 * USDC);
    }

    function test_EmptyStrategyCanBeRemovedWhenItsLiquidityIsUnknown() public {
        _deposit(alice, 1000 * USDC);
        strategy.setLiquidityUnknown(true);
        vm.prank(admin);
        vault.setStrategy(IStrategy(address(0)), 0);
        assertEq(address(vault.strategy()), address(0));
    }

    function test_DepositThatBuysNoSharesIsRejected() public {
        token.mint(address(vault), 1_000_000 * USDC);
        token.mint(bob, USDC / 10);
        vm.startPrank(bob);
        token.approve(address(vault), USDC / 10);
        assertEq(vault.previewDeposit(USDC / 10), 0);
        vm.expectRevert(YieldVault.ZeroShares.selector);
        vault.deposit(USDC / 10, bob);
        vm.stopPrank();
    }

    function test_VaultRecoversAfterTotalLoss() public {
        _deposit(alice, 1000 * USDC);
        _allocate(1000 * USDC);
        token.burn(address(strategy), 1000 * USDC);
        assertEq(vault.maxWithdraw(alice), 0);

        _deposit(bob, 1000 * USDC);
        assertApproxEqAbs(vault.maxWithdraw(bob), 1000 * USDC, 1);
        assertEq(vault.maxWithdraw(alice), 0);
    }

    function test_AdminCanLeaveOnlyTheAgreedAmountBehind() public {
        _deposit(alice, 1000 * USDC);
        token.mint(address(strategy), 5);
        strategy.setLiquidityLimit(0);

        vm.startPrank(admin);
        vm.expectRevert(abi.encodeWithSelector(YieldVault.StrategyNotEmpty.selector, 5));
        vault.setStrategy(IStrategy(address(0)), 4);
        vm.expectEmit(address(vault));
        emit YieldVault.AssetsLeftBehind(address(strategy), 5);
        vault.setStrategy(IStrategy(address(0)), 5);
        vm.stopPrank();
        assertEq(vault.totalAssets(), 1000 * USDC);
    }
}
