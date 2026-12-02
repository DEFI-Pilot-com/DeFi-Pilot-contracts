// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

interface ICometAbsorbLike {
    struct AssetInfo {
        uint8 offset;
        address asset;
        address priceFeed;
        uint64 scale;
        uint64 borrowCollateralFactor;
        uint64 liquidateCollateralFactor;
        uint64 liquidationFactor;
        uint128 supplyCap;
    }

    function getAssetInfoByAddress(address asset) external view returns (AssetInfo memory);
    function isLiquidatable(address account) external view returns (bool);
    function absorb(address absorber, address[] calldata accounts) external;
}
