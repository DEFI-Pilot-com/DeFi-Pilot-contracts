// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @notice Minimal Fluid fToken interface (ERC4626-like).
interface IFToken {
    /// @notice Returns underlying asset address.
    function asset() external view returns (address);

    /// @notice Returns fToken share balance of `account`.
    function balanceOf(address account) external view returns (uint256);

    /// @notice Converts shares to underlying assets using current exchange rate.
    function convertToAssets(uint256 shares_) external view returns (uint256);
}
