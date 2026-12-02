// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

//main Convex contract(booster.sol) basic interface
interface IStaker{
    //deposit into convex, receive a tokenized deposit.  parameter to stake immediately
    function deposit(uint256 _pid, uint256 _amount) external returns(bool);
    function poolInfo(uint256 _pid) external view returns (
        address lptoken, address gauge, address rewards, bool shutdown, address factory
    );
    function calculatePlatformFees(uint256 _amount) external view returns (uint256);
}
