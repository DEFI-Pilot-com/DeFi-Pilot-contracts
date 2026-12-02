// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import {Script, console} from "forge-std/Script.sol";

contract DeployProdReader1Libraries is Script {
    function run() external {
        address deployer = vm.envAddress("DEPLOYER_ADDRESS");
        bytes32 deploymentSalt = vm.envBytes32("DEPLOYMENT_SALT");

        console.log("Deploying ProdReader1 libraries");
        console.log("Chain ID:", block.chainid);
        console.log("Deployer:", deployer);

        string[15] memory artifacts = [
            "aaveLibrary.sol:AaveLibrary",
            "aerodromeLibrary.sol:AerodromeLibrary",
            "aerodromeSwapLibrary.sol:AerodromeUniversalSwapRouterLibrary",
            "compoundCometLibrary.sol:CompoundCometLibrary",
            "compoundRewardsLibrary.sol:CompoundRewardsLibrary",
            "lifiLibrary.sol:LiFiLibrary",
            "merklLibrary.sol:MerklLibrary",
            "morphoEarnLibrary.sol:MorphoEarnLibrary",
            "morphoMarketLibrary.sol:MorphoMarketLibrary",
            "pancakeLibrary.sol:PancakeLibrary",
            "pancakeSwapLibrary.sol:PancakeUniversalSwapRouterLibrary",
            "uniswapSwapLibrary.sol:UniswapUniversalSwapRouterLibrary",
            "uniswapV2Pool.sol:UniswapV2Pool",
            "uniswapV3PoolLibrary.sol:UniswapV3PoolLibrary",
            "uniswapV4PoolLibrary.sol:UniswapV4PoolLibrary"
        ];

        string memory libraries;

        vm.startBroadcast(deployer);
        for (uint256 i; i < artifacts.length; i++) {
            address deployed = _deploy(artifacts[i], keccak256(abi.encode(deploymentSalt, i)));
            console.log(artifacts[i], deployed);
            libraries = string(
                abi.encodePacked(
                    libraries, i == 0 ? "" : ",", "src/protocolReaders/", artifacts[i], ":", vm.toString(deployed)
                )
            );
        }
        vm.stopBroadcast();

        string memory filename = string.concat(vm.envString("DEPLOYMENT_OUTPUT_DIR"), "/prod-reader-1-libraries.txt");
        vm.writeFile(filename, string(abi.encodePacked("LIBRARIES=", libraries, "\n")));
        console.log("SUCCESS: Libraries info saved to:", filename);
    }

    function _deploy(string memory artifact, bytes32 salt) internal returns (address deployed) {
        bytes memory bytecode = vm.getCode(artifact);
        assembly ("memory-safe") {
            deployed := create2(0, add(bytecode, 0x20), mload(bytecode), salt)
        }
        require(deployed != address(0), "Library deployment failed");
    }
}
