// SPDX-License-Identifier: LicenseRef-Curve-All-Rights-Reserved
// This identifier refers to the original Curve all-rights-reserved notices.
// https://github.com/curvefi/curve-core/blob/main/contracts/gauge/child_gauge/implementation/implementation_v_020.vy
// https://github.com/curvefi/curve-xchain-factory/blob/master/LICENSE
pragma solidity 0.8.30;

interface ICurveChildGauge {
    function period() external view returns (uint256);
    function period_timestamp(uint256 period) external view returns (uint256);
    function integrate_inv_supply(uint256 period) external view returns (uint256);
    function working_supply() external view returns (uint256);
    function inflation_rate(uint256 week) external view returns (uint256);
    function working_balances(address user) external view returns (uint256);
    function integrate_inv_supply_of(address user) external view returns (uint256);
    function integrate_fraction(address user) external view returns (uint256);
    function claimable_reward(address user, address reward_token) external view returns (uint256);
}
