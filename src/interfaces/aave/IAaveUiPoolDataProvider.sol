// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @notice Reserve list straight from Aave.
/// @dev Only the asset addresses are taken; everything else the UI contract
///      returns is display data we already produce ourselves.
interface IAaveUiPoolDataProvider {
    function getReservesList(
        address provider
    ) external view returns (address[] memory);
}
