// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtectorV2} from "../ProtectorV2.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {CurveLpPosition} from "./libraries/CurveLpPositions.sol";
import {IRewardContract} from "../interfaces/convex/IRewardContract.sol";
import {IRewardContractL1} from "../interfaces/convex/IRewardContractL1.sol";
import {IStaker} from "../interfaces/convex/IStaker.sol";
import {IStakerL1} from "../interfaces/convex/IStakerL1.sol";
import {ICurveMetaRegistry} from "../interfaces/curve/ICurveMetaRegistry.sol";
import {ICurveStableSwapNGFactory} from "../interfaces/curve/ICurveStableSwapNGFactory.sol";
import {CurveLpValuation} from "./libraries/CurveLpValuation.sol";

/// @notice Library that classifies Protector deposits of Curve LP into Convex and withdrawals from it, and reports
///         the staked LP position for aggregation.
/// @dev reader_data of a slot is abi.encode(uint256 pid). Ethereum and the sidechains run different Convex
///      contracts, so selectors, calldata lengths and the poolInfo layout are picked by chain id. Deposit goes
///      through the booster, withdraw through the pid's reward pool; both credit and pay msg.sender, the Protector.
library ConvexDepositLibrary {
    /// @notice Convex selectors: L1 = Ethereum contracts, L2 = sidechain contracts.
    bytes4 internal constant CONVEX_DEPOSIT_L2 = IStaker.deposit.selector; // deposit(uint256,uint256)
    bytes4 internal constant CONVEX_DEPOSIT_L1 = IStakerL1.deposit.selector; // deposit(uint256,uint256,bool)
    bytes4 internal constant CONVEX_WITHDRAW_L2 = IRewardContract.withdraw.selector; // withdraw(uint256,bool)
    bytes4 internal constant CONVEX_WITHDRAW_L1 = IRewardContractL1.withdrawAndUnwrap.selector;
    bytes4 internal constant CONVEX_WITHDRAW_ALL_L2 = IRewardContract.withdrawAll.selector; // withdrawAll(bool)
    bytes4 internal constant CONVEX_WITHDRAW_ALL_L1 = IRewardContractL1.withdrawAllAndUnwrap.selector;

    uint256 internal constant ETHEREUM_CHAIN_ID = 1;

    /// @notice Sends this chain's deposit, withdraw and withdraw-all selectors to calldata verification; anything else
    ///         is NOT_ALLOWED.
    /// @param selector First 4 bytes of the action calldata.
    /// @param convex_booster Convex booster.
    /// @return Action type, NOT_ALLOWED also when the booster is not configured.
    /// @return Callee, the booster; the final callee is resolved by getActionTypeByCalldata.
    /// @return Approval receiver, the booster; zero when not allowed.
    function getActionTypeBySelector(bytes4 selector, address convex_booster)
        external
        view
        returns (ActionType, address, address)
    {
        if (convex_booster == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));

        (bytes4 expected_deposit, bytes4 expected_withdraw, bytes4 expected_withdraw_all) = _expectedSelectors();
        if (selector == expected_deposit || selector == expected_withdraw || selector == expected_withdraw_all) {
            return (ActionType.CALLDATA_VERIFICATION_NEEDED, convex_booster, convex_booster);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Validates deposit, withdraw and withdraw-all against the slot's pid: exact calldata length, and for
    ///         deposit the pid in calldata must be the slot's pid.
    /// @dev Withdraw is sent to the reward pool of the slot's pid, so it can only take LP out of that pool, back to
    ///      the Protector. On Ethereum the deposit stake flag is not checked; an unstaked deposit token is not
    ///      reported by any library.
    /// @param protector Protector executing the action.
    /// @param data Full action calldata, selector included.
    /// @param convex_booster Convex booster.
    /// @param contract_index Reader slot of the pid, in the Convex deposit range.
    /// @return Action type, ALLOWED_WITH_BALANCE_ROUNDING or NOT_ALLOWED.
    /// @return Callee: the booster for deposit, the pid's reward pool for withdrawals; zero when not allowed.
    /// @return Approval receiver, same as the callee.
    function getActionTypeByCalldata(
        ProtectorV2 protector,
        bytes calldata data,
        address convex_booster,
        uint8 contract_index
    ) external view returns (ActionType, address, address) {
        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
        uint256 pid = abi.decode(protocol_data, (uint256));

        bytes4 selector = bytes4(data[0:4]);
        (bytes4 expected_deposit, bytes4 expected_withdraw, bytes4 expected_withdraw_all) = _expectedSelectors();
        uint256 expected_deposit_length = block.chainid == ETHEREUM_CHAIN_ID ? 100 : 68;

        if (selector == expected_deposit) {
            if (data.length != expected_deposit_length) return (ActionType.NOT_ALLOWED, address(0), address(0));

            // pid is the first word of both deposit(uint,uint) and deposit(uint,uint,bool).
            (uint256 calldata_pid,) = abi.decode(data[4:68], (uint256, uint256));
            if (calldata_pid != pid) return (ActionType.NOT_ALLOWED, address(0), address(0));

            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, convex_booster, convex_booster);
        }

        if (selector == expected_withdraw) {
            if (data.length != 68) return (ActionType.NOT_ALLOWED, address(0), address(0));

            (, address rewards_pool) = _getPoolInfo(convex_booster, pid);
            if (rewards_pool == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));

            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, rewards_pool, rewards_pool);
        }

        if (selector == expected_withdraw_all) {
            if (data.length != 36) return (ActionType.NOT_ALLOWED, address(0), address(0));

            (, address rewards_pool) = _getPoolInfo(convex_booster, pid);
            if (rewards_pool == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));

            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, rewards_pool, rewards_pool);
        }

        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Returns the Protector's LP staked in the slot's pid; an empty slot returns no position.
    /// @dev Rewards of the stake are reported by the Convex rewards library, not here.
    /// @param protector Protector whose stake is reported.
    /// @param convex_meta_registry Curve meta registry used to find the pool of the LP token.
    /// @param convex_booster Convex booster.
    /// @param contract_index Reader slot of the pid, in the Convex deposit range.
    /// @return position Pool, registry, reward pool and LP amount.
    function getLpPosition(
        ProtectorV2 protector,
        ICurveMetaRegistry convex_meta_registry,
        address convex_booster,
        uint8 contract_index
    ) external view returns (CurveLpPosition memory position) {
        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length == 0) return position;
        require(protocol_data.length == 32, "CVX: data");
        uint256 pid = abi.decode(protocol_data, (uint256));
        (address lp_token_address, address rewards_pool) = _getPoolInfo(convex_booster, pid);
        require(lp_token_address != address(0) && rewards_pool != address(0), "CVX: pool info");

        uint256 managed_lp_balance = IERC20Extended(rewards_pool).balanceOf(address(protector));

        position = CurveLpPosition(
            convex_meta_registry,
            _resolveCurvePool(convex_meta_registry, lp_token_address),
            lp_token_address,
            rewards_pool,
            managed_lp_balance
        );
    }

    /// @notice Accepts a slot payload naming a pid that the booster knows, whose Curve pool passes the Curve
    ///         valuation checks, and that no other slot of the range already stores.
    /// @param protector Protector storing the payload.
    /// @param convex_meta_registry Curve meta registry used to find the pool of the LP token.
    /// @param stable_ng_factory Curve StableSwap NG factory used by the valuation checks.
    /// @param convex_booster Convex booster.
    /// @param contract_index Reader slot being written.
    /// @param range_start First slot of the Convex deposit range.
    /// @param range_length Number of slots in the Convex deposit range.
    /// @param data Payload to store, abi.encode(uint256 pid).
    /// @return True if the payload may be stored.
    function isPidAllowed(
        ProtectorV2 protector,
        ICurveMetaRegistry convex_meta_registry,
        ICurveStableSwapNGFactory stable_ng_factory,
        address convex_booster,
        uint8 contract_index,
        uint8 range_start,
        uint8 range_length,
        bytes calldata data
    ) external view returns (bool) {
        if (data.length != 32) return false;
        if (!_isUniqueInRange(protector, contract_index, range_start, range_length, data)) return false;

        uint256 pid = abi.decode(data, (uint256));
        if (convex_booster == address(0) || address(convex_meta_registry) == address(0)) return false;

        (address lp_token_address, address rewards_pool) = _getPoolInfo(convex_booster, pid);
        if (lp_token_address == address(0) || rewards_pool == address(0)) return false;

        return CurveLpValuation.isPoolValuable(
            protector,
            convex_meta_registry,
            stable_ng_factory,
            _resolveCurvePool(convex_meta_registry, lp_token_address)
        );
    }

    /// @notice Finds the Curve pool of an LP token.
    /// @dev Newer Curve pools are their own LP token, so when the registry has no entry the LP token is the pool.
    /// @param convex_meta_registry Curve meta registry.
    /// @param lp_token_address Curve LP token.
    /// @return pool Curve pool address.
    function _resolveCurvePool(ICurveMetaRegistry convex_meta_registry, address lp_token_address)
        internal
        view
        returns (address pool)
    {
        try convex_meta_registry.get_pool_from_lp_token(lp_token_address) returns (address _pool) {
            pool = _pool;
        } catch {}
        if (pool == address(0)) pool = lp_token_address;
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
        (bool ok, bytes memory raw) = convex_booster.staticcall(abi.encodeWithSignature("poolInfo(uint256)", pid));
        if (!ok) return (address(0), address(0));

        if (block.chainid == ETHEREUM_CHAIN_ID) {
            if (raw.length < 32 * 6) return (address(0), address(0));
            (lptoken,,, rewards_pool,,) = abi.decode(raw, (address, address, address, address, address, bool));
        } else {
            if (raw.length < 32 * 5) return (address(0), address(0));
            (lptoken,, rewards_pool,,) = abi.decode(raw, (address, address, address, bool, address));
        }
    }

    /// @notice Returns the deposit, withdraw and withdraw-all selectors of this chain's Convex contracts.
    /// @return deposit_selector Booster deposit.
    /// @return withdraw_selector Reward pool withdraw; on Ethereum it also unwraps to Curve LP.
    /// @return withdraw_all_selector Reward pool withdraw of the whole stake; on Ethereum it also unwraps to Curve LP.
    function _expectedSelectors()
        internal
        view
        returns (bytes4 deposit_selector, bytes4 withdraw_selector, bytes4 withdraw_all_selector)
    {
        if (block.chainid == ETHEREUM_CHAIN_ID) {
            return (CONVEX_DEPOSIT_L1, CONVEX_WITHDRAW_L1, CONVEX_WITHDRAW_ALL_L1);
        }
        return (CONVEX_DEPOSIT_L2, CONVEX_WITHDRAW_L2, CONVEX_WITHDRAW_ALL_L2);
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
