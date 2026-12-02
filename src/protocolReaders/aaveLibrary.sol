// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {ProtectorV2, ActionType} from "../ProtectorV2.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IAavePool} from "../interfaces/aave/IAavePool.sol";
import {IAaveOracle} from "../interfaces/aave/IAaveOracle.sol";
import {IAavePoolAddressesProvider} from "../interfaces/aave/IAavePoolAddressesProvider.sol";
import {IAaveDataProvider} from "../interfaces/aave/IAaveDataProvider.sol";
import {Balances, findPriceSlot} from "./libraries/BalanceAccumulator.sol";

/// @notice Library that classifies Protector interactions with Aave V3 and surfaces balance information.
library AaveLibrary {
    uint256 internal constant MIN_HEALTH_FACTOR_WAD = 1.05e18;

    // Aave operation selectors
    bytes4 constant SUPPLY = bytes4(keccak256("supply(address,uint256,address,uint16)"));
    bytes4 constant BORROW = bytes4(keccak256("borrow(address,uint256,uint256,uint16,address)"));
    bytes4 constant WITHDRAW = bytes4(keccak256("withdraw(address,uint256,address)"));
    bytes4 constant REPAY = bytes4(keccak256("repay(address,uint256,uint256,address)"));
    bytes4 constant FLASH_LOAN =
        bytes4(keccak256("flashLoan(address,address[],uint256[],uint256[],address,bytes,uint16)"));

    /// @notice Sends every supported Aave Pool selector to calldata verification; any other selector is NOT_ALLOWED.
    /// @dev Callee and approval receiver are always the Aave Pool.
    /// @param selector First 4 bytes of the action calldata.
    /// @param aave_endpoint Aave V3 Pool.
    /// @return action_type CALLDATA_VERIFICATION_NEEDED for a supported selector, NOT_ALLOWED otherwise.
    /// @return callee The Aave Pool; zero when not allowed.
    /// @return payee Approval receiver, the Aave Pool; zero when not allowed.
    function getActionTypeBySelector(bytes4 selector, address aave_endpoint)
        internal pure returns (ActionType action_type, address callee, address payee)
    {
        // without a pool the call would land on address(0) and report success without doing anything
        if (aave_endpoint == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (
            selector == SUPPLY || selector == BORROW || selector == WITHDRAW || selector == REPAY
                || selector == FLASH_LOAN
        ) {
            return (ActionType.CALLDATA_VERIFICATION_NEEDED, aave_endpoint, aave_endpoint);
        }
    }

    /// @notice Validates Aave supply/borrow/withdraw/repay/flashLoan calldata before execution.
    /// @dev Ensures the recipient/onBehalfOf is the Protector itself. Every asset must be a non-synthetic basket
    ///      token or an active non-synthetic aux registry token, because balance accounting sees nothing outside both.
    /// @param protector Protector executing the action.
    /// @param data Full action calldata, selector included.
    /// @param aave_endpoint Aave V3 Pool.
    /// @return Action type, NOT_ALLOWED if any check fails.
    /// @return Callee, the Aave Pool; zero when not allowed.
    /// @return Approval receiver, the Aave Pool; zero when not allowed.
    function getActionTypeByCalldata(ProtectorV2 protector, bytes calldata data, address aave_endpoint)
        external
        view
        returns (ActionType, address, address)
    {
        if (data.length < 4) return (ActionType.NOT_ALLOWED, address(0), address(0));
        bytes4 _selector = bytes4(data[0:4]);

        // flash loan must come back to the Protector, be repaid in the same transaction (all rate modes 0, no debt
        // is opened) and run only performCallbackActions, which checks nested balances in regular batches
        if (_selector == FLASH_LOAN) {
            (
                address _receiver,
                address[] memory _assets,
                uint256[] memory _amounts,
                uint256[] memory _rate_modes,
                address _onBehalfOf,
                bytes memory _params,
            ) = abi.decode(data[4:], (address, address[], uint256[], uint256[], address, bytes, uint16));

            if (_receiver != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (_onBehalfOf != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (_assets.length == 0 || _assets.length != _amounts.length || _assets.length != _rate_modes.length) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
            if (_params.length < 4 || bytes4(_params) != ProtectorV2.performCallbackActions.selector) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }

            for (uint256 i; i < _assets.length; i++) {
                if (_rate_modes[i] != 0 || _amounts[i] == 0) return (ActionType.NOT_ALLOWED, address(0), address(0));
                if (!_isAccountedToken(protector, _assets[i])) return (ActionType.NOT_ALLOWED, address(0), address(0));
            }

            return (ActionType.ALLOWED_WITH_CALLBACK_AND_BALANCE_DELTA_LIMIT, aave_endpoint, aave_endpoint);
        }

        // check that data.length matches the supply selector and the deposit is opened on the Protector's
        // account (the resulting aToken collateral stays under its control)
        if (_selector == SUPPLY) {
            if (data.length != 4 + 4 * 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
            (address _asset,, address _onBehalfOf,) = abi.decode(data[4:], (address, uint256, address, uint16));
            if (_onBehalfOf != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (!_isAccountedToken(protector, _asset)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, aave_endpoint, aave_endpoint);
        }

        // check that data.length matches the borrow selector, debt is opened against the Protector,
        // interestRateMode = 2 (variable; stable-rate is deprecated and not accounted for)
        if (_selector == BORROW) {
            if (data.length != 4 + 5 * 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
            (address _asset, uint256 _amount, uint256 _interestRateMode,, address _onBehalfOf) =
                abi.decode(data[4:], (address, uint256, uint256, uint16, address));
            if (_onBehalfOf != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (_interestRateMode != 2) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (!_isAccountedToken(protector, _asset)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (!_isHealthyAfter(IAavePool(aave_endpoint), address(protector), _asset, _amount, true)) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, aave_endpoint, aave_endpoint);
        }

        // check that data.length matches the withdraw selector and funds are sent back to the Protector
        if (_selector == WITHDRAW) {
            if (data.length != 4 + 3 * 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
            (address _asset, uint256 _amount, address _to) = abi.decode(data[4:], (address, uint256, address));
            if (_to != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (!_isAccountedToken(protector, _asset)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (!_isHealthyAfter(IAavePool(aave_endpoint), address(protector), _asset, _amount, false)) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, aave_endpoint, aave_endpoint);
        }

        // check that data.length matches the repay selector, the Protector's own debt is repaid,
        // interestRateMode = 2 (variable, mirrors borrow)
        if (_selector == REPAY) {
            if (data.length != 4 + 4 * 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
            (address _asset,, uint256 _interestRateMode, address _onBehalfOf) =
                abi.decode(data[4:], (address, uint256, uint256, address));
            if (_onBehalfOf != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (_interestRateMode != 2) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (!_isAccountedToken(protector, _asset)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, aave_endpoint, aave_endpoint);
        }

        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    struct HealthConfig {
        IAaveOracle oracle;
        uint8 category;
        uint256 category_threshold;
        uint128 collateral_bitmap;
        uint256 category_price;
        bool bitmap_emode;
        bool exact_liquidation_threshold;
        bool emode_zero_threshold;
    }

    function _healthConfig(IAavePool pool, address account) internal view returns (HealthConfig memory config) {
        config.oracle = IAaveOracle(IAavePoolAddressesProvider(pool.ADDRESSES_PROVIDER()).getPriceOracle());
        try pool.POOL_REVISION() returns (uint256 revision) {
            config.exact_liquidation_threshold = revision >= 9;
            config.emode_zero_threshold = revision >= 10;
        } catch {}
        config.category = uint8(pool.getUserEMode(account));
        if (config.category != 0) {
            try pool.getEModeCategoryCollateralConfig(config.category) returns (uint16, uint16 threshold, uint16) {
                config.bitmap_emode = true;
                config.category_threshold = threshold;
                config.collateral_bitmap = pool.getEModeCategoryCollateralBitmap(config.category);
            } catch {
                IAavePool.EModeCategory memory category = pool.getEModeCategoryData(config.category);
                config.category_threshold = category.liquidationThreshold;
                if (category.priceSource != address(0)) {
                    config.category_price = config.oracle.getAssetPrice(category.priceSource);
                }
            }
        }
    }

    function _assetHealthConfig(HealthConfig memory config, address asset, uint256 reserve_config, uint16 id)
        internal
        view
        returns (uint256 price, uint256 threshold, uint256 unit)
    {
        threshold = (reserve_config >> 16) & 0xffff;
        bool in_category = config.category != 0
            && (
                config.bitmap_emode
                    ? (uint256(config.collateral_bitmap) & (uint256(1) << id)) != 0
                    : uint8(reserve_config >> 168) == config.category
            );
        if (in_category) threshold = config.category_threshold;
        price = in_category && config.category_price != 0 ? config.category_price : config.oracle.getAssetPrice(asset);
        unit = 10 ** ((reserve_config >> 48) & 0xff);
    }

    function _isHealthyAfter(IAavePool pool, address account, address asset, uint256 amount, bool borrowing)
        internal
        view
        returns (bool)
    {
        (uint256 collateral, uint256 debt,, uint256 threshold,,) = pool.getUserAccountData(account);
        if (!borrowing && debt == 0) return true;
        IAavePool.ReserveData memory reserve = pool.getReserveData(asset);
        uint256 user_config = pool.getUserConfiguration(account);
        if (!borrowing && (user_config & (uint256(1) << (uint256(reserve.id) * 2 + 1))) == 0) return true;
        HealthConfig memory config = _healthConfig(pool, account);
        if (borrowing) {
            (uint256 price,, uint256 unit) = _assetHealthConfig(config, asset, reserve.configuration, reserve.id);
            uint256 rounding = Math.ceilDiv(pool.getReserveNormalizedVariableDebt(asset), 1e27);
            debt += Math.mulDiv(amount + rounding, price, unit, Math.Rounding.Ceil);
            if (!config.exact_liquidation_threshold) {
                uint256 collateral_value_weighted = Math.mulDiv(collateral, threshold, 1e4);
                return debt <= Math.mulDiv(collateral_value_weighted, 1e18, MIN_HEALTH_FACTOR_WAD);
            }
        }
        uint256 balance;
        if (!borrowing) {
            balance = IERC20Extended(reserve.aTokenAddress).balanceOf(account);
            if (amount == type(uint256).max) amount = balance;
            if (amount > balance) return false;
        }
        address[] memory assets = pool.getReservesList();
        uint256 weighted_collateral;
        uint256 total_collateral;
        for (uint256 i; i < assets.length; i++) {
            IAavePool.ReserveData memory current = pool.getReserveData(assets[i]);
            if ((user_config & (uint256(1) << (uint256(current.id) * 2 + 1))) == 0) continue;
            (uint256 price, uint256 asset_threshold, uint256 unit) =
                _assetHealthConfig(config, assets[i], current.configuration, current.id);
            uint256 supplied = IERC20Extended(current.aTokenAddress).balanceOf(account);
            if (!config.emode_zero_threshold && ((current.configuration >> 16) & 0xffff) == 0) continue;
            if (!borrowing && assets[i] == asset) {
                supplied -= amount;
                if (amount != balance && amount != 0) {
                    uint256 rounding = Math.ceilDiv(pool.getReserveNormalizedIncome(asset), 1e27);
                    supplied = supplied > rounding ? supplied - rounding : 0;
                }
            }
            uint256 value = Math.mulDiv(supplied, price, unit);
            total_collateral += value;
            weighted_collateral += value * asset_threshold;
        }
        if (total_collateral == 0) return false;
        weighted_collateral = config.exact_liquidation_threshold
            ? weighted_collateral / 1e4
            : Math.mulDiv(total_collateral, weighted_collateral / total_collateral, 1e4);
        return debt <= Math.mulDiv(weighted_collateral, 1e18, MIN_HEALTH_FACTOR_WAD);
    }

    /// @notice Reports the Protector's Aave position for every non-synthetic basket token, then every
    ///         active non-synthetic aux registry token.
    /// @dev Supply and variable debt are booked as separate entries, never as one netted figure, so the
    ///      protector sees a gross debt. The aToken and debt-token addresses are an Aave implementation
    ///      detail and never leave this library.
    /// @param balances Accumulator the supply and debt amounts are added to, in underlying token units.
    /// @param protector Protector whose position is reported.
    /// @param aave_data_provider Aave V3 data provider that maps an asset to its aToken and debt tokens.
    function addTokenBalances(
        Balances memory balances,
        ProtectorV2 protector,
        IAaveDataProvider aave_data_provider
    ) internal view {
        (IERC20Extended[] memory _basket, , ) = protector.getTokensInfo(false, false, true);
        IERC20Extended[] memory _aux = protector.getAuxTokensInfo(false);

        for (uint256 i; i < _basket.length + _aux.length; i++) {
            IERC20Extended _token = i < _basket.length ? _basket[i] : _aux[i - _basket.length];
            if (address(_token) == address(0)) continue;
            (address _deposit, , address _debt) = aave_data_provider.getReserveTokensAddresses(address(_token));
            balances.addBalance(_token, _getBalance(protector, IERC20Extended(_deposit)), false);
            balances.addBalance(_token, _getBalance(protector, IERC20Extended(_debt)), true);
        }
    }

    /// @notice Reads the Protector's ERC20 balance.
    /// @dev Zero address means the asset has no Aave reserve and resolves to zero.
    /// @param protector Protector whose balance is read.
    /// @param token aToken or variable debt token of the asset.
    /// @return Balance in token units, including accrued interest.
    function _getBalance(ProtectorV2 protector, IERC20Extended token) internal view returns (uint256) {
        if(address(token) == address(0)) return 0;
        return token.balanceOf(address(protector));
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
