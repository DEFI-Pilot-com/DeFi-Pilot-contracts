// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, ProtectorExtension, ProtocolAction, ActionType} from "../../../src/ProtectorV2.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {MockDex} from "../../invariant/utils/MockDex.sol";
import {ProtectorRolesTestBase} from "./ProtectorRolesTestBase.sol";
import {MockScriptedReader} from "./RolesMocks.sol";

contract ProtectorActionsTest is ProtectorRolesTestBase {
    address internal RECEIVER = makeAddr("receiver");

    function test_PerformMultipleActions_RevertsForAStranger() public {
        vm.expectRevert(bytes("E_03"));
        vm.prank(STRANGER);
        protector.performMultipleActions(new ProtocolAction[](0), "");
    }

    function test_PerformMultipleActions_RevertsWhilePausedWithLp() public {
        vm.prank(PILOT);
        extension.toggleActiveState("");

        vm.expectRevert(bytes("E_50"));
        _runBatch(new ProtocolAction[](0));
    }

    function test_PerformMultipleActions_RunsWhilePausedWithoutLp() public {
        ProtectorV2 plainProtector = _deployPlainProtector(PILOT, PLATFORM, false);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(plainProtector))).toggleActiveState("");
        vm.warp(block.timestamp + 1 hours);

        vm.prank(PILOT);
        plainProtector.performMultipleActions(new ProtocolAction[](0), "");

        (, uint40 lastDecreased) = plainProtector.accumulated_total_decrease();
        assertEq(lastDecreased, block.timestamp, "the batch did not run");
    }

    function test_PerformMultipleActions_EmergencySignatureSkipsTheBalanceChecksAndTakesOneNonce() public {
        ProtocolAction[] memory actions = _single(_positionMove(usdc, 0, 0, 0, 500_000e6));
        uint256 nonceBefore = _getNonce();

        bytes memory signature = _signEmergency(actions);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);

        assertEq(usdc.balanceOf(address(protector)), HOLDER_DEPOSIT - 500_000e6, "the emergency action did not run");
        assertEq(_getNonce(), nonceBefore + 1, "nonce");
    }

    function test_PerformMultipleActions_PilotSignatureDoesNotMakeThePilotBatchAnEmergency() public {
        ProtocolAction[] memory actions = _single(_positionMove(usdc, 0, 0, 0, 500_000e6));
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PILOT_PRIVATE_KEY, protector, keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions))
        );

        vm.expectRevert(bytes("E_56"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);
    }

    function test_PerformMultipleActions_ForgedSignatureRunsTheRegularChecks() public {
        ProtocolAction[] memory actions = _single(_positionMove(usdc, 0, 0, 0, 500_000e6));

        vm.expectRevert(bytes("E_56"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, abi.encodePacked(keccak256("r"), keccak256("s"), uint8(27)));
    }

    function test_PerformMultipleActions_ForgedSignatureConsumesTheNonceOfASuccessfulRegularBatch() public {
        uint256 nonceBefore = _getNonce();

        vm.prank(PILOT);
        protector.performMultipleActions(new ProtocolAction[](0), hex"0102");

        assertEq(_getNonce(), nonceBefore + 1, "nonce");
    }

    function test_PerformMultipleActions_EmergencySignatureIsBoundToItsActions() public {
        bytes memory signature = _signEmergency(_single(_positionMove(usdc, 0, 0, 0, 1)));

        vm.expectRevert(bytes("E_56"));
        vm.prank(PILOT);
        protector.performMultipleActions(_single(_positionMove(usdc, 0, 0, 0, 500_000e6)), signature);
    }

    function test_PerformMultipleActions_EmergencyBatchResolvesRelativeAmountsToZero() public {
        uint256 halfOfTheWallet = ((uint256(protector.TOKEN_COUNT()) + protector.MAIN_TOKEN_INDEX()) << 64) | 0.5e18;
        ProtocolAction[] memory actions = _single(_relativeDexDeposit(halfOfTheWallet));

        bytes memory signature = _signEmergency(actions);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);

        assertEq(dex.positions(address(protector), address(usdc)), 0, "emergency relative amount");
    }

    /// REENT-1: a holder contract must not exit from inside a batch (decision 69).
    function test_Activation_StoresTheReaderDataAndSetsTheFlag() public {
        _runBatch(_single(_activate(positionReaderIndex, SECOND_POSITION_INDEX, hex"abcdef")));

        assertEq(protector.reader_data(positionReader, SECOND_POSITION_INDEX), hex"abcdef", "reader data");
        assertEq(
            bytes32(protector.reader_data(positionReader, ACTIVATION_INDEX)),
            bytes32((uint256(1) << POSITION_INDEX) | (uint256(1) << SECOND_POSITION_INDEX)),
            "activation flags"
        );
    }

    function test_Activation_RevertsWhenTheReaderRejectsTheData() public {
        positionReader.setReaderDataAccepted(false);

        vm.expectRevert(bytes("E_43"));
        _runBatch(_single(_activate(positionReaderIndex, SECOND_POSITION_INDEX, hex"abcdef")));
    }

    function test_Activation_RevertsForTheIndexOfTheFlagsSlot() public {
        vm.expectRevert(bytes("E_44"));
        _runBatch(_single(_activate(positionReaderIndex, ACTIVATION_INDEX, hex"01")));
    }

    function test_Activation_EmptyDataDeletesTheDataAndClearsTheFlag() public {
        _runBatch(_single(_activate(positionReaderIndex, POSITION_INDEX, "")));

        assertEq(protector.reader_data(positionReader, POSITION_INDEX).length, 0, "reader data left");
        assertEq(bytes32(protector.reader_data(positionReader, ACTIVATION_INDEX)), bytes32(0), "activation flags");
    }

    function test_Activation_SingleZeroByteActivatesWithoutTouchingTheStoredData() public {
        _runBatch(_single(_activate(positionReaderIndex, SECOND_POSITION_INDEX, hex"abcdef")));
        positionReader.setReaderDataAccepted(false);

        _runBatch(_single(_activate(positionReaderIndex, SECOND_POSITION_INDEX, hex"00")));
        _runBatch(_single(_activate(positionReaderIndex, UNPERMITTED_INDEX, hex"00")));

        assertEq(protector.reader_data(positionReader, SECOND_POSITION_INDEX), hex"abcdef", "stored reader data");
        assertEq(protector.reader_data(positionReader, UNPERMITTED_INDEX).length, 0, "reader data of a fresh index");
        assertEq(bytes32(protector.reader_data(positionReader, ACTIVATION_INDEX)), bytes32(uint256(0x07)), "flags");
    }

    function test_Activation_SingleZeroByteIsCheckedByTheAuxReader() public {
        auxReader.setReaderDataAccepted(false);

        vm.expectRevert(bytes("E_43"));
        _runBatch(_single(_activate(auxReaderIndex, AUX_INDEX, hex"00")));
    }

    function test_Activation_DeactivatingAnInactiveIndexWritesNothing() public {
        _runBatch(_single(_activate(auxReaderIndex, 3, "")));

        assertEq(protector.reader_data(auxReader, ACTIVATION_INDEX).length, 0, "flags slot written");
    }

    function test_Activation_DoesNotNeedThePermissionButTheCallDoes() public {
        _runBatch(_single(_activate(positionReaderIndex, UNPERMITTED_INDEX, hex"01")));

        bytes memory failingCall = abi.encodeCall(MockScriptedReader.fail, ());
        vm.expectRevert(bytes("E_40"));
        _runBatch(_single(_action(positionReaderIndex, UNPERMITTED_INDEX, failingCall)));
    }

    function test_Activation_PassesWhenItBringsValue() public {
        _runBatch(_single(_activate(positionReaderIndex, POSITION_INDEX, "")));
        positionReader.setLeg(usdc, 1000e6, 0);

        _runBatch(_single(_activate(positionReaderIndex, POSITION_INDEX, hex"01")));

        assertEq(uint256(protector.getMainTokenTotalBalance()), INITIAL_NAV + 1000e6, "NAV after the activation");
    }

    function test_Activation_RevertsWhenItBringsADebt() public {
        _runBatch(_single(_activate(positionReaderIndex, POSITION_INDEX, "")));
        positionReader.setLeg(weth, 2e18, 1e18);

        vm.expectRevert(bytes("E_55"));
        _runBatch(_single(_activate(positionReaderIndex, POSITION_INDEX, hex"01")));
    }

    function test_Activation_RevertsWhenDeactivationDropsValue() public {
        positionReader.setLeg(usdc, 1000e6, 0);

        vm.expectRevert(bytes("E_55"));
        _runBatch(_single(_activate(positionReaderIndex, POSITION_INDEX, "")));
    }

    function test_Activation_EmergencyBatchDeactivatesAPositionWithValue() public {
        positionReader.setLeg(usdc, 1000e6, 0);
        ProtocolAction[] memory actions = _single(_activate(positionReaderIndex, POSITION_INDEX, ""));

        bytes memory signature = _signEmergency(actions);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);

        assertEq(uint256(protector.getMainTokenTotalBalance()), INITIAL_NAV, "NAV after the emergency removal");
    }

    function test_PerformAction_RevertsForAContractIndexWithoutPermission() public {
        bytes memory failingCall = abi.encodeCall(MockScriptedReader.fail, ());
        vm.expectRevert(bytes("E_40"));
        _runBatch(_single(_action(positionReaderIndex, UNPERMITTED_INDEX, failingCall)));
    }

    function test_PerformAction_RevertsForAPermittedButInactiveContractIndex() public {
        vm.expectRevert(bytes("E_46"));
        _runBatch(
            _single(_action(positionReaderIndex, SECOND_POSITION_INDEX, abi.encodeCall(MockScriptedReader.fail, ())))
        );
    }

    function test_PerformAction_RevertsForAReaderIndexOutOfRange() public {
        vm.expectRevert(bytes("E_09"));
        _runBatch(_single(_action(3, POSITION_INDEX, abi.encodeCall(MockScriptedReader.fail, ()))));
    }

    function test_PerformAction_RevertsWhenTheSelectorIsNotAllowed() public {
        positionReader.setActionTypes(ActionType.NOT_ALLOWED, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT);

        vm.expectRevert(bytes("E_41"));
        _runBatch(_single(_positionMove(usdc, 0, 0, 0, 0)));
    }

    function test_PerformAction_RevertsWhenTheCalldataIsNotAllowed() public {
        positionReader.setActionTypes(ActionType.CALLDATA_VERIFICATION_NEEDED, ActionType.NOT_ALLOWED);

        vm.expectRevert(bytes("E_41"));
        _runBatch(_single(_positionMove(usdc, 0, 0, 0, 0)));
    }

    function test_PerformAction_RevertsWhenTheCalldataCheckAsksForItselfAgain() public {
        positionReader.setActionTypes(ActionType.CALLDATA_VERIFICATION_NEEDED, ActionType.CALLDATA_VERIFICATION_NEEDED);

        vm.expectRevert(bytes("E_41"));
        _runBatch(_single(_positionMove(usdc, 0, 0, 0, 0)));
    }

    function test_PerformAction_UsesTheTypeOfTheCalldataCheck() public {
        ActionType byCalldata = ActionType.ALLOWED_WITH_BALANCE_INCREASE;
        positionReader.setActionTypes(ActionType.CALLDATA_VERIFICATION_NEEDED, byCalldata);

        vm.expectRevert(bytes("E_53"));
        _runBatch(_single(_positionMove(usdc, 0, 0, 0, 0)));
    }

    function test_PerformAction_ReraisesTheRevertOfTheCallee() public {
        vm.expectRevert(_reraised(_errorString("MockScriptedReader: failed")));
        _runBatch(_single(_action(positionReaderIndex, POSITION_INDEX, abi.encodeCall(MockScriptedReader.fail, ()))));
    }

    function test_PerformAction_ApprovesTheReceiverOnlyForTheCall() public {
        positionReader.setTargets(address(positionReader), RECEIVER);
        ProtocolAction memory action = _approving(_positionMove(usdc, 0, 0, 0, 0), usdc, 500e6);

        _runBatch(_single(action));

        assertEq(positionReader.lastAllowance(), 500e6, "allowance during the call");
        assertEq(usdc.allowance(address(protector), RECEIVER), 0, "allowance after the call");
    }

    function test_PerformAction_SendsTheNativeValueAndCountsItAsWeth() public {
        vm.deal(address(protector), 1 ether);
        ProtocolAction memory action = _positionMove(weth, 1e18, 0, 0, 0);
        action.native_value = 1 ether;

        _runBatch(_single(action));

        assertEq(positionReader.lastValue(), 1 ether, "native value of the call");
        assertEq(uint256(protector.getMainTokenTotalBalance()), INITIAL_NAV + 3000e6, "NAV after the native transfer");
    }

    function test_PerformAction_NativeValueSentAwayIsALossOfWeth() public {
        vm.deal(address(protector), 1 ether);
        ProtocolAction memory action = _positionMove(weth, 0, 0, 0, 0);
        action.native_value = 1 ether;

        vm.expectRevert(bytes("E_56"));
        _runBatch(_single(action));
    }

    function test_PerformAction_PullsTheDonationFromTheCaller() public {
        usdc.mint(PILOT, 1000e6);
        vm.prank(PILOT);
        usdc.approve(address(protector), 1000e6);
        ProtocolAction memory action = _positionMove(usdc, 0, 0, 0, 1000e6);
        action.donation_mt_amount = 1000e6;

        _runBatch(_single(action));

        assertEq(usdc.balanceOf(PILOT), 0, "donation not taken from the pilot");
        assertEq(uint256(protector.getMainTokenTotalBalance()), INITIAL_NAV, "NAV after the covered loss");
        assertEq(_getAccumulatedDecreasePoints(), 0, "a covered loss was accumulated");
    }

    function test_RelativeAmount_TakesAShareOfTheWalletBalance() public {
        uint256 halfOfTheWallet = ((uint256(protector.TOKEN_COUNT()) + protector.MAIN_TOKEN_INDEX()) << 64) | 0.5e18;

        _runBatch(_single(_relativeDexDeposit(halfOfTheWallet)));

        assertEq(dex.positions(address(protector), address(usdc)), HOLDER_DEPOSIT / 2, "deposited amount");
    }

    function test_RelativeAmount_UsesTheBalanceLeftByThePreviousAction() public {
        uint256 halfOfTheWallet = ((uint256(protector.TOKEN_COUNT()) + protector.MAIN_TOKEN_INDEX()) << 64) | 0.5e18;
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _relativeDexDeposit(halfOfTheWallet);
        actions[1] = _relativeDexDeposit(halfOfTheWallet);

        _runBatch(actions);

        assertEq(dex.positions(address(protector), address(usdc)), HOLDER_DEPOSIT * 3 / 4, "deposited");
        assertEq(usdc.balanceOf(address(protector)), HOLDER_DEPOSIT / 4, "left in the wallet");
    }

    function test_RelativeAmount_TakesAShareOfTheProtocolBalance() public {
        uint256 wholeWallet = ((uint256(protector.TOKEN_COUNT()) + protector.MAIN_TOKEN_INDEX()) << 64) | 1e18;
        _runBatch(_single(_relativeDexDeposit(wholeWallet)));
        uint256 wholeProtocolBalance =
            ((2 * uint256(protector.TOKEN_COUNT()) + protector.MAIN_TOKEN_INDEX()) << 64) | 1e18;
        ProtocolAction memory withdrawal = _action(
            dexReaderIndex,
            DEX_INDEX,
            abi.encodeCall(
                MockDex.withdraw, (address(usdc), wholeProtocolBalance, ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE)
            )
        );
        withdrawal.relative_amount_slot_indexes = hex"01";

        _runBatch(_single(withdrawal));

        assertEq(dex.positions(address(protector), address(usdc)), 0, "left in the protocol");
        assertEq(usdc.balanceOf(address(protector)), HOLDER_DEPOSIT, "wallet balance");
    }

    function test_RelativeAmount_RevertsForASlotOutsideTheCalldata() public {
        uint256 wholeWallet = ((uint256(protector.TOKEN_COUNT()) + protector.MAIN_TOKEN_INDEX()) << 64) | 1e18;
        ProtocolAction memory action = _relativeDexDeposit(wholeWallet);
        action.relative_amount_slot_indexes = hex"03";

        vm.expectRevert(bytes("E_47"));
        _runBatch(_single(action));
    }

    function test_RelativeAmount_AcceptsTheLastWordOfTheCalldata() public {
        uint256 tenthOfTheWallet = ((uint256(protector.TOKEN_COUNT()) + protector.MAIN_TOKEN_INDEX()) << 64) | 0.1e18;
        ProtocolAction memory action = _positionMove(usdc, 100_000e6, 0, 0, tenthOfTheWallet);
        action.relative_amount_slot_indexes = hex"04";

        _runBatch(_single(action));

        assertEq(action.data.length, 4 + 5 * 32, "slot 4 is not the last word");
        assertEq(usdc.balanceOf(address(protector)), HOLDER_DEPOSIT - 100_000e6, "burned amount");
    }

    function test_RelativeAmount_RevertsForMoreThanTheWholeBalance() public {
        uint256 moreThanTheWallet =
            ((uint256(protector.TOKEN_COUNT()) + protector.MAIN_TOKEN_INDEX()) << 64) | (1e18 + 1);

        vm.expectRevert(bytes("E_45"));
        _runBatch(_single(_relativeDexDeposit(moreThanTheWallet)));
    }

    function test_RelativeAmount_RevertsForANegativeBalance() public {
        ProtocolAction[] memory loan = new ProtocolAction[](2);
        loan[0] = _approving(
            _action(
                dexReaderIndex,
                DEX_INDEX,
                abi.encodeCall(MockDex.deposit, (address(weth), 10e18, ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE))
            ),
            weth,
            10e18
        );
        loan[1] = _action(
            dexReaderIndex,
            DEX_INDEX,
            abi.encodeCall(MockDex.borrow, (address(usdc), 1000e6, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT))
        );
        _runBatch(loan);
        uint256 wholeProtocolBalance =
            ((2 * uint256(protector.TOKEN_COUNT()) + protector.MAIN_TOKEN_INDEX()) << 64) | 1e18;

        vm.expectRevert(bytes("E_42"));
        _runBatch(_single(_relativeDexDeposit(wholeProtocolBalance)));
    }

    function _relativeDexDeposit(uint256 relativeAmountWord) internal view returns (ProtocolAction memory action) {
        action = _approving(
            _action(
                dexReaderIndex,
                DEX_INDEX,
                abi.encodeCall(
                    MockDex.deposit, (address(usdc), relativeAmountWord, ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE)
                )
            ),
            usdc,
            type(uint256).max
        );
        action.relative_amount_slot_indexes = hex"01";
    }

    function _removePositionSlotByEmergency() internal {
        ProtocolAction[] memory removal = _single(_activate(positionReaderIndex, POSITION_INDEX, ""));
        bytes memory signature = _signEmergency(removal);
        vm.prank(PILOT);
        protector.performMultipleActions(removal, signature);
    }
}
