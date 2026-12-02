// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, ProtectorExtension, Config, ProtocolAction, ActionType} from "../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {maintenanceReaderProd} from "../../src/protocolReaders/maintenanceReaderProd.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MockProtectorTestBase, MainTokenKind, ProtectorParams} from "../helpers/MockProtectorTestBase.sol";
import {ConfirmationSignatures} from "../helpers/ConfirmationSignatures.sol";

contract MaintenanceReaderProdTest is MockProtectorTestBase {
    uint8 internal constant MAINTENANCE_CONTRACT_INDEX = 0;
    uint8 internal constant OTHER_CONTRACT_INDEX = 1;
    uint256 internal constant HOLDER_DEPOSIT = 10_000e6;
    address internal constant RESCUE_RECEIVER = address(0xBEEF);

    maintenanceReaderProd internal maintenanceReader;
    address internal MAINTAINER = makeAddr("maintainer");
    address internal HOLDER = makeAddr("holder");
    bytes internal rescueCalldata;

    function setUp() public {
        ProtectorParams memory params = ProtectorParams(MainTokenKind.USDC, 0, 0, 0, 0, 0, type(uint128).max);
        _deployTokens(params);
        maintenanceReader = new maintenanceReaderProd(MAINTAINER);
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(maintenanceReader));
        bytes32[] memory permissions = new bytes32[](1);
        permissions[0] = bytes32((uint256(1) << MAINTENANCE_CONTRACT_INDEX) | (uint256(1) << OTHER_CONTRACT_INDEX));
        Config memory config = _buildConfig(params, readers, permissions);
        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");

        mainToken.mint(HOLDER, HOLDER_DEPOSIT);
        vm.prank(HOLDER);
        mainToken.approve(address(protector), HOLDER_DEPOSIT);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(HOLDER_DEPOSIT, HOLDER, "");
        rescueCalldata = abi.encodeCall(IERC20.transfer, (RESCUE_RECEIVER, 1e6));
    }

    function test_Constructor_RejectsZeroMaintainer() public {
        vm.expectRevert(bytes("Zero maintainer"));
        new maintenanceReaderProd(address(0));
    }

    function test_Constructor_SetsMaintainer() public view {
        assertEq(maintenanceReader.MAINTAINER(), MAINTAINER);
    }

    function test_ChangeData_OnlyMaintainer() public {
        vm.startPrank(PILOT);
        vm.expectRevert(bytes("Unauthorized"));
        maintenanceReader.changeDataBySelector(
            new uint8[](0), new bytes4[](0), new ActionType[](0), new address[](0), new address[](0)
        );
        vm.expectRevert(bytes("Unauthorized"));
        maintenanceReader.changeDataByCalldata(
            MAINTENANCE_CONTRACT_INDEX, "", ActionType.NOT_ALLOWED, address(0), address(0)
        );
        vm.stopPrank();
    }

    function test_ChangeDataBySelector_RejectsArraysOfDifferentLength() public {
        vm.startPrank(MAINTAINER);
        vm.expectRevert(bytes("Length mismatch"));
        maintenanceReader.changeDataBySelector(
            new uint8[](2), new bytes4[](1), new ActionType[](1), new address[](1), new address[](1)
        );
        vm.expectRevert(bytes("Length mismatch"));
        maintenanceReader.changeDataBySelector(
            new uint8[](1), new bytes4[](1), new ActionType[](2), new address[](1), new address[](1)
        );
        vm.expectRevert(bytes("Length mismatch"));
        maintenanceReader.changeDataBySelector(
            new uint8[](1), new bytes4[](1), new ActionType[](1), new address[](2), new address[](1)
        );
        vm.expectRevert(bytes("Length mismatch"));
        maintenanceReader.changeDataBySelector(
            new uint8[](1), new bytes4[](1), new ActionType[](1), new address[](1), new address[](2)
        );
        vm.stopPrank();
    }

    function test_ChangeDataBySelector_StoresEveryEntry() public {
        uint8[] memory contractIndexes = new uint8[](2);
        bytes4[] memory selectors = new bytes4[](2);
        ActionType[] memory actionTypes = new ActionType[](2);
        address[] memory callees = new address[](2);
        address[] memory receivers = new address[](2);
        (contractIndexes[0], selectors[0], actionTypes[0], callees[0], receivers[0]) =
        (
            MAINTENANCE_CONTRACT_INDEX,
            IERC20.transfer.selector,
            ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE,
            address(usdc),
            address(1)
        );
        (contractIndexes[1], selectors[1], actionTypes[1], callees[1], receivers[1]) =
        (
            OTHER_CONTRACT_INDEX,
            IERC20.approve.selector,
            ActionType.CALLDATA_VERIFICATION_NEEDED,
            address(weth),
            address(2)
        );

        vm.prank(MAINTAINER);
        maintenanceReader.changeDataBySelector(contractIndexes, selectors, actionTypes, callees, receivers);

        assertEq(
            maintenanceReader.data_by_selector(MAINTENANCE_CONTRACT_INDEX, IERC20.transfer.selector),
            abi.encode(ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE, address(usdc), address(1))
        );
        assertEq(
            maintenanceReader.data_by_selector(OTHER_CONTRACT_INDEX, IERC20.approve.selector),
            abi.encode(ActionType.CALLDATA_VERIFICATION_NEEDED, address(weth), address(2))
        );
        assertEq(maintenanceReader.data_by_selector(OTHER_CONTRACT_INDEX, IERC20.transfer.selector).length, 0);
    }

    function test_ChangeDataByCalldata_StoresEntryForExactCalldata() public {
        vm.prank(MAINTAINER);
        maintenanceReader.changeDataByCalldata(
            MAINTENANCE_CONTRACT_INDEX,
            rescueCalldata,
            ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT,
            address(usdc),
            address(3)
        );

        assertEq(
            maintenanceReader.data_by_calldata(MAINTENANCE_CONTRACT_INDEX, rescueCalldata),
            abi.encode(ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT, address(usdc), address(3))
        );
        assertEq(
            maintenanceReader.data_by_calldata(MAINTENANCE_CONTRACT_INDEX, bytes.concat(rescueCalldata, hex"00"))
            .length,
            0
        );
    }

    function test_GetTokenBalances_AlwaysReverts() public {
        vm.expectRevert(bytes(""));
        maintenanceReader.getTokenBalances(protector, bytes32(0));
    }

    function test_GetMainTokenTotalBalance_IdleReaderDoesNotBlockNav() public view {
        assertEq(uint256(protector.getMainTokenTotalBalance()), HOLDER_DEPOSIT);
    }

    function test_GetMainTokenTotalBalance_ActiveSlotBlocksNav() public {
        _commit(MAINTENANCE_CONTRACT_INDEX, keccak256("any entry"));

        vm.expectRevert(bytes(""));
        protector.getMainTokenTotalBalance();
    }

    function test_GetActionTypeBySelector_NotAllowedWithoutEntry() public view {
        (ActionType actionType, address callee, address receiver) =
            maintenanceReader.getActionTypeBySelector(protector, MAINTENANCE_CONTRACT_INDEX, IERC20.transfer.selector);

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeBySelector_NotAllowedWithoutCommitment() public {
        _setSelectorEntry(MAINTENANCE_CONTRACT_INDEX, ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE);

        (ActionType actionType, address callee, address receiver) =
            maintenanceReader.getActionTypeBySelector(protector, MAINTENANCE_CONTRACT_INDEX, IERC20.transfer.selector);

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeBySelector_ReturnsCommittedEntry() public {
        bytes memory entry = _setSelectorEntry(MAINTENANCE_CONTRACT_INDEX, ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE);
        _commit(MAINTENANCE_CONTRACT_INDEX, keccak256(entry));

        (ActionType actionType, address callee, address receiver) =
            maintenanceReader.getActionTypeBySelector(protector, MAINTENANCE_CONTRACT_INDEX, IERC20.transfer.selector);

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE));
        assertEq(callee, address(mainToken));
        assertEq(receiver, address(mainToken));
    }

    function test_GetActionTypeBySelector_NotAllowedWhenEntryChangedAfterCommit() public {
        bytes memory entry = _setSelectorEntry(MAINTENANCE_CONTRACT_INDEX, ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE);
        _commit(MAINTENANCE_CONTRACT_INDEX, keccak256(entry));
        _setSelectorEntry(MAINTENANCE_CONTRACT_INDEX, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT);

        (ActionType actionType, address callee, address receiver) =
            maintenanceReader.getActionTypeBySelector(protector, MAINTENANCE_CONTRACT_INDEX, IERC20.transfer.selector);

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeBySelector_CommitmentOfAnotherSlotDoesNotAuthorize() public {
        bytes memory entry = _setSelectorEntry(OTHER_CONTRACT_INDEX, ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE);
        _commit(MAINTENANCE_CONTRACT_INDEX, keccak256(entry));

        (ActionType actionType, address callee, address receiver) =
            maintenanceReader.getActionTypeBySelector(protector, OTHER_CONTRACT_INDEX, IERC20.transfer.selector);

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeBySelector_CalldataVerificationEntryNeedsNoCommitment() public {
        _setSelectorEntry(MAINTENANCE_CONTRACT_INDEX, ActionType.CALLDATA_VERIFICATION_NEEDED);

        (ActionType actionType, address callee, address receiver) =
            maintenanceReader.getActionTypeBySelector(protector, MAINTENANCE_CONTRACT_INDEX, IERC20.transfer.selector);

        assertEq(uint8(actionType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(callee, address(mainToken));
        assertEq(receiver, address(mainToken));
    }

    function test_GetActionTypeByCalldata_NotAllowedWithoutEntry() public view {
        (ActionType actionType, address callee, address receiver) =
            maintenanceReader.getActionTypeByCalldata(protector, MAINTENANCE_CONTRACT_INDEX, rescueCalldata);

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_NotAllowedWithoutCommitment() public {
        _setCalldataEntry(ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT);

        (ActionType actionType, address callee, address receiver) =
            maintenanceReader.getActionTypeByCalldata(protector, MAINTENANCE_CONTRACT_INDEX, rescueCalldata);

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_ReturnsCommittedEntry() public {
        bytes memory entry = _setCalldataEntry(ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT);
        _commit(MAINTENANCE_CONTRACT_INDEX, keccak256(entry));

        (ActionType actionType, address callee, address receiver) =
            maintenanceReader.getActionTypeByCalldata(protector, MAINTENANCE_CONTRACT_INDEX, rescueCalldata);

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT));
        assertEq(callee, address(mainToken));
        assertEq(receiver, address(mainToken));
    }

    function test_GetActionType_RevertsWhenMaintainerIsPilotOrPlatform() public {
        maintenanceReaderProd pilotMaintained = new maintenanceReaderProd(PILOT);
        maintenanceReaderProd platformMaintained = new maintenanceReaderProd(PLATFORM);

        vm.expectRevert(bytes("Maintainer is pilot or platform"));
        pilotMaintained.getActionTypeBySelector(protector, MAINTENANCE_CONTRACT_INDEX, IERC20.transfer.selector);
        vm.expectRevert(bytes("Maintainer is pilot or platform"));
        platformMaintained.getActionTypeBySelector(protector, MAINTENANCE_CONTRACT_INDEX, IERC20.transfer.selector);
        vm.expectRevert(bytes("Maintainer is pilot or platform"));
        pilotMaintained.getActionTypeByCalldata(protector, MAINTENANCE_CONTRACT_INDEX, rescueCalldata);
        vm.expectRevert(bytes("Maintainer is pilot or platform"));
        platformMaintained.getActionTypeByCalldata(protector, MAINTENANCE_CONTRACT_INDEX, rescueCalldata);
    }

    function test_CheckReaderData_AcceptsOnlyA32ByteCommitment() public view {
        bytes memory commitment = abi.encode(keccak256("e"));
        assertTrue(maintenanceReader.checkReaderData(protector, MAINTENANCE_CONTRACT_INDEX, commitment));
        assertFalse(maintenanceReader.checkReaderData(protector, MAINTENANCE_CONTRACT_INDEX, ""));
        assertFalse(maintenanceReader.checkReaderData(protector, MAINTENANCE_CONTRACT_INDEX, hex"00"));
        assertFalse(maintenanceReader.checkReaderData(protector, MAINTENANCE_CONTRACT_INDEX, new bytes(31)));
        assertFalse(maintenanceReader.checkReaderData(protector, MAINTENANCE_CONTRACT_INDEX, new bytes(33)));
    }

    function test_GetLibraryInfo_NamesTheReader() public view {
        string[] memory info = maintenanceReader.getLibraryInfo();

        assertEq(info.length, 1);
        assertEq(info[0], "maintenanceReaderProd");
    }

    function _setSelectorEntry(uint8 contractIndex, ActionType actionType) internal returns (bytes memory entry) {
        uint8[] memory contractIndexes = new uint8[](1);
        bytes4[] memory selectors = new bytes4[](1);
        ActionType[] memory actionTypes = new ActionType[](1);
        address[] memory callees = new address[](1);
        address[] memory receivers = new address[](1);
        (contractIndexes[0], selectors[0], actionTypes[0], callees[0], receivers[0]) =
        (contractIndex, IERC20.transfer.selector, actionType, address(mainToken), address(mainToken));

        vm.prank(MAINTAINER);
        maintenanceReader.changeDataBySelector(contractIndexes, selectors, actionTypes, callees, receivers);
        entry = abi.encode(actionType, address(mainToken), address(mainToken));
    }

    function _setCalldataEntry(ActionType actionType) internal returns (bytes memory entry) {
        vm.prank(MAINTAINER);
        maintenanceReader.changeDataByCalldata(
            MAINTENANCE_CONTRACT_INDEX, rescueCalldata, actionType, address(mainToken), address(mainToken)
        );
        entry = abi.encode(actionType, address(mainToken), address(mainToken));
    }

    function _commit(uint8 contractIndex, bytes32 commitment) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(contractIndex, abi.encodePacked(commitment));
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY,
            protector,
            keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions))
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);
        assertEq(
            protector.reader_data(IProtocolReaderV2(address(maintenanceReader)), contractIndex),
            abi.encodePacked(commitment)
        );
    }

    function _assertNotAllowed(ActionType actionType, address callee, address receiver) internal pure {
        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, address(0));
        assertEq(receiver, address(0));
    }
}
