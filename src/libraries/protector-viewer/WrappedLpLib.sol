// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../../interfaces/IERC20Extended.sol";
import {ProtocolPosition, TokenAmount, RewardAmount, IndexedBalance, HealthInfo} from "./IProtocolViewModule.sol";
import {ViewModuleLib} from "./ViewModuleLib.sol";
import {IProtectorBridge} from "./ProtectorBridge.sol";

/// @notice Where a slice of LP is parked.
/// @dev `rewards` belong to the venue, not to the pool: the same LP earns CRV in
///      a Curve gauge, CRV plus CVX in Convex and something else again in Stake
///      DAO. Hanging them off the position would lose which venue owes what.
struct Venue {
    uint8 kind; // 0 free, 1 gauge, 2 convex, 3 stakedao, 4 aura
    uint8 slot;
    address venueContract;
    uint256 pid;
    address accountant;
    uint256 lpAmount;
    uint256 shares;
    RewardAmount[] rewards;
}

/// @notice Which library plays which role for a deployment.
struct LibrarySpec {
    string name;
    uint8 kind;
    /// @dev The master owns the position: its slot holds the pool, and with it
    ///      the identity. Venues only say where the LP sits.
    bool isMaster;
}

/// @notice Everything about LP-with-wrappers that is NOT protocol-specific.
/// @dev Split out before Balancer exists rather than after, while the boundary
///      is still visible on one example. What lives here is the shape: one
///      position per pool, venues inside, composition from total LP, and the
///      cross-check against the master's slots. What stays in a module is
///      resolution — how to get from a slot to a pool, from a venue to its LP
///      token, and from a venue to its rewards. Those differ per protocol and
///      cannot be shared without inventing a lowest common denominator that
///      fits neither.
library WrappedLpLib {
    /// @notice Loose LP as a venue.
    /// @dev It occupies no slot at all — a slot-driven walk would simply miss it,
    ///      and the position would silently understate by whatever is not staked.
    function freeVenue(
        address protector,
        address lpToken
    ) internal view returns (Venue memory venue, bool present) {
        if (lpToken == address(0)) return (venue, false);
        uint256 free = IERC20Extended(lpToken).balanceOf(address(protector));
        if (free == 0) return (venue, false);
        venue.kind = 0;
        venue.lpAmount = free;
        // Loose LP earns nothing by definition: it is not staked anywhere.
        venue.rewards = new RewardAmount[](0);
        return (venue, true);
    }

    function totalLp(
        Venue[] memory venues
    ) internal pure returns (uint256 total) {
        for (uint256 i; i < venues.length; i++) total += venues[i].lpAmount;
    }

    /// @notice Builds the position from an already-resolved pool and its venues.
    /// @param coins Pool tokens, zero-padded as the registries return them.
    /// @param balances Pool balances aligned with `coins`.
    /// @dev The bridge is passed in rather than taken from a constant: this
    ///      library is inlined into the module, and it is the module that knows
    ///      the bridge address.
    function assemble(
        IProtectorBridge bridge,
        address protector,
        bytes32 kind,
        bytes32 family,
        uint8 slot,
        bytes memory readerData,
        address pool,
        address lpToken,
        address[8] memory coins,
        uint256[8] memory balances,
        Venue[] memory venues
    ) internal view returns (ProtocolPosition memory position) {
        position.kind = kind;
        position.slot = slot;
        position.readerData = readerData;
        position.borrowed = new TokenAmount[](0);
        // Trading fees are paid into the pool itself, so an LP claim simply
        // grows. There is no separate uncollected amount — the same call made
        // for an aToken and for a V2 pair.
        position.accrued = new TokenAmount[](0);
        // Rewards live on the venues, while there is one position per pool. Previously they
        // stayed only inside `extra`, and the position went out with an empty
        // array: the client saw zero where the reader holds a real amount in its
        // balance, and the cross-check had nothing to add up. We collect them here — one
        // entry per venue, the per-venue breakdown stays in `extra`.
        uint256 rewardCount;
        for (uint256 i; i < venues.length; i++)
            rewardCount += venues[i].rewards.length;
        RewardAmount[] memory allRewards = new RewardAmount[](rewardCount);
        uint256 rewardFilled;
        for (uint256 i; i < venues.length; i++)
            for (uint256 j; j < venues[i].rewards.length; j++)
                allRewards[rewardFilled++] = venues[i].rewards[j];
        position.rewards = allRewards;
        position.health = HealthInfo(false, 0, 0, 0);

        uint256 lpTotal = totalLp(venues);
        uint256 supply = lpToken == address(0)
            ? 0
            : IERC20Extended(lpToken).totalSupply();

        TokenAmount[] memory supplied = new TokenAmount[](8);
        uint256 filled;
        for (uint256 i; i < 8; i++) {
            if (coins[i] == address(0)) continue;
            // Composition follows the TOTAL LP across every venue. That is the
            // whole reason the venues live inside one position instead of
            // becoming positions of their own.
            uint256 amount = supply == 0 ? 0 : (balances[i] * lpTotal) / supply;
            supplied[filled++] = bridge.toTokenAmount(
                protector,
                coins[i],
                amount
            );
        }
        assembly ("memory-safe") {
            mstore(supplied, filled)
        }
        position.supplied = supplied;
        position.extra = abi.encode(
            family,
            pool,
            lpToken,
            lpTotal,
            supply,
            venues
        );
    }

    /// @notice Cross-check of every assembled position against the reader.
    /// @dev Compared against the master AND every venue library at once, which
    ///      is the only comparison that is like for like. The position's
    ///      composition is derived from the TOTAL LP — free plus whatever sits
    ///      in a gauge, in Convex or in Stake DAO — while the master slot holds
    ///      the free part alone; the wrapped part is accounted by the reader in
    ///      the venue libraries' own slots. Comparing the whole against that one
    ///      part made every wrapped position disagree by exactly the wrapped
    ///      share: on a live Arbitrum position the reader answered 34.6% of the
    ///      module's figure, and 34.6% was precisely the free LP's share of the
    ///      total. A check that fires on a healthy position stops being read at
    ///      all — and this one exists to verify the readers.
    ///
    ///      Double counting is not a risk here: the master and the venue
    ///      libraries describe DIFFERENT parts of the same LP, and their sum is
    ///      the total the module reports. It would only appear if a venue's LP
    ///      were also counted in the master's own slot, which no reader does.
    /// @param foldOverride The position's composition for the CROSS-CHECK, computed by the caller.
    ///        An empty element means the position's `supplied` is used, as before. A non-empty one
    ///        is needed where the reader computes the composition differently from what is shown
    ///        to the user: for the Curve family it rescales the legs from the invariant, and
    ///        the cross-check must compare against that number, while the proportional one is shown,
    ///        because that is exactly what the user can withdraw.
    function crossCheck(
        IProtectorBridge bridge,
        address protector,
        IProtectorBridge.LibraryLocation[] memory locations,
        uint8[][] memory slotsPerLocation,
        ProtocolPosition[] memory positions,
        TokenAmount[][] memory foldOverride
    ) internal view returns (bool matches, IndexedBalance[] memory mismatch) {
        uint256 total;
        for (uint256 i; i < positions.length; i++) {
            total += (i < foldOverride.length && foldOverride[i].length != 0)
                ? foldOverride[i].length
                : positions[i].supplied.length;
            // A reward that the READER holds in its balance must end up in the fold:
            // otherwise the cross-check reports as a mismatch exactly what the reader computes
            // correctly. The `onchain` flag is precisely the "the reader sees this" marker:
            // Merkls and other offchain payouts stay out, as before.
            for (uint256 j; j < positions[i].rewards.length; j++)
                if (positions[i].rewards[j].onchain) total++;
        }

        address[] memory tokens = new address[](total);
        int256[] memory amounts = new int256[](total);
        uint256 filled;
        for (uint256 i; i < positions.length; i++) {
            TokenAmount[] memory composition = (i < foldOverride.length &&
                foldOverride[i].length != 0)
                ? foldOverride[i]
                : positions[i].supplied;
            for (uint256 j; j < composition.length; j++) {
                tokens[filled] = composition[j].token;
                amounts[filled++] = int256(composition[j].amount);
            }
            for (uint256 j; j < positions[i].rewards.length; j++) {
                if (!positions[i].rewards[j].onchain) continue;
                tokens[filled] = positions[i].rewards[j].amount.token;
                amounts[filled++] = int256(
                    positions[i].rewards[j].amount.amount
                );
            }
        }

        (matches, mismatch) = bridge.compareWithReaders(
            protector,
            locations,
            slotsPerLocation,
            bridge.foldToIndexes(protector, tokens, amounts)
        );
        return _dropRoundingDust(matches, mismatch, slotsPerLocation);
    }

    /**
     * @notice Drops a difference that can only be integer rounding.
     * @dev The module divides ONCE, over the total LP; the reader divides per
     *      slot and floors each one. A sum of N floors can fall short of the
     *      floor of the sum by at most N - 1 units — that is arithmetic, not a
     *      tolerance picked to make a test pass. On the live Arbitrum position
     *      the leftovers were exactly 2 and 1 units across three slots.
     *
     *      Anything above that bound is kept: a real disagreement with a reader
     *      is never a couple of wei, and hiding it would defeat the check.
     */
    function _dropRoundingDust(
        bool matches,
        IndexedBalance[] memory mismatch,
        uint8[][] memory slotsPerLocation
    ) private pure returns (bool, IndexedBalance[] memory) {
        if (matches) return (matches, mismatch);

        uint256 slotCount;
        for (uint256 i; i < slotsPerLocation.length; i++)
            slotCount += slotsPerLocation[i].length;
        if (slotCount < 2) return (matches, mismatch);
        int256 bound = int256(slotCount - 1);

        IndexedBalance[] memory kept = new IndexedBalance[](mismatch.length);
        uint256 filled;
        for (uint256 i; i < mismatch.length; i++) {
            int256 amount = mismatch[i].amount;
            if (amount <= bound && amount >= -bound) continue;
            kept[filled++] = mismatch[i];
        }
        assembly ("memory-safe") {
            mstore(kept, filled)
        }
        return (filled == 0, kept);
    }
}
