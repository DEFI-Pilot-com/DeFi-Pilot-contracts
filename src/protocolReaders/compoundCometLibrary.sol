// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtectorV2} from "../ProtectorV2.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {BalanceReport, newReport, findPriceSlot} from "./libraries/BalanceAccumulator.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IComet} from "../interfaces/compound/IComet.sol";
import {IAssetList, AssetInfo} from "../interfaces/compound/IAssetList.sol";
import {ICompoundConfigurator, CompoundConfiguration} from "../interfaces/compound/ICompoundConfigurator.sol";

/// @notice Library that classifies Protector interactions with Compound III (Comet) markets and reports the
///         Protector's position in them: collateral, base token supply and base token debt.
/// @dev reader_data of a slot is abi.encode(address comet). Comet credits and pays msg.sender, so supply and
///      withdraw always act on the Protector's own account and need no recipient check. Withdrawing more base
///      token than is supplied opens a borrow.
library CompoundCometLibrary {
    uint256 internal constant MIN_HEALTH_FACTOR_WAD = 1.05e18;

    bytes4 internal constant COMPOUND_SUPPLY = bytes4(keccak256("supply(address,uint256)"));
    bytes4 internal constant COMPOUND_WITHDRAW = bytes4(keccak256("withdraw(address,uint256)"));

    /// @notice Sends supply and withdraw to calldata verification when the slot holds a Comet; anything else is
    ///         NOT_ALLOWED.
    /// @param protector Protector executing the action.
    /// @param selector First 4 bytes of the action calldata.
    /// @param contract_index Reader slot of the Comet, in the Compound range.
    /// @return Action type.
    /// @return Callee, the slot's Comet; zero when not allowed.
    /// @return Approval receiver, the slot's Comet; zero when not allowed.
    function getActionTypeBySelector(ProtectorV2 protector, bytes4 selector, uint8 contract_index)
        external
        view
        returns (ActionType, address, address)
    {
        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
        address comet = abi.decode(protocol_data, (address));
        if (comet == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (selector == COMPOUND_SUPPLY || selector == COMPOUND_WITHDRAW) {
            return (ActionType.CALLDATA_VERIFICATION_NEEDED, comet, comet);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Validates supply(asset, amount) and withdraw(asset, amount) on the slot's Comet: exact calldata
    ///         length and an accounted asset.
    /// @dev The asset may be the base token or any collateral; for the base token, withdraw beyond the supplied
    ///      amount borrows.
    /// @param protector Protector executing the action.
    /// @param data Full action calldata, selector included.
    /// @param contract_index Reader slot of the Comet, in the Compound range.
    /// @return Action type, ALLOWED_WITH_BALANCE_ROUNDING or NOT_ALLOWED.
    /// @return Callee, the slot's Comet; zero when not allowed.
    /// @return Approval receiver, the slot's Comet; zero when not allowed.
    function getActionTypeByCalldata(ProtectorV2 protector, bytes calldata data, uint8 contract_index)
        external
        view
        returns (ActionType, address, address)
    {
        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
        address comet = abi.decode(protocol_data, (address));
        if (comet == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));

        if (data.length != 4 + 2 * 32) return (ActionType.NOT_ALLOWED, address(0), address(0));

        bytes4 selector = bytes4(data[0:4]);
        if (selector != COMPOUND_SUPPLY && selector != COMPOUND_WITHDRAW) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }
        (address asset, uint256 amount) = abi.decode(data[4:], (address, uint256));
        if (!_isAccountedToken(protector, asset)) return (ActionType.NOT_ALLOWED, address(0), address(0));

        if (selector == COMPOUND_WITHDRAW && !_isHealthyAfter(IComet(comet), address(protector), asset, amount)) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }
        return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, comet, comet);
    }

    function _isHealthyAfter(IComet comet, address account, address asset, uint256 amount)
        internal
        view
        returns (bool)
    {
        address base = comet.baseToken();
        uint256 debt = comet.borrowBalanceOf(account);
        if (asset == base) {
            uint256 supplied = comet.balanceOf(account);
            if (amount == type(uint256).max || amount <= supplied) return true;
            debt += amount - supplied;
            IComet.TotalsBasic memory totals = comet.totalsBasic();
            uint256 index = uint256(totals.baseBorrowIndex);
            index += Math.mulDiv(
                index,
                uint256(comet.getBorrowRate(comet.getUtilization())) * (block.timestamp - totals.lastAccrualTime),
                1e18
            );
            debt = Math.mulDiv(Math.mulDiv(debt, 1e15, index, Math.Rounding.Ceil), index, 1e15);
        }
        if (debt == 0) return true;
        uint256 collateral_value;
        for (uint8 i; i < comet.numAssets(); i++) {
            AssetInfo memory info = comet.getAssetInfo(i);
            uint256 balance = comet.collateralBalanceOf(account, info.asset);
            if (info.asset == asset) {
                if (amount > balance) return false;
                balance -= amount;
            }
            if (balance == 0 || info.liquidateCollateralFactor == 0) continue;
            collateral_value += Math.mulDiv(
                Math.mulDiv(balance, comet.getPrice(info.priceFeed), info.scale), info.liquidateCollateralFactor, 1e18
            );
        }
        uint256 debt_value =
            Math.mulDiv(debt, comet.getPrice(comet.baseTokenPriceFeed()), comet.baseScale(), Math.Rounding.Ceil);
        return debt_value <= Math.mulDiv(collateral_value, 1e18, MIN_HEALTH_FACTOR_WAD);
    }

    /// @notice Reports the Protector's position in the slot's Comet; an empty slot reports nothing.
    /// @param protector Protector whose position is reported.
    /// @param contract_index Reader slot of the Comet, in the Compound range.
    /// @return report Collateral, base supply and base debt entries in token units.
    function addTokenBalances(ProtectorV2 protector, uint8 contract_index)
        external
        view
        returns (BalanceReport memory report)
    {
        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length == 0) return newReport(0);
        require(protocol_data.length == 32, "CMT: data");
        address comet = abi.decode(protocol_data, (address));
        require(comet != address(0), "CMT: comet");

        return _addTokenBalancesForComet(protector, comet);
    }

    /// @notice Accepts a slot payload naming a Comet known to the Compound configurator whose base token is
    ///         accounted, and that no other slot of the range already stores.
    /// @dev Two slots with the same Comet would report the same position twice.
    /// @param protector Protector storing the payload.
    /// @param compound_configurator Compound configurator used to recognise genuine Comets.
    /// @param contract_index Reader slot being written.
    /// @param range_start First slot of the Compound range.
    /// @param range_length Number of slots in the Compound range.
    /// @param data Payload to store, abi.encode(address comet).
    /// @return True if the payload may be stored.
    function isCometAllowed(
        ProtectorV2 protector,
        ICompoundConfigurator compound_configurator,
        uint8 contract_index,
        uint8 range_start,
        uint8 range_length,
        bytes calldata data
    ) external view returns (bool) {
        if (data.length != 32) return false;
        if (!_isUniqueInRange(protector, contract_index, range_start, range_length, data)) return false;

        address comet_address = abi.decode(data, (address));
        if (comet_address == address(0)) return false;

        try compound_configurator.getConfiguration(comet_address) returns (CompoundConfiguration memory configuration) {
            return _isAccountedToken(protector, configuration.baseToken);
        } catch {
            return false;
        }
    }

    /// @notice Reports every collateral balance of the Protector in the Comet, then its base token supply and debt.
    /// @dev Collateral in a token the balance accumulator does not account is dropped there. The base
    ///      token is reported only if it is accounted, so its debt never reaches the accumulator unaccounted.
    /// @param protector Protector whose position is reported.
    /// @param comet_address Comet market.
    /// @return report Up to number of collateral assets + 2 entries in token units.
    function _addTokenBalancesForComet(ProtectorV2 protector, address comet_address)
        internal
        view
        returns (BalanceReport memory report)
    {
        IComet comet = IComet(comet_address);
        IAssetList asset_list = IAssetList(comet.assetList());
        uint8 assets_count = asset_list.numAssets();
        (IERC20Extended[] memory tokens,,) = protector.getTokensInfo(false, false, true);
        address protector_address = address(protector);

        report = newReport(uint256(assets_count) + 2);

        for (uint8 i; i < assets_count; i++) {
            AssetInfo memory asset_info = asset_list.getAssetInfo(i);
            report.reportBalance(
                IERC20Extended(asset_info.asset),
                comet.collateralBalanceOf(protector_address, asset_info.asset),
                false
            );
        }

        IERC20Extended base_token = IERC20Extended(comet.baseToken());
        (bool found_base,) = findPriceSlot(protector, tokens, base_token);
        if (!found_base) return report;

        report.reportBalance(base_token, comet.balanceOf(protector_address), false);
        report.reportBalance(base_token, comet.borrowBalanceOf(protector_address), true);
    }

    /// @notice True if no other slot of the range stores the same payload.
    /// @param protector Protector storing the payload.
    /// @param currentIndex Reader slot being written, skipped in the comparison.
    /// @param rangeStart First slot of the Compound range.
    /// @param rangeLength Number of slots in the Compound range.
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
