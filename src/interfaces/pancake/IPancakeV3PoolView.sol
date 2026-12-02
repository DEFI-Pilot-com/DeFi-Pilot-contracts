// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.30;

/// @notice The two pool views the CAKE accrual needs.
interface IPancakeV3PoolLm {
    function lmPool() external view returns (address);

    function slot0()
        external
        view
        returns (uint160, int24, uint16, uint16, uint16, uint32, bool);
}

interface IPancakeV3Factory {
    function getPool(
        address tokenA,
        address tokenB,
        uint24 fee
    ) external view returns (address);
}

interface IPancakeV3Pool {
    function slot0()
        external
        view
        returns (uint160, int24, uint16, uint16, uint16, uint32, bool);

    function tickSpacing() external view returns (int24);

    function liquidity() external view returns (uint128);

    function token0() external view returns (address);

    function token1() external view returns (address);
}
