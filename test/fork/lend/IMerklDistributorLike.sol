// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

interface IMerklDistributorLike {
    struct MerkleTree {
        bytes32 merkleRoot;
        bytes32 ipfsHash;
    }

    function updateTree(MerkleTree calldata tree) external;
    function getMerkleRoot() external view returns (bytes32);
    function endOfDisputePeriod() external view returns (uint48);
    function accessControlManager() external view returns (address);
    function claimed(address user, address token) external view returns (uint208, uint48, bytes32);
}
