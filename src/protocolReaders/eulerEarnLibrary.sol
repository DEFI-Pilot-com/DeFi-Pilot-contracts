// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtectorV2} from "../ProtectorV2.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {BalanceReport, newReport, findPriceSlot} from "./libraries/BalanceAccumulator.sol";
import {IEVault} from "../interfaces/euler/IEVault.sol";
import {IEVC} from "../interfaces/euler/IEVC.sol";
import {IEulerEarnFactory} from "../interfaces/euler/IEulerEarnFactory.sol";

/// @notice Library that classifies Protector deposits into and withdrawals from Euler Earn vaults and reports the
///         Protector's vault shares in the vault asset.
/// @dev reader_data of a slot is abi.encode(address vault). Every action is an EVC batch whose items all call the
///      slot's vault on the Protector's own account. The asset is pulled by the vault, so approvals go to it.
library EulerEarnLibrary {
    /// @notice EVC batch selector: the only top-level call this library allows.
    bytes4 internal constant EVC_BATCH = IEVC.batch.selector;

    /// @notice ERC-4626 calls allowed inside the batch.
    bytes4 internal constant EVAULT_DEPOSIT = IEVault.deposit.selector;
    bytes4 internal constant EVAULT_WITHDRAW = IEVault.withdraw.selector;
    bytes4 internal constant EVAULT_REDEEM = IEVault.redeem.selector;

    /// @notice Sends an EVC batch to calldata verification when the slot holds a vault; anything else is NOT_ALLOWED.
    /// @param protector Protector executing the action.
    /// @param selector First 4 bytes of the action calldata.
    /// @param evc Ethereum Vault Connector.
    /// @param contract_index Reader slot of the vault, in the Euler Earn range.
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

    /// @notice Validates an EVC batch: at least one item, the vault asset is accounted, and every item is an allowed
    ///         deposit, withdraw or redeem on the slot's vault for the Protector.
    /// @param protector Protector executing the action.
    /// @param data Full action calldata, selector included.
    /// @param contract_index Reader slot of the vault, in the Euler Earn range.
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
        if (!_isAccountedToken(protector, IEVault(vault).asset())) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }

        address protector_address = address(protector);
        for (uint256 i; i < items.length; i++) {
            if (!_isAllowedBatchItem(items[i], protector_address, vault)) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
        }
        return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, evc, vault);
    }

    /// @notice Reports the Protector's shares in the slot's vault converted to the vault asset; an empty slot or a
    ///         zero share balance reports nothing.
    /// @param protector Protector whose shares are reported.
    /// @param contract_index Reader slot of the vault, in the Euler Earn range.
    /// @return report At most one entry, in asset units.
    function addTokenBalances(ProtectorV2 protector, uint8 contract_index)
        external
        view
        returns (BalanceReport memory report)
    {
        report = newReport(1);

        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length == 0) return report;
        require(protocol_data.length == 32, "EULE: data");
        address vault = abi.decode(protocol_data, (address));
        require(vault != address(0), "EULE: vault");

        uint256 share_balance = IEVault(vault).balanceOf(address(protector));
        if (share_balance == 0) return report;

        report.reportBalance(
            IERC20Extended(IEVault(vault).asset()), IEVault(vault).convertToAssets(share_balance), false
        );
    }

    /// @notice Accepts a slot payload naming a vault that is in this chain's allow-list, was deployed by the Euler
    ///         Earn factory, has an asset, and that no other slot of the range already stores.
    /// @param protector Protector storing the payload.
    /// @param factory Euler Earn factory.
    /// @param contract_index Reader slot being written.
    /// @param range_start First slot of the Euler Earn range.
    /// @param range_length Number of slots in the Euler Earn range.
    /// @param data Payload to store, abi.encode(address vault).
    /// @return True if the payload may be stored.
    function isVaultAllowed(
        ProtectorV2 protector,
        IEulerEarnFactory factory,
        uint8 contract_index,
        uint8 range_start,
        uint8 range_length,
        bytes calldata data
    ) external view returns (bool) {
        if (data.length != 32) return false;
        if (!_isUniqueInRange(protector, contract_index, range_start, range_length, data)) return false;

        address vault = abi.decode(data, (address));
        if (vault == address(0) || address(factory) == address(0)) return false;
        if (!_isAllowedVault(vault)) return false;

        try factory.isVault(vault) returns (bool ok) {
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

        return true;
    }

    /// @notice Allows a batch item only if it sends no value, targets the slot's vault on the Protector's account,
    ///         and is deposit with the Protector as receiver, or withdraw / redeem with the Protector as receiver
    ///         and owner, with the exact argument length.
    /// @param item EVC batch item.
    /// @param protector_address Protector executing the batch.
    /// @param vault Slot's vault.
    /// @return True if the item is allowed.
    function _isAllowedBatchItem(IEVC.BatchItem memory item, address protector_address, address vault)
        internal
        pure
        returns (bool)
    {
        if (item.value != 0) return false;
        if (item.targetContract != vault) return false;
        if (item.onBehalfOfAccount != protector_address) return false;

        bytes memory call_data = item.data;
        if (call_data.length < 4) return false;

        bytes4 selector;
        bytes memory args;
        assembly {
            selector := mload(add(call_data, 0x20))
            args := add(call_data, 4)
            mstore(args, sub(mload(call_data), 4))
        }

        if (selector == EVAULT_DEPOSIT) {
            if (args.length != 64) return false;
            (, address receiver) = abi.decode(args, (uint256, address));
            return receiver == protector_address;
        }
        if (selector == EVAULT_WITHDRAW || selector == EVAULT_REDEEM) {
            if (args.length != 96) return false;
            (, address receiver, address owner) = abi.decode(args, (uint256, address, address));
            return receiver == protector_address && owner == protector_address;
        }
        return false;
    }

    /// @notice Returns the Euler Earn vaults allowed on a chain.
    /// @param chainId Chain to list the vaults for.
    /// @return Allowed vault addresses.
    function getAllowedVaults(uint256 chainId) external pure returns (address[] memory) {
        return _allowedVaults(chainId);
    }

    /// @notice True if the vault is in this chain's allow-list.
    /// @param vault Vault to check.
    /// @return True if the vault is allowed.
    function _isAllowedVault(address vault) private view returns (bool) {
        address[] memory list = _allowedVaults(block.chainid);
        for (uint256 i; i < list.length; i++) {
            if (list[i] == vault) return true;
        }
        return false;
    }

    /// @notice Allow-list of Euler Earn vaults by chain.
    /// @dev Empty on every chain: no Euler Earn vault can be activated yet.
    /// @param chainId Chain to list the vaults for.
    /// @return list Allowed vault addresses.
    function _allowedVaults(uint256 chainId) private pure returns (address[] memory list) {
        if (chainId == 42161) {
            list = new address[](0);
        } else {
            list = new address[](0);
        }
    }

    /// @notice True if no other slot of the range stores the same payload.
    /// @dev Two slots with the same vault would report the same position twice.
    /// @param protector Protector storing the payload.
    /// @param currentIndex Reader slot being written, skipped in the comparison.
    /// @param rangeStart First slot of the Euler Earn range.
    /// @param rangeLength Number of slots in the Euler Earn range.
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
