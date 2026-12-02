// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IRewardContract} from "../../../src/interfaces/convex/IRewardContract.sol";
import {IRewardContractL1} from "../../../src/interfaces/convex/IRewardContractL1.sol";
import {CurveForkBase} from "./CurveForkBase.sol";

interface ICvx {
    function totalSupply() external view returns (uint256);
    function reductionPerCliff() external view returns (uint256);
    function totalCliffs() external view returns (uint256);
    function maxSupply() external view returns (uint256);
}

interface IStashWrapper {
    function token() external view returns (address);
}

/// @notice Convex through ConvexDepositLibrary and ConvexRewardsLibrary: the Ethereum booster with BaseRewardPool and
///         the sidechain booster with ConvexRewardPool on Arbitrum, on stableswap, StableSwap-NG and tricrypto-NG LP of
///         pools in the owner's allow list (curve-whitelist-final-2026-11-06.md).
///         A lifecycle enters Curve, deposits half the LP and then the rest, unstakes a third and then everything,
///         exits Curve and removes the slots; after every step NAV is checked against unstaking plus the Curve exit.
contract ConvexFork is CurveForkBase {
    // Booster: convex-eth platform and sidechain-platform contracts.json (one address on Ethereum and Arbitrum, the
    // convexBooster of ProtocolAddressesConfig); pids, LP tokens and reward pools: Booster.poolInfo at pinned blocks
    address internal constant BOOSTER = 0xF403C135812408BFbE8713b5A23a04b3D48AAE31;

    address internal constant THREE_POOL = 0xbEbc44782C7dB0a1A60Cb6fe97d0b483032FF1C7;
    uint256 internal constant THREE_POOL_PID = 9;
    address internal constant THREE_POOL_REWARDS = 0x689440f2Ff927E1f24c72F1087E1FAF471eCe1c8;
    // sUSDe/crvUSD StableSwap NG (sUSDe an ERC-4626 coin), item 26 of the Ethereum list in
    // curve-whitelist-final-2026-11-06.md; it replaces DOLA/sUSDe (pid 398), which is not listed
    address internal constant CRVUSD_SUSDE_POOL = 0x57064F49Ad7123C92560882a45518374ad982e85;
    uint256 internal constant CRVUSD_SUSDE_PID = 362;
    address internal constant CRVUSD_SUSDE_REWARDS = 0x0Fce355888851408F30A6ccC3C77f6D9EEe75834;
    address internal constant TRICRYPTO_USDT_NG = 0xf5f5B97624542D72A9E06f04804Bf81baA15e2B4;
    uint256 internal constant TRICRYPTO_USDT_PID = 188;
    address internal constant TRICRYPTO_USDT_REWARDS = 0xb05262D4aaAA38D0Af4AaB244D446ebDb5afd4A7;
    // PayPool PYUSD/USDC pid 270: its only extra reward with a running stream at the pinned block is stash-wrapped
    // PYUSD, extraRewards(1) of the pool's BaseRewardPool (scan of extraRewards of all active pids above $100k)
    address internal constant PAYPOOL = 0x383E6b4437b59fff47B619CBA855CA29342A8559;
    uint256 internal constant PAYPOOL_PID = 270;
    address internal constant PAYPOOL_REWARDS = 0xc583e81bB36A1F620A804D8AF642B63b0ceEb5c0;
    address internal constant PAYPOOL_PYUSD_EXTRA = 0x22A0a706Aa423E2257e4217be2268e0374b9229f;

    address internal constant ARB_TWO_POOL = 0x7f90122BF0700F9E7e1F688fe926940E8839F353;
    uint256 internal constant ARB_TWO_POOL_PID = 7;
    address internal constant ARB_TWO_POOL_REWARDS = 0x971E732B5c91A59AEa8aa5B0c763E6d648362CF8;
    address internal constant ARB_CRVUSD_USDC_POOL = 0xec090cf6DD891D2d014beA6edAda6e05E025D93d;
    uint256 internal constant ARB_CRVUSD_USDC_PID = 16;
    address internal constant ARB_CRVUSD_USDC_REWARDS = 0xBFEE9F3E015adC754066424AEd535313dc764116;
    address internal constant ARB_TRICRYPTO_CRVUSD_NG = 0x82670f35306253222F8a165869B28c64739ac62e;
    uint256 internal constant ARB_TRICRYPTO_PID = 20;
    address internal constant ARB_TRICRYPTO_REWARDS = 0x5d11C85949C43119B677758D015ace29A3eB9db0;

    uint8 internal constant CURVE_SLOT = 1;
    uint8 internal constant DEPOSIT_SLOT = 33;
    uint8 internal constant REWARDS_SLOT = 65;

    // --- Ethereum ---

    function test_Convex_L1_OldStableswap_Lifecycle() external {
        _stand(true, _list(ETH_DAI, ETH_USDC, ETH_USDT, ETH_CRV, ETH_CVX), false);
        _give(ETH_DAI, 2000e18);
        _give(ETH_USDC, 2000e6);
        _give(ETH_USDT, 2000e6);
        Pool memory p = _pool(THREE_POOL, ETH_3CRV, _list(ETH_DAI, ETH_USDC, ETH_USDT), false);
        _activate(CURVE_SLOT, abi.encode(p.pool));
        _run(_addAction(CURVE_SLOT, p, _arr(1500e18, 1500e6, 1500e6)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP");
        _activate(DEPOSIT_SLOT, abi.encode(THREE_POOL_PID));

        _run(_deposit(p, THREE_POOL_PID, lp / 2));
        assertEq(_staked(THREE_POOL_REWARDS), lp / 2, "stake is not 1:1 to LP");
        _assertNav("after the first deposit", _stakedExitUsd(p, THREE_POOL_REWARDS));

        _run(_deposit(p, THREE_POOL_PID, _lpOf(p)));
        assertEq(_lpOf(p), 0, "free LP left after depositing the rest");
        assertEq(IERC20Extended(p.lp).allowance(address(protector), BOOSTER), 0, "allowance left to the booster");
        _assertNav("after the top-up deposit", _stakedExitUsd(p, THREE_POOL_REWARDS));

        uint256 staked = _staked(THREE_POOL_REWARDS);
        _run(_withdraw(staked / 3));
        assertEq(_lpOf(p), staked / 3, "partial unstake returned another LP amount");
        _assertNav("after the partial unstake", _stakedExitUsd(p, THREE_POOL_REWARDS));

        _run(_withdrawAll());
        assertEq(_staked(THREE_POOL_REWARDS), 0, "stake left");
        _assertNav("after the full unstake", _stakedExitUsd(p, THREE_POOL_REWARDS));

        _run(_removeAction(CURVE_SLOT, p, _lpOf(p)));
        _assertNav("after the Curve exit", 0);
        _activate(DEPOSIT_SLOT, new bytes(0));
        _activate(CURVE_SLOT, new bytes(0));
        assertEq(uint256(_flags()) & ((1 << CURVE_SLOT) | (1 << DEPOSIT_SLOT)), 0, "slots still active");
    }

    /// @notice DECISIONS 107: the master slot of a wrapper is not changed. With all LP in Convex the Curve slot can be
    ///         closed, and an unstake is then refused with E_56, because the LP it pays is counted only by an open
    ///         Curve slot (accepted-findings.md, "Some positions can be entered but left only through an emergency
    ///         action"); opening the Curve slot of the same listed pool again lets the unstake through.
    function test_Convex_L1_UnstakeNeedsTheCurveSlotOpenedAgain() external {
        _stand(true, _list(ETH_DAI, ETH_USDC, ETH_USDT, ETH_CRV, ETH_CVX), false);
        _give(ETH_DAI, 1000e18);
        _give(ETH_USDC, 1000e6);
        _give(ETH_USDT, 1000e6);
        Pool memory p = _pool(THREE_POOL, ETH_3CRV, _list(ETH_DAI, ETH_USDC, ETH_USDT), false);
        _activate(CURVE_SLOT, abi.encode(p.pool));
        _run(_addAction(CURVE_SLOT, p, _arr(1000e18, 1000e6, 1000e6)));
        _activate(DEPOSIT_SLOT, abi.encode(THREE_POOL_PID));
        _run(_deposit(p, THREE_POOL_PID, _lpOf(p)));
        _activate(CURVE_SLOT, new bytes(0));
        assertEq(uint256(_flags()) & (1 << CURVE_SLOT), 0, "Curve slot still active");
        uint256 staked = _staked(THREE_POOL_REWARDS);

        vm.expectRevert(bytes("E_56"));
        _run(_withdraw(staked / 2));

        _activate(CURVE_SLOT, abi.encode(p.pool));
        _run(_withdraw(staked / 2));
        assertEq(_lpOf(p), staked / 2, "unstake returned another LP amount");
        _assertNav("after the unstake with the Curve slot open", _stakedExitUsd(p, THREE_POOL_REWARDS));
    }

    function test_Convex_L1_StableswapNg_Lifecycle() external {
        _stand(true, _list(ETH_CRVUSD, ETH_SUSDE, ETH_CRV, ETH_CVX), false);
        _give(ETH_CRVUSD, 3000e18);
        _give(ETH_SUSDE, 3000e18);
        Pool memory p = _pool(CRVUSD_SUSDE_POOL, CRVUSD_SUSDE_POOL, _list(ETH_CRVUSD, ETH_SUSDE), true);
        _activate(CURVE_SLOT, abi.encode(p.pool));
        _run(_addAction(CURVE_SLOT, p, _arr(2000e18, 1500e18)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP");
        _activate(DEPOSIT_SLOT, abi.encode(CRVUSD_SUSDE_PID));

        _run(_deposit(p, CRVUSD_SUSDE_PID, lp / 2));
        assertEq(_staked(CRVUSD_SUSDE_REWARDS), lp / 2, "stake is not 1:1 to LP");
        _assertNav("after the first deposit", _stakedExitUsd(p, CRVUSD_SUSDE_REWARDS));

        _run(_deposit(p, CRVUSD_SUSDE_PID, _lpOf(p)));
        assertEq(_lpOf(p), 0, "free LP left after depositing the rest");
        assertEq(IERC20Extended(p.lp).allowance(address(protector), BOOSTER), 0, "allowance left to the booster");
        _assertNav("after the top-up deposit", _stakedExitUsd(p, CRVUSD_SUSDE_REWARDS));

        uint256 staked = _staked(CRVUSD_SUSDE_REWARDS);
        _run(_withdraw(staked / 3));
        assertEq(_lpOf(p), staked / 3, "partial unstake returned another LP amount");
        _assertNav("after the partial unstake", _stakedExitUsd(p, CRVUSD_SUSDE_REWARDS));

        _run(_withdrawAll());
        assertEq(_staked(CRVUSD_SUSDE_REWARDS), 0, "stake left");
        _assertNav("after the full unstake", _stakedExitUsd(p, CRVUSD_SUSDE_REWARDS));

        _run(_removeAction(CURVE_SLOT, p, _lpOf(p)));
        _assertNav("after the Curve exit", 0);
        _activate(DEPOSIT_SLOT, new bytes(0));
        _activate(CURVE_SLOT, new bytes(0));
        assertEq(uint256(_flags()) & ((1 << CURVE_SLOT) | (1 << DEPOSIT_SLOT)), 0, "slots still active");
    }

    function test_Convex_L1_TricryptoNg_Lifecycle() external {
        _stand(true, _list(ETH_USDT, ETH_WBTC, ETH_WETH, ETH_CRV, ETH_CVX), false);
        _give(ETH_USDT, 3000e6);
        _give(ETH_WBTC, 0.04e8);
        _give(ETH_WETH, 1.5e18);
        Pool memory p = _pool(TRICRYPTO_USDT_NG, TRICRYPTO_USDT_NG, _list(ETH_USDT, ETH_WBTC, ETH_WETH), false);
        _activate(CURVE_SLOT, abi.encode(p.pool));
        _run(_addAction(CURVE_SLOT, p, _arr(1500e6, 0.02e8, 0.6e18)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP");
        _activate(DEPOSIT_SLOT, abi.encode(TRICRYPTO_USDT_PID));

        _run(_deposit(p, TRICRYPTO_USDT_PID, lp / 2));
        assertEq(_staked(TRICRYPTO_USDT_REWARDS), lp / 2, "stake is not 1:1 to LP");
        _assertNav("after the first deposit", _stakedExitUsd(p, TRICRYPTO_USDT_REWARDS));

        _run(_deposit(p, TRICRYPTO_USDT_PID, _lpOf(p)));
        assertEq(_lpOf(p), 0, "free LP left after depositing the rest");
        assertEq(IERC20Extended(p.lp).allowance(address(protector), BOOSTER), 0, "allowance left to the booster");
        _assertNav("after the top-up deposit", _stakedExitUsd(p, TRICRYPTO_USDT_REWARDS));

        uint256 staked = _staked(TRICRYPTO_USDT_REWARDS);
        _run(_withdraw(staked / 3));
        assertEq(_lpOf(p), staked / 3, "partial unstake returned another LP amount");
        _assertNav("after the partial unstake", _stakedExitUsd(p, TRICRYPTO_USDT_REWARDS));

        _run(_withdrawAll());
        assertEq(_staked(TRICRYPTO_USDT_REWARDS), 0, "stake left");
        _assertNav("after the full unstake", _stakedExitUsd(p, TRICRYPTO_USDT_REWARDS));

        _run(_removeAction(CURVE_SLOT, p, _lpOf(p)));
        _assertNav("after the Curve exit", 0);
        _activate(DEPOSIT_SLOT, new bytes(0));
        _activate(CURVE_SLOT, new bytes(0));
        assertEq(uint256(_flags()) & ((1 << CURVE_SLOT) | (1 << DEPOSIT_SLOT)), 0, "slots still active");
    }

    /// @notice CRV the reward pool reports as earned is what getReward pays, and the CVX minted with it follows the
    ///         token's cliff formula.
    function test_Convex_L1_ClaimPaysReportedCrv() external {
        _stand(true, _list(ETH_CRVUSD, ETH_SUSDE, ETH_CRV, ETH_CVX), false);
        _give(ETH_CRVUSD, 20_000e18);
        _give(ETH_SUSDE, 15_000e18);
        Pool memory p = _pool(CRVUSD_SUSDE_POOL, CRVUSD_SUSDE_POOL, _list(ETH_CRVUSD, ETH_SUSDE), true);
        _activate(CURVE_SLOT, abi.encode(p.pool));
        _run(_addAction(CURVE_SLOT, p, _arr(20_000e18, 15_000e18)));
        _activate(DEPOSIT_SLOT, abi.encode(CRVUSD_SUSDE_PID));
        _run(_deposit(p, CRVUSD_SUSDE_PID, _lpOf(p)));
        _activate(REWARDS_SLOT, abi.encode(CRVUSD_SUSDE_REWARDS));
        vm.warp(block.timestamp + 4 days);
        vm.roll(block.number + 1);

        uint256 reportedCrv = _reported(ETH_CRV);
        assertEq(
            reportedCrv, IRewardContractL1(CRVUSD_SUSDE_REWARDS).earned(address(protector)), "report is not earned()"
        );
        assertGt(reportedCrv, 0, "nothing earned");
        uint256 expectedCvx = _cvxFor(reportedCrv);
        uint256 crvBefore = IERC20Extended(ETH_CRV).balanceOf(address(protector));
        uint256 cvxBefore = IERC20Extended(ETH_CVX).balanceOf(address(protector));
        _run(_plain(REWARDS_SLOT, abi.encodeCall(IRewardContractL1.getReward, (address(protector), true))));

        assertEq(IERC20Extended(ETH_CRV).balanceOf(address(protector)) - crvBefore, reportedCrv, "CRV paid differs");
        assertEq(IERC20Extended(ETH_CVX).balanceOf(address(protector)) - cvxBefore, expectedCvx, "CVX minted differs");
        assertEq(_reported(ETH_CRV), 0, "CRV still reported after the claim");
    }

    /// @notice CVX is a basket token here, so the CVX that the claim mints must already be in NAV before the claim
    ///         (owner rule: an accounted reward token is in NAV). NAV-OUT-7.
    function test_Convex_L1_PendingCvxIsInNavBeforeClaim() external {
        _stand(true, _list(ETH_CRVUSD, ETH_SUSDE, ETH_CRV, ETH_CVX), false);
        _give(ETH_CRVUSD, 20_000e18);
        _give(ETH_SUSDE, 15_000e18);
        Pool memory p = _pool(CRVUSD_SUSDE_POOL, CRVUSD_SUSDE_POOL, _list(ETH_CRVUSD, ETH_SUSDE), true);
        _activate(CURVE_SLOT, abi.encode(p.pool));
        _run(_addAction(CURVE_SLOT, p, _arr(20_000e18, 15_000e18)));
        _activate(DEPOSIT_SLOT, abi.encode(CRVUSD_SUSDE_PID));
        _run(_deposit(p, CRVUSD_SUSDE_PID, _lpOf(p)));
        _activate(REWARDS_SLOT, abi.encode(CRVUSD_SUSDE_REWARDS));
        vm.warp(block.timestamp + 4 days);
        vm.roll(block.number + 1);

        uint256 navBefore = _navUsd();
        // claimExtras = false: only CRV, already reported, and the CVX minted with it arrive
        _run(_plain(REWARDS_SLOT, abi.encodeCall(IRewardContractL1.getReward, (address(protector), false))));
        assertApproxEqRel(_navUsd(), navBefore, ROUNDING_LIMIT, "claim moved NAV: pending CVX was not in NAV");
    }

    /// @notice PYUSD is paid as an extra reward through a stash token wrapper; with PYUSD in the basket the pending
    ///         PYUSD must be reported before the claim. NAV-OUT-7.
    function test_Convex_L1_PendingStashExtraIsReported() external {
        _stand(true, _list(ETH_PYUSD, ETH_USDC, ETH_CRV, ETH_CVX), false);
        _give(ETH_PYUSD, 30_000e6);
        _give(ETH_USDC, 30_000e6);
        Pool memory p = _pool(PAYPOOL, PAYPOOL, _list(ETH_PYUSD, ETH_USDC), true);
        _activate(CURVE_SLOT, abi.encode(p.pool));
        _run(_addAction(CURVE_SLOT, p, _arr(30_000e6, 30_000e6)));
        _activate(DEPOSIT_SLOT, abi.encode(PAYPOOL_PID));
        _run(_deposit(p, PAYPOOL_PID, _lpOf(p)));
        _activate(REWARDS_SLOT, abi.encode(PAYPOOL_REWARDS));
        vm.warp(block.timestamp + 1 days);
        vm.roll(block.number + 1);

        assertEq(IStashWrapper(IRewardContractL1(PAYPOOL_PYUSD_EXTRA).rewardToken()).token(), ETH_PYUSD, "not PYUSD");
        uint256 pending = IRewardContractL1(PAYPOOL_PYUSD_EXTRA).earned(address(protector));
        assertGt(pending, 0, "no PYUSD earned");
        uint256 before = IERC20Extended(ETH_PYUSD).balanceOf(address(protector));
        uint256 reported = _reported(ETH_PYUSD);
        _run(_plain(REWARDS_SLOT, abi.encodeCall(IRewardContractL1.getReward, (address(protector), true))));
        assertEq(IERC20Extended(ETH_PYUSD).balanceOf(address(protector)) - before, pending, "PYUSD paid differs");
        assertEq(reported, pending, "pending stash-wrapped PYUSD is not reported");
    }

    // --- Arbitrum ---

    function test_Convex_L2_OldStableswap_Lifecycle() external {
        _stand(false, _list(ARB_USDC_E, ARB_USDT, ARB_CRV, ARB_CVX), false);
        _give(ARB_USDC_E, 3000e6);
        _give(ARB_USDT, 3000e6);
        Pool memory p = _pool(ARB_TWO_POOL, ARB_TWO_POOL, _list(ARB_USDC_E, ARB_USDT), false);
        _activate(CURVE_SLOT, abi.encode(p.pool));
        _run(_addAction(CURVE_SLOT, p, _arr(2000e6, 2000e6)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP");
        _activate(DEPOSIT_SLOT, abi.encode(ARB_TWO_POOL_PID));

        _run(_deposit(p, ARB_TWO_POOL_PID, lp / 2));
        assertEq(_staked(ARB_TWO_POOL_REWARDS), lp / 2, "stake is not 1:1 to LP");
        _assertNav("after the first deposit", _stakedExitUsd(p, ARB_TWO_POOL_REWARDS));

        _run(_deposit(p, ARB_TWO_POOL_PID, _lpOf(p)));
        assertEq(_lpOf(p), 0, "free LP left after depositing the rest");
        assertEq(IERC20Extended(p.lp).allowance(address(protector), BOOSTER), 0, "allowance left to the booster");
        _assertNav("after the top-up deposit", _stakedExitUsd(p, ARB_TWO_POOL_REWARDS));

        uint256 staked = _staked(ARB_TWO_POOL_REWARDS);
        _run(_withdraw(staked / 3));
        assertEq(_lpOf(p), staked / 3, "partial unstake returned another LP amount");
        _assertNav("after the partial unstake", _stakedExitUsd(p, ARB_TWO_POOL_REWARDS));

        _run(_withdrawAll());
        assertEq(_staked(ARB_TWO_POOL_REWARDS), 0, "stake left");
        _assertNav("after the full unstake", _stakedExitUsd(p, ARB_TWO_POOL_REWARDS));

        _run(_removeAction(CURVE_SLOT, p, _lpOf(p)));
        _assertNav("after the Curve exit", 0);
        _activate(DEPOSIT_SLOT, new bytes(0));
        _activate(CURVE_SLOT, new bytes(0));
        assertEq(uint256(_flags()) & ((1 << CURVE_SLOT) | (1 << DEPOSIT_SLOT)), 0, "slots still active");
    }

    function test_Convex_L2_StableswapNg_Lifecycle() external {
        _stand(false, _list(ARB_CRVUSD, ARB_USDC, ARB_CRV, ARB_CVX), false);
        _give(ARB_CRVUSD, 3000e18);
        _give(ARB_USDC, 3000e6);
        Pool memory p = _pool(ARB_CRVUSD_USDC_POOL, ARB_CRVUSD_USDC_POOL, _list(ARB_CRVUSD, ARB_USDC), true);
        _activate(CURVE_SLOT, abi.encode(p.pool));
        _run(_addAction(CURVE_SLOT, p, _arr(2000e18, 2000e6)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP");
        _activate(DEPOSIT_SLOT, abi.encode(ARB_CRVUSD_USDC_PID));

        _run(_deposit(p, ARB_CRVUSD_USDC_PID, lp / 2));
        assertEq(_staked(ARB_CRVUSD_USDC_REWARDS), lp / 2, "stake is not 1:1 to LP");
        _assertNav("after the first deposit", _stakedExitUsd(p, ARB_CRVUSD_USDC_REWARDS));

        _run(_deposit(p, ARB_CRVUSD_USDC_PID, _lpOf(p)));
        assertEq(_lpOf(p), 0, "free LP left after depositing the rest");
        assertEq(IERC20Extended(p.lp).allowance(address(protector), BOOSTER), 0, "allowance left to the booster");
        _assertNav("after the top-up deposit", _stakedExitUsd(p, ARB_CRVUSD_USDC_REWARDS));

        uint256 staked = _staked(ARB_CRVUSD_USDC_REWARDS);
        _run(_withdraw(staked / 3));
        assertEq(_lpOf(p), staked / 3, "partial unstake returned another LP amount");
        _assertNav("after the partial unstake", _stakedExitUsd(p, ARB_CRVUSD_USDC_REWARDS));

        _run(_withdrawAll());
        assertEq(_staked(ARB_CRVUSD_USDC_REWARDS), 0, "stake left");
        _assertNav("after the full unstake", _stakedExitUsd(p, ARB_CRVUSD_USDC_REWARDS));

        _run(_removeAction(CURVE_SLOT, p, _lpOf(p)));
        _assertNav("after the Curve exit", 0);
        _activate(DEPOSIT_SLOT, new bytes(0));
        _activate(CURVE_SLOT, new bytes(0));
        assertEq(uint256(_flags()) & ((1 << CURVE_SLOT) | (1 << DEPOSIT_SLOT)), 0, "slots still active");
    }

    /// @notice Checks NAV throughout the Arbitrum Tricrypto NG stake and unstake lifecycle.
    /// @dev ProdReader2 values the combined free and Convex-staked LP for the pool, including when only half is staked.
    function test_Convex_L2_TricryptoNg_Lifecycle() external {
        _stand(false, _list(ARB_CRVUSD, ARB_WBTC, ARB_WETH, ARB_CRV, ARB_CVX), false);
        _give(ARB_CRVUSD, 3000e18);
        _give(ARB_WBTC, 0.04e8);
        _give(ARB_WETH, 1.5e18);
        Pool memory p =
            _pool(ARB_TRICRYPTO_CRVUSD_NG, ARB_TRICRYPTO_CRVUSD_NG, _list(ARB_CRVUSD, ARB_WBTC, ARB_WETH), false);
        _activate(CURVE_SLOT, abi.encode(p.pool));
        _run(_addAction(CURVE_SLOT, p, _arr(1500e18, 0.02e8, 0.6e18)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP");
        _activate(DEPOSIT_SLOT, abi.encode(ARB_TRICRYPTO_PID));

        _run(_deposit(p, ARB_TRICRYPTO_PID, lp / 2));
        assertEq(_staked(ARB_TRICRYPTO_REWARDS), lp / 2, "stake is not 1:1 to LP");
        _assertNav("after the first deposit", _stakedExitUsd(p, ARB_TRICRYPTO_REWARDS));

        _run(_deposit(p, ARB_TRICRYPTO_PID, _lpOf(p)));
        assertEq(_lpOf(p), 0, "free LP left after depositing the rest");
        assertEq(IERC20Extended(p.lp).allowance(address(protector), BOOSTER), 0, "allowance left to the booster");
        _assertNav("after the top-up deposit", _stakedExitUsd(p, ARB_TRICRYPTO_REWARDS));

        uint256 staked = _staked(ARB_TRICRYPTO_REWARDS);
        _run(_withdraw(staked / 3));
        assertEq(_lpOf(p), staked / 3, "partial unstake returned another LP amount");
        _assertNav("after the partial unstake", _stakedExitUsd(p, ARB_TRICRYPTO_REWARDS));

        _run(_withdrawAll());
        assertEq(_staked(ARB_TRICRYPTO_REWARDS), 0, "stake left");
        _assertNav("after the full unstake", _stakedExitUsd(p, ARB_TRICRYPTO_REWARDS));

        _run(_removeAction(CURVE_SLOT, p, _lpOf(p)));
        _assertNav("after the Curve exit", 0);
        _activate(DEPOSIT_SLOT, new bytes(0));
        _activate(CURVE_SLOT, new bytes(0));
        assertEq(uint256(_flags()) & ((1 << CURVE_SLOT) | (1 << DEPOSIT_SLOT)), 0, "slots still active");
    }

    /// @notice Every reward token of the sidechain pool, all of them basket tokens here, is paid exactly as reported.
    function test_Convex_L2_ClaimPaysReportedRewards() external {
        _stand(false, _list(ARB_CRVUSD, ARB_USDC, ARB_CRV, ARB_CVX, ARB_ARB), false);
        _give(ARB_CRVUSD, 5000e18);
        _give(ARB_USDC, 5000e6);
        Pool memory p = _pool(ARB_CRVUSD_USDC_POOL, ARB_CRVUSD_USDC_POOL, _list(ARB_CRVUSD, ARB_USDC), true);
        _activate(CURVE_SLOT, abi.encode(p.pool));
        _run(_addAction(CURVE_SLOT, p, _arr(4000e18, 4000e6)));
        _activate(DEPOSIT_SLOT, abi.encode(ARB_CRVUSD_USDC_PID));
        _run(_deposit(p, ARB_CRVUSD_USDC_PID, _lpOf(p)));
        _activate(REWARDS_SLOT, abi.encode(ARB_CRVUSD_USDC_REWARDS));
        vm.warp(block.timestamp + 3 days);
        vm.roll(block.number + 1);

        address[4] memory rewardTokens = [ARB_CRV, ARB_CVX, ARB_CRVUSD, ARB_ARB];
        uint256[4] memory reported;
        uint256[4] memory before;
        for (uint256 i; i < 4; i++) {
            reported[i] = _reported(rewardTokens[i]);
            before[i] = IERC20Extended(rewardTokens[i]).balanceOf(address(protector));
        }
        assertGt(reported[0], 0, "no CRV reported");
        _run(_plain(REWARDS_SLOT, abi.encodeCall(IRewardContract.getReward, (address(protector)))));
        for (uint256 i; i < 4; i++) {
            assertEq(
                IERC20Extended(rewardTokens[i]).balanceOf(address(protector)) - before[i], reported[i], "paid differs"
            );
        }
    }

    // --- Convex calls and the independent value of a stake ---

    function _deposit(Pool memory p, uint256 pid, uint256 amount) internal view returns (ProtocolAction memory) {
        address[] memory tokens = new address[](1);
        tokens[0] = p.lp;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = amount;
        bytes memory data = isEthereum
            ? abi.encodeWithSignature("deposit(uint256,uint256,bool)", pid, amount, true)
            : abi.encodeWithSignature("deposit(uint256,uint256)", pid, amount);
        return _action(DEPOSIT_SLOT, data, tokens, amounts, 0);
    }

    function _withdraw(uint256 amount) internal view returns (ProtocolAction memory) {
        return _plain(DEPOSIT_SLOT, _unstakeData(amount));
    }

    function _withdrawAll() internal view returns (ProtocolAction memory) {
        return _plain(
            DEPOSIT_SLOT,
            isEthereum
                ? abi.encodeWithSignature("withdrawAllAndUnwrap(bool)", false)
                : abi.encodeWithSignature("withdrawAll(bool)", false)
        );
    }

    /// @notice Unstake of `amount` without a claim: withdrawAndUnwrap on L1 BaseRewardPool, withdraw on the L2 pool.
    function _unstakeData(uint256 amount) internal view returns (bytes memory) {
        return isEthereum
            ? abi.encodeWithSignature("withdrawAndUnwrap(uint256,bool)", amount, false)
            : abi.encodeWithSignature("withdraw(uint256,bool)", amount, false);
    }

    function _staked(address rewards) internal view returns (uint256) {
        return IERC20Extended(rewards).balanceOf(address(protector));
    }

    /// @notice What unstaking everything without a claim and exiting all free LP of the pool pays the Protector, on a
    ///         snapshot that is reverted afterwards.
    function _stakedExitUsd(Pool memory p, address rewards) internal returns (uint256 paid) {
        uint256 snap = vm.snapshotState();
        uint256 before = _heldUsd();
        if (_staked(rewards) != 0) _callAsProtector(rewards, _unstakeData(_staked(rewards)));
        if (_lpOf(p) != 0) _callAsProtector(p.pool, _removeData(p, _lpOf(p)));
        paid = _heldUsd() - before;
        vm.revertToState(snap);
    }

    /// @notice Amount of `token` the reader reports for the rewards slot alone.
    function _reported(address token) internal view returns (uint256 amount) {
        (IERC20Extended[] memory tokens, uint256[] memory amounts,) =
            reader2.getTokenBalances(protector, bytes32(uint256(1) << REWARDS_SLOT));
        for (uint256 i; i < tokens.length; i++) {
            if (address(tokens[i]) == token) amount += amounts[i];
        }
    }

    /// @notice CVX the token mints for `crv` at the current supply (Cvx.mint: cliff reduction, max supply cap).
    function _cvxFor(uint256 crv) internal view returns (uint256 amount) {
        ICvx cvx = ICvx(ETH_CVX);
        uint256 supply = cvx.totalSupply();
        uint256 cliff = supply / cvx.reductionPerCliff();
        uint256 total = cvx.totalCliffs();
        if (cliff >= total) return 0;
        amount = crv * (total - cliff) / total;
        uint256 left = cvx.maxSupply() - supply;
        if (amount > left) amount = left;
    }
}
