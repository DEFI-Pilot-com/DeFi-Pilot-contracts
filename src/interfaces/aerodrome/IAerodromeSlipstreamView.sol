// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.30;

/// @dev Slipstream keys pools by TICK SPACING, not by a fee tier. Passing a fee
///      here would silently resolve to the wrong pool or to nothing at all.
interface IAerodromeCLFactory {
    function getPool(
        address tokenA,
        address tokenB,
        int24 tickSpacing
    ) external view returns (address);
}

interface IAerodromeCLPool {
    function slot0()
        external
        view
        returns (uint160, int24, uint16, uint16, uint16, bool);

    function tickSpacing() external view returns (int24);

    function liquidity() external view returns (uint128);

    function token0() external view returns (address);

    function token1() external view returns (address);

    function fee() external view returns (uint24);

    function gauge() external view returns (address);
}
