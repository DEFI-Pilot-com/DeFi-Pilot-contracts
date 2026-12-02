// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.0;

interface IPMarket {
    function readTokens() external view returns (address _SY, address _PT, address _YT);
    function factory() external view returns (address);
    function isExpired() external view returns (bool);
    function expiry() external view returns (uint256);
}
