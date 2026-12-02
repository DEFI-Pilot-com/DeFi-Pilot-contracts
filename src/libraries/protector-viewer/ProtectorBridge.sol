// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, TokenConfig, AUX_RATE_SCALE, AUX_BALANCE_OFFSET} from "../../ProtectorV2.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IProtocolReaderV2} from "../../interfaces/IProtocolReaderV2.sol";
import {IERC20Extended} from "../../interfaces/IERC20Extended.sol";
import {TokenConversionLib} from "./TokenConversionLib.sol";
import {OraclePriceMath} from "../../protocolReaders/libraries/OraclePriceMath.sol";
import {UniswapV2Pool} from "../../protocolReaders/uniswapV2Pool.sol";
import {TokenAmount, RewardAmount, IndexedBalance} from "./IProtocolViewModule.sol";
import {IReaderConfigSource, IReaderImplementation, IBridgeRegistry, IProtectorBridge, ICurveFoldHelper} from "./IProtectorBridge.sol";

contract ProtectorBridgeV1 is IProtectorBridge {
    /// @notice Address of the Curve valuation helper. Zero means valuation is not connected.
    /// @dev An immutable, not a setter: the bridge has neither state nor an admin, and
    ///      introducing them for a single address would be wrong. Swapping the bridge implementation
    ///      is the standard way to change anything in it — that is what the router is
    ///      for, "one deployment and one setter call".
    address public immutable CURVE_FOLD;

    /// @dev Getters `readerAddress` falls back on when a reader has no V3
    ///      factory getter: the reader's position manager, then its `factory()`.
    bytes4 private constant UNISWAP_V3_FACTORY_SELECTOR =
        bytes4(keccak256("UNISWAP_V3_FACTORY()"));
    bytes4 private constant UNISWAP_V3_MANAGER_SELECTOR =
        bytes4(keccak256("UNISWAP_NONFUNGIBLE_POSITION_MANAGER()"));
    bytes4 private constant PANCAKE_V3_FACTORY_SELECTOR =
        bytes4(keccak256("PANCAKE_V3_FACTORY()"));
    bytes4 private constant PANCAKE_V3_MANAGER_SELECTOR =
        bytes4(keccak256("PANCAKE_NONFUNGIBLE_POSITION_MANAGER()"));
    bytes4 private constant FACTORY_SELECTOR = bytes4(keccak256("factory()"));

    constructor(address curveFoldHelper) {
        CURVE_FOLD = curveFoldHelper;
    }

    /// @inheritdoc IProtectorBridge
    function curveFold(
        address protector,
        address registry,
        address pool,
        address lpToken,
        uint256 lpAmount
    ) external view returns (uint256[] memory balances) {
        if (CURVE_FOLD == address(0)) return balances;
        try
            ICurveFoldHelper(CURVE_FOLD).fold(
                protector,
                registry,
                pool,
                lpToken,
                lpAmount
            )
        returns (uint256[] memory folded) {
            return folded;
        } catch {
            // The helper did not answer — empty, which means the viewer computes the composition
            // proportionally, as before this change. The whole snapshot must not fail because of this.
            return balances;
        }
    }

    /// @inheritdoc IProtectorBridge
    /// @dev Rewards a Convex sidechain pool's next checkpoint pulls in, per
    ///      reward index, by ConvexRewardsLibrary's own replay (in the helper).
    ///      Empty when the helper is not connected or does not answer: the
    ///      module then counts what is already in the pool, as the reader
    ///      before 2026-10-23 did.
    function curveConvexIncoming(
        address rewardPool,
        address booster
    ) external view returns (uint256[] memory incoming) {
        if (CURVE_FOLD == address(0) || booster == address(0)) return incoming;
        try
            ICurveFoldHelper(CURVE_FOLD).convexIncoming(rewardPool, booster)
        returns (uint256[] memory amounts) {
            return amounts;
        } catch {
            return incoming;
        }
    }

    /// @notice How an aux registry token is marked in an IndexedBalance.
    /// @dev The basket is at most sixteen tokens, so index 255 can never be a
    ///      basket slot. An aux slot cannot be expressed in a uint8 at all — the
    ///      registry is up to 255 long and sits after the basket — so the entry
    ///      is identified by its `token` address instead, and this value only
    ///      says "look at the address". Keeping the struct as it was means a
    ///      module built before aux support still passes its folded vector
    ///      through untouched.
    uint8 internal constant AUX_TOKEN_INDEX = type(uint8).max;

    /// @notice The other way a chain spells "native".
    /// @dev Curve marks ETH with this sentinel instead of address(0). Both must
    ///      be recognised: calling decimals() or symbol() on it reverts, which
    ///      would take down the whole snapshot over one pool.
    address internal constant NATIVE_SENTINEL =
        0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    function _isNative(address token) private pure returns (bool) {
        return token == address(0) || token == NATIVE_SENTINEL;
    }

    function _normalize(address token) private pure returns (address) {
        return _isNative(token) ? address(0) : token;
    }

    function _p(address protector) private pure returns (ProtectorV2) {
        return ProtectorV2(payable(protector));
    }

    function bridgeInfo()
        external
        pure
        returns (string memory name, string memory version)
    {
        return ("ProtectorBridge", "2.0.4");
    }

    // -----------------------------------------------------------------
    //  Reader topology
    // -----------------------------------------------------------------

    /// @notice Finds the reader hosting `libraryName` and the slot range it owns.
    /// @dev Not finding it is a normal outcome, not an error: this Protector
    ///      simply does not use the protocol. The frontend solves the same
    ///      problem with a hardcoded table (getReaderContractIndex); on-chain the
    ///      reader publishes its own layout as entries shaped
    ///      "212-219 MorphoEarnLibrary", and parsing that survives a reader
    ///      redeployment where a table does not.
    function locateLibrary(
        address protector,
        string calldata libraryName
    ) external view returns (LibraryLocation memory location) {
        // Two passes. The first takes only an entry whose name equals the
        // library name exactly: ProdReader1 publishes both
        // "6-6 MorphoMarketLibrary (flashLoan)" and "29-44 MorphoMarketLibrary",
        // and a substring match took the flash-loan slot first, so the Morpho
        // markets in 29-44 were never looked at. The second pass keeps the old
        // substring rule as a fallback for a reader that decorates the name
        // of the only entry it has.
        location = _locate(protector, libraryName, true);
        if (!location.found) location = _locate(protector, libraryName, false);
    }

    function _locate(
        address protector,
        string calldata libraryName,
        bool exact
    ) private view returns (LibraryLocation memory location) {
        uint8 readerCount = _p(protector).READER_COUNT();
        for (uint8 i = 0; i < readerCount; i++) {
            IProtocolReaderV2 reader;
            try _p(protector).getProtocolReader(i) returns (
                IProtocolReaderV2 _reader
            ) {
                reader = _reader;
            } catch {
                continue;
            }
            if (address(reader) == address(0)) continue;

            try reader.getLibraryInfo() returns (string[] memory info) {
                for (uint256 j = 0; j < info.length; j++) {
                    if (
                        exact
                            ? !_nameEquals(info[j], libraryName)
                            : !_contains(info[j], libraryName)
                    ) continue;
                    (bool ok, uint8 start, uint8 end) = _parseRange(info[j]);
                    if (!ok) continue;
                    return
                        LibraryLocation({
                            found: true,
                            reader: address(reader),
                            readerIndex: i,
                            slotStart: start,
                            slotEnd: end
                        });
                }
            } catch {
                continue;
            }
        }
    }

    /// @notice Slots of the range that are actually active.
    /// @dev Activity lives in reader_data at index 255 as a bitmask — read the
    ///      very same way the Protector reads it.
    function activeSlots(
        address protector,
        LibraryLocation calldata location
    ) external view returns (uint8[] memory slots) {
        bytes memory rawFlags = _p(protector).reader_data(
            IProtocolReaderV2(location.reader),
            type(uint8).max
        );
        if (rawFlags.length == 0) return new uint8[](0);
        uint256 flags = uint256(bytes32(rawFlags));

        uint8[] memory buffer = new uint8[](
            uint256(location.slotEnd) - uint256(location.slotStart) + 1
        );
        uint256 filled;
        for (
            uint16 slot = location.slotStart;
            slot <= location.slotEnd;
            slot++
        ) {
            if ((flags >> slot) & 1 != 0) buffer[filled++] = uint8(slot);
        }

        slots = new uint8[](filled);
        for (uint256 i; i < filled; i++) slots[i] = buffer[i];
    }

    function slotData(
        address protector,
        LibraryLocation calldata location,
        uint8 slot
    ) external view returns (bytes memory) {
        return
            _p(protector).reader_data(IProtocolReaderV2(location.reader), slot);
    }

    /// @notice The contract holding this reader's protocol addresses.
    /// @dev Probed in order: an explicit `readerConfigSource()`, then
    ///      `reader_implementation()`, then the reader itself. A plain reader
    ///      answers neither — and that is the correct answer, its immutables are
    ///      its own. A zero is read as "not configured" and also falls back to the
    ///      reader: an empty address is worse than an imprecise one, because
    ///      calling into it reverts without data.
    function configSource(
        LibraryLocation calldata location
    ) public view returns (address source) {
        source = location.reader;
        try IReaderConfigSource(source).readerConfigSource() returns (
            address named
        ) {
            if (named != address(0)) return named;
        } catch {}
        try IReaderImplementation(source).reader_implementation() returns (
            address impl
        ) {
            if (impl != address(0)) return impl;
        } catch {}
    }

    /// @notice An immutable address off the reader. A zero and a flag, not a revert.
    /// @dev A low-level call on purpose. A wrapper reverts WITHOUT data on an
    ///      unknown selector, and a normal call would drag the whole protocol
    ///      snapshot down with it — precisely what used to turn into a faceless
    ///      "module reverted". The second return value separates "the reader did
    ///      not answer the getter" (a failure) from "it answered zero" (the
    ///      protocol is not present on this chain): from the outside these are
    ///      different answers and must not be conflated.
    function readerAddress(
        address source,
        bytes4 selector
    ) public view returns (address value, bool answered) {
        (value, answered) = _getter(source, selector);
        if (answered) return (value, answered);

        // ProdReader1 keeps no V3 factory getter, only the position manager.
        // The manager knows its factory (`factory()` of the periphery's
        // immutable state, both Uniswap and Pancake), and it is the very
        // factory the modules call getPool on. Asking it keeps every reader —
        // deployed or future — readable without a getter of its own.
        bytes4 managerSelector;
        if (selector == UNISWAP_V3_FACTORY_SELECTOR)
            managerSelector = UNISWAP_V3_MANAGER_SELECTOR;
        else if (selector == PANCAKE_V3_FACTORY_SELECTOR)
            managerSelector = PANCAKE_V3_MANAGER_SELECTOR;
        else return (value, answered);

        (address manager, bool managerAnswered) = _getter(
            source,
            managerSelector
        );
        if (!managerAnswered || manager == address(0)) return (value, answered);
        return _getter(manager, FACTORY_SELECTOR);
    }

    function _getter(
        address source,
        bytes4 selector
    ) private view returns (address value, bool answered) {
        (bool ok, bytes memory data) = source.staticcall(
            abi.encodeWithSelector(selector)
        );
        answered = ok && data.length == 32;
        if (answered) value = abi.decode(data, (address));
    }

    function readerAddressAt(
        LibraryLocation calldata location,
        bytes4 selector
    ) external view returns (address value, bool answered) {
        return readerAddress(configSource(location), selector);
    }

    // -----------------------------------------------------------------
    //  Basket and prices
    // -----------------------------------------------------------------

    function nativeIndex(address protector) external view returns (uint8) {
        return _nativeIndex(protector);
    }

    /// @dev Protectors deployed before the native/WETH split (2026-11-16) have no
    ///      NATIVE_INDEX(): for them the wrapped native IS the WETH index, which
    ///      is exactly what they credit the native balance to. Asking directly
    ///      would revert every price list and native row on every strategy that
    ///      already runs, the moment this bridge becomes the default.
    function _nativeIndex(address protector) private view returns (uint8) {
        (bool ok, bytes memory data) = protector.staticcall(
            abi.encodeWithSelector(bytes4(keccak256("NATIVE_INDEX()")))
        );
        if (ok && data.length == 32) return abi.decode(data, (uint8));
        return _p(protector).WETH_INDEX();
    }

    function wethIndex(address protector) external view returns (uint8) {
        return _p(protector).WETH_INDEX();
    }

    function tokenCount(address protector) external view returns (uint8) {
        return _p(protector).TOKEN_COUNT();
    }

    /// @notice The whole basket in one call, index-aligned.
    /// @dev Index-aligned on purpose: the reader addresses its folded balances by
    ///      basket index, so dropping the synthetic slots here would silently
    ///      shift every index that follows them.
    function basketTokens(
        address protector
    ) external view returns (BasketToken[] memory tokens) {
        ProtectorV2 p = _p(protector);
        uint8 count = p.TOKEN_COUNT();
        tokens = new BasketToken[](count);
        for (uint8 i; i < count; i++) {
            TokenConfig memory config = p.getToken(i);
            tokens[i].token = address(config.token);
            tokens[i].synthetic = config.is_synthetic;
            if (address(config.token) == address(0)) continue;
            tokens[i].decimals = config.token_decimals;
            tokens[i].symbol = _safeSymbol(address(config.token));
        }
    }

    /// @notice A token's symbol, or an empty string — never a revert.
    /// @dev A synthetic slot is a price with no token behind it: is_synthetic
    ///      means "no balanceOf, only a Chainlink feed", and its address may
    ///      carry no code at all. A high-level `symbol()` on such an address
    ///      fails the compiler's extcodesize check and reverts WITHOUT data,
    ///      which took down every basket-based call at once — the whole balance
    ///      breakdown and all prices — while the snapshot, which does not read
    ///      the basket, kept working. Seen live on Arbitrum: protector
    ///      0xb6a3a3958598a828EE7e3D183831EB1A57B49617, slot 6, token
    ///      0x47904963fc8b2340414262125aF798B9655E58Cd, no code, feed
    ///      0x6ce185860a4963106506C203335A2910413708e9.
    ///
    ///      The slot itself is kept: the reader addresses its folded balances by
    ///      basket index, so a synthetic must not shift the ones after it. Only
    ///      the name is missing, and an empty name is a true answer — there is
    ///      no contract to ask. bytes32 symbols (the MKR generation) are decoded
    ///      too, since the same low-level path has to handle them anyway.
    function _safeSymbol(address token) private view returns (string memory) {
        if (token.code.length == 0) return "";
        (bool ok, bytes memory data) = token.staticcall(
            abi.encodeWithSelector(IERC20Extended.symbol.selector)
        );
        if (!ok || data.length == 0) return "";
        if (data.length == 32) {
            bytes32 raw = abi.decode(data, (bytes32));
            uint256 length;
            while (length < 32 && raw[length] != 0) length++;
            bytes memory trimmed = new bytes(length);
            for (uint256 i; i < length; i++) trimmed[i] = raw[i];
            return string(trimmed);
        }
        return abi.decode(data, (string));
    }

    /// @notice Basket price with its freshness, both in one call.
    /// @dev Together rather than apart: a price and the answer to "is it stale"
    ///      that arrive from two different calls can describe two different
    ///      blocks, and the viewer shows them side by side as one fact.
    function basketPriceUsd(
        address protector,
        uint8 index
    ) external view returns (uint256 priceUsd8, bool fresh) {
        ProtectorV2 p = _p(protector);
        // Synthetic slots carry no price — the helper returns 0 on its own.
        priceUsd8 = TokenConversionLib._getTokenPriceInUsdByIndex(index, p);
        fresh = TokenConversionLib.isBasketPriceFresh(p, index);
    }

    /// @notice The aux registry as this Protector sees it, index-aligned.
    /// @dev Index-aligned for the same reason the basket is: the index IS the
    ///      aux index the Protector prices by. A slot this Protector has not
    ///      activated comes back with `token == address(0)`. A synthetic aux
    ///      token (a price with no contract, such as a GMX index token) keeps
    ///      its address and is flagged; it has no symbol or decimals to read.
    function auxTokens(
        address protector
    ) external view returns (BasketToken[] memory tokens) {
        ProtectorV2 p = _p(protector);
        IERC20Extended[] memory all = p.getAuxTokensInfo(true);
        IERC20Extended[] memory held = p.getAuxTokensInfo(false);
        tokens = new BasketToken[](all.length);
        for (uint256 i; i < all.length; i++) {
            address token = address(all[i]);
            if (token == address(0)) continue;
            tokens[i].token = token;
            tokens[i].synthetic = address(held[i]) == address(0);
            if (tokens[i].synthetic) continue;
            tokens[i].symbol = _safeSymbol(token);
            try IERC20Extended(token).decimals() returns (uint8 d) {
                tokens[i].decimals = d;
            } catch {}
        }
    }

    /// @inheritdoc IProtectorBridge
    function auxRate(
        address protector,
        address token
    ) external view returns (AuxRate memory r) {
        ProtectorV2 p = _p(protector);
        r.mainToken = address(p.getToken(p.MAIN_TOKEN_INDEX()).token);
        r.scale = AUX_RATE_SCALE;
        (r.found, r.auxIndex) = _auxIndex(p.getAuxTokensInfo(true), token);
        if (!r.found) return r;
        (r.rate, r.ok) = _auxRateOf(p, r.auxIndex);
    }

    function _auxIndex(
        IERC20Extended[] memory aux,
        address token
    ) private pure returns (bool, uint8) {
        if (token == address(0)) return (false, 0);
        for (uint256 i; i < aux.length; i++) {
            if (address(aux[i]) == token) return (true, uint8(i));
        }
        return (false, 0);
    }

    /// @dev The Protector's own rate, never a revert. The registry reverts on a
    ///      stale feed, a price outside its bounds or a broken wrapper; the
    ///      Protector stops on that, and it must — but a snapshot that stops on
    ///      it shows nothing at all. Here it becomes `ok == false`, which every
    ///      caller turns into `priced == false`: a loud "no price", never a
    ///      silent zero standing in for one.
    function _auxRateOf(
        ProtectorV2 p,
        uint8 auxIndex
    ) private view returns (uint256 rate, bool ok) {
        try p.getAuxRate(auxIndex) returns (uint256 value) {
            return (value, value != 0);
        } catch {
            return (0, false);
        }
    }

    /// @dev Main-token units -> USD with 8 decimals, through the main token's
    ///      own basket price.
    function _mainTokenToUsd(
        ProtectorV2 p,
        uint256 mainTokenValue
    ) private view returns (uint256) {
        uint8 mainIndex = p.MAIN_TOKEN_INDEX();
        uint256 priceUsd = TokenConversionLib._getTokenPriceInUsdByIndex(
            mainIndex,
            p
        );
        return
            (mainTokenValue * priceUsd) /
            (10 ** uint256(p.getToken(mainIndex).token_decimals));
    }

    function tokenToUsd(
        address protector,
        address token,
        uint256 amount
    ) external view returns (uint256 usdValue) {
        return
            TokenConversionLib._convertTokenToUsd(
                amount,
                IERC20Extended(token),
                _p(protector)
            );
    }

    /// @notice Basket amount converted into main-token units.
    /// @dev The Protector's own `getMainTokenValue` — the very formula NAV is
    ///      built with, so the two can no longer drift apart the way a private
    ///      copy did. It enforces the feed heartbeat; a stale feed answers zero
    ///      here rather than taking the balance breakdown down with it.
    function toMainTokenByIndex(
        address protector,
        uint8 index,
        uint256 amount
    ) public view returns (uint256 mainTokenValue) {
        try _p(protector).getMainTokenValue(index, amount) returns (
            uint256 value
        ) {
            return value;
        } catch {
            return 0;
        }
    }

    /// @notice USD value converted into main-token units, for tokens with no index.
    function usdToMainToken(
        address protector,
        uint256 usdValue
    ) external view returns (uint256 mainTokenValue) {
        return TokenConversionLib._usdToMainToken(usdValue, _p(protector));
    }

    /// @notice Basket index of a token, native-aware.
    function tryResolveIndex(
        address protector,
        address token
    ) public view returns (bool found, uint8 index) {
        if (_isNative(token)) return (true, _nativeIndex(protector));
        return
            TokenConversionLib.tryResolveTokenIndex(
                IERC20Extended(token),
                _p(protector)
            );
    }

    /// @notice Keeps only the tokens the strategy accounts for.
    /// @dev "Accounted" is the reader's own set: the basket plus the aux tokens
    ///      this Protector has activated. That is exactly what
    ///      `BalanceAccumulator.isAccountable` lets a reader report, so a token
    ///      this filter drops is a token no reader can count either.
    function filterKnownTokens(
        address protector,
        address[] calldata tokens
    ) external view returns (address[] memory known) {
        ProtectorV2 p = _p(protector);
        IERC20Extended[] memory aux = p.getAuxTokensInfo(false);

        address[] memory buffer = new address[](tokens.length);
        uint256 filled;
        for (uint256 i; i < tokens.length; i++) {
            address token = tokens[i];
            if (token == address(0)) continue;
            (bool ok, ) = TokenConversionLib.tryResolveTokenIndex(
                IERC20Extended(token),
                p
            );
            if (!ok) (ok, ) = _auxIndex(aux, token);
            if (ok) buffer[filled++] = token;
        }

        known = new address[](filled);
        for (uint256 i; i < filled; i++) known[i] = buffer[i];
    }

    /// @notice The basket's raw feed for a token. Staleness checked, reverts not.
    /// @dev A missed heartbeat is read as "there is no price", not as a zero:
    ///      valuing a position at zero shows it as non-existent.
    function basketFeed(
        address protector,
        address token
    ) external view returns (BasketFeed memory feed) {
        (bool found, uint8 index) = tryResolveIndex(protector, token);
        if (!found) return feed;
        feed.inBasket = true;
        feed.tokenIndex = index;

        TokenConfig memory config = _p(protector).getToken(index);
        feed.token = address(config.token);
        feed.isUsdDenominated = config.is_usd_denominated;
        feed.feedDecimals = config.feed_decimals;
        feed.tokenDecimals = config.token_decimals;

        if (address(config.price_feed) == address(0)) return feed;
        try config.price_feed.latestRoundData() returns (
            uint80,
            int256 answer,
            uint256,
            uint256 updatedAt,
            uint80
        ) {
            if (answer <= 0) return feed;
            if (
                block.timestamp >=
                updatedAt + uint256(config.heartbeat_minutes) * 60
            ) return feed;
            feed.price = uint256(answer);
            feed.decimals =
                uint256(config.feed_decimals) +
                uint256(config.token_decimals);
            feed.ok = true;
        } catch {
            return feed;
        }
    }

    /// @notice Wraps a raw amount into the reporting shape, priced at this block.
    /// @dev The native currency arrives as address(0) — Uniswap V4 uses it for a
    ///      real pool side, not as a placeholder. It has no decimals() and no
    ///      symbol() to call, and asking would revert. It is described, priced and
    ///      folded as the wrapped native instead, which is exactly what the
    ///      Protector does: native balance is credited to NATIVE_INDEX and priced
    ///      as the wrapped native in _convertToMainToken. The reported `token` stays
    ///      address(0) so the caller can still tell the two apart.
    function toTokenAmount(
        address protector,
        address token,
        uint256 amount
    ) public view returns (TokenAmount memory result) {
        ProtectorV2 p = _p(protector);

        // Reported as address(0) whichever spelling arrived — see `_normalize`.
        result.token = _normalize(token);
        result.amount = amount;

        if (_isNative(token)) {
            uint8 nativeIdx = _nativeIndex(protector);
            TokenConfig memory weth = p.getToken(nativeIdx);
            result.decimals = weth.token_decimals;
            // Symbol is borrowed from the wrapped token rather than invented:
            // "ETH" would be a lie on BNB Chain.
            result.symbol = weth.token.symbol();
            result.priced = true;
            if (amount == 0) return result;
            uint256 nativePrice = TokenConversionLib._getTokenPriceInUsdByIndex(
                nativeIdx,
                p
            );
            result.usdValue =
                (nativePrice * amount) /
                (10 ** uint256(result.decimals));
            result.mainTokenValue = toMainTokenByIndex(
                protector,
                nativeIdx,
                amount
            );
            if (result.mainTokenValue == 0)
                result.mainTokenValue = TokenConversionLib._usdToMainToken(
                    result.usdValue,
                    p
                );
            return result;
        }

        IERC20Extended erc20 = IERC20Extended(token);
        result.decimals = erc20.decimals();
        result.symbol = erc20.symbol();
        if (amount == 0) return result;

        // Basket first, then the aux registry — the Protector's own two lists,
        // in the order it resolves them. Anything else has no price on-chain,
        // and says so through `priced` rather than through a zero.
        (bool inBasket, uint8 index) = TokenConversionLib.tryResolveTokenIndex(
            erc20,
            p
        );
        if (inBasket) {
            result.usdValue =
                (TokenConversionLib._getTokenPriceInUsdByIndex(index, p) *
                    amount) /
                (10 ** uint256(result.decimals));
            result.mainTokenValue = toMainTokenByIndex(
                protector,
                index,
                amount
            );
            if (result.mainTokenValue == 0)
                result.mainTokenValue = TokenConversionLib._usdToMainToken(
                    result.usdValue,
                    p
                );
            result.priced = true;
            return result;
        }

        (bool isAux, uint8 auxIndex) = _auxIndex(
            p.getAuxTokensInfo(false),
            token
        );
        if (!isAux) return result;
        (uint256 rate, bool ok) = _auxRateOf(p, auxIndex);
        if (!ok) return result;
        // Valued exactly as the Protector values it in NAV, then carried to USD
        // through the main token — not the other way round, which would round
        // through a second price and stop matching NAV in the last digits.
        result.mainTokenValue = Math.mulDiv(amount, rate, AUX_RATE_SCALE);
        result.usdValue = _mainTokenToUsd(p, result.mainTokenValue);
        result.priced = true;
    }

    /// @notice The batch form of toTokenAmount — one position leg per element.
    /// @dev A module nearly always describes a whole position rather than a single
    ///      token. One call for all the legs is cheaper the same way
    ///      filterKnownTokens is: the Protector's config is read once.
    function toTokenAmounts(
        address protector,
        address[] calldata tokens,
        uint256[] calldata amounts
    ) external view returns (TokenAmount[] memory result) {
        result = new TokenAmount[](tokens.length);
        for (uint256 i; i < tokens.length; i++) {
            result[i] = toTokenAmount(protector, tokens[i], amounts[i]);
        }
    }

    /// @notice Reward entry with its pricing status made explicit.
    function toRewardAmount(
        address protector,
        address token,
        uint256 amount,
        bool onchain
    ) external view returns (RewardAmount memory reward) {
        reward.amount = toTokenAmount(protector, token, amount);
        reward.onchain = onchain;
    }

    // -----------------------------------------------------------------
    //  The reader's fair basis
    // -----------------------------------------------------------------

    /// @notice The price the READER decomposes a position at.
    /// @dev The reader deliberately does not take the pool price: a manipulated
    ///      pool would otherwise inflate the collateral. It derives the sqrt price
    ///      from the Protector's oracles through OraclePriceMath.fairSqrtPriceX96
    ///      — the same function uniswapV3PoolLibrary, uniswapV4PoolLibrary,
    ///      pancakeLibrary and aerodromeLibrary use, with the same slot
    ///      convention: a basket index, or AUX_BALANCE_OFFSET plus the aux index.
    ///
    ///      The client is shown the position at the pool price, which is what it
    ///      would actually take out. The cross-check, however, must fold at the
    ///      fair price: otherwise matchesReader fires on EVERY position in the
    ///      range, because the value agrees while the split between tokens does
    ///      not.
    /// @return sqrtPriceX96 The fair price; zero only together with
    ///         `inBasket == false`.
    /// @return inBasket false — a leg is neither a basket nor an aux token, or
    ///         its price cannot be read. The READER does not fold such a
    ///         position into nothing: it reverts (`OPM: zero price`), and the
    ///         cross-check then reports the reader's failure. The module folds
    ///         nothing, so that its own numbers are never built on a guess.
    function fairSqrtPrice(
        address protector,
        address token0,
        address token1
    ) external view returns (uint160 sqrtPriceX96, bool inBasket) {
        ProtectorV2 p = _p(protector);
        (
            bool ok,
            uint16 slot0,
            uint16 slot1,
            uint256[] memory prices,
            TokenConfig[] memory configs
        ) = _fairBasis(p, token0, token1);
        if (!ok) return (0, false);
        sqrtPriceX96 = OraclePriceMath.fairSqrtPriceX96(
            prices,
            configs,
            slot0,
            slot1,
            p
        );
        inBasket = true;
    }

    /// @notice The pair's reserves as the READER sees them.
    /// @dev The V2 reader deliberately does not take the raw reserves: the pool is
    ///      skewed by a swap right before the call, and an LP share measured
    ///      against raw reserves can be valued at anything. It reconstructs the
    ///      reserves from the k invariant and the oracle prices, and the formula
    ///      is taken from the reader itself rather than copied.
    function fairReserves(
        address protector,
        address token0,
        address token1,
        uint256 invariantK
    )
        external
        view
        returns (uint256 reserve0, uint256 reserve1, bool inBasket)
    {
        ProtectorV2 p = _p(protector);
        (
            bool ok,
            uint16 slot0,
            uint16 slot1,
            uint256[] memory prices,
            TokenConfig[] memory configs
        ) = _fairBasis(p, token0, token1);
        if (!ok) return (0, 0, false);
        (reserve0, reserve1) = UniswapV2Pool._fairReserves(
            invariantK,
            prices,
            configs,
            slot0,
            slot1,
            p
        );
        inBasket = true;
    }

    /// @dev Both legs resolved to price slots, and every price the oracle math
    ///      will read checked in advance — OraclePriceMath now reverts on a
    ///      zero, and a revert here would take the whole module down instead of
    ///      one position.
    function _fairBasis(
        ProtectorV2 p,
        address token0,
        address token1
    )
        private
        view
        returns (
            bool ok,
            uint16 slot0,
            uint16 slot1,
            uint256[] memory prices,
            TokenConfig[] memory configs
        )
    {
        IERC20Extended[] memory aux = p.getAuxTokensInfo(false);
        bool usesAux;
        bool found;
        (found, slot0) = _priceSlot(p, aux, token0);
        if (!found) return (false, 0, 0, prices, configs);
        (found, slot1) = _priceSlot(p, aux, token1);
        if (!found) return (false, 0, 0, prices, configs);

        // getTokensInfo with prices reads EVERY basket feed through the
        // Protector's _getCachedPrice, which reverts on a stale (E_61) or
        // non-positive (E_60) answer — of any basket token, not only token0 or
        // token1. Uncaught, that revert took the whole DEX module down with it
        // (OP strategy 23111109, 23.11.2026: a stale USDT feed hid a live
        // USDC/USDT Uniswap V3 position, the module answered `E_61`). A refused
        // price is "no fair price", exactly as documented on fairSqrtPrice: the
        // module skips the reader cross-check and still reports the position
        // at the pool price.
        try p.getTokensInfo(true, true, true) returns (
            IERC20Extended[] memory,
            uint256[] memory basketPrices,
            TokenConfig[] memory basketConfigs
        ) {
            prices = basketPrices;
            configs = basketConfigs;
        } catch {
            return (false, 0, 0, prices, configs);
        }
        for (uint256 k; k < 2; k++) {
            uint16 slot = k == 0 ? slot0 : slot1;
            if (slot >= AUX_BALANCE_OFFSET) {
                usesAux = true;
                (, bool rateOk) = _auxRateOf(
                    p,
                    uint8(slot - AUX_BALANCE_OFFSET)
                );
                if (!rateOk) return (false, 0, 0, prices, configs);
            } else if (prices[slot] == 0) {
                return (false, 0, 0, prices, configs);
            }
        }
        // An aux leg is priced through the main token, and a non-USD token
        // through WETH; either missing would make the oracle math revert.
        if (usesAux && prices[p.MAIN_TOKEN_INDEX()] == 0)
            return (false, 0, 0, prices, configs);
        ok = true;
    }

    function _priceSlot(
        ProtectorV2 p,
        IERC20Extended[] memory aux,
        address token
    ) private view returns (bool, uint16) {
        (bool found, uint8 index) = tryResolveIndex(address(p), token);
        if (found) return (true, index);
        (found, index) = _auxIndex(aux, token);
        if (found) return (true, uint16(AUX_BALANCE_OFFSET) + index);
        return (false, 0);
    }

    // -----------------------------------------------------------------
    //  Cross-check against the reader
    // -----------------------------------------------------------------

    /// @notice Folds module-side amounts the way the reader does.
    /// @dev This is what makes the cross-check possible: the module builds the
    ///      same per-token vector the reader returns, and the caller compares.
    ///      The vector covers the reader's whole accounted set — basket and
    ///      activated aux tokens. Anything else is skipped: no reader can report
    ///      it, so counting it here would manufacture a false mismatch.
    ///      Aux entries carry `tokenIndex == AUX_TOKEN_INDEX` and their address.
    function foldToIndexes(
        address protector,
        address[] calldata tokens,
        int256[] calldata amounts
    ) external view returns (IndexedBalance[] memory folded) {
        ProtectorV2 p = _p(protector);
        uint8 count = p.TOKEN_COUNT();
        IERC20Extended[] memory aux = p.getAuxTokensInfo(false);
        int256[] memory acc = new int256[](count + aux.length);
        bool[] memory touched = new bool[](acc.length);

        for (uint256 i; i < tokens.length; i++) {
            (bool found, uint256 cell) = _cell(p, aux, count, tokens[i]);
            if (!found) continue;
            acc[cell] += amounts[i];
            touched[cell] = true;
        }
        folded = _toIndexed(p, aux, count, acc, touched);
    }

    /// @dev One accounting cell per token: basket index, or `count` plus the
    ///      aux index — the same layout as the Protector's own `_temp_balances`.
    ///      Native folds into NATIVE_INDEX, as the Protector credits it.
    function _cell(
        ProtectorV2 p,
        IERC20Extended[] memory aux,
        uint8 count,
        address token
    ) private view returns (bool, uint256) {
        (bool found, uint8 index) = tryResolveIndex(address(p), token);
        if (found) return (true, index);
        (found, index) = _auxIndex(aux, token);
        if (found) return (true, uint256(count) + index);
        return (false, 0);
    }

    function _toIndexed(
        ProtectorV2 p,
        IERC20Extended[] memory aux,
        uint8 count,
        int256[] memory acc,
        bool[] memory touched
    ) private view returns (IndexedBalance[] memory out) {
        uint256 filled;
        for (uint256 i; i < acc.length; i++) if (touched[i]) filled++;
        out = new IndexedBalance[](filled);
        uint256 idx;
        for (uint256 i; i < acc.length; i++) {
            if (!touched[i]) continue;
            out[idx++] = i < count
                ? IndexedBalance({
                    tokenIndex: uint8(i),
                    token: address(p.getToken(uint8(i)).token),
                    amount: acc[i]
                })
                : IndexedBalance({
                    tokenIndex: AUX_TOKEN_INDEX,
                    token: address(aux[i - count]),
                    amount: acc[i]
                });
        }
    }

    /// @notice Compares the module's folded vector against the reader's own.
    /// @return matches true when every index agrees
    /// @return mismatch module minus reader, filled only when they disagree
    function compareWithReader(
        address protector,
        LibraryLocation calldata location,
        uint8[] calldata slots,
        IndexedBalance[] calldata moduleFolded
    ) external view returns (bool matches, IndexedBalance[] memory mismatch) {
        LibraryLocation[] memory locations = new LibraryLocation[](1);
        locations[0] = location;
        uint8[][] memory slotsPerLocation = new uint8[][](1);
        slotsPerLocation[0] = slots;
        return _compare(protector, locations, slotsPerLocation, moduleFolded);
    }

    /// @notice The same comparison for a module living in SEVERAL ranges.
    /// @dev The reader returns balances only for the slots present in the mask. A
    ///      module that folds earn and market together but cross-checked with the
    ///      mask of earn alone got a zero back from the reader — and reported a
    ///      mismatch of exactly its own position's size. This only surfaces where
    ///      a "non-first" range is occupied, which is why it showed up late: on
    ///      Morpho with an empty earn and a non-empty market.
    ///
    ///      Ranges may sit on DIFFERENT readers, so each is asked with its own
    ///      mask and the results are summed: the masks do not overlap, so there is
    ///      no double counting even when the reader is the same one.
    function compareWithReaders(
        address protector,
        LibraryLocation[] calldata locations,
        uint8[][] calldata slotsPerLocation,
        IndexedBalance[] calldata moduleFolded
    ) external view returns (bool matches, IndexedBalance[] memory mismatch) {
        return _compare(protector, locations, slotsPerLocation, moduleFolded);
    }

    function _compare(
        address protector,
        LibraryLocation[] memory locations,
        uint8[][] memory slotsPerLocation,
        IndexedBalance[] memory moduleFolded
    ) private view returns (bool matches, IndexedBalance[] memory mismatch) {
        ProtectorV2 p = _p(protector);
        uint8 count = p.TOKEN_COUNT();
        IERC20Extended[] memory aux = p.getAuxTokensInfo(false);
        int256[] memory readerAcc = new int256[](count + aux.length);

        for (uint256 l; l < locations.length; l++) {
            if (!locations[l].found) continue;
            uint256 mask;
            for (uint256 i; i < slotsPerLocation[l].length; i++)
                mask |= (1 << slotsPerLocation[l][i]);
            if (mask == 0) continue;

            try
                IProtocolReaderV2(locations[l].reader).getTokenBalances(
                    p,
                    bytes32(mask)
                )
            returns (
                IERC20Extended[] memory tokens,
                uint256[] memory amounts,
                bool[] memory isDebt
            ) {
                if (
                    tokens.length != amounts.length ||
                    tokens.length != isDebt.length
                ) return (false, moduleFolded);
                for (uint256 i; i < tokens.length; i++) {
                    (bool found, uint256 cell) = _cell(
                        p,
                        aux,
                        count,
                        address(tokens[i])
                    );
                    if (!found) continue;
                    int256 amount = int256(amounts[i]);
                    readerAcc[cell] += isDebt[i] ? -amount : amount;
                }
            } catch {
                // The reader did not answer, so there is nothing to compare
                // against. Reporting a mismatch is more honest than staying
                // quiet: a silent true would hide the reader's failure.
                return (false, moduleFolded);
            }
        }

        int256[] memory diff = new int256[](readerAcc.length);
        for (uint256 i; i < moduleFolded.length; i++) {
            IndexedBalance memory e = moduleFolded[i];
            uint256 cell = e.tokenIndex;
            if (e.tokenIndex == AUX_TOKEN_INDEX) {
                (bool found, uint8 auxIndex) = _auxIndex(aux, e.token);
                // An aux entry whose token has since been deactivated has no
                // cell; it cannot be compared and is reported as it stands.
                if (!found) return (false, moduleFolded);
                cell = uint256(count) + auxIndex;
            }
            diff[cell] += e.amount;
        }

        bool[] memory differs = new bool[](diff.length);
        bool any;
        for (uint256 i; i < diff.length; i++) {
            diff[i] -= readerAcc[i];
            if (diff[i] != 0) differs[i] = any = true;
        }
        if (!any) return (true, new IndexedBalance[](0));
        return (false, _toIndexed(p, aux, count, diff, differs));
    }

    // -----------------------------------------------------------------
    //  Parsing entries shaped "212-219 MorphoEarnLibrary"
    // -----------------------------------------------------------------

    /// @dev True if the entry is "<start>-<end> <name>" with exactly this name.
    function _nameEquals(
        string memory entry,
        string memory name
    ) private pure returns (bool) {
        bytes memory e = bytes(entry);
        bytes memory n = bytes(name);
        uint256 i;
        while (i < e.length && e[i] != 0x20) i++;
        if (i == e.length || e.length - i - 1 != n.length) return false;
        for (uint256 j; j < n.length; j++)
            if (e[i + 1 + j] != n[j]) return false;
        return true;
    }

    function _parseRange(
        string memory entry
    ) private pure returns (bool ok, uint8 start, uint8 end) {
        bytes memory b = bytes(entry);
        uint256 i;
        uint256 first;
        bool gotFirst;
        while (i < b.length && b[i] >= 0x30 && b[i] <= 0x39) {
            first = first * 10 + (uint8(b[i]) - 48);
            gotFirst = true;
            i++;
        }
        if (!gotFirst || i >= b.length || b[i] != "-") return (false, 0, 0);
        i++;
        uint256 second;
        bool gotSecond;
        while (i < b.length && b[i] >= 0x30 && b[i] <= 0x39) {
            second = second * 10 + (uint8(b[i]) - 48);
            gotSecond = true;
            i++;
        }
        if (!gotSecond || first > 255 || second > 255 || second < first)
            return (false, 0, 0);
        return (true, uint8(first), uint8(second));
    }

    function _contains(
        string memory haystack,
        string memory needle
    ) private pure returns (bool) {
        bytes memory h = bytes(haystack);
        bytes memory n = bytes(needle);
        if (n.length == 0 || h.length < n.length) return false;
        for (uint256 i = 0; i <= h.length - n.length; i++) {
            bool matched = true;
            for (uint256 j = 0; j < n.length; j++) {
                if (h[i + j] != n[j]) {
                    matched = false;
                    break;
                }
            }
            if (matched) return true;
        }
        return false;
    }
}
