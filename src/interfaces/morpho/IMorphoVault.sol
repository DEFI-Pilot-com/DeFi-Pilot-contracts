// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.30;

/// @notice Minimal Morpho vault interface (ERC4626-like).
interface IMorphoVault {
    /// @notice Deposit assets into the vault for `receiver`.
    /// @return shares Minted vault shares.
    function deposit(uint256 assets, address receiver) external returns (uint256 shares);

    /// @notice Withdraw assets from the vault to `receiver`, spending `owner` shares.
    /// @return shares Burned vault shares.
    function withdraw(uint256 assets, address receiver, address owner) external returns (uint256 shares);

    /// @notice Redeem shares from the vault to `receiver`, spending `owner` shares.
    /// @return assets Withdrawn asset amount.
    function redeem(uint256 shares, address receiver, address owner) external returns (uint256 assets);

    function asset() external view returns (address);
    function convertToAssets(uint256 shares) external view returns (uint256 assets);
    function balanceOf(address account) external view returns (uint256);

    /// @notice Adapter registry the vault is pinned to. Vault V2 only.
    function adapterRegistry() external view returns (address);

    /// @notice Number of adapters currently registered on the vault. Vault V2 only.
    function adaptersLength() external view returns (uint256);

    /// @notice Adapter at position `index` in the vault's adapter list. Vault V2 only.
    function adapters(uint256 index) external view returns (address);

    /// @notice Whether `adapter` is registered on the vault. Vault V2 only.
    function isAdapter(address adapter) external view returns (bool);

    /// @notice Current liquidity adapter for the vault. Vault V2 only.
    function liquidityAdapter() external view returns (address);

    /// @notice Whether the vault has permanently given up the ability to call `selector`. Vault V2 only.
    function abdicated(bytes4 selector) external view returns (bool);
}
