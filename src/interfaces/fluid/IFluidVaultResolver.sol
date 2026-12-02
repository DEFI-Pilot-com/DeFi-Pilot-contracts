// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {VaultEntireData} from "./IFluidLiquidityResolver.sol";

interface IFluidVaultResolver {
    function FACTORY() external view returns (address);

    function vaultByNftId(uint256 nftId) external view returns (address);

    function getPositionDataRaw(address vault, uint256 nftId) external view returns (uint256);

    function getTickDataRaw(address vault, int256 tick) external view returns (uint256);

    function getAllVaultsAddresses() external view returns (address[] memory);

    function getVaultEntireData(address vault_) external view returns (VaultEntireData memory vaultData_);
}
