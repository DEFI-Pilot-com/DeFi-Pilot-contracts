// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

// The path matters: PositionValue for Pancake imports the manager from
// pancake/interfaces/, and a same-named interface from another folder is a
// DIFFERENT type to the compiler even when the ABI matches.
import {INonfungiblePositionManager} from "../../../interfaces/pancake/interfaces/INonfungiblePositionManager.sol";
import {PositionValue} from "../../../interfaces/pancake/libraries/PositionValue.sol";
import {IERC20Extended} from "../../../interfaces/IERC20Extended.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IMasterChefV3} from "../../../interfaces/pancake/IMasterChefV3.sol";
import {IPancakeV3LmPool} from "../../../interfaces/pancake/IPancakeV3LmPool.sol";
import {IProtocolViewModule, ProtocolModuleResult, ProtocolPosition, TokenAmount, RewardAmount, IndexedBalance, HealthInfo} from "../IProtocolViewModule.sol";
import {ViewModuleLib} from "../ViewModuleLib.sol";
import {IProtectorBridge, IBridgeRegistry} from "../ProtectorBridge.sol";
import {IPancakeReader} from "../IProtocolReaderViews.sol";
import {IPancakeMasterChefV3} from "../../../interfaces/pancake/IPancakeMasterChefV3.sol";
import {IPancakeV3PoolLm, IPancakeV3Factory, IPancakeV3Pool} from "../../../interfaces/pancake/IPancakeV3PoolView.sol";

/// @notice Pool state for the client, one round-trip instead of two.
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
}

struct PositionState {
    bool exists;
    address owner;
    address token0;
    address token1;
    uint24 fee;
    int24 tickLower;
    int24 tickUpper;
    uint128 liquidity;
    uint256 principal0;
    uint256 principal1;
    uint256 fees0;
    uint256 fees1;
    uint160 sqrtPriceX96;
    int24 currentTick;
    bool inRange;
}

