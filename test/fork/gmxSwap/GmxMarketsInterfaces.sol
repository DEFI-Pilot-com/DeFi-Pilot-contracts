// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

interface IGmxExchangeRouter {
    struct DepositAddresses {
        address receiver;
        address callbackContract;
        address uiFeeReceiver;
        address market;
        address initialLongToken;
        address initialShortToken;
        address[] longTokenSwapPath;
        address[] shortTokenSwapPath;
    }

    struct CreateDepositParams {
        DepositAddresses addresses;
        uint256 minMarketTokens;
        bool shouldUnwrapNativeToken;
        uint256 executionFee;
        uint256 callbackGasLimit;
        bytes32[] dataList;
    }

    struct WithdrawalAddresses {
        address receiver;
        address callbackContract;
        address uiFeeReceiver;
        address market;
        address[] longTokenSwapPath;
        address[] shortTokenSwapPath;
    }

    struct CreateWithdrawalParams {
        WithdrawalAddresses addresses;
        uint256 minLongTokenAmount;
        uint256 minShortTokenAmount;
        bool shouldUnwrapNativeToken;
        uint256 executionFee;
        uint256 callbackGasLimit;
        bytes32[] dataList;
    }

    struct ShiftAddresses {
        address receiver;
        address callbackContract;
        address uiFeeReceiver;
        address fromMarket;
        address toMarket;
    }

    struct CreateShiftParams {
        ShiftAddresses addresses;
        uint256 minMarketTokens;
        uint256 executionFee;
        uint256 callbackGasLimit;
        bytes32[] dataList;
    }

    function multicall(bytes[] calldata data) external payable returns (bytes[] memory);
    function sendWnt(address receiver, uint256 amount) external payable;
    function sendTokens(address token, address receiver, uint256 amount) external payable;
    function createDeposit(CreateDepositParams calldata params) external payable returns (bytes32);
    function createWithdrawal(CreateWithdrawalParams calldata params) external payable returns (bytes32);
    function createShift(CreateShiftParams calldata params) external payable returns (bytes32);
    function cancelDeposit(bytes32 key) external payable;
    function cancelWithdrawal(bytes32 key) external payable;
    function depositHandler() external view returns (address);
    function withdrawalHandler() external view returns (address);
}

struct GmxSetPricesParams {
    address[] tokens;
    address[] providers;
    bytes[] data;
}

/// @notice OracleUtils.ValidatedPrice of the deployed GMX Oracle 0x26C02F22…842f (deployments/arbitrum/Oracle.json,
///         release_2.2.1): seven fields, raw prices included.
struct GmxValidatedPrice {
    address token;
    uint256 min;
    uint256 max;
    uint256 rawMin;
    uint256 rawMax;
    uint256 timestamp;
    address provider;
}

interface IGmxHandler {
    function oracle() external view returns (address);
    function executeDeposit(bytes32 key, GmxSetPricesParams calldata oracleParams) external;
    function executeWithdrawal(bytes32 key, GmxSetPricesParams calldata oracleParams) external;
}

interface IGmxOracleProvider {
    function getOraclePrice(address token, bytes memory data) external returns (GmxValidatedPrice memory);
}

interface IGmxDataStore {
    function getAddress(bytes32 key) external view returns (address);
    function getUint(bytes32 key) external view returns (uint256);
    function getBytes32Count(bytes32 key) external view returns (uint256);
    function getBytes32ValuesAt(bytes32 key, uint256 start, uint256 end) external view returns (bytes32[] memory);
}

interface IGmxRoleStore {
    function hasRole(address account, bytes32 roleKey) external view returns (bool);
    function grantRole(address account, bytes32 roleKey) external;
    function revokeRole(address account, bytes32 roleKey) external;
}

interface IGmxMarketReader {
    struct MarketProps {
        address marketToken;
        address indexToken;
        address longToken;
        address shortToken;
    }

    function getMarket(address dataStore, address key) external view returns (MarketProps memory);
}
