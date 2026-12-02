// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity 0.8.30;

interface IPendleExpiry {
    function expiry() external view returns (uint256);
}
