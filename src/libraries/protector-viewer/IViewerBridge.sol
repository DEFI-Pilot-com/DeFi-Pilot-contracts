// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

/// @notice Whoever is asked "which bridge do you look at".
interface IHasBridge {
    function BRIDGE() external view returns (address);
}

/// @notice The little the configuration snapshot needs from the router.
interface IBridgeRouterView {
    function bridge_implementation() external view returns (address);

    function MAINTAINER() external view returns (address);

    function isBridgeRegistered(address) external view returns (bool);
}
