// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IProtocolViewModule, ProtocolModuleResult, ProtocolPosition, TokenAmount, RewardAmount, IndexedBalance, HealthInfo} from "../IProtocolViewModule.sol";
import {ViewModuleLib} from "../ViewModuleLib.sol";
import {IProtectorBridge, IBridgeRegistry} from "../ProtectorBridge.sol";
import {IUniswapV2Pair} from "../../../interfaces/uniswap/v2/IUniswapV2PairView.sol";

/// @notice Uniswap V2 liquidity positions.
/// @dev The simplest module of the set, and for a reason worth stating: the slot
///      already holds the pair address (`abi.decode(protocol_data, (address))`),
///      so there is nothing to resolve from the reader — no factory, no position
///      manager, no constructor. Everything else follows from the pair itself.
///
///      No client-facing pool helpers here either. V2 has no tick range to plan
///      around and no fee tier to choose, so the store has nothing to ask that
///      the position itself does not already answer.
contract UniswapV2ViewModule is IProtocolViewModule {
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

    bytes32 private constant KEY = bytes32("uniswap-v2");
    bytes32 private constant KIND = bytes32("lp");
    string private constant LIBRARY_NAME = "UniswapV2Pool";

    function moduleKey() external pure returns (bytes32) {
        return KEY;
    }

    function moduleInfo()
        external
        pure
        returns (string memory name, string memory version)
    {
        return ("UniswapV2ViewModule", "1.0.0");
    }

    /// @param includeEmpty Ignored: a position exists only once a slot holds a
    ///        pair address, so there is no empty asset to list.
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

        uint8[] memory slots = bridge.activeSlots(protector, location);
        ProtocolPosition[] memory positions = new ProtocolPosition[](
            slots.length
        );
        address[] memory foldTokens = new address[](slots.length * 2);
        int256[] memory foldAmounts = new int256[](slots.length * 2);
        uint256 filled;

        for (uint256 i; i < slots.length; i++) {
            bytes memory raw = bridge.slotData(protector, location, slots[i]);
            // The library itself rejects anything but 32 bytes holding an
            // address, so a different length is not ours to interpret.
            if (raw.length != 32) continue;
            address pair = abi.decode(raw, (address));
            if (pair == address(0)) continue;

            (
                ProtocolPosition memory position,
                address token0,
                address token1,
                uint256 amount0,
                uint256 amount1
            ) = _describePosition(protector, slots[i], raw, pair, bridge);

            positions[i] = position;
            foldTokens[filled] = token0;
            foldAmounts[filled++] = int256(amount0);
            foldTokens[filled] = token1;
            foldAmounts[filled++] = int256(amount1);
        }

        assembly ("memory-safe") {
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

    /// @notice The position's shares on both bases at once.
    /// @dev One memory struct instead of six stack values: after the move to the
    ///      bridge these calls became external, local slots multiplied, and
    ///      via_ir could no longer lay the function out on the stack.
    struct Split {
        address token0;
        address token1;
        uint256 raw0; // share of the RAW reserves — what the client takes out
        uint256 raw1;
        uint256 fair0; // share of the reader's fair reserves — for the check
        uint256 fair1;
        // The pair's raw numbers travel to the client in `extra` — its field
        // set must not change, the frontend decodes it positionally.
        uint256 lpBalance;
        uint256 lpTotalSupply;
        uint256 reserve0;
        uint256 reserve1;
    }

    function _split(
        address protector,
        address pair,
        IProtectorBridge bridge
    ) private view returns (Split memory split) {
        split.token0 = IUniswapV2Pair(pair).token0();
        split.token1 = IUniswapV2Pair(pair).token1();

        uint256 lpBalance = IUniswapV2Pair(pair).balanceOf(address(protector));
        uint256 lpTotalSupply = IUniswapV2Pair(pair).totalSupply();
        split.lpBalance = lpBalance;
        split.lpTotalSupply = lpTotalSupply;

        (uint112 reserve0, uint112 reserve1, ) = IUniswapV2Pair(pair)
            .getReserves();
        split.reserve0 = uint256(reserve0);
        split.reserve1 = uint256(reserve1);
        if (lpTotalSupply == 0) return split;

        split.raw0 = (uint256(reserve0) * lpBalance) / lpTotalSupply;
        split.raw1 = (uint256(reserve1) * lpBalance) / lpTotalSupply;

        // For the cross-check — the share of the reader's fair reserves. In
        // money it is the same thing; only the split between tokens differs, and
        // folding at raw reserves produced a mismatch on every position.
        (uint256 fairReserve0, uint256 fairReserve1, bool inBasket) = bridge
            .fairReserves(
                protector,
                split.token0,
                split.token1,
                uint256(reserve0) * uint256(reserve1)
            );
        if (inBasket && fairReserve0 > 0 && fairReserve1 > 0) {
            split.fair0 = (fairReserve0 * lpBalance) / lpTotalSupply;
            split.fair1 = (fairReserve1 * lpBalance) / lpTotalSupply;
        }
    }

    function _describePosition(
        address protector,
        uint8 slot,
        bytes memory raw,
        address pair,
        IProtectorBridge bridge
    )
        private
        view
        returns (
            ProtocolPosition memory position,
            address token0,
            address token1,
            uint256 amount0,
            uint256 amount1
        )
    {
        Split memory split = _split(protector, pair, bridge);
        token0 = split.token0;
        token1 = split.token1;
        amount0 = split.fair0;
        amount1 = split.fair1;

        position.kind = KIND;
        position.slot = slot;
        position.readerData = raw;

        position.supplied = new TokenAmount[](2);
        position.supplied[0] = bridge.toTokenAmount(
            protector,
            split.token0,
            split.raw0
        );
        position.supplied[1] = bridge.toTokenAmount(
            protector,
            split.token1,
            split.raw1
        );

        position.borrowed = new TokenAmount[](0);
        // Empty, and this is the same call as Aave's. V2 swap fees are paid into
        // the reserves themselves — the LP token's claim simply grows. There is
        // no separate uncollected amount, and inventing one would double-count
        // fees already sitting inside `supplied`. The split only exists where the
        // protocol really does hold earnings apart, as V3 does.
        position.accrued = new TokenAmount[](0);
        // Plain V2 emits nothing; staking lives in the gauges of forks that this
        // module does not cover.
        position.rewards = new RewardAmount[](0);
        position.health = HealthInfo(false, 0, 0, 0);

        position.extra = abi.encode(
            pair,
            split.token0,
            split.token1,
            split.lpBalance,
            split.lpTotalSupply,
            split.reserve0,
            split.reserve1
        );
    }
}
