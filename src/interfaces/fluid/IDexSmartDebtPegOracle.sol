// SPDX-License-Identifier: BUSL-1.1 AND MIT
pragma solidity 0.8.30;

/// @notice Minimal interface for the Fluid DexSmartDebtPegOracle contract.
interface IDexSmartDebtPegOracle {
    /// @notice Returns the base configuration data of the Fluid Dex oracle.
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

    /// @notice Returns col/debt oracle address and whether the result is inverted.
    function getDexColDebtOracleData() external view returns (address colDebtOracle_, bool colDebtInvert_);

    /// @notice Returns operate-time exchange rate (debt per 1 quote token).
    function getExchangeRateOperate() external view returns (uint256 exchangeRate_);

    /// @notice Returns liquidation-time exchange rate (debt per 1 quote token).
    function getExchangeRateLiquidate() external view returns (uint256 exchangeRate_);

    /// @notice Returns the default exchange rate used for protocol operations.
    function getExchangeRate() external view returns (uint256 exchangeRate_);

    /// @notice Returns smart debt share rates for operate and liquidate modes.
    function dexSmartDebtSharesRates() external view returns (uint256 operate_, uint256 liquidate_);
}
