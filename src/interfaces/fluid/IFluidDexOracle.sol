// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

/// @notice Minimal interface for Fluid Dex oracle queries.
interface IFluidDexOracle {
    /// @notice Returns the base configuration data of the FluidDexOracle.
    function dexOracleData()
        external
        view
        returns (
            address dexPool_,
            bool quoteInToken0_,
            address liquidity_,
            uint256 resultMultiplier_,
            uint256 resultDivisor_
        );

    /// @notice Returns the rates of collateral shares (totalReserves / totalShares).
    function dexSmartColSharesRates() external view returns (uint256 operate_, uint256 liquidate_);

    /// @notice Returns the rates of debt shares (totalShares / totalReserves).
    function dexSmartDebtSharesRates() external view returns (uint256 operate_, uint256 liquidate_);
}
