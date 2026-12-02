// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IERC20Extended} from "../../../interfaces/IERC20Extended.sol";
import {IPMarket} from "../../../interfaces/pendle/IPMarket.sol";
import {ISYToken} from "../../../interfaces/pendle/ISYToken.sol";
import {IPendlePYLpOracle} from "../../../interfaces/pendle/IPendlePYLpOracle.sol";
import {IProtocolViewModule, ProtocolModuleResult, ProtocolPosition, TokenAmount, RewardAmount, IndexedBalance, HealthInfo} from "../IProtocolViewModule.sol";
import {ViewModuleLib} from "../ViewModuleLib.sol";
import {IProtectorBridge, IBridgeRegistry} from "../ProtectorBridge.sol";
import {IPendleReader} from "../IProtocolReaderViews.sol";
import {IPendleExpiry} from "../../../interfaces/pendle/IPendleExpiry.sol";

/// @notice A Pendle market as it looks before entering it.
struct MarketInfo {
    bool exists;
    address market;
    address sy;
    address pt;
    address asset; // what PT redeems into
    uint8 assetDecimals;
    string assetSymbol;
    uint256 expiry;
    bool expired;
    /// @dev Both quotes, not just the one used. Their spread is the only visible
    ///      sign that the market is thin or being pushed around right now.
    uint256 spotRate;
    uint256 twapRate;
}

