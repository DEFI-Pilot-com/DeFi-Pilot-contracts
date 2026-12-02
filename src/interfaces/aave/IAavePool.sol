// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @notice Minimal Aave V3 Pool view surface used at deploy-time to walk from
///         the Pool address to the PoolDataProvider via ADDRESSES_PROVIDER.
interface IAavePool {
    struct ReserveData {
        uint256 configuration;
        uint128 liquidityIndex;
        uint128 currentLiquidityRate;
        uint128 variableBorrowIndex;
        uint128 currentVariableBorrowRate;
        uint128 currentStableBorrowRate;
        uint40 lastUpdateTimestamp;
        uint16 id;
        address aTokenAddress;
    }

    struct EModeCategory {
        uint16 ltv;
        uint16 liquidationThreshold;
        uint16 liquidationBonus;
        address priceSource;
        string label;
    }

    function getReserveNormalizedIncome(address asset) external view returns (uint256);
    function getReserveNormalizedVariableDebt(address asset) external view returns (uint256);
    function POOL_REVISION() external view returns (uint256);

    function getUserAccountData(address user)
        external
        view
        returns (uint256, uint256, uint256, uint256, uint256, uint256);
    function getUserConfiguration(address user) external view returns (uint256);
    function getUserEMode(address user) external view returns (uint256);
    function getConfiguration(address asset) external view returns (uint256);
    function getReserveData(address asset) external view returns (ReserveData memory);
    function getReservesList() external view returns (address[] memory);
    function getEModeCategoryData(uint8 category) external view returns (EModeCategory memory);
    function getEModeCategoryCollateralConfig(uint8 category) external view returns (uint16, uint16, uint16);
    function getEModeCategoryCollateralBitmap(uint8 category) external view returns (uint128);

    function ADDRESSES_PROVIDER() external view returns (address);
}
