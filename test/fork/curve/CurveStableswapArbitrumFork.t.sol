// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {CurveForkBase} from "./CurveForkBase.sol";

/// @notice Stableswap pools of the Arbitrum allow list (curve-whitelist-final-2026-11-06.md) through CurveLibrary: the
///         old 2pool and StableSwap NG pools with coins of different decimals. Every test enters, tops up, exits in
///         part and in full and removes the slot; after every step NAV is checked against the pool's exit. The old
///         native wstETH pool, the factory plain pools and the metapool these tests ran on before the list are refused
///         (CurveAllowListFork): the Arbitrum list holds no old factory pool.
contract CurveStableswapArbitrumFork is CurveForkBase {
    // pools and LP tokens: api.curve.finance/v1/getPools/arbitrum/{main,factory-stable-ng}, 27.10.2026; all in the
    // Arbitrum allow list
    address internal constant TWO_POOL = 0x7f90122BF0700F9E7e1F688fe926940E8839F353; // main, USDC.e/USDT0, $0.63M
    address internal constant BTC_NG_POOL = 0x186cF879186986A20aADFb7eAD50e3C20cb26CeC; // NG, WBTC/tBTC, $0.59M
    address internal constant CRVUSD_USDT_NG_POOL = 0x73aF1150F265419Ef8a5DB41908B700C32D49135; // NG, crvUSD/USDT0

    uint8 internal constant SLOT = 7;

    function test_Curve_OldPlainTwoPoolArbitrum_Lifecycle() external {
        address[] memory coins = _list(ARB_USDC_E, ARB_USDT);
        _stand(false, coins, false);
        _give(ARB_USDC_E, 3000e6);
        _give(ARB_USDT, 3000e6);
        Pool memory p = _pool(TWO_POOL, TWO_POOL, coins, false);
        _activate(SLOT, abi.encode(p.pool));
        _assertNav("after activation", 0);

        _run(_addAction(SLOT, p, _arr(1000e6, 1000e6)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP after the entry");
        _assertNav("after the entry", _exitUsd(p));

        _run(_addAction(SLOT, p, _arr(0, 900e6)));
        assertGt(_lpOf(p), lp, "no LP from the single-coin top-up");
        lp = _lpOf(p);
        _assertNav("after the single-coin top-up", _exitUsd(p));

        _run(_removeAction(SLOT, p, lp / 3));
        assertEq(_lpOf(p), lp - lp / 3, "partial exit burned another LP amount");
        _assertNav("after the partial exit", _exitUsd(p));

        _run(_removeAction(SLOT, p, _lpOf(p)));
        assertEq(_lpOf(p), 0, "LP left after the full exit");
        assertEq(_allowanceLeft(p), 0, "allowance left to the pool");
        _assertNav("after the full exit", 0);

        _activate(SLOT, new bytes(0));
        assertEq(uint256(_flags()) & (1 << SLOT), 0, "slot still active");
    }

    /// @notice WBTC has 8 decimals and tBTC 18: the NG pool scales them to one precision.
    function test_Curve_NgBtcCoinsOfDifferentDecimalsArbitrum_Lifecycle() external {
        address[] memory coins = _list(ARB_WBTC, ARB_TBTC);
        _stand(false, coins, false);
        _give(ARB_WBTC, 0.03e8);
        _give(ARB_TBTC, 0.03e18);
        Pool memory p = _pool(BTC_NG_POOL, BTC_NG_POOL, coins, true);
        _activate(SLOT, abi.encode(p.pool));
        _assertNav("after activation", 0);

        _run(_addAction(SLOT, p, _arr(0.01e8, 0.01e18)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP after the entry");
        _assertNav("after the entry", _exitUsd(p));

        _run(_addAction(SLOT, p, _arr(0, 0.008e18)));
        assertGt(_lpOf(p), lp, "no LP from the tBTC top-up");
        lp = _lpOf(p);
        _assertNav("after the tBTC top-up", _exitUsd(p));

        _run(_removeAction(SLOT, p, lp / 3));
        assertEq(_lpOf(p), lp - lp / 3, "partial exit burned another LP amount");
        _assertNav("after the partial exit", _exitUsd(p));

        _run(_removeAction(SLOT, p, _lpOf(p)));
        assertEq(_lpOf(p), 0, "LP left after the full exit");
        assertEq(_allowanceLeft(p), 0, "allowance left to the pool");
        _assertNav("after the full exit", 0);

        _activate(SLOT, new bytes(0));
        assertEq(uint256(_flags()) & (1 << SLOT), 0, "slot still active");
    }

    /// @notice crvUSD has 18 decimals and USDT0 6.
    function test_Curve_NgCrvUsdUsdtArbitrum_Lifecycle() external {
        address[] memory coins = _list(ARB_CRVUSD, ARB_USDT);
        _stand(false, coins, false);
        _give(ARB_CRVUSD, 3000e18);
        _give(ARB_USDT, 3000e6);
        Pool memory p = _pool(CRVUSD_USDT_NG_POOL, CRVUSD_USDT_NG_POOL, coins, true);
        _activate(SLOT, abi.encode(p.pool));
        _assertNav("after activation", 0);

        _run(_addAction(SLOT, p, _arr(500e18, 500e6)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP after the entry");
        _assertNav("after the entry", _exitUsd(p));

        _run(_addAction(SLOT, p, _arr(0, 400e6)));
        assertGt(_lpOf(p), lp, "no LP from the USDT0 top-up");
        lp = _lpOf(p);
        _assertNav("after the USDT0 top-up", _exitUsd(p));

        _run(_removeAction(SLOT, p, lp / 3));
        assertEq(_lpOf(p), lp - lp / 3, "partial exit burned another LP amount");
        _assertNav("after the partial exit", _exitUsd(p));

        _run(_removeAction(SLOT, p, _lpOf(p)));
        assertEq(_lpOf(p), 0, "LP left after the full exit");
        assertEq(_allowanceLeft(p), 0, "allowance left to the pool");
        _assertNav("after the full exit", 0);

        _activate(SLOT, new bytes(0));
        assertEq(uint256(_flags()) & (1 << SLOT), 0, "slot still active");
    }
}
