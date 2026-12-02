// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

interface IFluidLendingResolver {
    function getAllFTokens() external view returns (address[] memory);
}
