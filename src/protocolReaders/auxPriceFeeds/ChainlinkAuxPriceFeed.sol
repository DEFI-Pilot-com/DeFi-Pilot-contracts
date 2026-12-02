// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IAuxPriceFeed} from "../../interfaces/IAuxPriceFeed.sol";
import {IChainlinkAggregator} from "../../interfaces/chainLink/IChainlinkAggregator.sol";

/// @notice IAuxPriceFeed over one Chainlink feed. Reserved for future use: feeds of different types will be wrapped
///         into IAuxPriceFeed so that AUX reads every price source through one interface.
contract ChainlinkAuxPriceFeed is IAuxPriceFeed {
    /// @notice Chainlink feed the price is read from.
    IChainlinkAggregator public immutable FEED;
    /// @notice Decimals of the feed, read once in the constructor.
    uint8 public immutable DECIMALS;

    /// @notice Binds the adapter to a Chainlink feed.
    /// @param feed Chainlink feed.
    constructor(IChainlinkAggregator feed) {
        FEED = feed;
        DECIMALS = feed.decimals();
    }

    /// @notice Returns the latest answer of the feed.
    /// @dev Reverts on a non-positive answer. Staleness is not checked; a caller must check updated_at.
    /// @return price Latest answer, scaled by DECIMALS.
    /// @return decimals DECIMALS.
    /// @return updated_at Timestamp of the latest round update.
    function latestPrice() external view returns (uint256 price, uint8 decimals, uint256 updated_at) {
        (, int256 _answer,, uint256 _updated_at,) = FEED.latestRoundData();
        require(_answer > 0, "CAPF: bad price");
        return (uint256(_answer), DECIMALS, _updated_at);
    }
}
