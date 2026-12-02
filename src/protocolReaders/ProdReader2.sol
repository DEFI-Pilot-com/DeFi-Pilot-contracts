// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {ProtectorV2, ActionType} from "../ProtectorV2.sol";
import {ICurveMetaRegistry} from "../interfaces/curve/ICurveMetaRegistry.sol";
import {ICurveStableSwapNGFactory} from "../interfaces/curve/ICurveStableSwapNGFactory.sol";
import {IAccountant} from "../interfaces/stakeDAO/IAccountant.sol";
import {IPendlePYLpOracle} from "../interfaces/pendle/IPendlePYLpOracle.sol";
import {IFluidLendingResolver} from "../interfaces/fluid/IFluidLendingResolver.sol";
import {IFluidLiquidityResolver} from "../interfaces/fluid/IFluidLiquidityResolver.sol";
import {IEulerFactory} from "../interfaces/euler/IEulerFactory.sol";
import {IEulerEarnFactory} from "../interfaces/euler/IEulerEarnFactory.sol";
import {IDataStore} from "../interfaces/gmx/IDataStore.sol";
import {IReader} from "../interfaces/gmx/IReader.sol";
import {Balances, BalanceReport, allocateBalances} from "./libraries/BalanceAccumulator.sol";
import {CurveLpPosition, CurveLpPositions, allocateCurveLpPositions} from "./libraries/CurveLpPositions.sol";
import {StakeDAORewardsLibrary} from "./stakeDAORewardsLibrary.sol";
import {CurveLibrary} from "./curveLibrary.sol";
import {ConvexDepositLibrary} from "./convexDepositLibrary.sol";
import {ConvexRewardsLibrary} from "./convexRewardsLibrary.sol";
import {StakeDAOVaultLibrary} from "./stakeDAOVaultLibrary.sol";
import {PendleLibrary} from "./pendleLibrary.sol";
import {FluidFTokenLibrary} from "./fluidFTokenLibrary.sol";
import {FluidVaultT1Library} from "./fluidVaultT1Library.sol";
import {EulerEarnLibrary} from "./eulerEarnLibrary.sol";
import {EulerLendLibrary} from "./eulerLendLibrary.sol";
import {GmxLibrary} from "./gmxLibrary.sol";

