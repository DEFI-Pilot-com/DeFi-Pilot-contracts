// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

interface IRewardHook {
    function poolRewardLength(address pool) external view returns (uint256);
    function poolRewardList(address pool, uint256 index) external view returns (address);
}
