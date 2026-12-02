// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType} from "../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {MockProtectorTestBase} from "../helpers/MockProtectorTestBase.sol";

abstract contract ProdReaderTestBase is MockProtectorTestBase {
    bytes4 internal constant READER_DATA = bytes4(keccak256("reader_data(address,uint8)"));

    /// @dev The reader under test, set by setUp of the routing test.
    IProtocolReaderV2 internal routedReader;

    /// @dev Writes reader_data the way the Protector stores it, also payloads the reader's own check would refuse.
    function _storeReaderData(IProtocolReaderV2 reader, uint8 contractIndex, bytes memory data) internal {
        vm.record();
        protector.reader_data(reader, contractIndex);
        (bytes32[] memory reads,) = vm.accesses(address(protector));
        bytes32 slot = reads[0];
        if (data.length < 32) {
            bytes32 shortForm = bytes32(data) | bytes32(data.length * 2);
            vm.store(address(protector), slot, shortForm);
        } else {
            vm.store(address(protector), slot, bytes32(data.length * 2 + 1));
            bytes32 dataSlot = keccak256(abi.encode(slot));
            for (uint256 i = 0; i * 32 < data.length; i++) {
                bytes32 word;
                assembly { word := mload(add(add(data, 32), mul(i, 32))) }
                vm.store(address(protector), bytes32(uint256(dataSlot) + i), word);
            }
        }
        assertEq(protector.reader_data(reader, contractIndex), data, "reader_data stored");
    }

    function _assertRoute(
        ActionType actionType,
        address callee,
        address receiver,
        ActionType expectedType,
        address expectedCallee,
        address expectedReceiver,
        string memory route
    ) internal pure {
        assertEq(uint8(actionType), uint8(expectedType), route);
        assertEq(callee, expectedCallee, route);
        assertEq(receiver, expectedReceiver, route);
    }

    function _assertNotAllowed(ActionType actionType, address callee, address receiver, string memory route)
        internal
        pure
    {
        _assertRoute(actionType, callee, receiver, ActionType.NOT_ALLOWED, address(0), address(0), route);
    }

    function _expectReaderDataReads(uint8 contractIndex, uint64 count) internal {
        vm.expectCall(
            address(protector), abi.encodeWithSelector(READER_DATA, address(routedReader), contractIndex), count
        );
    }

    function _assertSelectorRoute(
        uint8 contractIndex,
        bytes4 selector,
        ActionType expectedType,
        address expectedCallee,
        address expectedReceiver
    ) internal view {
        (ActionType actionType, address callee, address receiver) =
            routedReader.getActionTypeBySelector(protector, contractIndex, selector);
        _assertRoute(
            actionType, callee, receiver, expectedType, expectedCallee, expectedReceiver, vm.toString(contractIndex)
        );
    }

    function _assertSelectorNotAllowed(uint8 contractIndex, bytes4 selector) internal view {
        (ActionType actionType, address callee, address receiver) =
            routedReader.getActionTypeBySelector(protector, contractIndex, selector);
        _assertNotAllowed(actionType, callee, receiver, vm.toString(contractIndex));
    }

    function _assertCalldataRoute(
        uint8 contractIndex,
        bytes memory data,
        ActionType expectedType,
        address expectedCallee,
        address expectedReceiver
    ) internal view {
        (ActionType actionType, address callee, address receiver) =
            routedReader.getActionTypeByCalldata(protector, contractIndex, data);
        _assertRoute(
            actionType, callee, receiver, expectedType, expectedCallee, expectedReceiver, vm.toString(contractIndex)
        );
    }

    function _assertCalldataNotAllowed(uint8 contractIndex, bytes memory data) internal view {
        (ActionType actionType, address callee, address receiver) =
            routedReader.getActionTypeByCalldata(protector, contractIndex, data);
        _assertNotAllowed(actionType, callee, receiver, vm.toString(contractIndex));
    }
}
