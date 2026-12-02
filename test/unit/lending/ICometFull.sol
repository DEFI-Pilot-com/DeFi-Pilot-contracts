// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {AssetInfo} from "../../../src/interfaces/compound/IAssetList.sol";

struct CometTotalsBasic {
    uint64 baseSupplyIndex;
    uint64 baseBorrowIndex;
    uint64 trackingSupplyIndex;
    uint64 trackingBorrowIndex;
    uint104 totalSupplyBase;
    uint104 totalBorrowBase;
    uint40 lastAccrualTime;
    uint8 pauseFlags;
}

interface ICometFull {
    function supplyTo(address dst, address asset, uint256 amount) external;
    function absorb(address absorber, address[] calldata accounts) external;
    function accrueAccount(address account) external;
    function pause(bool supplyPaused, bool transferPaused, bool withdrawPaused, bool absorbPaused, bool buyPaused)
        external;
    function isLiquidatable(address account) external view returns (bool);
    function isBorrowCollateralized(address account) external view returns (bool);
    function userBasic(address account) external view returns (int104, uint64, uint64, uint16, uint8);
    function totalsBasic() external view returns (CometTotalsBasic memory);
    function getAssetInfoByAddress(address asset) external view returns (AssetInfo memory);
    function getPrice(address priceFeed) external view returns (uint256);
    function baseTokenPriceFeed() external view returns (address);
    function pauseGuardian() external view returns (address);
}
