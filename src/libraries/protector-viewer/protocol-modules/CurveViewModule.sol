// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../../../interfaces/IERC20Extended.sol";
import {ICurveMetaRegistry} from "../../../interfaces/curve/ICurveMetaRegistry.sol";
import {IProtocolViewModule, ProtocolModuleResult, ProtocolPosition, TokenAmount, RewardAmount, IndexedBalance, HealthInfo} from "../IProtocolViewModule.sol";
import {ViewModuleLib} from "../ViewModuleLib.sol";
import {IProtectorBridge, IBridgeRegistry} from "../ProtectorBridge.sol";
import {WrappedLpLib, Venue, LibrarySpec} from "../WrappedLpLib.sol";
import {IConvexBooster, IConvexRewardPool, IConvexRewards, IConvexRewardsL2, IConvexStaker, IStakeDaoAccountant, IStakeDaoRewardVault} from "../VenueInterfaces.sol";
import {IWrappedLpReader} from "../IProtocolReaderViews.sol";

/// @notice A pool as it looks before the strategy is in it.
/// @dev `availableIn*` is answered by asking each ecosystem's own registry
///      whether it resolves an LP token for this pool. That is a fact, not a
///      guess: if Convex's registry does not know the pool, there is no Convex
///      venue to enter, and the UI should not offer one.
struct PoolInfo {
    bool exists;
    address pool;
    address lpToken;
    string lpSymbol;
    uint8 lpDecimals;
    uint256 lpTotalSupply;
    address[8] coins;
    uint256[8] balances;
    /// @dev Meta-pools hold another LP as a coin; the underlying view unrolls it,
    ///      and without it a meta-pool looks like it holds a token nobody prices.
    address[8] underlyingCoins;
    uint256[8] underlyingBalances;
    bool availableInCurve;
    bool availableInConvex;
    bool availableInStakeDao;
}

