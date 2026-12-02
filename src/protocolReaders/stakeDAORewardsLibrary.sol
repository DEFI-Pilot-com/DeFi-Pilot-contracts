// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtectorV2} from "../ProtectorV2.sol";
import {IAccountant} from "../interfaces/stakeDAO/IAccountant.sol";
import {IProtocolController} from "../interfaces/stakeDAO/IProtocolController.sol";

import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {IRewardVault} from "../interfaces/stakeDAO/IRewardVault.sol";
import {IStakeDAOStrategy, IStakeDAOAllocator, IStakeDAOSidecar} from "../interfaces/stakeDAO/IStakeDAOStrategy.sol";
import {ICurveGaugeRewards} from "../interfaces/curve/ICurveGaugeRewards.sol";
import {BalanceReport, newReport} from "./libraries/BalanceAccumulator.sol";
import {CurveGaugeRewards} from "./libraries/CurveGaugeRewards.sol";
import {ConvexRewardsLibrary} from "./convexRewardsLibrary.sol";

/// @notice Library that classifies reward claims and reports main rewards from the Stake DAO accountant.
library StakeDAORewardsLibrary {
    struct RewardState {
        uint128 user_balance;
        uint256 user_integral;
        uint256 pending_rewards;
        uint256 vault_integral;
        uint128 supply;
        uint128 fee_subject_amount;
        uint128 total_amount;
        uint128 net_credited;
        uint128 reserved_harvest_fee;
        uint128 reserved_protocol_fee;
    }

    /// @notice Accountant claim(gauges, harvestData).
    bytes4 internal constant STAKEDAO_CLAIM = IAccountant.claim.selector;

    /// @notice Allows claim on the accountant without calldata verification, if the accountant is genuine.
    /// @dev The Protector's balance check rejects any claim that lowers its tracked balance.
    /// @param selector First 4 bytes of the action calldata.
    /// @param stake_dao_accountant Stake DAO accountant.
    /// @return ALLOWED_WITHOUT_BALANCE_DECREASE for claim on a genuine accountant, NOT_ALLOWED otherwise.
    /// @return Callee, the accountant; zero when not allowed.
    /// @return Approval receiver, the accountant; zero when not allowed.
    function getActionTypeBySelector(bytes4 selector, address stake_dao_accountant)
        external
        view
        returns (ActionType, address, address)
    {
        if (selector == STAKEDAO_CLAIM && _isRegisteredAccountant(stake_dao_accountant)) {
            return (ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE, stake_dao_accountant, stake_dao_accountant);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    function addTokenBalances(ProtectorV2 protector, IAccountant accountant, uint8 contract_index)
        external
        view
        returns (BalanceReport memory report)
    {
        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length == 0) return newReport(0);
        require(protocol_data.length == 32, "SDAO: data");
        address reward_vault = abi.decode(protocol_data, (address));
        require(reward_vault != address(0), "SDAO: vault");
        report = newReport(1);
        report.reportBalance(
            IERC20Extended(accountant.REWARD_TOKEN()),
            _claimableMainReward(accountant, reward_vault, address(protector)),
            false
        );
    }

    function _claimableMainReward(IAccountant accountant, address reward_vault, address account)
        private
        view
        returns (uint256)
    {
        RewardState memory rewards;
        (rewards.user_balance, rewards.user_integral, rewards.pending_rewards) =
            accountant.accounts(reward_vault, account);
        (
            rewards.vault_integral,
            rewards.supply,
            rewards.fee_subject_amount,
            rewards.total_amount,
            rewards.net_credited,
            rewards.reserved_harvest_fee,
            rewards.reserved_protocol_fee
        ) = accountant.vaults(reward_vault);
        uint256 scaling_factor = accountant.SCALING_FACTOR();
        bytes4 protocol_id = accountant.PROTOCOL_ID();

        if (rewards.user_balance != 0 && rewards.supply != 0 && protocol_id == bytes4(keccak256("CURVE"))) {
            IProtocolController controller = IProtocolController(accountant.PROTOCOL_CONTROLLER());
            IStakeDAOStrategy strategy = IStakeDAOStrategy(controller.strategy(protocol_id));
            address locker = strategy.LOCKER();
            IRewardVault vault = IRewardVault(reward_vault);
            address gauge = vault.gauge();
            address[] memory targets = IStakeDAOAllocator(controller.allocator(protocol_id)).getAllocationTargets(gauge);
            uint256 pending_total;
            uint256 pending_fee_subject;
            for (uint256 i; i < targets.length; i++) {
                if (targets[i] == locker) {
                    address minter = block.chainid == 1 ? strategy.MINTER() : ICurveGaugeRewards(gauge).factory();
                    pending_fee_subject = CurveGaugeRewards.claimable(gauge, locker, minter, accountant.REWARD_TOKEN());
                    pending_total += pending_fee_subject;
                } else {
                    IStakeDAOSidecar sidecar = IStakeDAOSidecar(targets[i]);
                    if (block.chainid == 1) {
                        pending_total += sidecar.getPendingRewards();
                    } else {
                        address reward_token = accountant.REWARD_TOKEN();
                        pending_total += ConvexRewardsLibrary.getSidechainRewardBalance(
                            sidecar.baseRewardPool(), sidecar.BOOSTER(), targets[i], reward_token
                        ) + IERC20Extended(reward_token).balanceOf(targets[i]);
                    }
                }
            }

            require(
                pending_total >= rewards.total_amount && pending_fee_subject >= rewards.fee_subject_amount
                    && pending_total <= type(uint128).max,
                "SDAO: pending"
            );
            uint256 net_after_reserved = pending_total - rewards.reserved_protocol_fee - rewards.reserved_harvest_fee;
            require(net_after_reserved >= rewards.net_credited, "SDAO: credits");
            uint256 new_gross_rewards = pending_total - rewards.total_amount;
            uint256 new_rewards = net_after_reserved - rewards.net_credited;
            if (
                new_rewards != 0
                    && (
                        vault.POLICY() != IRewardVault.HarvestPolicy.CHECKPOINT
                            || new_gross_rewards >= accountant.MIN_MEANINGFUL_REWARDS()
                    )
            ) {
                uint256 harvest_fee = new_rewards * accountant.getHarvestFeePercent() / 1e18;
                uint256 protocol_fee =
                    (pending_fee_subject - rewards.fee_subject_amount) * accountant.getProtocolFeePercent() / 1e18;
                rewards.vault_integral += (new_rewards - harvest_fee - protocol_fee) * scaling_factor / rewards.supply;
            }
        }

        return rewards.pending_rewards
            + (rewards.vault_integral - rewards.user_integral) * rewards.user_balance / scaling_factor;
    }

    /// @notice True if the address is the accountant registered in its own protocol controller for its protocol id.
    /// @dev Any reverting lookup counts as not registered.
    /// @param stake_dao_accountant Accountant to check.
    /// @return True if the accountant is genuine.
    function _isRegisteredAccountant(address stake_dao_accountant) internal view returns (bool) {
        if (stake_dao_accountant == address(0)) return false;

        address protocol_controller;
        try IAccountant(stake_dao_accountant).PROTOCOL_CONTROLLER() returns (address _protocol_controller) {
            protocol_controller = _protocol_controller;
        } catch {
            return false;
        }
        if (protocol_controller == address(0)) return false;

        bytes4 protocol_id;
        try IAccountant(stake_dao_accountant).PROTOCOL_ID() returns (bytes4 _protocol_id) {
            protocol_id = _protocol_id;
        } catch {
            return false;
        }
        if (protocol_id == bytes4(0)) return false;

        try IProtocolController(protocol_controller).accountant(protocol_id) returns (address registered_accountant) {
            return registered_accountant == stake_dao_accountant;
        } catch {
            return false;
        }
    }
}
