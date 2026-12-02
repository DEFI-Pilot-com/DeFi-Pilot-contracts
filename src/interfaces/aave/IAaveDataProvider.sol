// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

interface IAaveDataProvider {
    function getReserveTokensAddresses(address _token) external view returns (address, address, address);

    function getUserAccountData(
        address _user
    )
        external
        view
        returns (
            uint256 totalCollateralBase,
            uint256 totalDebtBase,
            uint256 availableBorrowsBase,
            uint256 currentLiquidationThreshold,
            uint256 ltv,
            uint256 healthFactor
        );
}
