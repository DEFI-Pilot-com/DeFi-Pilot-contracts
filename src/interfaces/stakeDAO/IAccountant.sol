// SPDX-License-Identifier: MIT
pragma solidity ^0.8.7;

interface IAccountant {
    function totalSupply(address asset) external view returns (uint128);
    function balanceOf(address asset, address account) external view returns (uint128);

    function claim(address[] calldata _gauges, bytes[] calldata harvestData) external;

    function REWARD_TOKEN() external view returns (address);
    function PROTOCOL_CONTROLLER() external view returns (address);
    function PROTOCOL_ID() external view returns (bytes4);
    function SCALING_FACTOR() external view returns (uint128);
    function MIN_MEANINGFUL_REWARDS() external view returns (uint128);
    function getProtocolFeePercent() external view returns (uint128);
    function getHarvestFeePercent() external view returns (uint128);
    function vaults(address vault)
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
    function accounts(address vault, address account)
        external
        view
        returns (uint128 balance, uint256 integral, uint256 pendingRewards);
}
