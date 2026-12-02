// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, ActionType} from "../../../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../../../src/interfaces/IProtocolReaderV2.sol";
import {IAuxRateReader} from "../../../../src/interfaces/IAuxRateReader.sol";
import {IERC20Extended} from "../../../../src/interfaces/IERC20Extended.sol";

contract MockAuxReader is IProtocolReaderV2, IAuxRateReader {
    IERC20Extended[] internal auxTokens;
    bool[] internal auxIsSynthetic;
    uint256[] public auxRates;

    function addAuxToken(IERC20Extended token, bool isSynthetic, uint256 rate) external {
        auxTokens.push(token);
        auxIsSynthetic.push(isSynthetic);
        auxRates.push(rate);
    }

    function setRate(uint8 auxIndex, uint256 rate) external {
        auxRates[auxIndex] = rate;
    }

    function getAuxTokens(bytes32 flags, bool with_synthetic) external view returns (IERC20Extended[] memory tokens) {
        tokens = new IERC20Extended[](auxTokens.length);
        for (uint256 i = 0; i < tokens.length; i++) {
            if (uint256(flags) & (1 << i) == 0) continue;
            if (with_synthetic || !auxIsSynthetic[i]) tokens[i] = auxTokens[i];
        }
    }

    function getAuxRates(ProtectorV2, bytes32 flags)
        external
        view
        returns (uint8[] memory indexes, uint256[] memory rates)
    {
        uint256 activeCount;
        for (uint256 i = 0; i < auxTokens.length; i++) {
            if (uint256(flags) & (1 << i) != 0) activeCount++;
        }
        indexes = new uint8[](activeCount);
        rates = new uint256[](activeCount);
        uint256 found;
        for (uint256 i = 0; i < auxTokens.length; i++) {
            if (uint256(flags) & (1 << i) == 0) continue;
            indexes[found] = uint8(i);
            rates[found++] = auxRates[i];
        }
    }

    function getAuxRate(ProtectorV2, uint8 aux_index) external view returns (uint256) {
        return auxRates[aux_index];
    }

    function getTokenBalances(ProtectorV2 protector, bytes32 flags)
        external
        view
        returns (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory is_debt)
    {
        tokens = new IERC20Extended[](auxTokens.length);
        amounts = new uint256[](auxTokens.length);
        is_debt = new bool[](auxTokens.length);
        for (uint256 i = 0; i < auxTokens.length; i++) {
            if (uint256(flags) & (1 << i) == 0 || auxIsSynthetic[i]) continue;
            tokens[i] = auxTokens[i];
            amounts[i] = auxTokens[i].balanceOf(address(protector));
        }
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
        info[0] = "N: aux token N";
    }
}
