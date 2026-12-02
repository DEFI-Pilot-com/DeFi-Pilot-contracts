// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

/// @notice Unified price source interface for AUX, reserved for future use: feeds of different types will implement
///         it so that AUX reads every price source through one interface.
interface IAuxPriceFeed {
    /// @notice Returns the latest price.
    /// @return price Latest price, scaled by decimals.
    /// @return decimals Decimals of price.
    /// @return updated_at Timestamp of the price update.
    function latestPrice() external view returns (uint256 price, uint8 decimals, uint256 updated_at);
}
