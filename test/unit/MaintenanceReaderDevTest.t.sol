// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, ProtectorExtension, Config, ActionType} from "../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {maintenanceReaderDev} from "../../src/protocolReaders/maintenanceReaderDev.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {stdError} from "forge-std/StdError.sol";
import {MockProtectorTestBase, MainTokenKind, ProtectorParams} from "../helpers/MockProtectorTestBase.sol";

contract ContextProbeReader is IProtocolReaderV2 {
    function getTokenBalances(ProtectorV2, bytes32 flags)
        external
        view
        returns (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory is_debt)
    {
        tokens = new IERC20Extended[](2);
        amounts = new uint256[](2);
        is_debt = new bool[](2);
        (tokens[0], tokens[1]) = (IERC20Extended(address(this)), IERC20Extended(msg.sender));
        (amounts[0], amounts[1]) = (uint256(flags), 7);
        is_debt[1] = true;
    }

    function checkReaderData(ProtectorV2, uint8 contract_index, bytes calldata data) external pure returns (bool) {
        require(data.length != 4, "probe: four bytes");
        return contract_index == 3 && data.length == 2;
    }

    function getActionTypeBySelector(ProtectorV2, uint8 contract_index, bytes4)
        external
        view
        returns (ActionType, address, address)
    {
        return (ActionType(contract_index), address(this), msg.sender);
    }

    function getActionTypeByCalldata(ProtectorV2, uint8 contract_index, bytes calldata data)
        external
        view
        returns (ActionType, address, address)
    {
        return (ActionType(contract_index), address(this), address(uint160(data.length)));
    }

    function getLibraryInfo() external view returns (string[] memory info) {
        info = new string[](2);
        info[0] = string(abi.encodePacked(address(this)));
        info[1] = string(abi.encodePacked(msg.sender));
    }
}

contract StorageWritingReader {
    uint256 internal written;

    function getLibraryInfo() external returns (string[] memory info) {
        written = 1;
        info = new string[](0);
    }
}

