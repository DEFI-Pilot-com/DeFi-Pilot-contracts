// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.0;

/// @notice Minimal interface for EulerEarn factory provenance checks.
interface IEulerEarnFactory {
    function isVault(address vault) external view returns (bool);
}
