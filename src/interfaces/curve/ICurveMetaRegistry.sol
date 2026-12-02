// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

interface ICurveMetaRegistry {
    function get_lp_token(address pool) external view returns (address);
    function get_pool_from_lp_token(address lp) external view returns (address);

    function get_coins(address pool) external view returns (address[8] memory);
    function get_balances(address pool) external view returns (uint256[8] memory);

    function get_underlying_coins(address pool) external view returns (address[8] memory);
    function get_underlying_balances(address pool) external view returns (uint256[8] memory);
}
