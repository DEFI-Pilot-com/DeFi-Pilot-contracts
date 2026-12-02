// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.0;

/// @notice Minimal interface for Euler GenericFactory / EulerEarn factory provenance checks.
interface IEulerFactory {
    function isProxy(address proxy) external view returns (bool);
}
