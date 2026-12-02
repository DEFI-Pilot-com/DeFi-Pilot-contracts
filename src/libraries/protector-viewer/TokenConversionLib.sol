// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, TokenConfig} from "../../ProtectorV2.sol";
import {IERC20Extended} from "../../interfaces/IERC20Extended.sol";
import {IChainlinkAggregator} from "../../interfaces/chainLink/IChainlinkAggregator.sol";

/// @notice Basket prices for the viewer, read the way the Protector reads them.
/// @dev The second price source this library used to carry —
///      MultiTokenPriceReader — is gone from the protocol. Tokens outside the
///      basket are now aux registry tokens, priced by the Protector itself
///      through `getAuxRate`; the bridge asks the Protector for that, so nothing
///      about them lives here.
library TokenConversionLib {
    /// Number of decimals carried by every USD price this library returns.
    uint256 internal constant USD_PRICE_DECIMALS = 8;

    // ---------------------------------------------------------------------
    //  Protector basket
    // ---------------------------------------------------------------------

    function _resolveTokenIndex(
        IERC20Extended _token,
        ProtectorV2 _protector
    ) private view returns (uint8) {
        (bool found, uint8 index) = tryResolveTokenIndex(_token, _protector);
        require(found, "Token not found");
        return index;
    }

    /// @notice Same as `_resolveTokenIndex`, but without reverting.
    /// @dev Absence is a normal answer, not an error: an aux registry token is by
    ///      definition never in the basket (the aux reader refuses to activate
    ///      one that is), so the caller goes on to the aux list.
    function tryResolveTokenIndex(
        IERC20Extended _token,
        ProtectorV2 _protector
    ) internal view returns (bool found, uint8 index) {
        uint8 tokenCount = _protector.TOKEN_COUNT();
        for (uint8 i = 0; i < tokenCount; i++) {
            if (address(_protector.getToken(i).token) == address(_token))
                return (true, i);
        }
        return (false, 0);
    }

    function getTokenPriceInUsd(
        IERC20Extended _token,
        ProtectorV2 _protector
    ) internal view returns (uint256) {
        return
            _getTokenPriceInUsdByIndex(
                _resolveTokenIndex(_token, _protector),
                _protector
            );
    }

    function _getTokenPriceInUsdByIndex(
        uint8 tokenIndex,
        ProtectorV2 _protector
    ) internal view returns (uint256) {
        TokenConfig memory tokenConfig = _protector.getToken(tokenIndex);
        if (tokenConfig.is_synthetic) return 0;

        uint8 wethIndex = _protector.WETH_INDEX();
        TokenConfig memory wethConfig = _protector.getToken(wethIndex);

        uint256 base = _getPriceFromCache(
            tokenIndex,
            tokenConfig.price_feed,
            new uint256[](_protector.TOKEN_COUNT())
        );
        int256 exponent;

        if (!tokenConfig.is_usd_denominated) {
            base *= _getPriceFromCache(
                wethIndex,
                wethConfig.price_feed,
                new uint256[](_protector.TOKEN_COUNT())
            );
            // token/ETH feed x ETH/USD feed: the product carries both FEEDS'
            // decimals. The token's own decimals have nothing to do with a
            // per-whole-token price — using them here (as was done until
            // 2.0.2) was invisible only while the token/ETH feed and the token
            // both had 18 decimals, and inflated the price 10**(feed - token)
            // times otherwise (1e10 for an 8-decimal token on an 18-decimal
            // feed). The Protector's _convertToMainToken subtracts the feed's
            // decimals the same way.
            exponent -= (int256(uint256(wethConfig.feed_decimals)) +
                int256(uint256(tokenConfig.feed_decimals)) -
                int256(USD_PRICE_DECIMALS));
        } else {
            // Normalize USD feeds whose feed_decimals != 8 (e.g. RLUSD/USD, PYUSD/USD and
            // stablecoin "Exchange Rate" feeds report 18 decimals). Without this the result
            // carried the feed's own decimals and was off by 10**(feed_decimals - 8).
            exponent -= (int256(uint256(tokenConfig.feed_decimals)) -
                int256(USD_PRICE_DECIMALS));
        }

        return
            exponent >= 0
                ? (base * (10 ** uint256(exponent))) / 1
                : (base * 1) / (10 ** uint256(-exponent));
    }

    function _getPriceFromCache(
        uint8 _token_index,
        IChainlinkAggregator _price_feed,
        uint256[] memory _price_data_cache
    ) internal view returns (uint256 cached_price) {
        cached_price = _price_data_cache[_token_index];
        if (cached_price == 0) {
            (, int256 price, , , ) = _price_feed.latestRoundData();
            require(price >= 0, "Price cannot be negative");
            cached_price = price == 0 ? 0 : uint256(price);
            _price_data_cache[_token_index] = cached_price;
        } else if (cached_price == type(uint256).max) {
            cached_price = 0;
        }
    }

    function _convertTokenToUsd(
        uint256 _amount,
        IERC20Extended _token,
        ProtectorV2 _protector
    ) internal view returns (uint256) {
        uint256 priceUsd = _getTokenPriceInUsdByIndex(
            _resolveTokenIndex(_token, _protector),
            _protector
        );
        return (priceUsd * _amount) / (10 ** _token.decimals());
    }

    /// @notice Converts a USD value (8 decimals) into main-token units.
    /// @dev Needed for out-of-basket tokens: they have no index, so the regular
    ///      `_convertToMainToken` does not apply — it is built around the index.
    function _usdToMainToken(
        uint256 _usd_value,
        ProtectorV2 _protector
    ) internal view returns (uint256) {
        if (_usd_value == 0) return 0;
        uint8 mainIndex = _protector.MAIN_TOKEN_INDEX();
        TokenConfig memory mainCfg = _protector.getToken(mainIndex);
        uint256 mainPriceUsd = _getTokenPriceInUsdByIndex(
            mainIndex,
            _protector
        );
        if (mainPriceUsd == 0) return 0;
        return
            (_usd_value * (10 ** uint256(mainCfg.token_decimals))) /
            mainPriceUsd;
    }

    /// @notice Is a basket token's own feed still within its heartbeat.
    /// @dev Exists because reporting `true` unconditionally was a lie: the
    ///      Protector enforces heartbeat when it computes balances, but the
    ///      viewer reads latestRoundData without looking at updatedAt at all,
    ///      so a stalled basket feed used to show up as fresh.
    function isBasketPriceFresh(
        ProtectorV2 _protector,
        uint8 _tokenIndex
    ) internal view returns (bool) {
        TokenConfig memory cfg = _protector.getToken(_tokenIndex);
        if (cfg.is_synthetic) return false;
        if (address(cfg.price_feed) == address(0)) return false;
        return
            _isFresh(
                address(cfg.price_feed),
                uint256(cfg.heartbeat_minutes) * 60
            );
    }

    function _isFresh(
        address _feed,
        uint256 _heartbeatSeconds
    ) private view returns (bool) {
        try IChainlinkAggregator(_feed).latestRoundData() returns (
            uint80,
            int256,
            uint256,
            uint256 updatedAt,
            uint80
        ) {
            return block.timestamp < updatedAt + _heartbeatSeconds;
        } catch {
            return false;
        }
    }
}
