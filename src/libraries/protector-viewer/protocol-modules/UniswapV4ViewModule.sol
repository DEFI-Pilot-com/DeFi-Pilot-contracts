// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {LiquidityAmounts} from "../../../interfaces/uniswap/libraries/LiquidityAmounts.sol";
import {TickMath} from "../../../interfaces/uniswap/libraries/TickMath.sol";
import {IProtocolViewModule, ProtocolModuleResult, ProtocolPosition, TokenAmount, RewardAmount, IndexedBalance, HealthInfo} from "../IProtocolViewModule.sol";
import {ViewModuleLib} from "../ViewModuleLib.sol";
import {IProtectorBridge, IBridgeRegistry} from "../ProtectorBridge.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IUniswapV4Reader} from "../IProtocolReaderViews.sol";
import {IV4PositionManager} from "../../../interfaces/uniswap/v4/IV4PositionManager.sol";

uint256 constant Q128 = 1 << 128;

struct V4PositionState {
    bool exists;
    address owner;
    address currency0;
    address currency1;
    uint24 fee;
    int24 tickSpacing;
    address hooks;
    bytes32 poolId;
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

/// @notice Uniswap V4 positions.
/// @dev No pool-discovery helpers here, unlike the V3 module. In V4 a pool is a
///      hash of currencies, fee, tick spacing and hooks — the space is far too
///      wide to enumerate on-chain, and the client already gets candidate pools
///      from an API. Only positions the Protector actually holds are answered.
contract UniswapV4ViewModule is IProtocolViewModule {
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

    bytes32 private constant KEY = bytes32("uniswap-v4");
    bytes32 private constant KIND = bytes32("v4");
    string private constant LIBRARY_NAME = "UniswapV4PoolLibrary";

    using StateLibrary for IPoolManager;

    function moduleKey() external pure returns (bytes32) {
        return KEY;
    }

    function moduleInfo()
        external
        pure
        returns (string memory name, string memory version)
    {
        return ("UniswapV4ViewModule", "1.1.0");
    }

    function addresses(
        address protector,
        address bridgeAddress
    ) public view returns (address positionManager, address poolManager) {
        IProtectorBridge bridge = _bridge(bridgeAddress);
        IProtectorBridge.LibraryLocation memory location = bridge.locateLibrary(
            protector,
            LIBRARY_NAME
        );
        require(location.found, "UniswapV4 reader not found");
        bool answered;
        (positionManager, poolManager, answered) = _addresses(location, bridge);
        require(answered, "UniswapV4 reader does not expose addresses");
    }

    function _addresses(
        IProtectorBridge.LibraryLocation memory location,
        IProtectorBridge bridge
    )
        private
        view
        returns (address positionManager, address poolManager, bool answered)
    {
        // The protocol addresses do not necessarily live on the contract the
        // Protector points at: behind a forwarding wrapper they sit in its
        // implementation.
        address source = bridge.configSource(location);
        (address raw1, bool ok1) = bridge.readerAddress(
            source,
            IUniswapV4Reader.UNISWAP_V4_POSITION_MANAGER.selector
        );
        (address raw2, bool ok2) = bridge.readerAddress(
            source,
            IUniswapV4Reader.UNISWAP_V4_POOL_MANAGER.selector
        );
        positionManager = raw1;
        poolManager = raw2;
        answered = ok1 && ok2;
    }

    /// @notice Unpacks PositionInfo.
    /// @dev Layout verified against live positions: tokenId 1 on Robinhood
    ///      decodes to ±887220 at tickSpacing 60 (the canonical full range), and
    ///      484501 to ticks that are multiples of its own spacing 25.
    function decodePositionInfo(
        uint256 info
    )
        public
        pure
        returns (int24 tickLower, int24 tickUpper, bool hasSubscriber)
    {
        tickLower = _toInt24(info >> 8);
        tickUpper = _toInt24(info >> 32);
        hasSubscriber = (info & 0xff) != 0;
    }

    function _toInt24(uint256 value) private pure returns (int24) {
        uint256 raw = value & 0xffffff;
        return
            raw >= 0x800000
                ? int24(int256(raw) - int256(0x1000000))
                : int24(int256(raw));
    }

    /// @notice Uncollected swap fees of a position.
    /// @dev V4 keeps no tokensOwed: fees are realised only when liquidity is
    ///      modified, so the outstanding amount is the growth accumulated inside
    ///      the range since the position last touched it, times its liquidity.
    ///      Deltas are taken with unchecked wrap-around on purpose — these
    ///      accumulators are meant to overflow, and a checked subtraction would
    ///      revert on a perfectly healthy position.
    function feesOf(
        IPoolManager poolManager,
        bytes32 id,
        address positionOwner,
        int24 tickLower,
        int24 tickUpper,
        uint256 tokenId,
        uint128 liquidity
    ) public view returns (uint256 fees0, uint256 fees1) {
        if (liquidity == 0) return (0, 0);

        // Same two calls the reader makes, through the same v4-core StateLibrary.
        // Position owner is the PositionManager and the salt is the tokenId —
        // taken from the reader rather than hand-derived, so the key cannot drift.
        (uint256 inside0, uint256 inside1) = poolManager.getFeeGrowthInside(
            PoolId.wrap(id),
            tickLower,
            tickUpper
        );
        (, uint256 last0, uint256 last1) = poolManager.getPositionInfo(
            PoolId.wrap(id),
            positionOwner,
            tickLower,
            tickUpper,
            bytes32(tokenId)
        );

        // The deltas wrap on purpose (unchecked), the product must not: a
        // plain multiplication inside `unchecked` would wrap silently past
        // 2**256 and return garbage. mulDiv keeps the full 512-bit product —
        // what the reader (uniswapV4PoolLibrary) and v4-core's own Position
        // accounting do, so the two cannot diverge.
        uint256 delta0;
        uint256 delta1;
        unchecked {
            delta0 = inside0 - last0;
            delta1 = inside1 - last1;
        }
        fees0 = Math.mulDiv(delta0, liquidity, Q128);
        fees1 = Math.mulDiv(delta1, liquidity, Q128);
    }

    function poolId(
        address currency0,
        address currency1,
        uint24 fee,
        int24 tickSpacing,
        address hooks
    ) public pure returns (bytes32) {
        return
            keccak256(
                abi.encode(currency0, currency1, fee, tickSpacing, hooks)
            );
    }

    /// @notice Position by tokenId, with no slot involved.
    function getPositionState(
        address protector,
        uint256 tokenId
    ) external view returns (V4PositionState memory state) {
        (address positionManager, address poolManager) = addresses(
            protector,
            address(BRIDGE)
        );
        IV4PositionManager manager = IV4PositionManager(positionManager);

        try manager.ownerOf(tokenId) returns (address owner) {
            state.owner = owner;
        } catch {
            return state;
        }
        state.exists = true;

        uint256 info;
        (
            state.currency0,
            state.currency1,
            state.fee,
            state.tickSpacing,
            state.hooks,
            info
        ) = manager.getPoolAndPositionInfo(tokenId);
        (state.tickLower, state.tickUpper, ) = decodePositionInfo(info);
        state.liquidity = manager.getPositionLiquidity(tokenId);
        state.poolId = poolId(
            state.currency0,
            state.currency1,
            state.fee,
            state.tickSpacing,
            state.hooks
        );

        (state.sqrtPriceX96, state.currentTick, , ) = IPoolManager(poolManager)
            .getSlot0(PoolId.wrap(state.poolId));
        state.inRange =
            state.currentTick >= state.tickLower &&
            state.currentTick < state.tickUpper;

        (state.principal0, state.principal1) = LiquidityAmounts
            .getAmountsForLiquidity(
                state.sqrtPriceX96,
                TickMath.getSqrtRatioAtTick(state.tickLower),
                TickMath.getSqrtRatioAtTick(state.tickUpper),
                state.liquidity
            );
        (state.fees0, state.fees1) = feesOf(
            IPoolManager(poolManager),
            state.poolId,
            positionManager,
            state.tickLower,
            state.tickUpper,
            tokenId,
            state.liquidity
        );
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

        (
            address positionManager,
            address poolManager,
            bool answered
        ) = _addresses(location, bridge);
        if (!answered)
            return
                ViewModuleLib.noConfigSource(
                    result,
                    "UNISWAP_V4_POSITION_MANAGER"
                );
        if (positionManager == address(0) || poolManager == address(0))
            return
                ViewModuleLib.notConfigured(
                    result,
                    "UNISWAP_V4_POSITION_MANAGER"
                );
        uint8[] memory slots = bridge.activeSlots(protector, location);
        ProtocolPosition[] memory positions = new ProtocolPosition[](
            slots.length
        );
        address[] memory foldTokens = new address[](slots.length * 2);
        int256[] memory foldAmounts = new int256[](slots.length * 2);
        uint256 filled;
        // Kept apart from `filled`: a skipped slot must not leave a zeroed
        // struct in the array — the client would read it as a position.
        uint256 used;

        for (uint256 i; i < slots.length; i++) {
            bytes memory raw = bridge.slotData(protector, location, slots[i]);
            if (raw.length != 32) continue;
            uint256 tokenId = abi.decode(raw, (uint256));
            if (tokenId == 0) continue;
            // The position may have been burned: the Protector keeps the slot,
            // the NFT is already gone.
            // Ownership is checked at valuation time, the same way the reader does it: in V4
            // the position is never staked anywhere, so the owner must be the
            // protector. The V4 reader, unlike V3, does not re-check ownership
            // on `INCREASE_LIQUIDITY` either — that is a separate finding of its own, but the viewer
            // must show zero wherever the balance shows zero.
            try IV4PositionManager(positionManager).ownerOf(tokenId) returns (
                address owner
            ) {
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
                address currency0,
                address currency1,
                uint256 amount0,
                uint256 amount1
            ) = _describePosition(
                    protector,
                    IV4PositionManager(positionManager),
                    IPoolManager(poolManager),
                    slots[i],
                    raw,
                    tokenId,
                    bridge
                );

            positions[used++] = position;
            foldTokens[filled] = currency0;
            foldAmounts[filled++] = int256(amount0);
            foldTokens[filled] = currency1;
            foldAmounts[filled++] = int256(amount1);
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
        IV4PositionManager manager,
        IPoolManager poolManager,
        uint8 slot,
        bytes memory raw,
        uint256 tokenId,
        IProtectorBridge bridge
    )
        private
        view
        returns (
            ProtocolPosition memory position,
            address currency0,
            address currency1,
            uint256 amount0,
            uint256 amount1
        )
    {
        uint24 fee;
        int24 tickSpacing;
        address hooks;
        uint256 info;
        (currency0, currency1, fee, tickSpacing, hooks, info) = manager
            .getPoolAndPositionInfo(tokenId);
        (int24 tickLower, int24 tickUpper, ) = decodePositionInfo(info);
        uint128 liquidity = manager.getPositionLiquidity(tokenId);

        bytes32 id = poolId(currency0, currency1, fee, tickSpacing, hooks);
        (uint160 sqrtPriceX96, int24 currentTick, , ) = poolManager.getSlot0(
            PoolId.wrap(id)
        );

        (uint256 principal0, uint256 principal1) = LiquidityAmounts
            .getAmountsForLiquidity(
                sqrtPriceX96,
                TickMath.getSqrtRatioAtTick(tickLower),
                TickMath.getSqrtRatioAtTick(tickUpper),
                liquidity
            );
        (uint256 fees0, uint256 fees1) = feesOf(
            poolManager,
            id,
            address(manager),
            tickLower,
            tickUpper,
            tokenId,
            liquidity
        );
        // Pool price for the client, oracle fair price for the reader check.
        (uint160 fairSqrtX96, bool inBasket) = bridge.fairSqrtPrice(
            protector,
            currency0,
            currency1
        );
        if (inBasket) {
            uint256 fair0;
            uint256 fair1;
            if (fairSqrtX96 != 0) {
                (fair0, fair1) = LiquidityAmounts.getAmountsForLiquidity(
                    fairSqrtX96,
                    TickMath.getSqrtRatioAtTick(tickLower),
                    TickMath.getSqrtRatioAtTick(tickUpper),
                    liquidity
                );
            }
            amount0 = fair0 + fees0;
            amount1 = fair1 + fees1;
        }

        position.kind = KIND;
        position.slot = slot;
        position.readerData = raw;
        position.supplied = new TokenAmount[](2);
        position.supplied[0] = bridge.toTokenAmount(
            protector,
            currency0,
            principal0
        );
        position.supplied[1] = bridge.toTokenAmount(
            protector,
            currency1,
            principal1
        );
        position.borrowed = new TokenAmount[](0);
        position.accrued = new TokenAmount[](2);
        position.accrued[0] = bridge.toTokenAmount(protector, currency0, fees0);
        position.accrued[1] = bridge.toTokenAmount(protector, currency1, fees1);
        position.rewards = new RewardAmount[](0);
        position.health = HealthInfo(false, 0, 0, 0);

        position.extra = abi.encode(
            tokenId,
            address(manager),
            id,
            currency0,
            currency1,
            fee,
            tickSpacing,
            hooks,
            tickLower,
            tickUpper,
            liquidity,
            currentTick,
            sqrtPriceX96,
            currentTick >= tickLower && currentTick < tickUpper
        );
    }
}
