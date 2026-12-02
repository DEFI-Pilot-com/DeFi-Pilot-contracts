// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.30;

/// @notice Minimal view into Morpho's official Vault V2 adapter registry.
interface IMorphoAdapterRegistry {
    function isInRegistry(address adapter) external view returns (bool);
}
