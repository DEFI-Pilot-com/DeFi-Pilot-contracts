// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {INonfungiblePositionManager} from "../../../interfaces/uniswap/INonfungiblePositionManager.sol";
import {PositionValue} from "../../../interfaces/uniswap/libraries/PositionValue.sol";
import {IProtocolViewModule, ProtocolModuleResult, ProtocolPosition, TokenAmount, RewardAmount, IndexedBalance, HealthInfo} from "../IProtocolViewModule.sol";
import {ViewModuleLib} from "../ViewModuleLib.sol";
import {IProtectorBridge, IBridgeRegistry} from "../ProtectorBridge.sol";
import {IUniswapV3Reader} from "../IProtocolReaderViews.sol";
import {IUniswapV3Factory, IUniswapV3PoolTokens, IUniswapV3Pool} from "../../../interfaces/uniswap/IUniswapV3PoolView.sol";

/// @notice Everything the client needs about a pool, in one round-trip.
/// @dev `exists == false` means the factory has no pool for this triple. That is
///      an answer, not a failure: the UI asks about pools that may not be there.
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

/// @notice Position detail addressed by tokenId, with no slot involved.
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

/// @notice Reference view module: Uniswap V3 concentrated-liquidity positions.
/// @dev Chain-specific by construction — the position manager and factory are
///      constructor immutables, and the owner registers one instance per chain.
///      Slot discovery is NOT hardcoded: ViewModuleLib reads the reader's own
///      layout, so a reader redeployed with a different index range keeps working.
contract UniswapV3ViewModule is IProtocolViewModule {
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

    bytes32 private constant KEY = bytes32("uniswap-v3");
    bytes32 private constant KIND = bytes32("cl");
    /// @dev Matched against the reader's `getLibraryInfo()` entries, e.g.
    ///      "228-243 UniswapV3PoolLibrary".
    string private constant LIBRARY_NAME = "UniswapV3PoolLibrary";

    /// @notice Position manager and factory as configured on the reader.
    /// @dev No constructor and no stored addresses: one deployment of this
    ///      module works on every chain, because the chain-specific part is
    ///      read from the Protector's own reader each time.
    function addresses(
        address protector,
        address bridgeAddress
    )
        public
        view
        returns (INonfungiblePositionManager manager, IUniswapV3Factory factory)
    {
        IProtectorBridge bridge = _bridge(bridgeAddress);
        IProtectorBridge.LibraryLocation memory location = bridge.locateLibrary(
            protector,
            LIBRARY_NAME
        );
        require(location.found, "UniswapV3 reader not found");
        bool answered;
        (manager, factory, answered) = _addresses(location, bridge);
        require(answered, "UniswapV3 reader does not expose addresses");
    }

    function _addresses(
        IProtectorBridge.LibraryLocation memory location,
        IProtectorBridge bridge
    )
        private
        view
        returns (
            INonfungiblePositionManager manager,
            IUniswapV3Factory factory,
            bool answered
        )
    {
        // The protocol addresses do not necessarily live on the contract the
        // Protector points at: behind a forwarding wrapper they sit in its
        // implementation.
        address source = bridge.configSource(location);
        (address raw1, bool ok1) = bridge.readerAddress(
            source,
            IUniswapV3Reader.UNISWAP_NONFUNGIBLE_POSITION_MANAGER.selector
        );
        (address raw2, bool ok2) = bridge.readerAddress(
            source,
            IUniswapV3Reader.UNISWAP_V3_FACTORY.selector
        );
        manager = INonfungiblePositionManager(raw1);
        factory = IUniswapV3Factory(raw2);
        answered = ok1 && ok2;
    }

    function moduleKey() external pure returns (bytes32) {
        return KEY;
    }

    function moduleInfo()
        external
        pure
        returns (string memory name, string memory version)
    {
        return ("UniswapV3ViewModule", "1.0.0");
    }

    // -----------------------------------------------------------------
    //  Client-facing reads
    //
    //  These exist because the store was making the same two round-trips —
    //  factory.getPool then pool.slot0 — in four separate places, and every
    //  caller then had to remember the second half. One call returns the whole
    //  pool state, and the pair can no longer be half-fetched.
    // -----------------------------------------------------------------

    /// @notice Pool address and live price for a token pair and fee tier.
    /// @dev Token order does not matter: the factory normalises it.
    function getPoolState(
        address protector,
        address tokenA,
        address tokenB,
        uint24 fee
    ) public view returns (PoolState memory state) {
        (, IUniswapV3Factory factory) = addresses(protector, address(BRIDGE));
        address pool = factory.getPool(tokenA, tokenB, fee);
        if (pool == address(0)) return state;

        state.exists = true;
        state.pool = pool;
        state.fee = fee;
        // Read the ordering back from the pool rather than sorting here: the
        // pool is the authority, and a wrong guess would silently swap token0
        // with token1 in everything downstream.
        state.token0 = IUniswapV3PoolTokens(pool).token0();
        state.token1 = IUniswapV3PoolTokens(pool).token1();
        state.tickSpacing = IUniswapV3Pool(pool).tickSpacing();
        state.liquidity = IUniswapV3Pool(pool).liquidity();
        (state.sqrtPriceX96, state.tick, , , , , ) = IUniswapV3Pool(pool)
            .slot0();
    }

    /// @notice Several pools at once — the store usually needs a fee-tier row.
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

    /// @notice Full detail of a position by tokenId, independent of any slot.
    /// @dev Deliberately not slot-based: this is what lets the client inspect an
    ///      NFT the Protector does not yet know about — the orphan left behind
    ///      when a zap minted a position and the binding transaction never
    ///      landed. Slot-based reads cannot see those at all.
    function getPositionState(
        address protector,
        uint256 tokenId
    ) external view returns (PositionState memory state) {
        (
            INonfungiblePositionManager manager,
            IUniswapV3Factory factory
        ) = addresses(protector, address(BRIDGE));
        try manager.ownerOf(tokenId) returns (address owner) {
            state.owner = owner;
        } catch {
            return state; // no such token — exists stays false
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
        (state.sqrtPriceX96, state.currentTick, , , , , ) = IUniswapV3Pool(pool)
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

    /// @param includeEmpty Ignored here, and that is not an oversight: a V3
    ///        position exists only once a slot holds a tokenId, so there is no
    ///        "empty asset" to list. The flag is part of the shared interface.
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
        // No reader means this strategy simply does not use Uniswap V3. Empty
        // positions with matchesReader == true is the truthful answer; there is
        // nothing to disagree about.
        if (!location.found) {
            result.matchesReader = true;
            return result;
        }

        (
            INonfungiblePositionManager manager,
            IUniswapV3Factory factory,
            bool answered
        ) = _addresses(location, bridge);
        if (!answered)
            return
                ViewModuleLib.noConfigSource(
                    result,
                    "UNISWAP_NONFUNGIBLE_POSITION_MANAGER"
                );
        if (address(manager) == address(0) || address(factory) == address(0))
            return
                ViewModuleLib.notConfigured(
                    result,
                    "UNISWAP_NONFUNGIBLE_POSITION_MANAGER"
                );

        uint8[] memory slots = bridge.activeSlots(protector, location);
        ProtocolPosition[] memory positions = new ProtocolPosition[](
            slots.length
        );

        // Flattened (token, amount) pairs across every position, folded later
        // into basket indexes for the cross-check. Two entries per position.
        address[] memory foldTokens = new address[](slots.length * 2);
        int256[] memory foldAmounts = new int256[](slots.length * 2);
        uint256 filled;
        // Kept apart from `filled`: a skipped slot must not leave a zeroed
        // struct in the array — the client would read it as a position.
        uint256 used;

        for (uint256 i; i < slots.length; i++) {
            bytes memory raw = bridge.slotData(protector, location, slots[i]);
            // The slot must hold exactly abi.encode(uint256 tokenId) — that is
            // what the reader's own checkReaderData enforces. Anything else is
            // not ours to interpret.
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
            // Ownership is checked AT VALUATION time, not only when the slot is activated.
            // The reader (`uniswapV3PoolLibrary.addTokenBalance`) first calls
            // `_isOwned` and exits on a foreign owner: the position is worth zero.
            // While the viewer did not do this, an NFT withdrawn via emergency
            // was shown in full, and reconciliation diverged by the whole position.
            try manager.ownerOf(tokenId) returns (address owner) {
                if (owner != protector) {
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

    /// @dev Principal and fees come from the same PositionValue the reader uses.
    ///      That is deliberate: a second implementation of the same formula would
    ///      only manufacture rounding mismatches. The cross-check here is aimed at
    ///      the inputs — which slots are active, which tokenId sits in them — and
    ///      those the two sides do derive independently.
    function _describePosition(
        address protector,
        INonfungiblePositionManager manager,
        IUniswapV3Factory factory,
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
        (
            ,
            ,
            address _token0,
            address _token1,
            uint24 fee,
            int24 tickLower,
            int24 tickUpper,
            uint128 liquidity,
            ,
            ,
            ,

        ) = manager.positions(tokenId);
        token0 = _token0;
        token1 = _token1;

        address pool = factory.getPool(token0, token1, fee);
        (uint160 sqrtPriceX96, int24 currentTick, , , , , ) = IUniswapV3Pool(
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

        // Principal and fees stay apart on purpose: folded together, the earnings
        // pipeline cannot tell yield from returned capital, which is exactly the
        // Collect-with-DecreaseLiquidity trap we already hit.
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
        // Plain Uniswap V3 emits nothing. Staking lives in Aerodrome's gauges,
        // which is a different module — reporting an empty array here is a fact,
        // not a placeholder.
        position.rewards = new RewardAmount[](0);
        position.health = HealthInfo(false, 0, 0, 0);

        position.extra = abi.encode(
            tokenId,
            address(manager),
            pool,
            token0,
            token1,
            fee,
            IUniswapV3Pool(pool).tickSpacing(),
            tickLower,
            tickUpper,
            liquidity,
            currentTick,
            sqrtPriceX96,
            currentTick >= tickLower && currentTick < tickUpper, // inRange
            false, // staked — see rewards comment
            address(0) // gauge
        );
    }
}
