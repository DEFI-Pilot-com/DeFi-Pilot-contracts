// SPDX-License-Identifier: MIT AND LicenseRef-Curve-All-Rights-Reserved
// LicenseRef-Curve-All-Rights-Reserved refers to the original Curve source notices.
// Cross-chain gauges
// https://github.com/curvefi/curve-core/blob/main/contracts/gauge/child_gauge/implementation/implementation_v_020.vy
// https://github.com/curvefi/curve-xchain-factory/blob/master/LICENSE
// Mainnet StableSwap NG gauge
// https://etherscan.io/address/0x9da75997624C697444958aDeD6790bfCa96Af19A#code
pragma solidity 0.8.30;

interface ICurveGaugeRewards {
    function factory() external view returns (address);
    function period() external view returns (uint256);
    function period_timestamp(uint256 period) external view returns (uint256);
    function integrate_inv_supply(uint256 period) external view returns (uint256);
    function integrate_fraction(address account) external view returns (uint256);
    function integrate_inv_supply_of(address account) external view returns (uint256);
    function working_balances(address account) external view returns (uint256);
    function working_supply() external view returns (uint256);
    function inflation_rate(uint256 week) external view returns (uint256);
    function inflation_rate() external view returns (uint256);
    function future_epoch_time() external view returns (uint256);
    function is_killed() external view returns (bool);
}

interface ICurveRewardsMinter {
    function minted(address account, address gauge) external view returns (uint256);
    function controller() external view returns (address);
}

interface ICurveEmissionToken {
    function rate() external view returns (uint256);
    function start_epoch_time() external view returns (uint256);
}

interface ICurveRewardsController {
    function time_weight(address gauge) external view returns (uint256);
    function time_total() external view returns (uint256);
    function gauge_relative_weight(address gauge, uint256 time) external view returns (uint256);
}
