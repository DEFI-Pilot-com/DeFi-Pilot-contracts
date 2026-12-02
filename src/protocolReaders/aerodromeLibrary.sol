// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {ProtectorV2, ActionType, TokenConfig} from "../ProtectorV2.sol";
import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {BalanceReport, newReport, findPriceSlot} from "./libraries/BalanceAccumulator.sol";
import {INonfungiblePositionManager} from "../interfaces/aerodrome/INonfungiblePositionManager.sol";
import {ICLPool} from "../interfaces/aerodrome/ICLPool.sol";
import {ICLGauge} from "../interfaces/aerodrome/ICLGuage.sol";
import {ICLFactory} from "../interfaces/aerodrome/core/interfaces/ICLFactory.sol";
import {PositionValue} from "../interfaces/aerodrome/libraries/PositionValue.sol";
import {OraclePriceMath} from "./libraries/OraclePriceMath.sol";

/// @notice Library that classifies Protector interactions with Aerodrome Slipstream (CL) positions of three
///         generations and reports their value, both for positions held by the Protector and staked in a gauge.
/// @dev reader_data of a slot is abi.encode(uint8 generation, uint256 token_id): generation 0, 1 or 2 picks the
///      position manager and CL factory of Slipstream gen I, II or III. token_id = 0 is an unbound slot that
///      reports nothing and allows only mint; the minted token id is bound by writing the slot again.
library AerodromeLibrary {
    /// @notice Where the slot's position is: held by the Protector in the position manager, staked by the Protector
    ///         in the pool's gauge, or neither (NONE).
    enum AerodromePositionState { NONE, POOL, STAKED }

    /// @notice Sends every supported position manager and gauge selector to calldata verification; any other
    ///         selector is NOT_ALLOWED.
    /// @dev Callee is left zero: it depends on the slot generation and the position's gauge, and is resolved by
    ///      getActionTypeByCalldata.
    /// @param selector First 4 bytes of the action calldata.
    /// @return action_type CALLDATA_VERIFICATION_NEEDED for a supported selector, NOT_ALLOWED otherwise.
    /// @return Callee, always zero.
    /// @return Approval receiver, always zero.
    function getActionTypeBySelector(bytes4 selector) external pure
        returns (ActionType action_type, address, address)
    {
        if (
            selector == INonfungiblePositionManager.mint.selector ||
            selector == INonfungiblePositionManager.increaseLiquidity.selector ||
            selector == INonfungiblePositionManager.decreaseLiquidity.selector ||
            selector == INonfungiblePositionManager.collect.selector ||
            selector == INonfungiblePositionManager.burn.selector ||
            selector == INonfungiblePositionManager.approve.selector ||
            selector == ICLGauge.deposit.selector ||
            selector == ICLGauge.withdraw.selector ||
            selector == ICLGauge.getReward.selector
        ) action_type = ActionType.CALLDATA_VERIFICATION_NEEDED;

        return (action_type, address(0), address(0));
    }

    /// @notice Decodes a slot payload into its token id and the position manager and CL factory of its generation.
    /// @param protocol_data Slot payload, abi.encode(uint8 generation, uint256 token_id).
    /// @param nfpm_gen1 Position manager of gen I.
    /// @param factory_gen1 CL factory of gen I.
    /// @param nfpm_gen2 Position manager of gen II.
    /// @param factory_gen2 CL factory of gen II.
    /// @param nfpm_gen3 Position manager of gen III.
    /// @param factory_gen3 CL factory of gen III.
    /// @return False for a payload that is not exactly 64 bytes or names an unknown generation.
    /// @return Token id of the slot, zero for an unbound slot.
    /// @return Position manager of the slot generation.
    /// @return CL factory of the slot generation.
    function _slot(
        bytes memory protocol_data,
        address nfpm_gen1,
        address factory_gen1,
        address nfpm_gen2,
        address factory_gen2,
        address nfpm_gen3,
        address factory_gen3
    ) private pure returns (bool, uint256, address, address) {
        if (protocol_data.length != 64) return (false, 0, address(0), address(0));
        (uint8 _generation, uint256 _token_id) = abi.decode(protocol_data, (uint8, uint256));
        if (_generation == 0) return (true, _token_id, nfpm_gen1, factory_gen1);
        if (_generation == 1) return (true, _token_id, nfpm_gen2, factory_gen2);
        if (_generation == 2) return (true, _token_id, nfpm_gen3, factory_gen3);
        return (false, 0, address(0), address(0));
    }

    /// @notice Validates position manager and gauge calldata against the slot's position.
    /// @dev Mint needs only a valid slot, so it works on an unbound one. The new position stays invisible to
    ///      accounting until its token id is bound, and the slot can be bound only after mint while balances are
    ///      checked after every action, so the value moved into the position has to be covered by a donation.
    ///      Every other action must name the slot's token id. Gauge deposit also needs the gauge's reward token to be
    ///      accounted, so staking rewards are visible to balance accounting when the position is staked. Withdraw and
    ///      getReward do not, so a position and its rewards stay recoverable after the reward token leaves accounting.
    /// @param protector Protector executing the action.
    /// @param contract_index Reader slot of the position, in the Aerodrome range.
    /// @param data Full action calldata, selector included.
    /// @param nfpm_gen1 Position manager of gen I.
    /// @param factory_gen1 CL factory of gen I.
    /// @param nfpm_gen2 Position manager of gen II.
    /// @param factory_gen2 CL factory of gen II.
    /// @param nfpm_gen3 Position manager of gen III.
    /// @param factory_gen3 CL factory of gen III.
    /// @return Action type, NOT_ALLOWED if any check fails.
    /// @return Callee: the position manager of the slot generation, or the position's gauge for gauge actions.
    /// @return Approval receiver, same as the callee.
    function getActionTypeByCalldata(
        ProtectorV2 protector,
        uint8 contract_index,
        bytes calldata data,
        address nfpm_gen1,
        address factory_gen1,
        address nfpm_gen2,
        address factory_gen2,
        address nfpm_gen3,
        address factory_gen3
    ) external view returns (ActionType, address, address) {
        (bool _ok, uint256 _id, address nonfungible_position_manager, address cl_factory) = _slot(
            protector.reader_data(IProtocolReaderV2(address(this)), contract_index),
            nfpm_gen1,
            factory_gen1,
            nfpm_gen2,
            factory_gen2,
            nfpm_gen3,
            factory_gen3
        );
        if (!_ok) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }

        bytes4 _selector = bytes4(data[0:4]);

        if (_selector == INonfungiblePositionManager.mint.selector) {
            INonfungiblePositionManager.MintParams memory _params =
                abi.decode(data[4:], (INonfungiblePositionManager.MintParams));
            if (_params.recipient != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (!_isAccountedToken(protector, _params.token0) || !_isAccountedToken(protector, _params.token1)) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
            return (ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, nonfungible_position_manager, nonfungible_position_manager);
        }

        if (_id == 0) return (ActionType.NOT_ALLOWED, address(0), address(0));

        if (_selector == INonfungiblePositionManager.increaseLiquidity.selector) {
            INonfungiblePositionManager.IncreaseLiquidityParams memory _params =
                abi.decode(data[4:], (INonfungiblePositionManager.IncreaseLiquidityParams));
            if (_id != _params.tokenId) return (ActionType.NOT_ALLOWED, address(0), address(0));
            (,, address _token0, address _token1,,,,,,,,) =
                INonfungiblePositionManager(nonfungible_position_manager).positions(_id);
            if (!_isAccountedToken(protector, _token0) || !_isAccountedToken(protector, _token1)) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
            return _liquidityAction(protector, _id, nonfungible_position_manager);
        }

        if (_selector == INonfungiblePositionManager.decreaseLiquidity.selector) {
            INonfungiblePositionManager.DecreaseLiquidityParams memory _params =
                abi.decode(data[4:], (INonfungiblePositionManager.DecreaseLiquidityParams));
            if (_id != _params.tokenId) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return _liquidityAction(protector, _id, nonfungible_position_manager);
        }

        if (_selector == INonfungiblePositionManager.collect.selector) {
            INonfungiblePositionManager.CollectParams memory _params =
                abi.decode(data[4:], (INonfungiblePositionManager.CollectParams));
            if (_id != _params.tokenId) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (_params.recipient != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, nonfungible_position_manager, nonfungible_position_manager);
        }

        if (_selector == INonfungiblePositionManager.burn.selector) {
            if (_id != abi.decode(data[4:], (uint256))) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return (ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE, nonfungible_position_manager, nonfungible_position_manager);
        }

        if (cl_factory == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));

        // the position NFT may be approved only to the gauge of its own pool, which pulls it on deposit
        if (_selector == INonfungiblePositionManager.approve.selector) {
            (address _spender, uint256 _token_id) = abi.decode(data[4:], (address, uint256));
            if (_id != _token_id) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (
                INonfungiblePositionManager(nonfungible_position_manager).ownerOf(_id) != address(protector)
            ) return (ActionType.NOT_ALLOWED, address(0), address(0));
            address _approve_gauge = _resolveGauge(nonfungible_position_manager, cl_factory, _id);
            if (_approve_gauge == address(0) || _spender != _approve_gauge) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
            return (ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE, nonfungible_position_manager, nonfungible_position_manager);
        }

        if (
            _selector != ICLGauge.deposit.selector &&
            _selector != ICLGauge.withdraw.selector &&
            _selector != ICLGauge.getReward.selector
        ) return (ActionType.NOT_ALLOWED, address(0), address(0));

        if (_id != abi.decode(data[4:], (uint256))) return (ActionType.NOT_ALLOWED, address(0), address(0));
        address _gauge = _resolveGauge(nonfungible_position_manager, cl_factory, _id);
        if (_gauge == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));

        if (_selector == ICLGauge.deposit.selector) {
            if (
                INonfungiblePositionManager(nonfungible_position_manager).ownerOf(_id) != address(protector) ||
                !_isAccountedToken(protector, ICLGauge(_gauge).rewardToken())
            ) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return (ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, _gauge, _gauge);
        }

        if (!_isStakedByProtector(protector, _gauge, _id)) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }
        return _selector == ICLGauge.withdraw.selector
            ? (ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, _gauge, _gauge)
            : (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, _gauge, _gauge);
    }

    /// @notice Allows increaseLiquidity or decreaseLiquidity only while the Protector holds the position NFT.
    /// @param protector Protector executing the action.
    /// @param token_id Token id of the slot's position.
    /// @param nonfungible_position_manager Position manager of the slot generation.
    /// @return Action type, NOT_ALLOWED if the Protector does not hold the position.
    /// @return Callee, the position manager.
    /// @return Approval receiver, the position manager.
    function _liquidityAction(ProtectorV2 protector, uint256 token_id, address nonfungible_position_manager)
        internal view returns (ActionType, address, address)
    {
        if (INonfungiblePositionManager(nonfungible_position_manager).ownerOf(token_id) != address(protector)) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }
        return (ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, nonfungible_position_manager, nonfungible_position_manager);
    }

    /// @notice Reports the slot's position: principal plus uncollected fees while the Protector holds it, principal
    ///         plus earned gauge rewards while it is staked. An unbound slot or a position gone from the Protector
    ///         reports nothing.
    /// @dev A staked position earns no swap fees for its owner: Slipstream pays them to the gauge, so only the
    ///      emissions in the gauge's reward token are counted. Principal is valued at the oracle price of the pair,
    ///      not at the pool's current price, so moving the pool price can not inflate it. A position with a token
    ///      outside the accounted set reports neither principal nor fees.
    /// @param protector Protector whose position is reported.
    /// @param contract_index Reader slot of the position, in the Aerodrome range.
    /// @param nfpm_gen1 Position manager of gen I.
    /// @param factory_gen1 CL factory of gen I.
    /// @param nfpm_gen2 Position manager of gen II.
    /// @param factory_gen2 CL factory of gen II.
    /// @param nfpm_gen3 Position manager of gen III.
    /// @param factory_gen3 CL factory of gen III.
    /// @return report Up to three entries in native token units: token0, token1 and the gauge reward token.
    function addTokenBalance(
        ProtectorV2 protector,
        uint8 contract_index,
        address nfpm_gen1,
        address factory_gen1,
        address nfpm_gen2,
        address factory_gen2,
        address nfpm_gen3,
        address factory_gen3
    ) external view returns (BalanceReport memory report) {
        report = newReport(3);

        bytes memory _protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (_protocol_data.length == 0) return report;

        (bool _ok, uint256 _token_id, address nonfungible_position_manager, address cl_factory) = _slot(
            _protocol_data,
            nfpm_gen1,
            factory_gen1,
            nfpm_gen2,
            factory_gen2,
            nfpm_gen3,
            factory_gen3
        );
        require(_ok, "AERO: data");
        if (_token_id == 0) return report;

        AerodromePositionState _state =
            _resolveState(protector, _token_id, nonfungible_position_manager, cl_factory);
        if (_state == AerodromePositionState.NONE) return report;
        if (_state == AerodromePositionState.POOL) {
            _addPositionTotal(report, protector, nonfungible_position_manager, _token_id);
            return report;
        }
        _addPositionPrincipal(report, protector, nonfungible_position_manager, _token_id);
        _addStakeReward(report, protector, nonfungible_position_manager, cl_factory, _token_id);
    }

    /// @notice Accepts a slot payload with a known generation whose position manager and factory are configured,
    ///         and either an unbound token id 0 or a position held or staked by the Protector that no other active
    ///         slot of the range already names.
    /// @param protector Protector storing the payload.
    /// @param contract_index Reader slot being written.
    /// @param range_start First slot of the Aerodrome range.
    /// @param range_length Number of slots in the Aerodrome range.
    /// @param data Payload to store, abi.encode(uint8 generation, uint256 token_id).
    /// @param nfpm_gen1 Position manager of gen I.
    /// @param factory_gen1 CL factory of gen I.
    /// @param nfpm_gen2 Position manager of gen II.
    /// @param factory_gen2 CL factory of gen II.
    /// @param nfpm_gen3 Position manager of gen III.
    /// @param factory_gen3 CL factory of gen III.
    /// @return True if the payload may be stored.
    function checkReaderData(
        ProtectorV2 protector,
        uint8 contract_index,
        uint8 range_start,
        uint8 range_length,
        bytes calldata data,
        address nfpm_gen1,
        address factory_gen1,
        address nfpm_gen2,
        address factory_gen2,
        address nfpm_gen3,
        address factory_gen3
    ) external view returns (bool) {
        (bool _ok, uint256 _id, address nonfungible_position_manager, address cl_factory) =
            _slot(data, nfpm_gen1, factory_gen1, nfpm_gen2, factory_gen2, nfpm_gen3, factory_gen3);
        if (!_ok) return false;
        if (nonfungible_position_manager == address(0) || cl_factory == address(0)) return false;
        if (_id == 0) return true;
        if (
            _resolveState(protector, _id, nonfungible_position_manager, cl_factory)
                == AerodromePositionState.NONE
        ) return false;
        return _noCrossSlotDuplicates(protector, contract_index, range_start, range_length, data);
    }

    /// @notice True if no other active slot of the range stores the same payload.
    /// @dev Two active slots with the same payload would report the same position twice.
    /// @param protector Protector storing the payload.
    /// @param contract_index Reader slot being written, skipped in the comparison.
    /// @param range_start First slot of the Aerodrome range.
    /// @param range_length Number of slots in the Aerodrome range.
    /// @param data Payload to store.
    /// @return True if the payload is unique within the active slots of the range.
    function _noCrossSlotDuplicates(
        ProtectorV2 protector,
        uint8 contract_index,
        uint8 range_start,
        uint8 range_length,
        bytes calldata data
    ) internal view returns (bool) {
        bytes memory _flags_raw = protector.reader_data(IProtocolReaderV2(address(this)), type(uint8).max);
        if (_flags_raw.length == 0) return true;
        bytes32 _payload_hash = keccak256(data);
        uint256 _flags = uint256(bytes32(_flags_raw)) >> range_start;
        for (uint8 offset; _flags != 0 && offset < range_length; offset++) {
            if (_flags & 1 != 0) {
                uint8 _slot_index = range_start + offset;
                if (_slot_index != contract_index) {
                    bytes memory _other = protector.reader_data(IProtocolReaderV2(address(this)), _slot_index);
                    if (keccak256(_other) == _payload_hash) return false;
                }
            }
            _flags >>= 1;
        }
        return true;
    }

    /// @notice Finds where the position is for the Protector: held in the position manager, staked in the gauge of
    ///         its pool, or neither.
    /// @dev A burned token id makes ownerOf revert; it is treated as not held and falls through to NONE.
    /// @param protector Protector whose position is checked.
    /// @param token_id Token id of the position.
    /// @param nonfungible_position_manager Position manager of the slot generation.
    /// @param cl_factory CL factory of the slot generation; zero skips the gauge lookup.
    /// @return POOL, STAKED or NONE.
    function _resolveState(
        ProtectorV2 protector,
        uint256 token_id,
        address nonfungible_position_manager,
        address cl_factory
    ) internal view returns (AerodromePositionState) {
        try INonfungiblePositionManager(nonfungible_position_manager).ownerOf(token_id) returns (address _owner) {
            if (_owner == address(protector)) return AerodromePositionState.POOL;
        } catch {}
        if (cl_factory == address(0)) return AerodromePositionState.NONE;
        address _gauge = _resolveGauge(nonfungible_position_manager, cl_factory, token_id);
        if (_gauge == address(0)) return AerodromePositionState.NONE;
        if (_isStakedByProtector(protector, _gauge, token_id)) return AerodromePositionState.STAKED;
        return AerodromePositionState.NONE;
    }

    /// @notice True if the gauge lists the token id among the Protector's staked positions.
    /// @param protector Protector whose stake is checked.
    /// @param gauge Gauge of the position's pool.
    /// @param token_id Token id of the position.
    /// @return True if the position is staked by the Protector in this gauge.
    function _isStakedByProtector(ProtectorV2 protector, address gauge, uint256 token_id)
        internal view returns (bool)
    {
        return ICLGauge(gauge).stakedContains(address(protector), token_id);
    }

    /// @notice Reports principal plus uncollected fees of a position held by the Protector.
    /// @param report Report the amounts are added to, in native token units.
    /// @param protector Protector whose position is reported.
    /// @param nonfungible_position_manager Position manager of the slot generation.
    /// @param token_id Token id of the position.
    function _addPositionTotal(
        BalanceReport memory report,
        ProtectorV2 protector,
        address nonfungible_position_manager,
        uint256 token_id
    ) internal view {
        (,, address _token0, address _token1,,,, uint128 _liq,,, uint128 _owed0, uint128 _owed1) =
            INonfungiblePositionManager(nonfungible_position_manager).positions(token_id);
        if (_liq == 0 && _owed0 == 0 && _owed1 == 0) return;

        (IERC20Extended[] memory _tokens, uint256[] memory _prices, TokenConfig[] memory _configs) =
            protector.getTokensInfo(true, true, true);
        (bool _found0, uint16 _index0) = findPriceSlot(protector, _tokens, IERC20Extended(_token0));
        if (!_found0) return;
        (bool _found1, uint16 _index1) = findPriceSlot(protector, _tokens, IERC20Extended(_token1));
        if (!_found1) return;

        (uint256 _rewards0, uint256 _rewards1) =
            PositionValue.fees(INonfungiblePositionManager(nonfungible_position_manager), token_id);

        uint160 _fair_sqrt_ratio_x96 =
            OraclePriceMath.fairSqrtPriceX96(_prices, _configs, _index0, _index1, protector);
        (uint256 _amount0, uint256 _amount1) = PositionValue.principal(
            INonfungiblePositionManager(nonfungible_position_manager), token_id, _fair_sqrt_ratio_x96
        );

        report.reportBalance(IERC20Extended(_token0), _amount0 + _rewards0, false);
        report.reportBalance(IERC20Extended(_token1), _amount1 + _rewards1, false);
    }

    /// @notice Reports principal of a position staked by the Protector, without fees.
    /// @param report Report the amounts are added to, in native token units.
    /// @param protector Protector whose position is reported.
    /// @param nonfungible_position_manager Position manager of the slot generation.
    /// @param token_id Token id of the position.
    function _addPositionPrincipal(
        BalanceReport memory report,
        ProtectorV2 protector,
        address nonfungible_position_manager,
        uint256 token_id
    ) internal view {
        (,, address _token0, address _token1,,,, uint128 _liq,,,,) =
            INonfungiblePositionManager(nonfungible_position_manager).positions(token_id);
        if (_liq == 0) return;

        (IERC20Extended[] memory _tokens, uint256[] memory _prices, TokenConfig[] memory _configs) =
            protector.getTokensInfo(true, true, true);
        (bool _found0, uint16 _index0) = findPriceSlot(protector, _tokens, IERC20Extended(_token0));
        if (!_found0) return;
        (bool _found1, uint16 _index1) = findPriceSlot(protector, _tokens, IERC20Extended(_token1));
        if (!_found1) return;

        uint160 _fair_sqrt_ratio_x96 =
            OraclePriceMath.fairSqrtPriceX96(_prices, _configs, _index0, _index1, protector);

        (uint256 _amount0, uint256 _amount1) = PositionValue.principal(
            INonfungiblePositionManager(nonfungible_position_manager), token_id, _fair_sqrt_ratio_x96
        );

        report.reportBalance(IERC20Extended(_token0), _amount0, false);
        report.reportBalance(IERC20Extended(_token1), _amount1, false);
    }

    /// @notice Reports the gauge rewards earned by a position staked by the Protector.
    /// @dev Reverts if the gauge can not be resolved: the position was found staked, so its gauge must exist.
    /// @param report Report the amount is added to, in reward token units.
    /// @param protector Protector whose rewards are reported.
    /// @param nonfungible_position_manager Position manager of the slot generation.
    /// @param cl_factory CL factory of the slot generation.
    /// @param token_id Token id of the position.
    function _addStakeReward(
        BalanceReport memory report,
        ProtectorV2 protector,
        address nonfungible_position_manager,
        address cl_factory,
        uint256 token_id
    ) internal view {
        address _gauge = _resolveGauge(nonfungible_position_manager, cl_factory, token_id);
        require(_gauge != address(0), "AERO: gauge");
        address _reward_token = ICLGauge(_gauge).rewardToken();
        if (_reward_token == address(0)) return;
        report.reportBalance(
            IERC20Extended(_reward_token), ICLGauge(_gauge).earned(address(protector), token_id), false
        );
    }

    /// @notice Returns the gauge of the position's pool, or zero if the position, the pool or the gauge does not exist.
    /// @param nonfungible_position_manager Position manager of the slot generation.
    /// @param cl_factory CL factory of the slot generation.
    /// @param token_id Token id of the position.
    /// @return Gauge address, or zero.
    function _resolveGauge(address nonfungible_position_manager, address cl_factory, uint256 token_id)
        internal view returns (address)
    {
        try INonfungiblePositionManager(nonfungible_position_manager).positions(token_id) returns (
            uint96, address, address _token0, address _token1, int24 _tickSpacing,
            int24, int24, uint128, uint256, uint256, uint128, uint128
        ) {
            address _pool = ICLFactory(cl_factory).getPool(_token0, _token1, _tickSpacing);
            if (_pool == address(0)) return address(0);
            return ICLPool(_pool).gauge();
        } catch {
            return address(0);
        }
    }

    /// @notice Checks that the token is visible to balance accounting.
    /// @param protector Protector whose basket and aux registry are checked.
    /// @param token Token to check.
    /// @return found True if the token is a non-synthetic basket token or an active non-synthetic aux registry token.
    function _isAccountedToken(ProtectorV2 protector, address token) internal view returns (bool found) {
        if (token == address(0)) return false;
        (IERC20Extended[] memory _basket, , ) = protector.getTokensInfo(false, false, true);
        (found, ) = findPriceSlot(protector, _basket, IERC20Extended(token));
    }
}
