// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {TokenAmount, RewardAmount, IndexedBalance} from "./IProtocolViewModule.sol";

/// @notice A reader wrapper that publishes the contract holding its config.
/// @dev The Protector may point not at the reader itself but at a CALL-forwarding
///      wrapper (maintenanceReaderDev). Outwards it exposes IProtocolReaderV2
///      only, while the immutables with the protocol addresses live in the
///      contract behind it. Asking the wrapper for that address is the only way
///      to reach them: another contract's storage cannot be read on-chain.
interface IReaderConfigSource {
    function readerConfigSource() external view returns (address);
}

/// @dev A second name for the same thing: the wrapper already has the field, it
///      only needs `public` added. Both are supported so that the order in which
///      the viewer and the reader are rolled out does not matter.
interface IReaderImplementation {
    function reader_implementation() external view returns (address);
}

/// @notice The router's register of bridges a caller is allowed to name.
/// @dev Asked by the modules and by the calculator before they read through a
///      bridge the caller supplied. Lives on the router — the one contract of the
///      family whose address can never change — and is answered by it directly,
///      not forwarded to an implementation.
interface IBridgeRegistry {
    function isBridgeRegistered(
        address implementation
    ) external view returns (bool);
}

/// @notice The only boundary between the view modules and the Protector/readers.
/// @dev The bridge exists for exactly one reason: a module must not know the ABI
///      of the Protector or of a reader. While it did, every edit to their
///      contracts meant redeploying all thirteen modules. That is what the
///      "fixed balances bug in protector" commit caused: getTokenBalances went
///      from int256[] to uint256[] with debt at index +16, and although there was
///      exactly one call site in the whole viewer, everything would have had to
///      be rebuilt, because the shared code was inlined into every module.
///
///      Now such an edit is one deployment of a bridge implementation and one
///      changeBridgeImplementation on ProtectorBridgeRouter. The modules are
///      untouched: they hold an address that never changes and speak viewer
///      structs only. And when two generations of Protectors have to live side by
///      side, the router pins the older strategies to the bridge built for them
///      while everything current stays on the default — still one address in the
///      modules, still no redeploy.
///
///      The second effect, the one that made this urgent: all the inlined
///      TokenConversionLib, OraclePriceMath and UniswapV2Pool code leaves the
///      modules. Aerodrome was 519 bytes short of the 24,576-byte limit — the
///      next edit to shared code would no longer have fit.
interface IProtectorBridge {
    /// @notice The reader hosting a protocol library, and the slot range behind it.
    /// @dev `reader` is an address rather than IProtocolReaderV2 on purpose: the
    ///      reader's type must not leak into a module, not even in a signature.
    struct LibraryLocation {
        bool found;
        address reader;
        uint8 readerIndex;
        uint8 slotStart;
        uint8 slotEnd;
    }

    /// @notice A token price as the Protector sees it: the raw feed answer.
    /// @dev Handed over raw rather than converted to USD: GMX feeds its price into
    ///      a foreign Reader and has to work at that precision. Converting to USD
    ///      with 8 decimals here would drop the low digits of 18-decimal tokens.
    struct BasketFeed {
        bool inBasket;
        bool ok; // feed answered, price positive and not stale
        uint8 tokenIndex;
        /// @dev The BASKET token, not the one asked about: for the native
        ///      currency this is the wrapped address. Asking for "the native
        ///      feed" and getting address(0) back would leave the module to
        ///      guess that address on its own.
        address token;
        uint256 price; // raw latestRoundData answer
        uint256 decimals; // feed_decimals + token_decimals
        bool isUsdDenominated;
        uint8 feedDecimals;
        uint8 tokenDecimals;
    }

    /// @notice One slot of the Protector's basket, in the bridge's own terms.
    /// @dev The fields are what the viewer family needs, not a mirror of the
    ///      Protector's TokenConfig. If a field is renamed, moved or dropped over
    ///      there, this struct stays and the bridge derives it some other way —
    ///      that is the whole contract of this interface.
    struct BasketToken {
        address token;
        uint8 decimals;
        string symbol;
        /// @dev A slot that carries no asset. Kept in the list rather than
        ///      filtered out so the array index still equals the basket index —
        ///      the reader's folded balances are addressed by that index.
        bool synthetic;
    }

    /// @notice An aux registry token's rate, as the Protector itself applies it.
    /// @dev `rate` is main-token raw units per aux raw unit, scaled by 1e45 —
    ///      exactly the number `_getMainTokenTotalBalanceWithTracking` multiplies
    ///      by. Handed over raw so a module can carry it into its own price scale
    ///      (GMX works in e30) without a lossy stop in USD on the way.
    ///      `ok == false` with `found == true` is a real state, not an error: the
    ///      registry refuses to price a token whose feed is stale or whose price
    ///      left its bounds, and the Protector itself stops on it.
    struct AuxRate {
        bool found;
        bool ok;
        uint8 auxIndex;
        uint256 rate;
        /// @dev The divisor that turns `rate` into a plain ratio — the
        ///      Protector's AUX_RATE_SCALE. Handed over with the rate so that a
        ///      module never keeps its own copy of a Protector constant.
        uint256 scale;
        address mainToken;
    }

