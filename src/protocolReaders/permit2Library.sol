// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType} from "../ProtectorV2.sol";

/// @notice Reader for Permit2.approve. Calldata verification is intentionally not performed:
///         the Permit2 allowance itself persists, but spending it needs an ERC20 allowance from the Protector to
///         Permit2, which ProtectorV2 grants only inside an action and resets to zero right after it. Outside
///         actions whose approval receiver is Permit2 there is nothing to spend; inside them, a spender approved
///         earlier could pull the approved tokens if its code runs in that call, and the loss is bounded by the
///         Protector's balance check.
library Permit2Library {
    /// @notice Permit2 approve(token, spender, amount, expiration).
    bytes4 internal constant APPROVE = bytes4(keccak256("approve(address,address,uint160,uint48)"));

    /// @notice Allows Permit2 approve; anything else is NOT_ALLOWED.
    /// @param selector First 4 bytes of the action calldata.
    /// @param permit2 Permit2 instance.
    /// @return ALLOWED_WITHOUT_BALANCE_DECREASE for approve, NOT_ALLOWED otherwise.
    /// @return Callee, Permit2; zero when not allowed.
    /// @return Approval receiver, Permit2; zero when not allowed.
    function getActionTypeBySelector(bytes4 selector, address permit2)
        internal
        pure
        returns (ActionType, address, address)
    {
        if (selector == APPROVE) {
            // No calldata verification: see library-level NatSpec — the ERC20 allowance to Permit2 does not
            // outlive the action, so spender/amount/expiration cannot be abused outside such actions.
            return (ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE, permit2, permit2);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }
}
