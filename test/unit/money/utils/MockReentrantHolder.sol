// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

contract MockReentrantHolder {
    address public immutable protector;
    bytes public reentrantCall;
    bool public reentered;
    bool public reentrantCallSucceeded;
    bytes public reentrantCallResult;

    constructor(address protectorAddress) {
        protector = protectorAddress;
    }

    function setReentrantCall(bytes calldata data) external {
        reentrantCall = data;
    }

    function approve(address, uint256) external returns (bool) {
        if (!reentered && reentrantCall.length > 0) {
            reentered = true;
            (reentrantCallSucceeded, reentrantCallResult) = protector.call(reentrantCall);
        }
        return true;
    }
}
