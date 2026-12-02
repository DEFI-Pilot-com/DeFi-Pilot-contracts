// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

interface IStakeDAOStrategy {
    function LOCKER() external view returns (address);
    function MINTER() external view returns (address);
}

interface IStakeDAOAllocator {
    function getAllocationTargets(address gauge) external view returns (address[] memory);
}

interface IStakeDAOSidecar {
    function getPendingRewards() external view returns (uint256);
    function BOOSTER() external view returns (address);
    function baseRewardPool() external view returns (address);
}
