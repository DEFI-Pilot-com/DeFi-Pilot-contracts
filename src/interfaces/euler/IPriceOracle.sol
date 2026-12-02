// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.30;

interface IPriceOracle {
    function getQuote(uint256 amount, address base, address quote) external view returns (uint256);
}