/// @notice LP with wrappers: Curve plus Convex and Stake DAO today, Balancer with
///         Aura later without touching this code.
/// @dev ONE position per pool, venues inside — not a position per venue. Moving
///      LP from a gauge into Convex changes nothing economically, but split
///      across positions it reads as "one closed, another opened", and a server
///      folding history would book a close and an open where nothing happened.
///      The pool composition is likewise derived from the TOTAL LP; split apart,
///      whoever forgets to re-add the parts shows a third of a position as whole.
///
///      The library set arrives through the constructor, so Balancer is a second
///      deployment of this same contract under the key "balancer", not an edit.
contract CurveViewModule is IProtocolViewModule {
    /// @dev Scale of the Convex L2 reward integral — the same as in the reader.
    uint256 private constant REWARD_INTEGRAL_SCALE = 1e20;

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

    bytes32 private constant KIND = bytes32("wrapped-lp");

    bytes32 public immutable MODULE_KEY;
    bytes32 public immutable FAMILY;

    string[] private LIB_NAMES;
    uint8[] private LIB_KINDS;
    uint256 private MASTER_INDEX;

    /// @dev The bridge comes first in every one of the thirteen modules, so the
    ///      deploy script never has to remember a per-module position for it.
    constructor(
        address bridge,
        bytes32 _key,
        bytes32 _family,
        LibrarySpec[] memory _libs
    ) {
        require(bridge != address(0), "Zero bridge");
        BRIDGE = IProtectorBridge(bridge);
        require(_key != bytes32(0), "Empty key");
        MODULE_KEY = _key;
        FAMILY = _family;

        bool masterSeen;
        for (uint256 i; i < _libs.length; i++) {
            LIB_NAMES.push(_libs[i].name);
            LIB_KINDS.push(_libs[i].kind);
            if (_libs[i].isMaster) {
                require(!masterSeen, "Several masters");
                MASTER_INDEX = i;
                masterSeen = true;
            }
        }
        require(masterSeen, "No master library");
    }

    function moduleKey() external view returns (bytes32) {
        return MODULE_KEY;
    }

    function moduleInfo()
        external
        pure
        returns (string memory name, string memory version)
    {
        return ("CurveViewModule", "1.2.0");
    }

    // -----------------------------------------------------------------
    //  Pools the strategy is NOT in yet
    // -----------------------------------------------------------------

    /// @notice Everything needed to show a pool before entering it.
    /// @dev The list of pools is not enumerable here — the registry answers about
    ///      a pool but does not walk them — so discovery stays with the caller,
    ///      the same boundary as V4 pools and Comet markets.
    function getPoolInfo(
        address protector,
        address pool,
        address bridgeAddress
    ) public view returns (PoolInfo memory info) {
        IProtectorBridge bridge = _bridge(bridgeAddress);
        if (pool == address(0)) return info;

        IProtectorBridge.LibraryLocation memory master = bridge.locateLibrary(
            protector,
            LIB_NAMES[MASTER_INDEX]
        );
        require(master.found, "Curve reader not found");
        address reader = bridge.configSource(master);

        ICurveMetaRegistry curve = ICurveMetaRegistry(
            _readerAddress(
                reader,
                IWrappedLpReader.CURVE_META_REGISTRY.selector,
                bridge
            )
        );
        if (address(curve) == address(0)) return info;
        info.lpToken = _lpToken(curve, pool);
        if (info.lpToken == address(0)) return info;

        info.exists = true;
        info.pool = pool;
        try IERC20Extended(info.lpToken).symbol() returns (string memory sym) {
            info.lpSymbol = sym;
        } catch {}
        try IERC20Extended(info.lpToken).decimals() returns (uint8 dec) {
            info.lpDecimals = dec;
        } catch {}
        try IERC20Extended(info.lpToken).totalSupply() returns (uint256 sup) {
            info.lpTotalSupply = sup;
        } catch {}

        try curve.get_coins(pool) returns (address[8] memory c) {
            for (uint256 i; i < 8; i++)
                info.coins[i] = ViewModuleLib.normalize(c[i]);
        } catch {}
        try curve.get_balances(pool) returns (uint256[8] memory b) {
            info.balances = b;
        } catch {}
        try curve.get_underlying_coins(pool) returns (address[8] memory c) {
            for (uint256 i; i < 8; i++)
                info.underlyingCoins[i] = ViewModuleLib.normalize(c[i]);
        } catch {}
        try curve.get_underlying_balances(pool) returns (uint256[8] memory b) {
            info.underlyingBalances = b;
        } catch {}

        info.availableInCurve = true;
        info.availableInConvex = _knownBy(
            _readerAddress(
                reader,
                IWrappedLpReader.CONVEX_META_REGISTRY.selector,
                bridge
            ),
            pool
        );
        info.availableInStakeDao = _knownBy(
            _readerAddress(
                reader,
                IWrappedLpReader.STAKEDAO_META_REGISTRY.selector,
                bridge
            ),
            pool
        );
    }

    function getPoolInfos(
        address protector,
        address[] calldata pools,
        address bridgeAddress
    ) external view returns (PoolInfo[] memory infos) {
        IProtectorBridge bridge = _bridge(bridgeAddress);
        infos = new PoolInfo[](pools.length);
        for (uint256 i; i < pools.length; i++) {
            infos[i] = getPoolInfo(protector, pools[i], address(bridge));
        }
    }

    /// @notice Address declared by the reader — via the bridge, not via a typed call.
    /// @dev This is how the other modules do it, and the difference is not cosmetic: `readerAddress`
    ///      answers with a pair «value, whether it answered», while a direct typed call on a
    ///      reader without such a getter reverts and takes the WHOLE protocol out of the snapshot.
    ///      Readers drift apart from modules more often than one would like, and the mismatch
    ///      should look like an empty field, not like «module reverted».
    function _readerAddress(
        address reader,
        bytes4 getter,
        IProtectorBridge bridge
    ) private view returns (address value) {
        (address raw, bool answered) = bridge.readerAddress(reader, getter);
        return answered ? raw : address(0);
    }

    function _knownBy(
        address registry,
        address pool
    ) private view returns (bool) {
        if (registry == address(0)) return false;
        try ICurveMetaRegistry(registry).get_lp_token(pool) returns (
            address lp
        ) {
            return lp != address(0);
        } catch {
            return false;
        }
    }

    function describe(
        address protector,
        bool includeEmpty,
        address bridgeAddress
    ) external view returns (ProtocolModuleResult memory result) {
        includeEmpty;
        IProtectorBridge bridge = _bridge(bridgeAddress);
        // A Protector keeps the reader it was deployed with. ConvexRewardsLibrary
        // before 2026-10-23 counted a sidechain pool's rewards without what its
        // next checkpoint pulls in. The current formula goes first; the previous
        // one is kept only if it is the one that reconciles.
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

    function _describeAll(
        address protector,
        IProtectorBridge bridge,
        bool legacy
    ) private view returns (ProtocolModuleResult memory result) {
        result.protocolKey = MODULE_KEY;
        result.module = address(this);
        result.ok = true;

        IProtectorBridge.LibraryLocation memory master = bridge.locateLibrary(
            protector,
            LIB_NAMES[MASTER_INDEX]
        );
        result.readerIndex = master.readerIndex;
        result.readerFound = master.found;
        if (!master.found) {
            result.matchesReader = true;
            return result;
        }

        address reader = bridge.configSource(master);
        uint8[] memory masterSlots = bridge.activeSlots(protector, master);

        // The master slot stays open even after every LP has moved into a
        // wrapper — that is the strategy's own convention, and it is what keeps
        // the pool knowable at zero free balance. Without it a fully wrapped
        // position would have to be traced back from the venue.
        address[] memory pools = new address[](masterSlots.length);
        address[] memory lpTokens = new address[](masterSlots.length);
        (address registryAddress, bool answered) = bridge.readerAddress(
            reader,
            IWrappedLpReader.CURVE_META_REGISTRY.selector
        );
        if (!answered)
            return ViewModuleLib.noConfigSource(result, "CURVE_META_REGISTRY");
        if (registryAddress == address(0))
            return ViewModuleLib.notConfigured(result, "CURVE_META_REGISTRY");
        ICurveMetaRegistry registry = ICurveMetaRegistry(registryAddress);
        for (uint256 i; i < masterSlots.length; i++) {
            bytes memory raw = bridge.slotData(
                protector,
                master,
                masterSlots[i]
            );
            if (raw.length != 32) continue;
            pools[i] = abi.decode(raw, (address));
            lpTokens[i] = _lpToken(registry, pools[i]);
        }

        uint256[] memory lpTotals;
        (result.positions, lpTotals) = _buildPositions(
            protector,
            master,
            reader,
            registry,
            masterSlots,
            pools,
            lpTokens,
            bridge,
            legacy
        );

        // Reconciliation is done against the master AND all venue libraries at once:
        // the position composition is computed over the whole LP, while the master slot holds only
        // the free part — the wrapped part is accounted for by the reader in its Convex and
        // Stake DAO slots. The bridge can compare against several libraries in one
        // call, which is exactly what is needed here.
        (
            IProtectorBridge.LibraryLocation[] memory locations,
            uint8[][] memory slotsPerLocation
        ) = _checkLocations(protector, master, masterSlots, bridge);

        (result.matchesReader, result.readerMismatch) = WrappedLpLib.crossCheck(
            bridge,
            protector,
            locations,
            slotsPerLocation,
            result.positions,
            _foldComposition(
                protector,
                address(registry),
                pools,
                lpTokens,
                lpTotals,
                bridge
            )
        );
    }

    /// @notice Position composition for RECONCILIATION — by the reader's formula, not by proportion.
    /// @dev The helper returns the balance directly by basket indexes: the same form in
    ///      which the reader computes. Here the indexes are mapped back to
    ///      addresses, because reconciliation takes «token, amount» pairs as input.
    ///      If the helper is not set, an empty result is returned and everything works as before.
    function _foldComposition(
        address protector,
        address registry,
        address[] memory pools,
        address[] memory lpTokens,
        uint256[] memory lpTotals,
        IProtectorBridge bridge
    ) private view returns (TokenAmount[][] memory composition) {
        composition = new TokenAmount[][](pools.length);
        IProtectorBridge.BasketToken[] memory basket = bridge.basketTokens(
            protector
        );
        for (uint256 i; i < pools.length; i++) {
            if (pools[i] == address(0) || lpTotals[i] == 0) continue;
            uint256[] memory folded;
            // Via the bridge, not directly: the formula calls the protector, and
            // only the bridge has the right to know it. An empty answer is the normal
            // state «valuation not connected», and then the composition is computed by
            // proportion, as before the change. try/catch is also needed because
            // the client may name an OLD bridge that does not have this method.
            try
                bridge.curveFold(
                    protector,
                    registry,
                    pools[i],
                    lpTokens[i],
                    lpTotals[i]
                )
            returns (uint256[] memory amounts) {
                folded = amounts;
            } catch {
                continue;
            }
            if (folded.length == 0) continue;
            uint256 count;
            for (uint256 j; j < folded.length; j++) if (folded[j] != 0) count++;
            TokenAmount[] memory row = new TokenAmount[](count);
            uint256 filled;
            for (uint256 j; j < folded.length && j < basket.length; j++) {
                if (folded[j] == 0) continue;
                row[filled].token = basket[j].token;
                row[filled++].amount = folded[j];
            }
            assembly ("memory-safe") {
                mstore(row, filled)
            }
            composition[i] = row;
        }
    }

    function _buildPositions(
        address protector,
        IProtectorBridge.LibraryLocation memory master,
        address reader,
        ICurveMetaRegistry registry,
        uint8[] memory masterSlots,
        address[] memory pools,
        address[] memory lpTokens,
        IProtectorBridge bridge,
        bool legacy
    )
        private
        view
        returns (ProtocolPosition[] memory positions, uint256[] memory lpTotals)
    {
        positions = new ProtocolPosition[](masterSlots.length);
        lpTotals = new uint256[](masterSlots.length);

        for (uint256 i; i < masterSlots.length; i++) {
            if (pools[i] == address(0)) continue;

            Venue[] memory venues = _collectVenues(
                protector,
                reader,
                lpTokens[i],
                bridge,
                legacy
            );

            address[8] memory coins;
            uint256[8] memory balances;
            try registry.get_coins(pools[i]) returns (address[8] memory c) {
                coins = c;
            } catch {}
            try registry.get_balances(pools[i]) returns (uint256[8] memory b) {
                balances = b;
            } catch {}

            lpTotals[i] = WrappedLpLib.totalLp(venues);
            positions[i] = WrappedLpLib.assemble(
                bridge,
                protector,
                KIND,
                FAMILY,
                masterSlots[i],
                bridge.slotData(protector, master, masterSlots[i]),
                pools[i],
                lpTokens[i],
                coins,
                balances,
                venues
            );
        }
    }

    /// @dev Free LP is a venue too, and it comes from nowhere but `balanceOf` —
    ///      it occupies no slot at all, so a slot-driven walk would miss it.
    /**
     * @notice Master plus every venue library, with the slots each of them
     *         actually uses.
     * @dev A library that this deployment does not have is skipped rather than
     *      passed with an empty slot list: the reader would be asked about a
     *      range it does not host.
     */
    function _checkLocations(
        address protector,
        IProtectorBridge.LibraryLocation memory master,
        uint8[] memory masterSlots,
        IProtectorBridge bridge
    )
        private
        view
        returns (
            IProtectorBridge.LibraryLocation[] memory locations,
            uint8[][] memory slotsPerLocation
        )
    {
        IProtectorBridge.LibraryLocation[]
            memory buffer = new IProtectorBridge.LibraryLocation[](
                LIB_NAMES.length + 1
            );
        uint8[][] memory slotBuffer = new uint8[][](LIB_NAMES.length + 1);
        buffer[0] = master;
        slotBuffer[0] = masterSlots;
        uint256 filled = 1;

        for (uint256 i; i < LIB_NAMES.length; i++) {
            if (i == MASTER_INDEX) continue;
            IProtectorBridge.LibraryLocation memory loc = bridge.locateLibrary(
                protector,
                LIB_NAMES[i]
            );
            if (!loc.found) continue;
            buffer[filled] = loc;
            slotBuffer[filled++] = bridge.activeSlots(protector, loc);
        }

        assembly ("memory-safe") {
            mstore(buffer, filled)
            mstore(slotBuffer, filled)
        }
        return (buffer, slotBuffer);
    }

    /// @notice Whether a venue with this contract has already been collected.
    /// @dev The key is the venue address, not the slot: two different protector slots
    ///      describe the same stake, and it is the address that links them.
    function _hasVenue(
        Venue[] memory buffer,
        uint256 filled,
        address venueContract
    ) private pure returns (bool) {
        for (uint256 i; i < filled; i++)
            if (buffer[i].venueContract == venueContract) return true;
        return false;
    }

    function _collectVenues(
        address protector,
        address reader,
        address lpToken,
        IProtectorBridge bridge,
        bool legacy
    ) private view returns (Venue[] memory venues) {
        Venue[] memory buffer = new Venue[](LIB_NAMES.length + 1);
        uint256 filled;

        (Venue memory free, bool hasFree) = WrappedLpLib.freeVenue(
            protector,
            lpToken
        );
        if (hasFree) buffer[filled++] = free;

        for (uint256 i; i < LIB_NAMES.length; i++) {
            if (i == MASTER_INDEX) continue;
            IProtectorBridge.LibraryLocation memory loc = bridge.locateLibrary(
                protector,
                LIB_NAMES[i]
            );
            if (!loc.found) continue;

            uint8[] memory slots = bridge.activeSlots(protector, loc);
            for (uint256 sIdx; sIdx < slots.length; sIdx++) {
                bytes memory raw = bridge.slotData(protector, loc, slots[sIdx]);
                if (raw.length != 32) continue;

                Venue memory venue = _resolveVenue(
                    protector,
                    reader,
                    LIB_KINDS[i],
                    slots[sIdx],
                    raw,
                    bridge
                );
                // Attach only when the venue provably holds THIS pool's LP.
                // Guessing the link would quietly merge slices of different
                // pools into one position, and nothing would revert.
                if (venue.lpAmount == 0 || venue.venueContract == address(0))
                    continue;
                if (_venueLpToken(reader, venue, bridge) != lpToken) continue;
                // The same Convex pool arrives TWICE: the deposit slot
                // (payload — pid) and the rewards slot (payload — pool address)
                // resolve to the same reward pool, and both have `lpAmount`
                // equal to the same `balanceOf`. Adding them gave exactly
                // a double position — both in the fold and in the client's display.
                //
                // The second instance is dropped entirely rather than zeroed on
                // LP: the rewards of both are also the same (`_venueRewards`
                // depends only on the pool address), and once rewards
                // started going into the fold, a twin kept «only for the rewards»
                // would double them instead. The reader counts the same thing
                // once: LP — by the deposit library, rewards — by the rewards library.
                if (_hasVenue(buffer, filled, venue.venueContract)) continue;

                venue.rewards = _venueRewards(protector, venue, reader, bridge, legacy);
                buffer[filled++] = venue;
            }
        }

        venues = new Venue[](filled);
        for (uint256 i; i < filled; i++) venues[i] = buffer[i];
    }

    function _resolveVenue(
        address protector,
        address reader,
        uint8 kind,
        uint8 slot,
        bytes memory raw,
        IProtectorBridge bridge
    ) private view returns (Venue memory venue) {
        venue.kind = kind;
        venue.slot = slot;

        if (kind == 2) {
            // Convex arrives two ways: a deposit slot holds the pid, a rewards
            // slot holds the reward pool. Both end up at the same Booster entry.
            uint256 word = abi.decode(raw, (uint256));
            if (
                word <= type(uint160).max &&
                word > 0 &&
                address(uint160(word)).code.length > 0
            ) {
                venue.venueContract = address(uint160(word));
                venue.pid = _convexPid(venue.venueContract);
                venue.lpAmount = IConvexRewardPool(venue.venueContract)
                    .balanceOf(address(protector));
            } else {
                venue.pid = word;
                (, address crvRewards) = _convexPoolInfo(reader, word, bridge);
                venue.venueContract = crvRewards;
                if (crvRewards != address(0))
                    venue.lpAmount = IConvexRewardPool(crvRewards).balanceOf(
                        address(protector)
                    );
            }
            venue.shares = venue.lpAmount;
        } else if (kind == 3) {
            address vault = abi.decode(raw, (address));
            venue.venueContract = vault;
            venue.accountant = _readerAddress(
                reader,
                IWrappedLpReader.STAKEDAO_ACCOUNTANT.selector,
                bridge
            );
            venue.shares = IStakeDaoRewardVault(vault).balanceOf(
                address(protector)
            );
            venue.lpAmount = venue.shares == 0
                ? 0
                : IStakeDaoRewardVault(vault).convertToAssets(venue.shares);
        } else {
            address gauge = abi.decode(raw, (address));
            venue.venueContract = gauge;
            venue.lpAmount = IERC20Extended(gauge).balanceOf(
                address(protector)
            );
            venue.shares = venue.lpAmount;
        }
    }

    /// @notice Claimable payout of one venue.
    /// @dev Convex is read outright: `rewardToken` and `earned` are both views.
    ///      Stake DAO reports only the token — its accountant publishes
    ///      REWARD_TOKEN, but the pending amount is not exposed by any view in
    ///      the interfaces we have, and `claim` writes. So the token comes back
    ///      with amount zero and `onchain == false`, which in this interface
    ///      means "this zero is not authoritative, go ask" — the same call made
    ///      for Compound. A Curve gauge is left without rewards entirely: the
    ///      amount is reachable via claimable_tokens, but the token address is
    ///      not, and a payout with no token is of no use to anyone.
    function _venueRewards(
        address protector,
        Venue memory venue,
        address reader,
        IProtectorBridge bridge,
        bool legacy
    ) private view returns (RewardAmount[] memory rewards) {
        if (venue.kind == 2 && venue.venueContract != address(0)) {
            return
                _convexRewards(protector, venue.venueContract, reader, bridge, legacy);
        }

        if (venue.kind == 3 && venue.accountant != address(0)) {
            try IStakeDaoAccountant(venue.accountant).REWARD_TOKEN() returns (
                address token
            ) {
                if (token == address(0)) return new RewardAmount[](0);
                rewards = new RewardAmount[](1);
                rewards[0] = bridge.toRewardAmount(
                    protector,
                    token,
                    _stakeDaoClaimable(protector, venue),
                    true
                );
                return rewards;
            } catch {
                return new RewardAmount[](0);
            }
        }

        return new RewardAmount[](0);
    }

    /// @notice Accrued Stake DAO reward — by the same formula as the reader's.
    /// @dev Copy of `stakeDAOVaultLibrary` (:77-84): `pending_rewards` plus
    ///      the integral increment on the user's share. The order of operations and
    ///      the division are kept verbatim — reconciliation uses strict comparison, and
    ///      a one-wei mismatch costs exactly as much as a mismatch
    ///      of a hundred CRV.
    ///
    ///      Everything is in try/catch: an accountant of a different version must not take
    ///      the whole strategy snapshot down with it.
    function _stakeDaoClaimable(
        address protector,
        Venue memory venue
    ) private view returns (uint256 claimable) {
        IStakeDaoAccountant accountant = IStakeDaoAccountant(venue.accountant);
        uint128 userBalance;
        uint256 userIntegral;
        uint256 pending;
        try accountant.accounts(venue.venueContract, protector) returns (
            uint128 balance,
            uint256 integral,
            uint256 pendingRewards
        ) {
            userBalance = balance;
            userIntegral = integral;
            pending = pendingRewards;
        } catch {
            return 0;
        }

        uint256 vaultIntegral;
        try accountant.vaults(venue.venueContract) returns (
            uint256 integral,
            uint128,
            uint128,
            uint128,
            uint128,
            uint128,
            uint128
        ) {
            vaultIntegral = integral;
        } catch {
            return 0;
        }

        uint256 scale;
        try accountant.SCALING_FACTOR() returns (uint128 factor) {
            scale = uint256(factor);
        } catch {
            return 0;
        }
        if (scale == 0 || vaultIntegral < userIntegral) return pending;

        return
            pending +
            ((vaultIntegral - userIntegral) * uint256(userBalance)) /
            scale;
    }

    /// @dev Two shapes, and the base reward is only the first of several.
    ///      L1 pools expose rewardToken/earned plus extraRewards — CVX and any
    ///      incentive token live in the extras, and reporting only the base one
    ///      would understate the payout without saying so. L2 pools expose a
    ///      reward list with claimable_reward instead; that value is a stored
    ///      mapping updated at checkpoint, so it is marked NOT authoritative
    ///      rather than passed off as the live figure.

    /// @notice Reward of a Convex L2 pool as the reader computes it.
    /// @dev `claimable_reward` is the stored checkpoint; it lags the actual value by everything
    ///      that has accrued since the last update. The reader
    ///      (`convexRewardsLibrary.addTokenBalances`) completes the live integral:
    ///      it adds `(bal − remaining)·1e20 / totalSupply` to the stored one, and for
    ///      the zero slot — always CRV — it first deducts the platform
    ///      fee. The formula is repeated step by step, including the order of divisions: reconciliation
    ///      is strict, and a wei of mismatch costs as much as a thousand CRV.
    function _convexL2Amount(
        address protector,
        address pool,
        address reader,
        uint256 index,
        address token,
        IProtectorBridge bridge,
        uint256 incoming
    ) private view returns (uint256 amount) {
        uint256 integral;
        uint256 remaining;
        try IConvexRewardsL2(pool).rewards(index) returns (
            address,
            uint256 storedIntegral,
            uint256 storedRemaining
        ) {
            integral = storedIntegral;
            remaining = storedRemaining;
        } catch {
            return 0;
        }
        try
            IConvexRewardsL2(pool).claimable_reward(token, address(protector))
        returns (uint256 checkpointed) {
            amount = checkpointed;
        } catch {}

        uint256 supply;
        uint256 staked;
        try IConvexRewardsL2(pool).totalSupply() returns (uint256 total) {
            supply = total;
        } catch {
            return amount;
        }
        try IConvexRewardsL2(pool).balanceOf(address(protector)) returns (
            uint256 balance
        ) {
            staked = balance;
        } catch {
            return amount;
        }
        if (staked == 0) return amount;

        // Live integral: the stored one plus what arrived at the pool after
        // the last checkpoint. If nothing arrived, the integral stays
        // the stored one — and that is NOT a reason to stop: it may still be
        // ahead of the user's, and then the user's share is non-zero even though
        // `claimable_reward` is still zero. This exact case occurred on a live
        // strategy: the integral difference gave 7 412 442 099 595 CRV that
        // the module did not see.
        uint256 current = integral;
        if (supply != 0) {
            uint256 balanceOnPool;
            try IERC20Extended(token).balanceOf(pool) returns (uint256 held) {
                balanceOnPool = held;
            } catch {
                balanceOnPool = 0;
            }
            balanceOnPool += incoming;
            if (balanceOnPool > remaining) {
                if (index == 0) {
                    address booster = _readerAddress(
                        reader,
                        IWrappedLpReader.CONVEX_BOOSTER.selector,
                        bridge
                    );
                    if (booster != address(0)) {
                        try
                            IConvexStaker(booster).calculatePlatformFees(
                                balanceOnPool - remaining
                            )
                        returns (uint256 fee) {
                            balanceOnPool -= fee;
                        } catch {}
                    }
                }
                if (balanceOnPool > remaining)
                    current =
                        integral +
                        ((balanceOnPool - remaining) * REWARD_INTEGRAL_SCALE) /
                        supply;
            }
        }

        uint256 userIntegral;
        try
            IConvexRewardsL2(pool).reward_integral_for(
                token,
                address(protector)
            )
        returns (uint256 stored) {
            userIntegral = stored;
        } catch {
            return amount;
        }
        if (current > userIntegral)
            amount +=
                (staked * (current - userIntegral)) /
                REWARD_INTEGRAL_SCALE;
    }

    function _convexRewards(
        address protector,
        address pool,
        address reader,
        IProtectorBridge bridge,
        bool legacy
    ) private view returns (RewardAmount[] memory rewards) {
        try IConvexRewards(pool).rewardToken() returns (address base) {
            if (base == address(0)) return new RewardAmount[](0);

            uint256 extras;
            try IConvexRewards(pool).extraRewardsLength() returns (uint256 n) {
                extras = n;
            } catch {}

            rewards = new RewardAmount[](1 + extras);
            uint256 earned;
            try IConvexRewards(pool).earned(address(protector)) returns (
                uint256 amount
            ) {
                earned = amount;
            } catch {}
            rewards[0] = bridge.toRewardAmount(protector, base, earned, true);

            uint256 filled = 1;
            for (uint256 i; i < extras; i++) {
                try IConvexRewards(pool).extraRewards(i) returns (
                    address extra
                ) {
                    if (extra == address(0)) continue;
                    uint256 extraEarned;
                    try
                        IConvexRewards(extra).earned(address(protector))
                    returns (uint256 amount) {
                        extraEarned = amount;
                    } catch {}
                    address extraToken;
                    try IConvexRewards(extra).rewardToken() returns (
                        address t
                    ) {
                        extraToken = t;
                    } catch {}
                    if (extraToken == address(0)) continue;
                    rewards[filled++] = bridge.toRewardAmount(
                        protector,
                        extraToken,
                        extraEarned,
                        true
                    );
                } catch {}
            }
            assembly ("memory-safe") {
                mstore(rewards, filled)
            }
            return rewards;
        } catch {}

        // L2 shape.
        uint256 count;
        try IConvexRewardsL2(pool).rewardLength() returns (uint256 n) {
            count = n;
        } catch {
            return new RewardAmount[](0);
        }
        rewards = new RewardAmount[](count);
        uint256 got;
        // What the pool's next checkpoint pulls in, per reward index — the
        // current reader adds it to the live integral (ConvexRewardsLibrary
        // after 2026-10-23). The replay lives in the Curve helper behind the
        // bridge: it is long, and it is the reader's own code, not a module's.
        // Empty means «not counted»: the legacy reader, or no helper.
        uint256[] memory incoming;
        if (!legacy)
            incoming = bridge.curveConvexIncoming(
                pool,
                _readerAddress(
                    reader,
                    IWrappedLpReader.CONVEX_BOOSTER.selector,
                    bridge
                )
            );
        for (uint256 i; i < count; i++) {
            try IConvexRewardsL2(pool).rewards(i) returns (
                address token,
                uint256,
                uint256
            ) {
                if (token == address(0)) continue;
                // The live sum, not the stored checkpoint: the reader holds
                // exactly it in the balance, and while the module read only
                // `claimable_reward`, reconciliation diverged by everything that accrued
                // since the last checkpoint.
                rewards[got++] = bridge.toRewardAmount(
                    protector,
                    token,
                    _convexL2Amount(
                        protector,
                        pool,
                        reader,
                        i,
                        token,
                        bridge,
                        i < incoming.length ? incoming[i] : 0
                    ),
                    true
                );
            } catch {}
        }
        assembly ("memory-safe") {
            mstore(rewards, got)
        }
    }

    function _venueLpToken(
        address reader,
        Venue memory venue,
        IProtectorBridge bridge
    ) private view returns (address) {
        if (venue.kind == 2) {
            (address lptoken, ) = _convexPoolInfo(reader, venue.pid, bridge);
            return lptoken;
        }
        if (venue.kind == 3) {
            try IStakeDaoRewardVault(venue.venueContract).asset() returns (
                address asset
            ) {
                return asset;
            } catch {
                return address(0);
            }
        }
        return address(0);
    }

    /**
     * @notice Booster entry for a pid, whichever Booster this chain has.
     * @dev Convex publishes DIFFERENT structs on L1 and on the L2 deployments,
     *      and the difference is not cosmetic:
     *
     *        L1 (6 words): lptoken, token, gauge, crvRewards, stash, shutdown
     *        L2 (5 words): lptoken, gauge, rewards, shutdown, factory
     *
     *      The reward pool therefore sits at index 3 on L1 and at index 2 on
     *      L2 — and a typed call declared for one layout does not merely read
     *      the wrong field on the other: decoding six words out of five
     *      overruns the buffer and reverts WITHOUT any reason data, taking the
     *      whole `describe` with it. That is exactly what Curve on Arbitrum did
     *      (pid 33, Booster 0xF403C135…AE31, poolInfo returns five words).
     *
     *      So the call is made raw and decoded by length. A shorter or absent
     *      answer yields zero addresses, and the caller treats the venue as
     *      unresolved rather than guessing.
     */
    function _convexPoolInfo(
        address reader,
        uint256 pid,
        IProtectorBridge bridge
    ) private view returns (address lptoken, address crvRewards) {
        address booster = _readerAddress(
            reader,
            IWrappedLpReader.CONVEX_BOOSTER.selector,
            bridge
        );
        if (booster == address(0)) return (address(0), address(0));
        (bool answered, bytes memory data) = booster.staticcall(
            abi.encodeWithSelector(IConvexBooster.poolInfo.selector, pid)
        );
        if (!answered) return (address(0), address(0));
        if (data.length >= 192) {
            (lptoken, , , crvRewards, , ) = abi.decode(
                data,
                (address, address, address, address, address, bool)
            );
        } else if (data.length >= 160) {
            (lptoken, , crvRewards, , ) = abi.decode(
                data,
                (address, address, address, bool, address)
            );
        }
    }

    function _convexPid(address rewardPool) private view returns (uint256) {
        try IConvexRewardPool(rewardPool).pid() returns (uint256 id) {
            return id;
        } catch {
            try IConvexRewardPool(rewardPool).convexPoolId() returns (
                uint256 id
            ) {
                return id;
            } catch {
                return type(uint256).max;
            }
        }
    }

    function _lpToken(
        ICurveMetaRegistry registry,
        address pool
    ) private view returns (address) {
        if (pool == address(0)) return address(0);
        try registry.get_lp_token(pool) returns (address lp) {
            // Newer Curve pools ARE their own LP token, and the registry answers
            // with zero for them rather than failing.
            return lp == address(0) ? pool : lp;
        } catch {
            return pool;
        }
    }
}
