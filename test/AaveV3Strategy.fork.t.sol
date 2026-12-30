// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {AaveV3Strategy} from "../src/AaveV3Strategy.sol";
import {YieldVault} from "../src/YieldVault.sol";
import {IAaveV3Pool} from "../src/interfaces/IAaveV3Pool.sol";
import {IStrategy} from "../src/interfaces/IStrategy.sol";

/// @dev Runs against the real Aave V3 pool on a copy of Ethereum mainnet. Skipped when ETH_RPC_URL is not set.
abstract contract AaveForkTest is Test {
    using SafeERC20 for IERC20;

    IAaveV3Pool constant POOL = IAaveV3Pool(0x87870Bca3F3fD6335C3F4ce8392D69350B4fA4E2);
    uint256 constant ONE = 1e6;

    address alice = makeAddr("alice");
    IERC20 token;
    YieldVault vault;
    AaveV3Strategy strategy;

    function _asset() internal pure virtual returns (address);

    function setUp() public {
        string memory rpc = vm.envOr("ETH_RPC_URL", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpc);
        token = IERC20(_asset());
        vault = new YieldVault(token, "Demo Yield", "dy", address(this));
        strategy = new AaveV3Strategy(address(vault), address(token), POOL);
        vault.setStrategy(strategy, 0);
        vault.grantRole(vault.MANAGER_ROLE(), address(this));
        vault.grantRole(vault.GUARDIAN_ROLE(), address(this));

        deal(address(token), alice, 100_000 * ONE);
        vm.startPrank(alice);
        token.forceApprove(address(vault), type(uint256).max);
        vault.deposit(100_000 * ONE, alice);
        vm.stopPrank();
        vault.allocate(90_000 * ONE);
    }

    function test_Fork_EarnsYieldAndPaysOut() public {
        assertApproxEqAbs(vault.totalAssets(), 100_000 * ONE, 2);
        skip(180 days);
        assertGt(vault.totalAssets(), 100_100 * ONE);

        uint256 amount = vault.maxWithdraw(alice);
        vm.prank(alice);
        vault.withdraw(amount, alice, alice);
        assertEq(token.balanceOf(alice), amount);
        assertGt(amount, 100_100 * ONE);
    }

    function test_Fork_EmergencyExitLeavesNothingBehind() public {
        skip(30 days);
        vault.emergencyExit();
        assertEq(strategy.totalAssets(), 0);
        assertGe(vault.idleAssets(), 100_000 * ONE);
    }

    function test_Fork_PausedAaveBlocksOnlyTheInvestedPart() public {
        uint256 paused = POOL.getConfiguration(address(token)) | (1 << 60);
        vm.mockCall(address(POOL), abi.encodeCall(POOL.getConfiguration, (address(token))), abi.encode(paused));
        assertEq(vault.maxWithdraw(alice), 10_000 * ONE);
        vm.prank(alice);
        vault.withdraw(10_000 * ONE, alice, alice);
    }

    function test_Fork_LowAaveLiquidityLimitsWithdrawals() public {
        vm.mockCall(
            address(POOL),
            abi.encodeCall(POOL.getVirtualUnderlyingBalance, (address(token))),
            abi.encode(uint128(5_000 * ONE))
        );
        assertEq(vault.maxWithdraw(alice), 15_000 * ONE);
    }

    /// @dev Anyone can leave dust in the strategy. While Aave is paused it cannot be pulled out.
    function test_Fork_DustCannotBlockLeavingPausedAave() public {
        vault.emergencyExit();
        deal(address(token), alice, 10);
        vm.startPrank(alice);
        token.forceApprove(address(POOL), 10);
        POOL.supply(address(token), 10, address(strategy), 0);
        vm.stopPrank();
        uint256 paused = POOL.getConfiguration(address(token)) | (1 << 60);
        vm.mockCall(address(POOL), abi.encodeCall(POOL.getConfiguration, (address(token))), abi.encode(paused));

        uint256 idle = vault.idleAssets();
        uint256 dust = strategy.totalAssets();
        vm.expectRevert(abi.encodeWithSelector(YieldVault.StrategyNotEmpty.selector, dust));
        vault.setStrategy(IStrategy(address(0)), dust - 1);
        vault.setStrategy(IStrategy(address(0)), dust);
        assertEq(address(vault.strategy()), address(0));
        assertEq(vault.totalAssets(), idle);
    }

    function test_Fork_OnlyVaultControlsStrategy() public {
        vm.startPrank(alice);
        vm.expectRevert(AaveV3Strategy.OnlyVault.selector);
        strategy.withdraw(1);
        vm.expectRevert(AaveV3Strategy.OnlyVault.selector);
        strategy.deposit(1);
        vm.stopPrank();
    }
}

contract AaveUsdcForkTest is AaveForkTest {
    function _asset() internal pure override returns (address) {
        return 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    }
}

/// @dev USDT returns no value from transfer and approve, which breaks naive integrations.
contract AaveUsdtForkTest is AaveForkTest {
    function _asset() internal pure override returns (address) {
        return 0xdAC17F958D2ee523a2206206994597C13D831ec7;
    }
}
