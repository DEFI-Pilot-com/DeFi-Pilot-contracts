// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType} from "../ProtectorV2.sol";

/// @notice Library that classifies reward claims from the Merkl distributor.
library MerklLibrary {
    bytes4 internal constant MERKL_CLAIM = bytes4(keccak256("claim(address[],address[],uint256[],bytes32[][])"));

    /// @notice Allows claim(users, tokens, amounts, proofs) on the Merkl distributor without calldata verification.
    /// @dev The Protector's balance check rejects any claim that lowers its tracked balance.
    /// @param selector First 4 bytes of the action calldata.
    /// @param merkl_distributor Merkl distributor.
    /// @return ALLOWED_WITHOUT_BALANCE_DECREASE for claim, NOT_ALLOWED otherwise or when the distributor is not
    ///         configured.
    /// @return Callee, the distributor; zero when not allowed.
    /// @return Approval receiver, the distributor; zero when not allowed.
    function getActionTypeBySelector(bytes4 selector, address merkl_distributor)
        external
        pure
        returns (ActionType, address, address)
    {
        if (selector == MERKL_CLAIM && merkl_distributor != address(0)) {
            return (ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE, merkl_distributor, merkl_distributor);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }
}
