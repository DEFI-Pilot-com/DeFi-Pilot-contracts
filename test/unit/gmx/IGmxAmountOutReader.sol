// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Market} from "../../../src/interfaces/gmx/libraries/Market.sol";
import {Price} from "../../../src/interfaces/gmx/libraries/Price.sol";

/// @notice GMX Reader views that price a request the way the keeper will execute it (gmx-synthetics
///         contracts/reader/Reader.sol); swapPricingType is ISwapPricingUtils.SwapPricingType.
interface IGmxAmountOutReader {
    struct MarketPrices {
        Price.Props indexTokenPrice;
        Price.Props longTokenPrice;
        Price.Props shortTokenPrice;
    }

    function getDepositAmountOut(
        address dataStore,
        Market.Props memory market,
        MarketPrices memory prices,
        uint256 longTokenAmount,
        uint256 shortTokenAmount,
        address uiFeeReceiver,
        uint8 swapPricingType,
        bool includeVirtualInventoryImpact
    ) external view returns (uint256);

    function getWithdrawalAmountOut(
        address dataStore,
        Market.Props memory market,
        MarketPrices memory prices,
        uint256 marketTokenAmount,
        address uiFeeReceiver,
        uint8 swapPricingType
    ) external view returns (uint256, uint256);
}
