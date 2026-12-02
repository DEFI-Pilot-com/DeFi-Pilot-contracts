// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../../../interfaces/IERC20Extended.sol";
import {IProtocolViewModule, ProtocolModuleResult, ProtocolPosition, TokenAmount, RewardAmount, IndexedBalance, HealthInfo} from "../IProtocolViewModule.sol";
import {ViewModuleLib} from "../ViewModuleLib.sol";
import {IProtectorBridge, IBridgeRegistry} from "../ProtectorBridge.sol";
import {IMorphoReader, IMorphoEarnLibrary, IMorphoMarketLibrary} from "../IProtocolReaderViews.sol";
import {IMorphoVault, IMorpho, MarketParams, MarketState, IIrm} from "../../../interfaces/morpho/IMorphoView.sol";

/// @notice One market slot in token units, as the module folds it.
/// @dev Grouped into a struct to keep `describe` below the stack limit: the
///      lender side added two more values to what was returned separately.
struct MarketAmounts {
    address loanToken;
    address collateralToken;
    uint256 supplyAssets;
    uint256 collateral;
    uint256 borrowAssets;
}

/// @notice A catalog market: everything needed to draw a row, except prices and percentages.
/// @dev The rate is returned raw — per second in WAD, exactly as the IRM itself computes it.
///      Annual percentages are exponentiated on the client: in Solidity that is expensive
///      and pointless, and the client uses one and the same formula for both a market and a vault.
struct MorphoMarketInfo {
    bytes32 id;
    address loanToken;
    address collateralToken;
    address oracle;
    address irm;
    uint256 lltv;
    uint128 totalSupplyAssets;
    uint128 totalBorrowAssets;
    uint128 fee;
    uint256 borrowRatePerSecond;
    string loanSymbol;
    uint8 loanDecimals;
    string collateralSymbol;
    uint8 collateralDecimals;
}

/// @notice A catalog vault.
/// @dev `assetsPerShare` is `convertToAssets(1e18)`. The vault's yield = the growth of this
///      number over time, so the client takes the second measurement with a historical call:
///      a view function cannot look into the past.
struct MorphoVaultInfo {
    address vault;
    address asset;
    string name;
    string assetSymbol;
    uint8 assetDecimals;
    uint256 totalAssets;
    uint256 assetsPerShare;
}

