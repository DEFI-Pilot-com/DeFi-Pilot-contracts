// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {ProdReader1} from "../../src/protocolReaders/ProdReader1.sol";
import {ProtectorTestBase} from "../helpers/ProtectorTestBase.sol";

contract NativeUnwrapTest is ProtectorTestBase {
    address internal constant WETH = 0x4200000000000000000000000000000000000006;

    uint8 internal constant NATIVE_UNWRAP_INDEX = 3;

    uint256 internal constant TEST_ACTION_BALANCE_DELTA_LIMIT = 5e17;
    uint256 internal constant TEST_ACCUMULATED_DECREASE_LIMIT = 8e17;

    ProdReader1 internal reader;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_OP_URL"));

        reader = new ProdReader1(
            address(0),
            address(0),
            address(0),
            address(0),
            WETH,
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0)
        );

        protector = new ProtectorV2(_buildConfigWithReader());
    }

    function test_PerformMultipleActions_NativeWrap() external {
        uint256 amount = 0.05 ether;
        vm.deal(address(protector), amount);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(NATIVE_UNWRAP_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _nativeWrap(amount);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore + amount);
        assertEq(address(protector).balance, 0);
    }

    function test_PerformMultipleActions_NativeUnwrap() external {
        uint256 amount = 0.05 ether;
        deal(WETH, address(protector), amount);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(NATIVE_UNWRAP_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        uint256 ethBefore = address(protector).balance;

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _nativeUnwrap(amount);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), 0);
        assertEq(address(protector).balance, ethBefore + amount);
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getOptimismMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.action_balance_delta_limit = TEST_ACTION_BALANCE_DELTA_LIMIT;
        config.accumulated_decrease_limit = TEST_ACCUMULATED_DECREASE_LIMIT;
    }

    // --- Native wrap actions ---

    function _nativeWrap(uint256 amount) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: NATIVE_UNWRAP_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: amount,
            data: abi.encodeWithSignature("deposit()"),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _nativeUnwrap(uint256 amount) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: NATIVE_UNWRAP_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature("withdraw(uint256)", amount),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
