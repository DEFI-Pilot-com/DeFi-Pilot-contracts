// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ICCTPMessageTransmitterV2} from "../../../src/interfaces/circle/CCTPV2Interfaces.sol";

interface ICctpMessageReceiver {
    function handleReceiveFinalizedMessage(uint32 source, bytes32 sender, uint32 finalityThresholdExecuted, bytes calldata data)
        external
        returns (bool);
}

contract MockCctpMessageTransmitter is ICCTPMessageTransmitterV2 {
    uint32 public immutable domain;
    bytes public lastMessageBody;
    uint32 public lastDestinationDomain;
    bytes32 public lastRecipient;
    address public lastSender;

    constructor(uint32 localDomainId) {
        domain = localDomainId;
    }

    function sendMessage(uint32 destinationDomain, bytes32 recipient, bytes32, uint32, bytes calldata messageBody)
        external
    {
        lastMessageBody = messageBody;
        lastDestinationDomain = destinationDomain;
        lastRecipient = recipient;
        lastSender = msg.sender;
    }

    function localDomain() external view returns (uint32) {
        return domain;
    }

    function relayMessage(address receiver, uint32 sourceDomain, uint32 finalityThreshold, bytes calldata messageBody)
        external
        returns (bool)
    {
        return ICctpMessageReceiver(receiver).handleReceiveFinalizedMessage(
            sourceDomain, bytes32(uint256(uint160(receiver))), finalityThreshold, messageBody
        );
    }
}
