// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import {Script, console} from "forge-std/Script.sol";
import {ProdReader1} from "../../src/protocolReaders/ProdReader1.sol";
import {ProdReader1DeploymentConfig} from "./ProdReader1DeploymentConfig.sol";

import {IPeripheryImmutableState as IAerodromePositionManagerFactory} from "../../src/interfaces/aerodrome/IPeripheryImmutableState.sol";

contract DeployProdReader1 is Script {
    function _requireGenerationPairing(address nonfungible_position_manager, address cl_factory) internal view {
        if (nonfungible_position_manager == address(0) && cl_factory == address(0)) return;
        require(
            nonfungible_position_manager != address(0) && cl_factory != address(0),
            "Aerodrome generation half-configured"
        );
        require(
            IAerodromePositionManagerFactory(nonfungible_position_manager).factory() == cl_factory,
            "Aerodrome position manager does not belong to the configured factory"
        );
    }

    function run() external {
        address deployer = vm.envAddress("DEPLOYER_ADDRESS");
        bytes32 deploymentSalt = vm.envBytes32("DEPLOYMENT_SALT");

        ProdReader1DeploymentConfig.ProdReader1Config memory config =
            ProdReader1DeploymentConfig.getConfigByChainId(block.chainid);
        string memory networkName = ProdReader1DeploymentConfig.getNetworkNameByChainId(block.chainid);

        require(
            (config.aaveDataProvider == address(0)) == (config.aavePool == address(0)),
            "Aave config must be fully set or fully empty"
        );
        require(config.uniswapUniversalRouter != address(0), "Uniswap universal router not set");
        require(config.permit2 != address(0), "Permit2 not set");
        require(config.wrappedNative != address(0), "Wrapped native not set");
        require(config.merklDistributor != address(0), "Merkl distributor not set");
        require(config.uniswapV2Factory != address(0), "Uniswap V2 factory not set");
        require(config.uniswapV2Router02 != address(0), "Uniswap V2 router not set");
        require(config.uniswapV3NonfungiblePositionManager != address(0), "Uniswap V3 NFPM not set");
        require(config.uniswapV4PositionManager != address(0), "Uniswap V4 position manager not set");
        require(config.uniswapV4PoolManager != address(0), "Uniswap V4 pool manager not set");
        require(config.lifiDiamond != address(0), "LiFi diamond not set");
        _requireGenerationPairing(config.aerodromeNonfungiblePositionManager, config.aerodromeClFactory);
        _requireGenerationPairing(config.aerodromeNonfungiblePositionManagerV2, config.aerodromeClFactoryV2);
        _requireGenerationPairing(config.aerodromeNonfungiblePositionManagerV3, config.aerodromeClFactoryV3);

        console.log("Deploying ProdReader1 to network:", networkName);
        console.log("Chain ID:", block.chainid);
        console.log("Deployer:", deployer);

        vm.startBroadcast(deployer);
        ProdReader1 reader = new ProdReader1{salt: deploymentSalt}(
            config.aaveDataProvider,
            config.aavePool,
            config.uniswapUniversalRouter,
            config.permit2,
            config.wrappedNative,
            config.compoundConfigurator,
            config.compoundRewards,
            config.merklDistributor,
            config.morphoMarket,
            config.morphoVaultV2Factory,
            config.uniswapV2Factory,
            config.uniswapV2Router02,
            config.uniswapV3NonfungiblePositionManager,
            config.uniswapV4PositionManager,
            config.uniswapV4PoolManager,
            config.pancakeNonfungiblePositionManager,
            config.pancakeMasterChefV3,
            config.pancakeCake,
            config.pancakeUniversalRouter,
            config.pancakePermit2,
            config.aerodromeNonfungiblePositionManager,
            config.aerodromeClFactory,
            config.aerodromeNonfungiblePositionManagerV2,
            config.aerodromeClFactoryV2,
            config.aerodromeNonfungiblePositionManagerV3,
            config.aerodromeClFactoryV3,
            config.aerodromeUniversalRouter,
            config.aerodromeUniversalRouterPermit2,
            config.lifiDiamond
        );
        vm.stopBroadcast();

        console.log("ProdReader1 deployed to:", address(reader));

        string memory filename = string.concat(vm.envString("DEPLOYMENT_OUTPUT_DIR"), "/", networkName, "-prod-reader-1.txt");
        vm.writeFile(
            filename,
            string(abi.encodePacked("Network: ", networkName, "\n", "ProdReader1: ", vm.toString(address(reader)), "\n"))
        );
        console.log("Deployment info saved to:", filename);
    }
}