/// @notice Production reader for yield and derivatives protocols: Curve, Convex, StakeDAO, Pendle, Fluid, Euler and
///         GMX.
/// @dev Contract indexes are listed in getLibraryInfo. A protocol that is not deployed on a chain gets zero addresses
///      and its slots stay unusable. reader_data is read under address(this), so the reader works registered in the
///      Protector directly or behind maintenanceReaderDev.
contract ProdReader2 is IProtocolReaderV2 {
    uint8 internal constant STAKEDAO_REWARDS_INDEX = 0;
    uint8 internal constant CURVE_RANGE_START = 1;
    uint8 internal constant CURVE_RANGE_LEN = 32;
    uint8 internal constant CONVEX_DEPOSIT_RANGE_START = 33;
    uint8 internal constant CONVEX_DEPOSIT_RANGE_LEN = 32;
    uint8 internal constant CONVEX_REWARDS_RANGE_START = 65;
    uint8 internal constant CONVEX_REWARDS_RANGE_LEN = 32;
    uint8 internal constant STAKEDAO_VAULT_RANGE_START = 97;
    uint8 internal constant STAKEDAO_VAULT_RANGE_LEN = 32;
    uint8 internal constant PENDLE_MARKET_RANGE_START = 129;
    uint8 internal constant PENDLE_MARKET_RANGE_LEN = 32;
    uint8 internal constant FLUID_FTOKEN_RANGE_START = 161;
    uint8 internal constant FLUID_FTOKEN_RANGE_LEN = 16;
    uint8 internal constant FLUID_T1_VAULT_RANGE_START = 177;
    uint8 internal constant FLUID_T1_VAULT_RANGE_LEN = 16;
    uint8 internal constant EULER_EARN_RANGE_START = 193;
    uint8 internal constant EULER_EARN_RANGE_LEN = 16;
    uint8 internal constant EULER_LEND_RANGE_START = 209;
    uint8 internal constant EULER_LEND_RANGE_LEN = 16;
    uint8 internal constant GMX_MARKET_RANGE_START = 225;
    uint8 internal constant GMX_MARKET_RANGE_LEN = 16;

    /// @notice Describes the contract index map of this reader.
    /// @return One line per library with its contract index range.
    function getLibraryInfo() external pure returns (string[] memory) {
        string[] memory info = new string[](11);
        info[0] = "0-0 StakeDAORewardsLibrary";
        info[1] = "1-32 CurveLibrary";
        info[2] = "33-64 ConvexDepositLibrary";
        info[3] = "65-96 ConvexRewardsLibrary";
        info[4] = "97-128 StakeDAOVaultLibrary";
        info[5] = "129-160 PendleLibrary";
        info[6] = "161-176 FluidFTokenLibrary";
        info[7] = "177-192 FluidVaultT1Library";
        info[8] = "193-208 EulerEarnLibrary";
        info[9] = "209-224 EulerLendLibrary";
        info[10] = "225-240 GmxLibrary";
        return (info);
    }

    /// @notice Protocol addresses the libraries are called with; zero for a protocol that is not deployed on the chain.
    ICurveMetaRegistry public immutable CURVE_META_REGISTRY;
    ICurveStableSwapNGFactory public immutable CURVE_STABLESWAP_NG_FACTORY;
    ICurveMetaRegistry public immutable CONVEX_META_REGISTRY;
    address public immutable CONVEX_BOOSTER;
    ICurveMetaRegistry public immutable STAKEDAO_META_REGISTRY;
    IAccountant public immutable STAKEDAO_ACCOUNTANT;
    address public immutable PENDLE_ROUTER;
    IPendlePYLpOracle public immutable PENDLE_ORACLE;
    address public immutable PENDLE_MARKET_FACTORY;
    address public immutable PENDLE_MARKET_FACTORY_V3;
    address public immutable PENDLE_MARKET_FACTORY_V4;
    address public immutable PENDLE_MARKET_FACTORY_V5;
    address public immutable PENDLE_MARKET_FACTORY_V6;
    address public immutable PENDLE_GAUGE_CONTROLLER;
    IFluidLendingResolver public immutable FLUID_LENDING_RESOLVER;
    IFluidLiquidityResolver public immutable FLUID_VAULT_RESOLVER;
    address public immutable EULER_EVC;
    IEulerFactory public immutable EULER_EVAULT_FACTORY;
    IEulerEarnFactory public immutable EULER_EARN_FACTORY;
    IDataStore public immutable GMX_DATA_STORE;
    IReader public immutable GMX_READER;
    address public immutable GMX_ROUTER;
    address public immutable GMX_APPROVAL_ROUTER;

    /// @notice Sets the protocol addresses; each one matches the immutable of the same name.
    constructor(
        address curve_meta_registry,
        address curve_stableswap_ng_factory,
        address convex_meta_registry,
        address convex_booster,
        address stake_dao_meta_registry,
        address stake_dao_accountant,
        address pendle_router,
        address pendle_oracle,
        address pendle_market_factory,
        address pendle_market_factory_v3,
        address pendle_market_factory_v4,
        address pendle_market_factory_v5,
        address pendle_market_factory_v6,
        address pendle_gauge_controller,
        address fluid_lending_resolver,
        address fluid_vault_resolver,
        address euler_evc,
        address euler_evault_factory,
        address euler_earn_factory,
        address gmx_data_store,
        address gmx_reader,
        address gmx_router,
        address gmx_approval_router
    ) {
        CURVE_META_REGISTRY = ICurveMetaRegistry(curve_meta_registry);
        CURVE_STABLESWAP_NG_FACTORY = ICurveStableSwapNGFactory(curve_stableswap_ng_factory);
        CONVEX_META_REGISTRY = ICurveMetaRegistry(convex_meta_registry);
        CONVEX_BOOSTER = convex_booster;
        STAKEDAO_META_REGISTRY = ICurveMetaRegistry(stake_dao_meta_registry);
        STAKEDAO_ACCOUNTANT = IAccountant(stake_dao_accountant);
        PENDLE_ROUTER = pendle_router;
        PENDLE_ORACLE = IPendlePYLpOracle(pendle_oracle);
        PENDLE_MARKET_FACTORY = pendle_market_factory;
        PENDLE_MARKET_FACTORY_V3 = pendle_market_factory_v3;
        PENDLE_MARKET_FACTORY_V4 = pendle_market_factory_v4;
        PENDLE_MARKET_FACTORY_V5 = pendle_market_factory_v5;
        PENDLE_MARKET_FACTORY_V6 = pendle_market_factory_v6;
        PENDLE_GAUGE_CONTROLLER = pendle_gauge_controller;
        FLUID_LENDING_RESOLVER = IFluidLendingResolver(fluid_lending_resolver);
        FLUID_VAULT_RESOLVER = IFluidLiquidityResolver(fluid_vault_resolver);
        EULER_EVC = euler_evc;
        EULER_EVAULT_FACTORY = IEulerFactory(euler_evault_factory);
        EULER_EARN_FACTORY = IEulerEarnFactory(euler_earn_factory);
        GMX_DATA_STORE = IDataStore(gmx_data_store);
        GMX_READER = IReader(gmx_reader);
        GMX_ROUTER = gmx_router;
        GMX_APPROVAL_ROUTER = gmx_approval_router;
    }

    /// @notice True if contract_index is in [start, start + length).
    /// @param contract_index Contract index to check.
    /// @param start First index of the range.
    /// @param length Number of indexes in the range.
    /// @return in_range True if the index is inside the range.
    function _inRange(uint8 contract_index, uint8 start, uint8 length) private pure returns (bool in_range) {
        unchecked {
            in_range = uint256(contract_index) - uint256(start) < uint256(length);
        }
    }

    /// @notice Reports the Protector's position in every active slot.
    /// @param protector Protector whose balances are reported.
    /// @param flags Activation flags of this reader's slots on the Protector.
    /// @return Tokens of the reported entries.
    /// @return Amounts in token units.
    /// @return Whether each entry is debt.
    function getTokenBalances(ProtectorV2 protector, bytes32 flags) external view
        returns (IERC20Extended[] memory, uint256[] memory, bool[] memory)
    {
        Balances memory _balances = allocateBalances(protector);
        uint256 lp_slot_mask = (((uint256(1) << (CURVE_RANGE_LEN + CONVEX_DEPOSIT_RANGE_LEN)) - 1) << CURVE_RANGE_START)
            | (((uint256(1) << STAKEDAO_VAULT_RANGE_LEN) - 1) << STAKEDAO_VAULT_RANGE_START);
        CurveLpPositions memory lp_positions = allocateCurveLpPositions(uint256(flags) & lp_slot_mask);

        for (uint16 i = CURVE_RANGE_START; i < GMX_MARKET_RANGE_START + GMX_MARKET_RANGE_LEN; i++) {
            uint8 contract_index = uint8(i);
            if (flags & bytes32(uint256(1) << contract_index) == 0) continue;
            if (_inRange(contract_index, CURVE_RANGE_START, CURVE_RANGE_LEN)) {
                lp_positions.addCurveLpPosition(
                    CurveLibrary.getLpPosition(protector, CURVE_META_REGISTRY, contract_index)
                );
            } else if (_inRange(contract_index, CONVEX_DEPOSIT_RANGE_START, CONVEX_DEPOSIT_RANGE_LEN)) {
                lp_positions.addCurveLpPosition(
                    ConvexDepositLibrary.getLpPosition(protector, CONVEX_META_REGISTRY, CONVEX_BOOSTER, contract_index)
                );
            } else if (_inRange(contract_index, CONVEX_REWARDS_RANGE_START, CONVEX_REWARDS_RANGE_LEN)) {
                _balances.addAll(ConvexRewardsLibrary.addTokenBalances(protector, CONVEX_BOOSTER, contract_index));
            } else if (_inRange(contract_index, STAKEDAO_VAULT_RANGE_START, STAKEDAO_VAULT_RANGE_LEN)) {
                (BalanceReport memory report, CurveLpPosition memory position) = StakeDAOVaultLibrary.addTokenBalances(
                    protector, STAKEDAO_META_REGISTRY, STAKEDAO_ACCOUNTANT, contract_index
                );
                _balances.addAll(report);
                lp_positions.addCurveLpPosition(position);
                _balances.addAll(StakeDAORewardsLibrary.addTokenBalances(protector, STAKEDAO_ACCOUNTANT, contract_index));
            } else if (_inRange(contract_index, PENDLE_MARKET_RANGE_START, PENDLE_MARKET_RANGE_LEN)) {
                _balances.addAll(PendleLibrary.addTokenBalances(protector, PENDLE_ORACLE, contract_index));
            } else if (_inRange(contract_index, FLUID_FTOKEN_RANGE_START, FLUID_FTOKEN_RANGE_LEN)) {
                _balances.addAll(FluidFTokenLibrary.addTokenBalances(protector, contract_index));
            } else if (_inRange(contract_index, FLUID_T1_VAULT_RANGE_START, FLUID_T1_VAULT_RANGE_LEN)) {
                _balances.addAll(FluidVaultT1Library.addTokenBalances(
                    protector, FLUID_VAULT_RESOLVER, contract_index
                ));
            } else if (_inRange(contract_index, EULER_EARN_RANGE_START, EULER_EARN_RANGE_LEN)) {
                _balances.addAll(EulerEarnLibrary.addTokenBalances(protector, contract_index));
            } else if (_inRange(contract_index, EULER_LEND_RANGE_START, EULER_LEND_RANGE_LEN)) {
                _balances.addAll(EulerLendLibrary.addTokenBalances(protector, contract_index));
            } else if (_inRange(contract_index, GMX_MARKET_RANGE_START, GMX_MARKET_RANGE_LEN)) {
                _balances.addAll(GmxLibrary.addTokenBalances(
                    protector,
                    GMX_DATA_STORE,
                    GMX_READER,
                    contract_index,
                    flags,
                    IProtocolReaderV2(address(this)),
                    GMX_MARKET_RANGE_START,
                    GMX_MARKET_RANGE_START + GMX_MARKET_RANGE_LEN - 1
                ));
            }
        }

        if (lp_positions.count != 0) {
            _balances.addAll(CurveLibrary.addAggregatedTokenBalances(protector, lp_positions));
        }

        return _balances.toArrays();
    }

    /// @notice Routes the selector check to the library of the contract index.
    /// @param protector Protector executing the action.
    /// @param contract_index Contract index of the action.
    /// @param selector First 4 bytes of the action calldata.
    /// @return Action type from the library, NOT_ALLOWED for an unknown index.
    /// @return Callee from the library.
    /// @return Approval receiver from the library.
    function getActionTypeBySelector(ProtectorV2 protector, uint8 contract_index, bytes4 selector)
        external view returns (ActionType, address, address)
    {
        if (contract_index == STAKEDAO_REWARDS_INDEX) {
            return StakeDAORewardsLibrary.getActionTypeBySelector(selector, address(STAKEDAO_ACCOUNTANT));
        }
        if (_inRange(contract_index, CURVE_RANGE_START, CURVE_RANGE_LEN)) {
            return CurveLibrary.getActionTypeBySelector(protector, selector, contract_index);
        }
        if (_inRange(contract_index, CONVEX_DEPOSIT_RANGE_START, CONVEX_DEPOSIT_RANGE_LEN)) {
            return ConvexDepositLibrary.getActionTypeBySelector(selector, CONVEX_BOOSTER);
        }
        if (_inRange(contract_index, CONVEX_REWARDS_RANGE_START, CONVEX_REWARDS_RANGE_LEN)) {
            return ConvexRewardsLibrary.getActionTypeBySelector(protector, selector, contract_index);
        }
        if (_inRange(contract_index, STAKEDAO_VAULT_RANGE_START, STAKEDAO_VAULT_RANGE_LEN)) {
            return StakeDAOVaultLibrary.getActionTypeBySelector(protector, selector, contract_index);
        }
        if (_inRange(contract_index, PENDLE_MARKET_RANGE_START, PENDLE_MARKET_RANGE_LEN)) {
            return PendleLibrary.getActionTypeBySelector(protector, selector, PENDLE_ROUTER, contract_index);
        }
        if (_inRange(contract_index, FLUID_FTOKEN_RANGE_START, FLUID_FTOKEN_RANGE_LEN)) {
            return FluidFTokenLibrary.getActionTypeBySelector(protector, selector, contract_index);
        }
        if (_inRange(contract_index, FLUID_T1_VAULT_RANGE_START, FLUID_T1_VAULT_RANGE_LEN)) {
            return FluidVaultT1Library.getActionTypeBySelector(protector, selector, contract_index);
        }
        if (_inRange(contract_index, EULER_EARN_RANGE_START, EULER_EARN_RANGE_LEN)) {
            return EulerEarnLibrary.getActionTypeBySelector(protector, selector, EULER_EVC, contract_index);
        }
        if (_inRange(contract_index, EULER_LEND_RANGE_START, EULER_LEND_RANGE_LEN)) {
            return EulerLendLibrary.getActionTypeBySelector(protector, selector, EULER_EVC, contract_index);
        }
        if (_inRange(contract_index, GMX_MARKET_RANGE_START, GMX_MARKET_RANGE_LEN)) {
            address weth = address(protector.getToken(protector.NATIVE_INDEX()).token);
            return GmxLibrary.getActionTypeBySelector(
                protector, selector, GMX_ROUTER, GMX_APPROVAL_ROUTER, weth, contract_index
            );
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Routes the reader_data check to the library of the contract index; a single-slot index rejects data.
    /// @param protector Protector storing the data.
    /// @param contract_index Contract index being written.
    /// @param data reader_data to store.
    /// @return True if the data may be stored.
    function checkReaderData(ProtectorV2 protector, uint8 contract_index, bytes calldata data) external view returns (bool) {
        if (_inRange(contract_index, CURVE_RANGE_START, CURVE_RANGE_LEN)) {
            return CurveLibrary.isPoolAllowed(
                protector,
                CURVE_META_REGISTRY,
                CURVE_STABLESWAP_NG_FACTORY,
                contract_index,
                CURVE_RANGE_START,
                CURVE_RANGE_LEN,
                data
            );
        }
        if (_inRange(contract_index, CONVEX_DEPOSIT_RANGE_START, CONVEX_DEPOSIT_RANGE_LEN)) {
            return ConvexDepositLibrary.isPidAllowed(
                protector,
                CONVEX_META_REGISTRY,
                CURVE_STABLESWAP_NG_FACTORY,
                CONVEX_BOOSTER,
                contract_index,
                CONVEX_DEPOSIT_RANGE_START,
                CONVEX_DEPOSIT_RANGE_LEN,
                data
            );
        }
        if (_inRange(contract_index, CONVEX_REWARDS_RANGE_START, CONVEX_REWARDS_RANGE_LEN)) {
            return ConvexRewardsLibrary.isRewardPoolAllowed(
                protector,
                CONVEX_BOOSTER,
                contract_index,
                CONVEX_REWARDS_RANGE_START,
                CONVEX_REWARDS_RANGE_LEN,
                data
            );
        }
        if (_inRange(contract_index, STAKEDAO_VAULT_RANGE_START, STAKEDAO_VAULT_RANGE_LEN)) {
            return StakeDAOVaultLibrary.isRewardVaultAllowed(
                protector,
                STAKEDAO_META_REGISTRY,
                CURVE_STABLESWAP_NG_FACTORY,
                STAKEDAO_ACCOUNTANT,
                contract_index,
                STAKEDAO_VAULT_RANGE_START,
                STAKEDAO_VAULT_RANGE_LEN,
                data
            );
        }
        if (_inRange(contract_index, PENDLE_MARKET_RANGE_START, PENDLE_MARKET_RANGE_LEN)) {
            return PendleLibrary.isMarketAllowed(
                protector,
                PENDLE_ORACLE,
                contract_index,
                PENDLE_MARKET_RANGE_START,
                PENDLE_MARKET_RANGE_LEN,
                data,
                PENDLE_MARKET_FACTORY,
                PENDLE_MARKET_FACTORY_V3,
                PENDLE_MARKET_FACTORY_V4,
                PENDLE_MARKET_FACTORY_V5,
                PENDLE_MARKET_FACTORY_V6,
                PENDLE_GAUGE_CONTROLLER
            );
        }
        if (_inRange(contract_index, FLUID_FTOKEN_RANGE_START, FLUID_FTOKEN_RANGE_LEN)) {
            return FluidFTokenLibrary.isFTokenAllowed(
                protector,
                FLUID_LENDING_RESOLVER,
                contract_index,
                FLUID_FTOKEN_RANGE_START,
                FLUID_FTOKEN_RANGE_LEN,
                data
            );
        }
        if (_inRange(contract_index, FLUID_T1_VAULT_RANGE_START, FLUID_T1_VAULT_RANGE_LEN)) {
            return FluidVaultT1Library.isVaultAllowed(
                protector,
                FLUID_VAULT_RESOLVER,
                contract_index,
                FLUID_T1_VAULT_RANGE_START,
                FLUID_T1_VAULT_RANGE_LEN,
                data
            );
        }
        if (_inRange(contract_index, EULER_EARN_RANGE_START, EULER_EARN_RANGE_LEN)) {
            return EULER_EVC != address(0)
                && EulerEarnLibrary.isVaultAllowed(
                    protector,
                    EULER_EARN_FACTORY,
                    contract_index,
                    EULER_EARN_RANGE_START,
                    EULER_EARN_RANGE_LEN,
                    data
                );
        }
        if (_inRange(contract_index, EULER_LEND_RANGE_START, EULER_LEND_RANGE_LEN)) {
            return EULER_EVC != address(0)
                && EulerLendLibrary.isVaultAllowed(
                    protector,
                    EULER_EVAULT_FACTORY,
                    contract_index,
                    EULER_LEND_RANGE_START,
                    EULER_LEND_RANGE_LEN,
                    data
                );
        }
        if (_inRange(contract_index, GMX_MARKET_RANGE_START, GMX_MARKET_RANGE_LEN)) {
            return GmxLibrary.isMarketAllowed(
                protector,
                GMX_DATA_STORE,
                GMX_READER,
                contract_index,
                GMX_MARKET_RANGE_START,
                GMX_MARKET_RANGE_LEN,
                data
            );
        }
        return false;
    }

    /// @notice Routes the calldata check to the library of the contract index.
    /// @param protector Protector executing the action.
    /// @param contract_index Contract index of the action.
    /// @param data Full action calldata, selector included.
    /// @return Action type from the library, NOT_ALLOWED for an index without calldata verification.
    /// @return Callee from the library.
    /// @return Approval receiver from the library.
    function getActionTypeByCalldata(ProtectorV2 protector, uint8 contract_index, bytes calldata data)
        external view returns (ActionType, address, address)
    {
        if (data.length < 4) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (_inRange(contract_index, CONVEX_DEPOSIT_RANGE_START, CONVEX_DEPOSIT_RANGE_LEN)) {
            return ConvexDepositLibrary.getActionTypeByCalldata(protector, data, CONVEX_BOOSTER, contract_index);
        }
        if (_inRange(contract_index, STAKEDAO_VAULT_RANGE_START, STAKEDAO_VAULT_RANGE_LEN)) {
            return StakeDAOVaultLibrary.getActionTypeByCalldata(protector, data, contract_index);
        }
        if (_inRange(contract_index, PENDLE_MARKET_RANGE_START, PENDLE_MARKET_RANGE_LEN)) {
            return PendleLibrary.getActionTypeByCalldata(protector, data, PENDLE_ROUTER, PENDLE_ORACLE, contract_index);
        }
        if (_inRange(contract_index, FLUID_FTOKEN_RANGE_START, FLUID_FTOKEN_RANGE_LEN)) {
            return FluidFTokenLibrary.getActionTypeByCalldata(protector, data, contract_index);
        }
        if (_inRange(contract_index, FLUID_T1_VAULT_RANGE_START, FLUID_T1_VAULT_RANGE_LEN)) {
            return FluidVaultT1Library.getActionTypeByCalldata(
                protector, FLUID_VAULT_RESOLVER, data, contract_index
            );
        }
        if (_inRange(contract_index, EULER_EARN_RANGE_START, EULER_EARN_RANGE_LEN)) {
            return EulerEarnLibrary.getActionTypeByCalldata(protector, data, contract_index, EULER_EVC);
        }
        if (_inRange(contract_index, EULER_LEND_RANGE_START, EULER_LEND_RANGE_LEN)) {
            return EulerLendLibrary.getActionTypeByCalldata(protector, data, contract_index, EULER_EVC);
        }
        if (_inRange(contract_index, GMX_MARKET_RANGE_START, GMX_MARKET_RANGE_LEN)) {
            return GmxLibrary.getActionTypeByCalldata(
                protector, contract_index, data, GMX_ROUTER, GMX_APPROVAL_ROUTER, GMX_DATA_STORE, GMX_READER
            );
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }
}
