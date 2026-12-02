// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, ProtectorExtension, Config, ProtocolAction, DecreaseRequested} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {MockReentrantHolder} from "../money/utils/MockReentrantHolder.sol";
import {ProtectorRolesTestBase} from "./ProtectorRolesTestBase.sol";

/// The roles stand with the action lock on (3752728f, d89b8d42): the pilot batch of setUp has just locked entry,
/// exit and the regular HWM charge for LOCK seconds.
contract ProtectorActionLockTest is ProtectorRolesTestBase {
    // the ten-minute window after a pilot action of decision 95
    uint40 internal constant LOCK = 10 minutes;
    uint256 internal constant NEWCOMER_BUDGET = 2000e6;

    address internal NEWCOMER = makeAddr("newcomer");
    address internal RESERVE = makeAddr("reserve");
    uint256 internal lockStart;

    function setUp() public override {
        actionLockSeconds = LOCK;
        super.setUp();
        lockStart = block.timestamp;
        usdc.mint(NEWCOMER, NEWCOMER_BUDGET);
        vm.prank(NEWCOMER);
        usdc.approve(address(protector), NEWCOMER_BUDGET);
    }

    function test_ActionLock_EntryIsRefusedUntilTheLockEnds() public {
        vm.warp(lockStart + LOCK - 1);
        vm.expectRevert(bytes("E_26"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1000e6, NEWCOMER, "");

        vm.warp(lockStart + LOCK);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1000e6, NEWCOMER, "");

        assertEq(protector.LP_TOKEN().balanceOf(NEWCOMER), 1000e6, "LP of the newcomer");
        assertEq(usdc.balanceOf(NEWCOMER), NEWCOMER_BUDGET - 1300e6, "1000 LP at 1.3 USDC");
    }

    function test_ActionLock_OperatorExitIsRefusedUntilTheLockEnds() public {
        vm.warp(lockStart + LOCK - 1);
        vm.expectRevert(bytes("E_26"));
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(POINTS_SCALE / 2, HOLDER);

        vm.warp(lockStart + LOCK);
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(POINTS_SCALE / 2, HOLDER);

        assertEq(protector.LP_TOKEN().balanceOf(HOLDER), HOLDER_DEPOSIT / 2, "LP left");
        assertEq(usdc.balanceOf(HOLDER), INITIAL_NAV / 2, "half of the NAV paid");
    }

    function test_ActionLock_RegularHwmChargeIsRefusedUntilTheLockEnds() public {
        address[] memory users = new address[](1);
        users[0] = HOLDER;
        vm.warp(lockStart + LOCK - 1);
        vm.expectRevert(bytes("E_26"));
        vm.prank(PLATFORM);
        protector.chargeRegularHWMFees(users);

        vm.warp(lockStart + LOCK);
        vm.prank(PLATFORM);
        protector.chargeRegularHWMFees(users);

        (, uint40 lastRegularUpdate) = protector.hwm_registry(HOLDER);
        assertEq(lastRegularUpdate, block.timestamp, "time of the regular charge");
    }

    function test_ActionLock_SelfExitDuringTheLockIsOnlyRequested() public {
        weth.burn(address(protector), PROTECTOR_WETH);

        vm.expectEmit(address(protector));
        emit DecreaseRequested(HOLDER, POINTS_SCALE);
        vm.prank(HOLDER);
        protector.requestUserLiquidityDecrease(POINTS_SCALE);
        assertEq(protector.LP_TOKEN().balanceOf(HOLDER), HOLDER_DEPOSIT, "LP after the request");

        vm.warp(lockStart + LOCK);
        vm.prank(HOLDER);
        protector.requestUserLiquidityDecrease(POINTS_SCALE);

        assertEq(protector.LP_TOKEN().balanceOf(HOLDER), 0, "LP after the self-exit");
        assertEq(usdc.balanceOf(HOLDER), HOLDER_DEPOSIT, "self-exit payout");
    }

    /// accepted-findings "Direct full self-exit is a best-effort shortcut": a request during the lock does not read
    /// NAV; with no lock on, a NAV read that reverts makes the request revert, a partial one included.
    function test_ActionLock_RequestDuringTheLockDoesNotReadNav() public {
        wethFeed.setAnswer(0);

        vm.expectEmit(address(protector));
        emit DecreaseRequested(HOLDER, POINTS_SCALE / 2);
        vm.prank(HOLDER);
        protector.requestUserLiquidityDecrease(POINTS_SCALE / 2);

        vm.warp(lockStart + LOCK);
        vm.expectRevert(bytes("E_60"));
        vm.prank(HOLDER);
        protector.requestUserLiquidityDecrease(POINTS_SCALE / 2);
    }

    function test_ActionLock_EveryBatchRestartsTheLock() public {
        vm.warp(lockStart + LOCK - 1);
        _runBatch(new ProtocolAction[](0));

        vm.warp(lockStart + 2 * LOCK - 2);
        vm.expectRevert(bytes("E_26"));
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(POINTS_SCALE / 2, HOLDER);

        vm.warp(lockStart + 2 * LOCK - 1);
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(POINTS_SCALE / 2, HOLDER);
        assertEq(protector.LP_TOKEN().balanceOf(HOLDER), HOLDER_DEPOSIT / 2, "LP left");
    }

    function test_ActionLock_PlatformBatchLocks() public {
        vm.warp(lockStart + LOCK);
        vm.prank(PLATFORM);
        protector.performMultipleActions(new ProtocolAction[](0), "");

        vm.expectRevert(bytes("E_26"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1000e6, NEWCOMER, "");
    }

    function test_ActionLock_EmergencyBatchLocks() public {
        vm.warp(lockStart + LOCK);
        ProtocolAction[] memory noActions = new ProtocolAction[](0);
        bytes memory signature = _signEmergency(noActions);
        uint256 nonceBefore = _getNonce();
        vm.prank(PILOT);
        protector.performMultipleActions(noActions, signature);
        assertEq(_getNonce(), nonceBefore + 1, "the emergency signature was not used");

        vm.expectRevert(bytes("E_26"));
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(POINTS_SCALE / 2, HOLDER);
    }

    function test_ActionLock_RevertedBatchDoesNotLock() public {
        vm.warp(lockStart + LOCK);
        vm.expectRevert(bytes("E_40"));
        _runBatch(_single(_action(positionReaderIndex, UNPERMITTED_INDEX, "")));

        vm.prank(PILOT);
        protector.decreaseUserLiquidity(POINTS_SCALE / 2, HOLDER);
        assertEq(protector.LP_TOKEN().balanceOf(HOLDER), HOLDER_DEPOSIT / 2, "LP left");
    }

    function test_ActionLock_RoleAndStateAreCheckedBeforeTheLock() public {
        address[] memory users = new address[](1);
        users[0] = HOLDER;
        vm.startPrank(STRANGER);
        vm.expectRevert(bytes("E_03"));
        protector.increaseUserLiquidity(1000e6, NEWCOMER, "");
        vm.expectRevert(bytes("E_03"));
        protector.decreaseUserLiquidity(POINTS_SCALE, HOLDER);
        vm.expectRevert(bytes("E_03"));
        protector.chargeRegularHWMFees(users);
        vm.stopPrank();

        vm.prank(PILOT);
        extension.toggleActiveState("");
        vm.expectRevert(bytes("E_01"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1000e6, NEWCOMER, "");
        vm.expectRevert(bytes("E_01"));
        vm.prank(HOLDER);
        protector.requestUserLiquidityDecrease(POINTS_SCALE);
    }

    function test_ActionLock_PauseAndRoleReplacementAreNotLocked() public {
        vm.prank(PILOT);
        extension.toggleActiveState("");
        bytes memory activation = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY, protector, keccak256(abi.encode(ProtectorExtension.toggleActiveState.selector))
        );
        vm.prank(PILOT);
        extension.toggleActiveState(activation);
        vm.prank(PILOT);
        extension.setReplacementHash(keccak256(abi.encode(RESERVE, bytes32(0))));
        vm.prank(PLATFORM);
        extension.replaceCounterpart(RESERVE, bytes32(0));

        assertGe(protector.state(), ACTIVE_FLAG, "active");
        assertEq(protector.pilot(), RESERVE, "pilot");
        vm.expectRevert(bytes("E_26"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1000e6, NEWCOMER, "");
    }

    /// @dev master 705b0111: the lock cannot be turned off, a zero length is refused at deployment.
    function test_Constructor_RevertsWithAZeroActionLock() public {
        Config memory config = _getPlainConfig();
        config.action_lock_seconds = 0;

        try new ProtectorV2(config) {
            fail();
        } catch (bytes memory reason) {
            assertEq(reason.length, 0, "a bare require, not an E_NN code");
        }
        config.action_lock_seconds = 1;
        new ProtectorV2(config);
    }

    function test_ActionLock_OneSecondLockOpensEntryAndExitInTheNextSecond() public {
        ProtectorV2 plainProtector = _deployPlainProtector(PILOT, PLATFORM, false);
        _enter(plainProtector, HOLDER, 1000e6);
        vm.prank(PILOT);
        plainProtector.performMultipleActions(new ProtocolAction[](0), "");

        vm.expectRevert(bytes("E_26"));
        vm.prank(PILOT);
        plainProtector.decreaseUserLiquidity(POINTS_SCALE, HOLDER);

        vm.warp(block.timestamp + 1);
        _enter(plainProtector, NEWCOMER, 1000e6);
        vm.prank(PILOT);
        plainProtector.decreaseUserLiquidity(POINTS_SCALE, HOLDER);

        assertEq(plainProtector.LP_TOKEN().balanceOf(NEWCOMER), 1000e6, "LP of the newcomer");
        assertEq(plainProtector.LP_TOKEN().balanceOf(HOLDER), 0, "LP of the holder");
    }

    /// @dev ROLES-V22-1, Info, accepted (accepted-findings "Entry, exit and HWM charges are locked after every action
    ///      batch": "the value is not bounded on-chain, so it is reviewed at deployment"). The lock end is stored in
    ///      40 bits: up to type(uint40).max - now the batch locks, one second more wraps the end to the past, and
    ///      with such a length there is in fact no lock at all.
    function test_ActionLock_LengthPastTheUint40EndWrapsAndDoesNotLock() public {
        Config memory config = _getPlainConfig();
        config.action_lock_seconds = uint40(type(uint40).max - block.timestamp);
        ProtectorV2 longestLock = new ProtectorV2(config);
        config.action_lock_seconds += 1;
        ProtectorV2 wrappedLock = new ProtectorV2(config);
        ProtectorV2[2] memory protectors = [longestLock, wrappedLock];
        for (uint256 i = 0; i < 2; i++) {
            vm.prank(PILOT);
            ProtectorExtension(payable(address(protectors[i]))).toggleActiveState("");
            _enter(protectors[i], HOLDER, 1000e6);
            vm.prank(PILOT);
            protectors[i].performMultipleActions(new ProtocolAction[](0), "");
        }

        vm.expectRevert(bytes("E_26"));
        vm.prank(PILOT);
        longestLock.decreaseUserLiquidity(POINTS_SCALE, HOLDER);
        vm.prank(PILOT);
        wrappedLock.decreaseUserLiquidity(POINTS_SCALE, HOLDER);

        assertEq(wrappedLock.LP_TOKEN().balanceOf(HOLDER), 0, "the holder left right after the batch");
    }

    function test_LiftActionLock_PlatformLiftsTheLockOfAPilotBatch() public {
        address[] memory users = new address[](1);
        users[0] = HOLDER;

        vm.prank(PLATFORM);
        extension.liftActionLock();

        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1000e6, NEWCOMER, "");
        vm.prank(PLATFORM);
        protector.chargeRegularHWMFees(users);
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(POINTS_SCALE / 2, HOLDER);
        assertEq(block.timestamp, lockStart, "all within the lock time");
        assertEq(protector.LP_TOKEN().balanceOf(NEWCOMER), 1000e6, "LP of the newcomer");
        assertEq(protector.LP_TOKEN().balanceOf(HOLDER), HOLDER_DEPOSIT / 2, "LP of the holder");
    }

    function test_LiftActionLock_RevertsForAnyoneButThePlatformAfterAPilotBatch() public {
        vm.expectRevert(bytes("E_72"));
        vm.prank(PILOT);
        extension.liftActionLock();
        vm.expectRevert(bytes("E_72"));
        vm.prank(HOLDER);
        extension.liftActionLock();
        vm.expectRevert(bytes("E_72"));
        vm.prank(STRANGER);
        extension.liftActionLock();

        vm.expectRevert(bytes("E_26"));
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(POINTS_SCALE / 2, HOLDER);
    }

    function test_LiftActionLock_OnlyThePilotLiftsTheLockOfAPlatformBatch() public {
        vm.prank(PLATFORM);
        protector.performMultipleActions(new ProtocolAction[](0), "");
        vm.expectRevert(bytes("E_72"));
        vm.prank(PLATFORM);
        extension.liftActionLock();

        vm.prank(PILOT);
        extension.liftActionLock();

        vm.prank(PLATFORM);
        protector.decreaseUserLiquidity(POINTS_SCALE / 2, HOLDER);
        assertEq(protector.LP_TOKEN().balanceOf(HOLDER), HOLDER_DEPOSIT / 2, "LP left");
    }

    function test_LiftActionLock_OnlyThePlatformLiftsTheLockOfAnEmergencyBatchOfThePilot() public {
        ProtocolAction[] memory noActions = new ProtocolAction[](0);
        bytes memory signature = _signEmergency(noActions);
        vm.prank(PILOT);
        protector.performMultipleActions(noActions, signature);

        vm.expectRevert(bytes("E_72"));
        vm.prank(PILOT);
        extension.liftActionLock();
        vm.prank(PLATFORM);
        extension.liftActionLock();

        vm.prank(PILOT);
        protector.decreaseUserLiquidity(POINTS_SCALE / 2, HOLDER);
        assertEq(protector.LP_TOKEN().balanceOf(HOLDER), HOLDER_DEPOSIT / 2, "LP left");
    }

    function test_LiftActionLock_OnlyThePilotLiftsTheLockOfAnEmergencyBatchOfThePlatform() public {
        ProtocolAction[] memory noActions = new ProtocolAction[](0);
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PILOT_PRIVATE_KEY, protector, keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, noActions))
        );
        uint256 nonceBefore = _getNonce();
        vm.prank(PLATFORM);
        protector.performMultipleActions(noActions, signature);
        assertEq(_getNonce(), nonceBefore + 1, "the emergency signature was not used");

        vm.expectRevert(bytes("E_72"));
        vm.prank(PLATFORM);
        extension.liftActionLock();
        vm.prank(PILOT);
        extension.liftActionLock();

        vm.prank(PLATFORM);
        protector.decreaseUserLiquidity(POINTS_SCALE / 2, HOLDER);
        assertEq(protector.LP_TOKEN().balanceOf(HOLDER), HOLDER_DEPOSIT / 2, "LP left");
    }

    /// accepted-findings "Entry, exit and HWM charges are locked after every action batch": the right to lift
    /// follows only the last batch.
    function test_LiftActionLock_RightFollowsOnlyTheLastBatch() public {
        vm.warp(lockStart + LOCK - 1);
        vm.prank(PLATFORM);
        protector.performMultipleActions(new ProtocolAction[](0), "");
        vm.expectRevert(bytes("E_72"));
        vm.prank(PLATFORM);
        extension.liftActionLock();

        vm.prank(PILOT);
        extension.liftActionLock();

        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1000e6, NEWCOMER, "");
        assertEq(protector.LP_TOKEN().balanceOf(NEWCOMER), 1000e6, "LP of the newcomer");
    }

    function test_LiftActionLock_NextBatchLocksAgain() public {
        vm.prank(PLATFORM);
        extension.liftActionLock();

        _runBatch(new ProtocolAction[](0));

        vm.expectRevert(bytes("E_26"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1000e6, NEWCOMER, "");
    }

    function test_LiftActionLock_BatchOfAReplacedPilotIsStillLiftedByThePlatform() public {
        vm.prank(PILOT);
        extension.setReplacementHash(keccak256(abi.encode(RESERVE, bytes32(0))));
        vm.prank(PLATFORM);
        extension.replaceCounterpart(RESERVE, bytes32(0));

        vm.expectRevert(bytes("E_72"));
        vm.prank(RESERVE);
        extension.liftActionLock();
        vm.prank(PLATFORM);
        extension.liftActionLock();

        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1000e6, NEWCOMER, "");
        assertEq(protector.LP_TOKEN().balanceOf(NEWCOMER), 1000e6, "LP of the newcomer");
    }

    /// BREAKING_CHANGES 2026-10-29: before any batch the stored sender is not the pilot, so only the pilot may lift.
    function test_LiftActionLock_BeforeAnyBatchOnlyThePilotMayLift() public {
        ProtectorExtension plainExtension =
            ProtectorExtension(payable(address(_deployPlainProtector(PILOT, PLATFORM, false))));

        vm.expectRevert(bytes("E_72"));
        vm.prank(PLATFORM);
        plainExtension.liftActionLock();
        vm.prank(PILOT);
        plainExtension.liftActionLock();
    }

    /// REENT-1 / H6, closed by 3752728f: the lock that every batch starts (the window of decision 95) turns the exit a
    /// holder contract asks for from inside the pilot's batch into a mere request.
    function test_RequestUserLiquidityDecrease_CannotBeReenteredFromInsideABatch() public {
        vm.warp(lockStart + LOCK);
        weth.burn(address(protector), PROTECTOR_WETH);
        MockReentrantHolder holderContract = new MockReentrantHolder(address(protector));
        holderContract.setReentrantCall(abi.encodeCall(ProtectorV2.requestUserLiquidityDecrease, (POINTS_SCALE)));
        _enter(protector, address(holderContract), 1000e6);
        ProtocolAction memory action =
            _approving(_positionMove(usdc, 100_000e6, 0, 0, 100_000e6), IERC20Extended(address(holderContract)), 1);

        _runBatch(_single(action));

        assertTrue(holderContract.reentered(), "the batch never called the holder");
        assertEq(protector.LP_TOKEN().balanceOf(address(holderContract)), 1000e6, "the holder exited inside the batch");
        assertEq(usdc.balanceOf(address(holderContract)), 0, "paid inside the batch");
    }
}
