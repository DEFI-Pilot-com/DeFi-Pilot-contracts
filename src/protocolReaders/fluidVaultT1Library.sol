// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ActionType, ProtectorV2} from "../ProtectorV2.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {IERC721OwnerOf} from "../interfaces/IERC721OwnerOf.sol";
import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {BalanceReport, newReport, findPriceSlot} from "./libraries/BalanceAccumulator.sol";
import {IFluidLiquidityResolver, UserPosition, VaultEntireData} from "../interfaces/fluid/IFluidLiquidityResolver.sol";
import {FluidTickMath} from "./libraries/FluidTickMath.sol";
import {IFluidVaultT1} from "../interfaces/fluid/IFluidVaultT1.sol";
import {IFluidVaultResolver} from "../interfaces/fluid/IFluidVaultResolver.sol";

/// @notice Library that classifies Protector actions on Fluid T1 vaults (one collateral token, one debt token) and
///         reports the Protector's position NFT as collateral and gross debt.
/// @dev reader_data of a slot is abi.encode(address vault, uint256 nft_id). nft_id = 0 is an unbound slot that
///      reports nothing and allows only opening a new position; the minted NFT id is bound by writing the slot
///      again. The new position stays invisible to accounting until then, and balances are checked after every
///      action, so the value moved into it has to be covered by a donation. Smart collateral and smart debt vaults
///      (T2-T4) are rejected.
library FluidVaultT1Library {
    uint256 internal constant MIN_HEALTH_FACTOR_WAD = 1.05e18;

    /// @notice operate(nftId, newCol, newDebt, to): positive newCol deposits, negative withdraws; positive newDebt
    ///         borrows, negative repays; nftId = 0 opens a new position.
    bytes4 internal constant FLUID_T1_OPERATE = bytes4(keccak256("operate(uint256,int256,int256,address)"));
    /// @notice Fluid's placeholder for native ETH; it is accounted as the Protector's WETH.
    address internal constant NATIVE_TOKEN_ADDRESS = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    /// @notice Sends operate to calldata verification when the slot holds a vault; anything else is NOT_ALLOWED.
    /// @param protector Protector executing the action.
    /// @param selector First 4 bytes of the action calldata.
    /// @param contract_index Reader slot of the position, in the Fluid T1 range.
    /// @return Action type.
    /// @return Callee, the slot's vault; zero when not allowed.
    /// @return Approval receiver, the slot's vault; zero when not allowed.
    function getActionTypeBySelector(ProtectorV2 protector, bytes4 selector, uint8 contract_index)
        external
        view
        returns (ActionType, address, address)
    {
        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 64) return (ActionType.NOT_ALLOWED, address(0), address(0));
        (address vault,) = abi.decode(protocol_data, (address, uint256));
        if (selector == FLUID_T1_OPERATE && vault != address(0)) {
            return (ActionType.CALLDATA_VERIFICATION_NEEDED, vault, vault);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Validates operate on the slot's vault: withdrawn and borrowed funds go to the Protector; nftId = 0
    ///         opens a new position, any other nftId must be the slot's NFT, owned by the Protector, in this vault.
    /// @dev Borrowing and collateral withdrawal require a liquidation health factor of at least 1.05, except
    ///      combined repayment and withdrawal that does not worsen the liquidation tick. Opening a position is
    ///      allowed from any slot of the vault.
    /// @param protector Protector executing the action.
    /// @param fluid_vault_resolver Fluid vault resolver used to read the position.
    /// @param data Full action calldata, selector included.
    /// @param contract_index Reader slot of the position, in the Fluid T1 range.
    /// @return ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT for a new position, ALLOWED_WITH_BALANCE_ROUNDING for an
    ///         existing one, NOT_ALLOWED otherwise.
    /// @return Callee, the slot's vault; zero when not allowed.
    /// @return Approval receiver, the slot's vault; zero when not allowed.
    function getActionTypeByCalldata(
        ProtectorV2 protector,
        IFluidLiquidityResolver fluid_vault_resolver,
        bytes calldata data,
        uint8 contract_index
    ) external view returns (ActionType, address, address) {
        if (data.length < 4) return (ActionType.NOT_ALLOWED, address(0), address(0));

        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 64) return (ActionType.NOT_ALLOWED, address(0), address(0));
        (address vault, uint256 slot_nft_id) = abi.decode(protocol_data, (address, uint256));
        if (vault == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));

        bytes4 selector = bytes4(data[0:4]);
        if (selector != FLUID_T1_OPERATE) return (ActionType.NOT_ALLOWED, address(0), address(0));

        (uint256 nftId, int256 new_col, int256 new_debt, address to) =
            abi.decode(data[4:], (uint256, int256, int256, address));
        if (to != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));

        if (nftId != 0) {
            if (slot_nft_id != nftId) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (new_col >= 0 && new_debt <= 0) {
                IFluidVaultResolver resolver = IFluidVaultResolver(address(fluid_vault_resolver));
                if (resolver.vaultByNftId(nftId) != vault) return (ActionType.NOT_ALLOWED, address(0), address(0));
                if (IERC721OwnerOf(resolver.FACTORY()).ownerOf(nftId) != address(protector)) {
                    return (ActionType.NOT_ALLOWED, address(0), address(0));
                }
                return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, vault, vault);
            }
            try fluid_vault_resolver.positionByNftId(nftId) returns (
                UserPosition memory position, VaultEntireData memory vault_data
            ) {
                if (position.owner != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
                if (vault_data.vault != vault) return (ActionType.NOT_ALLOWED, address(0), address(0));
                if (
                    (new_col < 0 || new_debt > 0)
                        && !_isHealthyAfter(fluid_vault_resolver, position, vault_data, new_col, new_debt)
                ) {
                    return (ActionType.NOT_ALLOWED, address(0), address(0));
                }
            } catch {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
        }

        if (nftId == 0 && (new_col < 0 || new_debt > 0)) {
            VaultEntireData memory vault_data =
                IFluidVaultResolver(address(fluid_vault_resolver)).getVaultEntireData(vault);
            UserPosition memory position;
            if (!_isHealthyAfter(fluid_vault_resolver, position, vault_data, new_col, new_debt)) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
        }
        return nftId == 0
            ? (ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, vault, vault)
            : (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, vault, vault);
    }

    function _isHealthyAfter(
        IFluidLiquidityResolver fluid_vault_resolver,
        UserPosition memory position,
        VaultEntireData memory vault_data,
        int256 new_col,
        int256 new_debt
    ) internal view returns (bool) {
        if (new_debt == type(int256).min) return true;
        uint256 supply_price = vault_data.exchangePricesAndRates.vaultSupplyExchangePrice;
        uint256 borrow_price = vault_data.exchangePricesAndRates.vaultBorrowExchangePrice;
        uint256 collateral;
        uint256 debt;
        int256 initial_tick = type(int256).min;
        if (position.nftId != 0) {
            IFluidVaultResolver resolver = IFluidVaultResolver(address(fluid_vault_resolver));
            uint256 packed_position = resolver.getPositionDataRaw(vault_data.vault, position.nftId);
            uint256 collateral_encoding = (packed_position >> 45) & type(uint64).max;
            collateral = (collateral_encoding >> 8) << (collateral_encoding & 0xff);
            if ((packed_position & 1) == 0) {
                int256 tick = int256((packed_position >> 2) & ((1 << 19) - 1));
                if ((packed_position & 2) == 0) tick = -tick;
                initial_tick = tick;
                uint256 debt_collateral = collateral + (uint256(1) << (collateral_encoding & 0xff));
                debt = Math.mulDiv(FluidTickMath.getRatioAtTick(tick), debt_collateral, 1 << 96) + 1;
                if (position.isLiquidated) {
                    (initial_tick, debt, collateral,,) = IFluidVaultT1(vault_data.vault).fetchLatestPosition(
                        tick,
                        (packed_position >> 21) & ((1 << 24) - 1),
                        debt,
                        resolver.getTickDataRaw(vault_data.vault, tick)
                    );
                }
                uint256 dust_encoding = (packed_position >> 109) & type(uint64).max;
                uint256 dust_debt = (dust_encoding >> 8) << (dust_encoding & 0xff);
                if (debt > dust_debt) {
                    debt -= dust_debt;
                } else {
                    debt = 0;
                    if (position.isLiquidated) collateral = 0;
                }
            }
        }
        if (debt == 0 && new_debt <= 0) return true;
        if (new_col == type(int256).min) {
            collateral = 0;
        } else if (new_col < 0) {
            uint256 withdrawn = Math.mulDiv(uint256(-new_col), 1e12, supply_price) + 1;
            if (withdrawn > collateral) return false;
            collateral -= withdrawn;
        } else {
            collateral += Math.mulDiv(uint256(new_col), 1e12, supply_price);
        }
        uint256 fee_rounding_cases = 1;
        if (new_debt < 0) {
            uint256 repaid = Math.mulDiv(uint256(-new_debt), 1e12, borrow_price);
            if (repaid > 0) repaid--;
            if (repaid > debt) return false;
            debt -= repaid;
        } else if (new_debt > 0) {
            uint256 borrowed = Math.mulDiv(uint256(new_debt), 1e12, borrow_price) + 1;
            debt += borrowed + Math.mulDiv(borrowed, vault_data.configs.borrowFee, 1e4);
            if (mulmod(borrowed, vault_data.configs.borrowFee, 1e4) != 0) fee_rounding_cases = 2;
        }
        if (debt == 0) return true;
        if (collateral == 0 || (new_col > 0 && collateral > type(uint128).max)) return false;
        uint256 collateral_exponent = Math.log2(collateral);
        collateral_exponent = collateral_exponent > 55 ? collateral_exponent - 55 : 0;
        uint256 stored_collateral = (collateral >> collateral_exponent) << collateral_exponent;
        uint256 largest_debt;
        bool liquidation_tick_not_worse = new_debt < 0 && new_col < 0 && initial_tick != type(int256).min;
        for (uint256 rounding; rounding < fee_rounding_cases; rounding++) {
            uint256 rounded_debt = debt + rounding;
            if (new_debt > 0 && rounded_debt > type(uint128).max) {
                if (rounding == 0) return false;
                continue;
            }
            rounded_debt += rounded_debt / 1e9 + 1;
            uint256 ratio = Math.mulDiv(rounded_debt, 1 << 96, collateral);
            if (ratio < FluidTickMath.MIN_RATIOX96 || ratio > FluidTickMath.MAX_RATIOX96) return false;
            (int256 new_tick, uint256 write_ratio) = FluidTickMath.getTickAtRatio(ratio);
            if (new_tick == FluidTickMath.MAX_TICK) return false;
            new_tick++;
            if (new_tick > initial_tick) liquidation_tick_not_worse = false;
            uint256 gross_debt = Math.mulDiv(Math.mulDiv(write_ratio, 10015, 10000), collateral, 1 << 96);
            if (gross_debt < rounded_debt) return false;
            uint256 stored_gross_debt = Math.mulDiv(
                FluidTickMath.getRatioAtTick(new_tick), stored_collateral, 1 << 96, Math.Rounding.Ceil
            );
            largest_debt = Math.max(largest_debt, Math.max(rounded_debt, stored_gross_debt));
        }
        if (liquidation_tick_not_worse) return true;
        debt = largest_debt;
        collateral = stored_collateral;
        uint256 liquidation_price =
            Math.min(Math.mulDiv(vault_data.configs.oraclePriceLiquidate, supply_price, borrow_price), 1e45);
        uint256 max_debt =
            Math.mulDiv(collateral, Math.mulDiv(liquidation_price, vault_data.configs.liquidationThreshold, 1e4), 1e27);
        return debt <= Math.mulDiv(max_debt, 1e18, MIN_HEALTH_FACTOR_WAD);
    }

    /// @notice Reports the slot's position: collateral as an asset and debt as a separate debt entry.
    /// @dev Reports nothing for an unbound slot, an NFT that is no longer the Protector's or no longer in the slot's
    ///      vault, an empty position, or a position whose collateral or debt token is not accounted. Reverts for a
    ///      non-empty position in a smart collateral or smart debt vault, and when the resolver call reverts.
    /// @param protector Protector whose position is reported.
    /// @param fluid_vault_resolver Fluid vault resolver used to read the position.
    /// @param contract_index Reader slot of the position, in the Fluid T1 range.
    /// @return report Up to two entries in token units: collateral and debt.
    function addTokenBalances(ProtectorV2 protector, IFluidLiquidityResolver fluid_vault_resolver, uint8 contract_index)
        external
        view
        returns (BalanceReport memory report)
    {
        report = newReport(2);

        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length == 0) return report;
        require(protocol_data.length == 64, "FLT1: data");
        (address vault, uint256 nftId) = abi.decode(protocol_data, (address, uint256));
        require(vault != address(0), "FLT1: vault");
        if (nftId == 0) return report;

        (UserPosition memory position, VaultEntireData memory vault_data) = fluid_vault_resolver.positionByNftId(nftId);

        if (position.owner != address(protector) || vault_data.vault != vault) return report;
        if (position.supply == 0 && position.borrow == 0) return report;

        require(!vault_data.isSmartCol && !vault_data.isSmartDebt, "FLT1: vault type");

        (IERC20Extended[] memory tokens,,) = protector.getTokensInfo(false, false, true);

        bool supply_found = true;
        IERC20Extended supply_token;
        if (position.supply > 0) {
            supply_token = IERC20Extended(_resolveNative(protector, vault_data.constantVariables.supplyToken.token0));
            (supply_found,) = findPriceSlot(protector, tokens, supply_token);
        }

        bool borrow_found = true;
        IERC20Extended borrow_token;
        if (position.borrow > 0) {
            borrow_token = IERC20Extended(_resolveNative(protector, vault_data.constantVariables.borrowToken.token0));
            (borrow_found,) = findPriceSlot(protector, tokens, borrow_token);
        }

        if (!supply_found || !borrow_found) return report;

        report.reportBalance(supply_token, position.supply, false);
        report.reportBalance(borrow_token, position.borrow, true);
    }

    /// @notice Accepts a slot payload naming a vault listed by the Fluid vault resolver, not a smart collateral or
    ///         smart debt vault, with accounted collateral and debt tokens; a non-zero NFT id must be the
    ///         Protector's position in this vault and not bound in another slot of the range.
    /// @param protector Protector storing the payload.
    /// @param fluid_vault_resolver Fluid vault resolver that lists genuine vaults.
    /// @param contract_index Reader slot being written.
    /// @param range_start First slot of the Fluid T1 range.
    /// @param range_length Number of slots in the Fluid T1 range.
    /// @param data Payload to store, abi.encode(address vault, uint256 nft_id).
    /// @return True if the payload may be stored.
    function isVaultAllowed(
        ProtectorV2 protector,
        IFluidLiquidityResolver fluid_vault_resolver,
        uint8 contract_index,
        uint8 range_start,
        uint8 range_length,
        bytes calldata data
    ) external view returns (bool) {
        if (address(fluid_vault_resolver) == address(0)) return false;
        if (data.length != 64) return false;

        (address vault, uint256 nftId) = abi.decode(data, (address, uint256));
        if (vault == address(0)) return false;
        if (nftId != 0) {
            try fluid_vault_resolver.positionByNftId(nftId) returns (
                UserPosition memory position, VaultEntireData memory vault_data
            ) {
                if (position.owner != address(protector)) return false;
                if (vault_data.vault != vault) return false;
            } catch {
                return false;
            }
            if (!_noDuplicateNftId(protector, contract_index, range_start, range_length, nftId)) return false;
        }

        bool vault_found;
        try IFluidVaultResolver(address(fluid_vault_resolver)).getAllVaultsAddresses() returns (
            address[] memory vault_addresses
        ) {
            for (uint256 i; i < vault_addresses.length; i++) {
                if (vault_addresses[i] == vault) {
                    vault_found = true;
                    break;
                }
            }
        } catch {
            return false;
        }

        try IFluidVaultResolver(address(fluid_vault_resolver)).getVaultEntireData(vault) returns (
            VaultEntireData memory vault_data
        ) {
            if (vault_data.isSmartCol || vault_data.isSmartDebt) return false;
            address supply_token = _resolveNative(protector, vault_data.constantVariables.supplyToken.token0);
            address borrow_token = _resolveNative(protector, vault_data.constantVariables.borrowToken.token0);
            if (!_isAccountedToken(protector, supply_token) || !_isAccountedToken(protector, borrow_token)) {
                return false;
            }
        } catch {
            return false;
        }

        return vault_found;
    }

    /// @notice True if no other slot of the range is bound to the same NFT id.
    /// @dev Two slots with the same NFT would report the same position twice. Several unbound slots of one vault are
    ///      allowed: the check runs only for a non-zero NFT id.
    /// @param protector Protector storing the payload.
    /// @param currentIndex Reader slot being written, skipped in the comparison.
    /// @param rangeStart First slot of the Fluid T1 range.
    /// @param rangeLength Number of slots in the Fluid T1 range.
    /// @param nftId NFT id to bind.
    /// @return True if the NFT id is not bound elsewhere in the range.
    function _noDuplicateNftId(
        ProtectorV2 protector,
        uint8 currentIndex,
        uint8 rangeStart,
        uint8 rangeLength,
        uint256 nftId
    ) internal view returns (bool) {
        for (uint8 slot = rangeStart; slot < rangeStart + rangeLength; slot++) {
            if (slot == currentIndex) continue;
            bytes memory existing = protector.reader_data(IProtocolReaderV2(address(this)), slot);
            if (existing.length != 64) continue;
            (, uint256 otherSlotNftId) = abi.decode(existing, (address, uint256));
            if (otherSlotNftId == nftId) return false;
        }
        return true;
    }

    /// @notice Maps Fluid's native ETH placeholder to the Protector's WETH; other tokens pass through.
    /// @param protector Protector whose WETH is used.
    /// @param token_address Token address from the vault config.
    /// @return Token address used for accounting.
    function _resolveNative(ProtectorV2 protector, address token_address) internal view returns (address) {
        if (token_address == NATIVE_TOKEN_ADDRESS) {
            return address(protector.getToken(protector.NATIVE_INDEX()).token);
        }
        return token_address;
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
