// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {CurveForkBase} from "./CurveForkBase.sol";

interface ICryptoPoolState {
    function D() external view returns (uint256);
    function price_scale(uint256 k) external view returns (uint256);
    function balances(uint256 i) external view returns (uint256);
}

/// @notice Cryptoswap pools of the owner's allow list (curve-whitelist-final-2026-11-06.md) through CurveLibrary:
///         tricrypto v1, tricrypto2, tricrypto-NG with and without native ETH, on Ethereum and Arbitrum. Every
///         lifecycle enters, tops up, exits in part and in full and removes the slot; after every step NAV is checked
///         against what the pool's own exit pays. The list holds no two-coin cryptoswap pool: the crypto v2,
///         CryptoSwap factory and twocrypto pools these tests ran on before are refused (CurveAllowListFork).
contract CurveCryptoswapFork is CurveForkBase {
    // pools and LP tokens: api.curve.finance/v1/getPools/*/{crypto,main,factory-tricrypto}, all in the allow list
    address internal constant TRICRYPTO_V1 = 0x80466c64868E1ab14a1Ddf27A676C3fcBE638Fe5; // $0.29M, LP separate
    address internal constant TRICRYPTO_V1_LP = 0xcA3d75aC011BF5aD07a98d02f18225F9bD9A6BDF;
    address internal constant TRICRYPTO2 = 0xD51a44d3FaE010294C616388b506AcdA1bfAAE46; // $10.9M
    address internal constant TRICRYPTO2_LP = 0xc4AD29ba4B3c580e6D59105FFf484999997675Ff;
    address internal constant TRICRYPTO_USDT_NG = 0xf5f5B97624542D72A9E06f04804Bf81baA15e2B4; // tricrypto-NG, $13.3M
    address internal constant TRICRYPTO_USDC_NG = 0x7F86Bf177Dd4F3494b841a37e810A34dD56c829B; // tricrypto-NG, $5.4M
    address internal constant ARB_TRICRYPTO = 0x960ea3e3C7FB317332d990873d354E18d7645590; // old tricrypto, $0.73M
    address internal constant ARB_TRICRYPTO_LP = 0x8e0B8c8BB9db49a46697F3a5Bb8A308e744821D2;
    address internal constant ARB_TRICRYPTO_CRVUSD_NG = 0x82670f35306253222F8a165869B28c64739ac62e; // $0.35M

    uint8 internal constant SLOT = 5;

    /// @notice tricrypto v1 is listed, but at the pinned block its price scales lag the feeds so far that the LP's
    ///         value (its share of D at the cheapest feed price per unit of price scale, H5) is more than 1 % below the
    ///         pro-rata balances: even a pro-rata entry loses more than the action limit, and the guard refuses it.
    ///         BREAKING_CHANGES 2026-11-05: "A regular entry into a pool can revert with E_56 when the valuation
    ///         discount exceeds the action balance delta limit"; DECISIONS 107 keeps such pools in the list.
    function test_Curve_TricryptoV1_EntryRefusedWhileItsValuationDiscountExceedsTheActionLimit() external {
        address[] memory coins = _list(ETH_USDT, ETH_WBTC, ETH_WETH);
        _stand(true, coins, false);
        Pool memory p = _pool(TRICRYPTO_V1, TRICRYPTO_V1_LP, coins, false);
        _activate(SLOT, abi.encode(p.pool));
        ICryptoPoolState state = ICryptoPoolState(TRICRYPTO_V1);
        uint256[] memory amounts = new uint256[](3);
        uint256 proRataUsd;
        for (uint256 i; i < 3; i++) {
            amounts[i] = state.balances(i) / 100;
            proRataUsd += _usd(coins[i], state.balances(i));
            _give(coins[i], amounts[i]);
        }
        uint256 unitUsd = _usd(ETH_USDT, 1e6);
        unitUsd = _min(unitUsd, _usd(ETH_WBTC, 1e8) * 1e18 / state.price_scale(0));
        unitUsd = _min(unitUsd, _usd(ETH_WETH, 1e18) * 1e18 / state.price_scale(1));
        uint256 valuedUsd = state.D() * unitUsd / 1e18;

        assertLt(valuedUsd, proRataUsd - proRataUsd * DELTA_LIMIT / 1e18, "discount within the action limit");
        vm.expectRevert(bytes("E_56"));
        _run(_addAction(SLOT, p, amounts));
    }

    function test_Curve_Tricrypto2_Lifecycle() external {
        address[] memory coins = _list(ETH_USDT, ETH_WBTC, ETH_WETH);
        _stand(true, coins, false);
        _give(ETH_USDT, 3000e6);
        _give(ETH_WBTC, 0.04e8);
        _give(ETH_WETH, 1.2e18);
        Pool memory p = _pool(TRICRYPTO2, TRICRYPTO2_LP, coins, false);
        _activate(SLOT, abi.encode(p.pool));
        _assertNav("after activation", 0);

        _run(_addAction(SLOT, p, _arr(800e6, 0.01e8, 0.35e18)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP after the entry");
        _assertNav("after the entry", _exitUsd(p));

        _run(_addAction(SLOT, p, _arr(1000e6, 0, 0)));
        assertGt(_lpOf(p), lp, "no LP from the USDT top-up");
        lp = _lpOf(p);
        _assertNav("after the USDT top-up", _exitUsd(p));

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

    function test_Curve_TricryptoNgUsdc_Lifecycle() external {
        address[] memory coins = _list(ETH_USDC, ETH_WBTC, ETH_WETH);
        _stand(true, coins, false);
        _give(ETH_USDC, 3000e6);
        _give(ETH_WBTC, 0.04e8);
        _give(ETH_WETH, 1.2e18);
        Pool memory p = _pool(TRICRYPTO_USDC_NG, TRICRYPTO_USDC_NG, coins, false);
        _activate(SLOT, abi.encode(p.pool));
        _assertNav("after activation", 0);

        _run(_addAction(SLOT, p, _arr(800e6, 0.01e8, 0.35e18)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP after the entry");
        _assertNav("after the entry", _exitUsd(p));

        _run(_addAction(SLOT, p, _arr(1000e6, 0, 0)));
        assertGt(_lpOf(p), lp, "no LP from the USDC top-up");
        lp = _lpOf(p);
        _assertNav("after the USDC top-up", _exitUsd(p));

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

    /// @notice tricrypto-NG with the WETH coin (index 2) moved as native ETH by use_eth.
    function test_Curve_TricryptoNg_NativeLifecycle() external {
        address[] memory coins = _list(ETH_USDT, ETH_WBTC, ETH_WETH);
        _stand(true, coins, true);
        _give(ETH_USDT, 3000e6);
        _give(ETH_WBTC, 0.04e8);
        _give(ETH_WETH, 2e18);
        Pool memory p = _pool(TRICRYPTO_USDT_NG, TRICRYPTO_USDT_NG, coins, false);
        p.withFlag = true;
        _activate(SLOT, abi.encode(p.pool));

        _run(_addAction(SLOT, p, _arr(800e6, 0.01e8, 0.35e18)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP after the WETH entry");
        _assertNav("after the WETH entry", _exitUsd(p));

        _unwrap(0.3e18);
        (p.flag, p.nativeIndex) = (true, 2);
        _run(_addAction(SLOT, p, _arr(0, 0, 0.3e18)));
        assertGt(_lpOf(p), lp, "no LP from the native top-up");
        assertEq(address(protector).balance, 0, "native not spent");
        (p.flag, p.nativeIndex) = (false, NO_NATIVE);
        lp = _lpOf(p);
        _assertNav("after the native top-up", _exitUsd(p));

        _run(_removeAction(SLOT, p, lp / 3));
        assertEq(_lpOf(p), lp - lp / 3, "partial exit burned another LP amount");
        _assertNav("after the partial WETH exit", _exitUsd(p));

        p.flag = true;
        uint256 wethBefore = IERC20Extended(ETH_WETH).balanceOf(address(protector));
        _run(_removeAction(SLOT, p, _lpOf(p)));
        assertEq(_lpOf(p), 0, "LP left after the full exit");
        assertGt(address(protector).balance, 0, "no native ETH from the use_eth exit");
        assertEq(IERC20Extended(ETH_WETH).balanceOf(address(protector)), wethBefore, "WETH paid, not native ETH");
        assertEq(_allowanceLeft(p), 0, "allowance left to the pool");
        _assertNav("after the full native exit", 0);

        _wrapAll();
        _assertNav("after wrapping native back", 0);
        _activate(SLOT, new bytes(0));
        assertEq(uint256(_flags()) & (1 << SLOT), 0, "slot still active");
    }

    function test_Curve_OldTricryptoArbitrum_Lifecycle() external {
        address[] memory coins = _list(ARB_USDT, ARB_WBTC, ARB_WETH);
        _stand(false, coins, false);
        _give(ARB_USDT, 3000e6);
        _give(ARB_WBTC, 0.04e8);
        _give(ARB_WETH, 1.2e18);
        Pool memory p = _pool(ARB_TRICRYPTO, ARB_TRICRYPTO_LP, coins, false);
        _activate(SLOT, abi.encode(p.pool));
        _assertNav("after activation", 0);

        _run(_addAction(SLOT, p, _arr(800e6, 0.01e8, 0.35e18)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP after the entry");
        _assertNav("after the entry", _exitUsd(p));

        _run(_addAction(SLOT, p, _arr(0, 0, 0.3e18)));
        assertGt(_lpOf(p), lp, "no LP from the WETH top-up");
        lp = _lpOf(p);
        _assertNav("after the WETH top-up", _exitUsd(p));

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

    /// @notice tricrypto-NG on Arbitrum with the WETH coin (index 2) moved as native ETH by use_eth.
    function test_Curve_TricryptoNgArbitrum_NativeLifecycle() external {
        address[] memory coins = _list(ARB_CRVUSD, ARB_WBTC, ARB_WETH);
        _stand(false, coins, true);
        _give(ARB_CRVUSD, 3000e18);
        _give(ARB_WBTC, 0.04e8);
        _give(ARB_WETH, 2e18);
        Pool memory p = _pool(ARB_TRICRYPTO_CRVUSD_NG, ARB_TRICRYPTO_CRVUSD_NG, coins, false);
        p.withFlag = true;
        _activate(SLOT, abi.encode(p.pool));

        _run(_addAction(SLOT, p, _arr(800e18, 0.01e8, 0.35e18)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP after the WETH entry");
        _assertNav("after the WETH entry", _exitUsd(p));

        _unwrap(0.3e18);
        (p.flag, p.nativeIndex) = (true, 2);
        _run(_addAction(SLOT, p, _arr(0, 0, 0.3e18)));
        assertGt(_lpOf(p), lp, "no LP from the native top-up");
        assertEq(address(protector).balance, 0, "native not spent");
        (p.flag, p.nativeIndex) = (false, NO_NATIVE);
        lp = _lpOf(p);
        _assertNav("after the native top-up", _exitUsd(p));

        _run(_removeAction(SLOT, p, lp / 3));
        assertEq(_lpOf(p), lp - lp / 3, "partial exit burned another LP amount");
        _assertNav("after the partial WETH exit", _exitUsd(p));

        p.flag = true;
        uint256 wethBefore = IERC20Extended(ARB_WETH).balanceOf(address(protector));
        _run(_removeAction(SLOT, p, _lpOf(p)));
        assertEq(_lpOf(p), 0, "LP left after the full exit");
        assertGt(address(protector).balance, 0, "no native ETH from the use_eth exit");
        assertEq(IERC20Extended(ARB_WETH).balanceOf(address(protector)), wethBefore, "WETH paid, not native ETH");
        assertEq(_allowanceLeft(p), 0, "allowance left to the pool");
        _assertNav("after the full native exit", 0);

        _wrapAll();
        _assertNav("after wrapping native back", 0);
        _activate(SLOT, new bytes(0));
        assertEq(uint256(_flags()) & (1 << SLOT), 0, "slot still active");
    }

    function _min(uint256 a, uint256 b) internal pure returns (uint256) {
        return a < b ? a : b;
    }
}
