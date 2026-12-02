// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @notice ERC20 with the metadata getters used across the repo and the Aave aToken underlying getter.
interface IERC20Extended is IERC20 {
    /// @notice Token decimals.
    /// @return Number of decimals.
    function decimals() external view returns (uint8);

    /// @notice Token symbol.
    /// @return Symbol string.
    function symbol() external view returns (string memory);

    /// @notice Underlying asset of an Aave aToken; tokens that do not implement it revert.
    /// @return Underlying asset address.
    function UNDERLYING_ASSET_ADDRESS() external view returns (address);
}
