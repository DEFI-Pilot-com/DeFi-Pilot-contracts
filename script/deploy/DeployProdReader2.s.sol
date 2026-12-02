// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import {Script, console} from "forge-std/Script.sol";
import {ProdReader2} from "../../src/protocolReaders/ProdReader2.sol";
import {ProdReader2DeploymentConfig} from "./ProdReader2DeploymentConfig.sol";

contract DeployProdReader2 is Script {
    function run() external {
        address deployer = vm.envAddress("DEPLOYER_ADDRESS");
        bytes32 deploymentSalt = vm.envBytes32("DEPLOYMENT_SALT");

        ProdReader2DeploymentConfig.ProdReader2Config memory config =
            ProdReader2DeploymentConfig.getConfigByChainId(block.chainid);
        string memory networkName = ProdReader2DeploymentConfig.getNetworkNameByChainId(block.chainid);

        console.log("Deploying ProdReader2 to network:", networkName);
        console.log("Chain ID:", block.chainid);
        console.log("Deployer:", deployer);

        vm.startBroadcast(deployer);
        ProdReader2 reader = new ProdReader2{salt: deploymentSalt}(
            config.curveMetaRegistry,
            config.curveStableswapNgFactory,
            config.convexMetaRegistry,
            config.convexBooster,
            config.stakeDaoMetaRegistry,
            config.stakeDaoAccountant,
            config.pendleRouter,
            config.pendleOracle,
            config.pendleMarketFactory,
            config.pendleMarketFactoryV3,
            config.pendleMarketFactoryV4,
            config.pendleMarketFactoryV5,
            config.pendleMarketFactoryV6,
            config.pendleGaugeController,
            config.fluidLendingResolver,
            config.fluidVaultResolver,
            config.eulerEVC,
            config.eulerEVaultFactory,
            config.eulerEarnFactory,
            config.gmxDataStore,
            config.gmxReader,
            config.gmxRouter,
            config.gmxApprovalRouter
        );
        vm.stopBroadcast();

        console.log("ProdReader2 deployed to:", address(reader));

        string memory filename = string.concat(vm.envString("DEPLOYMENT_OUTPUT_DIR"), "/", networkName, "-prod-reader-2.txt");
        vm.writeFile(
            filename,
            string(abi.encodePacked("Network: ", networkName, "\n", "ProdReader2: ", vm.toString(address(reader)), "\n"))
        );
        console.log("Deployment info saved to:", filename);
    }
}
