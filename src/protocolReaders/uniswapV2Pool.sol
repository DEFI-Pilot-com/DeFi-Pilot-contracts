// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtectorV2, TokenConfig} from "../ProtectorV2.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {BalanceReport, newReport, findPriceSlot} from "./libraries/BalanceAccumulator.sol";
import {IUniswapV2Factory} from "../interfaces/uniswap/v2/IUniswapV2Factory.sol";
import {IUniswapV2Pair} from "../interfaces/uniswap/v2/IUniswapV2Pair.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {OraclePriceMath} from "./libraries/OraclePriceMath.sol";

/// @notice Library that classifies Protector liquidity actions on Uniswap V2 pairs through Router02 and reports the
///         Protector's LP tokens as the two pair tokens.
/// @dev reader_data of a slot is abi.encode(address pair). Router02 pulls the tokens or LP from the Protector, so
///      approvals go to it.
library UniswapV2Pool {
    /// @notice Router02 addLiquidity and removeLiquidity of ERC20 pairs.
    bytes4 internal constant ADD_LIQUIDITY = bytes4(
        keccak256("addLiquidity(address,address,uint256,uint256,uint256,uint256,address,uint256)")
    );
    bytes4 internal constant REMOVE_LIQUIDITY = bytes4(
        keccak256("removeLiquidity(address,address,uint256,uint256,uint256,address,uint256)")
    );

    /// @notice Sends addLiquidity and removeLiquidity to calldata verification when the slot holds a pair; anything
    ///         else is NOT_ALLOWED.
    /// @param protector Protector executing the action.
    /// @param selector First 4 bytes of the action calldata.
    /// @param router Uniswap V2 Router02.
    /// @param contract_index Reader slot of the pair, in the Uniswap V2 range.
    /// @return Action type.
    /// @return Callee, the router; zero when not allowed.
    /// @return Approval receiver, the router; zero when not allowed.
    function getActionTypeBySelector(ProtectorV2 protector, bytes4 selector, address router, uint8 contract_index)
        external
        view
        returns (ActionType, address, address)
    {
        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (abi.decode(protocol_data, (address)) == address(0)) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }
        if (selector == ADD_LIQUIDITY || selector == REMOVE_LIQUIDITY) {
            return (ActionType.CALLDATA_VERIFICATION_NEEDED, router, router);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Validates addLiquidity and removeLiquidity: exact calldata length, the Protector as recipient, both
    ///         tokens accounted, and the factory's pair for the two tokens is the slot's pair.
    /// @dev Amounts and minimums are not checked: the value change is bound by the Protector's delta limit.
    /// @param protector Protector executing the action.
    /// @param data Full action calldata, selector included.
    /// @param contract_index Reader slot of the pair, in the Uniswap V2 range.
    /// @param router Uniswap V2 Router02.
    /// @param factory Uniswap V2 factory.
    /// @return Action type, ALLOWED_WITH_BALANCE_DELTA_LIMIT or NOT_ALLOWED.
    /// @return Callee, the router; zero when not allowed.
    /// @return Approval receiver, the router; zero when not allowed.
    function getActionTypeByCalldata(
        ProtectorV2 protector,
        bytes calldata data,
        uint8 contract_index,
        address router,
        IUniswapV2Factory factory
    ) external view returns (ActionType, address, address) {
        if (data.length < 4) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (router == address(0) || address(factory) == address(0)) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }

        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
        address pair = abi.decode(protocol_data, (address));
        if (pair == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));

        bytes4 selector = bytes4(data[0:4]);
        address tokenA;
        address tokenB;
        address to;

        if (selector == ADD_LIQUIDITY) {
            if (data.length != 4 + 8 * 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
            (tokenA, tokenB,,,,, to,) =
                abi.decode(data[4:], (address, address, uint256, uint256, uint256, uint256, address, uint256));
        } else if (selector == REMOVE_LIQUIDITY) {
            if (data.length != 4 + 7 * 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
            (tokenA, tokenB,,,, to,) =
                abi.decode(data[4:], (address, address, uint256, uint256, uint256, address, uint256));
        } else {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }

        if (to != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (!_isAccountedToken(protector, tokenA) || !_isAccountedToken(protector, tokenB)) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }

        try factory.getPair(tokenA, tokenB) returns (address canonical) {
            if (canonical != pair) return (ActionType.NOT_ALLOWED, address(0), address(0));
        } catch {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }

        return (ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT, router, router);
    }

    /// @notice Reports the Protector's share of the pair as the two pair tokens; an empty slot, a zero LP balance or a
    ///         pair with an unaccounted token reports nothing.
    /// @dev The share is taken of fair reserves: the reserves the pair would hold at the oracle price ratio with the
    ///      same invariant k, so moving the pool price can not inflate the value. Reverts on a malformed slot,
    ///      zero supply or reserves, fair reserves that round to zero, or a zero oracle price or aux rate.
    /// @param protector Protector whose LP is reported.
    /// @param contract_index Reader slot of the pair, in the Uniswap V2 range.
    /// @return report Up to two entries in token units: token0 and token1.
    function addTokenBalances(ProtectorV2 protector, uint8 contract_index)
        external
        view
        returns (BalanceReport memory report)
    {
        report = newReport(2);

        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length == 0) return report;
        require(protocol_data.length == 32, "UNI2: data");
        address pair_address = abi.decode(protocol_data, (address));
        require(pair_address != address(0), "UNI2: pair");

        uint256 liquidity = IERC20Extended(pair_address).balanceOf(address(protector));
        if (liquidity == 0) return report;

        uint256 total_supply = IERC20Extended(pair_address).totalSupply();
        require(total_supply != 0, "UNI2: lp supply");

        (uint112 reserve0, uint112 reserve1,) = IUniswapV2Pair(pair_address).getReserves();
        require(reserve0 != 0 && reserve1 != 0, "UNI2: reserves");

        (IERC20Extended[] memory tokens, uint256[] memory prices, TokenConfig[] memory configs)
            = protector.getTokensInfo(true, true, true);

        IERC20Extended token0 = IERC20Extended(IUniswapV2Pair(pair_address).token0());
        IERC20Extended token1 = IERC20Extended(IUniswapV2Pair(pair_address).token1());
        (bool found0, uint16 slot0) = findPriceSlot(protector, tokens, token0);
        (bool found1, uint16 slot1) = findPriceSlot(protector, tokens, token1);
        if (!found0 || !found1) return report;

        (uint256 fair_reserve_0, uint256 fair_reserve_1) =
            _fairReserves(uint256(reserve0) * uint256(reserve1), prices, configs, slot0, slot1, protector);
        require(fair_reserve_0 != 0 && fair_reserve_1 != 0, "UNI2: fair reserves");

        report.reportBalance(token0, liquidity * fair_reserve_0 / total_supply, false);
        report.reportBalance(token1, liquidity * fair_reserve_1 / total_supply, false);
    }

    /// @notice Accepts a slot payload naming a pair that the Uniswap V2 factory returns for its own two tokens, and that
    ///         no other slot of the range already stores.
    /// @dev The tokens are not required to be accounted here; actions on the slot are rejected until they are.
    /// @param protector Protector storing the payload.
    /// @param factory Uniswap V2 factory.
    /// @param contract_index Reader slot being written.
    /// @param range_start First slot of the Uniswap V2 range.
    /// @param range_length Number of slots in the Uniswap V2 range.
    /// @param data Payload to store, abi.encode(address pair).
    /// @return True if the payload may be stored.
    function isPairAllowed(
        ProtectorV2 protector,
        IUniswapV2Factory factory,
        uint8 contract_index,
        uint8 range_start,
        uint8 range_length,
        bytes calldata data
    ) external view returns (bool) {
        if (data.length != 32) return false;
        if (!_isUniqueInRange(protector, contract_index, range_start, range_length, data)) return false;

        address pair_address = abi.decode(data, (address));
        if (pair_address == address(0) || address(factory) == address(0)) return false;

        address token0;
        address token1;
        try IUniswapV2Pair(pair_address).token0() returns (address t0) {
            token0 = t0;
        } catch {
            return false;
        }
        try IUniswapV2Pair(pair_address).token1() returns (address t1) {
            token1 = t1;
        } catch {
            return false;
        }
        if (token0 == address(0) || token1 == address(0)) return false;

        try factory.getPair(token0, token1) returns (address canonical) {
            if (canonical != pair_address) return false;
        } catch {
            return false;
        }

        return true;
    }

    /// @notice True if no other slot of the range stores the same payload.
    /// @dev Two slots with the same pair would report the same LP twice.
    /// @param protector Protector storing the payload.
    /// @param currentIndex Reader slot being written, skipped in the comparison.
    /// @param rangeStart First slot of the Uniswap V2 range.
    /// @param rangeLength Number of slots in the Uniswap V2 range.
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

    /// @notice Computes the reserves the pair would hold at the oracle price ratio for the same invariant k:
    ///         reserve0 = sqrt(k * price1 / price0), reserve1 = k / reserve0.
    /// @param invariant_k Product of the current reserves.
    /// @param prices Basket prices from the Protector.
    /// @param configs Basket token configs from the Protector.
    /// @param index0 Price slot of token0.
    /// @param index1 Price slot of token1.
    /// @param protector Protector whose prices are used.
    /// @return fair_reserve_0 Fair reserve of token0, in token units; zero if it rounds to zero.
    /// @return fair_reserve_1 Fair reserve of token1, in token units.
    function _fairReserves(
        uint256 invariant_k,
        uint256[] memory prices,
        TokenConfig[] memory configs,
        uint16 index0,
        uint16 index1,
        ProtectorV2 protector
    ) internal view returns (uint256 fair_reserve_0, uint256 fair_reserve_1) {
        (uint256 token0_usd_value_numerator, uint256 token0_usd_value_scale) =
            OraclePriceMath.normalizedPriceBySlot(prices, configs, index0, protector);
        (uint256 token1_usd_value_numerator, uint256 token1_usd_value_scale) =
            OraclePriceMath.normalizedPriceBySlot(prices, configs, index1, protector);

        uint256 price_ratio_numerator;
        uint256 price_ratio_denominator;
        if (token0_usd_value_scale >= token1_usd_value_scale) {
            price_ratio_numerator =
                token1_usd_value_numerator * (10 ** (token0_usd_value_scale - token1_usd_value_scale));
            price_ratio_denominator = token0_usd_value_numerator;
        } else {
            price_ratio_numerator = token1_usd_value_numerator;
            price_ratio_denominator =
                token0_usd_value_numerator * (10 ** (token1_usd_value_scale - token0_usd_value_scale));
        }

        fair_reserve_0 = Math.sqrt(Math.mulDiv(invariant_k, price_ratio_numerator, price_ratio_denominator));
        if (fair_reserve_0 == 0) return (0, 0);
        fair_reserve_1 = invariant_k / fair_reserve_0;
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
