// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import "./libraries/Market.sol";
import "./libraries/Price.sol";
import "./libraries/MarketPoolValueInfo.sol";
import "./libraries/Withdrawal.sol";
import "./libraries/Deposit.sol";
import "./libraries/MarketUtils.sol";

interface IReader {
    function getDeposit(
        address dataStore,
        bytes32 key
    ) external view returns (Deposit.Props memory);

    function getMarkets(
        address dataStore,
        uint256 start,
        uint256 end
    ) external view returns (Market.Props[] memory);

    function getMarket(address dataStore, address key) external view returns (Market.Props memory);

    function getMarketTokenPrice(
        address dataStore,
        Market.Props memory market,
        Price.Props memory indexTokenPrice,
        Price.Props memory longTokenPrice,
        Price.Props memory shortTokenPrice,
        bytes32 pnlFactorType,
        bool maximize
    ) external view returns (int256, MarketPoolValueInfo.Props memory);

    function getWithdrawal(
        address dataStore,
        bytes32 key
    ) external view returns (Withdrawal.Props memory);

    function getDepositAmountOut(
        address dataStore,
        Market.Props memory market,
        MarketUtils.MarketPrices memory prices,
        uint256 longTokenAmount,
        uint256 shortTokenAmount,
        address uiFeeReceiver,
        uint8 swapPricingType,
        bool includeVirtualInventoryImpact
    ) external view returns (uint256);

    function getWithdrawalAmountOut(
        address dataStore,
        Market.Props memory market,
        MarketUtils.MarketPrices memory prices,
        uint256 marketTokenAmount,
        address uiFeeReceiver,
        uint8 swapPricingType
    ) external view returns (uint256, uint256);
}
