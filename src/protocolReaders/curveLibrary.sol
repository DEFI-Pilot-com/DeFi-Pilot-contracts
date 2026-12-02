// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtectorV2} from "../ProtectorV2.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {BalanceReport, newReport} from "./libraries/BalanceAccumulator.sol";
import {CurveLpPosition, CurveLpPositions} from "./libraries/CurveLpPositions.sol";
import {ICurveMetaRegistry} from "../interfaces/curve/ICurveMetaRegistry.sol";
import {ICurveStableSwapNGFactory} from "../interfaces/curve/ICurveStableSwapNGFactory.sol";
import {CurveLpValuation} from "./libraries/CurveLpValuation.sol";

/// @notice Library that classifies Protector liquidity actions on Curve pools and reports the Protector's LP
///         tokens as the underlying pool coins.
/// @dev reader_data of a slot is abi.encode(address pool). Only add_liquidity and the balanced remove_liquidity are
///      allowed, in the variants without a receiver argument, so the pool always mints LP to and pays coins to
///      msg.sender, the Protector. Swaps and single-coin withdrawals are not allowed.
library CurveLibrary {
    /// @notice add_liquidity / remove_liquidity selectors for pools with a dynamic coin array and with fixed arrays
    ///         of 2, 3 and 4 coins; the USE_ETH variants take a trailing bool, which is use_eth in crypto pools and
    ///         use_underlying in old lending pools.
    bytes4 internal constant CURVE_ADD_LIQUIDITY_DYNAMIC = bytes4(keccak256("add_liquidity(uint256[],uint256)"));
    bytes4 internal constant CURVE_ADD_LIQUIDITY_DYNAMIC_USE_ETH =
        bytes4(keccak256("add_liquidity(uint256[],uint256,bool)"));
    bytes4 internal constant CURVE_REMOVE_LIQUIDITY_DYNAMIC = bytes4(keccak256("remove_liquidity(uint256,uint256[])"));
    bytes4 internal constant CURVE_REMOVE_LIQUIDITY_DYNAMIC_USE_ETH =
        bytes4(keccak256("remove_liquidity(uint256,uint256[],bool)"));
    bytes4 internal constant CURVE_ADD_LIQUIDITY_TWO = bytes4(keccak256("add_liquidity(uint256[2],uint256)"));
    bytes4 internal constant CURVE_ADD_LIQUIDITY_TWO_USE_ETH =
        bytes4(keccak256("add_liquidity(uint256[2],uint256,bool)"));
    bytes4 internal constant CURVE_REMOVE_LIQUIDITY_TWO = bytes4(keccak256("remove_liquidity(uint256,uint256[2])"));
    bytes4 internal constant CURVE_REMOVE_LIQUIDITY_TWO_USE_ETH =
        bytes4(keccak256("remove_liquidity(uint256,uint256[2],bool)"));
    bytes4 internal constant CURVE_ADD_LIQUIDITY_THREE = bytes4(keccak256("add_liquidity(uint256[3],uint256)"));
    bytes4 internal constant CURVE_ADD_LIQUIDITY_THREE_USE_ETH =
        bytes4(keccak256("add_liquidity(uint256[3],uint256,bool)"));
    bytes4 internal constant CURVE_REMOVE_LIQUIDITY_THREE = bytes4(keccak256("remove_liquidity(uint256,uint256[3])"));
    bytes4 internal constant CURVE_REMOVE_LIQUIDITY_THREE_USE_ETH =
        bytes4(keccak256("remove_liquidity(uint256,uint256[3],bool)"));
    bytes4 internal constant CURVE_ADD_LIQUIDITY_FOUR = bytes4(keccak256("add_liquidity(uint256[4],uint256)"));
    bytes4 internal constant CURVE_ADD_LIQUIDITY_FOUR_USE_ETH =
        bytes4(keccak256("add_liquidity(uint256[4],uint256,bool)"));
    bytes4 internal constant CURVE_REMOVE_LIQUIDITY_FOUR = bytes4(keccak256("remove_liquidity(uint256,uint256[4])"));
    bytes4 internal constant CURVE_REMOVE_LIQUIDITY_FOUR_USE_ETH =
        bytes4(keccak256("remove_liquidity(uint256,uint256[4],bool)"));

    /// @notice Allows the add_liquidity and remove_liquidity selectors on the slot's pool without calldata
    ///         verification.
    /// @dev Amounts and minimum outputs are not checked: the value change is bound by the Protector's delta limit.
    /// @param protector Protector executing the action.
    /// @param selector First 4 bytes of the action calldata.
    /// @param contract_index Reader slot of the pool, in the Curve range.
    /// @return ALLOWED_WITH_BALANCE_DELTA_LIMIT for a liquidity selector, NOT_ALLOWED otherwise.
    /// @return Callee, the slot's pool; zero when not allowed.
    /// @return Approval receiver, the slot's pool; zero when not allowed.
    function getActionTypeBySelector(ProtectorV2 protector, bytes4 selector, uint8 contract_index)
        external
        view
        returns (ActionType, address, address)
    {
        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
        address pool = abi.decode(protocol_data, (address));
        if (pool == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (_isCurveLiquiditySelector(selector)) {
            return (ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT, pool, pool);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Returns the LP position of the slot's pool held by the Protector; an empty slot returns no position.
    /// @dev LP staked in Convex or Stake DAO is returned by their libraries for aggregation.
    /// @param protector Protector whose LP is reported.
    /// @param curve_meta_registry Curve meta registry used to find the pool's LP token.
    /// @param contract_index Reader slot of the pool, in the Curve range.
    /// @return position Pool, registry, balance token and LP amount.
    function getLpPosition(ProtectorV2 protector, ICurveMetaRegistry curve_meta_registry, uint8 contract_index)
        external
        view
        returns (CurveLpPosition memory position)
    {
        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        // a slot can be flagged active without a payload, which is not a library failure
        if (protocol_data.length == 0) return position;
        require(protocol_data.length == 32, "CRV: data");
        address pool = abi.decode(protocol_data, (address));
        require(pool != address(0), "CRV: pool");

        address lp_token = CurveLpValuation.lpToken(curve_meta_registry, pool);
        uint256 lp_balance = IERC20Extended(lp_token).balanceOf(address(protector));

        position = CurveLpPosition(curve_meta_registry, pool, lp_token, lp_token, lp_balance);
    }

    function addAggregatedTokenBalances(ProtectorV2 protector, CurveLpPositions memory positions)
        external
        view
        returns (BalanceReport memory report)
    {
        report = newReport(8 * positions.count);
        for (uint256 i; i < positions.count; i++) {
            CurveLpPosition memory position = positions.items[i];
            if (position.amount == 0) continue;
            for (uint256 j = i + 1; j < positions.count; j++) {
                CurveLpPosition memory other = positions.items[j];
                if (other.amount == 0 || other.lp_token != position.lp_token) continue;
                require(other.pool == position.pool && other.registry == position.registry, "CRV: context");
                position.amount += other.amount;
                other.amount = 0;
            }
            CurveLpValuation.addLpBalances(
                report, protector, position.registry, position.pool, position.lp_token, position.amount
            );
        }
    }

    /// @notice Accepts a slot payload naming a pool that passes the Curve valuation checks and that no other slot of
    ///         the range already stores.
    /// @dev The valuation checks require a live pool (non-zero virtual price and LP supply), every pool coin to be
    ///      accounted and priced, and 2 or 3 coins for a cryptoswap pool.
    /// @param protector Protector storing the payload.
    /// @param curve_meta_registry Curve meta registry.
    /// @param stable_ng_factory Curve StableSwap NG factory, retained for compatibility.
    /// @param contract_index Reader slot being written.
    /// @param range_start First slot of the Curve range.
    /// @param range_length Number of slots in the Curve range.
    /// @param data Payload to store, abi.encode(address pool).
    /// @return True if the payload may be stored.
    function isPoolAllowed(
        ProtectorV2 protector,
        ICurveMetaRegistry curve_meta_registry,
        ICurveStableSwapNGFactory stable_ng_factory,
        uint8 contract_index,
        uint8 range_start,
        uint8 range_length,
        bytes calldata data
    ) external view returns (bool) {
        if (data.length != 32) return false;
        if (!_isUniqueInRange(protector, contract_index, range_start, range_length, data)) return false;

        return CurveLpValuation.isPoolValuable(
            protector, curve_meta_registry, stable_ng_factory, abi.decode(data, (address))
        );
    }

    function getAllowedPools(uint256 chainId) external pure returns (address[] memory) {
        return CurveLpValuation.allowedPools(chainId);
    }

    /// @notice True for any of the allowed add_liquidity and remove_liquidity selectors.
    /// @param selector First 4 bytes of the action calldata.
    /// @return True if the selector is allowed.
    function _isCurveLiquiditySelector(bytes4 selector) internal pure returns (bool) {
        return selector == CURVE_ADD_LIQUIDITY_DYNAMIC || selector == CURVE_ADD_LIQUIDITY_DYNAMIC_USE_ETH
            || selector == CURVE_REMOVE_LIQUIDITY_DYNAMIC || selector == CURVE_REMOVE_LIQUIDITY_DYNAMIC_USE_ETH
            || selector == CURVE_ADD_LIQUIDITY_TWO || selector == CURVE_ADD_LIQUIDITY_TWO_USE_ETH
            || selector == CURVE_REMOVE_LIQUIDITY_TWO || selector == CURVE_REMOVE_LIQUIDITY_TWO_USE_ETH
            || selector == CURVE_ADD_LIQUIDITY_THREE || selector == CURVE_ADD_LIQUIDITY_THREE_USE_ETH
            || selector == CURVE_REMOVE_LIQUIDITY_THREE || selector == CURVE_REMOVE_LIQUIDITY_THREE_USE_ETH
            || selector == CURVE_ADD_LIQUIDITY_FOUR || selector == CURVE_ADD_LIQUIDITY_FOUR_USE_ETH
            || selector == CURVE_REMOVE_LIQUIDITY_FOUR || selector == CURVE_REMOVE_LIQUIDITY_FOUR_USE_ETH;
    }

    /// @notice True if no other slot of the range stores the same payload.
    /// @dev Two slots with the same pool would report the same LP twice.
    /// @param protector Protector storing the payload.
    /// @param currentIndex Reader slot being written, skipped in the comparison.
    /// @param rangeStart First slot of the Curve range.
    /// @param rangeLength Number of slots in the Curve range.
    /// @param data Payload to store.
    /// @return True if the payload is unique within the range.
    function _isUniqueInRange(
        ProtectorV2 protector,
        uint8 currentIndex,
        uint8 rangeStart,
        uint8 rangeLength,
        bytes calldata data
    ) internal view returns (bool) {
        bytes32 needle = bytes32(data);
        for (uint8 i = rangeStart; i < rangeStart + rangeLength; i++) {
            if (i == currentIndex) continue;
            bytes memory existing = protector.reader_data(IProtocolReaderV2(address(this)), i);
            if (existing.length == 0) continue;
            if (bytes32(existing) == needle) return false;
        }
        return true;
    }
}
