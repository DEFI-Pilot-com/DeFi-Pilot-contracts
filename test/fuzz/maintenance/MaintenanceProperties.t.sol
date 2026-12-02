// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, ProtectorExtension, ProtocolAction, ActionType} from "../../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {maintenanceReaderProd} from "../../../src/protocolReaders/maintenanceReaderProd.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MockProtectorTestBase, MainTokenKind, ProtectorParams} from "../../helpers/MockProtectorTestBase.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";

enum MaintenanceBreak {
    NONE,
    ENTRY_CHANGED_AFTER_COMMIT,
    WRONG_COMMITMENT,
    FORGED_SIGNATURE,
    MAINTAINER_IS_PILOT
}

contract MaintenanceProperties is MockProtectorTestBase {
    uint8 internal constant MAINTENANCE_CONTRACT_INDEX = 0;
    uint256 internal constant HOLDER_DEPOSIT = 10_000e6;
    address internal constant RESCUE_RECEIVER = address(0xBEEF);

    maintenanceReaderProd internal maintenanceReader;
    address internal MAINTAINER = makeAddr("maintainer");
    address internal HOLDER = makeAddr("holder");

    function setUp() public {
        ProtectorParams memory params = ProtectorParams(MainTokenKind.USDC, 0, 0, 0, 0, 0, type(uint128).max);
        _deployTokens(params);
        maintenanceReader = new maintenanceReaderProd(MAINTAINER);
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(maintenanceReader));
        bytes32[] memory permissions = new bytes32[](1);
        permissions[0] = bytes32(uint256(1) << MAINTENANCE_CONTRACT_INDEX);
        _deployProtector(params, readers, permissions);

        mainToken.mint(HOLDER, HOLDER_DEPOSIT);
        vm.prank(HOLDER);
        mainToken.approve(address(protector), HOLDER_DEPOSIT);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(HOLDER_DEPOSIT, HOLDER, "");
    }

    function testFuzz_PerformMultipleActions_MaintenanceRunsOnlyTheCommittedEntryInASignedBatch(
        uint256 amount,
        uint8 maintenanceBreakSeed
    ) public {
        MaintenanceBreak maintenanceBreak = MaintenanceBreak(maintenanceBreakSeed % 5);
        amount = bound(amount, 1, HOLDER_DEPOSIT);
        bytes memory entry = _allowMainTokenRescue(ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE);
        bytes32 commitment = keccak256(entry);
        if (maintenanceBreak == MaintenanceBreak.ENTRY_CHANGED_AFTER_COMMIT) {
            _allowMainTokenRescue(ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT);
        }
        if (maintenanceBreak == MaintenanceBreak.WRONG_COMMITMENT) commitment = keccak256("another entry");
        address caller = PILOT;
        if (maintenanceBreak == MaintenanceBreak.MAINTAINER_IS_PILOT) {
            bytes32 rotationSalt = keccak256("maintainer rotation");
            bytes32 rotationHash = keccak256(abi.encode(MAINTAINER, rotationSalt));
            vm.prank(PILOT);
            ProtectorExtension(payable(address(protector))).setReplacementHash(rotationHash);
            vm.prank(PLATFORM);
            ProtectorExtension(payable(address(protector))).replaceCounterpart(MAINTAINER, rotationSalt);
            assertEq(protector.pilot(), MAINTAINER, "rotation to the maintainer");
            caller = MAINTAINER;
        }

        ProtocolAction[] memory actions = new ProtocolAction[](3);
        actions[0] = _activateContract(MAINTENANCE_CONTRACT_INDEX, abi.encodePacked(commitment));
        actions[1] = _mainTokenTransfer(RESCUE_RECEIVER, amount);
        actions[2] = _activateContract(MAINTENANCE_CONTRACT_INDEX, "");

        bytes memory signature = maintenanceBreak == MaintenanceBreak.FORGED_SIGNATURE
            ? abi.encodePacked(keccak256("a"), keccak256("b"), uint8(27))
            : ConfirmationSignatures.signConfirmationWithNonce(
                PLATFORM_PRIVATE_KEY, protector, keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions))
            );
        uint256 protectorBalanceBefore = mainToken.balanceOf(address(protector));

        if (maintenanceBreak == MaintenanceBreak.NONE) {
            vm.prank(caller);
            protector.performMultipleActions(actions, signature);

            assertEq(mainToken.balanceOf(address(protector)), protectorBalanceBefore - amount, "the committed rescue did not run");
            assertEq(
                protector.reader_data(IProtocolReaderV2(address(maintenanceReader)), MAINTENANCE_CONTRACT_INDEX).length,
                0,
                "the commitment was not removed"
            );
            return;
        }

        vm.prank(caller);
        vm.expectRevert(_getExpectedMaintenanceError(maintenanceBreak));
        protector.performMultipleActions(actions, signature);

        assertEq(mainToken.balanceOf(address(protector)), protectorBalanceBefore, "money moved without a valid commitment");
    }

    function testFuzz_PerformMultipleActions_RegularBatchCanNotUseMaintenance(uint256 amount) public {
        amount = bound(amount, 1, HOLDER_DEPOSIT);
        bytes memory entry = _allowMainTokenRescue(ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT);

        ProtocolAction[] memory actions = new ProtocolAction[](3);
        actions[0] = _activateContract(MAINTENANCE_CONTRACT_INDEX, abi.encodePacked(keccak256(entry)));
        actions[1] = _mainTokenTransfer(RESCUE_RECEIVER, amount);
        actions[2] = _activateContract(MAINTENANCE_CONTRACT_INDEX, "");
        uint256 protectorBalanceBefore = mainToken.balanceOf(address(protector));

        vm.prank(PILOT);
        vm.expectRevert(bytes(""));
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(
            mainToken.balanceOf(address(protector)), protectorBalanceBefore, "a regular batch moved money through maintenance"
        );
    }

    function test_GetMainTokenTotalBalance_ForgottenCommitmentRevertsUntilRemoved() public {
        bytes memory entry = _allowMainTokenRescue(ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE);

        ProtocolAction[] memory rescueActions = new ProtocolAction[](2);
        rescueActions[0] = _activateContract(MAINTENANCE_CONTRACT_INDEX, abi.encodePacked(keccak256(entry)));
        rescueActions[1] = _mainTokenTransfer(RESCUE_RECEIVER, 1e6);
        bytes memory rescueSignature = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY, protector, keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, rescueActions))
        );

        vm.prank(PILOT);
        protector.performMultipleActions(rescueActions, rescueSignature);

        vm.expectRevert(bytes(""));
        protector.getMainTokenTotalBalance();

        ProtocolAction[] memory clearActions = new ProtocolAction[](1);
        clearActions[0] = _activateContract(MAINTENANCE_CONTRACT_INDEX, "");
        bytes memory clearSignature = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY, protector, keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, clearActions))
        );

        vm.prank(PILOT);
        protector.performMultipleActions(clearActions, clearSignature);

        assertEq(uint256(protector.getMainTokenTotalBalance()), HOLDER_DEPOSIT - 1e6, "NAV after the commitment is removed");
    }

    function testFuzz_ChangeData_OnlyMaintainerEditsTables(address caller) public {
        vm.assume(caller != MAINTAINER);
        uint8[] memory contractIndexes = new uint8[](1);
        bytes4[] memory selectors = new bytes4[](1);
        ActionType[] memory actionTypes = new ActionType[](1);
        address[] memory callees = new address[](1);
        address[] memory receivers = new address[](1);

        vm.prank(caller);
        vm.expectRevert(bytes("Unauthorized"));
        maintenanceReader.changeDataBySelector(contractIndexes, selectors, actionTypes, callees, receivers);

        vm.prank(caller);
        vm.expectRevert(bytes("Unauthorized"));
        maintenanceReader.changeDataByCalldata(MAINTENANCE_CONTRACT_INDEX, "", ActionType.NOT_ALLOWED, address(0), address(0));
    }

    function _allowMainTokenRescue(ActionType actionType) internal returns (bytes memory entry) {
        uint8[] memory contractIndexes = new uint8[](1);
        bytes4[] memory selectors = new bytes4[](1);
        ActionType[] memory actionTypes = new ActionType[](1);
        address[] memory callees = new address[](1);
        address[] memory receivers = new address[](1);
        contractIndexes[0] = MAINTENANCE_CONTRACT_INDEX;
        selectors[0] = IERC20.transfer.selector;
        actionTypes[0] = actionType;
        callees[0] = address(mainToken);
        receivers[0] = address(mainToken);

        vm.prank(MAINTAINER);
        maintenanceReader.changeDataBySelector(contractIndexes, selectors, actionTypes, callees, receivers);

        entry = abi.encode(actionType, address(mainToken), address(mainToken));
    }

    function _getExpectedMaintenanceError(MaintenanceBreak maintenanceBreak) internal pure returns (bytes memory) {
        if (maintenanceBreak == MaintenanceBreak.FORGED_SIGNATURE) return bytes("");
        if (maintenanceBreak == MaintenanceBreak.MAINTAINER_IS_PILOT) return bytes("Maintainer is pilot or platform");
        return bytes("E_41");
    }

    // --- Main token actions ---

    function _mainTokenTransfer(address receiver, uint256 amount) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: MAINTENANCE_CONTRACT_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeCall(IERC20.transfer, (receiver, amount)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
