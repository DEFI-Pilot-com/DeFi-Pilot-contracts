// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.0;

interface ISYToken {
    /// @notice EIP-5115 asset category. Only TOKEN assets are Chainlink-priceable via a
    ///         per-token feed. LIQUIDITY assets (LP tokens) need a bespoke oracle and are
    ///         not supported by the reader.
    enum AssetType { TOKEN, LIQUIDITY }

    /// @notice Address of the yield-bearing token that the SY wraps internally.
    /// @dev Not the value asset: SY-cUSDC wraps cUSDC but its asset is USDC. Balance accounting
    ///      prefers assetInfo and only falls back here when the asset is not tracked by the
    ///      strategy, converting SY to this token through previewRedeem rather than assuming 1:1.
    function yieldToken() external view returns (address);

    /// @notice EIP-5115 quote for redeeming SY shares into one of the SY's output tokens.
    /// @dev The only standard SY -> yieldToken conversion; exchangeRate is defined for the asset only.
    function previewRedeem(address tokenOut, uint256 amountSharesToRedeem) external view returns (uint256);

    /// @notice EIP-5115 quote for the SY shares minted from depositing one of the SY's input tokens.
    function previewDeposit(address tokenIn, uint256 amountTokenToDeposit) external view returns (uint256);

    /// @notice EIP-5115 asset info: (category, address, decimals) of the underlying value asset.
    ///         `assetDecimals` is baked into `PendlePYLpOracle.getPtToAssetRate`, so callers
    ///         do not need to rescale by hand.
    function assetInfo() external view returns (AssetType, address, uint8);
}
