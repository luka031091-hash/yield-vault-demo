// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice A place where the vault's assets earn yield. One strategy serves exactly one vault.
interface IStrategy {
    function asset() external view returns (address);

    function vault() external view returns (address);

    /// @notice Everything the strategy holds for the vault, in units of the asset.
    function totalAssets() external view returns (uint256);

    /// @notice What can be withdrawn right now. Must return 0, not revert, when the protocol is halted.
    function maxWithdraw() external view returns (uint256);

    /// @notice Invests `assets` that the vault has already transferred to the strategy.
    function deposit(uint256 assets) external;

    /// @notice Sends exactly `assets` back to the vault, or reverts.
    function withdraw(uint256 assets) external;
}
