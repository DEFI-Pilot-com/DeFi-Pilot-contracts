// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Vm} from "forge-std/Vm.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import {ProtectorV2} from "../../src/ProtectorV2.sol";

library ConfirmationSignatures {
    Vm internal constant VM = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    bytes32 internal constant CONFIRMATION_TYPEHASH = keccak256("Confirmation(bytes32 digest)");
    bytes32 internal constant DOMAIN_SEPARATOR = keccak256(
        abi.encode(keccak256("EIP712Domain(string name,string version)"), keccak256("ProtectorV2"), keccak256("1"))
    );
    function signConfirmation(uint256 privateKey, bytes32 digest) internal pure returns (bytes memory) {
        bytes32 confirmationHash =
            MessageHashUtils.toTypedDataHash(DOMAIN_SEPARATOR, keccak256(abi.encode(CONFIRMATION_TYPEHASH, digest)));
        (uint8 v, bytes32 r, bytes32 s) = VM.sign(privateKey, confirmationHash);
        return abi.encodePacked(r, s, v);
    }

    function getNonceDigest(ProtectorV2 protector, bytes32 callHash)
        internal
        view
        returns (bytes32)
    {
        return keccak256(abi.encode(block.chainid, address(protector), protector.state(), callHash));
    }

    function signConfirmationWithNonce(uint256 privateKey, ProtectorV2 protector, bytes32 callHash)
        internal
        view
        returns (bytes memory)
    {
        return signConfirmation(privateKey, getNonceDigest(protector, callHash));
    }
}