    function bridgeInfo()
        external
        pure
        returns (string memory name, string memory version);

    // --- reader topology ---------------------------------------------------

    function locateLibrary(
        address protector,
        string calldata libraryName
    ) external view returns (LibraryLocation memory location);

    function activeSlots(
        address protector,
        LibraryLocation calldata location
    ) external view returns (uint8[] memory slots);

    function slotData(
        address protector,
        LibraryLocation calldata location,
        uint8 slot
    ) external view returns (bytes memory);

    function configSource(
        LibraryLocation calldata location
    ) external view returns (address source);

    function readerAddress(
        address source,
        bytes4 selector
    ) external view returns (address value, bool answered);

    function readerAddressAt(
        LibraryLocation calldata location,
        bytes4 selector
    ) external view returns (address value, bool answered);

    // --- basket and prices -------------------------------------------------

    function nativeIndex(address protector) external view returns (uint8);

    function wethIndex(address protector) external view returns (uint8);

    function tokenCount(address protector) external view returns (uint8);

    function basketTokens(
        address protector
    ) external view returns (BasketToken[] memory tokens);

    function basketPriceUsd(
        address protector,
        uint8 index
    ) external view returns (uint256 priceUsd8, bool fresh);

    function auxTokens(
        address protector
    ) external view returns (BasketToken[] memory tokens);

    function auxRate(
        address protector,
        address token
    ) external view returns (AuxRate memory rate);

    function tokenToUsd(
        address protector,
        address token,
        uint256 amount
    ) external view returns (uint256 usdValue);

    function toMainTokenByIndex(
        address protector,
        uint8 index,
        uint256 amount
    ) external view returns (uint256 mainTokenValue);

    function usdToMainToken(
        address protector,
        uint256 usdValue
    ) external view returns (uint256 mainTokenValue);

    function tryResolveIndex(
        address protector,
        address token
    ) external view returns (bool found, uint8 index);

    function filterKnownTokens(
        address protector,
        address[] calldata tokens
    ) external view returns (address[] memory known);

    function basketFeed(
        address protector,
        address token
    ) external view returns (BasketFeed memory feed);

    function toTokenAmount(
        address protector,
        address token,
        uint256 amount
    ) external view returns (TokenAmount memory);

    function toTokenAmounts(
        address protector,
        address[] calldata tokens,
        uint256[] calldata amounts
    ) external view returns (TokenAmount[] memory);

    function toRewardAmount(
        address protector,
        address token,
        uint256 amount,
        bool onchain
    ) external view returns (RewardAmount memory);

    // --- the reader's fair basis -------------------------------------------

    function fairSqrtPrice(
        address protector,
        address token0,
        address token1
    ) external view returns (uint160 sqrtPriceX96, bool inBasket);

    function fairReserves(
        address protector,
        address token0,
        address token1,
        uint256 invariantK
    ) external view returns (uint256 reserve0, uint256 reserve1, bool inBasket);

    // --- cross-check against the reader ------------------------------------

    function foldToIndexes(
        address protector,
        address[] calldata tokens,
        int256[] calldata amounts
    ) external view returns (IndexedBalance[] memory folded);

    function compareWithReader(
        address protector,
        LibraryLocation calldata location,
        uint8[] calldata slots,
        IndexedBalance[] calldata moduleFolded
    ) external view returns (bool matches, IndexedBalance[] memory mismatch);

    /// @notice Composition of a Curve-family LP — by the formula the READER uses.
    /// @dev The viewer needs this formula for the cross-check, but cannot compute it
    ///      itself: it calls the Protector directly, and modules are
    ///      forbidden to do that. So it lives as a separate contract next to the reader, and
    ///      the bridge only forwards it — the bridge, on the contrary, is allowed to know the Protector.
    ///
    ///      An empty array means "valuation not connected": the helper is not set or
    ///      did not answer. This is a working state, not an error — while the deployed reader
    ///      computes the composition proportionally, it MUST NOT be enabled, otherwise the cross-check
    ///      will diverge in the opposite direction.
    function curveFold(
        address protector,
        address registry,
        address pool,
        address lpToken,
        uint256 lpAmount
    ) external view returns (uint256[] memory balances);

    function curveConvexIncoming(
        address rewardPool,
        address booster
    ) external view returns (uint256[] memory incoming);

    function compareWithReaders(
        address protector,
        LibraryLocation[] calldata locations,
        uint8[][] calldata slotsPerLocation,
        IndexedBalance[] calldata moduleFolded
    ) external view returns (bool matches, IndexedBalance[] memory mismatch);
}

/// @notice The bridge implementation. Swapped through the proxy, modules intact.
/// @notice The helper that computes LP composition by the reader's formula.
/// @dev Declared as an interface, not an import: the helper itself pulls in
///      `CurveLpValuation` — seven and a half kilobytes of formula, which do not fit into the bridge
///      (headroom of about three and a half) and should not.
interface ICurveFoldHelper {
    function fold(
        address protector,
        address registry,
        address pool,
        address lpToken,
        uint256 lpAmount
    ) external view returns (uint256[] memory);

    function convexIncoming(
        address rewardPool,
        address booster
    ) external view returns (uint256[] memory);
}
