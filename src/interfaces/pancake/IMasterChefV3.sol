// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

interface IMasterChefV3 {
    function balanceOf(address user) external view returns (uint256);
    function tokenOfOwnerByIndex(address user, uint256 index) external view returns (uint256);
    function withdraw(uint256 tokenId, address to) external returns (uint256);
    function harvest(uint256 tokenId, address to) external returns (uint256);
    function pendingCake(uint256 tokenId) external view returns (uint256);
    function emergency() external view returns (bool);
    function getLatestPeriodInfoByPid(uint256 pid) external view returns (uint256 cakePerSecond, uint256 endTime);
    function poolInfo(uint256 pid)
        external
        view
        returns (
            uint256 allocPoint,
            address v3Pool,
            address token0,
            address token1,
            uint24 fee,
            uint256 totalLiquidity,
            uint256 totalBoostLiquidity
        );
    function userPositionInfos(uint256 tokenId)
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
    struct CollectParams {
        uint256 tokenId;
        address recipient;
        uint128 amount0Max;
        uint128 amount1Max;
    }

    function collect(CollectParams calldata params) external returns (uint256 amount0, uint256 amount1);
}
