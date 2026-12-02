// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

//main Convex contract(booster.sol) basic interface
interface IRewardContract{
    function withdraw(uint256 _amount, bool _claim) external returns(bool);
    function withdrawAll(bool claim) external;
    function getReward(address _account) external;
    function convexPoolId() external view returns (uint256);
    function curveGauge() external view returns (address);
    function convexStaker() external view returns (address);
    function rewardHook() external view returns (address);
    function crv() external view returns (address);
    function coins(uint256 i) external view returns (address);
    function balances(uint256 i) external view returns (uint256);
    function totalBalance() external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function rewardLength() external view returns (uint256);
    function rewards(uint256 index) external view returns (
        address reward_token,
        uint256 reward_integral,
        uint256 reward_remaining
    );
    function claimable_reward(address token, address account) external view returns (uint256);
    function reward_integral_for(address token, address account) external view returns (uint256);
}
