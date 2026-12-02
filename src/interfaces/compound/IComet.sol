// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {AssetInfo} from "./IAssetList.sol";

interface IComet {
    struct TotalsBasic {
        uint64 baseSupplyIndex;
        uint64 baseBorrowIndex;
        uint64 trackingSupplyIndex;
        uint64 trackingBorrowIndex;
        uint104 totalSupplyBase;
        uint104 totalBorrowBase;
        uint40 lastAccrualTime;
        uint8 pauseFlags;
    }

    function totalsBasic() external view returns (TotalsBasic memory);
    function getBorrowRate(uint256 utilization) external view returns (uint64);
    function getUtilization() external view returns (uint256);

    function numAssets() external view returns (uint8);
    function getAssetInfo(uint8 index) external view returns (AssetInfo memory);
    function getPrice(address priceFeed) external view returns (uint256);
    function baseTokenPriceFeed() external view returns (address);
    function baseScale() external view returns (uint64);

    function supply(address asset, uint256 amount) external;

    function withdraw(address asset, uint256 amount) external;

    function balanceOf(address account) external view returns (uint256);

    function collateralBalanceOf(address account, address asset) external view returns (uint256);

    function borrowBalanceOf(address account) external view returns (uint256);

    function assetList() external view returns (address);

    function baseToken() external view returns (address);
}
