// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

interface IAerodromeGauge {
    function earned(
        address account,
        uint256 tokenId
    ) external view returns (uint256);

    function rewardToken() external view returns (address);
}
