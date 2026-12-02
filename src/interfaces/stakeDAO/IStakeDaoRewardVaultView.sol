// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

interface IStakeDaoRewardVault {
    function asset() external view returns (address);

    function balanceOf(address account) external view returns (uint256);

    function convertToAssets(uint256 shares) external view returns (uint256);
}
