// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IPriceOracle} from "../interfaces/euler/IPriceOracle.sol";
import {ActionType, ProtectorV2} from "../ProtectorV2.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {BalanceReport, newReport, findPriceSlot} from "./libraries/BalanceAccumulator.sol";
import {IEVault} from "../interfaces/euler/IEVault.sol";
import {IEVC} from "../interfaces/euler/IEVC.sol";
import {IEulerFactory} from "../interfaces/euler/IEulerFactory.sol";

/// @notice Library that classifies Protector supply and borrow actions on Euler EVaults and reports the Protector's
///         deposit and debt in the vault asset.
/// @dev reader_data of a slot is abi.encode(address vault). Every action is an EVC batch. Vault calls must target the
///      slot's vault on the Protector's own account; EVC calls may only enable collateral or a controller for the
///      Protector. Supply calls need a vault from the supply allow-list, borrow calls one from the borrow allow-list.
///      Euler checks solvency at the end of the batch; borrowing and collateral withdrawal also require HF >= 1.05.
library EulerLendLibrary {
    uint256 internal constant MIN_HEALTH_FACTOR_WAD = 1.05e18;

    /// @notice EVC batch selector: the only top-level call this library allows.
    bytes4 internal constant EVC_BATCH = IEVC.batch.selector;

    /// @notice EVC call that lets a supply vault back the Protector's borrows.
    bytes4 internal constant EVC_ENABLE_COLLATERAL = IEVC.enableCollateral.selector;

    /// @notice Enabling and disabling the borrow vault as the controller of the Protector's account.
    bytes4 internal constant EVC_ENABLE_CONTROLLER = IEVC.enableController.selector;
    bytes4 internal constant EVAULT_DISABLE_CONTROLLER = IEVault.disableController.selector;

    /// @notice Vault calls allowed inside the batch: deposit, withdraw and redeem on the supply side, borrow and
    ///         repay on the borrow side.
    bytes4 internal constant EVAULT_DEPOSIT = IEVault.deposit.selector;
    bytes4 internal constant EVAULT_WITHDRAW = IEVault.withdraw.selector;
    bytes4 internal constant EVAULT_REDEEM = IEVault.redeem.selector;
    bytes4 internal constant EVAULT_BORROW = IEVault.borrow.selector;
    bytes4 internal constant EVAULT_REPAY = IEVault.repay.selector;

    /// @notice Sends an EVC batch to calldata verification when the slot holds a vault; anything else is NOT_ALLOWED.
    /// @param protector Protector executing the action.
    /// @param selector First 4 bytes of the action calldata.
    /// @param evc Ethereum Vault Connector.
    /// @param contract_index Reader slot of the vault, in the Euler lend range.
    /// @return Action type.
    /// @return Callee, the EVC; zero when not allowed.
    /// @return Approval receiver, the slot's vault; zero when not allowed.
    function getActionTypeBySelector(ProtectorV2 protector, bytes4 selector, address evc, uint8 contract_index)
        external
        view
        returns (ActionType, address, address)
    {
        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
        address vault = abi.decode(protocol_data, (address));
        if (vault == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (selector == EVC_BATCH && evc != address(0) && vault != address(0)) {
            return (ActionType.CALLDATA_VERIFICATION_NEEDED, evc, vault);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Validates an EVC batch: at least one item, every item allowed, and if any item targets the slot's vault,
    ///         the vault asset must be accounted.
    /// @param protector Protector executing the action.
    /// @param data Full action calldata, selector included.
    /// @param contract_index Reader slot of the vault, in the Euler lend range.
    /// @param evc Ethereum Vault Connector.
    /// @return Action type, ALLOWED_WITH_BALANCE_ROUNDING or NOT_ALLOWED.
    /// @return Callee, the EVC; zero when not allowed.
    /// @return Approval receiver, the slot's vault; zero when not allowed.
    function getActionTypeByCalldata(ProtectorV2 protector, bytes calldata data, uint8 contract_index, address evc)
        external
        view
        returns (ActionType, address, address)
    {
        if (evc == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));

        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
        address vault = abi.decode(protocol_data, (address));
        if (vault == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));

        if (data.length < 4 || bytes4(data[0:4]) != EVC_BATCH) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }

        IEVC.BatchItem[] memory items = abi.decode(data[4:], (IEVC.BatchItem[]));
        if (items.length == 0) return (ActionType.NOT_ALLOWED, address(0), address(0));

        address protector_address = address(protector);
        bool touches_vault;
        for (uint256 i; i < items.length; i++) {
            if (!_isAllowedBatchItem(items[i], protector_address, evc, vault)) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
            if (items[i].targetContract == vault) touches_vault = true;
        }
        if (touches_vault && !_isAccountedToken(protector, IEVault(vault).asset())) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }
        if (!_isHealthyAfter(items, protector_address, IEVC(evc), IEVault(vault))) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }
        return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, evc, vault);
    }

    struct BatchPosition {
        uint256 debt;
        uint256 shares;
        uint256 total_assets;
        uint256 total_shares;
        uint256 wallet;
        uint256 cash;
    }

    function _isHealthyAfter(IEVC.BatchItem[] memory items, address account, IEVC evc, IEVault vault)
        internal
        view
        returns (bool)
    {
        bool reducing;
        for (uint256 i; i < items.length; i++) {
            bytes4 selector = bytes4(items[i].data);
            if (
                items[i].targetContract == address(vault)
                    && (selector == EVAULT_BORROW || selector == EVAULT_WITHDRAW || selector == EVAULT_REDEEM)
            ) reducing = true;
        }
        if (!reducing) return true;
        address[] memory controllers = evc.getControllers(account);
        if (controllers.length > 1) return false;
        address controller = controllers.length == 0 ? address(0) : controllers[0];
        address[] memory enabled = evc.getCollaterals(account);
        address[] memory collaterals = new address[](enabled.length + items.length);
        uint256 count = enabled.length;
        for (uint256 i; i < count; i++) {
            collaterals[i] = enabled[i];
        }
        BatchPosition memory position = BatchPosition({
            debt: vault.debtOf(account),
            shares: vault.balanceOf(account),
            total_assets: vault.totalAssets() + 1e6,
            total_shares: vault.totalSupply() + 1e6,
            wallet: IERC20Extended(vault.asset()).balanceOf(account),
            cash: vault.cash()
        });
        uint256 initial_debt = position.debt;
        uint256 initial_shares = position.shares;
        for (uint256 i; i < items.length; i++) {
            bytes memory call_data = items[i].data;
            bytes4 selector = bytes4(call_data);
            bytes memory args;
            assembly ("memory-safe") {
                args := add(call_data, 4)
                mstore(args, sub(mload(call_data), 4))
            }
            if (items[i].targetContract == address(evc)) {
                (, address target) = abi.decode(args, (address, address));
                if (selector == EVC_ENABLE_CONTROLLER) {
                    if (controller != address(0) && controller != target) return false;
                    controller = target;
                } else {
                    bool found;
                    for (uint256 j; j < count; j++) {
                        if (collaterals[j] == target) found = true;
                    }
                    if (!found) collaterals[count++] = target;
                }
            } else if (selector == EVAULT_DISABLE_CONTROLLER) {
                if (position.debt != 0) return false;
                if (controller == address(vault)) controller = address(0);
            } else {
                uint256 amount = abi.decode(args, (uint256));
                if (!_applyBatchAmount(position, selector, amount)) return false;
            }
        }
        if (controller == address(0)) return position.debt == 0;
        uint256 debt = controller == address(vault) ? position.debt : IEVault(controller).debtOf(account);
        if (debt == 0) return true;
        bool is_collateral;
        for (uint256 i; i < count; i++) {
            if (collaterals[i] == address(vault) && IEVault(controller).LTVLiquidation(address(vault)) > 0) {
                is_collateral = true;
            }
        }
        if (position.debt <= initial_debt && (!is_collateral || position.shares >= initial_shares)) return true;
        IPriceOracle oracle = IPriceOracle(IEVault(controller).oracle());
        address unit = IEVault(controller).unitOfAccount();
        address debt_asset = IEVault(controller).asset();
        uint256 liability = debt_asset == unit ? debt : oracle.getQuote(debt, debt_asset, unit);
        uint256 collateral_value;
        for (uint256 i; i < count; i++) {
            uint256 ltv = IEVault(controller).LTVLiquidation(collaterals[i]);
            if (ltv == 0) continue;
            uint256 shares =
                collaterals[i] == address(vault) ? position.shares : IEVault(collaterals[i]).balanceOf(account);
            if (shares != 0) collateral_value += Math.mulDiv(oracle.getQuote(shares, collaterals[i], unit), ltv, 1e4);
        }
        return liability <= Math.mulDiv(collateral_value, 1e18, MIN_HEALTH_FACTOR_WAD);
    }

    function _applyBatchAmount(BatchPosition memory position, bytes4 selector, uint256 amount)
        internal
        pure
        returns (bool)
    {
        if (selector == EVAULT_BORROW) {
            if (amount == type(uint256).max) amount = position.cash;
            if (amount > position.cash) return false;
            position.debt += amount;
            position.cash -= amount;
            position.wallet += amount;
        } else if (selector == EVAULT_REPAY) {
            if (amount == type(uint256).max) amount = position.debt;
            if (amount > position.debt || amount > position.wallet) return false;
            position.debt -= amount;
            position.cash += amount;
            position.wallet -= amount;
        } else if (selector == EVAULT_DEPOSIT) {
            if (amount == type(uint256).max) amount = position.wallet;
            if (amount > position.wallet) return false;
            uint256 shares = Math.mulDiv(amount, position.total_shares, position.total_assets);
            position.shares += shares;
            position.total_shares += shares;
            position.total_assets += amount;
            position.wallet -= amount;
            position.cash += amount;
        } else {
            uint256 shares;
            if (selector == EVAULT_REDEEM) {
                shares = amount == type(uint256).max ? position.shares : amount;
                amount = Math.mulDiv(shares, position.total_assets, position.total_shares);
            } else {
                shares = Math.mulDiv(amount, position.total_shares, position.total_assets, Math.Rounding.Ceil);
            }
            if (shares > position.shares || amount > position.cash) return false;
            position.shares -= shares;
            position.total_shares -= shares;
            position.total_assets -= amount;
            position.wallet += amount;
            position.cash -= amount;
        }
        return true;
    }

    /// @notice Reports the Protector's deposit and debt in the slot's vault, both in the vault asset; an empty slot or
    ///         an unaccounted asset reports nothing.
    /// @dev Deposit and debt are separate entries, so the Protector sees a gross debt.
    /// @param protector Protector whose position is reported.
    /// @param contract_index Reader slot of the vault, in the Euler lend range.
    /// @return report Up to two entries in asset units: deposit and debt.
    function addTokenBalances(ProtectorV2 protector, uint8 contract_index)
        external
        view
        returns (BalanceReport memory report)
    {
        report = newReport(2);

        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length == 0) return report;
        require(protocol_data.length == 32, "EULL: data");
        address vault = abi.decode(protocol_data, (address));
        require(vault != address(0), "EULL: vault");

        (IERC20Extended[] memory tokens,,) = protector.getTokensInfo(false, false, true);
        address protector_address = address(protector);

        IERC20Extended asset = IERC20Extended(IEVault(vault).asset());
        (bool found,) = findPriceSlot(protector, tokens, asset);
        if (!found) return report;

        uint256 share_balance = IEVault(vault).balanceOf(protector_address);
        if (share_balance > 0) {
            report.reportBalance(asset, IEVault(vault).convertToAssets(share_balance), false);
        }

        address debt_token = IEVault(vault).dToken();
        if (debt_token != address(0)) {
            report.reportBalance(asset, IERC20Extended(debt_token).balanceOf(protector_address), true);
        }
    }

    /// @notice Accepts a slot payload naming a vault that is in this chain's supply or borrow allow-list, was deployed
    ///         by the EVault factory, has an asset and a debt token, and that no other slot of the range already stores.
    /// @param protector Protector storing the payload.
    /// @param factory Euler EVault factory.
    /// @param contract_index Reader slot being written.
    /// @param range_start First slot of the Euler lend range.
    /// @param range_length Number of slots in the Euler lend range.
    /// @param data Payload to store, abi.encode(address vault).
    /// @return True if the payload may be stored.
    function isVaultAllowed(
        ProtectorV2 protector,
        IEulerFactory factory,
        uint8 contract_index,
        uint8 range_start,
        uint8 range_length,
        bytes calldata data
    ) external view returns (bool) {
        if (data.length != 32) return false;
        if (!_isUniqueInRange(protector, contract_index, range_start, range_length, data)) return false;

        address vault = abi.decode(data, (address));
        if (vault == address(0) || address(factory) == address(0)) return false;
        if (!_isAllowedSupplyVault(vault) && !_isAllowedBorrowVault(vault)) return false;

        try factory.isProxy(vault) returns (bool ok) {
            if (!ok) return false;
        } catch {
            return false;
        }

        address asset;
        try IEVault(vault).asset() returns (address _asset) {
            asset = _asset;
        } catch {
            return false;
        }
        if (asset == address(0)) return false;

        try IEVault(vault).dToken() returns (address debt_token) {
            if (debt_token == address(0)) return false;
        } catch {
            return false;
        }

        return true;
    }

    /// @notice Allows a batch item that sends no value and is either an EVC call or a call to the slot's vault.
    /// @dev EVC calls: enableCollateral for a supply allow-listed vault or enableController for a borrow allow-listed
    ///      vault, always for the Protector's account. These may name any allow-listed vault, not only the slot's.
    ///      Vault calls run on the Protector's account: deposit, withdraw, redeem on a supply vault with the Protector
    ///      as receiver and owner; borrow and repay on a borrow vault with the Protector as receiver or debt owner;
    ///      disableController on a borrow vault.
    /// @param item EVC batch item.
    /// @param protector_address Protector executing the batch.
    /// @param evc Ethereum Vault Connector.
    /// @param vault Slot's vault.
    /// @return True if the item is allowed.
    function _isAllowedBatchItem(IEVC.BatchItem memory item, address protector_address, address evc, address vault)
        internal
        view
        returns (bool)
    {
        if (item.value != 0) return false;

        bytes memory call_data = bytes.concat(item.data);
        if (call_data.length < 4) return false;

        bytes4 selector;
        bytes memory args;
        assembly {
            selector := mload(add(call_data, 0x20))
            args := add(call_data, 4)
            mstore(args, sub(mload(call_data), 4))
        }

        if (item.targetContract == evc) {
            if (item.onBehalfOfAccount != address(0)) return false;
            if (selector != EVC_ENABLE_COLLATERAL && selector != EVC_ENABLE_CONTROLLER) return false;
            if (args.length != 64) return false;
            (address account, address target_vault) = abi.decode(args, (address, address));
            if (account != protector_address) return false;
            return selector == EVC_ENABLE_COLLATERAL
                ? _isAllowedSupplyVault(target_vault)
                : _isAllowedBorrowVault(target_vault);
        }

        if (item.targetContract != vault) return false;
        if (item.onBehalfOfAccount != protector_address) return false;

        // Supply-side vault calls: deposit / withdraw / redeem. Target must be in the supply allow-list.
        if (selector == EVAULT_DEPOSIT) {
            if (!_isAllowedSupplyVault(item.targetContract)) return false;
            if (args.length != 64) return false;
            (, address receiver) = abi.decode(args, (uint256, address));
            return receiver == protector_address;
        }
        if (selector == EVAULT_WITHDRAW || selector == EVAULT_REDEEM) {
            if (!_isAllowedSupplyVault(item.targetContract)) return false;
            if (args.length != 96) return false;
            (, address receiver, address owner) = abi.decode(args, (uint256, address, address));
            return receiver == protector_address && owner == protector_address;
        }
        // Borrow-side vault calls: borrow / repay / disableController. Target must be in the borrow allow-list.
        if (selector == EVAULT_BORROW || selector == EVAULT_REPAY) {
            if (!_isAllowedBorrowVault(item.targetContract)) return false;
            if (args.length != 64) return false;
            (, address recipient) = abi.decode(args, (uint256, address));
            return recipient == protector_address;
        }
        if (selector == EVAULT_DISABLE_CONTROLLER) {
            if (!_isAllowedBorrowVault(item.targetContract)) return false;
            return args.length == 0;
        }

        return false;
    }

    /// @notice Returns the EVaults allowed for supply on a chain.
    /// @param chainId Chain to list the vaults for.
    /// @return Allowed supply vault addresses.
    function getAllowedSupplyVaults(uint256 chainId) external pure returns (address[] memory) {
        return _allowedSupplyVaults(chainId);
    }

    /// @notice Returns the EVaults allowed for borrowing on a chain.
    /// @param chainId Chain to list the vaults for.
    /// @return Allowed borrow vault addresses.
    function getAllowedBorrowVaults(uint256 chainId) external pure returns (address[] memory) {
        return _allowedBorrowVaults(chainId);
    }

    /// @notice True if the vault is in this chain's supply allow-list.
    /// @param vault Vault to check.
    /// @return True if the vault is allowed for supply.
    function _isAllowedSupplyVault(address vault) private view returns (bool) {
        address[] memory list = _allowedSupplyVaults(block.chainid);
        for (uint256 i; i < list.length; i++) {
            if (list[i] == vault) return true;
        }
        return false;
    }

    /// @notice True if the vault is in this chain's borrow allow-list.
    /// @param vault Vault to check.
    /// @return True if the vault is allowed for borrowing.
    function _isAllowedBorrowVault(address vault) private view returns (bool) {
        address[] memory list = _allowedBorrowVaults(block.chainid);
        for (uint256 i; i < list.length; i++) {
            if (list[i] == vault) return true;
        }
        return false;
    }

    /// @notice Supply allow-list of EVaults by chain: Ethereum, Base and Arbitrum; empty elsewhere.
    /// @param chainId Chain to list the vaults for.
    /// @return list Allowed supply vault addresses.
    function _allowedSupplyVaults(uint256 chainId) private pure returns (address[] memory list) {
        if (chainId == 1) {
            list = new address[](21);
            list[0] = 0xba98fC35C9dfd69178AD5dcE9FA29c64554783b5;
            list[1] = 0xAB2726DAf820Aa9270D14Db9B18c8d187cbF2f30;
            list[2] = 0xaF5372792a29dC6b296d6FFD4AA3386aff8f9BB2;
            list[3] = 0x9bD52F2805c6aF014132874124686e7b248c2Cbb;
            list[4] = 0x63bA834bFf27Dd1d80533a56cA27Aa058AAA1130;
            list[5] = 0x660750B98c3a53DD1303f2e43F543eF037d3F625;
            list[6] = 0xdB6165bd1F90cb507F30AbDb42c4596CE4D894f4;
            list[7] = 0xE1d2a34e34039711a655aC06Bc1dba6F7ab786B3;
            list[8] = 0x4BC68f0CC010A0BedA0E3f63CfBEcDee5Ad55A18;
            list[9] = 0x56B829e465170c3aCcAd33a3E0512b239b202242;
            list[10] = 0xCee57C0F5060063F6875CFF54225F814Db604150;
            list[11] = 0x0f3CC0aF08538A9ec551aF53e4F0a19fD7273ed9;
            list[12] = 0xfCF0461DD3E6Aa8Eb3fE45D87f20D44A7115EA97;
            list[13] = 0xe1Ce9AF672f8854845E5474400B6ddC7AE458a10;
            list[14] = 0x2daCa71Cb58285212Dc05D65Cfd4f59A82BC4cF6;
            list[15] = 0xe0a80d35bB6618CBA260120b279d357978c42BCE;
            list[16] = 0x797DD80692c3b2dAdabCe8e30C07fDE5307D48a9;
            list[17] = 0xbC4B4AC47582c3E38Ce5940B80Da65401F4628f1;
            list[18] = 0x328646cdfBaD730432620d845B8F5A2f7D786C01;
            list[19] = 0x313603FA690301b0CaeEf8069c065862f9162162;
            list[20] = 0xD8b27CF359b7D15710a5BE299AF6e7Bf904984C2;
        } else if (chainId == 8453) {
            list = new address[](10);
            list[0] = 0xDc4eFB20ce286B421F6361734a2A006a1f24Af8D;
            list[1] = 0x859160DB5841E5cfB8D3f144C6b3381A85A4b410;
            list[2] = 0x0A1a3b5f2041F33522C4efc754a7D096f880eE16;
            list[3] = 0x6d6021ff46b0d4B800c210Aab3aD10B9E3E53113;
            list[4] = 0xd4A805261B28f375fc9c3d89EcD2C952Cd130d14;
            list[5] = 0x358f25F82644eaBb441d0df4AF8746614fb9ea49;
            list[6] = 0x3f0d3Fd87A42BDaa3dfCC13ADA42eA922e638a7A;
            list[7] = 0x7b181d6509DEabfbd1A23aF1E65fD46E89572609;
            list[8] = 0x60C61a47804283a514bFCDF163138b7528720D0F;
            list[9] = 0x882018411Bc4A020A879CEE183441fC9fa5D7f8B;
        } else if (chainId == 42161) {
            list = new address[](2);
            list[0] = 0xEE074ceB44adA094391B9C71A7Fb8ba6962D492c;
            list[1] = 0x44C10DA836d2aBe881b77bbB0b3DCE5f85C0C1Cc;
        } else {
            list = new address[](0);
        }
    }

    /// @notice Borrow allow-list of EVaults by chain: Ethereum, Arbitrum and Base; empty elsewhere.
    /// @param chainId Chain to list the vaults for.
    /// @return list Allowed borrow vault addresses.
    function _allowedBorrowVaults(uint256 chainId) private pure returns (address[] memory list) {
        if (chainId == 1) {
            list = new address[](10);
            list[0] = 0xAB2726DAf820Aa9270D14Db9B18c8d187cbF2f30;
            list[1] = 0xba98fC35C9dfd69178AD5dcE9FA29c64554783b5;
            list[2] = 0x9bD52F2805c6aF014132874124686e7b248c2Cbb;
            list[3] = 0xaF5372792a29dC6b296d6FFD4AA3386aff8f9BB2;
            list[4] = 0x63bA834bFf27Dd1d80533a56cA27Aa058AAA1130;
            list[5] = 0xe0a80d35bB6618CBA260120b279d357978c42BCE;
            list[6] = 0x2daCa71Cb58285212Dc05D65Cfd4f59A82BC4cF6;
            list[7] = 0x328646cdfBaD730432620d845B8F5A2f7D786C01;
            list[8] = 0xD8b27CF359b7D15710a5BE299AF6e7Bf904984C2;
            list[9] = 0x313603FA690301b0CaeEf8069c065862f9162162;
        } else if (chainId == 42161) {
            list = new address[](1);
            list[0] = 0x44C10DA836d2aBe881b77bbB0b3DCE5f85C0C1Cc;
        } else if (chainId == 8453) {
            list = new address[](4);
            list[0] = 0xDc4eFB20ce286B421F6361734a2A006a1f24Af8D;
            list[1] = 0x882018411Bc4A020A879CEE183441fC9fa5D7f8B;
            list[2] = 0x859160DB5841E5cfB8D3f144C6b3381A85A4b410;
            list[3] = 0x0A1a3b5f2041F33522C4efc754a7D096f880eE16;
        } else {
            list = new address[](0);
        }
    }

    /// @notice True if no other slot of the range stores the same payload.
    /// @dev Two slots with the same vault would report the same position twice.
    /// @param protector Protector storing the payload.
    /// @param currentIndex Reader slot being written, skipped in the comparison.
    /// @param rangeStart First slot of the Euler lend range.
    /// @param rangeLength Number of slots in the Euler lend range.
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
        (IERC20Extended[] memory _basket, , ) = protector.getTokensInfo(false, false, true);
        (found, ) = findPriceSlot(protector, _basket, IERC20Extended(token));
    }
}
