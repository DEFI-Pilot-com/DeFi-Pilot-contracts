// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {CurveLpValuation} from "./CurveLpValuation.sol";
import {BalanceReport, newReport} from "./BalanceAccumulator.sol";
import {ProtectorV2} from "../../ProtectorV2.sol";
import {ICurveMetaRegistry} from "../../interfaces/curve/ICurveMetaRegistry.sol";
import {IERC20Extended} from "../../interfaces/IERC20Extended.sol";
import {IRewardContract} from "../../interfaces/convex/IRewardContract.sol";
import {IStaker} from "../../interfaces/convex/IStaker.sol";
import {IRewardHook} from "../../interfaces/convex/IRewardHook.sol";
import {IExtraRewardPool} from "../../interfaces/convex/IExtraRewardPool.sol";
import {ICurveChildGauge} from "../../interfaces/curve/ICurveChildGauge.sol";
import {ICurveChildGaugeFactory} from "../../interfaces/curve/ICurveChildGaugeFactory.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

/// @notice Composition of a Curve LP amount, computed by the READER's formula.
/// @dev The viewer needs this formula for its cross-check but must not import
///      the Protector, so the formula lives here, next to the reader, and the
///      viewer's bridge only forwards to it. Not a copy: it calls the very
///      `CurveLpValuation.addLpBalances` that CurveLibrary, ConvexDepositLibrary
///      and StakeDAOVaultLibrary call — two implementations of one valuation is
///      how the August divergence came about.
///
///      v2 follows the library's move to address-keyed reports (2026-09-08):
///      the library writes a `BalanceReport` by token address instead of a
///      basket-indexed array. This helper keeps the answer the bridge already
///      expects — one amount per basket index — and folds the report into it.
///      A coin that is an aux registry token has no basket index and is left
///      out here, exactly as the current CurveViewModule leaves it out of its
///      own listing; that is a known gap of the viewer's Curve support, not of
///      the valuation.
contract CurveFoldHelper {
    function fold(
        address protector,
        address registry,
        address pool,
        address lpToken,
        uint256 lpAmount
    ) external view returns (uint256[] memory balances) {
        ProtectorV2 target = ProtectorV2(payable(protector));
        uint8 count = target.TOKEN_COUNT();
        balances = new uint256[](count);
        if (lpAmount == 0 || pool == address(0) || lpToken == address(0))
            return balances;

        // Eight is the largest number of coins a Curve pool has, and the same
        // capacity CurveLibrary allocates for this call.
        BalanceReport memory report = newReport(8);
        CurveLpValuation.addLpBalances(
            report,
            target,
            ICurveMetaRegistry(registry),
            pool,
            lpToken,
            lpAmount
        );

        for (uint256 i; i < report.count; i++) {
            if (report.is_debt[i]) continue;
            for (uint8 j; j < count; j++) {
                if (target.getToken(j).token != report.tokens[i]) continue;
                balances[j] += report.amounts[i];
                break;
            }
        }
    }

    // ------------------------------------------------------------------
    //  Convex sidechain rewards: what the pool's next checkpoint pulls in
    // ------------------------------------------------------------------

    uint256 private constant WEEK = 7 days;

    struct PendingClaims {
        bool active;
        address gauge;
        address staker;
        uint256 crv;
        address[] hookTokens;
        uint256[] hookAmounts;
    }

    /// @notice Per reward index of a Convex sidechain reward pool, the amount
    ///         its next checkpoint adds to the pool's balance.
    /// @dev ConvexRewardsLibrary (2026-10-23, commits 2007dd4 and 9e5f2fe) adds
    ///      exactly this to the live integral: CRV the gauge factory would mint
    ///      (index 0), the gauge's own claimable rewards, and the reward hook's
    ///      entries. Its `_pendingClaims`, `_crvToMint` and `_incoming`, step for
    ///      step, so the viewer reconciles with that reader wei for wei; the
    ///      library functions are private, hence the copy. Zeros for a
    ///      shut-down pool.
    function convexIncoming(
        address rewardPool,
        address booster
    ) external view returns (uint256[] memory incoming) {
        uint256 count = IRewardContract(rewardPool).rewardLength();
        incoming = new uint256[](count);
        PendingClaims memory claims = _pendingClaims(rewardPool, booster);
        if (!claims.active) return incoming;
        for (uint256 i; i < count; i++) {
            (address token, , ) = IRewardContract(rewardPool).rewards(i);
            if (token == address(0)) continue;
            uint256 amount = i == 0 ? claims.crv : 0;
            amount += ICurveChildGauge(claims.gauge).claimable_reward(claims.staker, token);
            for (uint256 j; j < claims.hookTokens.length; j++) {
                if (claims.hookTokens[j] == token) amount += claims.hookAmounts[j];
            }
            incoming[i] = amount;
        }
    }

    function _pendingClaims(address rewardPool, address booster) private view returns (PendingClaims memory claims) {
        (,,, bool shutdown, address factory) = IStaker(booster).poolInfo(IRewardContract(rewardPool).convexPoolId());
        if (shutdown) return claims;

        claims.active = true;
        claims.gauge = IRewardContract(rewardPool).curveGauge();
        claims.staker = IRewardContract(rewardPool).convexStaker();
        claims.crv = _crvToMint(claims.gauge, claims.staker, factory, IRewardContract(rewardPool).crv());

        address hook = IRewardContract(rewardPool).rewardHook();
        if (hook == address(0)) return claims;
        uint256 hookCount;
        try IRewardHook(hook).poolRewardLength(rewardPool) returns (uint256 n) {
            hookCount = n;
        } catch {
            return claims;
        }
        address[] memory entries = new address[](hookCount);
        for (uint256 j; j < hookCount; j++) {
            entries[j] = IRewardHook(hook).poolRewardList(rewardPool, j);
            if (entries[j].code.length == 0) return claims;
        }

        claims.hookTokens = new address[](hookCount);
        claims.hookAmounts = new uint256[](hookCount);
        for (uint256 j; j < hookCount; j++) {
            bool repeated;
            for (uint256 k; k < j; k++) {
                if (entries[k] == entries[j]) repeated = true;
            }
            if (repeated) continue;
            try IExtraRewardPool(entries[j]).rewardToken() returns (address token) {
                try IExtraRewardPool(entries[j]).earned(rewardPool) returns (uint256 earned) {
                    claims.hookTokens[j] = token;
                    claims.hookAmounts[j] = earned;
                } catch {}
            } catch {}
        }
    }

    function _crvToMint(address gauge, address staker, address factory, address crv) private view returns (uint256) {
        uint256 period = ICurveChildGauge(gauge).period();
        uint256 prevWeekTime = ICurveChildGauge(gauge).period_timestamp(period);
        uint256 integrateInvSupply = ICurveChildGauge(gauge).integrate_inv_supply(period);

        if (block.timestamp > prevWeekTime) {
            uint256 workingSupply = ICurveChildGauge(gauge).working_supply();
            uint256 weekTime = Math.min((prevWeekTime + WEEK) / WEEK * WEEK, block.timestamp);
            for (uint256 i; i < 256; i++) {
                if (workingSupply != 0) {
                    integrateInvSupply += ICurveChildGauge(gauge).inflation_rate(prevWeekTime / WEEK) * 1e18
                        * (weekTime - prevWeekTime) / workingSupply;
                }
                if (weekTime == block.timestamp) break;
                prevWeekTime = weekTime;
                weekTime = Math.min(weekTime + WEEK, block.timestamp);
            }
        }

        uint256 totalMint = ICurveChildGauge(gauge).integrate_fraction(staker) + ICurveChildGauge(gauge).working_balances(
            staker
        ) * (integrateInvSupply - ICurveChildGauge(gauge).integrate_inv_supply_of(staker)) / 1e18;
        uint256 minted = ICurveChildGaugeFactory(factory).minted(staker, gauge);
        if (totalMint <= minted) return 0;
        uint256 toMint = totalMint - minted;
        if (IERC20Extended(crv).balanceOf(factory) + IERC20Extended(crv).balanceOf(gauge) < toMint) return 0;
        return toMint;
    }
}
