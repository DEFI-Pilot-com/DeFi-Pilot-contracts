// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../../../interfaces/IERC20Extended.sol";
import {IProtocolViewModule, ProtocolModuleResult, ProtocolPosition, TokenAmount, RewardAmount, IndexedBalance, HealthInfo} from "../IProtocolViewModule.sol";
import {ViewModuleLib} from "../ViewModuleLib.sol";
import {IProtectorBridge, IBridgeRegistry} from "../ProtectorBridge.sol";
import {ICompoundReader} from "../IProtocolReaderViews.sol";
import {IComet, ICometRewardsView} from "../../../interfaces/compound/ICometView.sol";

/// @notice One collateral asset of a market, position aside.
struct CollateralInfo {
    address asset;
    string symbol;
    uint8 decimals;
    uint64 borrowCollateralFactor;
    uint64 liquidateCollateralFactor;
    uint64 liquidationFactor;
    uint128 supplyCap;
    /// @dev How much of the cap is already taken market-wide. Without it the cap
    ///      alone says nothing about whether a deposit will still fit.
    uint128 totalSupplied;
}

/// @notice Everything needed to show a market the strategy is NOT in yet.
struct MarketInfo {
    bool exists;
    address comet;
    address baseToken;
    string baseSymbol;
    uint8 baseDecimals;
    uint256 utilization;
    uint64 supplyRate;
    uint64 borrowRate;
    CollateralInfo[] collaterals;
}

