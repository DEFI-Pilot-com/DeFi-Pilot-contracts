// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @notice Minimal Aave V3 AddressesProvider view surface used at deploy-time
///         to resolve the current PoolDataProvider address.
interface IAavePoolAddressesProvider {
    function getPriceOracle() external view returns (address);

    function getPoolDataProvider() external view returns (address);
}
