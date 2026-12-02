// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtectorV2} from "../ProtectorV2.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {BalanceReport, newReport, findPriceSlot} from "./libraries/BalanceAccumulator.sol";
import {IFToken} from "../interfaces/fluid/IFToken.sol";
import {IFluidLendingResolver} from "../interfaces/fluid/IFluidLendingResolver.sol";

/// @notice Library that classifies Protector deposits into and withdrawals from Fluid lending fTokens and reports
///         the Protector's fToken shares in the underlying asset.
/// @dev reader_data of a slot is abi.encode(address ftoken).
library FluidFTokenLibrary {
    /// @notice fToken calls with a slippage argument: deposit and withdraw of the ERC20 asset, and their native ETH
    ///         variants.
    bytes4 internal constant FTOKEN_DEPOSIT = bytes4(keccak256("deposit(uint256,address,uint256)"));
    bytes4 internal constant FTOKEN_WITHDRAW = bytes4(keccak256("withdraw(uint256,address,address,uint256)"));
    bytes4 internal constant FTOKEN_DEPOSIT_NATIVE = bytes4(keccak256("depositNative(address,uint256)"));
    bytes4 internal constant FTOKEN_WITHDRAW_NATIVE =
        bytes4(keccak256("withdrawNative(uint256,address,address,uint256)"));

    /// @notice Sends the four fToken selectors to calldata verification when the slot holds an fToken; anything else
    ///         is NOT_ALLOWED.
    /// @param protector Protector executing the action.
    /// @param selector First 4 bytes of the action calldata.
    /// @param contract_index Reader slot of the fToken, in the Fluid fToken range.
    /// @return Action type.
    /// @return Callee, the slot's fToken; zero when not allowed.
    /// @return Approval receiver, the slot's fToken; zero when not allowed.
    function getActionTypeBySelector(ProtectorV2 protector, bytes4 selector, uint8 contract_index)
        external
        view
        returns (ActionType, address, address)
    {
        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
        address ftoken = abi.decode(protocol_data, (address));
        if (ftoken == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));

        if (
            selector == FTOKEN_DEPOSIT || selector == FTOKEN_WITHDRAW || selector == FTOKEN_DEPOSIT_NATIVE
                || selector == FTOKEN_WITHDRAW_NATIVE
        ) {
            return (ActionType.CALLDATA_VERIFICATION_NEEDED, ftoken, ftoken);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Validates fToken calls: the fToken asset must be accounted, deposits must credit the Protector, and
    ///         withdrawals must burn the Protector's shares and pay the Protector.
    /// @dev Amounts and slippage arguments are not checked: the value change is bound by the Protector's rounding
    ///      limit: an fToken deposit or withdrawal changes value only by share rounding.
    /// @param protector Protector executing the action.
    /// @param data Full action calldata, selector included.
    /// @param contract_index Reader slot of the fToken, in the Fluid fToken range.
    /// @return Action type, ALLOWED_WITH_BALANCE_ROUNDING or NOT_ALLOWED.
    /// @return Callee, the slot's fToken; zero when not allowed.
    /// @return Approval receiver, the slot's fToken; zero when not allowed.
    function getActionTypeByCalldata(ProtectorV2 protector, bytes calldata data, uint8 contract_index)
        external
        view
        returns (ActionType, address, address)
    {
        if (data.length < 4) return (ActionType.NOT_ALLOWED, address(0), address(0));

        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
        address ftoken = abi.decode(protocol_data, (address));
        if (ftoken == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (!_isAccountedToken(protector, IFToken(ftoken).asset())) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }

        bytes4 selector = bytes4(data[0:4]);
        address protector_addr = address(protector);

        if (selector == FTOKEN_DEPOSIT) {
            (, address receiver,) = abi.decode(data[4:], (uint256, address, uint256));
            if (receiver != protector_addr) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, ftoken, ftoken);
        }

        if (selector == FTOKEN_DEPOSIT_NATIVE) {
            (address receiver,) = abi.decode(data[4:], (address, uint256));
            if (receiver != protector_addr) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, ftoken, ftoken);
        }

        if (selector == FTOKEN_WITHDRAW || selector == FTOKEN_WITHDRAW_NATIVE) {
            (, address receiver, address owner,) = abi.decode(data[4:], (uint256, address, address, uint256));
            if (receiver != protector_addr || owner != protector_addr) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, ftoken, ftoken);
        }

        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Reports the Protector's fToken shares converted to the underlying asset; an empty slot or a zero share
    ///         balance reports nothing.
    /// @param protector Protector whose shares are reported.
    /// @param contract_index Reader slot of the fToken, in the Fluid fToken range.
    /// @return report At most one entry, in asset units.
    function addTokenBalances(ProtectorV2 protector, uint8 contract_index)
        external
        view
        returns (BalanceReport memory report)
    {
        report = newReport(1);

        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length == 0) return report;
        require(protocol_data.length == 32, "FTKN: data");
        address ftoken = abi.decode(protocol_data, (address));
        require(ftoken != address(0), "FTKN: ftoken");

        uint256 share_balance = IFToken(ftoken).balanceOf(address(protector));
        if (share_balance == 0) return report;

        report.reportBalance(
            IERC20Extended(IFToken(ftoken).asset()), IFToken(ftoken).convertToAssets(share_balance), false
        );
    }

    /// @notice Accepts a slot payload naming an fToken listed by the Fluid lending resolver, with a non-zero asset, that no
    ///         other slot of the range already stores.
    /// @dev The asset is not required to be accounted here; actions on the slot are rejected until it is.
    /// @param protector Protector storing the payload.
    /// @param fluid_lending_resolver Fluid lending resolver that lists genuine fTokens.
    /// @param contract_index Reader slot being written.
    /// @param range_start First slot of the Fluid fToken range.
    /// @param range_length Number of slots in the Fluid fToken range.
    /// @param data Payload to store, abi.encode(address ftoken).
    /// @return True if the payload may be stored.
    function isFTokenAllowed(
        ProtectorV2 protector,
        IFluidLendingResolver fluid_lending_resolver,
        uint8 contract_index,
        uint8 range_start,
        uint8 range_length,
        bytes calldata data
    ) external view returns (bool) {
        if (data.length != 32) return false;
        if (!_isUniqueInRange(protector, contract_index, range_start, range_length, data)) return false;

        address ftoken = abi.decode(data, (address));
        if (ftoken == address(0) || address(fluid_lending_resolver) == address(0)) return false;

        bool ftoken_found;
        try fluid_lending_resolver.getAllFTokens() returns (address[] memory ftokens) {
            for (uint256 i; i < ftokens.length; i++) {
                if (ftokens[i] == ftoken) {
                    ftoken_found = true;
                    break;
                }
            }
        } catch {
            return false;
        }
        if (!ftoken_found) return false;

        address asset_address;
        try IFToken(ftoken).asset() returns (address asset) {
            asset_address = asset;
        } catch {
            return false;
        }
        if (asset_address == address(0)) return false;

        return true;
    }

    /// @notice True if no other slot of the range stores the same payload.
    /// @dev Two slots with the same fToken would report the same shares twice.
    /// @param protector Protector storing the payload.
    /// @param currentIndex Reader slot being written, skipped in the comparison.
    /// @param rangeStart First slot of the Fluid fToken range.
    /// @param rangeLength Number of slots in the Fluid fToken range.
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
