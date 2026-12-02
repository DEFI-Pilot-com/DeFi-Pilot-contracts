// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

interface IV4PositionManager {
    function ownerOf(uint256 tokenId) external view returns (address);

    function getPositionLiquidity(
        uint256 tokenId
    ) external view returns (uint128);

    /// @dev Returns the pool key flattened — currency0, currency1, fee,
    ///      tickSpacing, hooks — followed by the packed position info:
    ///      [poolId 200 bits][tickUpper int24][tickLower int24][hasSubscriber uint8]
    function getPoolAndPositionInfo(
        uint256 tokenId
    )
        external
        view
        returns (
            address currency0,
            address currency1,
            uint24 fee,
            int24 tickSpacing,
            address hooks,
            uint256 info
        );
}
