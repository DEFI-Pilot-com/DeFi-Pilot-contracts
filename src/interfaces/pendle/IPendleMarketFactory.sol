// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.0;

interface IPendleMarketFactory {
    function isValidMarket(address market) external view returns (bool);
}
