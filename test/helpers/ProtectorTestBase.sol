// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {ProtectorV2, ProtocolAction} from "../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";

abstract contract ProtectorTestBase is Test {
    uint8 internal constant READER_INDEX = 0;

    address internal PILOT = makeAddr("pilot");
    address internal PLATFORM = makeAddr("platform");

    ProtectorV2 internal protector;

    function _activateContract(uint8 contractIndex, bytes memory readerData) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(contractIndex), readerData),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _getActiveContractFlags() internal view returns (bytes32) {
        return bytes32(protector.reader_data(protector.getProtocolReader(READER_INDEX), type(uint8).max));
    }

    function _getNetProtocolBalance(
        IERC20Extended[] memory tokens,
        uint256[] memory amounts,
        bool[] memory isDebt,
        uint8 tokenIndex
    ) internal view returns (int256) {
        IERC20Extended token = protector.getToken(tokenIndex).token;
        int256 total;
        for (uint256 i; i < tokens.length; i++) {
            if (tokens[i] != token) continue;
            if (isDebt[i]) total -= int256(amounts[i]);
            else total += int256(amounts[i]);
        }
        return total;
    }
}
