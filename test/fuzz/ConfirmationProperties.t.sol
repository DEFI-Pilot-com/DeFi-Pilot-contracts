// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, ProtectorExtension, Config, ProtocolAction} from "../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IERC1271} from "@openzeppelin/contracts/interfaces/IERC1271.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {maintenanceReaderProd} from "../../src/protocolReaders/maintenanceReaderProd.sol";
import {MockProtectorTestBase, MainTokenKind, ProtectorParams} from "../helpers/MockProtectorTestBase.sol";
import {ConfirmationSignatures} from "../helpers/ConfirmationSignatures.sol";

contract ConfirmationContractWallet is IERC1271 {
    address public immutable owner;

    constructor(address walletOwner) {
        owner = walletOwner;
    }

    function isValidSignature(bytes32 hash, bytes calldata signature) external view returns (bytes4) {
        if (signature.length < 65) return bytes4(0xffffffff);
        (address recovered,,) = ECDSA.tryRecoverCalldata(hash, signature[:65]);
        return recovered == owner ? IERC1271.isValidSignature.selector : bytes4(0xffffffff);
    }
}

abstract contract ConfirmationPropertiesBase is MockProtectorTestBase {
    address internal USER = makeAddr("user");
    maintenanceReaderProd internal maintenanceReader;

    function _isContractPlatform() internal pure virtual returns (bool);

    function setUp() public {
        PLATFORM = _isContractPlatform()
            ? address(new ConfirmationContractWallet(vm.addr(PLATFORM_PRIVATE_KEY)))
            : vm.addr(PLATFORM_PRIVATE_KEY);
        ProtectorParams memory params = ProtectorParams(MainTokenKind.USDC, 0, 0, 0, 0, 0, type(uint128).max);
        _deployTokens(params);
        maintenanceReader = new maintenanceReaderProd(makeAddr("maintainer"));
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(maintenanceReader));
        bytes32[] memory permissions = new bytes32[](1);
        permissions[0] = bytes32(uint256(1));
        Config memory config = _buildConfig(params, readers, permissions);
        config.action_lock_seconds = 1;
        config.sequencer_feed_address = mainTokenFeed;
        protector = new ProtectorV2(config);

        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");
        mainToken.mint(USER, 1000e6);
        vm.prank(USER);
        mainToken.approve(address(protector), type(uint256).max);
        vm.prank(PILOT);
        protector.increaseUserLiquidity(1000e6, USER, "");
    }

    function test_ToggleActiveState_ConfirmerReactivatesFundedStrategy() public {
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");
        bytes memory signature = _signConfirmation(keccak256(abi.encode(ProtectorExtension.toggleActiveState.selector)));
        uint256 stateBefore = protector.state();

        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState(signature);

        assertGe(protector.state(), 1 << 255);
        assertEq(uint208(protector.state()), uint208(stateBefore) + 1);
        assertEq(protector.LP_TOKEN().balanceOf(USER), 1000e6);
    }

    function testFuzz_ToggleWhitelisted_ConfirmationBindsUser(address changedUser) public {
        vm.assume(changedUser != USER);
        bytes memory signature =
            _signConfirmation(keccak256(abi.encode(ProtectorExtension.toggleWhitelisted.selector, USER)));
        uint256 stateBefore = protector.state();

        vm.expectRevert(bytes("E_06"));
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleWhitelisted(changedUser, signature);

        assertEq(protector.state(), stateBefore);

        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleWhitelisted(USER, signature);

        assertEq(protector.state(), stateBefore + 1);
    }

    function testFuzz_IncreaseUserLiquidity_ConfirmationBindsAmountAndUser(bool changeUser) public {
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(1e18, USER);
        mainToken.mint(address(protector), 100e6);
        bytes memory signature = _signConfirmation(
            keccak256(abi.encode(ProtectorV2.increaseUserLiquidity.selector, uint256(25e6), USER))
        );
        uint256 stateBefore = protector.state();

        vm.expectRevert(bytes("E_23"));
        vm.prank(PILOT);
        protector.increaseUserLiquidity(changeUser ? 25e6 : 26e6, changeUser ? makeAddr("anotherUser") : USER, signature);

        assertEq(protector.state(), stateBefore);
        assertEq(protector.LP_TOKEN().totalSupply(), 0);

        vm.prank(PILOT);
        protector.increaseUserLiquidity(25e6, USER, signature);

        assertEq(protector.LP_TOKEN().balanceOf(USER), 25e6);
        assertEq(mainToken.balanceOf(address(protector)), 125e6);
        assertEq(protector.state(), stateBefore + 1);
    }

    function test_PerformMultipleActions_ConfirmationExecutesNonemptyBatch() public {
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(0, abi.encode(keccak256("entry")));
        actions[1] = _activateContract(0, "");
        bytes memory signature = _signConfirmation(keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions)));
        uint256 stateBefore = protector.state();

        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);

        assertEq(protector.state(), stateBefore + 1);
        assertEq(_getActiveContractFlags(), bytes32(0));
        assertEq(protector.reader_data(IProtocolReaderV2(address(maintenanceReader)), 0).length, 0);
        (, uint40 lastDecreased) = protector.accumulated_total_decrease();
        assertEq(lastDecreased, 0);
        assertEq(mainToken.balanceOf(address(protector)), 1000e6);
    }

    function testFuzz_PerformMultipleActions_ConfirmationBindsEveryActionField(uint8 fieldSeed, uint256 amount) public {
        amount = bound(amount, 1, type(uint128).max);
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(0, abi.encode(keccak256("entry")));
        bytes memory signature = _signConfirmation(keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions)));
        uint256 stateBefore = protector.state();
        uint8 field = fieldSeed % 8;
        if (field == 0) actions[0].reader_index = 1;
        else if (field == 1) actions[0].contract_index = 0;
        else if (field == 2) {
            actions[0].approved_tokens = new IERC20Extended[](1);
            actions[0].approved_tokens[0] = mainToken;
        } else if (field == 3) {
            actions[0].approved_amounts = new uint256[](1);
            actions[0].approved_amounts[0] = amount;
        } else if (field == 4) actions[0].donation_mt_amount = amount;
        else if (field == 5) actions[0].native_value = amount;
        else if (field == 6) actions[0].data = bytes.concat(bytes1(uint8(0)), abi.encode(keccak256("another entry")));
        else actions[0].relative_amount_slot_indexes = hex"00";

        vm.expectRevert(bytes("E_51"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);

        assertEq(protector.state(), stateBefore);
        assertEq(_getActiveContractFlags(), bytes32(0));
        assertEq(mainToken.balanceOf(address(protector)), 1000e6);
    }

    function test_PerformMultipleActions_EmptyConfirmationDoesNotAuthorizeNonemptyBatch() public {
        ProtocolAction[] memory actions = new ProtocolAction[](0);
        bytes memory signature = _signConfirmation(keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions)));
        actions = new ProtocolAction[](1);
        actions[0] = _activateContract(0, abi.encode(keccak256("entry")));
        uint256 stateBefore = protector.state();

        vm.expectRevert(bytes("E_51"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);

        assertEq(protector.state(), stateBefore);
        assertEq(_getActiveContractFlags(), bytes32(0));
    }

    function test_PerformMultipleActions_ReplayedConfirmationUsesRegularChecks() public {
        ProtocolAction[] memory actions = new ProtocolAction[](0);
        bytes memory signature = _signConfirmation(keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions)));
        uint256 stateBefore = protector.state();
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);

        vm.expectRevert(bytes("E_51"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);

        assertEq(protector.state(), stateBefore + 1);
        (, uint40 lastDecreased) = protector.accumulated_total_decrease();
        assertEq(lastDecreased, 0);
    }

    function _signConfirmation(bytes32 callHash) internal view returns (bytes memory signature) {
        signature = ConfirmationSignatures.signConfirmationWithNonce(PLATFORM_PRIVATE_KEY, protector, callHash);
        if (_isContractPlatform()) signature = bytes.concat(signature, abi.encode(keccak256("signature metadata")));
    }
}

contract EoaConfirmationProperties is ConfirmationPropertiesBase {
    function _isContractPlatform() internal pure override returns (bool) {
        return false;
    }
}

contract ContractConfirmationProperties is ConfirmationPropertiesBase {
    function _isContractPlatform() internal pure override returns (bool) {
        return true;
    }
}
