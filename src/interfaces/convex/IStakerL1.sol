// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

// Ethereum-mainnet Convex Booster (0xF403C135...). Different layout and deposit
// signature than the L2 Booster deployed on Arbitrum/OP under the same address.
interface IStakerL1 {
    function deposit(uint256 _pid, uint256 _amount, bool _stake) external returns (bool);
}