/// @notice PancakeSwap V3 positions.
/// @dev Structurally the same as Uniswap V3 — same NFT-per-position model, same
///      principal-and-fees split — so the shapes match and a client can reuse its
///      decoder. What differs is only where the addresses come from and that
///      slot0 returns a uint32 in the sixth slot rather than a uint8.
contract PancakeV3ViewModule is IProtocolViewModule {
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

    bytes32 private constant KEY = bytes32("pancake-v3");
    /// @dev PancakeLibrary's constants for the LMPool replay.
    uint256 private constant LM_REWARD_PRECISION = 1e12;
    uint256 private constant Q128 = 1 << 128;
    bytes32 private constant KIND = bytes32("cl");
    string private constant LIBRARY_NAME = "PancakeLibrary";

    function moduleKey() external pure returns (bytes32) {
        return KEY;
    }

    function moduleInfo()
        external
        pure
        returns (string memory name, string memory version)
    {
        return ("PancakeV3ViewModule", "1.1.0");
    }

    /// @notice Manager and factory as configured on the reader — no constructor.
    function addresses(
        address protector,
        address bridgeAddress
    )
        public
        view
        returns (INonfungiblePositionManager manager, IPancakeV3Factory factory)
    {
        IProtectorBridge bridge = _bridge(bridgeAddress);
        IProtectorBridge.LibraryLocation memory location = bridge.locateLibrary(
            protector,
            LIBRARY_NAME
        );
        require(location.found, "Pancake reader not found");
        bool answered;
        (manager, factory, answered) = _addresses(location, bridge);
        require(answered, "Pancake reader does not expose addresses");
    }

    function _addresses(
        IProtectorBridge.LibraryLocation memory location,
        IProtectorBridge bridge
    )
        private
        view
        returns (
            INonfungiblePositionManager manager,
            IPancakeV3Factory factory,
            bool answered
        )
    {
        // The protocol addresses do not necessarily live on the contract the
        // Protector points at: behind a forwarding wrapper they sit in its
        // implementation.
        address source = bridge.configSource(location);
        (address raw1, bool ok1) = bridge.readerAddress(
            source,
            IPancakeReader.PANCAKE_NONFUNGIBLE_POSITION_MANAGER.selector
        );
        (address raw2, bool ok2) = bridge.readerAddress(
            source,
            IPancakeReader.PANCAKE_V3_FACTORY.selector
        );
        manager = INonfungiblePositionManager(raw1);
        factory = IPancakeV3Factory(raw2);
        answered = ok1 && ok2;
    }

    // ---------------- client-facing reads ----------------

    function getPoolState(
        address protector,
        address tokenA,
        address tokenB,
        uint24 fee
    ) public view returns (PoolState memory state) {
        (, IPancakeV3Factory factory) = addresses(protector, address(BRIDGE));
        address pool = factory.getPool(tokenA, tokenB, fee);
        if (pool == address(0)) return state;

        state.exists = true;
        state.pool = pool;
        state.fee = fee;
        // Ordering comes from the pool, never from sorting here: a wrong guess
        // silently swaps token0 with token1 in everything downstream.
        state.token0 = IPancakeV3Pool(pool).token0();
        state.token1 = IPancakeV3Pool(pool).token1();
        state.tickSpacing = IPancakeV3Pool(pool).tickSpacing();
        state.liquidity = IPancakeV3Pool(pool).liquidity();
        (state.sqrtPriceX96, state.tick, , , , , ) = IPancakeV3Pool(pool)
            .slot0();
    }

    function getPoolStates(
        address protector,
        address[] calldata tokensA,
        address[] calldata tokensB,
        uint24[] calldata fees
    ) external view returns (PoolState[] memory states) {
        require(
            tokensA.length == tokensB.length && tokensA.length == fees.length,
            "Length mismatch"
        );
        states = new PoolState[](tokensA.length);
        for (uint256 i; i < tokensA.length; i++) {
            states[i] = getPoolState(
                protector,
                tokensA[i],
                tokensB[i],
                fees[i]
            );
        }
    }

    /// @notice Position by tokenId, with no slot involved — this is what lets the
    ///         client inspect an NFT the Protector does not yet know about.
    function getPositionState(
        address protector,
        uint256 tokenId
    ) external view returns (PositionState memory state) {
        (
            INonfungiblePositionManager manager,
            IPancakeV3Factory factory
        ) = addresses(protector, address(BRIDGE));
        try manager.ownerOf(tokenId) returns (address owner) {
            state.owner = owner;
        } catch {
            return state;
        }
        state.exists = true;

        (
            ,
            ,
            state.token0,
            state.token1,
            state.fee,
            state.tickLower,
            state.tickUpper,
            state.liquidity,
            ,
            ,
            ,

        ) = manager.positions(tokenId);

        address pool = factory.getPool(state.token0, state.token1, state.fee);
        (state.sqrtPriceX96, state.currentTick, , , , , ) = IPancakeV3Pool(pool)
            .slot0();
        state.inRange =
            state.currentTick >= state.tickLower &&
            state.currentTick < state.tickUpper;

        (state.principal0, state.principal1) = PositionValue.principal(
            manager,
            tokenId,
            state.sqrtPriceX96
        );
        (state.fees0, state.fees1) = PositionValue.fees(manager, tokenId);
    }

    // ---------------- snapshot ----------------

    /// @param includeEmpty Ignored: a position exists only once a slot holds a
    ///        tokenId, so there is no empty asset to list.

    /// @notice Farm addresses as declared by the reader. Zeros mean the farm is not configured.
    /// @dev Separate from `_addresses`, so that a missing farm does not turn into a
    ///      refusal to describe positions: for a Pancake pool the farm is optional.
    function _farmAddresses(
        IProtectorBridge.LibraryLocation memory location,
        IProtectorBridge bridge
    ) private view returns (address[2] memory farm) {
        address source = bridge.configSource(location);
        (address masterChef, bool okChef) = bridge.readerAddress(
            source,
            IPancakeReader.PANCAKE_MASTER_CHEF_V3.selector
        );
        (address cake, bool okCake) = bridge.readerAddress(
            source,
            IPancakeReader.PANCAKE_CAKE.selector
        );
        farm[0] = okChef ? masterChef : address(0);
        farm[1] = okCake ? cake : address(0);
    }

    /// @notice Whether the position is ours: held by the protector or in the farm with a record for us.
    /// @dev Same criterion as the reader's `_resolveState`. The MasterChef as
    ///      owner means nothing by itself — what matters is that
    ///      `userPositionInfos(tokenId).user` is the protector: otherwise the position
    ///      belongs to someone else's deposit and must not be valued.
    function _isOurs(
        address protector,
        address owner,
        address masterChef,
        uint256 tokenId
    ) private view returns (bool) {
        if (owner == protector) return true;
        if (masterChef == address(0) || owner != masterChef) return false;
        try
            IPancakeMasterChefV3(masterChef).userPositionInfos(tokenId)
        returns (
            uint128,
            uint128,
            int24,
            int24,
            uint256,
            uint256,
            address user,
            uint256,
            uint256
        ) {
            return user == protector;
        } catch {
            return false;
        }
    }

    /// @notice Uncollected CAKE of a staked position — via the same path as the reader.
    /// @dev Staking is determined by the owner of the record on the MasterChef, as in the
    ///      reader's `_resolveState`: on staking the NFT moves to the MasterChef, while
    ///      `userPositionInfos(tokenId).user` stays the protector. A position outside the
    ///      farm answers with a zero owner — that is zero, not an error.
    function _pendingCake(
        address protector,
        address masterChef,
        address cake,
        uint256 tokenId,
        bool legacy
    ) private view returns (uint256) {
        if (masterChef == address(0)) return 0;
        try
            IPancakeMasterChefV3(masterChef).userPositionInfos(tokenId)
        returns (
            uint128,
            uint128,
            int24,
            int24,
            uint256,
            uint256,
            address user,
            uint256,
            uint256
        ) {
            if (user != protector) return 0;
        } catch {
            return 0;
        }
        if (legacy) {
            try IPancakeMasterChefV3(masterChef).pendingCake(tokenId) returns (
                uint256 pending
            ) {
                return pending;
            } catch {
                return 0;
            }
        }
        // Current reader: what harvest would pay now. In a try as a whole: the
        // farm calls below are not wrapped in the reader either, and a farm
        // version without one of them must cost this module the CAKE line, not
        // the whole snapshot.
        try this.cakeOwed(masterChef, cake, tokenId) returns (uint256 owed) {
            return owed;
        } catch {
            return 0;
        }
    }

    /// @notice CAKE a staked position would be paid now — PancakeLibrary's
    ///         `_pendingCake` since 2026-10-23, step for step.
    /// @dev pendingCake plus what the LMPool accrued since its last update (which
    ///      harvest adds before paying); in emergency only the stored reward;
    ///      capped at the farm's CAKE balance, as the farm caps its transfer.
    ///      External only so that describe can try it.
    function cakeOwed(
        address masterChef,
        address cake,
        uint256 tokenId
    ) external view returns (uint256) {
        (
            ,
            uint128 boostLiquidity,
            int24 tickLower,
            int24 tickUpper,
            uint256 growthInside,
            uint256 reward,
            ,
            uint256 pid,

        ) = IMasterChefV3(masterChef).userPositionInfos(tokenId);
        uint256 owed = IMasterChefV3(masterChef).emergency()
            ? reward
            : IMasterChefV3(masterChef).pendingCake(tokenId) +
                _accruedSinceUpdate(
                    masterChef,
                    pid,
                    tickLower,
                    tickUpper,
                    growthInside,
                    boostLiquidity
                );
        return Math.min(owed, IERC20Extended(cake).balanceOf(masterChef));
    }

    /// @dev Replays LMPool.accumulateReward up to now — the reader's
    ///      `_accruedSinceUpdate`, same guards, same rounding.
    function _accruedSinceUpdate(
        address masterChef,
        uint256 pid,
        int24 tickLower,
        int24 tickUpper,
        uint256 growthInside,
        uint128 boostLiquidity
    ) private view returns (uint256) {
        (, address v3Pool, , , , , ) = IMasterChefV3(masterChef).poolInfo(pid);
        address lmPool = IPancakeV3PoolLm(v3Pool).lmPool();
        if (lmPool == address(0)) return 0;

        (, int24 tick, , , , , ) = IPancakeV3PoolLm(v3Pool).slot0();
        if (tick < tickLower || tick >= tickUpper) return 0;
        uint256 currentInside = IPancakeV3LmPool(lmPool).getRewardGrowthInside(
            tickLower,
            tickUpper
        );
        if (currentInside < growthInside) return 0;

        uint128 lmLiquidity = IPancakeV3LmPool(lmPool).lmLiquidity();
        uint32 last = IPancakeV3LmPool(lmPool).lastRewardTimestamp();
        uint32 nowTs = uint32(block.timestamp);
        if (lmLiquidity == 0 || nowTs <= last) return 0;

        (uint256 cakePerSecond, uint256 endTime) = IMasterChefV3(masterChef)
            .getLatestPeriodInfoByPid(pid);
        uint32 end = uint32(endTime);
        uint32 duration;
        if (end > nowTs) duration = nowTs - last;
        else if (end > last) duration = end - last;
        if (duration == 0) return 0;

        uint256 growth = Math.mulDiv(
            duration,
            Math.mulDiv(cakePerSecond, Q128, LM_REWARD_PRECISION),
            lmLiquidity
        );
        if (growth > type(uint256).max - currentInside) return 0;
        return Math.mulDiv(growth, boostLiquidity, Q128);
    }

    function describe(
        address protector,
        bool includeEmpty,
        address bridgeAddress
    ) external view returns (ProtocolModuleResult memory result) {
        includeEmpty;
        IProtectorBridge bridge = _bridge(bridgeAddress);
        // A Protector keeps the reader it was deployed with. PancakeLibrary
        // before 2026-10-23 reported a staked position's CAKE as bare
        // pendingCake. The current formula goes first; the previous one is kept
        // only if it is the one that reconciles.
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

        (
            INonfungiblePositionManager manager,
            IPancakeV3Factory factory,
            bool answered
        ) = _addresses(location, bridge);
        if (!answered)
            return
                ViewModuleLib.noConfigSource(
                    result,
                    "PANCAKE_NONFUNGIBLE_POSITION_MANAGER"
                );
        if (address(manager) == address(0) || address(factory) == address(0))
            return
                ViewModuleLib.notConfigured(
                    result,
                    "PANCAKE_NONFUNGIBLE_POSITION_MANAGER"
                );
        uint8[] memory slots = bridge.activeSlots(protector, location);
        ProtocolPosition[] memory positions = new ProtocolPosition[](
            slots.length
        );
        // A third position per slot — for the farm's CAKE: it also sits in the reader's
        // balance, so it must also get into the fold.
        address[2] memory farm = _farmAddresses(location, bridge);
        address[] memory foldTokens = new address[](slots.length * 3);
        int256[] memory foldAmounts = new int256[](slots.length * 3);
        uint256 filled;
        // Kept apart from `filled`: a skipped slot must not leave a zeroed
        // struct in the array — the client would read it as a position.
        uint256 used;

        for (uint256 i; i < slots.length; i++) {
            bytes memory raw = bridge.slotData(protector, location, slots[i]);
            if (raw.length != 32) continue;
            uint256 tokenId = abi.decode(raw, (uint256));
            // A slot can be active and still be empty — thirty-two zero bytes.
            // Token id 0 does not exist, and positions() answers with an
            // "Invalid token ID" revert that takes down the whole protocol
            // rather than the single position.
            if (tokenId == 0) continue;
            // The position may have been burned: the Protector keeps the slot,
            // the NFT is already gone. One dead position is no reason to stay
            // silent about the rest.
            // Ownership is checked at valuation time, the same way the reader does it. But in
            // Pancake "the owner is not us" proves nothing: a staked
            // position belongs to the MASTERCHEF, and it also holds the record pointing to the
            // protector. A naive check would wipe out all staked positions.
            try manager.ownerOf(tokenId) returns (address owner) {
                if (!_isOurs(protector, owner, farm[0], tokenId)) {
                    result
                        .error = "slot holds a tokenId that left the strategy";
                    continue;
                }
            } catch {
                result.error = "slot holds a tokenId that no longer exists";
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
                    manager,
                    factory,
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

            uint256 cake = farm[1] == address(0)
                ? 0
                : _pendingCake(protector, farm[0], farm[1], tokenId, legacy);
            if (cake != 0) {
                RewardAmount[] memory rewards = new RewardAmount[](1);
                rewards[0] = bridge.toRewardAmount(
                    protector,
                    farm[1],
                    cake,
                    true
                );
                positions[used - 1].rewards = rewards;
                foldTokens[filled] = farm[1];
                foldAmounts[filled++] = int256(cake);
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
        IPancakeV3Factory factory,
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
        uint24 fee;
        int24 tickLower;
        int24 tickUpper;
        uint128 liquidity;
        (
            ,
            ,
            token0,
            token1,
            fee,
            tickLower,
            tickUpper,
            liquidity,
            ,
            ,
            ,

        ) = manager.positions(tokenId);

        address pool = factory.getPool(token0, token1, fee);
        (uint160 sqrtPriceX96, int24 currentTick, , , , , ) = IPancakeV3Pool(
            pool
        ).slot0();

        (uint256 principal0, uint256 principal1) = PositionValue.principal(
            manager,
            tokenId,
            sqrtPriceX96
        );
        (uint256 fees0, uint256 fees1) = PositionValue.fees(manager, tokenId);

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
        // Empty here and filled in `describe`: uncollected CAKE is known by the
        // farm, not by the position manager. The previous comment claimed that the
        // reader does not wire in the MasterChef — that was wrong, the reader hardcodes both the
        // MasterChef and CAKE, and that is exactly why reconciliation diverged.
        position.rewards = new RewardAmount[](0);
        position.health = HealthInfo(false, 0, 0, 0);

        position.extra = abi.encode(
            tokenId,
            address(manager),
            pool,
            token0,
            token1,
            fee,
            IPancakeV3Pool(pool).tickSpacing(),
            tickLower,
            tickUpper,
            liquidity,
            currentTick,
            sqrtPriceX96,
            currentTick >= tickLower && currentTick < tickUpper,
            false,
            address(0)
        );
    }
}
