// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {ProtectorV2, ActionType, TokenConfig} from "../ProtectorV2.sol";
import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {BalanceReport, newReport, findPriceSlot} from "./libraries/BalanceAccumulator.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LiquidityAmounts} from "../interfaces/uniswap/libraries/LiquidityAmounts.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {PositionInfo, PositionInfoLibrary} from "@uniswap/v4-periphery/src/libraries/PositionInfoLibrary.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {OraclePriceMath} from "./libraries/OraclePriceMath.sol";

/// @notice Library that classifies Protector actions on Uniswap V4 positions through the V4 position manager and
///         reports their value.
/// @dev reader_data of a slot is abi.encode(uint256 token_id); token_id = 0 is an unbound slot that reports nothing
///      and allows no liquidity action other than minting; TAKE_PAIR, SWEEP and SETTLE_PAIR are not tied to the slot.
///      The minted position stays invisible to accounting until its token id is bound by writing a slot, and balances
///      are checked after every action, so the value moved into it has to be covered by a donation. Pools with hooks
///      are never allowed. Native currency (address(0)) is accounted as the Protector's WETH.
library UniswapV4PoolLibrary {
    using StateLibrary for IPoolManager;
    using PositionInfoLibrary for PositionInfo;

    /// @notice Position manager modifyLiquidities(unlockData, deadline): the only entry point this library allows.
    bytes4 constant MODIFY_LIQUIDITIES = bytes4(keccak256("modifyLiquidities(bytes,uint256)"));
    /// @notice Fixed-point scale of V4 fee growth values.
    uint256 constant Q128 = 1 << 128;

    /// @notice Sends modifyLiquidities to calldata verification; any other selector is NOT_ALLOWED.
    /// @param selector First 4 bytes of the action calldata.
    /// @return Action type.
    /// @return Callee, always zero; resolved by getActionTypeByCalldata.
    /// @return Approval receiver, always zero; resolved by getActionTypeByCalldata.
    function getActionTypeBySelector(bytes4 selector)
        external
        pure
        returns (ActionType, address, address)
    {
        if (selector == MODIFY_LIQUIDITIES) {
            return (ActionType.CALLDATA_VERIFICATION_NEEDED, address(0), address(0));
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Validates every action inside modifyLiquidities. MINT_POSITION: no hooks, the Protector as owner and
    ///         accounted currencies. INCREASE_LIQUIDITY, DECREASE_LIQUIDITY, BURN_POSITION: the slot's non-zero token
    ///         id, increase also an allowed pool, decrease and burn a pool without hooks. TAKE_PAIR and SWEEP: the
    ///         Protector as recipient. SETTLE_PAIR is allowed as is; any other action is NOT_ALLOWED.
    /// @dev The position manager pulls ERC20 currencies through Permit2, so approvals go to Permit2.
    /// @param protector Protector executing the action.
    /// @param contract_index Reader slot of the position, in the Uniswap V4 range.
    /// @param data Full action calldata, selector included.
    /// @param uniswap_v4_position_manager Uniswap V4 position manager.
    /// @param permit2 Permit2 instance used by the position manager.
    /// @return Action type, ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT or NOT_ALLOWED.
    /// @return Callee, the position manager; zero when not allowed.
    /// @return Approval receiver, Permit2; zero when not allowed.
    function getActionTypeByCalldata(
        ProtectorV2 protector,
        uint8 contract_index,
        bytes calldata data,
        address uniswap_v4_position_manager,
        address permit2
    ) external view returns (ActionType, address, address) {
        if (bytes4(data[:4]) != MODIFY_LIQUIDITIES) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }
        address protector_addr = address(protector);

        bytes memory _protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (_protocol_data.length != 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
        uint256 _id = abi.decode(_protocol_data, (uint256));

        (bytes memory unlock_data,) = abi.decode(data[4:], (bytes, uint256));
        (bytes memory action_bytes, bytes[] memory params) = abi.decode(unlock_data, (bytes, bytes[]));
        if (action_bytes.length != params.length) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }

        for (uint256 i; i < action_bytes.length; i++) {
            uint256 action = uint8(action_bytes[i]);
            bytes memory p = params[i];

            if (action == Actions.MINT_POSITION) {
                if (!_isMintAllowed(p, protector)) {
                    return (ActionType.NOT_ALLOWED, address(0), address(0));
                }
                continue;
            }
            if (
                action == Actions.INCREASE_LIQUIDITY ||
                action == Actions.DECREASE_LIQUIDITY ||
                action == Actions.BURN_POSITION
            ) {
                if (p.length < 0x20) return (ActionType.NOT_ALLOWED, address(0), address(0));
                uint256 token_id;
                assembly { token_id := mload(add(p, 0x20)) }
                if (_id == 0 || _id != token_id) return (ActionType.NOT_ALLOWED, address(0), address(0));
                bool _allowed = action == Actions.INCREASE_LIQUIDITY
                    ? _isPoolAllowed(protector, uniswap_v4_position_manager, token_id)
                    : !_positionHasHooks(uniswap_v4_position_manager, token_id);
                if (!_allowed) return (ActionType.NOT_ALLOWED, address(0), address(0));
                continue;
            }
            if (action == Actions.TAKE_PAIR) {
                if (p.length < 0x60) return (ActionType.NOT_ALLOWED, address(0), address(0));
                address recipient;
                assembly { recipient := mload(add(add(p, 0x20), 0x40)) }
                if (recipient != protector_addr) return (ActionType.NOT_ALLOWED, address(0), address(0));
                continue;
            }
            if (action == Actions.SWEEP) {
                if (p.length < 0x40) return (ActionType.NOT_ALLOWED, address(0), address(0));
                address recipient;
                assembly { recipient := mload(add(add(p, 0x20), 0x20)) }
                if (recipient != protector_addr) return (ActionType.NOT_ALLOWED, address(0), address(0));
                continue;
            }
            if (action != Actions.SETTLE_PAIR) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
        }

        return (ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, uniswap_v4_position_manager, permit2);
    }

    /// @notice Reports the slot's position as its two currencies; an unbound slot or a position not held by the
    ///         Protector reports nothing.
    /// @param protector Protector whose position is reported.
    /// @param contract_index Reader slot of the position, in the Uniswap V4 range.
    /// @param uniswap_v4_pool_manager Uniswap V4 pool manager.
    /// @param uniswap_v4_position_manager Uniswap V4 position manager.
    /// @return report Up to two entries in token units: currency0 and currency1.
    function addTokenBalance(
        ProtectorV2 protector,
        uint8 contract_index,
        IPoolManager uniswap_v4_pool_manager,
        address uniswap_v4_position_manager
    ) external view returns (BalanceReport memory report) {
        report = newReport(2);

        bytes memory _protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (_protocol_data.length == 0) return report;
        require(_protocol_data.length == 32, "UNI4: data");
        uint256 token_id = abi.decode(_protocol_data, (uint256));
        if (token_id == 0) return report;
        if (!_isOwned(uniswap_v4_position_manager, token_id, address(protector))) return report;

        (IERC20Extended[] memory _tokens, uint256[] memory _prices, TokenConfig[] memory _configs) =
            protector.getTokensInfo(true, true, true);

        _addPositionAmounts(
            report, protector, uniswap_v4_pool_manager, uniswap_v4_position_manager,
            _tokens, _prices, _configs, token_id
        );
    }

    /// @notice Reports principal at the oracle price plus uncollected fees of a position; a position with a currency
    ///         outside the accounted set reports nothing.
    /// @param report Report the amounts are added to, in token units.
    /// @param protector Protector whose position is reported.
    /// @param uniswap_v4_pool_manager Uniswap V4 pool manager.
    /// @param uniswap_v4_position_manager Uniswap V4 position manager.
    /// @param _tokens Non-synthetic basket tokens.
    /// @param _prices Basket prices.
    /// @param _configs Basket token configs.
    /// @param token_id Token id of the position.
    function _addPositionAmounts(
        BalanceReport memory report,
        ProtectorV2 protector,
        IPoolManager uniswap_v4_pool_manager,
        address uniswap_v4_position_manager,
        IERC20Extended[] memory _tokens,
        uint256[] memory _prices,
        TokenConfig[] memory _configs,
        uint256 token_id
    ) internal view {
        (PoolKey memory pool_key, PositionInfo info) =
            IPositionManager(uniswap_v4_position_manager).getPoolAndPositionInfo(token_id);
        IERC20Extended token0 = _resolveNative(protector, Currency.unwrap(pool_key.currency0));
        IERC20Extended token1 = _resolveNative(protector, Currency.unwrap(pool_key.currency1));

        (bool found0, uint16 slot0) = findPriceSlot(protector, _tokens, token0);
        (bool found1, uint16 slot1) = findPriceSlot(protector, _tokens, token1);
        if (!found0 || !found1) return;

        uint160 fair_sqrt_price_x96 =
            OraclePriceMath.fairSqrtPriceX96(_prices, _configs, slot0, slot1, protector);

        (uint256 amount0, uint256 amount1) = _getUniswapV4AmountsInPool(
            uniswap_v4_pool_manager,
            PoolId.wrap(keccak256(abi.encode(pool_key))),
            info.tickLower(),
            info.tickUpper(),
            bytes32(token_id),
            uniswap_v4_position_manager,
            fair_sqrt_price_x96
        );
        report.reportBalance(token0, amount0, false);
        report.reportBalance(token1, amount1, false);
    }

    /// @notice Maps V4 native currency address(0) to the Protector's WETH; other tokens pass through.
    /// @param protector Protector whose WETH is used.
    /// @param token Currency address from the pool key.
    /// @return Token used for accounting.
    function _resolveNative(ProtectorV2 protector, address token) internal view returns (IERC20Extended) {
        return token == address(0) ? protector.getToken(protector.NATIVE_INDEX()).token : IERC20Extended(token);
    }

    /// @notice Accepts a slot payload when the position manager is configured, with either an unbound token id 0 or
    ///         a position held by the Protector in an allowed pool that no other active slot of the range already
    ///         names.
    /// @param protector Protector storing the payload.
    /// @param contract_index Reader slot being written.
    /// @param range_start First slot of the Uniswap V4 range.
    /// @param range_length Number of slots in the Uniswap V4 range.
    /// @param data Payload to store, abi.encode(uint256 token_id).
    /// @param uniswap_v4_position_manager Uniswap V4 position manager.
    /// @return True if the payload may be stored.
    function checkReaderData(
        ProtectorV2 protector,
        uint8 contract_index,
        uint8 range_start,
        uint8 range_length,
        bytes calldata data,
        address uniswap_v4_position_manager
    ) external view returns (bool) {
        if (uniswap_v4_position_manager == address(0)) return false;
        if (data.length != 32) return false;
        uint256 _id = abi.decode(data, (uint256));
        if (_id == 0) return true;
        if (!_isOwned(uniswap_v4_position_manager, _id, address(protector))) return false;
        if (!_isPoolAllowed(protector, uniswap_v4_position_manager, _id)) return false;
        return _noCrossSlotDuplicates(protector, contract_index, range_start, range_length, _id);
    }

    /// @notice True if no other active slot of the range is bound to the same token id.
    /// @dev Two active slots with the same token id would report the same position twice.
    /// @param protector Protector storing the payload.
    /// @param contract_index Reader slot being written, skipped in the comparison.
    /// @param range_start First slot of the Uniswap V4 range.
    /// @param range_length Number of slots in the Uniswap V4 range.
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

    /// @notice True if the position NFT belongs to the owner; a reverting ownerOf counts as not owned.
    /// @param uniswap_v4_position_manager Uniswap V4 position manager.
    /// @param token_id Token id of the position.
    /// @param owner Expected owner.
    /// @return True if owned.
    function _isOwned(address uniswap_v4_position_manager, uint256 token_id, address owner)
        internal view returns (bool)
    {
        try IERC721(uniswap_v4_position_manager).ownerOf(token_id) returns (address _owner) {
            return _owner == owner;
        } catch {
            return false;
        }
    }

    /// @notice True if the position's pool has hooks; a reverting lookup counts as no hooks.
    /// @param uniswap_v4_position_manager Uniswap V4 position manager.
    /// @param token_id Token id of the position.
    /// @return True if the pool has hooks.
    function _positionHasHooks(address uniswap_v4_position_manager, uint256 token_id)
        internal view returns (bool)
    {
        try IPositionManager(uniswap_v4_position_manager).getPoolAndPositionInfo(token_id) returns (
            PoolKey memory pool_key, PositionInfo
        ) {
            return address(pool_key.hooks) != address(0);
        } catch {
            return false;
        }
    }

    /// @notice Validates MINT_POSITION params: a pool key without hooks, accounted currencies in sorted order, and the
    ///         Protector as owner.
    /// @dev Reads the ABI-encoded params by word offset: currency0, currency1 and hooks of the pool key, then owner.
    /// @param p ABI-encoded MINT_POSITION params.
    /// @param protector Protector executing the action.
    /// @return True if the mint is allowed.
    function _isMintAllowed(bytes memory p, ProtectorV2 protector) internal view returns (bool) {
        if (p.length < 0x160) return false;
        address currency0;
        address currency1;
        address hooks;
        address owner;
        assembly {
            currency0 := mload(add(add(p, 0x20), 0x00))
            currency1 := mload(add(add(p, 0x20), 0x20))
            hooks := mload(add(add(p, 0x20), 0x80))
            owner := mload(add(add(p, 0x20), 0x140))
        }
        if (hooks != address(0)) return false;
        if (owner != address(protector)) return false;
        if (!_isAccountedCurrency(protector, currency0) || !_isAccountedCurrency(protector, currency1)) return false;
        return currency0 < currency1;
    }

    /// @notice True if the position's pool has no hooks and both currencies are accounted, in sorted order; a
    ///         reverting lookup counts as not allowed.
    /// @param protector Protector whose basket and aux registry are checked.
    /// @param uniswap_v4_position_manager Uniswap V4 position manager.
    /// @param token_id Token id of the position.
    /// @return True if the pool is allowed.
    function _isPoolAllowed(ProtectorV2 protector, address uniswap_v4_position_manager, uint256 token_id)
        internal view returns (bool)
    {
        try IPositionManager(uniswap_v4_position_manager).getPoolAndPositionInfo(token_id) returns (
            PoolKey memory pool_key, PositionInfo
        ) {
            if (address(pool_key.hooks) != address(0)) return false;
            address currency0 = Currency.unwrap(pool_key.currency0);
            address currency1 = Currency.unwrap(pool_key.currency1);
            if (!_isAccountedCurrency(protector, currency0) || !_isAccountedCurrency(protector, currency1)) {
                return false;
            }
            return currency0 < currency1;
        } catch {
            return false;
        }
    }

    /// @notice Computes the position's principal at the given price plus the fees accrued since its last update.
    /// @dev Fee growth differences are computed unchecked, as in Uniswap, where they are expected to wrap.
    /// @param uniswap_v4_pool_manager Uniswap V4 pool manager.
    /// @param pool_id Pool id of the position.
    /// @param tick_lower Lower tick of the position.
    /// @param tick_upper Upper tick of the position.
    /// @param position_id Position salt: the token id.
    /// @param position_owner Owner of the position in the pool manager: the position manager.
    /// @param fair_sqrt_price_x96 Oracle-based sqrt price, Q64.96.
    /// @return amount0 Amount of currency0, principal plus fees.
    /// @return amount1 Amount of currency1, principal plus fees.
    function _getUniswapV4AmountsInPool(
        IPoolManager uniswap_v4_pool_manager,
        PoolId pool_id,
        int24 tick_lower,
        int24 tick_upper,
        bytes32 position_id,
        address position_owner,
        uint160 fair_sqrt_price_x96
    ) internal view returns (uint256 amount0, uint256 amount1) {
        (uint256 fee_growth_inside0_x128, uint256 fee_growth_inside1_x128) =
            uniswap_v4_pool_manager.getFeeGrowthInside(pool_id, tick_lower, tick_upper);
        (uint128 liquidity, uint256 fee_growth_inside0_last_x128, uint256 fee_growth_inside1_last_x128) =
            uniswap_v4_pool_manager.getPositionInfo(pool_id, position_owner, tick_lower, tick_upper, position_id);

        if (liquidity != 0) {
            uint160 sqrt_price_a_x96 = TickMath.getSqrtPriceAtTick(tick_lower);
            uint160 sqrt_price_b_x96 = TickMath.getSqrtPriceAtTick(tick_upper);
            (amount0, amount1) = LiquidityAmounts.getAmountsForLiquidity(
                fair_sqrt_price_x96, sqrt_price_a_x96, sqrt_price_b_x96, liquidity
            );
        }

        unchecked {
            amount0 += Math.mulDiv(fee_growth_inside0_x128 - fee_growth_inside0_last_x128, liquidity, Q128);
            amount1 += Math.mulDiv(fee_growth_inside1_x128 - fee_growth_inside1_last_x128, liquidity, Q128);
        }
    }

    /// @notice Checks that a V4 currency is visible to balance accounting; native address(0) is checked as WETH.
    /// @param protector Protector whose basket and aux registry are checked.
    /// @param currency Currency to check.
    /// @return found True if the currency is a non-synthetic basket token or an active non-synthetic aux registry token.
    function _isAccountedCurrency(ProtectorV2 protector, address currency) internal view returns (bool found) {
        if (currency == address(0)) currency = address(protector.getToken(protector.NATIVE_INDEX()).token);
        (IERC20Extended[] memory _basket, , ) = protector.getTokensInfo(false, false, true);
        (found, ) = findPriceSlot(protector, _basket, IERC20Extended(currency));
    }
}
