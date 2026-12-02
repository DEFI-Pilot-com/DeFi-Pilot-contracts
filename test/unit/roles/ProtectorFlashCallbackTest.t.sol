// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, ProtocolAction, ActionType} from "../../../src/ProtectorV2.sol";
import {MockDex} from "../../invariant/utils/MockDex.sol";
import {MockFlashLender} from "../../invariant/utils/MockFlashLender.sol";
import {ProtectorRolesTestBase} from "./ProtectorRolesTestBase.sol";
import {MockAaveLikeLender} from "./RolesMocks.sol";

contract ProtectorFlashCallbackTest is ProtectorRolesTestBase {
    uint256 internal constant LOAN = 1_000_000e6;

    MockAaveLikeLender internal aaveLender;

    function setUp() public override {
        super.setUp();
        aaveLender = new MockAaveLikeLender();
    }

    function test_FlashLoan_NestedActionsRunAgainstASnapshotThatHoldsTheLoan() public {
        ProtocolAction[] memory nestedActions = _single(_dexDeposit(LOAN));

        _runBatch(_single(_flashLoan(usdc, LOAN, nestedActions)));

        assertEq(dex.positions(address(protector), address(usdc)), LOAN, "nested deposit");
        assertEq(usdc.balanceOf(address(protector)), HOLDER_DEPOSIT - LOAN, "wallet after repaying the loan");
        assertEq(usdc.allowance(address(protector), address(lender)), 0, "allowance left to the lender");
        assertEq(uint256(protector.getMainTokenTotalBalance()), INITIAL_NAV, "NAV");
    }

    function test_FlashLoan_RevertsANestedActionAboveTheActionLimit() public {
        ProtocolAction[] memory nestedActions =
            _single(_dexSwap(usdc, 100_000e6, weth, 32.6e18, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT));

        vm.expectRevert(_reraised(_reraised(_errorString("E_56"))));
        _runBatch(_single(_flashLoan(usdc, LOAN, nestedActions)));
    }

    function test_FlashLoan_RevertsWhenTheNetLossOfTheLoanIsAboveTheActionLimit() public {
        // three swaps of 0.7% each: USDC -> WETH -> USDC -> WETH
        ProtocolAction[] memory nestedActions = new ProtocolAction[](3);
        nestedActions[0] = _dexSwap(usdc, 100_000e6, weth, 33.1e18, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT);
        nestedActions[1] = _dexSwap(weth, 33.1e18, usdc, 98_604.9e6, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT);
        nestedActions[2] = _dexSwap(usdc, 98_604.9e6, weth, 32.6382219e18, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT);

        vm.expectRevert(bytes("E_56"));
        _runBatch(_single(_flashLoan(usdc, LOAN, nestedActions)));
    }

    function test_FlashLoan_AccumulatesTheNetLossOfTheLoan() public {
        ProtocolAction[] memory nestedActions =
            _single(_dexSwap(usdc, 100_000e6, weth, 33.1e18, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT));

        _runBatch(_single(_flashLoan(usdc, LOAN, nestedActions)));

        assertEq(_getAccumulatedDecreasePoints(), 700e6 * POINTS_SCALE / (INITIAL_NAV - 700e6), "accumulated loss");
    }

    /// P-ROLES-16 (M8), accepted as Low (decision 94; accepted-findings "Losses inside a flash-loan callback reach
    /// the accumulated decrease only by their net result"): nested losses that gains inside the same loan offset pass
    /// as the net result of the loan, even when they add up above every limit.
    function test_FlashLoan_NestedLossesOffsetInsideTheLoanPassAsItsNetResult() public {
        uint256 bigLoan = 10_000_000e6;
        // two moves of the loan through the position, 0.9% loss each, every loss covered by a gain right after:
        // net zero, nested losses 179 190 USDC = 13.8% of NAV
        ProtocolAction[] memory nestedActions = new ProtocolAction[](4);
        nestedActions[0] = _positionMove(usdc, 9_910_000e6, 0, 0, 10_000_000e6);
        nestedActions[1] = _positionMove(usdc, 9_910_000e6, 0, 90_000e6, 0);
        nestedActions[2] = _positionMove(usdc, 0, 0, 9_820_810e6, 0);
        nestedActions[3] = _positionMove(usdc, 0, 0, 89_190e6, 0);

        _runBatch(_single(_flashLoan(usdc, bigLoan, nestedActions)));

        assertEq(uint256(protector.getMainTokenTotalBalance()), INITIAL_NAV, "NAV");
        assertEq(_getAccumulatedDecreasePoints(), 0, "accumulated decrease");
    }

    /// P-ROLES-16 / G-3, accepted as above: the accumulated decrease counts the loan as one action measured from
    /// before the loan to after its callback, so offset nested losses add nothing to it.
    function test_FlashLoan_AccumulatesOnlyTheNetResultOfTheNestedActions() public {
        ProtocolAction[] memory nestedActions = new ProtocolAction[](4);
        nestedActions[0] = _positionMove(usdc, 995_000e6, 0, 0, 1_000_000e6);
        nestedActions[1] = _positionMove(usdc, 995_000e6, 0, 5000e6, 0);
        nestedActions[2] = _positionMove(usdc, 0, 0, 990_025e6, 0);
        nestedActions[3] = _positionMove(usdc, 0, 0, 4975e6, 0);

        _runBatch(_single(_flashLoan(usdc, LOAN, nestedActions)));

        assertEq(uint256(protector.getMainTokenTotalBalance()), INITIAL_NAV, "NAV");
        assertEq(_getAccumulatedDecreasePoints(), 0, "offset nested losses reached the accumulated decrease");
    }

    /// CHK-FLASH-1 = P-ROLES-7, accepted (decision 203, replaces 64 and 88): a flash loan runs in an emergency batch.
    function test_FlashLoan_RunsInAnEmergencyBatch() public {
        ProtocolAction[] memory actions = _single(_flashLoan(usdc, LOAN, _single(_dexDeposit(LOAN))));
        bytes memory signature = _signEmergency(actions);

        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);

        assertEq(dex.positions(address(protector), address(usdc)), LOAN, "nested deposit");
        assertEq(usdc.balanceOf(address(protector)), HOLDER_DEPOSIT - LOAN, "wallet after repaying the loan");
        assertEq(usdc.allowance(address(protector), address(lender)), 0, "allowance left to the lender");
        assertEq(uint256(protector.getMainTokenTotalBalance()), INITIAL_NAV, "NAV");
    }

    /// Master 5d2a28ec: the emergency mode reaches the nested actions of the loan. A nested swap that loses 2.2%, above
    /// the action limit of a regular batch, runs, and the accumulated decrease is not touched.
    function test_FlashLoan_NestedActionAboveTheActionLimitRunsInAnEmergencyBatch() public {
        ProtocolAction[] memory actions = _single(
            _flashLoan(usdc, LOAN, _single(_dexSwap(usdc, 100_000e6, weth, 32.6e18, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT)))
        );
        bytes memory signature = _signEmergency(actions);

        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);

        assertEq(weth.balanceOf(address(protector)), PROTECTOR_WETH + 32.6e18, "WETH of the nested swap");
        assertEq(uint256(protector.getMainTokenTotalBalance()), INITIAL_NAV - 2200e6, "NAV after the 2.2% loss");
        assertEq(_getAccumulatedDecreasePoints(), 0, "accumulated decrease");
    }

    /// Master 5d2a28ec, the case of a stale feed: a regular batch stops on the snapshot before the loan (E_61); the
    /// emergency batch runs the loan, and its callback takes no snapshot, so the stale feed is never read.
    function test_FlashLoan_EmergencyBatchRunsTheLoanWithAStaleFeed() public {
        ProtocolAction[] memory actions = _single(_flashLoan(usdc, LOAN, _single(_dexDeposit(LOAN))));
        _makeWethFeedStale();

        vm.expectRevert(bytes("E_61"));
        _runBatch(actions);

        bytes memory signature = _signEmergency(actions);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);

        assertEq(dex.positions(address(protector), address(usdc)), LOAN, "nested deposit");
        assertEq(usdc.balanceOf(address(protector)), HOLDER_DEPOSIT - LOAN, "wallet after repaying the loan");
        assertEq(usdc.allowance(address(protector), address(lender)), 0, "allowance left to the lender");
    }

    /// The emergency flag lives in the transient slot of the armed callee and is written per action: a regular batch
    /// right after an emergency one in the same transaction checks the nested actions of its loan again.
    function test_FlashLoan_RegularBatchAfterAnEmergencyBatchInTheSameTransactionChecksNestedActions() public {
        ProtocolAction[] memory emergencyActions = _single(_flashLoan(usdc, LOAN, _single(_dexDeposit(LOAN))));
        bytes memory signature = _signEmergency(emergencyActions);
        vm.prank(PILOT);
        protector.performMultipleActions(emergencyActions, signature);

        ProtocolAction[] memory regularActions = _single(
            _flashLoan(usdc, LOAN, _single(_dexSwap(usdc, 100_000e6, weth, 32.6e18, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT)))
        );
        vm.expectRevert(_reraised(_reraised(_errorString("E_56"))));
        _runBatch(regularActions);
    }

    /// The emergency mode keeps the restrictions of the callback: no activation (reader data) inside the loan.
    function test_PerformCallbackActions_RevertsForANestedActivationInAnEmergencyBatch() public {
        ProtocolAction[] memory actions =
            _single(_flashLoan(usdc, LOAN, _single(_activate(positionReaderIndex, SECOND_POSITION_INDEX, hex"01"))));
        bytes memory signature = _signEmergency(actions);

        vm.expectRevert(_reraised(_reraised(_errorString("E_69"))));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);
    }

    /// The emergency mode keeps the restrictions of the callback: no donation inside the loan.
    function test_PerformCallbackActions_RevertsForANestedDonationInAnEmergencyBatch() public {
        ProtocolAction[] memory nestedActions = _single(_dexDeposit(LOAN));
        nestedActions[0].donation_mt_amount = 1;
        ProtocolAction[] memory actions = _single(_flashLoan(usdc, LOAN, nestedActions));
        bytes memory signature = _signEmergency(actions);

        vm.expectRevert(_reraised(_reraised(_errorString("E_69"))));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);
    }

    /// An emergency loan disarms the callback after the action as a regular one does.
    function test_OnMorphoFlashLoan_IsDisarmedAfterTheFlashActionOfAnEmergencyBatch() public {
        ProtocolAction[] memory actions = _single(_flashLoan(usdc, LOAN, new ProtocolAction[](0)));
        bytes memory signature = _signEmergency(actions);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);

        vm.expectRevert(bytes("E_66"));
        vm.prank(address(lender));
        protector.onMorphoFlashLoan(1, abi.encodeCall(ProtectorV2.performCallbackActions, (new ProtocolAction[](0))));
    }

    /// The Aave callback (executeOperation) runs in the emergency mode too: a nested 2.2% loss passes.
    function test_ExecuteOperation_RunsNestedActionsWithoutChecksInAnEmergencyBatch() public {
        uint256 premium = 50e6;
        ProtocolAction[] memory actions = _single(
            _aaveFlashLoan(
                LOAN,
                premium,
                _single(_dexSwap(usdc, 100_000e6, weth, 32.6e18, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT))
            )
        );
        bytes memory signature = _signEmergency(actions);

        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);

        assertEq(usdc.balanceOf(address(protector)), HOLDER_DEPOSIT - 100_000e6 - premium, "wallet USDC");
        assertEq(weth.balanceOf(address(protector)), PROTECTOR_WETH + 32.6e18, "WETH of the nested swap");
        assertEq(usdc.allowance(address(protector), address(aaveLender)), 0, "allowance left to the lender");
    }

    /// The same Aave loan in a regular batch is stopped by the balance guard of the nested swap.
    function test_ExecuteOperation_RevertsANestedActionAboveTheActionLimitInARegularBatch() public {
        ProtocolAction[] memory actions = _single(
            _aaveFlashLoan(
                LOAN, 50e6, _single(_dexSwap(usdc, 100_000e6, weth, 32.6e18, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT))
            )
        );

        vm.expectRevert(_reraised(_reraised(_errorString("E_56"))));
        _runBatch(actions);
    }

    /// Decision 203, why the flash loan stays in the emergency mode: with the sequencer reported down a regular batch
    /// is refused (E_51), and the emergency batch still runs the loan; the nested actions check neither the sequencer
    /// nor, since master 5d2a28ec, the balances.
    function test_FlashLoan_EmergencyBatchRunsTheLoanWhileTheSequencerCheckRefusesARegularBatch() public {
        ProtocolAction[] memory actions = _single(_flashLoan(usdc, LOAN, _single(_dexDeposit(LOAN))));
        sequencerFeed.setAnswer(1);

        vm.expectRevert(bytes("E_51"));
        _runBatch(actions);

        bytes memory signature = _signEmergency(actions);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);

        assertEq(dex.positions(address(protector), address(usdc)), LOAN, "nested deposit");
        assertEq(uint256(protector.getMainTokenTotalBalance()), INITIAL_NAV, "NAV");
    }

    function test_OnMorphoFlashLoan_RevertsForACallerThatIsNotArmed() public {
        vm.expectRevert(bytes("E_66"));
        vm.prank(STRANGER);
        protector.onMorphoFlashLoan(1, abi.encodeCall(ProtectorV2.performCallbackActions, (new ProtocolAction[](0))));
    }

    function test_OnMorphoFlashLoan_IsDisarmedAfterTheFlashAction() public {
        _runBatch(_single(_flashLoan(usdc, LOAN, new ProtocolAction[](0))));

        vm.expectRevert(bytes("E_66"));
        vm.prank(address(lender));
        protector.onMorphoFlashLoan(1, abi.encodeCall(ProtectorV2.performCallbackActions, (new ProtocolAction[](0))));
    }

    function test_OnMorphoFlashLoan_RevertsForDataShorterThanASelector() public {
        ProtocolAction memory action = _flashLoanWithData(hex"010203");

        vm.expectRevert(_reraised(_errorString("E_67")));
        _runBatch(_single(action));
    }

    function test_OnMorphoFlashLoan_RevertsForDataOfAnotherFunction() public {
        ProtocolAction memory action =
            _flashLoanWithData(abi.encodeCall(ProtectorV2.performMultipleActions, (new ProtocolAction[](0), "")));

        vm.expectRevert(_reraised(_errorString("E_67")));
        _runBatch(_single(action));
    }

    function test_PerformCallbackActions_RevertsForAnyCallerButTheProtector() public {
        vm.expectRevert(bytes("E_68"));
        vm.prank(PILOT);
        protector.performCallbackActions(new ProtocolAction[](0));
    }

    function test_PerformCallbackActions_RevertsForANestedActivation() public {
        ProtocolAction[] memory nestedActions = _single(_activate(positionReaderIndex, SECOND_POSITION_INDEX, hex"01"));

        vm.expectRevert(_reraised(_reraised(_errorString("E_69"))));
        _runBatch(_single(_flashLoan(usdc, LOAN, nestedActions)));
    }

    function test_PerformCallbackActions_RevertsForANestedDonation() public {
        ProtocolAction[] memory nestedActions = _single(_dexDeposit(LOAN));
        nestedActions[0].donation_mt_amount = 1;

        vm.expectRevert(_reraised(_reraised(_errorString("E_69"))));
        _runBatch(_single(_flashLoan(usdc, LOAN, nestedActions)));
    }

    function test_ExecuteOperation_RunsTheNestedActionsOfTheProtectorOwnLoan() public {
        uint256 premium = 50e6;
        ProtocolAction[] memory nestedActions = _single(
            _dexSwap(usdc, 100_000e6, weth, 33_333_333_333_333_333_333, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT)
        );

        _runBatch(_single(_aaveFlashLoan(LOAN, premium, nestedActions)));

        assertEq(usdc.balanceOf(address(protector)), HOLDER_DEPOSIT - 100_000e6 - premium, "wallet USDC");
        assertEq(usdc.allowance(address(protector), address(aaveLender)), 0, "allowance left to the lender");
    }

    function test_ExecuteOperation_RevertsForALoanStartedByAnotherAccount() public {
        vm.expectRevert(bytes("E_71"));
        vm.prank(STRANGER);
        aaveLender.flashLoan(
            address(protector),
            usdc,
            LOAN,
            0,
            abi.encodeCall(ProtectorV2.performCallbackActions, (new ProtocolAction[](0)))
        );
    }

    function test_ExecuteOperation_RevertsForACallerThatIsNotArmed() public {
        vm.expectRevert(bytes("E_66"));
        vm.prank(STRANGER);
        protector.executeOperation(
            new address[](0),
            new uint256[](0),
            new uint256[](0),
            address(protector),
            abi.encodeCall(ProtectorV2.performCallbackActions, (new ProtocolAction[](0)))
        );
    }

    function _dexDeposit(uint256 amount) internal view returns (ProtocolAction memory) {
        return _approving(
            _action(
                dexReaderIndex,
                DEX_INDEX,
                abi.encodeCall(MockDex.deposit, (address(usdc), amount, ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE))
            ),
            usdc,
            amount
        );
    }

    /// WETH feed reported 50 days ago, older than the heartbeat of the stand (65 535 minutes, about 45.5 days).
    function _makeWethFeedStale() internal {
        vm.warp(block.timestamp + 50 days);
        vm.mockCall(
            address(wethFeed),
            abi.encodeWithSignature("latestRoundData()"),
            abi.encode(uint80(1), int256(3000e8), block.timestamp - 50 days, block.timestamp - 50 days, uint80(1))
        );
    }

    function _flashLoanWithData(bytes memory callbackData) internal view returns (ProtocolAction memory) {
        return _approving(
            _action(
                dexReaderIndex,
                LENDER_INDEX,
                abi.encodeCall(MockFlashLender.flashLoan, (address(usdc), LOAN, callbackData))
            ),
            usdc,
            LOAN
        );
    }

    function _aaveFlashLoan(uint256 amount, uint256 premium, ProtocolAction[] memory nestedActions)
        internal
        returns (ProtocolAction memory)
    {
        positionReader.setTargets(address(aaveLender), address(aaveLender));
        positionReader.setActionTypes(ActionType.ALLOWED_WITH_CALLBACK_AND_BALANCE_DELTA_LIMIT, ActionType.NOT_ALLOWED);
        return _approving(
            _action(
                positionReaderIndex,
                POSITION_INDEX,
                abi.encodeCall(
                    MockAaveLikeLender.flashLoan,
                    (
                        address(protector),
                        usdc,
                        amount,
                        premium,
                        abi.encodeCall(ProtectorV2.performCallbackActions, (nestedActions))
                    )
                )
            ),
            usdc,
            amount + premium
        );
    }
}
