// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtectorV2} from "../ProtectorV2.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {BalanceReport, newReport, findPriceSlot} from "./libraries/BalanceAccumulator.sol";
import {IMorphoVault} from "../interfaces/morpho/IMorphoVault.sol";
import {IVaultV2Factory} from "../interfaces/morpho/IVaultV2Factory.sol";
import {IMorphoAdapterRegistry} from "../interfaces/morpho/IMorphoAdapterRegistry.sol";

/// @notice Library that classifies Protector deposits into and withdrawals from Morpho Vault V2 vaults and reports
///         the Protector's vault shares in the vault asset.
/// @dev reader_data of a slot is abi.encode(address vault).
library MorphoEarnLibrary {
    /// @notice ERC-4626 calls allowed on the vault.
    bytes4 internal constant MORPHO_EARN_DEPOSIT = bytes4(keccak256("deposit(uint256,address)"));
    bytes4 internal constant MORPHO_EARN_WITHDRAW = bytes4(keccak256("withdraw(uint256,address,address)"));
    bytes4 internal constant MORPHO_EARN_REDEEM = bytes4(keccak256("redeem(uint256,address,address)"));

    /// @notice Vault V2 setter whose abdication fixes the adapter registry for good.
    bytes4 internal constant SET_ADAPTER_REGISTRY = bytes4(keccak256("setAdapterRegistry(address)"));

    /// @notice Sends deposit, withdraw and redeem to calldata verification when the slot holds a vault; anything else
    ///         is NOT_ALLOWED.
    /// @param protector Protector executing the action.
    /// @param selector First 4 bytes of the action calldata.
    /// @param contract_index Reader slot of the vault, in the Morpho earn range.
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
        address vault = abi.decode(protocol_data, (address));
        if (vault == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (selector == MORPHO_EARN_DEPOSIT || selector == MORPHO_EARN_WITHDRAW || selector == MORPHO_EARN_REDEEM) {
            return (ActionType.CALLDATA_VERIFICATION_NEEDED, vault, vault);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Validates calldata for Morpho Earn actions and ensures shares/assets stay on the Protector.
    /// @dev `receiver` and `owner` arguments must equal `address(protector)` so a malicious pilot cannot
    ///      drain assets within the per-action balance rounding tolerance. The vault address is loaded from
    ///      `reader_data[contract_index]` by the library itself — `ProdReader1` is a pure router.
    ///      The vault asset must be accounted and the calldata length exact.
    /// @param protector Protector executing the action.
    /// @param data Full action calldata, selector included.
    /// @param contract_index Reader slot of the vault, in the Morpho earn range.
    /// @return Action type, ALLOWED_WITH_BALANCE_ROUNDING or NOT_ALLOWED.
    /// @return Callee, the slot's vault; zero when not allowed.
    /// @return Approval receiver, the slot's vault; zero when not allowed.
    function getActionTypeByCalldata(ProtectorV2 protector, bytes calldata data, uint8 contract_index)
        external
        view
        returns (ActionType, address, address)
    {
        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
        address vault = abi.decode(protocol_data, (address));
        if (vault == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (!_isAccountedToken(protector, IMorphoVault(vault).asset())) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }

        if (data.length < 4) return (ActionType.NOT_ALLOWED, address(0), address(0));
        bytes4 selector = bytes4(data[0:4]);

        if (selector == MORPHO_EARN_DEPOSIT) {
            if (data.length != 68) return (ActionType.NOT_ALLOWED, address(0), address(0));
            (, address receiver) = abi.decode(data[4:], (uint256, address));
            if (receiver != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, vault, vault);
        }

        if (selector == MORPHO_EARN_WITHDRAW || selector == MORPHO_EARN_REDEEM) {
            if (data.length != 100) return (ActionType.NOT_ALLOWED, address(0), address(0));
            (, address receiver, address owner) = abi.decode(data[4:], (uint256, address, address));
            if (receiver != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (owner != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, vault, vault);
        }

        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Reports the Protector's shares in the slot's vault converted to the vault asset; an empty slot or a
    ///         zero share balance reports nothing.
    /// @param protector Protector whose shares are reported.
    /// @param contract_index Reader slot of the vault, in the Morpho earn range.
    /// @return report At most one entry, in asset units.
    function addTokenBalances(ProtectorV2 protector, uint8 contract_index)
        external
        view
        returns (BalanceReport memory report)
    {
        report = newReport(1);

        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length == 0) return report;
        require(protocol_data.length == 32, "MRPH: data");
        address vault = abi.decode(protocol_data, (address));
        require(vault != address(0), "MRPH: vault");

        uint256 share_balance = IMorphoVault(vault).balanceOf(address(protector));
        if (share_balance == 0) return report;

        report.reportBalance(
            IERC20Extended(IMorphoVault(vault).asset()),
            IMorphoVault(vault).convertToAssets(share_balance),
            false
        );
    }

    /// @notice Accepts a slot payload naming a vault that is in this chain's allow-list, was created by the Vault V2
    ///         factory, has abdicated setAdapterRegistry, uses only adapters from its registry, has an asset, and
    ///         that no other slot of the range already stores.
    /// @dev Abdication means the curator can never switch to a registry with arbitrary adapters. The asset is not
    ///      required to be accounted here; actions on the slot are rejected until it is.
    /// @param protector Protector storing the payload.
    /// @param vault_v2_factory Morpho Vault V2 factory.
    /// @param contract_index Reader slot being written.
    /// @param range_start First slot of the Morpho earn range.
    /// @param range_length Number of slots in the Morpho earn range.
    /// @param data Payload to store, abi.encode(address vault).
    /// @return True if the payload may be stored.
    function isVaultAllowed(
        ProtectorV2 protector,
        IVaultV2Factory vault_v2_factory,
        uint8 contract_index,
        uint8 range_start,
        uint8 range_length,
        bytes calldata data
    ) external view returns (bool) {
        if (data.length != 32) return false;
        if (!_isUniqueInRange(protector, contract_index, range_start, range_length, data)) return false;

        address vault = abi.decode(data, (address));
        if (vault == address(0)) return false;
        if (!_isAllowedVault(vault)) return false;
        if (!vault_v2_factory.isVaultV2(vault)) return false;

        IMorphoAdapterRegistry adapter_registry = IMorphoAdapterRegistry(IMorphoVault(vault).adapterRegistry());
        if (address(adapter_registry) == address(0)) return false;
        if (!IMorphoVault(vault).abdicated(SET_ADAPTER_REGISTRY)) return false;

        uint256 adapters_length = IMorphoVault(vault).adaptersLength();
        for (uint256 i; i < adapters_length; i++) {
            if (!adapter_registry.isInRegistry(IMorphoVault(vault).adapters(i))) return false;
        }

        return IMorphoVault(vault).asset() != address(0);
    }

    /// @notice Returns the Morpho Vault V2 vaults allowed on a chain.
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

    /// @notice Allow-list of Morpho Vault V2 vaults by chain id: 1, 8453, 42161 and 4663; empty elsewhere.
    /// @param chainId Chain to list the vaults for.
    /// @return list Allowed vault addresses.
    function _allowedVaults(uint256 chainId) private pure returns (address[] memory list) {
        if (chainId == 1) {
            list = new address[](16);
            list[0] = 0xb576765fB15505433aF24FEe2c0325895C559FB2;
            list[1] = 0x6dC58a0FdfC8D694e571DC59B9A52EEEa780E6bf;
            list[2] = 0x8c106EEDAd96553e64287A5A6839c3Cc78afA3D0;
            list[3] = 0x23f5E9c35820f4baB695Ac1F19c203cC3f8e1e11;
            list[4] = 0xbeef088055857739C12CD3765F20b7679Def0f51;
            list[5] = 0xb0c424116172B55CbB6dD3136F5989F7959e5B91;
            list[6] = 0xbeef003C68896c7D2c3c60d363e8d71a49Ab2bf9;
            list[7] = 0xE15fcC81118895b67b6647BBd393182dF44E11E0;
            list[8] = 0x91600E31fBeDc72433d4a57F16639cfe661Be7d8;
            list[9] = 0x71ffB6a81786eC285D429d531Cf655107B9D878d;
            list[10] = 0xBEEfF0d672ab7F5018dFB614c93981045D4aA98a;
            list[11] = 0x5dc53a23AdC9f2Bed98de6F59F7F309a7c71FF2B;
            list[12] = 0xf3557AD5E984211ac8A0874A670344f2C3376471;
            list[13] = 0xbeef0046fcab1dE47E41fB75BB3dC4Dfc94108E3;
            list[14] = 0x56bfa6f53669B836D1E0Dfa5e99706b12c373ecf;
            list[15] = 0xBeefF08dF54897e7544aB01d0e86f013DA354111;
        } else if (chainId == 8453) {
            list = new address[](3);
            list[0] = 0xbeef0e0834849aCC03f0089F01f4F1Eeb06873C9;
            list[1] = 0x050cE30b927Da55177A4914EC73480238BAD56f0;
            list[2] = 0xbeef00f0A818894a2Cf111644A5098421611100E;
        } else if (chainId == 42161) {
            list = new address[](2);
            list[0] = 0x5837e4189819637853a357aF36650902347F5e73;
            list[1] = 0x610D151aE40662AE148cdBaaE1Ea5904b6AFAE78;
        } else if (chainId == 4663) {
            list = new address[](1);
            list[0] = 0xBeEff033F34C046626B8D0A041844C5d1A5409dd;
        } else {
            list = new address[](0);
        }
    }

    /// @notice True if no other slot of the range stores the same payload.
    /// @dev Two slots with the same vault would report the same position twice.
    /// @param protector Protector storing the payload.
    /// @param currentIndex Reader slot being written, skipped in the comparison.
    /// @param rangeStart First slot of the Morpho earn range.
    /// @param rangeLength Number of slots in the Morpho earn range.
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
