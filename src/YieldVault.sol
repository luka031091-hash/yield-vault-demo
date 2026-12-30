// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {IStrategy} from "./interfaces/IStrategy.sol";

/// @title YieldVault
/// @notice ERC-4626 vault that keeps part of its assets idle and the rest in one replaceable strategy.
/// @dev Demo project, not audited. Withdrawals are never paused: a user can always take what is liquid.
contract YieldVault is ERC4626, AccessControl, Pausable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @notice Moves funds between the vault and the current strategy. Cannot choose the strategy.
    bytes32 public constant MANAGER_ROLE = keccak256("MANAGER_ROLE");
    /// @notice Can stop deposits and pull funds out of the strategy. Cannot resume.
    bytes32 public constant GUARDIAN_ROLE = keccak256("GUARDIAN_ROLE");

    IStrategy public strategy;

    event StrategyChanged(address indexed previous, address indexed current);
    event AssetsLeftBehind(address indexed strategy, uint256 assets);
    event Allocated(uint256 assets);
    event Deallocated(uint256 assets);
    event EmergencyExit(uint256 recovered, uint256 leftInStrategy);
    event EmergencyWithdrawFailed();

    error ZeroAddress();
    error NoStrategy();
    error StrategyMismatch();
    error StrategyNotEmpty(uint256 left);
    error StrategyShortfall(uint256 expected, uint256 received);
    error UnsupportedToken();
    error ZeroShares();

    constructor(IERC20 asset_, string memory name_, string memory symbol_, address admin)
        ERC4626(asset_)
        ERC20(name_, symbol_)
    {
        if (admin == address(0)) revert ZeroAddress();
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
    }

    // ---------------------------------------------------------------- accounting

    function idleAssets() public view returns (uint256) {
        return IERC20(asset()).balanceOf(address(this));
    }

    function totalAssets() public view override returns (uint256) {
        IStrategy s = strategy;
        return idleAssets() + (address(s) == address(0) ? 0 : s.totalAssets());
    }

    /// @notice Assets that can leave the vault right now.
    function availableAssets() public view returns (uint256) {
        IStrategy s = strategy;
        return idleAssets() + (address(s) == address(0) ? 0 : _liquidityOf(s));
    }

    /// @dev A strategy that cannot tell its liquidity counts as illiquid, so idle assets stay withdrawable.
    function _liquidityOf(IStrategy s) private view returns (uint256) {
        try s.maxWithdraw() returns (uint256 liquid) {
            return liquid;
        } catch {
            return 0;
        }
    }

    /// @dev 10^6 virtual shares: inflating the share price costs an attacker far more than a victim could lose.
    function _decimalsOffset() internal pure override returns (uint8) {
        return 6;
    }

    // ---------------------------------------------------------------- limits

    function maxDeposit(address receiver) public view override returns (uint256) {
        return paused() ? 0 : super.maxDeposit(receiver);
    }

    function maxMint(address receiver) public view override returns (uint256) {
        return paused() ? 0 : super.maxMint(receiver);
    }

    function maxWithdraw(address owner) public view override returns (uint256) {
        return Math.min(previewRedeem(balanceOf(owner)), availableAssets());
    }

    function maxRedeem(address owner) public view override returns (uint256) {
        uint256 shares = balanceOf(owner);
        uint256 available = availableAssets();
        return previewRedeem(shares) <= available ? shares : previewDeposit(available);
    }

    // ---------------------------------------------------------------- user flows

    function _deposit(address caller, address receiver, uint256 assets, uint256 shares) internal override nonReentrant {
        // A deposit worth less than one share would be a gift to the other holders.
        if (shares == 0 && assets != 0) revert ZeroShares();
        super._deposit(caller, receiver, assets, shares);
    }

    function _withdraw(address caller, address receiver, address owner, uint256 assets, uint256 shares)
        internal
        override
        nonReentrant
    {
        uint256 idle = idleAssets();
        if (assets > idle) _pullFromStrategy(assets - idle);
        super._withdraw(caller, receiver, owner, assets, shares);
    }

    /// @dev Shares are priced before the transfer, so a token that takes a fee would mint unbacked shares.
    function _transferIn(address from, uint256 assets) internal override {
        uint256 before = idleAssets();
        super._transferIn(from, assets);
        if (idleAssets() - before != assets) revert UnsupportedToken();
    }

    // ---------------------------------------------------------------- strategy

    /// @notice Replaces the strategy and pulls everything liquid out of the old one.
    /// @param maxLeft How much the admin agrees to leave behind, normally 0. Anyone can send dust to the strategy, and
    ///        while the protocol is halted that dust cannot be withdrawn, so an exact zero could block the exit.
    /// @dev The strategy holds user funds, so in production the admin should be a timelock behind a multisig.
    function setStrategy(IStrategy next, uint256 maxLeft) external onlyRole(DEFAULT_ADMIN_ROLE) nonReentrant {
        if (address(next) != address(0) && (next.asset() != asset() || next.vault() != address(this))) {
            revert StrategyMismatch();
        }
        IStrategy previous = strategy;
        if (address(previous) != address(0)) {
            _pullFromStrategy(_liquidityOf(previous));
            uint256 left = previous.totalAssets();
            if (left > maxLeft) revert StrategyNotEmpty(left);
            if (left != 0) emit AssetsLeftBehind(address(previous), left);
        }
        strategy = next;
        emit StrategyChanged(address(previous), address(next));
    }

    function allocate(uint256 assets) external onlyRole(MANAGER_ROLE) whenNotPaused nonReentrant {
        IStrategy s = strategy;
        if (address(s) == address(0)) revert NoStrategy();
        emit Allocated(assets);
        IERC20(asset()).safeTransfer(address(s), assets);
        s.deposit(assets);
    }

    function deallocate(uint256 assets) external onlyRole(MANAGER_ROLE) nonReentrant {
        if (address(strategy) == address(0)) revert NoStrategy();
        _pullFromStrategy(assets);
    }

    function _pullFromStrategy(uint256 assets) private {
        if (assets == 0) return;
        emit Deallocated(assets);
        uint256 before = idleAssets();
        strategy.withdraw(assets);
        uint256 received = idleAssets() - before;
        if (received < assets) revert StrategyShortfall(assets, received);
    }

    // ---------------------------------------------------------------- emergency

    /// @notice Stops deposits and pulls everything liquid out of the strategy.
    /// @dev Can be called again while paused, to collect liquidity that came back later. If the strategy itself
    ///      fails, deposits still stop.
    function emergencyExit() external onlyRole(GUARDIAN_ROLE) nonReentrant {
        if (!paused()) _pause();
        IStrategy s = strategy;
        if (address(s) == address(0)) return;

        uint256 before = idleAssets();
        try s.maxWithdraw() returns (uint256 liquid) {
            if (liquid != 0) {
                try s.withdraw(liquid) {}
                catch {
                    emit EmergencyWithdrawFailed();
                }
            }
        } catch {
            emit EmergencyWithdrawFailed();
        }
        uint256 left;
        try s.totalAssets() returns (uint256 value) {
            left = value;
        } catch {
            left = type(uint256).max;
        }
        emit EmergencyExit(idleAssets() - before, left);
    }

    /// @notice Stops deposits only.
    function pause() external onlyRole(GUARDIAN_ROLE) {
        _pause();
    }

    /// @notice Resuming is a decision for the admin, not for the guardian who raised the alarm.
    function unpause() external onlyRole(DEFAULT_ADMIN_ROLE) {
        _unpause();
    }
}
