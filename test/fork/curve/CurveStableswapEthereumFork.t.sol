// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {CurveForkBase} from "./CurveForkBase.sol";

/// @notice Stableswap pool types on Ethereum through CurveLibrary, on pools of the owner's allow list
///         (curve-whitelist-final-2026-11-06.md): old main-registry plain, factory native with stored rates, factory
///         plain with balances and a rebasing coin, crvUSD factory. Every test enters, tops up, exits in part and in
///         full and removes the slot; after every step NAV is checked against what the pool's own exit pays. The old
///         native stETH pool and the metapools these tests ran on before the list are refused (CurveAllowListFork).
contract CurveStableswapEthereumFork is CurveForkBase {
    // pools and LP tokens: api.curve.finance/v1/getPools/ethereum/{main,factory,factory-crvusd}, 27.10.2026; all in
    // the Ethereum allow list
    address internal constant THREE_POOL = 0xbEbc44782C7dB0a1A60Cb6fe97d0b483032FF1C7; // main, Vyper 0.2.4, $160M
    address internal constant STETH_NG_POOL = 0x21E27a5E5513D6e65C4f830167390997aA84843a; // factory, ETH/stETH, $22.6M
    address internal constant STLINK_LINK_POOL = 0x1c899dED01954d0959E034b62a728e7fEbE593b0; // plain2balances, $0.34M
    address internal constant CRVUSD_USDT_POOL = 0x390f3595bCa2Df7d23783dFd126427CCeb997BF4; // crvUSD factory, $28M

    uint8 internal constant SLOT = 1;

    function test_Curve_OldPlainThreePool_Lifecycle() external {
        address[] memory coins = _list(ETH_DAI, ETH_USDC, ETH_USDT);
        _stand(true, coins, false);
        _give(ETH_DAI, 3000e18);
        _give(ETH_USDC, 3000e6);
        _give(ETH_USDT, 3000e6);
        Pool memory p = _pool(THREE_POOL, ETH_3CRV, coins, false);
        _activate(SLOT, abi.encode(p.pool));
        _assertNav("after activation", 0);

        _run(_addAction(SLOT, p, _arr(1000e18, 1000e6, 1000e6)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP after the balanced entry");
        _assertNav("after the balanced entry", _exitUsd(p));

        // old pools have no single-coin add other than amounts with zeros
        _run(_addAction(SLOT, p, _arr(0, 1500e6, 0)));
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

    function test_Curve_CrvUsdFactoryPlain_Lifecycle() external {
        address[] memory coins = _list(ETH_USDT, ETH_CRVUSD);
        _stand(true, coins, false);
        _give(ETH_USDT, 3000e6);
        _give(ETH_CRVUSD, 3000e18);
        Pool memory p = _pool(CRVUSD_USDT_POOL, CRVUSD_USDT_POOL, coins, false);
        _activate(SLOT, abi.encode(p.pool));
        _assertNav("after activation", 0);

        _run(_addAction(SLOT, p, _arr(1500e6, 500e18)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP after the imbalanced entry");
        _assertNav("after the imbalanced entry", _exitUsd(p));

        _run(_addAction(SLOT, p, _arr(0, 1200e18)));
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

    /// @notice stLINK rebases; the plain2balances pool reads balanceOf. The Protector enters and tops up with LINK only
    ///         (stLINK balances are shares deal can not write) and is paid stLINK on the exits.
    function test_Curve_FactoryPlainBalancesRebasingStLink_Lifecycle() external {
        address[] memory coins = _list(ETH_STLINK, ETH_LINK);
        _stand(true, coins, false);
        _give(ETH_LINK, 300e18);
        Pool memory p = _pool(STLINK_LINK_POOL, STLINK_LINK_POOL, coins, false);
        _activate(SLOT, abi.encode(p.pool));
        _assertNav("after activation", 0);

        _run(_addAction(SLOT, p, _arr(0, 150e18)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP after the LINK entry");
        _assertNav("after the LINK entry", _exitUsd(p));

        _run(_addAction(SLOT, p, _arr(0, 100e18)));
        assertGt(_lpOf(p), lp, "no LP from the LINK top-up");
        lp = _lpOf(p);
        _assertNav("after the LINK top-up", _exitUsd(p));

        _run(_removeAction(SLOT, p, lp / 3));
        assertEq(_lpOf(p), lp - lp / 3, "partial exit burned another LP amount");
        assertGt(IERC20Extended(ETH_STLINK).balanceOf(address(protector)), 0, "no stLINK from the exit");
        _assertNav("after the partial exit", _exitUsd(p));

        _run(_removeAction(SLOT, p, _lpOf(p)));
        assertEq(_lpOf(p), 0, "LP left after the full exit");
        assertEq(_allowanceLeft(p), 0, "allowance left to the pool");
        _assertNav("after the full exit", 0);

        _activate(SLOT, new bytes(0));
        assertEq(uint256(_flags()) & (1 << SLOT), 0, "slot still active");
    }

    /// @notice Factory pool with native ETH as coin 0 and stored_rates (stETH-ng): entry and top-up send native ETH
    ///         unwrapped through ProdReader1, the exits pay native ETH, which is wrapped back at the end.
    function test_Curve_FactoryNativeWithStoredRates_Lifecycle() external {
        address[] memory coins = _list(address(0), ETH_STETH);
        _stand(true, coins, true);
        _give(ETH_WETH, 10e18);
        _giveStEth(10e18);
        Pool memory p = _pool(STETH_NG_POOL, STETH_NG_POOL, coins, false);
        p.nativeIndex = 0;
        _unwrap(6e18);
        _activate(SLOT, abi.encode(p.pool));
        _assertNav("after activation", 0);

        _run(_addAction(SLOT, p, _arr(2e18, 2e18)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP after the entry");
        _assertNav("after the entry", _exitUsd(p));

        _run(_addAction(SLOT, p, _arr(0, 3e18)));
        assertGt(_lpOf(p), lp, "no LP from the stETH top-up");
        lp = _lpOf(p);
        _assertNav("after the stETH top-up", _exitUsd(p));

        _run(_removeAction(SLOT, p, lp / 3));
        assertEq(_lpOf(p), lp - lp / 3, "partial exit burned another LP amount");
        _assertNav("after the partial exit", _exitUsd(p));

        _run(_removeAction(SLOT, p, _lpOf(p)));
        assertEq(_lpOf(p), 0, "LP left after the full exit");
        assertEq(_allowanceLeft(p), 0, "allowance left to the pool");
        _assertNav("after the full exit", 0);

        _wrapAll();
        assertEq(address(protector).balance, 0, "native left unwrapped");
        _assertNav("after wrapping native back", 0);
        _activate(SLOT, new bytes(0));
        assertEq(uint256(_flags()) & (1 << SLOT), 0, "slot still active");
    }
}