/// @notice Compound III (Comet) supply, debt and collateral.
/// @dev One position per Comet market: the slot holds the market address and a
///      strategy may use several. Base balance is signed by nature — Comet keeps
///      supply and borrow on one number — so it is reported as `supplied` or
///      `borrowed` depending on which side it lands, never both.
contract CompoundViewModule is IProtocolViewModule {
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

    bytes32 private constant KEY = bytes32("compound");
    bytes32 private constant KIND = bytes32("comet");
    string private constant LIBRARY_NAME = "CompoundCometLibrary";

    function moduleKey() external pure returns (bytes32) {
        return KEY;
    }

    function moduleInfo()
        external
        pure
        returns (string memory name, string memory version)
    {
        return ("CompoundViewModule", "1.0.0");
    }

    // -----------------------------------------------------------------
    //  Market information, independent of any position
    //
    //  The store made three separate calls per market for this — getConfiguration,
    //  getAssetInfoByAddress and totalsCollateral — none of which describe a
    //  position. One call now returns the whole market, so a listing of markets
    //  the strategy has never touched costs one round-trip.
    // -----------------------------------------------------------------

    /// @notice Full description of a market by its Comet address.
    /// @dev The list of Comet addresses is NOT discoverable on-chain: the
    ///      Configurator answers about one market but enumerates none. Discovery
    ///      stays with the caller, exactly as pool discovery does for V4 — the
    ///      module answers about a market once it is named.
    function getMarketInfo(
        address protector,
        address comet
    ) public view returns (MarketInfo memory info) {
        protector;
        if (comet == address(0) || comet.code.length == 0) return info;

        info.exists = true;
        info.comet = comet;
        info.baseToken = IComet(comet).baseToken();
        info.baseSymbol = IERC20Extended(info.baseToken).symbol();
        info.baseDecimals = IERC20Extended(info.baseToken).decimals();

        info.utilization = IComet(comet).getUtilization();
        info.supplyRate = IComet(comet).getSupplyRate(info.utilization);
        info.borrowRate = IComet(comet).getBorrowRate(info.utilization);

        uint8 count = IComet(comet).numAssets();
        info.collaterals = new CollateralInfo[](count);
        for (uint8 i; i < count; i++) {
            (
                ,
                address asset,
                ,
                ,
                uint64 borrowCF,
                uint64 liquidateCF,
                uint64 liquidationF,
                uint128 supplyCap
            ) = IComet(comet).getAssetInfo(i);
            (uint128 totalSupplied, ) = IComet(comet).totalsCollateral(asset);
            info.collaterals[i] = CollateralInfo({
                asset: asset,
                symbol: IERC20Extended(asset).symbol(),
                decimals: IERC20Extended(asset).decimals(),
                borrowCollateralFactor: borrowCF,
                liquidateCollateralFactor: liquidateCF,
                liquidationFactor: liquidationF,
                supplyCap: supplyCap,
                totalSupplied: totalSupplied
            });
        }
    }

    /// @notice Several markets at once — a listing screen in one round-trip.
    function getMarketInfos(
        address protector,
        address[] calldata comets
    ) external view returns (MarketInfo[] memory infos) {
        infos = new MarketInfo[](comets.length);
        for (uint256 i; i < comets.length; i++) {
            infos[i] = getMarketInfo(protector, comets[i]);
        }
    }

    function describe(
        address protector,
        bool includeEmpty,
        address bridgeAddress
    ) external view returns (ProtocolModuleResult memory result) {
        IProtectorBridge bridge = _bridge(bridgeAddress);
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

        // A zero is acceptable here: _rewards checks it and returns an empty
        // list. A silent reader, however, is a failure — reported as a string
        // without dropping the positions: Comet addresses come from the slots,
        // not from here.
        (address rewards, bool answered) = bridge.readerAddressAt(
            location,
            ICompoundReader.COMPOUND_REWARDS.selector
        );
        if (!answered) result.error = "reader does not expose COMPOUND_REWARDS";
        uint8[] memory slots = bridge.activeSlots(protector, location);

        ProtocolPosition[] memory positions = new ProtocolPosition[](
            slots.length
        );
        // Up to base plus every collateral, per market.
        address[] memory foldTokens = new address[](slots.length * 16);
        int256[] memory foldAmounts = new int256[](slots.length * 16);
        uint256 folded;

        for (uint256 i; i < slots.length; i++) {
            bytes memory raw = bridge.slotData(protector, location, slots[i]);
            if (raw.length != 32) continue;
            address comet = abi.decode(raw, (address));
            if (comet == address(0)) continue;

            (positions[i], folded) = _describeMarket(
                protector,
                comet,
                rewards,
                slots[i],
                raw,
                includeEmpty,
                foldTokens,
                foldAmounts,
                folded,
                bridge
            );
        }

        assembly ("memory-safe") {
            mstore(foldTokens, folded)
            mstore(foldAmounts, folded)
        }
        result.positions = positions;

        IndexedBalance[] memory foldedBalances = bridge.foldToIndexes(
            protector,
            foldTokens,
            foldAmounts
        );
        (result.matchesReader, result.readerMismatch) = bridge
            .compareWithReader(protector, location, slots, foldedBalances);
    }

    function _describeMarket(
        address protector,
        address comet,
        address rewards,
        uint8 slot,
        bytes memory raw,
        bool includeEmpty,
        address[] memory foldTokens,
        int256[] memory foldAmounts,
        uint256 folded,
        IProtectorBridge bridge
    )
        private
        view
        returns (ProtocolPosition memory position, uint256 nextFolded)
    {
        address account = address(protector);
        address base = IComet(comet).baseToken();
        uint256 suppliedBase = IComet(comet).balanceOf(account);
        uint256 borrowedBase = IComet(comet).borrowBalanceOf(account);

        // Comet nets supply and borrow into a single figure, so only one of the
        // two can be non-zero. Reporting both would suggest a position that
        // cannot exist. `supplied` itself is assembled below, after the
        // collateral walk: collaterals belong to it too, and their composition
        // is unknown until that walk is done.
        position.borrowed = new TokenAmount[](borrowedBase > 0 ? 1 : 0);
        if (borrowedBase > 0)
            position.borrowed[0] = bridge.toTokenAmount(
                protector,
                base,
                borrowedBase
            );

        foldTokens[folded] = base;
        foldAmounts[folded++] = int256(suppliedBase) - int256(borrowedBase);

        // Collaterals live outside the base balance and are never netted.
        uint8 assetCount = IComet(comet).numAssets();
        TokenAmount[] memory collaterals = new TokenAmount[](assetCount);
        uint256 filledCollateral;
        // Comet sets thresholds PER ASSET rather than per account, so the
        // position's overall threshold is the collateral-value weighted average.
        // The weights are accumulated right here, in the single pass that calls
        // getAssetInfo anyway.
        uint256 weightedBorrowFactor;
        uint256 weightedLiquidateFactor;
        uint256 collateralUsd;
        for (uint8 a; a < assetCount; a++) {
            (
                ,
                address asset,
                ,
                ,
                uint64 borrowCollateralFactor,
                uint64 liquidateCollateralFactor,
                ,

            ) = IComet(comet).getAssetInfo(a);
            uint256 amount = IComet(comet).collateralBalanceOf(account, asset);
            if (!includeEmpty && amount == 0) continue;
            TokenAmount memory leg = bridge.toTokenAmount(
                protector,
                asset,
                amount
            );
            collaterals[filledCollateral++] = leg;
            if (amount > 0) {
                foldTokens[folded] = asset;
                foldAmounts[folded++] = int256(amount);
                collateralUsd += leg.usdValue;
                weightedBorrowFactor += leg.usdValue * borrowCollateralFactor;
                weightedLiquidateFactor +=
                    leg.usdValue *
                    liquidateCollateralFactor;
            }
        }
        assembly ("memory-safe") {
            mstore(collaterals, filledCollateral)
        }

        // Collaterals go into `supplied` alongside the base asset.
        //
        // This used to hold the base asset only, with collateral living in
        // `extra` — and a collateralised position read to the client as an
        // UNSECURED debt: empty `supplied`, non-empty `borrowed`. No data was
        // lost (collateral was counted in the fold and in health), but the
        // position list said the opposite of the facts. Aave keeps the very same
        // kind of collateral in `supplied`, and the disagreement between the two
        // modules forced the client to know which protocol it was looking at
        // before reading the field.
        //
        // The order is fixed: base asset first, then collaterals in Comet's own
        // order. The per-collateral breakdown with its factors stays in `extra`.
        uint256 suppliedCount = (suppliedBase > 0 ? 1 : 0) + filledCollateral;
        position.supplied = new TokenAmount[](suppliedCount);
        uint256 suppliedFilled;
        if (suppliedBase > 0) {
            position.supplied[suppliedFilled++] = bridge.toTokenAmount(
                protector,
                base,
                suppliedBase
            );
        }
        for (uint256 c; c < filledCollateral; c++) {
            position.supplied[suppliedFilled++] = collaterals[c];
        }

        position.kind = KIND;
        position.slot = slot;
        position.readerData = raw;
        // Interest accrues into the base balance itself, exactly as it does in an
        // aToken, so there is no separate uncollected amount to report.
        position.accrued = new TokenAmount[](0);
        position.rewards = _rewards(protector, comet, rewards, bridge);
        // Comet publishes no health factor of its own — only a boolean "still
        // collateralised". The field used to be left empty so the client would
        // not be handed an invented number. It is computed now, and it is not an
        // invention: the factors come from Comet itself
        // (`liquidateCollateralFactor`, the one it actually liquidates by), and
        // the formula is Aave's. The boolean still travels in `extra` and
        // remains the primary source.
        //
        // Comet's factors are in 1e18 while thresholds are reported in Aave's
        // basis points — hence the division by 1e14.
        position.health = collateralUsd == 0
            ? HealthInfo(false, 0, 0, 0)
            : ViewModuleLib.healthFrom(
                collateralUsd,
                ViewModuleLib.usdTotal(position.borrowed),
                weightedBorrowFactor / collateralUsd / 1e14,
                weightedLiquidateFactor / collateralUsd / 1e14
            );
        position.extra = abi.encode(
            comet,
            base,
            collaterals,
            borrowedBase == 0 ? true : _collateralized(comet, account)
        );
        nextFolded = folded;
    }

    /// @notice Which token this market pays out — the amount is the client's.
    /// @dev Compound's `getRewardOwed` is not a view: it calls `accrueAccount`,
    ///      which writes. The readable substitute would be `baseTrackingAccrued`
    ///      minus what was claimed, but that trails the true figure by whatever
    ///      accrued since the account was last touched, and closing the gap means
    ///      re-implementing Comet's index math here.
    ///
    ///      So the amount is deliberately left at zero with `onchain == false`,
    ///      which in this interface means exactly "this zero is not authoritative,
    ///      go ask". The token address is still reported, because otherwise the
    ///      client would not even know what to ask about. Reporting an
    ///      approximate amount with `onchain == true` would have been worse than
    ///      reporting nothing: it reads as a fact.
    function _rewards(
        address protector,
        address comet,
        address rewards,
        IProtectorBridge bridge
    ) private view returns (RewardAmount[] memory result) {
        if (rewards == address(0)) return new RewardAmount[](0);

        try ICometRewardsView(rewards).rewardConfig(comet) returns (
            address token,
            uint64,
            bool
        ) {
            if (token == address(0)) return new RewardAmount[](0);
            result = new RewardAmount[](1);
            result[0] = bridge.toRewardAmount(protector, token, 0, false);
        } catch {
            return new RewardAmount[](0);
        }
    }

    function _collateralized(
        address comet,
        address account
    ) private view returns (bool) {
        try IComet(comet).isBorrowCollateralized(account) returns (bool ok) {
            return ok;
        } catch {
            // Unreadable means "do not claim it is fine".
            return false;
        }
    }
}
