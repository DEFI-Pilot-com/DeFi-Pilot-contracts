// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IProtocolViewModule, ProtocolModuleResult} from "../IProtocolViewModule.sol";
import {IProtectorBridge, IBridgeRegistry} from "../ProtectorBridge.sol";
import {IAerodromeReader, IUniswapV3Reader, IPancakeReader} from "../IDexPoolsReaders.sol";

/// @notice One row of a pair's pool set.
/// @dev A row arrives for EVERY combination the factory considers valid,
///      even if there is no pool: a disabled button is more honest than a missing one. Distinguish as follows:
///      `exists == false` — there is no pool for this tier/spacing; `readable == false` — the pool exists
///      but did not answer, and the numbers in the row mean nothing.
struct DexPool {
    /// @notice The factory returned a non-zero pool address.
    bool exists;
    /// @notice The market part of the row was read: legs, fee, spacing, price, tick,
    ///         liquidity. When false these numbers are garbage, not zero.
    bool readable;
    /// @notice The pool balances were read. A separate flag rather than part of `readable`:
    ///         a dummy token without code (we have already had such — synthetics in the basket)
    ///         answers `balanceOf` with empty data, and that is no reason to declare the price and
    ///         liquidity unreadable. The button is drawn by `readable`, "how much is in the pool" —
    ///         by this flag.
    bool balancesRead;
    /// @notice Generation number = index of the factory getter on the reader. Uniswap and
    ///         Pancake have a single generation, always 0 here.
    uint8 generation;
    address pool;
    /// @notice Position manager of THIS generation — the one that can mint into this
    ///         pool.
    /// @dev The field was not in the spec; it was added for that very argument: the generation
    ///      determines the manager, and reconstructing the pairing on the client is the same
    ///      brute-force, just moved one step later. The address is taken from the reader
    ///      via the getter of the same generation as the factory.
    address positionManager;
    address token0;
    address token1;
    /// @notice The pool key in Slipstream; in Uniswap and Pancake — the spacing the factory
    ///         assigned to the tier.
    int24 tickSpacing;
    /// @notice Where the spacing came from: `true` — the factory listed it itself
    ///         (`tickSpacings()`), `false` — the module's fallback grid.
    /// @dev The fallback grid is needed because not every factory answers
    ///      `tickSpacings()`: on Base `0x420DD381…40Da` reverts on it. Silently skipping
    ///      such a generation is not allowed — that is exactly the "no pools" defect this
    ///      view was created for. But passing the fallback grid off as the factory's answer is not allowed either:
    ///      the client must see that the spacing list here is ours, not the factory's.
    bool spacingsFromFactory;
    /// @notice The fee of the pool ITSELF (`pool.fee()`), not one derived from the spacing.
    /// @dev In Slipstream the rate lives in a separate mutable field: for WETH/USDC (spacing 100)
    ///      on Base it moved from 349 to 319 within minutes, while the factory default for this spacing
    ///      is 500. If there is no pool, this is zero in Slipstream and the tier itself in Uniswap/Pancake:
    ///      there the fee is the very key that was queried.
    uint24 fee;
    uint160 sqrtPriceX96;
    int24 tick;
    uint128 liquidity;
    /// @notice How many tokens sit on the pool itself. This is NOT TVL: prices are not the viewer's business.
    uint256 balance0;
    uint256 balance1;
}

