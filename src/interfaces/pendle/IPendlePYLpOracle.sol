// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.0;

interface IPendlePYLpOracle {
    /// @notice TWAP price of PT expressed in SY units, scaled by 1e18.
    /// @param market Pendle market address.
    /// @param duration TWAP window in seconds.
    function getPtToSyRate(address market, uint32 duration) external view returns (uint256 ptToSyRate);

    /// @notice TWAP price of PT expressed in asset (EIP-5115 underlying) units, scaled by 1e18.
    ///         The rate combines PT/SY and SY.exchangeRate internally, so it already accounts
    ///         for accruing SYs and any decimal difference between PT and the asset —
    ///         `asset_wei = pt_wei * rate / 1e18` yields the amount in asset-wei directly.
    /// @param market Pendle market address.
    /// @param duration TWAP window in seconds.
    function getPtToAssetRate(address market, uint32 duration) external view returns (uint256 ptToAssetRate);

    /// @notice Reports whether the market's observation buffer can serve a TWAP of `duration`.
    /// @param market Pendle market address.
    /// @param duration TWAP window in seconds.
    /// @return increaseCardinalityRequired True while the buffer is too small to ever guarantee the window.
    /// @return cardinalityRequired Buffer size the window needs on this chain.
    /// @return oldestObservationSatisfied True while the buffer already holds an observation at least `duration` old.
    function getOracleState(address market, uint32 duration)
        external
        view
        returns (bool increaseCardinalityRequired, uint16 cardinalityRequired, bool oldestObservationSatisfied);
}
