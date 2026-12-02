// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtectorV2} from "../ProtectorV2.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {BalanceReport, newReport} from "./libraries/BalanceAccumulator.sol";
import {IRewardContract} from "../interfaces/convex/IRewardContract.sol";
import {IRewardContractL1} from "../interfaces/convex/IRewardContractL1.sol";
import {IStashTokenWrapper} from "../interfaces/convex/IStashTokenWrapper.sol";
import {IStaker} from "../interfaces/convex/IStaker.sol";
import {IRewardHook} from "../interfaces/convex/IRewardHook.sol";
import {IExtraRewardPool} from "../interfaces/convex/IExtraRewardPool.sol";
import {ICurveChildGauge} from "../interfaces/curve/ICurveChildGauge.sol";
import {ICurveChildGaugeFactory} from "../interfaces/curve/ICurveChildGaugeFactory.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

/// @notice Library that classifies claims from Convex reward pools and reports the Protector's pending rewards.
/// @dev reader_data of a slot is abi.encode(address reward_pool). Ethereum and the sidechains run different reward
///      pool contracts, so the selector and the reward math are picked by chain id.
library ConvexRewardsLibrary {
    /// @notice getReward selectors: L1 = Ethereum reward pool, L2 = sidechain reward pool.
    bytes4 internal constant CONVEX_GET_REWARD_L2 = IRewardContract.getReward.selector;   // getReward(address)
    bytes4 internal constant CONVEX_GET_REWARD_L1 = IRewardContractL1.getReward.selector; // getReward(address,bool)

    uint256 internal constant ETHEREUM_CHAIN_ID = 1;
    /// @notice Scale of the sidechain reward pool's reward integrals.
    uint256 internal constant REWARD_INTEGRAL_SCALE = 1e20;
    /// @notice Epoch length of the Curve gauge's inflation schedule.
    uint256 internal constant WEEK = 7 days;

    /// @notice Allows this chain's getReward on the slot's reward pool without calldata verification.
    /// @dev The pool pays the account named in calldata, or the redirect that account set itself, so a claim for
    ///      another account changes nothing for the Protector.
    /// @param protector Protector executing the action.
    /// @param selector First 4 bytes of the action calldata.
    /// @param contract_index Reader slot of the reward pool, in the Convex rewards range.
    /// @return ALLOWED_WITHOUT_BALANCE_DECREASE on Ethereum, ALLOWED_WITH_BALANCE_ROUNDING on sidechains,
    ///         NOT_ALLOWED otherwise.
    /// @return Callee, the slot's reward pool; zero when not allowed.
    /// @return Approval receiver, the slot's reward pool; zero when not allowed.
    function getActionTypeBySelector(ProtectorV2 protector, bytes4 selector, uint8 contract_index)
        external
        view
        returns (ActionType, address, address)
    {
        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
        address reward_pool = abi.decode(protocol_data, (address));
        if (reward_pool == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));
        bool is_l1 = block.chainid == ETHEREUM_CHAIN_ID;
        if (selector != (is_l1 ? CONVEX_GET_REWARD_L1 : CONVEX_GET_REWARD_L2)) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }
        return (
            is_l1 ? ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE : ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            reward_pool,
            reward_pool
        );
    }

    /// @notice Reports the Protector's pending rewards in the slot's reward pool; an empty slot reports nothing.
    /// @dev On Ethereum: earned() of the main pool and of every extra reward pool. On sidechains: the stored
    ///      claimable amount plus the share of rewards that the next checkpoint would add, including what it pulls
    ///      from the gauge and the reward hook.
    /// @param protector Protector whose rewards are reported.
    /// @param convex_booster Convex booster, used for the pool's shutdown flag, gauge factory and CRV platform fee
    ///        on sidechains.
    /// @param contract_index Reader slot of the reward pool, in the Convex rewards range.
    /// @return report One entry per reward token, in token units.
    function addTokenBalances(ProtectorV2 protector, address convex_booster, uint8 contract_index)
        external
        view
        returns (BalanceReport memory report)
    {
        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length == 0) return newReport(0);
        require(protocol_data.length == 32, "CVXR: data");
        address reward_pool = abi.decode(protocol_data, (address));
        require(reward_pool != address(0), "CVXR: pool");
        address protector_address = address(protector);

        if (block.chainid == ETHEREUM_CHAIN_ID) {
            uint256 extra_count = IRewardContractL1(reward_pool).extraRewardsLength();
            bool wrapped_extras = IRewardContractL1(reward_pool).pid() >= 151;
            report = newReport(extra_count + 1);
            _addL1RewardBalance(report, reward_pool, IRewardContractL1(reward_pool).rewardToken(), protector_address);
            for (uint256 i; i < extra_count; i++) {
                address extra_pool = IRewardContractL1(reward_pool).extraRewards(i);
                address reward_token = IRewardContractL1(extra_pool).rewardToken();
                if (wrapped_extras && reward_token != address(0)) {
                    reward_token = IStashTokenWrapper(reward_token).token();
                }
                _addL1RewardBalance(report, extra_pool, reward_token, protector_address);
            }
            return report;
        }

        uint256 reward_count = IRewardContract(reward_pool).rewardLength();
        report = newReport(reward_count);
        if (reward_count == 0) return report;

        uint256 total_supply = IRewardContract(reward_pool).totalSupply();
        uint256 staked = IRewardContract(reward_pool).balanceOf(protector_address);
        PendingClaims memory claims;
        if (staked != 0) claims = _pendingClaims(reward_pool, convex_booster);

        for (uint256 i; i < reward_count; i++) {
            (address reward_token, uint256 integral, uint256 remaining) = IRewardContract(reward_pool).rewards(i);
            if (reward_token == address(0)) continue;

            uint256 amount = IRewardContract(reward_pool).claimable_reward(reward_token, protector_address);
            uint256 current_integral = _currentIntegral(
                reward_pool,
                convex_booster,
                i,
                reward_token,
                integral,
                remaining,
                total_supply,
                _incoming(claims, i, reward_token)
            );
            uint256 user_integral = IRewardContract(reward_pool).reward_integral_for(reward_token, protector_address);
            if (current_integral > user_integral) {
                amount += staked * (current_integral - user_integral) / REWARD_INTEGRAL_SCALE;
            }

            report.reportBalance(IERC20Extended(reward_token), amount, false);
        }
    }

    function getSidechainRewardBalance(
        address reward_pool,
        address convex_booster,
        address account,
        address reward_token
    ) internal view returns (uint256 amount) {
        uint256 reward_count = IRewardContract(reward_pool).rewardLength();
        for (uint256 i; i < reward_count; i++) {
            (address token, uint256 integral, uint256 remaining) = IRewardContract(reward_pool).rewards(i);
            if (token != reward_token) continue;

            uint256 staked = IRewardContract(reward_pool).balanceOf(account);
            PendingClaims memory claims;
            if (staked != 0) claims = _pendingClaims(reward_pool, convex_booster);
            amount = IRewardContract(reward_pool).claimable_reward(reward_token, account);
            uint256 current_integral = _currentIntegral(
                reward_pool,
                convex_booster,
                i,
                reward_token,
                integral,
                remaining,
                IRewardContract(reward_pool).totalSupply(),
                _incoming(claims, i, reward_token)
            );
            uint256 user_integral = IRewardContract(reward_pool).reward_integral_for(reward_token, account);
            if (current_integral > user_integral) {
                amount += staked * (current_integral - user_integral) / REWARD_INTEGRAL_SCALE;
            }
            return amount;
        }
    }

    /// @notice Rewards the sidechain pool pulls in on its next checkpoint, before it integrates its balance.
    struct PendingClaims {
        /// @notice False when the pool is shut down; a shut-down pool claims nothing.
        bool active;
        /// @notice Curve gauge the pool stakes in.
        address gauge;
        /// @notice Convex voter proxy that holds the gauge stake.
        address staker;
        /// @notice CRV the gauge factory mints to the pool; it lands in slot 0.
        uint256 crv;
        /// @notice Reward token of each reward hook entry; zero when the entry pays nothing.
        address[] hook_tokens;
        /// @notice earned() of each reward hook entry for the pool.
        uint256[] hook_amounts;
    }

    /// @notice Reads what the sidechain pool's next checkpoint claims: CRV minted by the gauge factory, the
    ///         gauge's extra rewards and the reward hook's entries.
    /// @dev Mirrors what the claim swallows: the voter proxy catches a failed mint, the pool catches a failed hook,
    ///      and the hook catches a failed entry. An entry whose rewardToken() or earned() reverts counts as 0, a
    ///      repeated entry pays only once, and an entry without code makes the whole hook pay nothing. An entry
    ///      whose earned() works but whose getReward() reverts is still counted.
    /// @param reward_pool Sidechain reward pool.
    /// @param convex_booster Convex booster, source of the pool's shutdown flag and gauge factory.
    /// @return claims Pending claims of the pool.
    function _pendingClaims(address reward_pool, address convex_booster)
        private
        view
        returns (PendingClaims memory claims)
    {
        (,,, bool shutdown, address factory) =
            IStaker(convex_booster).poolInfo(IRewardContract(reward_pool).convexPoolId());
        if (shutdown) return claims;

        claims.active = true;
        claims.gauge = IRewardContract(reward_pool).curveGauge();
        claims.staker = IRewardContract(reward_pool).convexStaker();
        claims.crv = _crvToMint(claims.gauge, claims.staker, factory, IRewardContract(reward_pool).crv());

        address hook = IRewardContract(reward_pool).rewardHook();
        if (hook == address(0)) return claims;
        uint256 hook_count;
        try IRewardHook(hook).poolRewardLength(reward_pool) returns (uint256 count) {
            hook_count = count;
        } catch {
            return claims;
        }
        address[] memory entries = new address[](hook_count);
        for (uint256 j; j < hook_count; j++) {
            entries[j] = IRewardHook(hook).poolRewardList(reward_pool, j);
            if (entries[j].code.length == 0) return claims;
        }

        claims.hook_tokens = new address[](hook_count);
        claims.hook_amounts = new uint256[](hook_count);
        for (uint256 j; j < hook_count; j++) {
            bool repeated;
            for (uint256 k; k < j; k++) {
                if (entries[k] == entries[j]) repeated = true;
            }
            if (repeated) continue;
            try IExtraRewardPool(entries[j]).rewardToken() returns (address token) {
                try IExtraRewardPool(entries[j]).earned(reward_pool) returns (uint256 earned) {
                    claims.hook_tokens[j] = token;
                    claims.hook_amounts[j] = earned;
                } catch {}
            } catch {}
        }
    }

    /// @notice CRV the gauge factory would mint for the voter proxy now, replaying the gauge's checkpoint.
    /// @dev Same week-by-week integration as the gauge, with its stored working balances. Returns 0 when the
    ///      factory could not pay it, as the voter proxy then swallows the failed mint. Assumes the factory's
    ///      weekly emission request, made on the first mint of a week, succeeds; a view cannot tell.
    /// @param gauge Curve child gauge.
    /// @param staker Convex voter proxy.
    /// @param factory Curve gauge factory that mints the CRV.
    /// @param crv CRV token.
    /// @return CRV that reaches the pool.
    function _crvToMint(address gauge, address staker, address factory, address crv) private view returns (uint256) {
        uint256 period = ICurveChildGauge(gauge).period();
        uint256 prev_week_time = ICurveChildGauge(gauge).period_timestamp(period);
        uint256 integrate_inv_supply = ICurveChildGauge(gauge).integrate_inv_supply(period);

        if (block.timestamp > prev_week_time) {
            uint256 working_supply = ICurveChildGauge(gauge).working_supply();
            uint256 week_time = Math.min((prev_week_time + WEEK) / WEEK * WEEK, block.timestamp);
            for (uint256 i; i < 256; i++) {
                if (working_supply != 0) {
                    integrate_inv_supply += ICurveChildGauge(gauge).inflation_rate(prev_week_time / WEEK) * 1e18
                        * (week_time - prev_week_time) / working_supply;
                }
                if (week_time == block.timestamp) break;
                prev_week_time = week_time;
                week_time = Math.min(week_time + WEEK, block.timestamp);
            }
        }

        uint256 total_mint = ICurveChildGauge(gauge).integrate_fraction(staker) + ICurveChildGauge(gauge).working_balances(
            staker
        ) * (integrate_inv_supply - ICurveChildGauge(gauge).integrate_inv_supply_of(staker)) / 1e18;
        uint256 minted = ICurveChildGaugeFactory(factory).minted(staker, gauge);
        if (total_mint <= minted) return 0;
        uint256 to_mint = total_mint - minted;
        if (IERC20Extended(crv).balanceOf(factory) + IERC20Extended(crv).balanceOf(gauge) < to_mint) return 0;
        return to_mint;
    }

    /// @notice Amount of the slot's token the pool's next checkpoint pulls in.
    /// @param claims Pending claims of the pool.
    /// @param index Reward slot in the pool; slot 0 is CRV.
    /// @param reward_token Reward token of the slot.
    /// @return amount Incoming amount, before the CRV platform fee.
    function _incoming(PendingClaims memory claims, uint256 index, address reward_token)
        private
        view
        returns (uint256 amount)
    {
        if (!claims.active) return 0;
        if (index == 0) amount = claims.crv;
        amount += ICurveChildGauge(claims.gauge).claimable_reward(claims.staker, reward_token);
        for (uint256 j; j < claims.hook_tokens.length; j++) {
            if (claims.hook_tokens[j] == reward_token) amount += claims.hook_amounts[j];
        }
    }

    /// @notice Computes the reward integral the sidechain pool would have after its next checkpoint.
    /// @dev Adds the reward tokens that arrived in the pool since the last checkpoint and those the checkpoint
    ///      pulls in, spread over the total stake.
    /// @param reward_pool Sidechain reward pool.
    /// @param convex_booster Convex booster, used for the CRV platform fee.
    /// @param index Reward slot in the pool; slot 0 is CRV.
    /// @param reward_token Reward token of the slot.
    /// @param integral Stored reward integral, scale = REWARD_INTEGRAL_SCALE.
    /// @param remaining Reward balance the pool already accounted for at the last checkpoint.
    /// @param total_supply Total stake in the pool.
    /// @param incoming Amount of the token the checkpoint pulls in before integrating.
    /// @return Reward integral after the next checkpoint, scale = REWARD_INTEGRAL_SCALE.
    function _currentIntegral(
        address reward_pool,
        address convex_booster,
        uint256 index,
        address reward_token,
        uint256 integral,
        uint256 remaining,
        uint256 total_supply,
        uint256 incoming
    ) private view returns (uint256) {
        if (total_supply == 0) return integral;

        uint256 bal = IERC20Extended(reward_token).balanceOf(reward_pool) + incoming;
        if (bal <= remaining) return integral;

        // slot 0 is always CRV and the pool skims the platform fee off it before integrating
        if (index == 0) bal -= IStaker(convex_booster).calculatePlatformFees(bal - remaining);
        if (bal <= remaining) return integral;

        return integral + (bal - remaining) * REWARD_INTEGRAL_SCALE / total_supply;
    }

    /// @notice Reports earned() of one Ethereum reward pool in its reward token.
    /// @param report Report the amount is added to.
    /// @param earnings_pool Main or extra reward pool.
    /// @param reward_token Reward token of that pool; zero skips it.
    /// @param protector_address Protector whose rewards are reported.
    function _addL1RewardBalance(
        BalanceReport memory report,
        address earnings_pool,
        address reward_token,
        address protector_address
    ) private view {
        if (reward_token == address(0)) return;
        report.reportBalance(IERC20Extended(reward_token), IRewardContractL1(earnings_pool).earned(protector_address), false);
    }

    /// @notice Accepts a slot payload naming a genuine Convex reward pool: the pool's own pid must map back to it in
    ///         the booster, and no other slot of the range may already store it.
    /// @param protector Protector storing the payload.
    /// @param convex_booster Convex booster.
    /// @param contract_index Reader slot being written.
    /// @param range_start First slot of the Convex rewards range.
    /// @param range_length Number of slots in the Convex rewards range.
    /// @param data Payload to store, abi.encode(address reward_pool).
    /// @return True if the payload may be stored.
    function isRewardPoolAllowed(
        ProtectorV2 protector,
        address convex_booster,
        uint8 contract_index,
        uint8 range_start,
        uint8 range_length,
        bytes calldata data
    ) external view returns (bool) {
        if (data.length != 32) return false;
        if (!_isUniqueInRange(protector, contract_index, range_start, range_length, data)) return false;

        address reward_pool = abi.decode(data, (address));
        if (convex_booster == address(0) || reward_pool == address(0)) return false;

        if (block.chainid == ETHEREUM_CHAIN_ID) {
            try IRewardContractL1(reward_pool).pid() returns (uint256 pid) {
                (, address rewards) = _getPoolInfo(convex_booster, pid);
                return rewards != address(0) && rewards == reward_pool;
            } catch {
                return false;
            }
        }

        try IRewardContract(reward_pool).convexPoolId() returns (uint256 pid) {
            (, address rewards) = _getPoolInfo(convex_booster, pid);
            return rewards != address(0) && rewards == reward_pool;
        } catch {
            return false;
        }
    }

    /// @notice Reads the Curve LP token and the reward pool of a Convex pid from the booster.
    /// @dev The poolInfo layout differs between the Ethereum booster and the sidechain booster. A failed call or a
    ///      short answer returns zeros.
    /// @param convex_booster Convex booster.
    /// @param pid Convex pool id.
    /// @return lptoken Curve LP token of the pid; zero if unknown.
    /// @return rewards_pool Reward pool where the pid's stake is held; zero if unknown.
    function _getPoolInfo(address convex_booster, uint256 pid)
        internal
        view
        returns (address lptoken, address rewards_pool)
    {
        (bool ok, bytes memory raw) =
            convex_booster.staticcall(abi.encodeWithSignature("poolInfo(uint256)", pid));
        if (!ok) return (address(0), address(0));

        if (block.chainid == ETHEREUM_CHAIN_ID) {
            if (raw.length < 32 * 6) return (address(0), address(0));
            (lptoken, , , rewards_pool, ,) =
                abi.decode(raw, (address, address, address, address, address, bool));
        } else {
            if (raw.length < 32 * 5) return (address(0), address(0));
            (lptoken, , rewards_pool, ,) =
                abi.decode(raw, (address, address, address, bool, address));
        }
    }

    /// @notice True if no other slot of the range stores the same payload.
    /// @dev Two slots with the same payload would report the same position twice.
    /// @param protector Protector storing the payload.
    /// @param currentIndex Reader slot being written, skipped in the comparison.
    /// @param rangeStart First slot of the range.
    /// @param rangeLength Number of slots in the range.
    /// @param data Payload to store.
    /// @return True if the payload is unique within the range.
    function _isUniqueInRange(
        ProtectorV2 protector,
        uint8 currentIndex,
        uint8 rangeStart,
        uint8 rangeLength,
        bytes calldata data
    ) internal view returns (bool) {
        bytes32 needle = bytes32(data);
        for (uint8 i = rangeStart; i < rangeStart + rangeLength; i++) {
            if (i == currentIndex) continue;
            bytes memory existing = protector.reader_data(IProtocolReaderV2(address(this)), i);
            if (existing.length == 0) continue;
            if (bytes32(existing) == needle) return false;
        }
        return true;
    }
}
