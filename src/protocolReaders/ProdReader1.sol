// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {ProtectorV2, ActionType} from "../ProtectorV2.sol";
import {IAaveDataProvider} from "../interfaces/aave/IAaveDataProvider.sol";
import {ICompoundConfigurator} from "../interfaces/compound/ICompoundConfigurator.sol";
import {IMorphoStaticTyping} from "../interfaces/morpho/IMorphoMarket.sol";
import {IVaultV2Factory} from "../interfaces/morpho/IVaultV2Factory.sol";
import {IUniswapV2Factory} from "../interfaces/uniswap/v2/IUniswapV2Factory.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Balances, allocateBalances} from "./libraries/BalanceAccumulator.sol";
import {Permit2Library} from "./permit2Library.sol";
import {UniswapUniversalSwapRouterLibrary} from "./uniswapSwapLibrary.sol";
import {AaveLibrary} from "./aaveLibrary.sol";
import {NativeUnWrapLibrary} from "./nativeUnWrapLibrary.sol";
import {CompoundCometLibrary} from "./compoundCometLibrary.sol";
import {CompoundRewardsLibrary} from "./compoundRewardsLibrary.sol";
import {MerklLibrary} from "./merklLibrary.sol";
import {MorphoMarketLibrary} from "./morphoMarketLibrary.sol";
import {MorphoEarnLibrary} from "./morphoEarnLibrary.sol";
import {PancakeUniversalSwapRouterLibrary} from "./pancakeSwapLibrary.sol";
import {AerodromeUniversalSwapRouterLibrary} from "./aerodromeSwapLibrary.sol";
import {LiFiLibrary} from "./lifiLibrary.sol";
import {UniswapV2Pool} from "./uniswapV2Pool.sol";
import {UniswapV3PoolLibrary} from "./uniswapV3PoolLibrary.sol";
import {UniswapV4PoolLibrary} from "./uniswapV4PoolLibrary.sol";
import {PancakeLibrary} from "./pancakeLibrary.sol";
import {AerodromeLibrary} from "./aerodromeLibrary.sol";

