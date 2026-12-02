// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.30;

interface IPancakeV3LmPool {
    function lmLiquidity() external view returns (uint128);
    function lastRewardTimestamp() external view returns (uint32);
    function getRewardGrowthInside(int24 tickLower, int24 tickUpper) external view returns (uint256);
}
