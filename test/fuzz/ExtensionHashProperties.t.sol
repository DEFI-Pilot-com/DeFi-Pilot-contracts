// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {ProtectorV2, ProtectorExtension, ProtocolAction} from "../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";

contract ExtensionHashProperties is Test {
    ProtectorExtension internal extension = new ProtectorExtension();

    function testFuzz_DelegatedHashMatchesFullCanonicalEncoding(
        uint256 amount,
        address token,
        bytes memory data,
        bytes memory signature
    ) external view {
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0].reader_index = uint8(amount);
        actions[0].contract_index = uint8(amount >> 8);
        actions[0].approved_tokens = new IERC20Extended[](2);
        actions[0].approved_tokens[0] = IERC20Extended(token);
        actions[0].approved_tokens[1] = IERC20Extended(address(this));
        actions[0].approved_amounts = new uint256[](2);
        actions[0].approved_amounts[0] = amount;
        actions[0].approved_amounts[1] = type(uint256).max;
        actions[0].donation_mt_amount = amount;
        actions[0].native_value = amount;
        actions[0].data = data;
        actions[0].relative_amount_slot_indexes = data;
        actions[1] = actions[0];
        actions[1].contract_index = uint8(amount >> 16);
        bytes memory callData = abi.encodeCall(ProtectorV2.performMultipleActions, (actions, signature));
        bytes32 expectedHash = keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions));
        assertEq(extension.getActionsHash(callData), expectedHash);
    }
}