/// @notice Production reader for lending and DEX protocols: Aave, Compound, Morpho, Uniswap V2/V3/V4, PancakeSwap,
///         Aerodrome, Merkl claims, swaps through the Uniswap, PancakeSwap and Aerodrome universal
///         routers and LiFi, and the chain's wrapped-native wrap/unwrap.
/// @dev Contract indexes are listed in getLibraryInfo. A protocol that is not deployed on a chain gets zero addresses
///      and its slots stay unusable. reader_data is read under address(this), so the reader works registered in the
///      Protector directly or behind maintenanceReaderDev.
contract ProdReader1 is IProtocolReaderV2 {
    uint8 internal constant PERMIT2_INDEX = 0;
    uint8 internal constant UNIVERSAL_ROUTER_INDEX = 1;
    uint8 internal constant AAVE_INDEX = 2;
    uint8 internal constant NATIVE_UNWRAP_INDEX = 3;
    uint8 internal constant COMPOUND_REWARDS_INDEX = 4;
    uint8 internal constant MERKL_DISTRIBUTOR_INDEX = 5;
    uint8 internal constant MORPHO_FLASH_LOAN_INDEX = 6;
    uint8 internal constant PANCAKE_SWAP_INDEX = 7;
    uint8 internal constant PANCAKE_PERMIT_INDEX = 8;
    uint8 internal constant AERODROME_SWAP_INDEX = 9;
    uint8 internal constant AERODROME_PERMIT_INDEX = 10;
    uint8 internal constant LIFI_INDEX = 11;
    uint8 internal constant COMPOUND_COMET_RANGE_START = 13;
    uint8 internal constant COMPOUND_COMET_RANGE_LEN = 16;
    uint8 internal constant MORPHO_MARKET_RANGE_START = 29;
    uint8 internal constant MORPHO_MARKET_RANGE_LEN = 16;
    uint8 internal constant MORPHO_EARN_RANGE_START = 45;
    uint8 internal constant MORPHO_EARN_RANGE_LEN = 16;
    uint8 internal constant UNISWAP_V2_RANGE_START = 61;
    uint8 internal constant UNISWAP_V2_RANGE_LEN = 16;
    uint8 internal constant UNISWAP_V3_RANGE_START = 77;
    uint8 internal constant UNISWAP_V3_RANGE_LEN = 32;
    uint8 internal constant UNISWAP_V4_RANGE_START = 109;
    uint8 internal constant UNISWAP_V4_RANGE_LEN = 32;
    uint8 internal constant PANCAKE_RANGE_START = 141;
    uint8 internal constant PANCAKE_RANGE_LEN = 32;
    uint8 internal constant AERODROME_RANGE_START = 173;
    uint8 internal constant AERODROME_RANGE_LEN = 32;

    /// @notice Describes the contract index map of this reader.
    /// @return One line per library with its contract index range.
    function getLibraryInfo() external pure returns (string[] memory) {
        string[] memory info = new string[](20);
        info[0] = "0-0 Permit2Library";
        info[1] = "1-1 UniswapUniversalSwapRouterLibrary";
        info[2] = "2-2 AaveLibrary";
        info[3] = "3-3 NativeUnWrapLibrary";
        info[4] = "4-4 CompoundRewardsLibrary";
        info[5] = "5-5 MerklLibrary";
        info[6] = "6-6 MorphoMarketLibrary (flashLoan)";
        info[7] = "7-7 PancakeUniversalSwapRouterLibrary";
        info[8] = "8-8 Permit2Library (Pancake router)";
        info[9] = "9-9 AerodromeUniversalSwapRouterLibrary";
        info[10] = "10-10 Permit2Library (Aerodrome router)";
        info[11] = "11-11 LiFiLibrary";
        info[12] = "13-28 CompoundCometLibrary";
        info[13] = "29-44 MorphoMarketLibrary";
        info[14] = "45-60 MorphoEarnLibrary";
        info[15] = "61-76 UniswapV2Pool";
        info[16] = "77-108 UniswapV3PoolLibrary";
        info[17] = "109-140 UniswapV4PoolLibrary";
        info[18] = "141-172 PancakeLibrary";
        info[19] = "173-204 AerodromeLibrary";
        return (info);
    }

    /// @notice Protocol addresses the libraries are called with; zero for a protocol that is not deployed on the chain.
    IAaveDataProvider internal immutable AAVE_DATA_PROVIDER;
    address public immutable AAVE_CONTRACT;
    address public immutable UNISWAP_UNIVERSAL_ROUTER;
    address public immutable PERMIT2;
    address public immutable WRAPPED_NATIVE;
    ICompoundConfigurator public immutable COMPOUND_CONFIGURATOR;
    address public immutable COMPOUND_REWARDS;
    address public immutable MERKL_DISTRIBUTOR;
    IMorphoStaticTyping public immutable MORPHO_MARKET;
    IVaultV2Factory public immutable MORPHO_VAULT_V2_FACTORY;
    IUniswapV2Factory public immutable UNISWAP_V2_FACTORY;
    address public immutable UNISWAP_V2_ROUTER02;
    address public immutable UNISWAP_NONFUNGIBLE_POSITION_MANAGER;
    address public immutable UNISWAP_V4_POSITION_MANAGER;
    IPoolManager public immutable UNISWAP_V4_POOL_MANAGER;
    address public immutable PANCAKE_NONFUNGIBLE_POSITION_MANAGER;
    address public immutable PANCAKE_MASTER_CHEF_V3;
    address public immutable PANCAKE_CAKE;
    address public immutable PANCAKE_UNIVERSAL_ROUTER;
    address public immutable PANCAKE_PERMIT2;
    address public immutable AERODROME_NONFUNGIBLE_POSITION_MANAGER;
    address public immutable AERODROME_CL_FACTORY;
    address public immutable AERODROME_NONFUNGIBLE_POSITION_MANAGER_V2;
    address public immutable AERODROME_CL_FACTORY_V2;
    address public immutable AERODROME_NONFUNGIBLE_POSITION_MANAGER_V3;
    address public immutable AERODROME_CL_FACTORY_V3;
    address public immutable AERODROME_UNIVERSAL_ROUTER;
    address public immutable AERODROME_UNIVERSAL_ROUTER_PERMIT2;
    address public immutable LIFI_DIAMOND;

    /// @notice Sets the protocol addresses; each one matches the immutable of the same name.
    constructor(
        address aave_data_provider,
        address aave_contract,
        address uniswap_universal_router,
        address permit2,
        address wrapped_native,
        address compound_configurator,
        address compound_rewards,
        address merkl_distributor,
        address morpho_market,
        address morpho_vault_v2_factory,
        address uniswap_v2_factory,
        address uniswap_v2_router02,
        address uniswap_v3_nonfungible_position_manager,
        address uniswap_v4_position_manager,
        address uniswap_v4_pool_manager,
        address pancake_nonfungible_position_manager,
        address pancake_master_chef_v3,
        address pancake_cake,
        address pancake_universal_router,
        address pancake_permit2,
        address aerodrome_nonfungible_position_manager,
        address aerodrome_cl_factory,
        address aerodrome_nonfungible_position_manager_v2,
        address aerodrome_cl_factory_v2,
        address aerodrome_nonfungible_position_manager_v3,
        address aerodrome_cl_factory_v3,
        address aerodrome_universal_router,
        address aerodrome_universal_router_permit2,
        address lifi_diamond
    ) {
        AAVE_DATA_PROVIDER = IAaveDataProvider(aave_data_provider);
        AAVE_CONTRACT = aave_contract;
        UNISWAP_UNIVERSAL_ROUTER = uniswap_universal_router;
        PERMIT2 = permit2;
        WRAPPED_NATIVE = wrapped_native;
        COMPOUND_CONFIGURATOR = ICompoundConfigurator(compound_configurator);
        COMPOUND_REWARDS = compound_rewards;
        MERKL_DISTRIBUTOR = merkl_distributor;
        MORPHO_MARKET = IMorphoStaticTyping(morpho_market);
        MORPHO_VAULT_V2_FACTORY = IVaultV2Factory(morpho_vault_v2_factory);
        UNISWAP_V2_FACTORY = IUniswapV2Factory(uniswap_v2_factory);
        UNISWAP_V2_ROUTER02 = uniswap_v2_router02;
        UNISWAP_NONFUNGIBLE_POSITION_MANAGER = uniswap_v3_nonfungible_position_manager;
        UNISWAP_V4_POSITION_MANAGER = uniswap_v4_position_manager;
        UNISWAP_V4_POOL_MANAGER = IPoolManager(uniswap_v4_pool_manager);
        PANCAKE_NONFUNGIBLE_POSITION_MANAGER = pancake_nonfungible_position_manager;
        PANCAKE_MASTER_CHEF_V3 = pancake_master_chef_v3;
        PANCAKE_CAKE = pancake_cake;
        PANCAKE_UNIVERSAL_ROUTER = pancake_universal_router;
        PANCAKE_PERMIT2 = pancake_permit2;
        AERODROME_NONFUNGIBLE_POSITION_MANAGER = aerodrome_nonfungible_position_manager;
        AERODROME_CL_FACTORY = aerodrome_cl_factory;
        AERODROME_NONFUNGIBLE_POSITION_MANAGER_V2 = aerodrome_nonfungible_position_manager_v2;
        AERODROME_CL_FACTORY_V2 = aerodrome_cl_factory_v2;
        AERODROME_NONFUNGIBLE_POSITION_MANAGER_V3 = aerodrome_nonfungible_position_manager_v3;
        AERODROME_CL_FACTORY_V3 = aerodrome_cl_factory_v3;
        AERODROME_UNIVERSAL_ROUTER = aerodrome_universal_router;
        AERODROME_UNIVERSAL_ROUTER_PERMIT2 = aerodrome_universal_router_permit2;
        LIFI_DIAMOND = lifi_diamond;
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

    /// @notice Reports the Protector's Aave position and every active position slot.
    /// @param protector Protector whose balances are reported.
    /// @param flags Activation flags of this reader's slots on the Protector.
    /// @return Tokens of the reported entries.
    /// @return Amounts in token units.
    /// @return Whether each entry is debt.
    function getTokenBalances(ProtectorV2 protector, bytes32 flags) external view
        returns (IERC20Extended[] memory, uint256[] memory, bool[] memory)
    {
        Balances memory _balances = allocateBalances(protector);

        if (flags & bytes32(uint256(1) << AAVE_INDEX) != 0) {
            AaveLibrary.addTokenBalances(_balances, protector, AAVE_DATA_PROVIDER);
        }

        for (uint16 i = COMPOUND_COMET_RANGE_START; i < AERODROME_RANGE_START + AERODROME_RANGE_LEN; i++) {
            uint8 contract_index = uint8(i);
            if (flags & bytes32(uint256(1) << contract_index) == 0) continue;
            if (_inRange(contract_index, COMPOUND_COMET_RANGE_START, COMPOUND_COMET_RANGE_LEN)) {
                _balances.addAll(CompoundCometLibrary.addTokenBalances(protector, contract_index));
            } else if (_inRange(contract_index, MORPHO_MARKET_RANGE_START, MORPHO_MARKET_RANGE_LEN)) {
                _balances.addAll(MorphoMarketLibrary.addTokenBalances(protector, MORPHO_MARKET, contract_index));
            } else if (_inRange(contract_index, MORPHO_EARN_RANGE_START, MORPHO_EARN_RANGE_LEN)) {
                _balances.addAll(MorphoEarnLibrary.addTokenBalances(protector, contract_index));
            } else if (_inRange(contract_index, UNISWAP_V2_RANGE_START, UNISWAP_V2_RANGE_LEN)) {
                _balances.addAll(UniswapV2Pool.addTokenBalances(protector, contract_index));
            } else if (_inRange(contract_index, UNISWAP_V3_RANGE_START, UNISWAP_V3_RANGE_LEN)) {
                UniswapV3PoolLibrary.addTokenBalance(
                    _balances,
                    protector,
                    protector.reader_data(IProtocolReaderV2(address(this)), contract_index),
                    UNISWAP_NONFUNGIBLE_POSITION_MANAGER
                );
            } else if (_inRange(contract_index, UNISWAP_V4_RANGE_START, UNISWAP_V4_RANGE_LEN)) {
                _balances.addAll(UniswapV4PoolLibrary.addTokenBalance(
                    protector, contract_index, UNISWAP_V4_POOL_MANAGER, UNISWAP_V4_POSITION_MANAGER
                ));
            } else if (_inRange(contract_index, PANCAKE_RANGE_START, PANCAKE_RANGE_LEN)) {
                _balances.addAll(PancakeLibrary.addTokenBalance(
                    protector,
                    contract_index,
                    PANCAKE_NONFUNGIBLE_POSITION_MANAGER,
                    PANCAKE_MASTER_CHEF_V3,
                    PANCAKE_CAKE
                ));
            } else if (_inRange(contract_index, AERODROME_RANGE_START, AERODROME_RANGE_LEN)) {
                _balances.addAll(AerodromeLibrary.addTokenBalance(
                    protector,
                    contract_index,
                    AERODROME_NONFUNGIBLE_POSITION_MANAGER,
                    AERODROME_CL_FACTORY,
                    AERODROME_NONFUNGIBLE_POSITION_MANAGER_V2,
                    AERODROME_CL_FACTORY_V2,
                    AERODROME_NONFUNGIBLE_POSITION_MANAGER_V3,
                    AERODROME_CL_FACTORY_V3
                ));
            }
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
        if (contract_index == PERMIT2_INDEX) {
            return Permit2Library.getActionTypeBySelector(selector, PERMIT2);
        }
        if (contract_index == UNIVERSAL_ROUTER_INDEX) {
            return UniswapUniversalSwapRouterLibrary.getActionTypeBySelector(selector, UNISWAP_UNIVERSAL_ROUTER, PERMIT2);
        }
        if (contract_index == AAVE_INDEX) {
            return AaveLibrary.getActionTypeBySelector(selector, AAVE_CONTRACT);
        }
        if (contract_index == NATIVE_UNWRAP_INDEX) {
            return NativeUnWrapLibrary.getActionTypeBySelector(selector, WRAPPED_NATIVE);
        }
        if (contract_index == COMPOUND_REWARDS_INDEX) {
            return CompoundRewardsLibrary.getActionTypeBySelector(selector, COMPOUND_REWARDS);
        }
        if (contract_index == MERKL_DISTRIBUTOR_INDEX) {
            return MerklLibrary.getActionTypeBySelector(selector, MERKL_DISTRIBUTOR);
        }
        if (contract_index == PANCAKE_SWAP_INDEX) {
            return PancakeUniversalSwapRouterLibrary.getActionTypeBySelector(
                selector, PANCAKE_UNIVERSAL_ROUTER, PANCAKE_PERMIT2
            );
        }
        if (contract_index == PANCAKE_PERMIT_INDEX) {
            return Permit2Library.getActionTypeBySelector(selector, PANCAKE_PERMIT2);
        }
        if (contract_index == AERODROME_SWAP_INDEX) {
            return AerodromeUniversalSwapRouterLibrary.getActionTypeBySelector(
                selector, AERODROME_UNIVERSAL_ROUTER, AERODROME_UNIVERSAL_ROUTER_PERMIT2
            );
        }
        if (contract_index == AERODROME_PERMIT_INDEX) {
            return Permit2Library.getActionTypeBySelector(selector, AERODROME_UNIVERSAL_ROUTER_PERMIT2);
        }
        if (contract_index == LIFI_INDEX) {
            return LiFiLibrary.getActionTypeBySelector(selector, LIFI_DIAMOND);
        }
        if (_inRange(contract_index, COMPOUND_COMET_RANGE_START, COMPOUND_COMET_RANGE_LEN)) {
            return CompoundCometLibrary.getActionTypeBySelector(protector, selector, contract_index);
        }
        if (
            _inRange(contract_index, MORPHO_MARKET_RANGE_START, MORPHO_MARKET_RANGE_LEN)
                || contract_index == MORPHO_FLASH_LOAN_INDEX
        ) {
            return MorphoMarketLibrary.getActionTypeBySelector(
                protector, selector, address(MORPHO_MARKET), contract_index,
                contract_index == MORPHO_FLASH_LOAN_INDEX
            );
        }
        if (_inRange(contract_index, MORPHO_EARN_RANGE_START, MORPHO_EARN_RANGE_LEN)) {
            return MorphoEarnLibrary.getActionTypeBySelector(protector, selector, contract_index);
        }
        if (_inRange(contract_index, UNISWAP_V2_RANGE_START, UNISWAP_V2_RANGE_LEN)) {
            return UniswapV2Pool.getActionTypeBySelector(protector, selector, UNISWAP_V2_ROUTER02, contract_index);
        }
        if (_inRange(contract_index, UNISWAP_V3_RANGE_START, UNISWAP_V3_RANGE_LEN)) {
            return UniswapV3PoolLibrary.getActionTypeBySelector(selector);
        }
        if (_inRange(contract_index, UNISWAP_V4_RANGE_START, UNISWAP_V4_RANGE_LEN)) {
            return UniswapV4PoolLibrary.getActionTypeBySelector(selector);
        }
        if (_inRange(contract_index, PANCAKE_RANGE_START, PANCAKE_RANGE_LEN)) {
            return PancakeLibrary.getActionTypeBySelector(selector);
        }
        if (_inRange(contract_index, AERODROME_RANGE_START, AERODROME_RANGE_LEN)) {
            return AerodromeLibrary.getActionTypeBySelector(selector);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Routes the reader_data check to the library of the contract index; a single-slot index rejects data.
    /// @param protector Protector storing the data.
    /// @param contract_index Contract index being written.
    /// @param data reader_data to store.
    /// @return True if the data may be stored.
    function checkReaderData(ProtectorV2 protector, uint8 contract_index, bytes calldata data) external view returns (bool) {
        if (_inRange(contract_index, COMPOUND_COMET_RANGE_START, COMPOUND_COMET_RANGE_LEN)) {
            return CompoundCometLibrary.isCometAllowed(
                protector,
                COMPOUND_CONFIGURATOR,
                contract_index,
                COMPOUND_COMET_RANGE_START,
                COMPOUND_COMET_RANGE_LEN,
                data
            );
        }
        if (_inRange(contract_index, MORPHO_MARKET_RANGE_START, MORPHO_MARKET_RANGE_LEN)) {
            return MorphoMarketLibrary.isMarketAllowed(
                protector,
                MORPHO_MARKET,
                contract_index,
                MORPHO_MARKET_RANGE_START,
                MORPHO_MARKET_RANGE_LEN,
                data
            );
        }
        if (_inRange(contract_index, MORPHO_EARN_RANGE_START, MORPHO_EARN_RANGE_LEN)) {
            return MorphoEarnLibrary.isVaultAllowed(
                protector,
                MORPHO_VAULT_V2_FACTORY,
                contract_index,
                MORPHO_EARN_RANGE_START,
                MORPHO_EARN_RANGE_LEN,
                data
            );
        }
        if (_inRange(contract_index, UNISWAP_V2_RANGE_START, UNISWAP_V2_RANGE_LEN)) {
            return UniswapV2Pool.isPairAllowed(
                protector,
                UNISWAP_V2_FACTORY,
                contract_index,
                UNISWAP_V2_RANGE_START,
                UNISWAP_V2_RANGE_LEN,
                data
            );
        }
        if (_inRange(contract_index, UNISWAP_V3_RANGE_START, UNISWAP_V3_RANGE_LEN)) {
            return UniswapV3PoolLibrary.checkReaderData(
                protector,
                IProtocolReaderV2(address(this)),
                contract_index,
                UNISWAP_V3_RANGE_START,
                UNISWAP_V3_RANGE_LEN,
                data,
                UNISWAP_NONFUNGIBLE_POSITION_MANAGER
            );
        }
        if (_inRange(contract_index, UNISWAP_V4_RANGE_START, UNISWAP_V4_RANGE_LEN)) {
            return UniswapV4PoolLibrary.checkReaderData(
                protector,
                contract_index,
                UNISWAP_V4_RANGE_START,
                UNISWAP_V4_RANGE_LEN,
                data,
                UNISWAP_V4_POSITION_MANAGER
            );
        }
        if (_inRange(contract_index, PANCAKE_RANGE_START, PANCAKE_RANGE_LEN)) {
            return PancakeLibrary.checkReaderData(
                protector,
                contract_index,
                PANCAKE_RANGE_START,
                PANCAKE_RANGE_LEN,
                data,
                PANCAKE_NONFUNGIBLE_POSITION_MANAGER,
                PANCAKE_MASTER_CHEF_V3
            );
        }
        if (_inRange(contract_index, AERODROME_RANGE_START, AERODROME_RANGE_LEN)) {
            return AerodromeLibrary.checkReaderData(
                protector,
                contract_index,
                AERODROME_RANGE_START,
                AERODROME_RANGE_LEN,
                data,
                AERODROME_NONFUNGIBLE_POSITION_MANAGER,
                AERODROME_CL_FACTORY,
                AERODROME_NONFUNGIBLE_POSITION_MANAGER_V2,
                AERODROME_CL_FACTORY_V2,
                AERODROME_NONFUNGIBLE_POSITION_MANAGER_V3,
                AERODROME_CL_FACTORY_V3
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
        if (contract_index == UNIVERSAL_ROUTER_INDEX) {
            return UniswapUniversalSwapRouterLibrary.getActionTypeByCalldata(
                protector, data, UNISWAP_UNIVERSAL_ROUTER, PERMIT2
            );
        }
        if (contract_index == AAVE_INDEX) {
            return AaveLibrary.getActionTypeByCalldata(protector, data, AAVE_CONTRACT);
        }
        if (contract_index == PANCAKE_SWAP_INDEX) {
            return PancakeUniversalSwapRouterLibrary.getActionTypeByCalldata(
                protector, data, PANCAKE_UNIVERSAL_ROUTER, PANCAKE_PERMIT2
            );
        }
        if (contract_index == AERODROME_SWAP_INDEX) {
            return AerodromeUniversalSwapRouterLibrary.getActionTypeByCalldata(
                protector, data, AERODROME_UNIVERSAL_ROUTER, AERODROME_UNIVERSAL_ROUTER_PERMIT2
            );
        }
        if (contract_index == LIFI_INDEX) {
            return LiFiLibrary.getActionTypeByCalldata(protector, data, LIFI_DIAMOND);
        }
        if (_inRange(contract_index, COMPOUND_COMET_RANGE_START, COMPOUND_COMET_RANGE_LEN)) {
            return CompoundCometLibrary.getActionTypeByCalldata(protector, data, contract_index);
        }
        if (
            _inRange(contract_index, MORPHO_MARKET_RANGE_START, MORPHO_MARKET_RANGE_LEN)
                || contract_index == MORPHO_FLASH_LOAN_INDEX
        ) {
            return MorphoMarketLibrary.getActionTypeByCalldata(
                protector, data, address(MORPHO_MARKET), contract_index,
                contract_index == MORPHO_FLASH_LOAN_INDEX
            );
        }
        if (_inRange(contract_index, MORPHO_EARN_RANGE_START, MORPHO_EARN_RANGE_LEN)) {
            return MorphoEarnLibrary.getActionTypeByCalldata(protector, data, contract_index);
        }
        if (_inRange(contract_index, UNISWAP_V2_RANGE_START, UNISWAP_V2_RANGE_LEN)) {
            return UniswapV2Pool.getActionTypeByCalldata(
                protector, data, contract_index, UNISWAP_V2_ROUTER02, UNISWAP_V2_FACTORY
            );
        }
        if (_inRange(contract_index, UNISWAP_V3_RANGE_START, UNISWAP_V3_RANGE_LEN)) {
            return UniswapV3PoolLibrary.getActionTypeByCalldata(
                protector, data, protector.reader_data(IProtocolReaderV2(address(this)), contract_index), UNISWAP_NONFUNGIBLE_POSITION_MANAGER
            );
        }
        if (_inRange(contract_index, UNISWAP_V4_RANGE_START, UNISWAP_V4_RANGE_LEN)) {
            return UniswapV4PoolLibrary.getActionTypeByCalldata(
                protector, contract_index, data, UNISWAP_V4_POSITION_MANAGER, PERMIT2
            );
        }
        if (_inRange(contract_index, PANCAKE_RANGE_START, PANCAKE_RANGE_LEN)) {
            return PancakeLibrary.getActionTypeByCalldata(
                protector,
                contract_index,
                data,
                PANCAKE_NONFUNGIBLE_POSITION_MANAGER,
                PANCAKE_MASTER_CHEF_V3
            );
        }
        if (_inRange(contract_index, AERODROME_RANGE_START, AERODROME_RANGE_LEN)) {
            return AerodromeLibrary.getActionTypeByCalldata(
                protector,
                contract_index,
                data,
                AERODROME_NONFUNGIBLE_POSITION_MANAGER,
                AERODROME_CL_FACTORY,
                AERODROME_NONFUNGIBLE_POSITION_MANAGER_V2,
                AERODROME_CL_FACTORY_V2,
                AERODROME_NONFUNGIBLE_POSITION_MANAGER_V3,
                AERODROME_CL_FACTORY_V3
            );
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }
}
