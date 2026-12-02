// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

interface ICurveChildGaugeFactory {
    function minted(address user, address gauge) external view returns (uint256);
}
