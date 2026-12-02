// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, ActionType} from "../../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {MockDex} from "./MockDex.sol";
import {MockFlashLender} from "./MockFlashLender.sol";

contract MockProtocolReader is IProtocolReaderV2 {
    uint8 internal constant DEX_INDEX = 0;
    uint8 internal constant LENDER_INDEX = 1;

    MockDex public immutable dex;
    MockFlashLender public immutable lender;

    constructor(MockDex mockDex, MockFlashLender mockLender) {
        dex = mockDex;
        lender = mockLender;
    }

    function getTokenBalances(ProtectorV2 protector, bytes32)
        external
        view
        returns (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory is_debt)
    {
        uint256 tokenCount = dex.getTokenCount();
        tokens = new IERC20Extended[](tokenCount * 2);
        amounts = new uint256[](tokenCount * 2);
        is_debt = new bool[](tokenCount * 2);
        for (uint256 i = 0; i < tokenCount; i++) {
            address token = address(dex.tokens(i));
            tokens[i * 2] = IERC20Extended(token);
            amounts[i * 2] = dex.positions(address(protector), token);
            tokens[i * 2 + 1] = IERC20Extended(token);
            amounts[i * 2 + 1] = dex.debts(address(protector), token);
            is_debt[i * 2 + 1] = true;
        }
    }

    function checkReaderData(ProtectorV2, uint8, bytes calldata) external pure returns (bool) {
        return true;
    }

    function getActionTypeBySelector(ProtectorV2, uint8 contract_index, bytes4)
        external
        view
        returns (ActionType, address, address)
    {
        if (contract_index == LENDER_INDEX) {
            return (ActionType.ALLOWED_WITH_CALLBACK_AND_BALANCE_DELTA_LIMIT, address(lender), address(lender));
        }
        return (ActionType.CALLDATA_VERIFICATION_NEEDED, address(dex), address(dex));
    }

    function getActionTypeByCalldata(ProtectorV2, uint8, bytes calldata data)
        external
        view
        returns (ActionType, address, address)
    {
        ActionType declaredType = ActionType(uint8(uint256(bytes32(data[data.length - 32:]))));
        return (declaredType, address(dex), address(dex));
    }

    function getLibraryInfo() external pure returns (string[] memory info) {
        info = new string[](1);
        info[0] = "0: MockDex, 1: MockFlashLender";
    }
}
