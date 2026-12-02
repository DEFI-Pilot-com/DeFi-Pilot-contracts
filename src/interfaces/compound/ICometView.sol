// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

interface IComet {
    function baseToken() external view returns (address);

    function balanceOf(address account) external view returns (uint256);

    function borrowBalanceOf(address account) external view returns (uint256);

    function collateralBalanceOf(
        address account,
        address asset
    ) external view returns (uint128);

    function numAssets() external view returns (uint8);

    function getAssetInfo(
        uint8 i
    )
        external
        view
        returns (
            uint8 offset,
            address asset,
            address priceFeed,
            uint64 scale,
            uint64 borrowCollateralFactor,
            uint64 liquidateCollateralFactor,
            uint64 liquidationFactor,
            uint128 supplyCap
        );

    function totalsCollateral(
        address asset
    ) external view returns (uint128 totalSupplyAsset, uint128 reserved);

    function getUtilization() external view returns (uint256);

    function getSupplyRate(uint256 utilization) external view returns (uint64);

    function getBorrowRate(uint256 utilization) external view returns (uint64);

    function isBorrowCollateralized(
        address account
    ) external view returns (bool);
}

interface ICometRewardsView {
    function rewardConfig(
        address comet
    )
        external
        view
        returns (address token, uint64 rescaleFactor, bool shouldUpscale);
}
