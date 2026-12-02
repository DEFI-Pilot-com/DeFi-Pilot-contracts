// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import {Test} from "forge-std/Test.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {ProtectorV2, Config} from "../../src/ProtectorV2.sol";

contract Create2DeployerTest {
    function deploy(bytes32 salt, bytes memory initCode) external returns (address deployed) {
        assembly {
            deployed := create2(0, add(initCode, 0x20), mload(initCode), salt)
        }
        require(deployed != address(0), "CREATE2_DEPLOY_FAILED");
    }
}

contract CreateDeployerTest {
    function deploy(bytes memory initCode) external returns (address deployed) {
        assembly {
            deployed := create(0, add(initCode, 0x20), mload(initCode))
        }
        require(deployed != address(0), "CREATE_DEPLOY_FAILED");
    }
}

contract Create2DeployTest is Test {
    function test_Create2ThenCreate_SameAddresses_ArbitrumBase() external {
        uint256 arbFork = vm.createFork(vm.envString("ALCHEMY_ARBITRUM_URL"));
        uint256 baseFork = vm.createFork(vm.envString("ALCHEMY_BASE_URL"));

        address wallet = makeAddr("wallet");
        address pilot = makeAddr("pilot");
        address platform = makeAddr("platform");
        uint64 create2DeployerNonce = 111;
        bytes32 createDeployerSalt = keccak256(abi.encodePacked("create-deployer"));

        vm.selectFork(arbFork);
        vm.setNonceUnsafe(wallet, create2DeployerNonce);
        vm.startPrank(wallet);
        Create2DeployerTest arbCreate2Deployer = new Create2DeployerTest();
        vm.setNonceUnsafe(wallet, 1);
        address arbCreateDeployerAddress = arbCreate2Deployer.deploy(createDeployerSalt, type(CreateDeployerTest).creationCode);
        vm.stopPrank();

        vm.selectFork(baseFork);
        vm.setNonceUnsafe(wallet, create2DeployerNonce);
        vm.startPrank(wallet);
        Create2DeployerTest baseCreate2Deployer = new Create2DeployerTest();
        vm.setNonceUnsafe(wallet, 100);
        address baseCreateDeployerAddress = baseCreate2Deployer.deploy(createDeployerSalt, type(CreateDeployerTest).creationCode);
        vm.stopPrank();

        assertEq(address(arbCreate2Deployer), address(baseCreate2Deployer));
        assertEq(arbCreateDeployerAddress, baseCreateDeployerAddress);

        vm.selectFork(arbFork);
        Config memory arbConfig = DeploymentConfigV2.getArbitrumMainnetConfig();
        arbConfig.pilot = pilot;
        arbConfig.platform = platform;
        bytes memory arbProtectorInitCode = abi.encodePacked(type(ProtectorV2).creationCode, abi.encode(arbConfig));
        vm.prank(wallet);
        address arbProtectorAddress = CreateDeployerTest(arbCreateDeployerAddress).deploy(arbProtectorInitCode);

        vm.selectFork(baseFork);
        Config memory baseConfig = DeploymentConfigV2.getBaseMainnetConfig();
        baseConfig.pilot = pilot;
        baseConfig.platform = platform;
        bytes memory baseProtectorInitCode = abi.encodePacked(type(ProtectorV2).creationCode, abi.encode(baseConfig));
        vm.prank(wallet);
        address baseProtectorAddress = CreateDeployerTest(baseCreateDeployerAddress).deploy(baseProtectorInitCode);

        assertEq(arbProtectorAddress, baseProtectorAddress);
    }

    function test_DeploymentTemplates_SetANonZeroActionLock() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"));
        assertGt(DeploymentConfigV2.getArbitrumMainnetConfig().action_lock_seconds, 0, "Arbitrum template");
        vm.createSelectFork(vm.envString("ALCHEMY_BASE_URL"));
        assertGt(DeploymentConfigV2.getBaseMainnetConfig().action_lock_seconds, 0, "Base template");
        vm.createSelectFork(vm.envString("ALCHEMY_OP_URL"));
        assertGt(DeploymentConfigV2.getOptimismMainnetConfig().action_lock_seconds, 0, "Optimism template");
    }
}
