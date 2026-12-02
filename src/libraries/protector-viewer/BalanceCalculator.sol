// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../../interfaces/IERC20Extended.sol";
import {IProtectorBridge, IBridgeRegistry} from "./ProtectorBridge.sol";
import {TokenAmount} from "./IProtocolViewModule.sol";
import {ExplainedBalanceComponent, TokenPrice, IBalanceCalculator} from "./IBalanceCalculator.sol";

/// @notice Balance accounting for the viewer, one step away from the Protector.
/// @dev Every fact about the Protector — the basket, the feeds, the conversions
///      — comes through ProtectorBridge. Nothing here imports ProtectorV2 or
///      TokenConversionLib any more, and that is the point: when the Protector
///      grows a field, renames one or drops one, the bridge absorbs it and this
///      contract is not redeployed. ERC20 calls stay direct — balanceOf and
///      decimals are the token's ABI, not the Protector's.
contract BalanceCalculator is IBalanceCalculator {
    /// @notice The bridge this calculator reads the Protector through.
    /// @dev The proxy address, so the implementation behind it can change without
    ///      touching this contract.
    IProtectorBridge public immutable BRIDGE;

    /// @notice The bridge for this call: the caller's, or the default one.
    /// @dev Zero means "the current generation" — then the address baked in at
    ///      deployment is used. A client reading a strategy on an older Protector
    ///      passes the bridge built for it, and the calculator is not rebuilt.
    function _b(address bridge) private view returns (IProtectorBridge) {
        // Zero and the router's own address mean the same "read as usual". The
        // second happens when describe has already resolved the bridge and passes
        // it on to a public helper: demanding that the router be registered with
        // itself would be nonsense.
        if (bridge == address(0) || bridge == address(BRIDGE)) return BRIDGE;
        // Only what the maintainer registered may be named. The question goes to
        // the router whose address is baked in here at deployment — answering it
        // is the router's own method, not a forward to an implementation, so the
        // answer cannot be substituted.
        require(
            IBridgeRegistry(address(BRIDGE)).isBridgeRegistered(bridge),
            "Bridge not registered"
        );
        return IProtectorBridge(bridge);
    }

    constructor(address bridge) {
        require(bridge != address(0), "Zero bridge");
        BRIDGE = IProtectorBridge(bridge);
    }

    function getAllowedTokens(
        address _protector,
        address bridge
    ) external view returns (IERC20Extended[] memory) {
        IProtectorBridge.BasketToken[] memory basket = _b(bridge).basketTokens(
            _protector
        );
        uint256 allowed_count;
        for (uint256 i; i < basket.length; i++) {
            if (!basket[i].synthetic) allowed_count++;
        }
        IERC20Extended[] memory result = new IERC20Extended[](allowed_count);
        uint256 idx;
        for (uint256 i; i < basket.length; i++) {
            if (!basket[i].synthetic)
                result[idx++] = IERC20Extended(basket[i].token);
        }
        return result;
    }

    function calculateTokenBalances(
        address protector,
        address bridge
    ) public view returns (ExplainedBalanceComponent[] memory components) {
        IProtectorBridge.BasketToken[] memory basket = _b(bridge).basketTokens(
            protector
        );

        uint256 allowed_count;
        for (uint256 i; i < basket.length; i++) {
            if (!basket[i].synthetic) allowed_count++;
        }

        components = new ExplainedBalanceComponent[](allowed_count);
        uint256 componentIndex;

        for (uint8 i; i < basket.length; i++) {
            if (basket[i].synthetic) continue;

            uint256 balance = IERC20Extended(basket[i].token).balanceOf(
                protector
            );

            components[componentIndex] = ExplainedBalanceComponent(
                basket[i].symbol,
                basket[i].token,
                balance,
                _b(bridge).tokenToUsd(protector, basket[i].token, balance),
                _b(bridge).toMainTokenByIndex(protector, i, balance),
                false
            );
            componentIndex++;
        }
    }

    /// @notice Both lists in one call: the basket first, then the aux tokens,
    ///         then the native coin as a row of its own.
    /// @dev Together they are exactly what the Protector holds on its own address
    ///      and counts in NAV — the basket through TokenConfig, the aux tokens
    ///      through the aux reader, which reports the Protector's own balances,
    ///      and the native balance, which NAV adds to the WETH index.
    function calculateAllBalances(
        address protector,
        address bridge
    ) external view returns (ExplainedBalanceComponent[] memory) {
        ExplainedBalanceComponent[] memory basket = calculateTokenBalances(
            protector,
            bridge
        );
        ExplainedBalanceComponent[] memory extra = _auxBalances(
            protector,
            bridge
        );

        uint256 nativeBalance = protector.balance;

        ExplainedBalanceComponent[]
            memory result = new ExplainedBalanceComponent[](
                basket.length + extra.length + (nativeBalance > 0 ? 1 : 0)
            );
        uint256 idx;
        for (uint256 i; i < basket.length; i++) result[idx++] = basket[i];
        for (uint256 i; i < extra.length; i++) result[idx++] = extra[i];
        if (nativeBalance > 0)
            result[idx++] = _nativeBalance(protector, bridge, nativeBalance);
        return result;
    }

    /// @notice The chain's native coin on the Protector (ETH, BNB, POL…), as a
    ///         separate row named "native" with address(0).
    /// @dev NAV counts it as the wrapped native: `address(this).balance` is added
    ///      to the native index. Without this row the native coin (refunds, unwraps) is
    ///      in NAV but in no row, and the breakdown stops summing up to NAV. It is
    ///      kept apart from the wrapped-native row on purpose: the token and the coin are
    ///      different assets to the client, only the price is shared. Valued at
    ///      the native index, by the same conversion as the basket rows. Listed only
    ///      when non-zero, like the aux rows.
    function _nativeBalance(
        address protector,
        address bridge,
        uint256 balance
    ) private view returns (ExplainedBalanceComponent memory) {
        uint8 wethIndex = _b(bridge).nativeIndex(protector);
        address weth = _b(bridge).basketTokens(protector)[wethIndex].token;
        return
            ExplainedBalanceComponent(
                "native",
                address(0),
                balance,
                _b(bridge).tokenToUsd(protector, weth, balance),
                _b(bridge).toMainTokenByIndex(protector, wethIndex, balance),
                false
            );
    }

    /// @notice Aux registry tokens held on the Protector's own address.
    /// @dev The same set the aux reader reports to the Protector: activated,
    ///      not synthetic, non-zero balance. Valued by the bridge with the
    ///      Protector's own aux rate, so `main_token_value` is the number NAV adds,
    ///      not an estimate through USD. A token whose rate cannot be read right
    ///      now is still listed, with zero values — its balance is a fact even when
    ///      its price is not.
    function _auxBalances(
        address protector,
        address bridge
    ) private view returns (ExplainedBalanceComponent[] memory components) {
        IProtectorBridge.BasketToken[] memory aux = _b(bridge).auxTokens(
            protector
        );
        ExplainedBalanceComponent[]
            memory buffer = new ExplainedBalanceComponent[](aux.length);
        uint256 filled;

        for (uint256 i; i < aux.length; i++) {
            if (aux[i].token == address(0) || aux[i].synthetic) continue;
            uint256 balance = IERC20Extended(aux[i].token).balanceOf(protector);
            if (balance == 0) continue;
            TokenAmount memory valued = _b(bridge).toTokenAmount(
                protector,
                aux[i].token,
                balance
            );
            buffer[filled++] = ExplainedBalanceComponent(
                aux[i].symbol,
                aux[i].token,
                balance,
                valued.usdValue,
                valued.mainTokenValue,
                true
            );
        }

        components = new ExplainedBalanceComponent[](filled);
        for (uint256 i; i < filled; i++) components[i] = buffer[i];
    }

    /// @notice Prices of every token across both lists: basket, then aux, then
    ///         the native coin under address(0), named "native".
    function collectTokenPrices(
        address protector,
        address bridge
    ) external view returns (TokenPrice[] memory prices) {
        IProtectorBridge.BasketToken[] memory basket = _b(bridge).basketTokens(
            protector
        );
        IProtectorBridge.BasketToken[] memory aux = _b(bridge).auxTokens(
            protector
        );

        TokenPrice[] memory buffer = new TokenPrice[](
            basket.length + aux.length + 1
        );
        uint256 filled;

        for (uint8 i; i < basket.length; i++) {
            if (basket[i].token == address(0)) continue;
            // The price comes back with its freshness in one answer. Hardcoding
            // `true` once made a stalled feed indistinguishable from a live one —
            // exactly the silence this flag exists to break.
            (uint256 priceUsd, bool isFresh) = _b(bridge).basketPriceUsd(
                protector,
                i
            );
            buffer[filled++] = TokenPrice(
                basket[i].symbol,
                basket[i].token,
                priceUsd,
                false,
                isFresh
            );
        }

        for (uint256 i; i < aux.length; i++) {
            if (aux[i].token == address(0) || aux[i].synthetic) continue;
            uint256 priceUsd = _auxPriceUsd(protector, aux[i], bridge);
            // An aux price exists only while the registry can price the token, so
            // a price here is a fresh one by construction; no price is reported as
            // zero and not fresh.
            buffer[filled++] = TokenPrice(
                aux[i].symbol,
                aux[i].token,
                priceUsd,
                true,
                priceUsd != 0
            );
        }

        // The native coin: the price of the wrapped native, the very one NAV uses for
        // the native balance. Listed always, like the basket, whether or not
        // the Protector holds any right now — it is a price, not a balance.
        (uint256 ethPrice, bool ethFresh) = _b(bridge).basketPriceUsd(
            protector,
            _b(bridge).nativeIndex(protector)
        );
        buffer[filled++] = TokenPrice(
            "native",
            address(0),
            ethPrice,
            false,
            ethFresh
        );

        prices = new TokenPrice[](filled);
        for (uint256 i; i < filled; i++) prices[i] = buffer[i];
    }

    /// @notice Price of a single token in USD (8 decimals), basket or aux.
    /// @dev The basket first, then the aux registry. The same token cannot be in
    ///      both — the aux reader refuses to activate a basket token — so there
    ///      is no ambiguity.
    ///
    ///      Freshness is not exposed here: for a single token it would duplicate
    ///      the is_fresh field of collectTokenPrices, and two paths to one fact
    ///      will eventually diverge.
    function getTokenPrice(
        address protector,
        IERC20Extended token,
        address bridge
    ) external view returns (uint256) {
        // The native coin is asked for explicitly by address(0) — the address its
        // balance row carries — and is priced as the wrapped native, as in NAV.
        if (address(token) == address(0)) {
            (uint256 ethPrice, ) = _b(bridge).basketPriceUsd(
                protector,
                _b(bridge).nativeIndex(protector)
            );
            return ethPrice;
        }

        // Everything else is scanned over the basket rather than through the
        // bridge's tryResolveIndex: that one is native-aware for any address it
        // cannot match, while here a token must match by its own address.
        IProtectorBridge.BasketToken[] memory basket = _b(bridge).basketTokens(
            protector
        );
        for (uint8 i; i < basket.length; i++) {
            if (basket[i].token != address(token)) continue;
            (uint256 priceUsd, ) = _b(bridge).basketPriceUsd(protector, i);
            return priceUsd;
        }

        IProtectorBridge.BasketToken[] memory aux = _b(bridge).auxTokens(
            protector
        );
        for (uint256 i; i < aux.length; i++) {
            if (aux[i].token != address(token) || aux[i].synthetic) continue;
            return _auxPriceUsd(protector, aux[i], bridge);
        }
        revert("Token not found");
    }

    /// @dev USD price of one whole aux token, 8 decimals: the bridge values
    ///      exactly one unit with the Protector's own rate.
    function _auxPriceUsd(
        address protector,
        IProtectorBridge.BasketToken memory token,
        address bridge
    ) private view returns (uint256) {
        TokenAmount memory one = _b(bridge).toTokenAmount(
            protector,
            token.token,
            10 ** uint256(token.decimals)
        );
        return one.priced ? one.usdValue : 0;
    }
}
