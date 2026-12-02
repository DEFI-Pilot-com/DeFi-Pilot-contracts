// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IStakeDaoAccountant} from "../../interfaces/stakeDAO/IStakeDaoAccountantView.sol";
import {IStakeDaoRewardVault} from "../../interfaces/stakeDAO/IStakeDaoRewardVaultView.sol";

/// @notice ABIs of the venues that hold LP on someone else's behalf.
/// @dev Kept apart from any one protocol family on purpose.
///
///      Stake DAO is not a Curve thing at all — it wraps Balancer and others the
///      same way, so a Balancer module will reuse these two verbatim.
///
///      Aura is a Convex fork: its Booster and reward pools carry the same shape,
///      so the Convex declarations here fit it with at most a rename. Copying
///      them into a second module would guarantee the two copies drift.
///
///      What is NOT here: anything that knows a pool's composition or its
///      registry. That is family-specific and lives in the module.

/// @notice Platform fee that the pool skims from CRV before integrating.
interface IConvexStaker {
    function calculatePlatformFees(
        uint256 amount
    ) external view returns (uint256);
}

interface IConvexBooster {
    function poolInfo(
        uint256 pid
    )
        external
        view
        returns (
            address lptoken,
            address token,
            address gauge,
            address crvRewards,
            address stash,
            bool shutdown
        );
}

interface IConvexRewardPool {
    function balanceOf(address account) external view returns (uint256);

    /// @dev L1 names it `pid`, the L2 contract names it `convexPoolId`. Both are
    ///      tried: a wrong guess here would silently attach a venue to the wrong
    ///      pool, which is worse than not finding it.
    function pid() external view returns (uint256);

    function convexPoolId() external view returns (uint256);
}

/// @notice L2 reward pools answer a different shape than L1 ones.
/// @dev `claimable_reward` is a stored mapping, not a live computation: it only
///      moves when the account is checkpointed. On L2 it can therefore read zero
///      while `earned` would show a real balance — the exact trap behind the
///      Convex claim reverting with E_56. A zero from here means "nothing
///      recorded yet", not "nothing owed".
interface IConvexRewardsL2 {
    function rewardLength() external view returns (uint256);

    /// @dev Everything needed to complete the live reward integral — exactly the same
    ///      calls the reader uses for it (`convexRewardsLibrary`). Without them the
    ///      module sees only the stored checkpoint and consistently undercounts.
    function totalSupply() external view returns (uint256);

    function balanceOf(address account) external view returns (uint256);

    function reward_integral_for(
        address token,
        address account
    ) external view returns (uint256);

    function rewards(
        uint256 index
    ) external view returns (address reward_token, uint256, uint256);

    function claimable_reward(
        address token,
        address account
    ) external view returns (uint256);
}

interface IConvexRewards {
    function rewardToken() external view returns (address);

    function earned(address account) external view returns (uint256);

    function extraRewardsLength() external view returns (uint256);

    function extraRewards(uint256 index) external view returns (address);
}