contract MaintenanceReaderDevTest is MockProtectorTestBase {
    uint8 internal constant CONTRACT_INDEX = 3;

    maintenanceReaderDev internal wrapper;
    ContextProbeReader internal probe;
    address internal MAINTAINER = makeAddr("maintainer");
    bytes internal transferCalldata;

    function setUp() public {
        ProtectorParams memory params = ProtectorParams(MainTokenKind.USDC, 0, 0, 0, 0, 0, type(uint128).max);
        _deployTokens(params);
        wrapper = new maintenanceReaderDev(MAINTAINER, true);
        probe = new ContextProbeReader();
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(wrapper));
        bytes32[] memory permissions = new bytes32[](1);
        permissions[0] = bytes32(type(uint256).max);
        Config memory config = _buildConfig(params, readers, permissions);
        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");
        transferCalldata = abi.encodeCall(IERC20.transfer, (PILOT, 1));
    }

    function test_Constructor_SetsMaintainerAndImplementationSwitch() public {
        maintenanceReaderDev frozen = new maintenanceReaderDev(MAINTAINER, false);

        assertEq(wrapper.MAINTAINER(), MAINTAINER);
        assertTrue(wrapper.ALLOW_READER_IMPLEMENTATION());
        assertFalse(frozen.ALLOW_READER_IMPLEMENTATION());
        assertEq(address(wrapper.reader_implementation()), address(0));
    }

    function test_ChangeReaderImplementation_OnlyMaintainer() public {
        vm.prank(PILOT);
        vm.expectRevert(bytes("Unauthorized"));
        wrapper.changeReaderImplementation(probe);
    }

    function test_ChangeReaderImplementation_RejectedWhenSwitchIsOff() public {
        maintenanceReaderDev frozen = new maintenanceReaderDev(MAINTAINER, false);

        vm.prank(MAINTAINER);
        vm.expectRevert(bytes("Not allowed"));
        frozen.changeReaderImplementation(probe);
    }

    function test_ChangeReaderImplementation_SetsAndClears() public {
        vm.startPrank(MAINTAINER);
        wrapper.changeReaderImplementation(probe);
        assertEq(address(wrapper.reader_implementation()), address(probe));
        wrapper.changeReaderImplementation(IProtocolReaderV2(address(0)));
        vm.stopPrank();

        assertEq(address(wrapper.reader_implementation()), address(0));
    }

    function test_ChangeData_OnlyMaintainer() public {
        vm.startPrank(PILOT);
        vm.expectRevert(bytes("Unauthorized"));
        wrapper.changeDataBySelector(
            new uint8[](0), new bytes4[](0), new ActionType[](0), new address[](0), new address[](0)
        );
        vm.expectRevert(bytes("Unauthorized"));
        wrapper.changeDataByCalldata(CONTRACT_INDEX, "", ActionType.NOT_ALLOWED, address(0), address(0));
        vm.stopPrank();
    }

    function test_ChangeDataBySelector_ShorterArrayRevertsAndExtraElementsAreIgnored() public {
        vm.startPrank(MAINTAINER);
        vm.expectRevert(stdError.indexOOBError);
        wrapper.changeDataBySelector(
            new uint8[](2), new bytes4[](1), new ActionType[](2), new address[](2), new address[](2)
        );

        uint8[] memory contractIndexes = new uint8[](1);
        contractIndexes[0] = CONTRACT_INDEX;
        bytes4[] memory selectors = new bytes4[](2);
        (selectors[0], selectors[1]) = (IERC20.transfer.selector, IERC20.approve.selector);
        ActionType[] memory actionTypes = new ActionType[](2);
        (actionTypes[0], actionTypes[1]) =
        (ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE, ActionType.ALLOWED_WITH_BALANCE_INCREASE);
        address[] memory callees = new address[](2);
        callees[0] = address(usdc);
        address[] memory receivers = new address[](2);
        receivers[0] = address(weth);
        wrapper.changeDataBySelector(contractIndexes, selectors, actionTypes, callees, receivers);
        vm.stopPrank();

        assertEq(
            wrapper.data_by_selector(CONTRACT_INDEX, IERC20.transfer.selector),
            abi.encode(ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE, address(usdc), address(weth))
        );
        assertEq(wrapper.data_by_selector(CONTRACT_INDEX, IERC20.approve.selector).length, 0);
    }

    function test_DelegateToImplementation_OnlySelf() public {
        vm.expectRevert(bytes("Only self"));
        wrapper.delegateToImplementation(abi.encodeCall(IProtocolReaderV2.getLibraryInfo, ()));
    }

    function test_WithoutImplementation_BalancesReaderDataAndInfoRevert() public {
        vm.expectRevert(bytes("Not implemented"));
        wrapper.getTokenBalances(protector, bytes32(0));
        vm.expectRevert(bytes("Not implemented"));
        wrapper.checkReaderData(protector, CONTRACT_INDEX, hex"00");
        vm.expectRevert(bytes("Not implemented"));
        wrapper.getLibraryInfo();
    }

    function test_WithoutImplementation_ActionChecksComeFromTablesWithoutCommitment() public {
        uint8[] memory contractIndexes = new uint8[](1);
        bytes4[] memory selectors = new bytes4[](1);
        ActionType[] memory actionTypes = new ActionType[](1);
        address[] memory callees = new address[](1);
        address[] memory receivers = new address[](1);
        (contractIndexes[0], selectors[0], actionTypes[0], callees[0], receivers[0]) =
        (
            CONTRACT_INDEX,
            IERC20.transfer.selector,
            ActionType.CALLDATA_VERIFICATION_NEEDED,
            address(usdc),
            address(weth)
        );
        vm.startPrank(MAINTAINER);
        wrapper.changeDataBySelector(contractIndexes, selectors, actionTypes, callees, receivers);
        wrapper.changeDataByCalldata(
            CONTRACT_INDEX,
            transferCalldata,
            ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT,
            address(usdc),
            address(mainToken)
        );
        vm.stopPrank();

        (ActionType bySelector, address selectorCallee, address selectorReceiver) =
            wrapper.getActionTypeBySelector(protector, CONTRACT_INDEX, IERC20.transfer.selector);
        (ActionType byCalldata, address calldataCallee, address calldataReceiver) =
            wrapper.getActionTypeByCalldata(protector, CONTRACT_INDEX, transferCalldata);

        assertEq(uint8(bySelector), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(selectorCallee, address(usdc));
        assertEq(selectorReceiver, address(weth));
        assertEq(uint8(byCalldata), uint8(ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT));
        assertEq(calldataCallee, address(usdc));
        assertEq(calldataReceiver, address(mainToken));
    }

    function test_WithoutImplementation_MissingEntryReverts() public {
        // the empty table entry has nothing to decode
        vm.expectRevert(bytes(""));
        wrapper.getActionTypeBySelector(protector, CONTRACT_INDEX, IERC20.transfer.selector);
        vm.expectRevert(bytes(""));
        wrapper.getActionTypeByCalldata(protector, CONTRACT_INDEX, transferCalldata);
    }

    function test_WithImplementation_ImplementationRunsInWrapperContext() public {
        vm.prank(MAINTAINER);
        wrapper.changeReaderImplementation(probe);

        string[] memory info = wrapper.getLibraryInfo();
        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            wrapper.getTokenBalances(protector, bytes32(uint256(5)));

        assertEq(info[0], string(abi.encodePacked(address(wrapper))), "address(this) is the wrapper");
        assertEq(info[1], string(abi.encodePacked(address(wrapper))), "msg.sender is the wrapper");
        assertEq(address(tokens[0]), address(wrapper));
        assertEq(address(tokens[1]), address(wrapper));
        assertEq(amounts[0], 5, "flags forwarded");
        assertEq(amounts[1], 7);
        assertFalse(isDebt[0]);
        assertTrue(isDebt[1]);
    }

    function test_WithImplementation_ForwardsReaderDataAndActionChecks() public {
        vm.prank(MAINTAINER);
        wrapper.changeReaderImplementation(probe);

        (ActionType bySelector, address selectorCallee, address selectorReceiver) = wrapper.getActionTypeBySelector(
            protector, uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING), IERC20.transfer.selector
        );
        (ActionType byCalldata, address calldataCallee, address calldataReceiver) = wrapper.getActionTypeByCalldata(
            protector, uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE), transferCalldata
        );

        assertTrue(wrapper.checkReaderData(protector, CONTRACT_INDEX, hex"0102"));
        assertFalse(wrapper.checkReaderData(protector, CONTRACT_INDEX, hex"01"));
        assertEq(uint8(bySelector), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        assertEq(selectorCallee, address(wrapper));
        assertEq(selectorReceiver, address(wrapper));
        assertEq(uint8(byCalldata), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE));
        assertEq(calldataCallee, address(wrapper));
        assertEq(calldataReceiver, address(uint160(transferCalldata.length)));
    }

    function test_WithImplementation_TablesAreIgnored() public {
        vm.startPrank(MAINTAINER);
        wrapper.changeDataByCalldata(
            CONTRACT_INDEX, transferCalldata, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT, address(usdc), address(usdc)
        );
        wrapper.changeReaderImplementation(probe);
        vm.stopPrank();

        (ActionType byCalldata, address callee,) =
            wrapper.getActionTypeByCalldata(protector, CONTRACT_INDEX, transferCalldata);

        assertEq(uint8(byCalldata), CONTRACT_INDEX);
        assertEq(callee, address(wrapper));
    }

    function test_WithImplementation_BubblesImplementationRevert() public {
        vm.prank(MAINTAINER);
        wrapper.changeReaderImplementation(probe);

        vm.expectRevert(bytes("probe: four bytes"));
        wrapper.checkReaderData(protector, CONTRACT_INDEX, hex"01020304");
    }

    function test_WithImplementation_DelegatedCodeCanNotWriteStorage() public {
        StorageWritingReader writer = new StorageWritingReader();
        vm.prank(MAINTAINER);
        wrapper.changeReaderImplementation(IProtocolReaderV2(address(writer)));

        // the storage write inside the static self-call halts without revert data
        vm.expectRevert(bytes(""));
        wrapper.getLibraryInfo();
    }

    function test_GetActionType_RevertsWhenMaintainerIsPilotOrPlatformEvenWithImplementation() public {
        maintenanceReaderDev pilotMaintained = new maintenanceReaderDev(PILOT, true);
        maintenanceReaderDev platformMaintained = new maintenanceReaderDev(PLATFORM, true);
        vm.prank(PILOT);
        pilotMaintained.changeReaderImplementation(probe);

        vm.expectRevert(bytes("Maintainer is pilot or platform"));
        pilotMaintained.getActionTypeBySelector(protector, CONTRACT_INDEX, IERC20.transfer.selector);
        vm.expectRevert(bytes("Maintainer is pilot or platform"));
        pilotMaintained.getActionTypeByCalldata(protector, CONTRACT_INDEX, transferCalldata);
        vm.expectRevert(bytes("Maintainer is pilot or platform"));
        platformMaintained.getActionTypeBySelector(protector, CONTRACT_INDEX, IERC20.transfer.selector);
        vm.expectRevert(bytes("Maintainer is pilot or platform"));
        platformMaintained.getActionTypeByCalldata(protector, CONTRACT_INDEX, transferCalldata);
    }
}