/// @notice A pair's pool set across all generations — in a single response.
/// @dev Why a separate module rather than a function in AerodromeViewModule: that one already takes
///      17.9 KB of the 24.5 KB limit, while this view serves three protocols at once and has
///      nothing to do with positions. It has its own registry key — bytes32("dex-pools"), and the address
///      is taken from the same place as the other modules.
///
///      The arithmetic behind all this: Aerodrome on Base has three factories with six-seven
///      spacings each, up to nine reads per combination — up to ~160 eth_call from the browser
///      for ONE pair, some of which do not answer, and the screen says "did not answer"
///      where in fact "there is no pool".
contract DexPoolsViewModule is IProtocolViewModule {
    /// @notice The single door to the protector and its readers.
    IProtectorBridge public immutable BRIDGE;

    bytes32 private constant KEY = bytes32("dex-pools");

    bytes32 internal constant KEY_AERODROME = bytes32("aerodrome");
    bytes32 internal constant KEY_UNISWAP_V3 = bytes32("uniswap-v3");
    bytes32 internal constant KEY_PANCAKE_V3 = bytes32("pancake-v3");

    string private constant LIB_AERODROME = "AerodromeLibrary";
    string private constant LIB_UNISWAP_V3 = "UniswapV3PoolLibrary";
    string private constant LIB_PANCAKE_V3 = "PancakeLibrary";

    /// @notice How many Slipstream generations this module knows.
    uint8 internal constant GENERATIONS = 3;

    bytes4 private constant SEL_SLOT0 = 0x3850c7bd; // slot0()
    bytes4 private constant SEL_TICK_SPACINGS = 0x9cbbbe86; // tickSpacings()
    bytes4 private constant SEL_GET_POOL_SPACING = 0x28af8d0b; // getPool(address,address,int24)
    bytes4 private constant SEL_GET_POOL_FEE = 0x1698ee82; // getPool(address,address,uint24)
    bytes4 private constant SEL_FEE_SPACING = 0x22afcccb; // feeAmountTickSpacing(uint24)
    bytes4 private constant SEL_FEE = 0xddca3f43; // fee()
    bytes4 private constant SEL_TICK_SPACING = 0xd0c93a7c; // tickSpacing()
    bytes4 private constant SEL_LIQUIDITY = 0x1a686502; // liquidity()
    bytes4 private constant SEL_TOKEN0 = 0x0dfe1681; // token0()
    bytes4 private constant SEL_TOKEN1 = 0xd21220a7; // token1()
    bytes4 private constant SEL_BALANCE_OF = 0x70a08231; // balanceOf(address)

    constructor(address bridge) {
        require(bridge != address(0), "Zero bridge");
        BRIDGE = IProtectorBridge(bridge);
    }

    function moduleKey() external pure returns (bytes32) {
        return KEY;
    }

    function moduleInfo()
        external
        pure
        returns (string memory name, string memory version)
    {
        return ("DexPoolsViewModule", "1.0.0");
    }

    /// @notice This module does not describe positions — it answers a question about pools.
    /// @dev The registry walk calls `describe` on EVERY key, and without an explicit flag
    ///      "dex-pools" in the protocol list looks like a protocol the strategy
    ///      does not have. The flag is declared here so that the walk does not have to
    ///      keep a list of exception keys: filtering must be by capability, not
    ///      by name. The registry does not query this flag today — the filter should
    ///      be done on the client, and moved into the registry on the next re-release
    ///      of the viewer.
    function isPositionModule() external pure returns (bool) {
        return false;
    }

    /// @notice The module is not about positions: in the snapshot it is always empty.
    /// @dev The registry walks all keys and calls describe on each. Breaking the snapshot is not allowed,
    ///      inventing positions even less so, therefore the row arrives empty and honestly
    ///      labeled.
    function describe(
        address,
        bool,
        address
    ) external view returns (ProtocolModuleResult memory result) {
        result.protocolKey = KEY;
        result.module = address(this);
        result.readerFound = false;
        result.ok = true;
        result.error = "not a position module: call getPoolsForPair";
    }

    /// @notice All pools of a pair across all generations of the protocol — in a single response.
    /// @param protocolKey protocol key: "aerodrome", "uniswap-v3" or "pancake-v3".
    /// @return rows a row for every combination the factory considers valid.
    ///         An empty array means the protocol is not connected to THIS protector (there is no reader
    ///         or it does not return the factory). This is not the same as a row with a zero
    ///         pool address: there the combination exists, but the pool does not.
    /// @return answered which generations were queried at all: `answered[g] == true`
    ///         means the reader returned the factory of generation `g`. Without this, zero rows for a
    ///         generation are indistinguishable from "the reader does not know about it" — and these are
    ///         different things, with no point in finding out via a second call. Uniswap and Pancake have
    ///         a single generation, only `answered[0]` is meaningful.
    function getPoolsForPair(
        address protector,
        bytes32 protocolKey,
        address tokenA,
        address tokenB
    )
        external
        view
        returns (DexPool[] memory rows, bool[GENERATIONS] memory answered)
    {
        return
            getPoolsForPairVia(
                protector,
                protocolKey,
                tokenA,
                tokenB,
                address(BRIDGE),
                _defaultFeeTiers()
            );
    }

    /// @notice The same, but via a named bridge and with a custom list of tiers.
    /// @param feeTiers which tiers to check for Uniswap/Pancake. An empty list means use the
    ///        built-in one. Not used for Slipstream: there the spacings are listed by the
    ///        factory itself via `tickSpacings()`.
    function getPoolsForPairVia(
        address protector,
        bytes32 protocolKey,
        address tokenA,
        address tokenB,
        address bridgeAddress,
        uint24[] memory feeTiers
    )
        public
        view
        returns (DexPool[] memory rows, bool[GENERATIONS] memory answered)
    {
        if (tokenA == tokenB || tokenA == address(0) || tokenB == address(0)) {
            return (rows, answered);
        }
        IProtectorBridge bridge = _bridge(bridgeAddress);

        if (protocolKey == KEY_AERODROME) {
            return _slipstreamRows(protector, bridge, tokenA, tokenB);
        }
        if (protocolKey == KEY_UNISWAP_V3) {
            return
                _feeTierRows(
                    protector,
                    bridge,
                    tokenA,
                    tokenB,
                    LIB_UNISWAP_V3,
                    IUniswapV3Reader.UNISWAP_V3_FACTORY.selector,
                    IUniswapV3Reader
                        .UNISWAP_NONFUNGIBLE_POSITION_MANAGER
                        .selector,
                    feeTiers.length == 0 ? _defaultFeeTiers() : feeTiers
                );
        }
        if (protocolKey == KEY_PANCAKE_V3) {
            return
                _feeTierRows(
                    protector,
                    bridge,
                    tokenA,
                    tokenB,
                    LIB_PANCAKE_V3,
                    IPancakeReader.PANCAKE_V3_FACTORY.selector,
                    IPancakeReader
                        .PANCAKE_NONFUNGIBLE_POSITION_MANAGER
                        .selector,
                    feeTiers.length == 0 ? _defaultFeeTiers() : feeTiers
                );
        }
        // An unknown key is a caller error, not a data state. An empty array
        // here would mean "no pools" and would send debugging off track for a day.
        revert("Unknown protocol key");
    }

    /// @notice Slipstream factories by generation, in the order of the reader's getters.
    function factories(
        address protector,
        address bridgeAddress
    )
        public
        view
        returns (
            address[GENERATIONS] memory found,
            bool[GENERATIONS] memory answered
        )
    {
        IProtectorBridge bridge = _bridge(bridgeAddress);
        IProtectorBridge.LibraryLocation memory location = bridge.locateLibrary(
            protector,
            LIB_AERODROME
        );
        if (!location.found) return (found, answered);
        address source = bridge.configSource(location);
        for (uint8 g; g < GENERATIONS; g++) {
            (address raw, bool ok) = bridge.readerAddress(
                source,
                _factorySelector(g)
            );
            found[g] = raw;
            answered[g] = ok && raw != address(0);
        }
    }

    // -----------------------------------------------------------------
    // Slipstream
    // -----------------------------------------------------------------

    function _slipstreamRows(
        address protector,
        IProtectorBridge bridge,
        address tokenA,
        address tokenB
    )
        private
        view
        returns (DexPool[] memory rows, bool[GENERATIONS] memory answered)
    {
        IProtectorBridge.LibraryLocation memory location = bridge.locateLibrary(
            protector,
            LIB_AERODROME
        );
        if (!location.found) return (rows, answered);
        address source = bridge.configSource(location);

        address[GENERATIONS] memory factoryOf;
        address[GENERATIONS] memory managerOf;
        int24[][GENERATIONS] memory spacingsOf;
        bool[GENERATIONS] memory fromFactoryOf;
        uint256 total;

        for (uint8 g; g < GENERATIONS; g++) {
            (address raw, bool ok) = bridge.readerAddress(
                source,
                _factorySelector(g)
            );
            // An old reader does not know the V2/V3 getters — this is a normal answer, not a failure:
            // it cannot have positions of those generations anyway.
            if (!ok || raw == address(0)) continue;
            answered[g] = true;
            // A factory that does not answer tickSpacings() is NOT a reason to drop the generation:
            // rows are built from the fallback grid and marked as built from it.
            (int24[] memory spacings, bool fromFactory) = _tickSpacings(raw);
            factoryOf[g] = raw;
            spacingsOf[g] = spacings;
            fromFactoryOf[g] = fromFactory;
            (address manager, bool okManager) = bridge.readerAddress(
                source,
                _managerSelector(g)
            );
            managerOf[g] = okManager ? manager : address(0);
            total += spacings.length;
        }

        rows = new DexPool[](total);
        uint256 i;
        for (uint8 g; g < GENERATIONS; g++) {
            address factory = factoryOf[g];
            if (factory == address(0)) continue;
            int24[] memory spacings = spacingsOf[g];
            for (uint256 s; s < spacings.length; s++) {
                DexPool memory row;
                row.generation = g;
                row.positionManager = managerOf[g];
                row.tickSpacing = spacings[s];
                row.spacingsFromFactory = fromFactoryOf[g];
                (uint256 raw, bool ok) = _word(
                    factory,
                    abi.encodeWithSelector(
                        SEL_GET_POOL_SPACING,
                        tokenA,
                        tokenB,
                        spacings[s]
                    )
                );
                address pool = ok ? address(uint160(raw)) : address(0);
                if (pool != address(0)) {
                    row.exists = true;
                    row.pool = pool;
                    _fillPool(row, pool);
                }
                rows[i++] = row;
            }
        }
    }

    /// @notice Fallback spacing grid — for when the factory does not answer `tickSpacings()`.
    /// @dev The set is agreed with the client: 1, 10, 50, 100, 200, 2000. These are the spacings
    ///      that Slipstream factories on Base declare (the second and third
    ///      generations also have 500 — it is intentionally absent here, the fallback grid must
    ///      be a subset of what is reliably known). Every row built from
    ///      this grid is marked `spacingsFromFactory == false`.
    function _fallbackSpacings()
        private
        pure
        returns (int24[] memory spacings)
    {
        spacings = new int24[](6);
        spacings[0] = 1;
        spacings[1] = 10;
        spacings[2] = 50;
        spacings[3] = 100;
        spacings[4] = 200;
        spacings[5] = 2000;
    }

    /// @notice Spacings the factory declares itself.
    /// @dev Not a single hardcoded number: the generations on Base have DIFFERENT sets — the first has six
    ///      spacings, the second and third have seven (the first lacks 500). A hardcoded list
    ///      would show a button the factory does not have and hide one it does have.
    function _tickSpacings(
        address factory
    ) private view returns (int24[] memory spacings, bool fromFactory) {
        (bool success, bytes memory ret) = factory.staticcall(
            abi.encodeWithSelector(SEL_TICK_SPACINGS)
        );
        if (success && ret.length >= 96) {
            try this.decodeSpacings(ret) returns (int24[] memory decoded) {
                if (decoded.length != 0) return (decoded, true);
            } catch {}
        }
        return (_fallbackSpacings(), false);
    }

    /// @dev External only for the sake of try/catch on itself: a factory that answered with garbage
    ///      must not take the whole set down with it.
    function decodeSpacings(
        bytes calldata raw
    ) external pure returns (int24[] memory spacings) {
        return abi.decode(raw, (int24[]));
    }

    // -----------------------------------------------------------------
    // Uniswap V3 / PancakeSwap V3
    // -----------------------------------------------------------------

    /// @notice Tiers checked by default.
    /// @dev They cannot be enumerated from the factory: `feeAmountTickSpacing` is a mapping, and the full
    ///      set lives only in `FeeAmountEnabled` events. Therefore the list consists of
    ///      candidates, and EACH is confirmed with the factory: only those it assigned a non-zero
    ///      spacing make it into the response. Here are the canonical tiers of the two
    ///      protocols: 100/500/3000/10000 for Uniswap and 100/500/2500/10000 for Pancake.
    ///      If a network enables another one — pass it via `getPoolsForPairVia`,
    ///      no module re-release is needed for that.
    function _defaultFeeTiers() private pure returns (uint24[] memory tiers) {
        tiers = new uint24[](5);
        tiers[0] = 100;
        tiers[1] = 500;
        tiers[2] = 2500;
        tiers[3] = 3000;
        tiers[4] = 10000;
    }

    function _feeTierRows(
        address protector,
        IProtectorBridge bridge,
        address tokenA,
        address tokenB,
        string memory libraryName,
        bytes4 factorySelector,
        bytes4 managerSelector,
        uint24[] memory tiers
    )
        private
        view
        returns (DexPool[] memory rows, bool[GENERATIONS] memory answered)
    {
        IProtectorBridge.LibraryLocation memory location = bridge.locateLibrary(
            protector,
            libraryName
        );
        if (!location.found) return (rows, answered);
        (address factory, bool ok) = bridge.readerAddress(
            bridge.configSource(location),
            factorySelector
        );
        if (!ok || factory == address(0)) return (rows, answered);
        // These protocols have a single generation, only the zeroth flag is meaningful.
        answered[0] = true;
        (address manager, bool okManager) = bridge.readerAddress(
            bridge.configSource(location),
            managerSelector
        );
        if (!okManager) manager = address(0);

        int24[] memory spacingOf = new int24[](tiers.length);
        bool[] memory enabled = new bool[](tiers.length);
        uint256 total;
        for (uint256 t; t < tiers.length; t++) {
            (uint256 raw, bool answered) = _word(
                factory,
                abi.encodeWithSelector(SEL_FEE_SPACING, tiers[t])
            );
            int24 spacing = answered ? int24(int256(raw)) : int24(0);
            if (spacing == 0) continue; // the factory does not know this tier
            spacingOf[t] = spacing;
            enabled[t] = true;
            total++;
        }

        rows = new DexPool[](total);
        uint256 i;
        for (uint256 t; t < tiers.length; t++) {
            if (!enabled[t]) continue;
            DexPool memory row;
            row.generation = 0;
            row.positionManager = manager;
            row.tickSpacing = spacingOf[t];
            // The spacing was named by the factory itself — via the tier's feeAmountTickSpacing.
            row.spacingsFromFactory = true;
            row.fee = tiers[t]; // the tier that was queried; replaced below by the pool's answer
            (uint256 raw, bool answered) = _word(
                factory,
                abi.encodeWithSelector(
                    SEL_GET_POOL_FEE,
                    tokenA,
                    tokenB,
                    tiers[t]
                )
            );
            address pool = answered ? address(uint160(raw)) : address(0);
            if (pool != address(0)) {
                row.exists = true;
                row.pool = pool;
                _fillPool(row, pool);
            }
            rows[i++] = row;
        }
    }

    // -----------------------------------------------------------------
    // Pool reading
    // -----------------------------------------------------------------

    /// @notice Fills in the market part of the row.
    /// @dev Everything via staticcall: a pool that does not answer one field must neither
    ///      revert the whole response nor slip in a zero instead of a number. If even
    ///      one call did not answer — the row is marked `readable == false`, and the client knows that
    ///      the numbers in it must not be read.
    function _fillPool(DexPool memory row, address pool) private view {
        bool ok = true;
        (uint256 t0, bool ok0) = _word(
            pool,
            abi.encodeWithSelector(SEL_TOKEN0)
        );
        (uint256 t1, bool ok1) = _word(
            pool,
            abi.encodeWithSelector(SEL_TOKEN1)
        );
        row.token0 = address(uint160(t0));
        row.token1 = address(uint160(t1));
        ok = ok && ok0 && ok1;

        (uint256 fee, bool okFee) = _word(
            pool,
            abi.encodeWithSelector(SEL_FEE)
        );
        // The fee is ONLY the pool's answer. If it answered — take it, even if it differs
        // from the factory default for this spacing (in Slipstream it differs almost always).
        if (okFee) row.fee = uint24(fee);
        ok = ok && okFee;

        (uint256 spacing, bool okSpacing) = _word(
            pool,
            abi.encodeWithSelector(SEL_TICK_SPACING)
        );
        if (okSpacing) row.tickSpacing = int24(int256(spacing));
        ok = ok && okSpacing;

        (uint256 liquidity, bool okLiquidity) = _word(
            pool,
            abi.encodeWithSelector(SEL_LIQUIDITY)
        );
        row.liquidity = uint128(liquidity);
        ok = ok && okLiquidity;

        (uint160 sqrtPriceX96, int24 tick, bool okSlot0) = _slot0(pool);
        row.sqrtPriceX96 = sqrtPriceX96;
        row.tick = tick;
        ok = ok && okSlot0;

        row.readable = ok;

        // Balances are read separately and are NOT part of the common flag.
        bool okBalances = row.token0 != address(0) && row.token1 != address(0);
        if (okBalances) {
            (uint256 balance0, bool okBalance0) = _word(
                row.token0,
                abi.encodeWithSelector(SEL_BALANCE_OF, pool)
            );
            (uint256 balance1, bool okBalance1) = _word(
                row.token1,
                abi.encodeWithSelector(SEL_BALANCE_OF, pool)
            );
            row.balance0 = balance0;
            row.balance1 = balance1;
            okBalances = okBalance0 && okBalance1;
        }
        row.balancesRead = okBalances;
    }

    /// @dev The first two words of slot0. Low-level, because the response shape differs:
    ///      Slipstream has six fields, Uniswap V3 has seven. The first two are needed, and they
    ///      match in both.
    function _slot0(
        address pool
    ) private view returns (uint160 sqrtPriceX96, int24 tick, bool ok) {
        (bool success, bytes memory ret) = pool.staticcall(
            abi.encodeWithSelector(SEL_SLOT0)
        );
        if (!success || ret.length < 64) return (0, 0, false);
        uint256 first;
        uint256 second;
        assembly {
            first := mload(add(ret, 32))
            second := mload(add(ret, 64))
        }
        return (uint160(first), int24(int256(second)), true);
    }

    function _word(
        address target,
        bytes memory data
    ) private view returns (uint256 value, bool ok) {
        (bool success, bytes memory ret) = target.staticcall(data);
        if (!success || ret.length < 32) return (0, false);
        assembly {
            value := mload(add(ret, 32))
        }
        ok = true;
    }

    function _factorySelector(
        uint8 generation
    ) private pure returns (bytes4 selector) {
        if (generation == 0)
            return IAerodromeReader.AERODROME_CL_FACTORY.selector;
        if (generation == 1)
            return IAerodromeReader.AERODROME_CL_FACTORY_V2.selector;
        return IAerodromeReader.AERODROME_CL_FACTORY_V3.selector;
    }

    function _managerSelector(
        uint8 generation
    ) private pure returns (bytes4 selector) {
        if (generation == 0)
            return
                IAerodromeReader
                    .AERODROME_NONFUNGIBLE_POSITION_MANAGER
                    .selector;
        if (generation == 1)
            return
                IAerodromeReader
                    .AERODROME_NONFUNGIBLE_POSITION_MANAGER_V2
                    .selector;
        return
            IAerodromeReader.AERODROME_NONFUNGIBLE_POSITION_MANAGER_V3.selector;
    }

    /// @notice The bridge for this call: the one named by the client or the one hardcoded at deploy.
    function _bridge(address bridge) private view returns (IProtectorBridge) {
        if (bridge == address(0) || bridge == address(BRIDGE)) return BRIDGE;
        require(
            IBridgeRegistry(address(BRIDGE)).isBridgeRegistered(bridge),
            "Bridge not registered"
        );
        return IProtectorBridge(bridge);
    }
}
