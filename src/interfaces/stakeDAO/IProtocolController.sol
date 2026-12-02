// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

interface IProtocolController {
    function accountant(bytes4 protocolId) external view returns (address);
    function strategy(bytes4 protocolId) external view returns (address);
    function allocator(bytes4 protocolId) external view returns (address);

    function gauge(address gauge)
        external
        view
        returns (address vault, address asset, address rewardReceiver, bytes4 protocolId, bool isShutdown);
}