/// @notice Pendle PT positions.
/// @dev Only PT, by agreement — the strategy holds no YT, SY or LP.
///
///      Valuation deliberately repeats the reader's rule, and the reader now has
///      TWO branches, not one:
///
///        1. The EIP-5115 asset, when the strategy tracks it — the 15-minute
///           TWAP of getPtToAssetRate (min(spot, TWAP) before 2026-11-09).
///        2. Otherwise the SY's yield token, when THAT is tracked — the TWAP of
///           getPtToSyRate, then previewRedeem of the SY into the yield
///           token. Not a 1:1 assumption: EIP-5115 defines exchangeRate for the
///           asset only, and the 1:1 that today's wrapper-style SYs happen to
///           satisfy is their implementation detail, not a guarantee.
///
///      The second branch appeared in pendleLibrary on 2026-09-09 and is why
///      this module reached 1.1.0. Without it the module folded nothing where the
///      reader folded a full position, and matchesReader read false with a
///      readerMismatch entry the size of the position. It also reported the
///      amount in the wrong token: PT-stETH valued into stETH rather than the
///      wstETH the reader books, some 24% apart.
///
///      1.2.0 follows the reader once more: both the asset and the yield token
///      are looked up in the aux tokens the Protector has activated as well as
///      in the basket — the reader's `findPriceSlot`.
///
///      Averaging is repeated not because it is elegant, but because taking the
///      spot alone would make this module disagree with the reader for a reason
///      of formula rather than of data, and the cross-check exists to catch the
///      latter.
contract PendleViewModule is IProtocolViewModule {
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

    bytes32 private constant KEY = bytes32("pendle");
    bytes32 private constant KIND = bytes32("pendle");
    string private constant LIBRARY_NAME = "PendleLibrary";

    /// @dev Same constants the reader uses. Copied rather than invented: a
    ///      different TWAP window here would quietly shift every valuation.
    uint32 private constant SPOT_DURATION = 0;
    uint32 private constant TWAP_DURATION = 900;
    uint256 private constant RATE_SCALE = 1e18;

    function moduleKey() external pure returns (bytes32) {
        return KEY;
    }

    function moduleInfo()
        external
        pure
        returns (string memory name, string memory version)
    {
        return ("PendleViewModule", "1.3.0");
    }

    function oracle(
        address protector,
        address bridgeAddress
    ) public view returns (IPendlePYLpOracle) {
        IProtectorBridge bridge = _bridge(bridgeAddress);
        IProtectorBridge.LibraryLocation memory location = bridge.locateLibrary(
            protector,
            LIBRARY_NAME
        );
        require(location.found, "Pendle reader not found");
        (address value, bool answered) = bridge.readerAddressAt(
            location,
            IPendleReader.PENDLE_ORACLE.selector
        );
        require(answered, "Pendle reader does not expose PENDLE_ORACLE");
        return IPendlePYLpOracle(value);
    }

    /// @notice Market description without any position in it.
    function getMarketInfo(
        address protector,
        address market,
        address bridgeAddress
    ) public view returns (MarketInfo memory info) {
        IProtectorBridge bridge = _bridge(bridgeAddress);
        if (market == address(0)) return info;
        IPendlePYLpOracle pendleOracle = oracle(protector, address(bridge));

        (address sy, address pt, ) = IPMarket(market).readTokens();
        if (pt == address(0)) return info;

        info.exists = true;
        info.market = market;
        info.sy = sy;
        info.pt = pt;

        (ISYToken.AssetType assetType, address asset, ) = ISYToken(sy)
            .assetInfo();
        // Anything but TOKEN cannot be folded into the basket at all — the
        // reader bails on it too, and pretending otherwise would invent a price.
        if (assetType == ISYToken.AssetType.TOKEN) {
            info.asset = asset;
            if (!ViewModuleLib.isNative(asset)) {
                try IERC20Extended(asset).decimals() returns (uint8 dec) {
                    info.assetDecimals = dec;
                } catch {}
                try IERC20Extended(asset).symbol() returns (string memory sym) {
                    info.assetSymbol = sym;
                } catch {}
            }
        }

        try IPendleExpiry(pt).expiry() returns (uint256 exp) {
            info.expiry = exp;
            info.expired = block.timestamp >= exp;
        } catch {}

        (info.spotRate, info.twapRate) = _rates(pendleOracle, market, false);
    }

    function getMarketInfos(
        address protector,
        address[] calldata markets
    ) external view returns (MarketInfo[] memory infos) {
        infos = new MarketInfo[](markets.length);
        for (uint256 i; i < markets.length; i++) {
            infos[i] = getMarketInfo(protector, markets[i], address(BRIDGE));
        }
    }

    /// @param includeEmpty Ignored: a position exists only once a slot holds a
    ///        market, so there is no empty asset to list.
    function describe(
        address protector,
        bool includeEmpty,
        address bridgeAddress
    ) external view returns (ProtocolModuleResult memory result) {
        includeEmpty;
        IProtectorBridge bridge = _bridge(bridgeAddress);
        // The reader is immutable per Protector, so a strategy deployed before
        // PendleLibrary moved to TWAP-only (2026-11-09) still values PT at
        // min(spot, TWAP). The current formula goes first; only when it does
        // not reconcile is the previous one tried, and it is kept only if IT
        // reconciles. Neither matching leaves the current answer and its
        // mismatch in place — a disagreement is reported, never hidden.
        // One call site on purpose: with via-IR a second call inlines the whole
        // body again and doubles the bytecode.
        for (uint256 pass; pass < 2; pass++) {
            ProtocolModuleResult memory r = _describeAll(protector, bridge, pass == 1);
            if (pass == 0) {
                result = r;
                if (!r.readerFound || !r.ok || r.matchesReader) return result;
            } else if (r.matchesReader) {
                return r;
            }
        }
    }

    /// @param legacy true — the reader before 2026-11-09: PT at min(spot, TWAP);
    ///        false — the current one: PT at TWAP alone.
    function _describeAll(
        address protector,
        IProtectorBridge bridge,
        bool legacy
    ) private view returns (ProtocolModuleResult memory result) {
        result.protocolKey = KEY;
        result.module = address(this);
        result.ok = true;

        IProtectorBridge.LibraryLocation memory location = bridge.locateLibrary(
            protector,
            LIBRARY_NAME
        );
        result.readerIndex = location.readerIndex;
        result.readerFound = location.found;
        if (!location.found) {
            result.matchesReader = true;
            return result;
        }

        (address oracleAddress, bool answered) = bridge.readerAddressAt(
            location,
            IPendleReader.PENDLE_ORACLE.selector
        );
        if (!answered)
            return ViewModuleLib.noConfigSource(result, "PENDLE_ORACLE");
        if (oracleAddress == address(0))
            return ViewModuleLib.notConfigured(result, "PENDLE_ORACLE");
        IPendlePYLpOracle pendleOracle = IPendlePYLpOracle(oracleAddress);
        uint8[] memory slots = bridge.activeSlots(protector, location);

        ProtocolPosition[] memory positions = new ProtocolPosition[](
            slots.length
        );
        address[] memory foldTokens = new address[](slots.length);
        int256[] memory foldAmounts = new int256[](slots.length);
        uint256 filled;

        // Asked once for the whole snapshot rather than once per slot: choosing
        // the valuation token means walking the accounted set, and a strategy
        // with several Pendle markets would otherwise walk it several times over.
        // The set is the reader's own `findPriceSlot`: the basket, then the aux
        // tokens the Protector has activated.
        IProtectorBridge.BasketToken[] memory basket = _accounted(
            bridge,
            protector
        );

        for (uint256 i; i < slots.length; i++) {
            bytes memory raw = bridge.slotData(protector, location, slots[i]);
            if (raw.length != 32) continue;
            address market = abi.decode(raw, (address));
            if (market == address(0)) continue;

            (
                ProtocolPosition memory position,
                address valueToken,
                uint256 amount
            ) = _describeMarket(
                    protector,
                    pendleOracle,
                    slots[i],
                    raw,
                    market,
                    bridge,
                    basket,
                    legacy
                );
            positions[i] = position;

            // Only a non-zero contribution is folded. A zero would be harmless —
            // the bridge compares per-index vectors, and zero equals zero — but
            // the reader emits nothing for an empty position, and the closer the
            // two sides are built the less there is to explain later.
            if (amount > 0) {
                foldTokens[filled] = valueToken;
                foldAmounts[filled++] = int256(amount);
            }
        }

        assembly ("memory-safe") {
            mstore(foldTokens, filled)
            mstore(foldAmounts, filled)
        }
        result.positions = positions;

        (result.matchesReader, result.readerMismatch) = bridge
            .compareWithReader(
                protector,
                location,
                slots,
                bridge.foldToIndexes(protector, foldTokens, foldAmounts)
            );
    }

    function _describeMarket(
        address protector,
        IPendlePYLpOracle pendleOracle,
        uint8 slot,
        bytes memory raw,
        address market,
        IProtectorBridge bridge,
        IProtectorBridge.BasketToken[] memory basket,
        bool legacy
    )
        private
        view
        returns (
            ProtocolPosition memory position,
            address valueToken,
            uint256 amount
        )
    {
        (address sy, address pt, ) = IPMarket(market).readTokens();
        uint256 ptBalance = pt == address(0)
            ? 0
            : IERC20Extended(pt).balanceOf(address(protector));

        bool found;
        bool viaYieldToken;
        address asset;
        (asset, valueToken, found, viaYieldToken) = _resolveValueToken(
            sy,
            basket
        );

        uint256 rate;
        if (found && ptBalance > 0) {
            (amount, rate) = _quotePt(
                pendleOracle,
                market,
                sy,
                valueToken,
                viaYieldToken,
                ptBalance,
                legacy
            );
        }

        position.kind = KIND;
        position.slot = slot;
        position.readerData = raw;

        // Reported in the token the position is VALUED in, not in PT itself. PT
        // is a claim, and the basket has no index for it; the reader folds it
        // into the same token, so both sides speak about the same thing. Which
        // token that is now depends on the branch: the EIP-5115 asset when the
        // strategy tracks it, the SY's yield token when it does not.
        position.supplied = new TokenAmount[](amount > 0 ? 1 : 0);
        if (amount > 0)
            position.supplied[0] = bridge.toTokenAmount(
                protector,
                valueToken,
                amount
            );

        position.borrowed = new TokenAmount[](0);
        // PT carries no running payout: the whole return is the discount closing
        // as maturity approaches, and that is already inside the rate above.
        position.accrued = new TokenAmount[](0);
        position.rewards = new RewardAmount[](0);
        position.health = HealthInfo(false, 0, 0, 0);

        uint256 expiry;
        try IPendleExpiry(pt).expiry() returns (uint256 exp) {
            expiry = exp;
        } catch {}

        // Two fields APPENDED to the 1.0.0 layout, never inserted. Every member
        // here is a static type, so a decoder written for the old eight reads the
        // new ten without error — abi.decode and viem both ignore trailing words
        // once the fixed part is satisfied. Inserting instead of appending would
        // have shifted every field after it and silently mis-decoded.
        //
        //   asset      — the EIP-5115 asset, whatever the valuation used. It
        //                describes the MARKET and keeps its 1.0.0 meaning.
        //   rate       — the rate actually applied: PT->asset on the first
        //                branch, PT->SY on the second. Not comparable across
        //                branches, which `viaYieldToken` is there to say.
        //   valueToken — the token `supplied[0]` is denominated in.
        position.extra = abi.encode(
            market,
            sy,
            pt,
            asset,
            ptBalance,
            rate,
            expiry,
            expiry != 0 && block.timestamp >= expiry,
            valueToken,
            viaYieldToken
        );
    }

    /// @notice Which token the reader will value this position in.
    /// @dev A transcription of pendleLibrary._resolveValueToken, deliberately
    ///      step for step. The order matters: the asset first and the yield token
    ///      only as a fallback, because a yield token is a vault share by
    ///      construction and usually has no price feed of its own — that is why
    ///      the reader prefers the asset in the first place.
    ///
    ///      `found == false` means the reader will contribute nothing for this
    ///      market, so the module must contribute nothing either. That is a
    ///      legitimate state, not a failure: `isMarketAllowed` deliberately does
    ///      not require the token to be configured, so a market whose asset and
    ///      yield token are both untracked registers and reads as zero.
    function _resolveValueToken(
        address sy,
        IProtectorBridge.BasketToken[] memory basket
    )
        private
        view
        returns (address asset, address valueToken, bool found, bool viaYield)
    {
        ISYToken.AssetType assetType;
        (assetType, asset, ) = ISYToken(sy).assetInfo();
        // Anything but TOKEN cannot be folded into the basket at all — the
        // reader bails on it too, and pretending otherwise would invent a price.
        if (assetType != ISYToken.AssetType.TOKEN)
            return (address(0), address(0), false, false);

        // Native asset: the reader credits NATIVE_INDEX without looking the token
        // up at all, and the bridge folds address(0) into that same index.
        if (ViewModuleLib.isNative(asset))
            return (asset, address(0), true, false);

        if (_inBasket(basket, asset)) return (asset, asset, true, false);

        address yieldToken;
        try ISYToken(sy).yieldToken() returns (address token) {
            yieldToken = token;
        } catch {
            // An SY without the method values at nothing here, and reverts inside
            // the reader — which the bridge catches and reports as a mismatch.
            // Bringing the whole snapshot down instead would be worse.
            return (asset, address(0), false, false);
        }
        if (yieldToken == address(0)) return (asset, address(0), false, false);
        if (_inBasket(basket, yieldToken))
            return (asset, yieldToken, true, true);
        return (asset, address(0), false, false);
    }

    /// @notice The basket followed by the activated aux tokens, in one list.
    /// @dev Concatenated rather than looked up twice: `_inBasket` already skips
    ///      synthetic entries and empty slots, which is exactly how the reader
    ///      treats both halves (`getTokensInfo(false, false, true)` and
    ///      `getAuxTokensInfo(false)`).
    function _accounted(
        IProtectorBridge bridge,
        address protector
    ) private view returns (IProtectorBridge.BasketToken[] memory all) {
        IProtectorBridge.BasketToken[] memory basket = bridge.basketTokens(
            protector
        );
        IProtectorBridge.BasketToken[] memory aux = bridge.auxTokens(protector);
        all = new IProtectorBridge.BasketToken[](basket.length + aux.length);
        for (uint256 i; i < basket.length; i++) all[i] = basket[i];
        for (uint256 i; i < aux.length; i++) all[basket.length + i] = aux[i];
    }

    /// @notice Is the token one the reader can price: basket or activated aux.
    /// @dev Synthetic slots are skipped, and that is not cosmetic. The reader
    ///      looks the token up in getTokensInfo(false, false, true), which leaves
    ///      address(0) in the synthetic slots — so it cannot match one. A module
    ///      that matched them would take the asset branch where the reader takes
    ///      the yield-token branch, and disagree for a reason of its own making.
    function _inBasket(
        IProtectorBridge.BasketToken[] memory basket,
        address token
    ) private pure returns (bool) {
        if (token == address(0)) return false;
        for (uint256 i; i < basket.length; i++) {
            if (basket[i].synthetic) continue;
            if (basket[i].token == token) return true;
        }
        return false;
    }

    /// @notice PT balance expressed in the valuation token.
    /// @dev Returns the rate alongside the amount because the two are no longer
    ///      one division apart: on the yield-token branch the rate quotes PT in
    ///      SY, and the SY is then redeemed, so amount != ptBalance * rate.
    function _quotePt(
        IPendlePYLpOracle pendleOracle,
        address market,
        address sy,
        address valueToken,
        bool viaYieldToken,
        uint256 ptBalance,
        bool legacy
    ) private view returns (uint256 amount, uint256 rate) {
        (uint256 spot, uint256 twap) = _rates(
            pendleOracle,
            market,
            viaYieldToken
        );
        // The reader since 2026-11-09 values PT at the 15-minute TWAP alone, in
        // every path (entry, exit, HWM, batch checks); before, at min(spot, TWAP).
        rate = legacy ? (spot < twap ? spot : twap) : twap;
        uint256 quoted = Math.mulDiv(ptBalance, rate, RATE_SCALE);
        if (!viaYieldToken || quoted == 0) return (quoted, rate);

        // previewRedeem rather than 1:1, and in a try because it is the one call
        // here that is not part of any interface the market's factory vouches
        // for. A revert values the position at nothing instead of taking the
        // whole snapshot down; the reader does exactly the same.
        try ISYToken(sy).previewRedeem(valueToken, quoted) returns (
            uint256 redeemed
        ) {
            return (redeemed, rate);
        } catch {
            return (0, rate);
        }
    }

    /// @param toSy false — quote PT in the EIP-5115 asset; true — in SY.
    function _rates(
        IPendlePYLpOracle pendleOracle,
        address market,
        bool toSy
    ) private view returns (uint256 spot, uint256 twap) {
        if (toSy) {
            try pendleOracle.getPtToSyRate(market, SPOT_DURATION) returns (
                uint256 rate
            ) {
                spot = rate;
            } catch {}
            try pendleOracle.getPtToSyRate(market, TWAP_DURATION) returns (
                uint256 rate
            ) {
                twap = rate;
            } catch {}
        } else {
            try pendleOracle.getPtToAssetRate(market, SPOT_DURATION) returns (
                uint256 rate
            ) {
                spot = rate;
            } catch {}
            try pendleOracle.getPtToAssetRate(market, TWAP_DURATION) returns (
                uint256 rate
            ) {
                twap = rate;
            } catch {}
        }
        // A missing quote must not become a cheap one: if either side is
        // unavailable the pair collapses to the other, and min() of a zero would
        // value the whole position at nothing.
        if (spot == 0) spot = twap;
        if (twap == 0) twap = spot;
    }
}
