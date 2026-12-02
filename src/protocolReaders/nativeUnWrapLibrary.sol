// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType} from "../ProtectorV2.sol";

/// @notice Reader for the chain's wrapped-native token wrap (deposit) and unwrap (withdraw).
/// @dev Targets any WETH9-compatible wrapper (WETH on Ethereum/Arbitrum/Base/Optimism,
///      WMATIC on Polygon, WBNB on BNB Chain, etc.) — the ABI is the same.
///      Intentionally does no balance accounting for the wrapper: the Protector counts its native balance as its
///      WETH token, so wrapping and unwrapping move value between two forms of one tracked balance. That holds
///      only if the Protector's WETH token is this wrapper. Only `deposit()` and `withdraw(uint256)` are allowed.
library NativeUnWrapLibrary {
    /// @notice WETH9 selectors: deposit wraps the sent native value, withdraw unwraps the given amount.
    bytes4 internal constant DEPOSIT = bytes4(keccak256("deposit()"));
    bytes4 internal constant WITHDRAW = bytes4(keccak256("withdraw(uint256)"));

    /// @notice Allows deposit and withdraw on the wrapper; anything else is NOT_ALLOWED.
    /// @param selector First 4 bytes of the action calldata.
    /// @param wrapped_native The chain's wrapped-native token.
    /// @return ALLOWED_WITHOUT_BALANCE_CHANGE for deposit and withdraw, NOT_ALLOWED otherwise.
    /// @return Callee, the wrapper; zero when not allowed.
    /// @return Approval receiver, the wrapper; zero when not allowed.
    function getActionTypeBySelector(bytes4 selector, address wrapped_native)
        internal
        pure
        returns (ActionType, address, address)
    {
        if (selector == DEPOSIT || selector == WITHDRAW) {
            return (ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE, wrapped_native, wrapped_native);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }
}