/// @notice Morpho vaults (earn) and isolated markets (borrow).
/// @dev The two live in different slot ranges of the same reader and describe
///      different things, so both are walked and reported as distinct kinds.
contract MorphoViewModule is IProtocolViewModule {
    /// @notice The single door to the Protector and its readers.
    /// @dev The proxy address, not the bridge implementation: the implementation
    ///      is swapped underneath it, so a change in the Protector's or the
    ///      reader's ABI does not force this module to be rebuilt.
    IProtectorBridge public immutable BRIDGE;

    /// @notice The bridge for this call: the caller's, or this module's default.
    /// @dev Zero means "the current generation" — then the address baked in at
    ///      deployment is used. A client reading a strategy that still runs an
    ///      older Protector passes the address of the bridge built for it, and
    ///      the module is neither rebuilt nor re-registered.
    function _bridge(address bridge) private view returns (IProtectorBridge) {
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

    bytes32 private constant KEY = bytes32("morpho");
    bytes32 private constant KIND_EARN = bytes32("morpho-earn");
    bytes32 private constant KIND_MARKET = bytes32("morpho-market");

    string private constant EARN_LIBRARY = "MorphoEarnLibrary";
    string private constant MARKET_LIBRARY = "MorphoMarketLibrary";

    /// @dev Morpho's own constants. TAYLOR_THIRD_FACTORIAL is 3, not 6 — the
    ///      terms are applied cumulatively, so the third divides what the second
    ///      already produced. Using 6 would understate the accrued interest by a
    ///      little, on every borrow, forever.
    uint256 private constant WAD = 1e18;
    uint256 private constant VIRTUAL_ASSETS = 1;
    uint256 private constant VIRTUAL_SHARES = 1e6;
    uint256 private constant TAYLOR_SECOND_FACTORIAL = 2;
    uint256 private constant TAYLOR_THIRD_FACTORIAL = 3;

    function moduleKey() external pure returns (bytes32) {
        return KEY;
    }

    function moduleInfo()
        external
        pure
        returns (string memory name, string memory version)
    {
        return ("MorphoViewModule", "1.2.0");
    }

    /// @notice The Morpho catalog in one call: the allowed markets and vaults with all
    ///         the state the interface needs.
    /// @dev Introduced to replace calls to the unofficial `app.morpho.org` API, which
    ///      broke along with the whole Morpho section. The list is taken from the
    ///      reader's allow-list — the very one the Protector later checks slot
    ///      activation against, so showing a market that cannot be entered is impossible
    ///      by construction.
    ///
    ///      Assembled in ONE `eth_call`: otherwise eight markets and three vaults
    ///      took about sixty requests, any of which could hit the
    ///      rate limit and wipe out the whole result, and the numbers came from different blocks —
    ///      utilization from one, the rate from another.
    ///
    ///      What is NOT here and will not be: USD prices (the bridge has them only for the
    ///      basket of a specific strategy, and the catalog is wider than any basket) and yield over a
    ///      period (that needs a second point in time). The client computes both.
    /// @param protector Needed only to find the Morpho Blue address at the reader.
    /// @param earnLibrary The `MorphoEarnLibrary` address from `reader-addresses.json`.
    /// @param marketLibrary The `MorphoMarketLibrary` address from the same file.
    function getMorphoCatalog(
        address protector,
        address earnLibrary,
        address marketLibrary
    )
        external
        view
        returns (
            MorphoMarketInfo[] memory markets,
            MorphoVaultInfo[] memory vaults
        )
    {
        markets = _catalogMarketsAt(_morphoOf(protector), marketLibrary);
        vaults = _catalogVaults(earnLibrary);
    }

    /// @notice The same catalog, but with an explicit Morpho Blue address and without a Protector.
    /// @dev The catalog is not tied to a strategy, and the Protector in `getMorphoCatalog` is needed
    ///      only to find the singleton's address at the reader. When the caller already
    ///      knows that address — for example, a server that itself read
    ///      `MORPHO_MARKET()` from the reader — there is no reason to require someone else's strategy.
    function getMorphoCatalogAt(
        address morpho,
        address earnLibrary,
        address marketLibrary
    )
        external
        view
        returns (
            MorphoMarketInfo[] memory markets,
            MorphoVaultInfo[] memory vaults
        )
    {
        markets = _catalogMarketsAt(morpho, marketLibrary);
        vaults = _catalogVaults(earnLibrary);
    }

    function _morphoOf(address protector) private view returns (address) {
        IProtectorBridge.LibraryLocation memory location = BRIDGE.locateLibrary(
            protector,
            MARKET_LIBRARY
        );
        if (!location.found) return address(0);
        (address morpho, bool answered) = BRIDGE.readerAddressAt(
            location,
            IMorphoReader.MORPHO_MARKET.selector
        );
        return answered ? morpho : address(0);
    }

    function _catalogMarketsAt(
        address morpho,
        address marketLibrary
    ) private view returns (MorphoMarketInfo[] memory infos) {
        if (marketLibrary == address(0) || morpho == address(0))
            return new MorphoMarketInfo[](0);

        bytes32[] memory ids;
        try
            IMorphoMarketLibrary(marketLibrary).getAllowedMarkets(block.chainid)
        returns (bytes32[] memory list) {
            ids = list;
        } catch {
            return new MorphoMarketInfo[](0);
        }
        if (ids.length == 0) return new MorphoMarketInfo[](0);

        infos = new MorphoMarketInfo[](ids.length);
        for (uint256 i; i < ids.length; i++) {
            infos[i] = _marketInfo(morpho, ids[i]);
        }
    }

    function _marketInfo(
        address morpho,
        bytes32 id
    ) private view returns (MorphoMarketInfo memory info) {
        info.id = id;
        MarketParams memory params;
        try IMorpho(morpho).idToMarketParams(id) returns (
            address loanToken,
            address collateralToken,
            address oracle,
            address irm,
            uint256 lltv
        ) {
            params = MarketParams(
                loanToken,
                collateralToken,
                oracle,
                irm,
                lltv
            );
        } catch {
            return info;
        }
        info.loanToken = params.loanToken;
        info.collateralToken = params.collateralToken;
        info.oracle = params.oracle;
        info.irm = params.irm;
        info.lltv = params.lltv;

        MarketState memory state;
        try IMorpho(morpho).market(id) returns (
            uint128 totalSupplyAssets,
            uint128 totalSupplyShares,
            uint128 totalBorrowAssets,
            uint128 totalBorrowShares,
            uint128 lastUpdate,
            uint128 fee
        ) {
            state = MarketState(
                totalSupplyAssets,
                totalSupplyShares,
                totalBorrowAssets,
                totalBorrowShares,
                lastUpdate,
                fee
            );
        } catch {
            return info;
        }
        info.totalSupplyAssets = state.totalSupplyAssets;
        info.totalBorrowAssets = state.totalBorrowAssets;
        info.fee = state.fee;

        // The rate is asked from the IRM itself via the same view the protocol uses:
        // our own copy of the curve would diverge from Morpho at the first model update.
        if (params.irm != address(0)) {
            try IIrm(params.irm).borrowRateView(params, state) returns (
                uint256 rate
            ) {
                info.borrowRatePerSecond = rate;
            } catch {}
        }

        (info.loanSymbol, info.loanDecimals) = _tokenMeta(params.loanToken);
        (info.collateralSymbol, info.collateralDecimals) = _tokenMeta(
            params.collateralToken
        );
    }

    function _catalogVaults(
        address earnLibrary
    ) private view returns (MorphoVaultInfo[] memory infos) {
        if (earnLibrary == address(0)) return new MorphoVaultInfo[](0);

        address[] memory list;
        try
            IMorphoEarnLibrary(earnLibrary).getAllowedVaults(block.chainid)
        returns (address[] memory allowed) {
            list = allowed;
        } catch {
            return new MorphoVaultInfo[](0);
        }

        infos = new MorphoVaultInfo[](list.length);
        for (uint256 i; i < list.length; i++) {
            MorphoVaultInfo memory info;
            info.vault = list[i];
            try IMorphoVault(list[i]).asset() returns (address asset) {
                info.asset = asset;
                (info.assetSymbol, info.assetDecimals) = _tokenMeta(asset);
            } catch {}
            try IMorphoVault(list[i]).name() returns (string memory name) {
                info.name = name;
            } catch {}
            try IMorphoVault(list[i]).totalAssets() returns (uint256 total) {
                info.totalAssets = total;
            } catch {}
            // A fixed-size share amount, not one unit of the asset: for a vault with
            // a six-decimal asset a single unit would round into mush.
            try IMorphoVault(list[i]).convertToAssets(WAD) returns (
                uint256 assets
            ) {
                info.assetsPerShare = assets;
            } catch {}
            infos[i] = info;
        }
    }

    /// @dev A token that does not answer `symbol`/`decimals` must not take the whole
    ///      catalog down with it: an empty label is more honest than an empty list.
    function _tokenMeta(
        address token
    ) private view returns (string memory symbol, uint8 decimals) {
        if (token == address(0)) return ("", 0);
        try IERC20Extended(token).symbol() returns (string memory s) {
            symbol = s;
        } catch {}
        try IERC20Extended(token).decimals() returns (uint8 d) {
            decimals = d;
        } catch {}
    }

    function describe(
        address protector,
        bool includeEmpty,
        address bridgeAddress
    ) external view returns (ProtocolModuleResult memory result) {
        IProtectorBridge bridge = _bridge(bridgeAddress);
        includeEmpty;
        result.protocolKey = KEY;
        result.module = address(this);
        result.ok = true;

        IProtectorBridge.LibraryLocation memory earn = bridge.locateLibrary(
            protector,
            EARN_LIBRARY
        );
        IProtectorBridge.LibraryLocation memory market = bridge.locateLibrary(
            protector,
            MARKET_LIBRARY
        );

        result.readerFound = earn.found || market.found;
        result.readerIndex = earn.found ? earn.readerIndex : market.readerIndex;
        if (!result.readerFound) {
            result.matchesReader = true;
            return result;
        }

        uint8[] memory eSlots = earn.found
            ? bridge.activeSlots(protector, earn)
            : new uint8[](0);
        uint8[] memory mSlots = market.found
            ? bridge.activeSlots(protector, market)
            : new uint8[](0);

        ProtocolPosition[] memory positions = new ProtocolPosition[](
            eSlots.length + mSlots.length
        );
        // A market slot folds up to three entries, as the reader reports them:
        // the loan token lent, the collateral, and the loan token owed.
        address[] memory foldTokens = new address[](
            eSlots.length + mSlots.length * 3
        );
        int256[] memory foldAmounts = new int256[](
            eSlots.length + mSlots.length * 3
        );
        uint256 filled;
        uint256 folded;

        for (uint256 i; i < eSlots.length; i++) {
            bytes memory raw = bridge.slotData(protector, earn, eSlots[i]);
            if (raw.length != 32) continue;
            address vault = abi.decode(raw, (address));
            if (vault == address(0)) continue;

            (
                ProtocolPosition memory position,
                address asset,
                uint256 assets
            ) = _describeEarn(protector, eSlots[i], raw, vault, bridge);
            positions[filled++] = position;
            if (assets > 0) {
                foldTokens[folded] = asset;
                foldAmounts[folded++] = int256(assets);
            }
        }

        address morpho;
        if (market.found) {
            bool answered;
            (morpho, answered) = bridge.readerAddressAt(
                market,
                IMorphoReader.MORPHO_MARKET.selector
            );
            // The earn side lives without this address, so nothing is dropped
            // wholesale. Staying silent is not an option either: an empty market
            // list is indistinguishable from "there are no markets", and the two
            // are different things.
            if (!answered)
                result.error = "reader does not expose MORPHO_MARKET";
        }

        for (uint256 i; i < mSlots.length; i++) {
            bytes memory raw = bridge.slotData(protector, market, mSlots[i]);
            if (raw.length != 32) continue;
            // The market slot holds an ID, not an address: Morpho addresses a
            // market by the hash of its parameters.
            bytes32 id = abi.decode(raw, (bytes32));
            if (id == bytes32(0) || morpho == address(0)) continue;

            (
                ProtocolPosition memory position,
                MarketAmounts memory amounts
            ) = _describeMarket(protector, morpho, mSlots[i], raw, id, bridge);
            positions[filled++] = position;

            // Lent and owed loan token go as two entries, not one net amount:
            // that is how the reader reports them, and the bridge nets them per
            // index on both sides anyway.
            if (amounts.supplyAssets > 0) {
                foldTokens[folded] = amounts.loanToken;
                foldAmounts[folded++] = int256(amounts.supplyAssets);
            }
            if (amounts.collateral > 0) {
                foldTokens[folded] = amounts.collateralToken;
                foldAmounts[folded++] = int256(amounts.collateral);
            }
            if (amounts.borrowAssets > 0) {
                foldTokens[folded] = amounts.loanToken;
                foldAmounts[folded++] = -int256(amounts.borrowAssets);
            }
        }

        assembly ("memory-safe") {
            mstore(positions, filled)
            mstore(foldTokens, folded)
            mstore(foldAmounts, folded)
        }
        result.positions = positions;

        (result.matchesReader, result.readerMismatch) = bridge
            .compareWithReaders(
                protector,
                _locations(earn, market),
                _slotSets(eSlots, mSlots),
                bridge.foldToIndexes(protector, foldTokens, foldAmounts)
            );
    }

    function _describeEarn(
        address protector,
        uint8 slot,
        bytes memory raw,
        address vault,
        IProtectorBridge bridge
    )
        private
        view
        returns (
            ProtocolPosition memory position,
            address asset,
            uint256 assets
        )
    {
        uint256 shares = IMorphoVault(vault).balanceOf(address(protector));
        asset = IMorphoVault(vault).asset();
        assets = shares == 0 ? 0 : IMorphoVault(vault).convertToAssets(shares);

        position.kind = KIND_EARN;
        position.slot = slot;
        position.readerData = raw;
        position.supplied = new TokenAmount[](assets > 0 ? 1 : 0);
        if (assets > 0)
            position.supplied[0] = bridge.toTokenAmount(
                protector,
                asset,
                assets
            );
        position.borrowed = new TokenAmount[](0);
        // Yield is inside the share price, as with every ERC4626 here.
        position.accrued = new TokenAmount[](0);
        position.rewards = new RewardAmount[](0);
        position.health = HealthInfo(false, 0, 0, 0);
        position.extra = abi.encode(vault, asset, shares, assets);
    }

    function _describeMarket(
        address protector,
        address morpho,
        uint8 slot,
        bytes memory raw,
        bytes32 id,
        IProtectorBridge bridge
    )
        private
        view
        returns (ProtocolPosition memory position, MarketAmounts memory amounts)
    {
        MarketParams memory params;
        (
            params.loanToken,
            params.collateralToken,
            params.oracle,
            params.irm,
            params.lltv
        ) = IMorpho(morpho).idToMarketParams(id);
        amounts.loanToken = params.loanToken;
        amounts.collateralToken = params.collateralToken;

        (
            uint256 supplyShares,
            uint128 borrowShares,
            uint128 collateralRaw
        ) = IMorpho(morpho).position(id, address(protector));
        amounts.collateral = uint256(collateralRaw);

        if (supplyShares > 0 || borrowShares > 0)
            (amounts.supplyAssets, amounts.borrowAssets) = _accruedAssets(
                morpho,
                id,
                params,
                supplyShares,
                borrowShares
            );

        position.kind = KIND_MARKET;
        position.slot = slot;
        position.readerData = raw;

        // Lent loan token first, then collateral — the reader's order. Both
        // are the Protector's assets in this market; which one is which is
        // told by the token address and by `extra`.
        uint256 suppliedCount = (amounts.supplyAssets > 0 ? 1 : 0) +
            (amounts.collateral > 0 ? 1 : 0);
        position.supplied = new TokenAmount[](suppliedCount);
        uint256 s;
        if (amounts.supplyAssets > 0)
            position.supplied[s++] = bridge.toTokenAmount(
                protector,
                amounts.loanToken,
                amounts.supplyAssets
            );
        if (amounts.collateral > 0)
            position.supplied[s++] = bridge.toTokenAmount(
                protector,
                amounts.collateralToken,
                amounts.collateral
            );

        position.borrowed = new TokenAmount[](amounts.borrowAssets > 0 ? 1 : 0);
        if (amounts.borrowAssets > 0)
            position.borrowed[0] = bridge.toTokenAmount(
                protector,
                amounts.loanToken,
                amounts.borrowAssets
            );

        // Interest is already inside both amounts — see _accruedAssets.
        position.accrued = new TokenAmount[](0);
        position.rewards = new RewardAmount[](0);
        // Health is the borrower's: collateral against debt. Lent loan token
        // does not back the debt in Morpho — a liquidator takes collateral
        // only — so it stays out, otherwise a lender-and-borrower position
        // would look safer than Morpho considers it.
        //
        // Morpho has a single threshold: LLTV. There is no separate "maximum
        // borrow LTV" — one may borrow right up to the liquidation threshold, so
        // both fields get the same number, and that is a property of the
        // protocol rather than a loss of data. LLTV is stored in WAD
        // (0.86e18 == 86%) while thresholds are reported in Aave's basis
        // points — hence the division by 1e14.
        position.health = ViewModuleLib.healthFrom(
            // Collateral, when present, is the last supplied entry.
            amounts.collateral > 0 ? position.supplied[s - 1].usdValue : 0,
            ViewModuleLib.usdTotal(position.borrowed),
            params.lltv / 1e14,
            params.lltv / 1e14
        );
        // supplyShares is appended LAST so that a client decoding the first
        // eight fields of 1.1.0 keeps working unchanged.
        position.extra = abi.encode(
            morpho,
            id,
            amounts.collateralToken,
            amounts.loanToken,
            params.oracle,
            params.irm,
            params.lltv,
            uint256(borrowShares),
            supplyShares
        );
    }

    /// @notice Lent and owed loan token, interest accrued to now.
    /// @dev `market()` returns totals as of the last interaction, which can be
    ///      days old. Converting shares against those stale totals would report
    ///      a debt smaller than the one actually owed — and it would look
    ///      perfectly reasonable. So interest over the elapsed time is applied
    ///      first, exactly as Morpho's `_accrueInterest` does it and as
    ///      MorphoMarketLibrary repeats it:
    ///      - borrow rate compounded by a three-term Taylor expansion;
    ///      - the interest added to BOTH total borrow and total supply;
    ///      - the market fee taken from it by minting supply shares to the fee
    ///        recipient, priced at the supply total before the fee is added.
    ///      Then shares to assets with virtual amounts: supply rounding DOWN,
    ///      debt rounding UP — an asset overstated or a debt understated would
    ///      each make the position look better than it is.
    function _accruedAssets(
        address morpho,
        bytes32 id,
        MarketParams memory params,
        uint256 supplyShares,
        uint128 borrowShares
    ) private view returns (uint256 supplyAssets, uint256 borrowAssets) {
        MarketState memory state;
        (
            state.totalSupplyAssets,
            state.totalSupplyShares,
            state.totalBorrowAssets,
            state.totalBorrowShares,
            state.lastUpdate,
            state.fee
        ) = IMorpho(morpho).market(id);

        uint256 totalSupply = uint256(state.totalSupplyAssets);
        uint256 totalSupplyShares = uint256(state.totalSupplyShares);
        uint256 totalBorrow = uint256(state.totalBorrowAssets);
        uint256 elapsed = block.timestamp - uint256(state.lastUpdate);
        if (elapsed > 0 && params.irm != address(0)) {
            try IIrm(params.irm).borrowRateView(params, state) returns (
                uint256 rate
            ) {
                uint256 rateN = rate * elapsed;
                uint256 second = (rateN * rateN) /
                    (TAYLOR_SECOND_FACTORIAL * WAD);
                uint256 third = (second * rateN) /
                    (TAYLOR_THIRD_FACTORIAL * WAD);
                uint256 interest = (totalBorrow * (rateN + second + third)) /
                    WAD;
                totalBorrow += interest;
                totalSupply += interest;
                if (state.fee != 0) {
                    uint256 feeAmount = (interest * uint256(state.fee)) / WAD;
                    totalSupplyShares +=
                        (feeAmount * (totalSupplyShares + VIRTUAL_SHARES)) /
                        (totalSupply - feeAmount + VIRTUAL_ASSETS);
                }
            } catch {}
        }

        supplyAssets =
            (supplyShares * (totalSupply + VIRTUAL_ASSETS)) /
            (totalSupplyShares + VIRTUAL_SHARES);

        uint256 denominator = uint256(state.totalBorrowShares) + VIRTUAL_SHARES;
        borrowAssets =
            (uint256(borrowShares) *
                (totalBorrow + VIRTUAL_ASSETS) +
                (denominator - 1)) /
            denominator;
    }

    /// @dev Both halves of the protocol are checked together: a mask built from
    ///      one of them would make the reader stay silent about the other, and
    ///      that position would show up as a mismatch.
    function _locations(
        IProtectorBridge.LibraryLocation memory a,
        IProtectorBridge.LibraryLocation memory b
    ) private pure returns (IProtectorBridge.LibraryLocation[] memory list) {
        list = new IProtectorBridge.LibraryLocation[](2);
        list[0] = a;
        list[1] = b;
    }

    function _slotSets(
        uint8[] memory a,
        uint8[] memory b
    ) private pure returns (uint8[][] memory sets) {
        sets = new uint8[][](2);
        sets[0] = a;
        sets[1] = b;
    }
}
