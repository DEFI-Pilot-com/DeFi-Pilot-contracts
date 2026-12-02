// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, ActionType} from "../ProtectorV2.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {findPriceSlot} from "./libraries/BalanceAccumulator.sol";

/// @notice Library that classifies Protector swaps through the PancakeSwap Universal Router.
/// @dev Only a single exact-in swap command is allowed: V3 (V3_SWAP_EXACT_IN) or V2 (V2_SWAP_EXACT_IN). The router
///      pulls the input token from the Protector through Permit2, so the Protector approves Permit2 in the swap
///      action, and the router allowance inside Permit2 is set by a separate action on the Pancake Permit2 slot.
///      Neither the input token, the amount nor the minimum output is checked here: a bad price shows up as a
///      balance decrease and is bound by the Protector's balance check.
library PancakeUniversalSwapRouterLibrary {
    bytes4 constant EXECUTE_WITH_DEADLINE = bytes4(keccak256("execute(bytes,bytes[],uint256)"));
    bytes4 constant EXECUTE = bytes4(keccak256("execute(bytes,bytes[])"));

    /// @notice Router commands of exact-in swaps through V3 and V2 pools.
    uint8 constant CMD_V3_SWAP_EXACT_IN = 0x00;
    uint8 constant CMD_V2_SWAP_EXACT_IN = 0x08;

    /// @notice Packed V3 path layout: a token address, then per hop a 3-byte fee and the next token address.
    uint256 constant ADDR_SIZE = 20;
    uint256 constant V3_HOP_SIZE = 23;

    /// @notice Sends both router execute selectors to calldata verification; any other selector is NOT_ALLOWED.
    /// @param selector First 4 bytes of the action calldata.
    /// @param router PancakeSwap Universal Router.
    /// @param permit2 Permit2 instance used by the router.
    /// @return Action type, NOT_ALLOWED also when the router is not configured.
    /// @return Callee, the router; zero when not allowed.
    /// @return Approval receiver, Permit2; zero when not allowed.
    function getActionTypeBySelector(bytes4 selector, address router, address permit2)
        external
        pure
        returns (ActionType, address, address)
    {
        if (router == address(0)) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }
        if (selector == EXECUTE || selector == EXECUTE_WITH_DEADLINE) {
            return (ActionType.CALLDATA_VERIFICATION_NEEDED, router, permit2);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Validates a router execute call: exactly one command with one input, without the allow-revert flag,
    ///         and the command is a V3 or V2 exact-in swap.
    /// @param protector Protector executing the swap.
    /// @param data Full action calldata, selector included.
    /// @param router PancakeSwap Universal Router.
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

        bytes memory _commands;
        bytes[] memory _inputs;
        if (_selector == EXECUTE_WITH_DEADLINE) {
            (_commands, _inputs, ) = abi.decode(data[4:], (bytes, bytes[], uint256));
        } else if (_selector == EXECUTE) {
            (_commands, _inputs) = abi.decode(data[4:], (bytes, bytes[]));
        } else {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }

        if (_commands.length != 1 || _inputs.length != 1) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }
        uint8 _raw = uint8(_commands[0]);
        // the allow-revert flag would let the call succeed with the swap reverted
        if (_raw & 0x80 != 0) return (ActionType.NOT_ALLOWED, address(0), address(0));
        uint8 _cmd = _raw & 0x7f;

        if (_cmd == CMD_V3_SWAP_EXACT_IN) return _verifyV3SwapExactIn(protector, _inputs[0], router, permit2);
        if (_cmd == CMD_V2_SWAP_EXACT_IN) return _verifyV2SwapExactIn(protector, _inputs[0], router, permit2);
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Validates the input of a V3 exact-in swap: output goes to the Protector, input is paid by the
    ///         Protector, the path length matches the hop layout and its last token is accounted.
    /// @param protector Protector executing the swap.
    /// @param input ABI-encoded (recipient, amountIn, amountOutMin, path, payerIsUser).
    /// @param router PancakeSwap Universal Router.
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

    /// @notice Validates the input of a V2 exact-in swap: output goes to the Protector, input is paid by the
    ///         Protector, the path has at least two tokens and its last token is accounted.
    /// @param protector Protector executing the swap.
    /// @param input ABI-encoded (recipient, amountIn, amountOutMin, address[] path, payerIsUser).
    /// @param router PancakeSwap Universal Router.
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
