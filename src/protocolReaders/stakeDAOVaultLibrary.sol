// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtectorV2} from "../ProtectorV2.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {BalanceReport, newReport, findPriceSlot} from "./libraries/BalanceAccumulator.sol";
import {CurveLpPosition} from "./libraries/CurveLpPositions.sol";
import {ICurveMetaRegistry} from "../interfaces/curve/ICurveMetaRegistry.sol";
import {ICurveStableSwapNGFactory} from "../interfaces/curve/ICurveStableSwapNGFactory.sol";
import {IAccountant} from "../interfaces/stakeDAO/IAccountant.sol";
import {IProtocolController} from "../interfaces/stakeDAO/IProtocolController.sol";
import {IRewardVault} from "../interfaces/stakeDAO/IRewardVault.sol";
import {CurveLpValuation} from "./libraries/CurveLpValuation.sol";

/// @notice Library that classifies Protector deposits into and withdrawals from Stake DAO reward vaults and reports
///         the staked asset plus the extra rewards.
/// @dev reader_data of a slot is abi.encode(address reward_vault). A Curve LP asset is returned for aggregation,
///      any other asset is reported as itself.
library StakeDAOVaultLibrary {
    /// @notice Reward vault deposit, withdraw and extra reward claim.
    bytes4 internal constant STAKEDAO_DEPOSIT = IRewardVault.deposit.selector;
    bytes4 internal constant STAKEDAO_WITHDRAW = IRewardVault.withdraw.selector;
    bytes4 internal constant STAKEDAO_CLAIM = bytes4(keccak256("claim(address[],address)"));

    /// @notice Sends deposit, withdraw and claim to calldata verification when the slot holds a reward vault; anything else
    ///         is NOT_ALLOWED.
    /// @param protector Protector executing the action.
    /// @param selector First 4 bytes of the action calldata.
    /// @param contract_index Reader slot of the vault, in the Stake DAO range.
    /// @return Action type.
    /// @return Callee, the slot's vault; zero when not allowed.
    /// @return Approval receiver, the slot's vault; zero when not allowed.
    function getActionTypeBySelector(ProtectorV2 protector, bytes4 selector, uint8 contract_index)
        external
        view
        returns (ActionType, address, address)
    {
        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
        address reward_vault = abi.decode(protocol_data, (address));
        if (reward_vault == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (selector == STAKEDAO_DEPOSIT || selector == STAKEDAO_WITHDRAW || selector == STAKEDAO_CLAIM) {
            return (ActionType.CALLDATA_VERIFICATION_NEEDED, reward_vault, reward_vault);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Validates deposit, withdraw and claim on the slot's vault, with the Protector as receiver and owner.
    /// @param protector Protector executing the action.
    /// @param data Full action calldata, selector included.
    /// @param contract_index Reader slot of the vault, in the Stake DAO range.
    /// @return Action type, with rounding for deposit/withdraw and no balance decrease for claim.
    /// @return Callee, the slot's vault; zero when not allowed.
    /// @return Approval receiver, the slot's vault; zero when not allowed.
    function getActionTypeByCalldata(ProtectorV2 protector, bytes calldata data, uint8 contract_index)
        external
        view
        returns (ActionType, address, address)
    {
        address reward_vault =
            abi.decode(protector.reader_data(IProtocolReaderV2(address(this)), contract_index), (address));

        bytes4 selector = bytes4(data[0:4]);

        if (selector == STAKEDAO_CLAIM) {
            if (data.length < 4 + 3 * 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
            (, address receiver) = abi.decode(data[4:], (address[], address));
            if (receiver != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return (ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE, reward_vault, reward_vault);
        }

        if (selector == STAKEDAO_DEPOSIT) {
            if (data.length != 4 + 2 * 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
            (, address receiver) = abi.decode(data[4:], (uint256, address));
            if (receiver != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, reward_vault, reward_vault);
        }

        if (selector == STAKEDAO_WITHDRAW) {
            if (data.length != 4 + 3 * 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
            (, address receiver, address owner) = abi.decode(data[4:], (uint256, address, address));
            if (receiver != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (owner != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, reward_vault, reward_vault);
        }

        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Reports the Protector's vault shares converted to the asset, plus its extra rewards;
    ///         an empty slot reports nothing.
    /// @dev Extra rewards use earned().
    ///      A slot with zero shares still reports the rewards. An
    ///      asset whose Curve pool is not found must be accounted, so a failed registry lookup reverts instead of
    ///      dropping the position.
    /// @param protector Protector whose position is reported.
    /// @param stake_dao_meta_registry Curve meta registry used to find the pool of an LP asset.
    /// @param contract_index Reader slot of the vault, in the Stake DAO range.
    /// @return report Non-Curve principal and every extra reward, in token units.
    function addTokenBalances(
        ProtectorV2 protector,
        ICurveMetaRegistry stake_dao_meta_registry,
        IAccountant,
        uint8 contract_index
    ) external view returns (BalanceReport memory report, CurveLpPosition memory position) {
        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length == 0) return (newReport(0), position);
        require(protocol_data.length == 32, "SDAO: data");
        address reward_vault = abi.decode(protocol_data, (address));
        require(reward_vault != address(0), "SDAO: vault");
        address[] memory extra_reward_tokens = IRewardVault(reward_vault).getRewardTokens();
        report = newReport(1 + extra_reward_tokens.length);
        uint256 shares = IRewardVault(reward_vault).balanceOf(address(protector));
        if (shares != 0) {
            uint256 staked_assets = IRewardVault(reward_vault).convertToAssets(shares);
            address vault_asset = IRewardVault(reward_vault).asset();

            address pool = _resolveCurvePool(stake_dao_meta_registry, vault_asset);

            if (pool != address(0)) {
                position = CurveLpPosition(stake_dao_meta_registry, pool, vault_asset, reward_vault, staked_assets);
            } else {
                require(_isAccountedToken(protector, vault_asset), "SDAO: pool");
                report.reportBalance(IERC20Extended(vault_asset), staked_assets, false);
            }
        }

        for (uint256 i; i < extra_reward_tokens.length; i++) {
            report.reportBalance(
                IERC20Extended(extra_reward_tokens[i]),
                IRewardVault(reward_vault).earned(address(protector), extra_reward_tokens[i]),
                false
            );
        }
    }

    /// @notice Accepts a slot payload naming a reward vault registered in the protocol controller for its gauge, not
    ///         shut down, under the accountant's protocol id, with a usable reward token and scaling factor, and that
    ///         no other slot of the range already stores. A Curve LP asset must pass the Curve valuation checks; any
    ///         other asset must be accounted.
    /// @param protector Protector storing the payload.
    /// @param stake_dao_meta_registry Curve meta registry used to find the pool of an LP asset.
    /// @param stable_ng_factory Curve StableSwap NG factory used by the valuation checks.
    /// @param stake_dao_accountant Stake DAO accountant.
    /// @param contract_index Reader slot being written.
    /// @param range_start First slot of the Stake DAO range.
    /// @param range_length Number of slots in the Stake DAO range.
    /// @param data Payload to store, abi.encode(address reward_vault).
    /// @return True if the payload may be stored.
    function isRewardVaultAllowed(
        ProtectorV2 protector,
        ICurveMetaRegistry stake_dao_meta_registry,
        ICurveStableSwapNGFactory stable_ng_factory,
        IAccountant stake_dao_accountant,
        uint8 contract_index,
        uint8 range_start,
        uint8 range_length,
        bytes calldata data
    ) external view returns (bool) {
        if (data.length != 32) return false;
        if (!_isUniqueInRange(protector, contract_index, range_start, range_length, data)) return false;

        address reward_vault = abi.decode(data, (address));
        if (reward_vault == address(0)) return false;
        if (address(stake_dao_meta_registry) == address(0) || address(stake_dao_accountant) == address(0)) return false;

        if (!_isRegisteredRewardVault(stake_dao_accountant, reward_vault)) return false;

        try stake_dao_accountant.REWARD_TOKEN() returns (address reward_token) {
            if (reward_token == address(0)) return false;
        } catch {
            return false;
        }

        try stake_dao_accountant.SCALING_FACTOR() returns (uint128 scaling_factor) {
            if (scaling_factor == 0) return false;
        } catch {
            return false;
        }

        address vault_asset;
        try IRewardVault(reward_vault).asset() returns (address asset) {
            vault_asset = asset;
        } catch {
            return false;
        }
        if (vault_asset == address(0)) return false;

        address pool = _resolveCurvePool(stake_dao_meta_registry, vault_asset);
        if (pool == address(0)) return _isAccountedToken(protector, vault_asset);

        return CurveLpValuation.isPoolValuable(protector, stake_dao_meta_registry, stable_ng_factory, pool);
    }

    /// @notice Finds the Curve pool of the vault asset: from the meta registry, or the asset itself if the registry
    ///         knows it as a pool (NG pools are their own LP token); zero if the asset is not a Curve LP.
    /// @param stake_dao_meta_registry Curve meta registry.
    /// @param vault_asset Asset of the reward vault.
    /// @return pool Curve pool address, or zero.
    function _resolveCurvePool(ICurveMetaRegistry stake_dao_meta_registry, address vault_asset)
        internal
        view
        returns (address pool)
    {
        try stake_dao_meta_registry.get_pool_from_lp_token(vault_asset) returns (address _pool) {
            pool = _pool;
        } catch {}
        if (pool == address(0)) {
            (bool ng_pool,,) = _tryGetPoolData(stake_dao_meta_registry, vault_asset, false);
            if (ng_pool) pool = vault_asset;
        }
    }

    /// @notice True if the protocol controller of the accountant maps the vault's gauge back to this vault, the gauge
    ///         is not shut down and its protocol id is the accountant's.
    /// @dev A reverting controller, gauge or registration lookup counts as not registered; a reverting accountant
    ///      PROTOCOL_ID makes the call revert.
    /// @param stake_dao_accountant Stake DAO accountant.
    /// @param reward_vault Reward vault to check.
    /// @return True if the vault is genuine and active.
    function _isRegisteredRewardVault(IAccountant stake_dao_accountant, address reward_vault)
        internal
        view
        returns (bool)
    {
        if (reward_vault == address(0) || address(stake_dao_accountant) == address(0)) return false;

        address trusted_controller;
        try stake_dao_accountant.PROTOCOL_CONTROLLER() returns (address _controller) {
            trusted_controller = _controller;
        } catch {
            return false;
        }
        if (trusted_controller == address(0)) return false;

        address gauge;
        try IRewardVault(reward_vault).gauge() returns (address _gauge) {
            gauge = _gauge;
        } catch {
            return false;
        }
        if (gauge == address(0)) return false;

        try IProtocolController(trusted_controller).gauge(gauge) returns (
            address registered_vault, address, address, bytes4 protocol_id, bool is_shutdown
        ) {
            return !is_shutdown && registered_vault == reward_vault && protocol_id == stake_dao_accountant.PROTOCOL_ID();
        } catch {
            return false;
        }
    }

    /// @notice Reads the coins and balances of a pool from the Curve meta registry without reverting.
    /// @param stake_dao_meta_registry Curve meta registry.
    /// @param pool Pool to read.
    /// @param use_underlying Read underlying coins and balances instead of the pool's own.
    /// @return success True if both reads succeeded and the pool has at least one coin.
    /// @return tokens Pool coins.
    /// @return balances Pool balances.
    function _tryGetPoolData(ICurveMetaRegistry stake_dao_meta_registry, address pool, bool use_underlying)
        internal
        view
        returns (bool success, address[8] memory tokens, uint256[8] memory balances)
    {
        if (use_underlying) {
            try stake_dao_meta_registry.get_underlying_coins(pool) returns (address[8] memory _tokens) {
                tokens = _tokens;
            } catch {
                return (false, tokens, balances);
            }
            try stake_dao_meta_registry.get_underlying_balances(pool) returns (uint256[8] memory _balances) {
                balances = _balances;
            } catch {
                return (false, tokens, balances);
            }
        } else {
            try stake_dao_meta_registry.get_coins(pool) returns (address[8] memory _tokens) {
                tokens = _tokens;
            } catch {
                return (false, tokens, balances);
            }
            try stake_dao_meta_registry.get_balances(pool) returns (uint256[8] memory _balances) {
                balances = _balances;
            } catch {
                return (false, tokens, balances);
            }
        }

        for (uint8 i; i < 8; i++) {
            if (tokens[i] != address(0)) return (true, tokens, balances);
        }
    }

    /// @notice True if no other slot of the range stores the same payload.
    /// @dev Two slots with the same vault would report the same position twice.
    /// @param protector Protector storing the payload.
    /// @param currentIndex Reader slot being written, skipped in the comparison.
    /// @param rangeStart First slot of the Stake DAO range.
    /// @param rangeLength Number of slots in the Stake DAO range.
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

    /// @notice Checks that the token is visible to balance accounting.
    /// @param protector Protector whose basket and aux registry are checked.
    /// @param token Token to check.
    /// @return found True if the token is a non-synthetic basket token or an active non-synthetic aux registry token.
    function _isAccountedToken(ProtectorV2 protector, address token) internal view returns (bool found) {
        if (token == address(0)) return false;
        (IERC20Extended[] memory _basket,,) = protector.getTokensInfo(false, false, true);
        (found,) = findPriceSlot(protector, _basket, IERC20Extended(token));
    }
}
