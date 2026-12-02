// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

interface IStakeDaoAccountant {
    function REWARD_TOKEN() external view returns (address);

    /// @dev Exactly the same three calls the reader computes with
    ///      (`stakeDAOVaultLibrary`): the accrued amount lives not in the vault but in
    ///      the accountant, and without them the viewer sees the reward as zero where the
    ///      reader holds it in the balance.
    function SCALING_FACTOR() external view returns (uint128);

    function accounts(
        address vault,
        address account
    )
        external
        view
        returns (uint128 balance, uint256 integral, uint256 pendingRewards);

    function vaults(
        address vault
    )
        external
        view
        returns (
            uint256 integral,
            uint128 supply,
            uint128 feeSubjectAmount,
            uint128 totalAmount,
            uint128 netCredited,
            uint128 reservedHarvestFee,
            uint128 reservedProtocolFee
        );
}
