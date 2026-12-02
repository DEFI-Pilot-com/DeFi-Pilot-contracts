// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {ProtectorV2, ActionType, TokenConfig} from "../ProtectorV2.sol";
import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {BalanceReport, newReport, findPriceSlot} from "./libraries/BalanceAccumulator.sol";
import {INonfungiblePositionManager} from "../interfaces/pancake/interfaces/INonfungiblePositionManager.sol";
import {PositionValue} from "../interfaces/pancake/libraries/PositionValue.sol";
import {IMasterChefV3} from "../interfaces/pancake/IMasterChefV3.sol";
import {OraclePriceMath} from "./libraries/OraclePriceMath.sol";
import {IPancakeV3Pool} from "../interfaces/pancake/v3-core/IPancakeV3Pool.sol";
import {IPancakeV3LmPool} from "../interfaces/pancake/IPancakeV3LmPool.sol";
import {FixedPoint128} from "../interfaces/pancake/libraries/FixedPoint128.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

/// @notice Library that classifies Protector interactions with PancakeSwap V3 positions, both held by the Protector
///         and staked in MasterChefV3, and reports their value.
/// @dev reader_data of a slot is abi.encode(uint256 token_id); token_id = 0 is an unbound slot that reports nothing.
///      Mint does not read the slot. The minted position stays invisible to accounting until its token id is bound
///      by writing a slot, and balances are checked after every action, so the value moved into it has to be
///      covered by a donation.
library PancakeLibrary {
    /// @notice Where the slot's position is: held by the Protector in the position manager, staked by the Protector
    ///         in MasterChefV3, or neither (NONE).
    enum PancakePositionState { NONE, POOL, STAKED }

    /// @notice Scale of the farm's CAKE-per-second rate, as the LMPool divides it out.
    uint256 internal constant LM_REWARD_PRECISION = 1e12;

    /// @notice Sends every supported position manager and MasterChefV3 selector to calldata verification; any other
    ///         selector is NOT_ALLOWED.
    /// @dev Callee is left zero: it depends on the position state and is resolved by getActionTypeByCalldata.
    ///      collect has the same selector on the position manager and MasterChefV3.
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
            selector == INonfungiblePositionManager.safeTransferFrom.selector ||
            selector == IMasterChefV3.withdraw.selector ||
            selector == IMasterChefV3.harvest.selector
        ) action_type = ActionType.CALLDATA_VERIFICATION_NEEDED;

        return (action_type, address(0), address(0));
    }

    /// @notice Validates position manager and MasterChefV3 calldata against the slot's position.
    /// @dev Mint needs the Protector as recipient and accounted tokens. Other actions need the slot's token id and
    ///      depend on the position state: a held position may change liquidity, collect fees and withdrawn liquidity
    ///      to the Protector, be burned, or be staked by transferring it to MasterChefV3; a staked position may be
    ///      withdrawn, harvested or have its fees collected, always to the Protector.
    /// @param protector Protector executing the action.
    /// @param contract_index Reader slot of the position, in the Pancake range.
    /// @param data Full action calldata, selector included.
    /// @param nonfungible_position_manager PancakeSwap V3 position manager.
    /// @param master_chef_v3 MasterChefV3 farm.
    /// @return Action type, NOT_ALLOWED if any check fails.
    /// @return Callee: the position manager for a held position and mint, MasterChefV3 for a staked one; zero when
    ///         not allowed.
    /// @return Approval receiver, same as the callee.
    function getActionTypeByCalldata(
        ProtectorV2 protector,
        uint8 contract_index,
        bytes calldata data,
        address nonfungible_position_manager,
        address master_chef_v3
    ) external view returns (ActionType, address, address) {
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

        bytes memory _protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (_protocol_data.length != 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
        uint256 _slot_id = abi.decode(_protocol_data, (uint256));
        if (_slot_id == 0) return (ActionType.NOT_ALLOWED, address(0), address(0));

        PancakePositionState state = _resolveState(protector, _slot_id, nonfungible_position_manager, master_chef_v3);

        if (state == PancakePositionState.POOL) {
            if (_selector == INonfungiblePositionManager.increaseLiquidity.selector) {
                INonfungiblePositionManager.IncreaseLiquidityParams memory _params =
                    abi.decode(data[4:], (INonfungiblePositionManager.IncreaseLiquidityParams));
                if (_params.tokenId != _slot_id) return (ActionType.NOT_ALLOWED, address(0), address(0));
                (,, address _token0, address _token1,,,,,,,,) =
                    INonfungiblePositionManager(nonfungible_position_manager).positions(_slot_id);
                if (!_isAccountedToken(protector, _token0) || !_isAccountedToken(protector, _token1)) {
                    return (ActionType.NOT_ALLOWED, address(0), address(0));
                }
                return _liquidityAction(protector, _slot_id, nonfungible_position_manager);
            }

            if (_selector == INonfungiblePositionManager.decreaseLiquidity.selector) {
                INonfungiblePositionManager.DecreaseLiquidityParams memory _params =
                    abi.decode(data[4:], (INonfungiblePositionManager.DecreaseLiquidityParams));
                if (_params.tokenId != _slot_id) return (ActionType.NOT_ALLOWED, address(0), address(0));
                return _liquidityAction(protector, _slot_id, nonfungible_position_manager);
            }

            if (_selector == INonfungiblePositionManager.collect.selector) {
                INonfungiblePositionManager.CollectParams memory _params =
                    abi.decode(data[4:], (INonfungiblePositionManager.CollectParams));
                if (_params.tokenId != _slot_id) return (ActionType.NOT_ALLOWED, address(0), address(0));
                if (_params.recipient != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
                return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, nonfungible_position_manager, nonfungible_position_manager);
            }

            if (_selector == INonfungiblePositionManager.burn.selector) {
                uint256 _token_id = abi.decode(data[4:], (uint256));
                if (_token_id != _slot_id) return (ActionType.NOT_ALLOWED, address(0), address(0));
                return (ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE, nonfungible_position_manager, nonfungible_position_manager);
            }

            if (_selector == INonfungiblePositionManager.safeTransferFrom.selector) {
                if (master_chef_v3 == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));
                (address _from, address _to, uint256 _token_id) =
                    abi.decode(data[4:], (address, address, uint256));
                if (_from != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
                if (_to != master_chef_v3) return (ActionType.NOT_ALLOWED, address(0), address(0));
                if (_token_id != _slot_id) return (ActionType.NOT_ALLOWED, address(0), address(0));
                return (ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE, nonfungible_position_manager, nonfungible_position_manager);
            }

            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }

        if (state == PancakePositionState.STAKED) {
            if (_selector == IMasterChefV3.withdraw.selector) {
                (uint256 _token_id, address _to) = abi.decode(data[4:], (uint256, address));
                if (_token_id != _slot_id) return (ActionType.NOT_ALLOWED, address(0), address(0));
                if (_to != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
                return (ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, master_chef_v3, master_chef_v3);
            }

            if (_selector == IMasterChefV3.harvest.selector) {
                (uint256 _token_id, address _to) = abi.decode(data[4:], (uint256, address));
                if (_token_id != _slot_id) return (ActionType.NOT_ALLOWED, address(0), address(0));
                if (_to != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
                return (ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, master_chef_v3, master_chef_v3);
            }

            if (_selector == IMasterChefV3.collect.selector) {
                IMasterChefV3.CollectParams memory _params = abi.decode(data[4:], (IMasterChefV3.CollectParams));
                if (_params.tokenId != _slot_id) return (ActionType.NOT_ALLOWED, address(0), address(0));
                if (_params.recipient != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
                return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, master_chef_v3, master_chef_v3);
            }

            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }

        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Allows increaseLiquidity or decreaseLiquidity only while the Protector holds the position NFT.
    /// @param protector Protector executing the action.
    /// @param token_id Token id of the slot's position.
    /// @param nonfungible_position_manager PancakeSwap V3 position manager.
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

    /// @notice Reports the slot's position: principal plus uncollected fees, plus pending CAKE while it is staked.
    ///         An unbound slot or a position gone from the Protector reports nothing.
    /// @dev Principal is valued at the oracle price of the pair, not at the pool's current price. A position with a
    ///      token outside the accounted set reports neither principal nor fees.
    /// @param protector Protector whose position is reported.
    /// @param contract_index Reader slot of the position, in the Pancake range.
    /// @param nonfungible_position_manager PancakeSwap V3 position manager.
    /// @param master_chef_v3 MasterChefV3 farm.
    /// @param cake CAKE token; zero skips pending CAKE.
    /// @return report Up to three entries in token units: token0, token1 and CAKE.
    function addTokenBalance(
        ProtectorV2 protector,
        uint8 contract_index,
        address nonfungible_position_manager,
        address master_chef_v3,
        address cake
    ) external view returns (BalanceReport memory report) {
        report = newReport(3);

        bytes memory _protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (_protocol_data.length == 0) return report;
        require(_protocol_data.length == 32, "PCS: data");
        uint256 _token_id = abi.decode(_protocol_data, (uint256));
        if (_token_id == 0) return report;

        PancakePositionState _state =
            _resolveState(protector, _token_id, nonfungible_position_manager, master_chef_v3);
        if (_state == PancakePositionState.NONE) return report;

        _addPositionAmounts(report, protector, nonfungible_position_manager, _token_id);
        if (_state == PancakePositionState.STAKED && cake != address(0)) {
            report.reportBalance(IERC20Extended(cake), _pendingCake(master_chef_v3, cake, _token_id), false);
        }
    }

    /// @notice CAKE that harvest or withdraw would pay for the staked position now.
    /// @dev pendingCake plus the CAKE the LMPool accrued since its last update, which harvest adds before paying.
    ///      In emergency the farm pays only the stored reward. Capped at the farm's CAKE balance, as the farm caps
    ///      its transfer. Two floors sum to at most the floor of the sum, so the extra never pushes the report above
    ///      the payout on its own; a wrapping growth delta is the one case pendingCake itself can overstate.
    /// @param master_chef_v3 MasterChefV3 farm.
    /// @param cake CAKE token.
    /// @param token_id Token id of the staked position.
    /// @return CAKE owed to the position.
    function _pendingCake(address master_chef_v3, address cake, uint256 token_id) internal view returns (uint256) {
        (, uint128 _boost_liquidity, int24 _tick_lower, int24 _tick_upper, uint256 _growth_inside, uint256 _reward,,
            uint256 _pid,) = IMasterChefV3(master_chef_v3).userPositionInfos(token_id);

        uint256 _owed = IMasterChefV3(master_chef_v3).emergency()
            ? _reward
            : IMasterChefV3(master_chef_v3).pendingCake(token_id)
                + _accruedSinceUpdate(master_chef_v3, _pid, _tick_lower, _tick_upper, _growth_inside, _boost_liquidity);

        return Math.min(_owed, IERC20Extended(cake).balanceOf(master_chef_v3));
    }

    /// @notice CAKE the position earned since the LMPool last accumulated rewards, which pendingCake leaves out.
    /// @dev Replays LMPool.accumulateReward up to block.timestamp. Only an in-range position grows. A position
    ///      whose current growth is below its stored growth, or whose growth would wrap past 2^256 after the update,
    ///      gets nothing, so a farm version that pays 0 there is not overstated.
    /// @param master_chef_v3 MasterChefV3 farm.
    /// @param pid Farm pool id of the position.
    /// @param tick_lower Lower tick of the position.
    /// @param tick_upper Upper tick of the position.
    /// @param growth_inside Reward growth inside the range stored for the position, Q128.
    /// @param boost_liquidity Boosted liquidity the farm pays on.
    /// @return CAKE accrued since the LMPool's last update.
    function _accruedSinceUpdate(
        address master_chef_v3,
        uint256 pid,
        int24 tick_lower,
        int24 tick_upper,
        uint256 growth_inside,
        uint128 boost_liquidity
    ) internal view returns (uint256) {
        (, address _v3_pool,,,,,) = IMasterChefV3(master_chef_v3).poolInfo(pid);
        address _lm_pool = IPancakeV3Pool(_v3_pool).lmPool();
        if (_lm_pool == address(0)) return 0;

        (, int24 _tick,,,,,) = IPancakeV3Pool(_v3_pool).slot0();
        if (_tick < tick_lower || _tick >= tick_upper) return 0;
        uint256 _current_inside = IPancakeV3LmPool(_lm_pool).getRewardGrowthInside(tick_lower, tick_upper);
        if (_current_inside < growth_inside) return 0;

        uint128 _lm_liquidity = IPancakeV3LmPool(_lm_pool).lmLiquidity();
        uint32 _last = IPancakeV3LmPool(_lm_pool).lastRewardTimestamp();
        uint32 _now = uint32(block.timestamp);
        if (_lm_liquidity == 0 || _now <= _last) return 0;

        (uint256 _cake_per_second, uint256 _end_time) = IMasterChefV3(master_chef_v3).getLatestPeriodInfoByPid(pid);
        uint32 _end = uint32(_end_time);
        uint32 _duration;
        if (_end > _now) _duration = _now - _last;
        else if (_end > _last) _duration = _end - _last;
        if (_duration == 0) return 0;

        uint256 _growth = Math.mulDiv(
            _duration, Math.mulDiv(_cake_per_second, FixedPoint128.Q128, LM_REWARD_PRECISION), _lm_liquidity
        );
        if (_growth > type(uint256).max - _current_inside) return 0;
        return Math.mulDiv(_growth, boost_liquidity, FixedPoint128.Q128);
    }

    /// @notice Accepts a slot payload when the position manager is configured, with either an unbound token id 0 or a
    ///         position held or staked by the Protector that no other active slot of the range already names.
    /// @param protector Protector storing the payload.
    /// @param contract_index Reader slot being written.
    /// @param range_start First slot of the Pancake range.
    /// @param range_length Number of slots in the Pancake range.
    /// @param data Payload to store, abi.encode(uint256 token_id).
    /// @param nonfungible_position_manager PancakeSwap V3 position manager.
    /// @param master_chef_v3 MasterChefV3 farm; zero skips the staking lookup.
    /// @return True if the payload may be stored.
    function checkReaderData(
        ProtectorV2 protector,
        uint8 contract_index,
        uint8 range_start,
        uint8 range_length,
        bytes calldata data,
        address nonfungible_position_manager,
        address master_chef_v3
    ) external view returns (bool) {
        if (nonfungible_position_manager == address(0)) return false;
        if (data.length != 32) return false;
        uint256 _id = abi.decode(data, (uint256));
        if (_id == 0) return true;
        if (
            _resolveState(protector, _id, nonfungible_position_manager, master_chef_v3)
                == PancakePositionState.NONE
        ) return false;
        return _noCrossSlotDuplicates(protector, contract_index, range_start, range_length, _id);
    }

    /// @notice True if no other active slot of the range is bound to the same token id.
    /// @dev Two active slots with the same token id would report the same position twice.
    /// @param protector Protector storing the payload.
    /// @param contract_index Reader slot being written, skipped in the comparison.
    /// @param range_start First slot of the Pancake range.
    /// @param range_length Number of slots in the Pancake range.
    /// @param id Token id to bind.
    /// @return True if the token id is not bound elsewhere in the range.
    function _noCrossSlotDuplicates(
        ProtectorV2 protector,
        uint8 contract_index,
        uint8 range_start,
        uint8 range_length,
        uint256 id
    ) internal view returns (bool) {
        bytes memory _flags_raw = protector.reader_data(IProtocolReaderV2(address(this)), type(uint8).max);
        if (_flags_raw.length == 0) return true;
        uint256 _flags = uint256(bytes32(_flags_raw)) >> range_start;
        for (uint8 offset; _flags != 0 && offset < range_length; offset++) {
            if (_flags & 1 != 0) {
                uint8 _slot = range_start + offset;
                if (_slot != contract_index) {
                    bytes memory _other = protector.reader_data(IProtocolReaderV2(address(this)), _slot);
                    if (_other.length == 32 && abi.decode(_other, (uint256)) == id) return false;
                }
            }
            _flags >>= 1;
        }
        return true;
    }

    /// @notice Finds where the position is for the Protector: staked in MasterChefV3, held in the position manager,
    ///         or neither.
    /// @dev A burned token makes ownerOf revert; it counts as not found. A reverting farm lookup reverts.
    /// @param protector Protector whose position is checked.
    /// @param token_id Token id of the position.
    /// @param nonfungible_position_manager PancakeSwap V3 position manager.
    /// @param master_chef_v3 MasterChefV3 farm; zero skips the staking lookup.
    /// @return STAKED, POOL or NONE.
    function _resolveState(
        ProtectorV2 protector,
        uint256 token_id,
        address nonfungible_position_manager,
        address master_chef_v3
    ) internal view returns (PancakePositionState) {
        if (master_chef_v3 != address(0)) {
            (,,,,,, address _user,,) = IMasterChefV3(master_chef_v3).userPositionInfos(token_id);
            if (_user == address(protector)) return PancakePositionState.STAKED;
        }
        try INonfungiblePositionManager(nonfungible_position_manager).ownerOf(token_id) returns (address _owner) {
            if (_owner == address(protector)) return PancakePositionState.POOL;
        } catch {}
        return PancakePositionState.NONE;
    }

    /// @notice Reports principal at the oracle price plus uncollected fees of a position.
    /// @param report Report the amounts are added to, in token units.
    /// @param protector Protector whose position is reported.
    /// @param nonfungible_position_manager PancakeSwap V3 position manager.
    /// @param token_id Token id of the position.
    function _addPositionAmounts(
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
