// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

/// @notice Fork stand of the Curve and Convex tests: one ProdReader2 as reader 0 of the Protector.
abstract contract CurveForkTestBase is ProtectorTestBase {
    ProdReader2 internal reader;

    function _activate(uint8 contractIndex, bytes memory readerData) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(contractIndex, readerData);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
    }

    function _action(uint8 contractIndex, address approvedToken, uint256 approvedAmount, bytes memory data)
        internal
        pure
        returns (ProtocolAction memory action)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](approvedToken == address(0) ? 0 : 1);
        uint256[] memory approvedAmounts = new uint256[](approvedTokens.length);
        if (approvedToken != address(0)) {
            approvedTokens[0] = IERC20Extended(approvedToken);
            approvedAmounts[0] = approvedAmount;
        }
        action = ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: contractIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: data,
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _reported(uint8 contractIndex, address token)
        internal
        view
        returns (uint256 assetAmount, uint256 debtAmount)
    {
        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << contractIndex));
        for (uint256 i; i < tokens.length; i++) {
            if (address(tokens[i]) != token) continue;
            if (isDebt[i]) debtAmount += amounts[i];
            else assetAmount += amounts[i];
        }
    }
}
