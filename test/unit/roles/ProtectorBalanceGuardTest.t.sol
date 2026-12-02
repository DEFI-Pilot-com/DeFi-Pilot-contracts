// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, ProtectorExtension, Config, ProtocolAction, ActionType} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {MainTokenKind, ProtectorParams} from "../../helpers/MockProtectorTestBase.sol";
import {ProtectorRolesTestBase} from "./ProtectorRolesTestBase.sol";
import {MockScriptedReader} from "./RolesMocks.sol";

contract ProtectorBalanceGuardTest is ProtectorRolesTestBase {
    function test_WithoutBalanceChange_PassesWhenNothingMoves() public {
        positionReader.setActionTypes(ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE, ActionType.NOT_ALLOWED);

        _runBatch(_single(_positionMove(usdc, 0, 0, 0, 0)));

        assertEq(uint256(protector.getMainTokenTotalBalance()), INITIAL_NAV, "NAV changed");
    }

    function test_WithoutBalanceChange_RevertsOnAGainOfOneUnit() public {
        positionReader.setActionTypes(ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE, ActionType.NOT_ALLOWED);

        vm.expectRevert(bytes("E_52"));
        _runBatch(_single(_positionMove(usdc, 0, 0, 1, 0)));
    }

    function test_WithoutBalanceChange_RevertsWhenValueOnlyMovesIntoTheProtocol() public {
        positionReader.setActionTypes(ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE, ActionType.NOT_ALLOWED);

        vm.expectRevert(bytes("E_52"));
        _runBatch(_single(_positionMove(usdc, 1000e6, 0, 0, 1000e6)));
    }

    function test_WithBalanceIncrease_PassesOnAGainOfOneUnit() public {
        positionReader.setActionTypes(ActionType.ALLOWED_WITH_BALANCE_INCREASE, ActionType.NOT_ALLOWED);

        _runBatch(_single(_positionMove(usdc, 0, 0, 1, 0)));

        assertEq(uint256(protector.getMainTokenTotalBalance()), INITIAL_NAV + 1, "NAV after the gain");
    }

    function test_WithBalanceIncrease_RevertsWhenTheValueOnlyMoves() public {
        positionReader.setActionTypes(ActionType.ALLOWED_WITH_BALANCE_INCREASE, ActionType.NOT_ALLOWED);

        vm.expectRevert(bytes("E_53"));
        _runBatch(_single(_positionMove(usdc, 1000e6, 0, 0, 1000e6)));
    }

    function test_WithBalanceIncrease_RevertsWhenNothingMoves() public {
        positionReader.setActionTypes(ActionType.ALLOWED_WITH_BALANCE_INCREASE, ActionType.NOT_ALLOWED);

        vm.expectRevert(bytes("E_53"));
        _runBatch(_single(_positionMove(usdc, 0, 0, 0, 0)));
    }

    function test_WithoutBalanceDecrease_PassesWhenValueMovesIntoTheProtocol() public {
        positionReader.setActionTypes(ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE, ActionType.NOT_ALLOWED);

        _runBatch(_single(_positionMove(usdc, 1000e6, 0, 0, 1000e6)));

        assertEq(uint256(protector.getMainTokenTotalBalance()), INITIAL_NAV, "NAV after the deposit");
        assertEq(_getAccumulatedDecreasePoints(), 0, "a move without loss was accumulated");
    }

    function test_WithoutBalanceDecrease_RevertsOnALossOfOneUnit() public {
        positionReader.setActionTypes(ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE, ActionType.NOT_ALLOWED);

        vm.expectRevert(bytes("E_54"));
        _runBatch(_single(_positionMove(usdc, 1000e6 - 1, 0, 0, 1000e6)));
    }

    function test_WithoutDecreaseAndDebtChange_PassesWhenValueMovesIntoTheProtocol() public {
        positionReader.setActionTypes(
            ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE_AND_NEGATIVE_BALANCE_CHANGE, ActionType.NOT_ALLOWED
        );

        _runBatch(_single(_positionMove(usdc, 1000e6, 0, 0, 1000e6)));

        assertEq(uint256(protector.getMainTokenTotalBalance()), INITIAL_NAV, "NAV after the deposit");
    }

    function test_WithoutDecreaseAndDebtChange_RevertsOnABorrowWithoutLoss() public {
        positionReader.setActionTypes(
            ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE_AND_NEGATIVE_BALANCE_CHANGE, ActionType.NOT_ALLOWED
        );

        vm.expectRevert(bytes("E_55"));
        _runBatch(_single(_positionMove(usdc, 0, 1000e6, 1000e6, 0)));
    }

    function test_WithoutDecreaseAndDebtChange_RevertsOnALossOfOneUnit() public {
        positionReader.setActionTypes(
            ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE_AND_NEGATIVE_BALANCE_CHANGE, ActionType.NOT_ALLOWED
        );

        vm.expectRevert(bytes("E_55"));
        _runBatch(_single(_positionMove(usdc, 1000e6 - 1, 0, 0, 1000e6)));
    }

    function test_DeltaLimit_PassesAMixedLossOfExactlyOnePercentAndAccumulatesIt() public {
        _runBatch(_single(_positionMove(usdc, 99_000e6, 0, 0, 100_000e6)));

        uint256 navAfter = INITIAL_NAV - 1000e6;
        assertEq(uint256(protector.getMainTokenTotalBalance()), navAfter, "NAV after the loss");
        assertEq(_getAccumulatedDecreasePoints(), 1000e6 * POINTS_SCALE / navAfter, "accumulated loss points");
    }

    function test_DeltaLimit_RevertsAMixedLossOfOneUnitAboveOnePercent() public {
        vm.expectRevert(bytes("E_56"));
        _runBatch(_single(_positionMove(usdc, 99_000e6 - 1, 0, 0, 100_000e6)));
    }

    function test_DeltaLimit_PassesAPureLossUpToTheDustFloor() public {
        _runBatch(_single(_positionMove(usdc, 0, 0, 0, DUST_FLOOR)));

        assertEq(uint256(protector.getMainTokenTotalBalance()), INITIAL_NAV - DUST_FLOOR, "NAV after the dust loss");
    }

    function test_DeltaLimit_RevertsAPureLossOfOneUnitAboveTheDustFloor() public {
        vm.expectRevert(bytes("E_56"));
        _runBatch(_single(_positionMove(usdc, 0, 0, 0, DUST_FLOOR + 1)));
    }

    function test_DeltaLimit_PassesAPureGainOfAnySize() public {
        _runBatch(_single(_positionMove(usdc, 0, 0, 10_000_000e6, 0)));

        assertEq(uint256(protector.getMainTokenTotalBalance()), INITIAL_NAV + 10_000_000e6, "NAV after the gain");
    }

    function test_DeltaLimit_RevertsAPureGainThatChangesTheDebt() public {
        vm.expectRevert(bytes("E_56"));
        _runBatch(_single(_positionMove(weth, 2e18, 1e18, 0, 0)));
    }

    function test_DeltaLimit_PassesABorrowWhereTheLoanArrivesInTheWallet() public {
        _runBatch(_single(_positionMove(usdc, 0, 1000e6, 1000e6, 0)));

        assertEq(uint256(protector.getMainTokenTotalBalance()), INITIAL_NAV, "NAV after the borrow");
    }

    function test_Rounding_PassesAMixedLossOfExactlyTheRoundingLimit() public {
        positionReader.setActionTypes(ActionType.ALLOWED_WITH_BALANCE_ROUNDING, ActionType.NOT_ALLOWED);

        _runBatch(_single(_positionMove(usdc, 99_900e6, 0, 0, 100_000e6)));

        assertEq(uint256(protector.getMainTokenTotalBalance()), INITIAL_NAV - 100e6, "NAV after the rounding loss");
    }

    function test_Rounding_RevertsAMixedLossOfOneUnitAboveTheRoundingLimit() public {
        positionReader.setActionTypes(ActionType.ALLOWED_WITH_BALANCE_ROUNDING, ActionType.NOT_ALLOWED);

        vm.expectRevert(bytes("E_56"));
        _runBatch(_single(_positionMove(usdc, 99_900e6 - 1, 0, 0, 100_000e6)));
    }

    function test_Rounding_RevertsAPureLossOfOneUnitAboveTheDustFloor() public {
        positionReader.setActionTypes(ActionType.ALLOWED_WITH_BALANCE_ROUNDING, ActionType.NOT_ALLOWED);

        vm.expectRevert(bytes("E_56"));
        _runBatch(_single(_positionMove(usdc, 0, 0, 0, DUST_FLOOR + 1)));
    }

    function test_IncreaseOrDeltaLimit_PassesAGainThatChangesTheDebt() public {
        positionReader.setActionTypes(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, ActionType.NOT_ALLOWED);

        _runBatch(_single(_positionMove(weth, 2e18, 1e18, 0, 0)));

        assertEq(uint256(protector.getMainTokenTotalBalance()), INITIAL_NAV + 3000e6, "NAV after the gain");
    }

    function test_IncreaseOrDeltaLimit_PassesAMixedLossOfExactlyOnePercent() public {
        positionReader.setActionTypes(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, ActionType.NOT_ALLOWED);

        _runBatch(_single(_positionMove(usdc, 99_000e6, 0, 0, 100_000e6)));

        assertEq(uint256(protector.getMainTokenTotalBalance()), INITIAL_NAV - 1000e6, "NAV after the loss");
    }

    function test_IncreaseOrDeltaLimit_RevertsAMixedLossOfOneUnitAboveOnePercent() public {
        positionReader.setActionTypes(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, ActionType.NOT_ALLOWED);

        vm.expectRevert(bytes("E_56"));
        _runBatch(_single(_positionMove(usdc, 99_000e6 - 1, 0, 0, 100_000e6)));
    }

    function test_IncreaseOrDeltaLimit_RevertsAPureLossOfOneUnitAboveTheDustFloor() public {
        positionReader.setActionTypes(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, ActionType.NOT_ALLOWED);

        vm.expectRevert(bytes("E_56"));
        _runBatch(_single(_positionMove(usdc, 0, 0, 0, DUST_FLOOR + 1)));
    }

    function test_CallbackType_RevertsAMixedLossOfOneUnitAboveOnePercent() public {
        positionReader.setActionTypes(ActionType.ALLOWED_WITH_CALLBACK_AND_BALANCE_DELTA_LIMIT, ActionType.NOT_ALLOWED);

        vm.expectRevert(bytes("E_56"));
        _runBatch(_single(_positionMove(usdc, 99_000e6 - 1, 0, 0, 100_000e6)));
    }

    function test_CallbackType_PassesAMixedLossOfExactlyOnePercent() public {
        positionReader.setActionTypes(ActionType.ALLOWED_WITH_CALLBACK_AND_BALANCE_DELTA_LIMIT, ActionType.NOT_ALLOWED);

        _runBatch(_single(_positionMove(usdc, 99_000e6, 0, 0, 100_000e6)));

        assertEq(uint256(protector.getMainTokenTotalBalance()), INITIAL_NAV - 1000e6, "NAV after the loss");
    }

    function test_DeltaFloor_IsOneUnitWhenNoOtherTokenIsPriced() public {
        weth.burn(address(protector), PROTECTOR_WETH);

        _runBatch(_single(_positionMove(usdc, 0, 0, 0, 1)));
        vm.expectRevert(bytes("E_56"));
        _runBatch(_single(_positionMove(usdc, 0, 0, 0, 2)));
    }

    function test_DeltaFloor_AddsTwoUnitsAndTheRateOfEveryPinnedAuxToken() public {
        // 1 base unit of the second aux token = 50 USDC units: floor = 3 + (2 + 50)
        auxReader.addAuxToken(IERC20Extended(makeAddr("secondAux")), 50e45);
        _runBatch(_single(_activate(auxReaderIndex, 1, hex"00")));

        _runBatch(_single(_positionMove(usdc, 0, 0, 0, DUST_FLOOR + 52)));
        vm.expectRevert(bytes("E_56"));
        _runBatch(_single(_positionMove(usdc, 0, 0, 0, DUST_FLOOR + 53)));
    }

    function test_DeltaFloor_AddsTheValueOfOneUnitOfEveryPricedNonMainToken() public {
        ProtectorParams memory params = ProtectorParams(MainTokenKind.WETH, 0, 0, 0, 0, 0, type(uint128).max);
        _deployTokens(params);
        IERC20Extended[] memory legTokens = new IERC20Extended[](2);
        (legTokens[0], legTokens[1]) = (weth, usdc);
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = new MockScriptedReader(legTokens);
        bytes32[] memory permissions = new bytes32[](1);
        permissions[0] = bytes32(uint256(1));
        Config memory config = _buildConfig(params, readers, permissions);
        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");
        weth.mint(address(protector), 10e18);
        usdc.mint(address(protector), 1000e6);
        _runBatch(_single(_activate(0, 0, hex"01")));
        // 1 USDC unit = 1e-6 USD / 3000 USD per ETH = 333 333 333 wei: floor = 1 + (2 + 333 333 333)
        uint256 dustFloor = 333_333_336;

        _runBatch(_single(_action(0, 0, abi.encodeCall(MockScriptedReader.execute, (weth, 0, 0, 0, dustFloor)))));
        vm.expectRevert(bytes("E_56"));
        _runBatch(_single(_action(0, 0, abi.encodeCall(MockScriptedReader.execute, (weth, 0, 0, 0, dustFloor + 1)))));
    }

    function test_AccumulatedDecrease_AddsTheLossPointsOfEveryActionOfTheBatch() public {
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _positionMove(usdc, 99_000e6, 0, 0, 100_000e6);
        actions[1] = _positionMove(weth, 1.98e18, 0, 0, 2e18);

        _runBatch(actions);

        uint256 navAfterFirst = INITIAL_NAV - 1000e6;
        uint256 navAfterSecond = navAfterFirst - 60e6;
        assertEq(
            _getAccumulatedDecreasePoints(),
            1000e6 * POINTS_SCALE / navAfterFirst + 60e6 * POINTS_SCALE / navAfterSecond,
            "accumulated loss points"
        );
    }

    function test_AccumulatedDecrease_AGainDoesNotReduceIt() public {
        _runBatch(_single(_positionMove(usdc, 99_000e6, 0, 0, 100_000e6)));
        uint256 accumulatedAfterLoss = _getAccumulatedDecreasePoints();

        _runBatch(_single(_positionMove(usdc, 99_000e6, 0, 500_000e6, 0)));

        assertEq(_getAccumulatedDecreasePoints(), accumulatedAfterLoss, "a gain changed the accumulated loss");
    }

    function test_AccumulatedDecrease_StopsTheBatchThatWouldPassTheLimit() public {
        // each batch moves the whole USDC between the wallet and the position and loses 1% of it; loss points are the
        // loss over the NAV after it: 0.7752% + 0.7734% + 0.7716% + 0.7697% + 0.7679% + 0.7660% = 4.6237%
        _runBatch(_single(_positionMove(usdc, 990_000e6, 0, 0, 1_000_000e6)));
        _runBatch(_single(_positionMove(usdc, 0, 0, 980_100e6, 0)));
        _runBatch(_single(_positionMove(usdc, 970_299e6, 0, 0, 980_100e6)));
        _runBatch(_single(_positionMove(usdc, 0, 0, 960_596_010_000, 0)));
        _runBatch(_single(_positionMove(usdc, 950_990_049_900, 0, 0, 960_596_010_000)));
        _runBatch(_single(_positionMove(usdc, 0, 0, 941_480_149_401, 0)));
        assertEq(_getAccumulatedDecreasePoints(), 46_237_177_104_553_000, "accumulated loss points");

        // the seventh adds 0.7641% and would reach 5.3879%, above the 5% limit
        vm.expectRevert(bytes("E_58"));
        _runBatch(_single(_positionMove(usdc, 932_065_347_907, 0, 0, 941_480_149_401)));
        assertEq(
            _getAccumulatedDecreasePoints(), 46_237_177_104_553_000, "a stopped batch changed the accumulated loss"
        );
    }

    function test_AccumulatedDecrease_IsKeptWhileBatchesComeWithinTheExpiry() public {
        _runBatch(_single(_positionMove(usdc, 99_000e6, 0, 0, 100_000e6)));
        uint256 accumulatedAfterLoss = _getAccumulatedDecreasePoints();

        vm.warp(block.timestamp + 1 days - 1);
        _runBatch(new ProtocolAction[](0));
        vm.warp(block.timestamp + 1 days - 1);
        _runBatch(new ProtocolAction[](0));

        assertEq(
            _getAccumulatedDecreasePoints(), accumulatedAfterLoss, "the accumulated loss expired while batches went on"
        );
        (, uint40 lastDecreased) = protector.accumulated_total_decrease();
        assertEq(lastDecreased, block.timestamp, "the idle timer was not restarted");
    }

    function test_AccumulatedDecrease_ExpiresAfterTheIdleTime() public {
        _runBatch(_single(_positionMove(usdc, 99_000e6, 0, 0, 100_000e6)));

        vm.warp(block.timestamp + 1 days);
        _runBatch(new ProtocolAction[](0));

        assertEq(_getAccumulatedDecreasePoints(), 0, "the accumulated loss did not expire");
    }

    function test_AccumulatedDecrease_IsNotTouchedByAnEmergencyBatch() public {
        _runBatch(_single(_positionMove(usdc, 99_000e6, 0, 0, 100_000e6)));
        (uint256 accumulatedBefore, uint40 lastDecreasedBefore) = protector.accumulated_total_decrease();
        vm.warp(block.timestamp + 1 hours);
        ProtocolAction[] memory actions = _single(_positionMove(usdc, 0, 0, 0, 500_000e6));

        bytes memory signature = _signEmergency(actions);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);

        (uint256 accumulatedAfter, uint40 lastDecreasedAfter) = protector.accumulated_total_decrease();
        assertEq(accumulatedAfter, accumulatedBefore, "an emergency batch changed the accumulated loss");
        assertEq(lastDecreasedAfter, lastDecreasedBefore, "an emergency batch restarted the idle timer");
    }

    function test_Sequencer_DownStopsRegularBatches() public {
        sequencerFeed.setAnswer(1);

        vm.expectRevert(bytes("E_51"));
        _runBatch(new ProtocolAction[](0));
    }

    function test_Sequencer_DownDoesNotStopEmergencyBatches() public {
        sequencerFeed.setAnswer(1);
        ProtocolAction[] memory actions = _single(_positionMove(usdc, 0, 0, 0, 1000e6));

        bytes memory signature = _signEmergency(actions);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);

        assertEq(usdc.balanceOf(address(protector)), HOLDER_DEPOSIT - 1000e6, "emergency action did not run");
    }
}
