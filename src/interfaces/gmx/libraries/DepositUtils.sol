// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

/// @notice Calldata layout for `ExchangeRouter.createDeposit(CreateDepositParams)` in GMX V2.
/// @dev    Mirrors `gmx-io/gmx-synthetics` `contracts/deposit/DepositUtils.sol`. Distinct from
///         `Deposit.Props` (on-chain storage layout) because the router fills in `account`,
///         `initialLongTokenAmount`, `initialShortTokenAmount`, `updatedAtTime`, `srcChainId`
///         itself from `msg.sender` / `recordTransferIn` / block context.
library DepositUtils {
    struct CreateDepositParamsAddresses {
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
        CreateDepositParamsAddresses addresses;
        uint256 minMarketTokens;
        bool shouldUnwrapNativeToken;
        uint256 executionFee;
        uint256 callbackGasLimit;
        bytes32[] dataList;
    }
}
