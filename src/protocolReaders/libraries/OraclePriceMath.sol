// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, TokenConfig, AUX_RATE_SCALE_EXPONENT, AUX_BALANCE_OFFSET} from "../../ProtectorV2.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

/// @notice Oracle price helpers shared by the position libraries: USD value of one smallest token unit, and the fair
///         Uniswap-style sqrt price of a pair.
/// @dev A USD value is returned as (numerator, scale): one smallest unit is worth numerator / 10 ** scale USD.
library OraclePriceMath {
    /// @notice Fixed-point factors of Uniswap sqrt prices: 2 ** 192 and 2 ** 96.
    uint256 internal constant Q192 = 1 << 192;
    uint256 internal constant Q96 = 1 << 96;
    /// @notice Decimals dropped from an aux price numerator to offset the 1e45 aux rate scale, so later multiplications
    ///         of the numerator stay in range.
    uint256 internal constant AUX_TRIM_EXPONENT = 18;

    /// @notice USD value of one smallest unit of a basket token; ETH-denominated feeds are converted through WETH.
    /// @param prices Basket prices from the Protector, scaled by feed decimals.
    /// @param configs Basket token configs from the Protector.
    /// @param token_index Basket index of the token.
    /// @param protector Protector whose WETH index is used.
    /// @return usd_value_numerator Numerator of the value; zero if the WETH price is missing.
    /// @return usd_value_scale Decimal scale of the value.
    function normalizedPrice(
        uint256[] memory prices,
        TokenConfig[] memory configs,
        uint8 token_index,
        ProtectorV2 protector
    ) internal view returns (uint256 usd_value_numerator, uint256 usd_value_scale) {
        TokenConfig memory token_config = configs[token_index];
        usd_value_numerator = prices[token_index];
        usd_value_scale = uint256(token_config.feed_decimals) + uint256(token_config.token_decimals);
        if (!token_config.is_usd_denominated) {
            uint8 weth_index = protector.WETH_INDEX();
            uint256 weth_price = prices[weth_index];
            if (weth_price == 0) return (0, 0);
            usd_value_numerator *= weth_price;
            usd_value_scale += uint256(configs[weth_index].feed_decimals);
        }
    }

    /// @notice USD value of one smallest unit of an aux token: the aux rate times the main token value.
    /// @dev Reverts on a zero aux rate.
    /// @param prices Basket prices from the Protector, scaled by feed decimals.
    /// @param configs Basket token configs from the Protector.
    /// @param aux_index Aux registry index of the token.
    /// @param protector Protector whose aux rate and main token are used.
    /// @return usd_value_numerator Numerator of the value; zero if the main token price is missing.
    /// @return usd_value_scale Decimal scale of the value.
    function normalizedPriceAux(
        uint256[] memory prices,
        TokenConfig[] memory configs,
        uint8 aux_index,
        ProtectorV2 protector
    ) internal view returns (uint256 usd_value_numerator, uint256 usd_value_scale) {
        uint256 aux_rate = protector.getAuxRate(aux_index);
        require(aux_rate != 0, "OPM: zero aux rate");

        (uint256 main_numerator, uint256 main_scale) =
            normalizedPrice(prices, configs, protector.MAIN_TOKEN_INDEX(), protector);
        if (main_numerator == 0) return (0, 0);

        usd_value_numerator = Math.mulDiv(aux_rate, main_numerator, 10 ** AUX_TRIM_EXPONENT);
        usd_value_scale = main_scale + AUX_RATE_SCALE_EXPONENT - AUX_TRIM_EXPONENT;
    }

    /// @notice Prices one token by the slot convention shared with `fairSqrtPriceX96`: below
    ///         AUX_BALANCE_OFFSET the number is a basket index, at or above it an aux registry index.
    /// @param prices Basket prices from the Protector, scaled by feed decimals.
    /// @param configs Basket token configs from the Protector.
    /// @param slot Price slot of the token.
    /// @param protector Protector whose prices are used.
    /// @return usd_value_numerator Numerator of the value.
    /// @return usd_value_scale Decimal scale of the value.
    function normalizedPriceBySlot(
        uint256[] memory prices,
        TokenConfig[] memory configs,
        uint16 slot,
        ProtectorV2 protector
    ) internal view returns (uint256 usd_value_numerator, uint256 usd_value_scale) {
        return slot >= AUX_BALANCE_OFFSET
            ? normalizedPriceAux(prices, configs, uint8(slot - AUX_BALANCE_OFFSET), protector)
            : normalizedPrice(prices, configs, uint8(slot), protector);
    }

    /// @notice Uniswap-style sqrt price of the pair at oracle prices: sqrt(token1 units per token0 unit) * 2 ** 96.
    /// @dev A slot is uint16 because the aux window starts at AUX_BALANCE_OFFSET and spans the whole aux
    ///      registry, so the largest slot is AUX_BALANCE_OFFSET + MAX_AUX_TOKENS - 1, well past a byte.
    ///      The aux index handed to normalizedPriceAux stays uint8: it is the slot minus the offset.
    ///      For a ratio of 2 ** 64 or more the root is taken at 2 ** 96 and shifted by 48 bits to avoid overflow,
    ///      at the cost of precision. Reverts on a zero price or aux rate, a ratio of 2 ** 128 or
    ///      more, or an overflow while aligning the scales.
    /// @param prices Basket prices from the Protector, scaled by feed decimals.
    /// @param configs Basket token configs from the Protector.
    /// @param slot0 Price slot of token0.
    /// @param slot1 Price slot of token1.
    /// @param protector Protector whose prices are used.
    /// @return sqrt_price_x96 Fair sqrt price, Q64.96.
    function fairSqrtPriceX96(
        uint256[] memory prices,
        TokenConfig[] memory configs,
        uint16 slot0,
        uint16 slot1,
        ProtectorV2 protector
    ) internal view returns (uint160 sqrt_price_x96) {
        (uint256 token0_usd_value_numerator, uint256 token0_usd_value_scale) =
            normalizedPriceBySlot(prices, configs, slot0, protector);
        (uint256 token1_usd_value_numerator, uint256 token1_usd_value_scale) =
            normalizedPriceBySlot(prices, configs, slot1, protector);
        require(token0_usd_value_numerator != 0 && token1_usd_value_numerator != 0, "OPM: zero price");

        uint256 price_numerator;
        uint256 price_denominator;
        if (token1_usd_value_scale >= token0_usd_value_scale) {
            price_numerator =
                token0_usd_value_numerator * (10 ** (token1_usd_value_scale - token0_usd_value_scale));
            price_denominator = token1_usd_value_numerator;
        } else {
            price_numerator = token0_usd_value_numerator;
            price_denominator =
                token1_usd_value_numerator * (10 ** (token0_usd_value_scale - token1_usd_value_scale));
        }

        uint256 price_ratio = price_numerator / price_denominator;
        require(price_ratio < (1 << 128), "OPM: sqrtPriceX96 overflow");
        uint256 sqrt_price_x96_full = price_ratio < (1 << 64)
            ? Math.sqrt(Math.mulDiv(price_numerator, Q192, price_denominator))
            : Math.sqrt(Math.mulDiv(price_numerator, Q96, price_denominator)) << 48;
        sqrt_price_x96 = uint160(sqrt_price_x96_full);
    }
}
