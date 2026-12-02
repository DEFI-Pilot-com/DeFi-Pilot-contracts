// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import {Script, console} from "forge-std/Script.sol";
import {ProtectorV2, Config} from "../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {ICCTPTokenMessengerV2, ICCTPMessageTransmitterV2} from "../../src/interfaces/circle/CCTPV2Interfaces.sol";
import {DeploymentConfigV2} from "./DeploymentConfigV2.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";

contract DeployProtectorV2Enhanced is Script {
    function run() external {
        uint256 expectedChainId = vm.envOr("PROTECTOR_CHAIN_ID", uint256(0));
        require(expectedChainId == 0 || block.chainid == expectedChainId, "RPC chain ID does not match NETWORK");
        address deployer = vm.envAddress("DEPLOYER_ADDRESS");
        bytes32 deploymentSalt = vm.envBytes32("DEPLOYMENT_SALT");

        Config memory config = DeploymentConfigV2.getConfigByChainId(block.chainid);
        string memory networkName = DeploymentConfigV2.getNetworkNameByChainId(block.chainid);

        config.pilot = vm.envAddress("PILOT_ADDRESS");
        config.platform = vm.envAddress("PLATFORM_ADDRESS");
        config.whitelist_enabled = vm.envOr("WHITELIST_ENABLED", config.whitelist_enabled);

        require(config.pilot != address(0), "PILOT_ADDRESS must be set");
        require(config.platform != address(0), "PLATFORM_ADDRESS must be set");
        require(config.pilot != config.platform, "Pilot and Platform must differ");

        bool cctpEnabled = address(config.cctp_token_messenger) != address(0);
        if (cctpEnabled) {
            config.usdc = IERC20Extended(vm.envOr("USDC_ADDRESS", address(config.usdc)));
            uint256 cctpDomain = vm.envOr("CCTP_DOMAIN", uint256(config.cctp_domain));
            config.cctp_token_messenger =
                ICCTPTokenMessengerV2(vm.envOr("CCTP_TOKEN_MESSENGER", address(config.cctp_token_messenger)));
            config.cctp_message_transmitter = ICCTPMessageTransmitterV2(
                vm.envOr("CCTP_MESSAGE_TRANSMITTER", address(config.cctp_message_transmitter))
            );
            require(address(config.cctp_token_messenger).code.length != 0, "CCTP messenger has no code");
            require(address(config.cctp_message_transmitter).code.length != 0, "CCTP transmitter has no code");
            require(
                config.cctp_message_transmitter.localDomain() == cctpDomain, "CCTP domain does not match transmitter"
            );
            config.cctp_domain = uint32(cctpDomain);
        }
        require(config.main_token != IERC20Extended(address(0)), "Main token address not configured");
        require(config.usdc != IERC20Extended(address(0)), "Migration token address not configured");

        address reader = vm.envOr("PROTOCOL_READER_ADDRESS", address(0));
        uint256 permissions = vm.envOr("PROTOCOL_READER_PERMISSIONS", uint256(0));
        if (reader != address(0) || permissions != 0) {
            require(reader.code.length != 0, "PROTOCOL_READER_ADDRESS must point to a deployed reader");
            require(permissions != 0, "PROTOCOL_READER_PERMISSIONS must be set");
            config.protocol_readers = new IProtocolReaderV2[](1);
            config.protocol_readers[0] = IProtocolReaderV2(reader);
            config.contract_permissions = new bytes32[](1);
            config.contract_permissions[0] = bytes32(permissions);
        }
        require(config.protocol_readers.length == config.contract_permissions.length, "Config arrays mismatch");

        console.log("Deploying ProtectorV2 to network:", networkName);
        console.log("Chain ID:", block.chainid);
        console.log("Pilot Address:", config.pilot);
        console.log("Platform Address:", config.platform);
        console.log("Main Token:", address(config.main_token));
        console.log("Whitelist Enabled:", config.whitelist_enabled);
        console.log("CCTP Enabled:", cctpEnabled);
        if (cctpEnabled) {
            console.log("USDC:", address(config.usdc));
            console.log("CCTP Domain:", config.cctp_domain);
            console.log("CCTP Token Messenger:", address(config.cctp_token_messenger));
            console.log("CCTP Message Transmitter:", address(config.cctp_message_transmitter));
        }
        console.log("Protocol Readers:", config.protocol_readers.length);
        console.log("Deployer:", deployer);

        vm.startBroadcast(deployer);
        ProtectorV2 protector = new ProtectorV2{salt: deploymentSalt}(config);

        console.log("\n=== DEPLOYMENT RESULTS ===");
        console.log("ProtectorV2 deployed to:", address(protector));
        console.log("LP Token deployed to:", address(protector.LP_TOKEN()));
        console.log("Main Token:", address(protector.MAIN_TOKEN()));
        console.log("Pilot Address:", protector.pilot());
        console.log("Platform Address:", protector.platform());

        vm.stopBroadcast();

        _verifyDeployment(protector);
        _saveDeploymentInfo(protector, networkName);
    }

    function _verifyDeployment(ProtectorV2 protector) internal view {
        require(address(protector) != address(0), "ProtectorV2 deployment failed");
        require(address(protector.LP_TOKEN()) != address(0), "LP Token deployment failed");
        require(address(protector.MAIN_TOKEN()) != address(0), "Main token not set");
        require(protector.pilot() != address(0), "Pilot address not set");
        require(protector.platform() != address(0), "Platform address not set");

        console.log("SUCCESS: Deployment verification passed");
    }

    function _saveDeploymentInfo(ProtectorV2 protector, string memory networkName) internal {
        string memory deploymentInfo = string(
            abi.encodePacked(
                "Network: ",
                networkName,
                "\n",
                "ProtectorV2: ",
                vm.toString(address(protector)),
                "\n",
                "LP Token: ",
                vm.toString(address(protector.LP_TOKEN())),
                "\n",
                "Main Token: ",
                vm.toString(address(protector.MAIN_TOKEN())),
                "\n",
                "Pilot Address: ",
                vm.toString(protector.pilot()),
                "\n",
                "Platform Address: ",
                vm.toString(protector.platform()),
                "\n"
            )
        );

        string memory filename = string.concat(vm.envString("DEPLOYMENT_OUTPUT_DIR"), "/", networkName, "-v2.txt");
        vm.writeFile(filename, deploymentInfo);

        console.log("SUCCESS: Deployment info saved to:", filename);
    }
}
