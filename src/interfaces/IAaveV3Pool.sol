// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice The part of the Aave V3 (3.3+) pool the strategy uses.
interface IAaveV3Pool {
    function supply(address asset, uint256 amount, address onBehalfOf, uint16 referralCode) external;

    function withdraw(address asset, uint256 amount, address to) external returns (uint256);

    /// @dev Aave returns a struct with a single uint256 field; the ABI encoding is the same.
    function getConfiguration(address asset) external view returns (uint256);

    function getReserveAToken(address asset) external view returns (address);

    function getVirtualUnderlyingBalance(address asset) external view returns (uint128);
}
