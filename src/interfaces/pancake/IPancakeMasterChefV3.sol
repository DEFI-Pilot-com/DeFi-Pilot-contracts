// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @notice CAKE farm. A staked position physically sits on the MasterChef.
interface IPancakeMasterChefV3 {
    function userPositionInfos(
        uint256 tokenId
    )
        external
        view
        returns (
            uint128 liquidity,
            uint128 boostLiquidity,
            int24 tickLower,
            int24 tickUpper,
            uint256 rewardGrowthInside,
            uint256 reward,
            address user,
            uint256 pid,
            uint256 boostMultiplier
        );

    function pendingCake(uint256 tokenId) external view returns (uint256);
}
