// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType} from "../ProtectorV2.sol";
import {ICometRewards} from "../interfaces/compound/ICometRewards.sol";

/// @notice Library that classifies claims of Compound III rewards through the CometRewards contract.
library CompoundRewardsLibrary {
    bytes4 internal constant COMPOUND_REWARDS_CLAIM = ICometRewards.claim.selector;

    /// @notice Allows claim(comet, src, shouldAccrue) without calldata verification.
    /// @dev CometRewards always sends rewards to src, so a claim can only add to the Protector's balance when src is
    ///      the Protector and changes nothing for it otherwise.
    /// @param selector First 4 bytes of the action calldata.
    /// @param compound_rewards CometRewards contract.
    /// @return ALLOWED_WITHOUT_BALANCE_DECREASE for claim, NOT_ALLOWED otherwise.
    /// @return Callee, the CometRewards contract; zero when not allowed.
    /// @return Approval receiver, the CometRewards contract; zero when not allowed.
    function getActionTypeBySelector(bytes4 selector, address compound_rewards)
        external
        pure
        returns (ActionType, address, address)
    {
        if (selector == COMPOUND_REWARDS_CLAIM) {
            return (ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE, compound_rewards, compound_rewards);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }
}
