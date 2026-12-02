// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {CurveForkBase} from "./CurveForkBase.sol";

/// @notice StableSwap-NG through CurveLibrary on pools of the owner's allow list (curve-whitelist-final-2026-11-06.md):
///         plain pools with standard, ERC-4626, rebasing and oracle-rate coins; NG oracle pools and NG metapools
///         outside the list are refused (DECISIONS 107 replaced the oracle gate of DECISIONS 16 by the list). The
///         lifecycles enter, top up, exit in part and in full and remove the slot, with NAV checked against the pool's
///         own exit after every step.
contract CurveStableswapNgFork is CurveForkBase {
    // pools: api.curve.finance/v1/getPools/*/factory-stable-ng, asset types: NG factory get_pool_asset_types at the
    // pinned blocks; listed: items 7, 26, 15 and 10 of the Ethereum list and item 5 of the Arbitrum list
    address internal constant PAYPOOL = 0x383E6b4437b59fff47B619CBA855CA29342A8559; // PYUSD/USDC [0,0], $13.4M
    address internal constant CRVUSD_SUSDE_POOL = 0x57064F49Ad7123C92560882a45518374ad982e85; // [0,3], $0.71M
    address internal constant LINK_STLINK_POOL = 0x7E13876B92F1a62C599C231f783f682E96B91761; // [0,2], $5.5M
    address internal constant WEETH_WETH_POOL = 0xDB74dfDD3BB46bE8Ce6C33dC9D82777BCFc3dEd5; // [0,1]
    address internal constant ARB_USDC_USDT_POOL = 0x49b720F1Aab26260BEAec93A7BeB5BF2925b2A8F; // [0,0], $0.37M
    // not listed
    address internal constant ETHPLUS_WETH_POOL = 0x2c683fAd51da2cd17793219CC86439C1875c353e; // [1,0]
    address internal constant USD1_META_POOL = 0xC09e82f81Cb811DB0922dD48206fc2e212322caf; // NG metapool, $10M
    address internal constant ARB_UNIETH_WETH_POOL = 0xad37295881f53Fe6FDAb54493A06CD84f988646B; // [1,0]

    uint8 internal constant SLOT = 3;

    function test_Curve_NgPlainStandardCoins_Lifecycle() external {
        address[] memory coins = _list(ETH_PYUSD, ETH_USDC);
        _stand(true, coins, false);
        _give(ETH_PYUSD, 3000e6);
        _give(ETH_USDC, 3000e6);
        Pool memory p = _pool(PAYPOOL, PAYPOOL, coins, true);
        _activate(SLOT, abi.encode(p.pool));
        _assertNav("after activation", 0);

        _run(_addAction(SLOT, p, _arr(1000e6, 1000e6)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP after the entry");
        _assertNav("after the entry", _exitUsd(p));

        _run(_addAction(SLOT, p, _arr(0, 700e6)));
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

    /// @notice sUSDe is an ERC-4626 coin (asset type 3): the pool prices it by convertToAssets in stored_rates.
    function test_Curve_NgPlainErc4626Coin_Lifecycle() external {
        address[] memory coins = _list(ETH_CRVUSD, ETH_SUSDE);
        _stand(true, coins, false);
        _give(ETH_CRVUSD, 3000e18);
        _give(ETH_SUSDE, 3000e18);
        Pool memory p = _pool(CRVUSD_SUSDE_POOL, CRVUSD_SUSDE_POOL, coins, true);
        _activate(SLOT, abi.encode(p.pool));
        _assertNav("after activation", 0);

        _run(_addAction(SLOT, p, _arr(1000e18, 800e18)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP after the entry");
        _assertNav("after the entry", _exitUsd(p));

        _run(_addAction(SLOT, p, _arr(0, 600e18)));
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

    /// @notice stLINK is a rebasing coin (asset type 2): the Protector enters and tops up with LINK only (stLINK
    ///         balances are shares deal can not write) and is paid stLINK on the exits.
    function test_Curve_NgPlainRebasingCoin_Lifecycle() external {
        address[] memory coins = _list(ETH_LINK, ETH_STLINK);
        _stand(true, coins, false);
        _give(ETH_LINK, 300e18);
        Pool memory p = _pool(LINK_STLINK_POOL, LINK_STLINK_POOL, coins, true);
        _activate(SLOT, abi.encode(p.pool));
        _assertNav("after activation", 0);

        _run(_addAction(SLOT, p, _arr(150e18, 0)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP after the entry");
        _assertNav("after the entry", _exitUsd(p));

        _run(_addAction(SLOT, p, _arr(100e18, 0)));
        assertGt(_lpOf(p), lp, "no LP from the top-up");
        lp = _lpOf(p);
        _assertNav("after the top-up", _exitUsd(p));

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

    /// @notice weETH is an oracle-rate coin (asset type 1) of a listed pool.
    function test_Curve_NgOracleCoinListed_Lifecycle() external {
        address[] memory coins = _list(ETH_WETH, ETH_WEETH);
        _stand(true, coins, false);
        _give(ETH_WETH, 5e18);
        _give(ETH_WEETH, 5e18);
        Pool memory p = _pool(WEETH_WETH_POOL, WEETH_WETH_POOL, coins, true);
        _activate(SLOT, abi.encode(p.pool));
        _assertNav("after activation", 0);

        _run(_addAction(SLOT, p, _arr(1e18, 1e18)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP after the entry");
        _assertNav("after the entry", _exitUsd(p));

        _run(_addAction(SLOT, p, _arr(0, 1e18)));
        assertGt(_lpOf(p), lp, "no LP from the weETH top-up");
        lp = _lpOf(p);
        _assertNav("after the weETH top-up", _exitUsd(p));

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

    function test_Curve_NgOracleCoinOutsideTheList_IsRejected() external {
        _stand(true, _list(ETH_ETHPLUS, ETH_WETH), false);
        vm.expectRevert(bytes("E_43"));
        _activate(SLOT, abi.encode(ETHPLUS_WETH_POOL));
    }

    /// @notice The base pool's LP (Strategic USD Reserves) is in the basket through a proxy feed, so every coin of the
    ///         metapool is priced and the refusal is the list's, not an unpriced coin's.
    function test_Curve_NgMetapool_IsRejected() external {
        _stand(true, _list(ETH_USD1, ETH_USDC, ETH_USDT, ETH_USD_RESERVES_LP), false);
        vm.expectRevert(bytes("E_43"));
        _activate(SLOT, abi.encode(USD1_META_POOL));
    }

    /// @notice Single-coin and imbalanced exits and swaps are refused by the selector list, as curveLibrary documents.
    function test_Curve_SingleCoinImbalancedExitAndSwap_AreRefused() external {
        address[] memory coins = _list(ETH_PYUSD, ETH_USDC);
        _stand(true, coins, false);
        _give(ETH_PYUSD, 2000e6);
        _give(ETH_USDC, 2000e6);
        Pool memory p = _pool(PAYPOOL, PAYPOOL, coins, true);
        _activate(SLOT, abi.encode(p.pool));
        _run(_addAction(SLOT, p, _arr(1000e6, 1000e6)));
        uint256 lp = _lpOf(p);

        vm.expectRevert(bytes("E_41"));
        _run(_plain(SLOT, abi.encodeWithSignature("remove_liquidity_one_coin(uint256,int128,uint256)", lp / 2, 0, 0)));
        vm.expectRevert(bytes("E_41"));
        bytes memory imbalance =
            abi.encodeWithSignature("remove_liquidity_imbalance(uint256[],uint256)", _arr(100e6, 0), lp);
        _run(_plain(SLOT, imbalance));
        vm.expectRevert(bytes("E_41"));
        _run(_plain(SLOT, abi.encodeWithSignature("exchange(int128,int128,uint256,uint256)", 0, 1, 100e6, 0)));
        assertEq(_lpOf(p), lp, "LP moved");
    }

    function test_Curve_NgPlainArbitrum_Lifecycle() external {
        address[] memory coins = _list(ARB_USDC, ARB_USDT);
        _stand(false, coins, false);
        _give(ARB_USDC, 3000e6);
        _give(ARB_USDT, 3000e6);
        Pool memory p = _pool(ARB_USDC_USDT_POOL, ARB_USDC_USDT_POOL, coins, true);
        _activate(SLOT, abi.encode(p.pool));
        _assertNav("after activation", 0);

        _run(_addAction(SLOT, p, _arr(1000e6, 1000e6)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP after the entry");
        _assertNav("after the entry", _exitUsd(p));

        _run(_addAction(SLOT, p, _arr(700e6, 0)));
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

    function test_Curve_NgOracleCoinArbitrum_IsRejected() external {
        _stand(false, _list(ARB_UNIETH, ARB_WETH), false);
        vm.expectRevert(bytes("E_43"));
        _activate(SLOT, abi.encode(ARB_UNIETH_WETH_POOL));
    }
}
