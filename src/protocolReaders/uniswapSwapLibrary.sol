// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, ActionType} from "../ProtectorV2.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {findPriceSlot} from "./libraries/BalanceAccumulator.sol";
import {IV4Router} from "@uniswap/v4-periphery/src/interfaces/IV4Router.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

/// @notice Reader exposing Uniswap Universal Router swap actions for Protector.
/// @dev A single V3, V2 or single-pool V4 exact-in swap is allowed. A native-input V4 swap can end with an ETH sweep.
///      The router pulls ERC20 input through Permit2. A separate Permit2 action sets the allowance for the router.
///      The router applies the swap amounts and minimum output. The Protector checks the resulting balance change.
library UniswapUniversalSwapRouterLibrary {
    bytes4 constant EXECUTE_WITH_DEADLINE = bytes4(keccak256("execute(bytes,bytes[],uint256)"));
    bytes4 constant EXECUTE = bytes4(keccak256("execute(bytes,bytes[])"));

    /// @notice Router commands of exact-in swaps through V3 and V2 pools.
    uint8 constant CMD_V3_SWAP_EXACT_IN = 0x00;
    uint8 constant CMD_V2_SWAP_EXACT_IN = 0x08;

    /// @notice Packed V3 path layout: a token address, then per hop a 3-byte fee and the next token address.
    uint256 constant ADDR_SIZE = 20;
    uint256 constant V3_HOP_SIZE = 23;
    /// @notice Router command of a V4 swap, executed as a list of V4 router actions.
    uint8 constant CMD_V4_SWAP = 0x10;
    uint8 constant CMD_SWEEP = 0x04;

    /// @notice Robinhood chain id, where the V4 router uses its own exact-input-single params layout.
    uint256 constant ROBINHOOD_CHAIN_ID = 4663;

    /// @notice V4 exact-input-single params on Robinhood chain: the standard layout plus minHopPriceX36.
    struct RobinhoodExactInputSingleParams {
        PoolKey poolKey;
        bool zeroForOne;
        uint128 amountIn;
        uint128 amountOutMinimum;
        uint256 minHopPriceX36;
        bytes hookData;
    }

    /// @notice Sends both router execute selectors to calldata verification; any other selector is NOT_ALLOWED.
    /// @param selector First 4 bytes of the action calldata.
    /// @param router Uniswap Universal Router.
    /// @param permit2 Permit2 instance used by the router.
    /// @return Action type.
    /// @return Callee, the router; zero when not allowed.
    /// @return Approval receiver, Permit2; zero when not allowed.
    function getActionTypeBySelector(bytes4 selector, address router, address permit2)
        internal pure returns (ActionType, address, address)
    {
        if (selector == EXECUTE_WITH_DEADLINE || selector == EXECUTE) {
            return (ActionType.CALLDATA_VERIFICATION_NEEDED, router, permit2);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Validates a router execute call with one swap and an optional native V4 refund.
    /// @param protector Protector executing the swap.
    /// @param data Full action calldata, selector included.
    /// @param router Uniswap Universal Router.
    /// @param permit2 Permit2 instance used by the router.
    /// @return Action type, NOT_ALLOWED if any check fails.
    /// @return Callee, the router; zero when not allowed.
    /// @return Approval receiver, Permit2; zero when not allowed.
    function getActionTypeByCalldata(
        ProtectorV2 protector,
        bytes calldata data,
        address router,
        address permit2
    ) external view returns (ActionType, address, address) {
        if (data.length < 4) return (ActionType.NOT_ALLOWED, address(0), address(0));
        bytes4 _selector = bytes4(data[0:4]);

        // accept only the two execute() overloads of Universal Router and decode the commands
        bytes memory _commands;
        bytes[] memory _inputs;
        if (_selector == EXECUTE_WITH_DEADLINE) {
            (_commands, _inputs, ) = abi.decode(data[4:], (bytes, bytes[], uint256));
        } else if (_selector == EXECUTE) {
            (_commands, _inputs) = abi.decode(data[4:], (bytes, bytes[]));
        } else {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }

        uint256 _command_count = _commands.length;
        if (_command_count == 0 || _command_count > 2 || _inputs.length != _command_count) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }
        uint8 _raw = uint8(_commands[0]);
        if (_raw & 0x80 != 0) return (ActionType.NOT_ALLOWED, address(0), address(0));
        uint8 _cmd = _raw & 0x7f;

        bool _with_sweep = _command_count == 2;
        if (_with_sweep) {
            if (_cmd != CMD_V4_SWAP || uint8(_commands[1]) != CMD_SWEEP || _inputs[1].length != 96) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
            (address _currency, address _recipient, uint256 _amount_minimum) =
                abi.decode(_inputs[1], (address, address, uint256));
            if (_currency != address(0) || _recipient != address(protector) || _amount_minimum != 0) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
        }

        if (_cmd == CMD_V3_SWAP_EXACT_IN) return _verifyV3SwapExactIn(protector, _inputs[0], router, permit2);
        if (_cmd == CMD_V2_SWAP_EXACT_IN) return _verifyV2SwapExactIn(protector, _inputs[0], router, permit2);
        if (_cmd == CMD_V4_SWAP) return _verifyV4Swap(protector, _inputs[0], router, permit2, _with_sweep);
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    // check that swap recipient is the Protector, payer_is_user = true (tokens are pulled from the Protector via Permit2,
    // not from router-held funds).
    /// @notice Validates the input of a V3 exact-in swap; the path length must match the hop layout and its last token
    ///         must be accounted.
    /// @param protector Protector executing the swap.
    /// @param input ABI-encoded (recipient, amountIn, amountOutMin, path, payerIsUser).
    /// @param router Uniswap Universal Router.
    /// @param permit2 Permit2 instance used by the router.
    /// @return Action type, ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT or NOT_ALLOWED.
    /// @return Callee, the router; zero when not allowed.
    /// @return Approval receiver, Permit2; zero when not allowed.
    function _verifyV3SwapExactIn(ProtectorV2 protector, bytes memory input, address router, address permit2)
        private view returns (ActionType, address, address)
    {
        (address _recipient, , , bytes memory _path, bool _payerIsUser) =
            abi.decode(input, (address, uint256, uint256, bytes, bool));
        if (_recipient != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (!_payerIsUser) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (_path.length < ADDR_SIZE + V3_HOP_SIZE || (_path.length - ADDR_SIZE) % V3_HOP_SIZE != 0) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }
        if (!_isAccountedToken(protector, _lastPathToken(_path))) return (ActionType.NOT_ALLOWED, address(0), address(0));

        return (ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, router, permit2);
    }

    // check that recipient is the Protector, payer_is_user = true (paid from the Protector via Permit2),
    // path length >= 2.
    /// @notice Validates the input of a V2 exact-in swap; the last token of the path must be accounted.
    /// @param protector Protector executing the swap.
    /// @param input ABI-encoded (recipient, amountIn, amountOutMin, address[] path, payerIsUser).
    /// @param router Uniswap Universal Router.
    /// @param permit2 Permit2 instance used by the router.
    /// @return Action type, ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT or NOT_ALLOWED.
    /// @return Callee, the router; zero when not allowed.
    /// @return Approval receiver, Permit2; zero when not allowed.
    function _verifyV2SwapExactIn(ProtectorV2 protector, bytes memory input, address router, address permit2)
        private view returns (ActionType, address, address)
    {
        (address _recipient, , , address[] memory _path, bool _payerIsUser) =
            abi.decode(input, (address, uint256, uint256, address[], bool));
        if (_recipient != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (!_payerIsUser) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (_path.length < 2) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (!_isAccountedToken(protector, _path[_path.length - 1])) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }

        return (ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, router, permit2);
    }

    // check the canonical V4 action triple (SWAP_EXACT_IN_SINGLE → SETTLE_ALL → TAKE_ALL),
    // forbid hooks and hookData (arbitrary code on every swap), SETTLE_ALL pinned to input, TAKE_ALL pinned to output.
    /// @notice Validates a V4 swap: exactly SWAP_EXACT_IN_SINGLE, SETTLE_ALL and TAKE_ALL, a pool without hooks and
    ///         empty hook data, settle in the input currency, take in the output currency, and an accounted output.
    /// @dev SETTLE_ALL pays from the Protector and TAKE_ALL sends to the Protector, so no recipient argument exists.
    ///      An ERC20 input is pulled through Permit2. A native input (address(0)) is paid from the router's ETH balance.
    ///      A native output currency is accounted as the Protector's WETH.
    /// @param protector Protector executing the swap.
    /// @param input ABI-encoded (actions, params) of the V4 router.
    /// @param router Uniswap Universal Router.
    /// @param permit2 Permit2 instance used by the router.
    /// @return Action type, ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT or NOT_ALLOWED.
    /// @return Callee, the router; zero when not allowed.
    /// @return Approval receiver, Permit2; zero when not allowed.
    function _verifyV4Swap(ProtectorV2 protector, bytes memory input, address router, address permit2, bool with_sweep)
        private view returns (ActionType, address, address)
    {
        (bytes memory _actions, bytes[] memory _params) = abi.decode(input, (bytes, bytes[]));
        if (_actions.length != 3 || _params.length != 3) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (uint8(_actions[0]) != uint8(Actions.SWAP_EXACT_IN_SINGLE)) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (uint8(_actions[1]) != uint8(Actions.SETTLE_ALL)) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (uint8(_actions[2]) != uint8(Actions.TAKE_ALL)) return (ActionType.NOT_ALLOWED, address(0), address(0));

        PoolKey memory _poolKey;
        bool _zeroForOne;
        bytes memory _hookData;
        if (block.chainid == ROBINHOOD_CHAIN_ID) {
            RobinhoodExactInputSingleParams memory _swap = abi.decode(_params[0], (RobinhoodExactInputSingleParams));
            _poolKey = _swap.poolKey;
            _zeroForOne = _swap.zeroForOne;
            _hookData = _swap.hookData;
        } else {
            IV4Router.ExactInputSingleParams memory _swap = abi.decode(_params[0], (IV4Router.ExactInputSingleParams));
            _poolKey = _swap.poolKey;
            _zeroForOne = _swap.zeroForOne;
            _hookData = _swap.hookData;
        }
        if (address(_poolKey.hooks) != address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (_hookData.length != 0) return (ActionType.NOT_ALLOWED, address(0), address(0));

        address _c0 = Currency.unwrap(_poolKey.currency0);
        address _c1 = Currency.unwrap(_poolKey.currency1);
        address _inputCurrency = _zeroForOne ? _c0 : _c1;
        address _outputCurrency = _zeroForOne ? _c1 : _c0;
        if (with_sweep && _inputCurrency != address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));

        (address _settleCurrency, ) = abi.decode(_params[1], (address, uint256));
        if (_settleCurrency != _inputCurrency) return (ActionType.NOT_ALLOWED, address(0), address(0));
        (address _takeCurrency, ) = abi.decode(_params[2], (address, uint256));
        if (_takeCurrency != _outputCurrency) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (_outputCurrency == address(0)) {
            _outputCurrency = address(protector.getToken(protector.NATIVE_INDEX()).token);
        }
        if (!_isAccountedToken(protector, _outputCurrency)) return (ActionType.NOT_ALLOWED, address(0), address(0));

        return (ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, router, permit2);
    }

    /// @notice Checks that the token is visible to balance accounting.
    /// @param protector Protector whose basket and aux registry are checked.
    /// @param token Token to check.
    /// @return found True if the token is a non-synthetic basket token or an active non-synthetic aux registry token.
    function _isAccountedToken(ProtectorV2 protector, address token) private view returns (bool found) {
        if (token == address(0)) return false;
        (IERC20Extended[] memory _basket, , ) = protector.getTokensInfo(false, false, true);
        (found, ) = findPriceSlot(protector, _basket, IERC20Extended(token));
    }

    /// @notice Returns the last token of a packed path: its final 20 bytes.
    /// @param path Packed swap path, at least ADDR_SIZE bytes long.
    /// @return token Output token of the swap.
    function _lastPathToken(bytes memory path) private pure returns (address token) {
        assembly {
            token := shr(96, mload(add(add(path, 12), mload(path))))
        }
    }
}
