// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, ActionType} from "../../../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../../../src/interfaces/IProtocolReaderV2.sol";
import {IERC20Extended} from "../../../../src/interfaces/IERC20Extended.sol";

contract MockBalanceReader is IProtocolReaderV2 {
    IERC20Extended[] internal reportedTokens;
    uint256[] internal reportedAmounts;
    bool[] internal reportedIsDebt;

    function addBalance(IERC20Extended token, uint256 amount, bool isDebt) external {
        reportedTokens.push(token);
        reportedAmounts.push(amount);
        reportedIsDebt.push(isDebt);
    }

    function clearBalances() external {
        delete reportedTokens;
        delete reportedAmounts;
        delete reportedIsDebt;
    }

    function getTokenBalances(ProtectorV2, bytes32)
        external
        view
        returns (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory is_debt)
    {
        return (reportedTokens, reportedAmounts, reportedIsDebt);
    }

    function checkReaderData(ProtectorV2, uint8, bytes calldata) external pure returns (bool) {
        return true;
    }

    function getActionTypeBySelector(ProtectorV2, uint8, bytes4) external pure returns (ActionType, address, address) {
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    function getActionTypeByCalldata(ProtectorV2, uint8, bytes calldata)
        external
        pure
        returns (ActionType, address, address)
    {
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    function getLibraryInfo() external pure returns (string[] memory info) {
        info = new string[](1);
        info[0] = "0: MockBalanceReader";
    }
}
