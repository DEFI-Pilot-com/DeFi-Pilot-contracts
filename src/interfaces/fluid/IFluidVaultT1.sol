// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

interface IFluidVaultT1 {
    function fetchLatestPosition(int256 tick, uint256 tickId, uint256 rawDebt, uint256 tickData)
        external
        view
        returns (int256, uint256, uint256, uint256, uint256);
}
