// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {ProtectorV2, ActionType, TokenConfig} from "../ProtectorV2.sol";
import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {INonfungiblePositionManager} from "../interfaces/uniswap/INonfungiblePositionManager.sol";
import {PositionValue} from "../interfaces/uniswap/libraries/PositionValue.sol";
import {OraclePriceMath} from "./libraries/OraclePriceMath.sol";
import {Balances, findPriceSlot} from "./libraries/BalanceAccumulator.sol";

/// @notice Library that classifies Protector actions on Uniswap V3 positions and reports their value.
/// @dev reader_data of a slot is abi.encode(uint256 token_id); token_id = 0 is an unbound slot that reports nothing
///      and allows only mint. The minted position stays invisible to accounting until its token id is bound by
///      writing a slot, and balances are checked after every action, so the value moved into it has to be covered by
///      a donation. The calling reader passes the slot payload in for action checks and balances.
library UniswapV3PoolLibrary {
    /// @notice Sends every supported position manager selector to calldata verification; any other selector is
    ///         NOT_ALLOWED.
    /// @param selector First 4 bytes of the action calldata.
    /// @return action_type CALLDATA_VERIFICATION_NEEDED for a supported selector, NOT_ALLOWED otherwise.
    /// @return Callee, always zero; resolved by getActionTypeByCalldata.
    /// @return Approval receiver, always zero; resolved by getActionTypeByCalldata.
    function getActionTypeBySelector(bytes4 selector) internal pure
        returns (ActionType action_type, address, address)
    {
        if (
            selector == INonfungiblePositionManager.mint.selector ||
            selector == INonfungiblePositionManager.increaseLiquidity.selector ||
            selector == INonfungiblePositionManager.decreaseLiquidity.selector ||
            selector == INonfungiblePositionManager.collect.selector ||
            selector == INonfungiblePositionManager.burn.selector
        ) action_type = ActionType.CALLDATA_VERIFICATION_NEEDED;

        return (action_type, address(0), address(0));
    }

    /// @notice Validates position manager calldata against the slot's position: mint needs the Protector as recipient
    ///         and accounted tokens; increase and decrease liquidity need the slot's token id held by the Protector,
    ///         increase also accounted tokens; collect needs the slot's token id and the Protector as recipient; burn
    ///         needs the slot's token id.
    /// @param protector Protector executing the action.
    /// @param data Full action calldata, selector included.
    /// @param protocol_data Slot payload, abi.encode(uint256 token_id).
    /// @param nonfungible_position_manager Uniswap V3 position manager.
    /// @return Action type, NOT_ALLOWED if any check fails.
    /// @return Callee, the position manager; zero when not allowed.
    /// @return Approval receiver, the position manager; zero when not allowed.
    function getActionTypeByCalldata(
        ProtectorV2 protector,
        bytes calldata data,
        bytes memory protocol_data,
        address nonfungible_position_manager
    ) external view returns (ActionType, address, address) {
        if (protocol_data.length != 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
        uint256 _id = abi.decode(protocol_data, (uint256));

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

        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Allows increaseLiquidity or decreaseLiquidity only while the Protector holds the position NFT.
    /// @param protector Protector executing the action.
    /// @param token_id Token id of the slot's position.
    /// @param nonfungible_position_manager Uniswap V3 position manager.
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

    /// @notice Values one position and books its two legs.
    /// @dev Both legs are assets — a position carries no debt. The function books nothing when the position
    ///      contributes nothing: no data, not owned, empty, or a leg the strategy cannot price.
    ///      Principal is valued at the oracle price of the pair, not at the pool's current price, plus uncollected fees.
    /// @param balances Accumulator the two legs are added to, in token units.
    /// @param protector Protector whose position is reported.
    /// @param protocol_data Slot payload, abi.encode(uint256 token_id).
    /// @param nonfungible_position_manager Uniswap V3 position manager.
    function addTokenBalance(
        Balances memory balances,
        ProtectorV2 protector,
        bytes memory protocol_data,
        address nonfungible_position_manager
    ) internal view {
        if (protocol_data.length == 0) return;
        require(protocol_data.length == 32, "UNI3: data");
        uint256 _token_id = abi.decode(protocol_data, (uint256));
        if (_token_id == 0) return;
        if (!_isOwned(_token_id, address(protector), nonfungible_position_manager)) return;

        (,, address _token0, address _token1,,,, uint128 _liq,,, uint128 _owed0, uint128 _owed1) =
            INonfungiblePositionManager(nonfungible_position_manager).positions(_token_id);
        if (_liq == 0 && _owed0 == 0 && _owed1 == 0) return;

        (IERC20Extended[] memory _tokens, uint256[] memory _prices, TokenConfig[] memory _configs) =
            protector.getTokensInfo(true, true, true);

        (bool _found0, uint16 _slot0) = balances.priceSlot(_tokens, IERC20Extended(_token0));
        if (!_found0) return;
        (bool _found1, uint16 _slot1) = balances.priceSlot(_tokens, IERC20Extended(_token1));
        if (!_found1) return;

        (uint256 _rewards0, uint256 _rewards1) =
            PositionValue.fees(INonfungiblePositionManager(nonfungible_position_manager), _token_id);

        uint160 _fair_sqrt_ratio_x96 =
            OraclePriceMath.fairSqrtPriceX96(_prices, _configs, _slot0, _slot1, protector);
        (uint256 _amount0, uint256 _amount1) = PositionValue.principal(
            INonfungiblePositionManager(nonfungible_position_manager), _token_id, _fair_sqrt_ratio_x96
        );

        balances.addBalance(IERC20Extended(_token0), _rewards0 + _amount0, false);
        balances.addBalance(IERC20Extended(_token1), _rewards1 + _amount1, false);
    }

    /// @notice Accepts a slot payload with an unbound token id 0, or a position held by the Protector that no other
    ///         active slot of the range already names.
    /// @param protector Protector storing the payload.
    /// @param reader Reader under which the slots are stored on the Protector.
    /// @param contract_index Reader slot being written.
    /// @param range_start First slot of the Uniswap V3 range.
    /// @param range_length Number of slots in the Uniswap V3 range.
    /// @param data Payload to store, abi.encode(uint256 token_id).
    /// @param nonfungible_position_manager Uniswap V3 position manager.
    /// @return True if the payload may be stored.
    function checkReaderData(
        ProtectorV2 protector,
        IProtocolReaderV2 reader,
        uint8 contract_index,
        uint8 range_start,
        uint8 range_length,
        bytes calldata data,
        address nonfungible_position_manager
    ) external view returns (bool) {
        if (data.length != 32) return false;
        uint256 _id = abi.decode(data, (uint256));
        if (_id == 0) return true;
        if (!_isOwned(_id, address(protector), nonfungible_position_manager)) return false;
        return _noCrossSlotDuplicates(protector, reader, contract_index, range_start, range_length, _id);
    }

    /// @notice True if no other active slot of the range is bound to the same token id.
    /// @dev Two active slots with the same token id would report the same position twice.
    /// @param protector Protector storing the payload.
    /// @param reader Reader under which the slots are stored on the Protector.
    /// @param contract_index Reader slot being written, skipped in the comparison.
    /// @param range_start First slot of the Uniswap V3 range.
    /// @param range_length Number of slots in the Uniswap V3 range.
    /// @param id Token id to bind.
    /// @return True if the token id is not bound elsewhere in the range.
    function _noCrossSlotDuplicates(
        ProtectorV2 protector,
        IProtocolReaderV2 reader,
        uint8 contract_index,
        uint8 range_start,
        uint8 range_length,
        uint256 id
    ) internal view returns (bool) {
        bytes memory _flags_raw = protector.reader_data(reader, type(uint8).max);
        if (_flags_raw.length == 0) return true;
        uint256 _flags = uint256(bytes32(_flags_raw)) >> range_start;
        for (uint8 offset; _flags != 0 && offset < range_length; offset++) {
            if (_flags & 1 != 0) {
                uint8 _slot = range_start + offset;
                if (_slot != contract_index) {
                    bytes memory _other = protector.reader_data(reader, _slot);
                    if (_other.length == 32 && abi.decode(_other, (uint256)) == id) return false;
                }
            }
            _flags >>= 1;
        }
        return true;
    }

    /// @notice True if the position NFT belongs to the owner; a reverting ownerOf (for example a burned token) counts
    ///         as not owned.
    /// @param token_id Token id of the position.
    /// @param owner Expected owner.
    /// @param nonfungible_position_manager Uniswap V3 position manager.
    /// @return True if owned.
    function _isOwned(uint256 token_id, address owner, address nonfungible_position_manager)
        internal view returns (bool)
    {
        try INonfungiblePositionManager(nonfungible_position_manager).ownerOf(token_id) returns (address _owner) {
            return _owner == owner;
        } catch {
            return false;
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
