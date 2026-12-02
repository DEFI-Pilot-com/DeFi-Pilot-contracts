// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.30;

import {MarketParams, Market} from "./IMorphoMarket.sol";

/// @notice Minimal Morpho Blue IRM interface — only the view variant is needed for off-chain accounting.
interface IIrm {
    /// @notice Borrow rate per second (scaled by WAD) without modifying any storage.
    function borrowRateView(MarketParams memory marketParams, Market memory market) external view returns (uint256);
}
