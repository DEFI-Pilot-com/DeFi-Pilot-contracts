// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

// Ethereum-mainnet Convex BaseRewardPool. withdrawAndUnwrap variants return the
// underlying Curve LP instead of the cvx-wrapped deposit token (which the reader's
// balance accounting would not see). getReward takes (account, claimExtras) rather
// than the L2 single-address form. Reward accounting is per-token: the primary
// reward exposes rewardToken/earned on the pool itself, and every extraRewards[i]
// entry is a VirtualBalanceRewardPool with its own rewardToken/earned.
interface IRewardContractL1 {
    function withdrawAndUnwrap(uint256 _amount, bool _claim) external returns (bool);
    function withdrawAllAndUnwrap(bool _claim) external;
    function getReward(address _account, bool _claimExtras) external returns (bool);
    function pid() external view returns (uint256);
    function rewardToken() external view returns (address);
    function earned(address account) external view returns (uint256);
    function extraRewardsLength() external view returns (uint256);
    function extraRewards(uint256 index) external view returns (address);
}
