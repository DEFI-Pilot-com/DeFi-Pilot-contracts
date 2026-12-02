// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.0;

/// @notice Minimal EVault interface for deposits and borrows
interface IEVault {
    function debtOf(address account) external view returns (uint256);
    function totalAssets() external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function cash() external view returns (uint256);
    function oracle() external view returns (address);
    function unitOfAccount() external view returns (address);
    function LTVLiquidation(address collateral) external view returns (uint16);
    function accountLiquidity(address account, bool liquidation) external view returns (uint256, uint256);

    /* ========== METADATA ========== */

    /// @notice Underlying ERC20 asset
    function asset() external view returns (address);

    /* ========== DEPOSIT / WITHDRAW ========== */

    /// @notice Deposit underlying asset into the vault
    /// @return shares Minted vault shares
    function deposit(uint256 assets, address receiver)
        external
        returns (uint256 shares);

    /// @notice Withdraw exact amount of underlying assets
    /// @return shares Burned vault shares
    function withdraw(uint256 assets, address receiver, address owner)
        external
        returns (uint256 shares);

    /* ========== BORROW / REPAY ========== */

    /// @notice Borrow underlying asset
    /// @return debtAmount Created debt
    function borrow(uint256 assets, address receiver)
        external
        returns (uint256 debtAmount);

    /// @notice Repay borrowed asset
    /// @return repaidAmount Amount of debt repaid
    function repay(uint256 assets, address owner)
        external
        returns (uint256 repaidAmount);

    function redeem(uint256 _shares, address _receiver, address _owner) external returns (uint256 assets);

    function transferFrom(address from, address to, uint256 value) external returns (bool);

    function transferFromMax(address from, address to) external returns (bool);

    function disableController() external;

    function balanceOf(address account) external view returns (uint256);

    function convertToAssets(uint256 shares) external view returns (uint256);

    function dToken() external view returns (address);
}