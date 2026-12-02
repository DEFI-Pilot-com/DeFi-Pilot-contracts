// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {INonfungiblePositionManager} from "../../../interfaces/aerodrome/INonfungiblePositionManager.sol";
import {PositionValue} from "../../../interfaces/aerodrome/libraries/PositionValue.sol";
import {IProtocolViewModule, ProtocolModuleResult, ProtocolPosition, TokenAmount, RewardAmount, IndexedBalance, HealthInfo} from "../IProtocolViewModule.sol";
import {ViewModuleLib} from "../ViewModuleLib.sol";
import {IProtectorBridge, IBridgeRegistry} from "../ProtectorBridge.sol";
import {IAerodromeReader} from "../IProtocolReaderViews.sol";
import {IAerodromeCLFactory, IAerodromeCLPool} from "../../../interfaces/aerodrome/IAerodromeSlipstreamView.sol";
import {IAerodromeGauge} from "../../../interfaces/aerodrome/IAerodromeGauge.sol";

struct PoolState {
    bool exists;
    address pool;
    address token0;
    address token1;
    uint24 fee;
    int24 tickSpacing;
    uint160 sqrtPriceX96;
    int24 tick;
    uint128 liquidity;
    address gauge;
}

struct PositionState {
    bool exists;
    address owner;
    bool staked;
    address gauge;
    address token0;
    address token1;
    int24 tickSpacing;
    int24 tickLower;
    int24 tickUpper;
    uint128 liquidity;
    uint256 principal0;
    uint256 principal1;
    uint256 fees0;
    uint256 fees1;
    uint256 earnedAero;
    uint160 sqrtPriceX96;
    int24 currentTick;
    bool inRange;
}

