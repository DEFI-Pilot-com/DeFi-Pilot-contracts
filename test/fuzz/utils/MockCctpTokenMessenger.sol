// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ICCTPTokenMessengerV2, ICCTPMessageTransmitterV2} from "../../../src/interfaces/circle/CCTPV2Interfaces.sol";
import {MockToken} from "../../helpers/MockToken.sol";

contract MockCctpTokenMessenger is ICCTPTokenMessengerV2 {
    ICCTPMessageTransmitterV2 public immutable transmitter;
    uint256 public lastAmount;
    uint256 public lastMaxFee;
    uint32 public lastDestinationDomain;
    bytes32 public lastMintRecipient;
    address public lastBurnToken;

    constructor(ICCTPMessageTransmitterV2 messageTransmitter) {
        transmitter = messageTransmitter;
    }

    function depositForBurn(
        uint256 amount,
        uint32 destinationDomain,
        bytes32 mintRecipient,
        address burnToken,
        bytes32,
        uint256 maxFee,
        uint32
    ) external {
        MockToken(burnToken).transferFrom(msg.sender, address(this), amount);
        MockToken(burnToken).burn(address(this), amount);
        lastAmount = amount;
        lastMaxFee = maxFee;
        lastDestinationDomain = destinationDomain;
        lastMintRecipient = mintRecipient;
        lastBurnToken = burnToken;
    }

    function localMessageTransmitter() external view returns (ICCTPMessageTransmitterV2) {
        return transmitter;
    }
}
