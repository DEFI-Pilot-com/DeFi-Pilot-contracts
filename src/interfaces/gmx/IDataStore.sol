// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

interface IDataStore {
    function getBytes32ValuesAt(
        bytes32 setKey,
        uint256 start,
        uint256 end
    ) external view returns (bytes32[] memory);

    function getUint(bytes32 key) external view returns (uint256);
}