/// @notice Aerodrome Slipstream positions.
/// @dev Two things here are not shared with Uniswap V3, and both have bitten us.
///
///      1. Pools are addressed by tick spacing, not by a fee tier.
///
///      2. A position staked in a CLGauge earns NO swap fees — emissions replace
///         them. The fee-growth formula still returns a number for such a
///         position, and that number is phantom income. This module reports zero
///         accrued while staked and puts the real payout in `rewards` instead.
contract AerodromeViewModule is IProtocolViewModule {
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

    bytes32 private constant KEY = bytes32("aerodrome");
    bytes32 private constant KIND = bytes32("cl");
    string private constant LIBRARY_NAME = "AerodromeLibrary";

    function moduleKey() external pure returns (bytes32) {
        return KEY;
    }

    function moduleInfo()
        external
        pure
        returns (string memory name, string memory version)
    {
        return ("AerodromeViewModule", "1.1.0");
    }

    /// @notice Addresses of generation zero — compatibility with old calls.
    function addresses(
        address protector,
        address bridgeAddress
    )
        public
        view
        returns (
            INonfungiblePositionManager manager,
            IAerodromeCLFactory factory
        )
    {
        return addressesAt(protector, bridgeAddress, 0);
    }

    /// @notice Addresses of a specific Slipstream generation (0 — the original, 1 and 2 — the new ones).
    function addressesAt(
        address protector,
        address bridgeAddress,
        uint8 generation
    )
        public
        view
        returns (
            INonfungiblePositionManager manager,
            IAerodromeCLFactory factory
        )
    {
        IProtectorBridge bridge = _bridge(bridgeAddress);
        IProtectorBridge.LibraryLocation memory location = bridge.locateLibrary(
            protector,
            LIBRARY_NAME
        );
        require(location.found, "Aerodrome reader not found");
        bool answered;
        (manager, factory, answered) = _addressesAt(
            location,
            bridge,
            generation
        );
        require(answered, "Aerodrome reader does not expose addresses");
    }

    /// @notice How many Slipstream generations this module knows.
    /// @dev The generation number comes from the protector slot and serves as the index here as well.
    uint8 internal constant GENERATIONS = 3;

    /// @dev Three address pairs read in a single pass. Re-reading them per slot
    ///      would mean repeating `configSource` and `readerAddress` for every position.
    struct Generations {
        INonfungiblePositionManager[GENERATIONS] managers;
        IAerodromeCLFactory[GENERATIONS] factories;
        bool[GENERATIONS] answered;
    }

    function _addresses(
        IProtectorBridge.LibraryLocation memory location,
        IProtectorBridge bridge
    )
        private
        view
        returns (
            INonfungiblePositionManager manager,
            IAerodromeCLFactory factory,
            bool answered
        )
    {
        return _addressesAt(location, bridge, 0);
    }

    /// @notice The "NFPM + factory" pair of a specific generation.
    /// @dev `answered == false` means "the reader does not expose such a getter". For generation
    ///      zero this is a real problem (the reader is not about Aerodrome at all); for the first and
    ///      second it is just an old reader, and the whole protocol must not be buried because of it.
    function _addressesAt(
        IProtectorBridge.LibraryLocation memory location,
        IProtectorBridge bridge,
        uint8 generation
    )
        private
        view
        returns (
            INonfungiblePositionManager manager,
            IAerodromeCLFactory factory,
            bool answered
        )
    {
        if (generation >= GENERATIONS) return (manager, factory, false);
        // The protocol addresses do not necessarily live on the contract the
        // Protector points at: behind a forwarding wrapper they sit in its
        // implementation.
        address source = bridge.configSource(location);
        bytes4 managerSelector = generation == 0
            ? IAerodromeReader.AERODROME_NONFUNGIBLE_POSITION_MANAGER.selector
            : generation == 1
            ? IAerodromeReader
                .AERODROME_NONFUNGIBLE_POSITION_MANAGER_V2
                .selector
            : IAerodromeReader
                .AERODROME_NONFUNGIBLE_POSITION_MANAGER_V3
                .selector;
        bytes4 factorySelector = generation == 0
            ? IAerodromeReader.AERODROME_CL_FACTORY.selector
            : generation == 1
            ? IAerodromeReader.AERODROME_CL_FACTORY_V2.selector
            : IAerodromeReader.AERODROME_CL_FACTORY_V3.selector;
        (address raw1, bool ok1) = bridge.readerAddress(
            source,
            managerSelector
        );
        (address raw2, bool ok2) = bridge.readerAddress(
            source,
            factorySelector
        );
        manager = INonfungiblePositionManager(raw1);
        factory = IAerodromeCLFactory(raw2);
        answered = ok1 && ok2;
    }

    function _generations(
        IProtectorBridge.LibraryLocation memory location,
        IProtectorBridge bridge
    ) private view returns (Generations memory gens) {
        for (uint8 g; g < GENERATIONS; g++) {
            (
                INonfungiblePositionManager manager,
                IAerodromeCLFactory factory,
                bool answered
            ) = _addressesAt(location, bridge, g);
            gens.managers[g] = manager;
            gens.factories[g] = factory;
            gens.answered[g] =
                answered &&
                address(manager) != address(0) &&
                address(factory) != address(0);
        }
    }

    /// @notice Parsing of slot data: generation and tokenId.
    /// @dev The format has changed, and the module must understand both.
    ///      • 32 bytes — `abi.encode(uint256 tokenId)`, the old reader. It did not know
    ///        generations, so this is always generation zero.
    ///      • 64 bytes — `abi.encode(uint8 generation, uint256 tokenId)`, the new reader.
    ///      Old strategies will stay on 32 bytes forever: the protector's reader list is
    ///      immutable, a new reader cannot be added to it. Therefore supporting
    ///      both formats is not a transition period but a permanent state.
    function _readSlot(
        bytes memory raw
    ) internal pure returns (bool ok, uint8 generation, uint256 tokenId) {
        if (raw.length == 32) return (true, 0, abi.decode(raw, (uint256)));
        if (raw.length == 64) {
            (uint8 g, uint256 id) = abi.decode(raw, (uint8, uint256));
            if (g >= GENERATIONS) return (false, 0, 0);
            return (true, g, id);
        }
        return (false, 0, 0);
    }

    /// @notice The POOL fee, not the tier fee. Zero if the pool did not answer.
    /// @dev Slipstream has no tiers: the pool key is tickSpacing, and the rate lives
    ///      in a separate field and is set by the fee module per pool. It is also
    ///      variable — for WETH/USDC (CL100) on Base, within a few minutes of
    ///      observation it went from 349 to 319 (0.0349% → 0.0319%), while the factory
    ///      default for this spacing is 500. That is why extra used to hold zero:
    ///      zero is more honest than a tier that does not exist. But the frontend needs a NUMBER, and
    ///      the only correct one is what the pool answers right now; otherwise
    ///      the UI labels the pool with its spacing, passing it off as a percentage.
    ///
    ///      try/catch rather than a direct call: a pool that does not answer fee() must not
    ///      take the whole position snapshot down with it.
    function _poolFee(address pool) private view returns (uint24 fee) {
        try IAerodromeCLPool(pool).fee() returns (uint24 f) {
            fee = f;
        } catch {}
    }

    /// @notice Pool by tick spacing — note the third argument is NOT a fee.
    /// @dev Generation zero. The spacing NO LONGER addresses a pool uniquely: a pair can have a
    ///      pool with the same tickSpacing in every generation (USDC/cbBTC on Base has
    ///      three with spacing 1, and the deepest one is not in generation zero). For a pair's set of pools
    ///      use `getPoolStatesByGeneration`; this function is kept for compatibility.
    function getPoolState(
        address protector,
        address tokenA,
        address tokenB,
        int24 tickSpacing
    ) public view returns (PoolState memory state) {
        (, IAerodromeCLFactory factory) = addresses(protector, address(BRIDGE));
        return _poolState(factory, tokenA, tokenB, tickSpacing);
    }

    /// @notice The same pool, but in a given generation.
    /// @dev Unlike `getPoolState`, it does not revert if the reader does not know this
    ///      generation: it returns an empty state. Otherwise a single old reader would break
    ///      the whole generation traversal on the frontend.
    function getPoolStateAt(
        address protector,
        address tokenA,
        address tokenB,
        int24 tickSpacing,
        uint8 generation
    ) public view returns (PoolState memory state) {
        IProtectorBridge.LibraryLocation memory location = BRIDGE.locateLibrary(
            protector,
            LIBRARY_NAME
        );
        if (!location.found) return state;
        (, IAerodromeCLFactory factory, bool answered) = _addressesAt(
            location,
            BRIDGE,
            generation
        );
        if (!answered || address(factory) == address(0)) return state;
        return _poolState(factory, tokenA, tokenB, tickSpacing);
    }

    /// @notice One spacing across all generations at once; the array index is the generation number.
    /// @dev Exactly what the tier list was missing: for the USDC/cbBTC pair on Base a pool with
    ///      spacing 1 exists in every generation, and these are THREE different pools with different rates and
    ///      different liquidity. A fixed array rather than a field in `PoolState`:
    ///      adding a field would break ABI decoding in already deployed clients.
    function getPoolStatesByGeneration(
        address protector,
        address tokenA,
        address tokenB,
        int24 tickSpacing
    ) external view returns (PoolState[GENERATIONS] memory states) {
        for (uint8 g; g < GENERATIONS; g++) {
            states[g] = getPoolStateAt(
                protector,
                tokenA,
                tokenB,
                tickSpacing,
                g
            );
        }
    }

    function _poolState(
        IAerodromeCLFactory factory,
        address tokenA,
        address tokenB,
        int24 tickSpacing
    ) private view returns (PoolState memory state) {
        address pool = factory.getPool(tokenA, tokenB, tickSpacing);
        if (pool == address(0)) return state;

        state.exists = true;
        state.pool = pool;
        state.tickSpacing = tickSpacing;
        state.token0 = IAerodromeCLPool(pool).token0();
        state.token1 = IAerodromeCLPool(pool).token1();
        state.liquidity = IAerodromeCLPool(pool).liquidity();
        (state.sqrtPriceX96, state.tick, , , , ) = IAerodromeCLPool(pool)
            .slot0();
        try IAerodromeCLPool(pool).fee() returns (uint24 f) {
            state.fee = f;
        } catch {}
        try IAerodromeCLPool(pool).gauge() returns (address g) {
            state.gauge = g;
        } catch {}
    }

    function getPoolStates(
        address protector,
        address[] calldata tokensA,
        address[] calldata tokensB,
        int24[] calldata tickSpacings
    ) external view returns (PoolState[] memory states) {
        require(
            tokensA.length == tokensB.length &&
                tokensA.length == tickSpacings.length,
            "Length mismatch"
        );
        states = new PoolState[](tokensA.length);
        for (uint256 i; i < tokensA.length; i++) {
            states[i] = getPoolState(
                protector,
                tokensA[i],
                tokensB[i],
                tickSpacings[i]
            );
        }
    }

    /// @notice Whether the position is ours: held by the protector or in the gauge of ITS OWN pool.
    /// @dev `alive == false` — the NFT no longer exists; this is a separate case:
    ///      the slot remains in the protector, the position does not. The gauge is checked against the pool
    ///      of the position itself, not as "any non-protector address", otherwise a position
    ///      withdrawn by an emergency action would keep being shown in full.
    function _isOurs(
        address protector,
        INonfungiblePositionManager manager,
        IAerodromeCLFactory factory,
        uint256 tokenId
    ) private view returns (bool ours, bool alive) {
        address owner;
        try manager.ownerOf(tokenId) returns (address o) {
            owner = o;
        } catch {
            return (false, false);
        }
        if (owner == address(protector)) return (true, true);

        address token0;
        address token1;
        int24 tickSpacing;
        try manager.positions(tokenId) returns (
            uint96,
            address,
            address t0,
            address t1,
            int24 spacing,
            int24,
            int24,
            uint128,
            uint256,
            uint256,
            uint128,
            uint128
        ) {
            token0 = t0;
            token1 = t1;
            tickSpacing = spacing;
        } catch {
            return (false, true);
        }
        address pool = factory.getPool(token0, token1, tickSpacing);
        if (pool == address(0)) return (false, true);
        try IAerodromeCLPool(pool).gauge() returns (address gauge) {
            return (gauge != address(0) && owner == gauge, true);
        } catch {
            return (false, true);
        }
    }

    /// @notice Position of generation zero.
    /// @dev tokenId is unique only within ONE NFPM: number 12345 exists both in the first
    ///      generation and in the third, and these are different positions. If the generation is known —
    ///      call `getPositionStateAt`, otherwise the answer will be about generation zero.
    function getPositionState(
        address protector,
        uint256 tokenId
    ) external view returns (PositionState memory state) {
        return getPositionStateAt(protector, tokenId, 0);
    }

    function getPositionStateAt(
        address protector,
        uint256 tokenId,
        uint8 generation
    ) public view returns (PositionState memory state) {
        (
            INonfungiblePositionManager manager,
            IAerodromeCLFactory factory
        ) = addressesAt(protector, address(BRIDGE), generation);
        try manager.ownerOf(tokenId) returns (address owner) {
            state.owner = owner;
        } catch {
            return state;
        }
        state.exists = true;
        // Staking moves the NFT to the gauge, so ownership IS the staked flag.
        // No extra registry lookup and nothing to keep in sync.
        state.staked = state.owner != address(protector);
        if (state.staked) state.gauge = state.owner;

        (
            ,
            ,
            state.token0,
            state.token1,
            state.tickSpacing,
            state.tickLower,
            state.tickUpper,
            state.liquidity,
            ,
            ,
            ,

        ) = manager.positions(tokenId);

        address pool = factory.getPool(
            state.token0,
            state.token1,
            state.tickSpacing
        );
        (state.sqrtPriceX96, state.currentTick, , , , ) = IAerodromeCLPool(pool)
            .slot0();
        state.inRange =
            state.currentTick >= state.tickLower &&
            state.currentTick < state.tickUpper;

        (state.principal0, state.principal1) = PositionValue.principal(
            manager,
            tokenId,
            state.sqrtPriceX96
        );
        if (!state.staked) {
            (state.fees0, state.fees1) = PositionValue.fees(manager, tokenId);
        } else {
            // Left at zero deliberately — see the contract note. The formula
            // would happily return a number; it just would not be income.
            state.earnedAero = _earned(
                state.gauge,
                address(protector),
                tokenId
            );
        }
    }

    /// @param includeEmpty Ignored: a position exists only once a slot holds a
    ///        tokenId.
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

        // Generation zero exists in every reader that knows Aerodrome — it is what we use to judge
        // whether the reader answers at all. Missing first and second generations is not a verdict:
        // that is what an old reader looks like, and it cannot have positions of those generations.
        (
            INonfungiblePositionManager manager,
            IAerodromeCLFactory factory,
            bool answered
        ) = _addresses(location, bridge);
        if (!answered)
            return
                ViewModuleLib.noConfigSource(
                    result,
                    "AERODROME_NONFUNGIBLE_POSITION_MANAGER"
                );
        if (address(manager) == address(0) || address(factory) == address(0))
            return
                ViewModuleLib.notConfigured(
                    result,
                    "AERODROME_NONFUNGIBLE_POSITION_MANAGER"
                );
        Generations memory gens = _generations(location, bridge);
        uint8[] memory slots = bridge.activeSlots(protector, location);
        ProtocolPosition[] memory positions = new ProtocolPosition[](
            slots.length
        );
        // Three cells per slot rather than two: a staked position adds the
        // AERO earned in its gauge. That is not income on top of the balance —
        // the reader counts it as part of the portfolio, and leaving it out
        // made the cross-check disagree by exactly that amount on EVERY staked
        // position. A check that cries wolf on a healthy position is worse than
        // no check: it is the readers it exists to verify.
        address[] memory foldTokens = new address[](slots.length * 3);
        int256[] memory foldAmounts = new int256[](slots.length * 3);
        uint256 filled;
        // Kept apart from `filled`: a skipped slot must not leave a zeroed
        // struct in the array — the client would read it as a position.
        uint256 used;

        for (uint256 i; i < slots.length; i++) {
            bytes memory raw = bridge.slotData(protector, location, slots[i]);
            // Silently skipping an unrecognized slot is not allowed: that is exactly how positions of a whole
            // generation would vanish from the snapshot, and the balance would reconcile "without Aerodrome".
            (bool okSlot, uint8 generation, uint256 tokenId) = _readSlot(raw);
            if (!okSlot) {
                result.error = "unknown Aerodrome slot format";
                continue;
            }
            // A slot can be active and still be empty — thirty-two zero bytes.
            // Token id 0 does not exist, and positions() answers with an
            // "Invalid token ID" revert that takes down the whole protocol
            // rather than the single position.
            if (tokenId == 0) continue;
            if (!gens.answered[generation]) {
                result
                    .error = "reader does not expose this Aerodrome generation";
                continue;
            }
            // The position may have been burned: the Protector keeps the slot,
            // the NFT is already gone. One dead position is no reason to stay
            // silent about the rest.
            // Ownership is checked at valuation time, the same way the reader does it. In
            // Slipstream "the owner is not us" proves nothing: a staked
            // position belongs to the GAUGE — but specifically to the gauge of its own pool.
            // The previous logic treated ANY foreign owner as staked, that
            // is, an NFT withdrawn via emergency was shown as a full position.
            (bool ours, bool alive) = _isOurs(
                protector,
                gens.managers[generation],
                gens.factories[generation],
                tokenId
            );
            if (!alive) {
                result.error = "slot holds a tokenId that no longer exists";
                continue;
            }
            if (!ours) {
                result.error = "slot holds a tokenId that left the strategy";
                continue;
            }

            (
                ProtocolPosition memory position,
                address token0,
                address token1,
                uint256 total0,
                uint256 total1
            ) = _describePosition(
                    protector,
                    gens.managers[generation],
                    gens.factories[generation],
                    slots[i],
                    raw,
                    tokenId,
                    bridge
                );

            positions[used++] = position;
            foldTokens[filled] = token0;
            foldAmounts[filled++] = int256(total0);
            foldTokens[filled] = token1;
            foldAmounts[filled++] = int256(total1);
            // Only what was read from the gauge itself (onchain) is folded. An
            // amount we estimated is not something the reader knows about, and
            // folding it would turn our own guess into a mismatch report.
            if (
                position.rewards.length > 0 &&
                position.rewards[0].onchain &&
                position.rewards[0].amount.amount > 0
            ) {
                foldTokens[filled] = position.rewards[0].amount.token;
                foldAmounts[filled++] = int256(
                    position.rewards[0].amount.amount
                );
            }
        }

        assembly ("memory-safe") {
            mstore(positions, used)
            mstore(foldTokens, filled)
            mstore(foldAmounts, filled)
        }
        result.positions = positions;

        IndexedBalance[] memory folded = bridge.foldToIndexes(
            protector,
            foldTokens,
            foldAmounts
        );
        (result.matchesReader, result.readerMismatch) = bridge
            .compareWithReader(protector, location, slots, folded);
    }

    function _describePosition(
        address protector,
        INonfungiblePositionManager manager,
        IAerodromeCLFactory factory,
        uint8 slot,
        bytes memory raw,
        uint256 tokenId,
        IProtectorBridge bridge
    )
        private
        view
        returns (
            ProtocolPosition memory position,
            address token0,
            address token1,
            uint256 total0,
            uint256 total1
        )
    {
        int24 tickSpacing;
        int24 tickLower;
        int24 tickUpper;
        uint128 liquidity;
        (
            ,
            ,
            token0,
            token1,
            tickSpacing,
            tickLower,
            tickUpper,
            liquidity,
            ,
            ,
            ,

        ) = manager.positions(tokenId);

        address owner;
        try manager.ownerOf(tokenId) returns (address o) {
            owner = o;
        } catch {}
        bool staked = owner != address(0) && owner != address(protector);

        address pool = factory.getPool(token0, token1, tickSpacing);
        (uint160 sqrtPriceX96, int24 currentTick, , , , ) = IAerodromeCLPool(
            pool
        ).slot0();

        (uint256 principal0, uint256 principal1) = PositionValue.principal(
            manager,
            tokenId,
            sqrtPriceX96
        );

        uint256 fees0;
        uint256 fees1;
        RewardAmount[] memory rewards;
        if (!staked) {
            (fees0, fees1) = PositionValue.fees(manager, tokenId);
            rewards = new RewardAmount[](0);
        } else {
            // Staked in a CLGauge: swap fees stop accruing to the position and
            // AERO takes their place. Reporting the fee-growth number here would
            // be phantom income — the position would look like it earns twice.
            uint256 earned = _earned(owner, address(protector), tokenId);
            address rewardToken = _rewardToken(owner);
            if (rewardToken != address(0)) {
                rewards = new RewardAmount[](1);
                // priced == false on the reward means AERO sits outside both
                // baskets; the client then knows to fetch the price itself
                // instead of reading a zero as "worthless".
                rewards[0] = bridge.toRewardAmount(
                    protector,
                    rewardToken,
                    earned,
                    true
                );
            } else {
                rewards = new RewardAmount[](0);
            }
        }

        // The client is shown the pool price (see `supplied` below), while the
        // cross-check folds at the oracle fair price — exactly what the reader
        // does.
        (uint160 fairSqrtX96, bool inBasket) = bridge.fairSqrtPrice(
            protector,
            token0,
            token1
        );
        if (inBasket) {
            uint256 fair0;
            uint256 fair1;
            if (fairSqrtX96 != 0) {
                (fair0, fair1) = PositionValue.principal(
                    manager,
                    tokenId,
                    fairSqrtX96
                );
            }
            total0 = fair0 + fees0;
            total1 = fair1 + fees1;
        }

        position.kind = KIND;
        position.slot = slot;
        position.readerData = raw;
        position.supplied = new TokenAmount[](2);
        position.supplied[0] = bridge.toTokenAmount(
            protector,
            token0,
            principal0
        );
        position.supplied[1] = bridge.toTokenAmount(
            protector,
            token1,
            principal1
        );
        position.accrued = new TokenAmount[](2);
        position.accrued[0] = bridge.toTokenAmount(protector, token0, fees0);
        position.accrued[1] = bridge.toTokenAmount(protector, token1, fees1);
        position.borrowed = new TokenAmount[](0);
        position.rewards = rewards;
        position.health = HealthInfo(false, 0, 0, 0);

        position.extra = abi.encode(
            tokenId,
            address(manager),
            pool,
            token0,
            token1,
            _poolFee(pool),
            tickSpacing,
            tickLower,
            tickUpper,
            liquidity,
            currentTick,
            sqrtPriceX96,
            currentTick >= tickLower && currentTick < tickUpper,
            staked,
            staked ? owner : address(0)
        );
    }

    function _earned(
        address gauge,
        address account,
        uint256 tokenId
    ) private view returns (uint256) {
        if (gauge == address(0)) return 0;
        try IAerodromeGauge(gauge).earned(account, tokenId) returns (
            uint256 amount
        ) {
            return amount;
        } catch {
            return 0;
        }
    }

    function _rewardToken(address gauge) private view returns (address) {
        if (gauge == address(0)) return address(0);
        try IAerodromeGauge(gauge).rewardToken() returns (address token) {
            return token;
        } catch {
            return address(0);
        }
    }
}
