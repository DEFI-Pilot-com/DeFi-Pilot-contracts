// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import "./Price.sol";

/// @notice Struct of GMX V2 `MarketUtils` used by the Reader's amount-out quotes.
library MarketUtils {
    struct MarketPrices {
        Price.Props indexTokenPrice;
        Price.Props longTokenPrice;
        Price.Props shortTokenPrice;
    }
}
