// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

interface ICometRewards {
    function claim(address comet, address src, bool shouldAccrue) external;
}
