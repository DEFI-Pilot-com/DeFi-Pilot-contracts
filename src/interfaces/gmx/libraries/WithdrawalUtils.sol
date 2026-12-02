// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

/// @notice Calldata layout for `ExchangeRouter.createWithdrawal(CreateWithdrawalParams)` in GMX V2.
/// @dev    Mirrors `gmx-io/gmx-synthetics` `contracts/withdrawal/WithdrawalUtils.sol`. Distinct from
///         `Withdrawal.Props` (on-chain storage layout) because the router fills in `account`,
///         `updatedAtTime`, `srcChainId` itself from `msg.sender` / block context.
library WithdrawalUtils {
    struct CreateWithdrawalParamsAddresses {
        address receiver;
        address callbackContract;
        address uiFeeReceiver;
        address market;
        address[] longTokenSwapPath;
        address[] shortTokenSwapPath;
    }

    struct CreateWithdrawalParams {
        CreateWithdrawalParamsAddresses addresses;
        uint256 minLongTokenAmount;
        uint256 minShortTokenAmount;
        bool shouldUnwrapNativeToken;
        uint256 executionFee;
        uint256 callbackGasLimit;
        bytes32[] dataList;
    }
}
