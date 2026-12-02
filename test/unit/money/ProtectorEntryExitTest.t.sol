// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {stdError} from "forge-std/StdError.sol";
import {
    ProtectorV2,
    ProtectorExtension,
    Config,
    ProtocolAction,
    ActionType,
    DecreaseRequested,
    DecreaseCompleted,
    HighWaterMarkUpdated
} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {MainTokenKind, ProtectorParams} from "../../helpers/MockProtectorTestBase.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";
import {MockDex} from "../../invariant/utils/MockDex.sol";
import {MockFlashLender} from "../../invariant/utils/MockFlashLender.sol";
import {MockProtocolReader} from "../../invariant/utils/MockProtocolReader.sol";
import {MockBalanceReader} from "./utils/MockBalanceReader.sol";
import {MockReentrantHolder} from "./utils/MockReentrantHolder.sol";
import {MoneyUnitTestBase} from "./MoneyUnitTestBase.sol";

contract ProtectorEntryExitTest is MoneyUnitTestBase {
    ProtectorParams internal params =
        ProtectorParams(MainTokenKind.USDC, 100, 50, 2000, 5000, 30 days, type(uint128).max);

    function setUp() public {
        _deploy(params);
    }

    function test_IncreaseUserLiquidity_FirstEntryPaysParAndSplitsEntryFee() public {
        mainToken.mint(USER, 1000e6);
        vm.prank(USER);
        mainToken.approve(address(protector), 1000e6);

        vm.expectEmit(address(protector));
        emit HighWaterMarkUpdated(USER, 0, 990e6);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1000e6, USER, "");

        assertEq(mainToken.balanceOf(USER), 0);
        assertEq(mainToken.balanceOf(address(protector)), 1000e6);
        assertEq(lpToken.balanceOf(USER), 990e6);
        assertEq(lpToken.balanceOf(PILOT), 5e6);
        assertEq(lpToken.balanceOf(PLATFORM), 5e6);
        assertEq(lpToken.totalSupply(), 1000e6);
        (uint256 highWaterMark, uint40 lastRegularUpdate) = protector.hwm_registry(USER);
        assertEq(highWaterMark, 990e6);
        assertEq(lastRegularUpdate, vm.getBlockTimestamp());
    }

    function test_IncreaseUserLiquidity_ChargesCeilOfLpAmountAtDiscountFactor() public {
        _enter(USER, 1000e6, 1000e6);
        mainToken.mint(address(protector), 100e6);
        mainToken.mint(OTHER_USER, 2e6);

        vm.prank(OTHER_USER);
        mainToken.approve(address(protector), 1_100_001);
        vm.expectRevert(
            abi.encodeWithSelector(
                IERC20Errors.ERC20InsufficientAllowance.selector, address(protector), 1_100_001, 1_100_002
            )
        );
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1_000_001, OTHER_USER, "");

        vm.prank(OTHER_USER);
        mainToken.approve(address(protector), 2e6);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1_000_001, OTHER_USER, "");

        assertEq(mainToken.balanceOf(OTHER_USER), 2e6 - 1_100_002);
        assertEq(mainToken.allowance(OTHER_USER, address(protector)), 2e6 - 1_100_002);
        assertEq(lpToken.balanceOf(OTHER_USER), 990_001);
        assertEq(lpToken.balanceOf(PILOT), 5e6 + 5000);
        assertEq(lpToken.balanceOf(PLATFORM), 5e6 + 5000);
        (uint256 highWaterMark,) = protector.hwm_registry(OTHER_USER);
        assertEq(highWaterMark, 1_089_001);
    }

    function test_IncreaseUserLiquidity_TopUpAddsItsValueToHwmAndKeepsCooldown() public {
        _enter(USER, 1000e6, 1000e6);
        uint256 firstEntryTime = vm.getBlockTimestamp();
        vm.warp(vm.getBlockTimestamp() + 10 days);
        mainToken.mint(address(protector), 100e6);

        _enter(USER, 100e6, 110e6);

        assertEq(mainToken.balanceOf(USER), 0);
        assertEq(lpToken.balanceOf(USER), 990e6 + 99e6);
        (uint256 highWaterMark, uint40 lastRegularUpdate) = protector.hwm_registry(USER);
        assertEq(highWaterMark, 990e6 + 108_900_000);
        assertEq(lastRegularUpdate, firstEntryTime);
    }

    function test_IncreaseUserLiquidity_EntryIntoEmptyPositionRestartsCooldown() public {
        _enter(USER, 1000e6, 1000e6);
        vm.warp(vm.getBlockTimestamp() + 40 days);
        vm.prank(PLATFORM);
        protector.decreaseUserLiquidity(POINTS_SCALE, USER);

        _enter(USER, 100e6, 100e6);

        (uint256 highWaterMark, uint40 lastRegularUpdate) = protector.hwm_registry(USER);
        assertEq(highWaterMark, 99e6);
        assertEq(lastRegularUpdate, vm.getBlockTimestamp());
        address[] memory users = new address[](1);
        users[0] = USER;
        vm.expectRevert(bytes("E_70"));
        vm.prank(PLATFORM);
        protector.chargeRegularHWMFees(users);
    }

    function test_IncreaseUserLiquidity_TopUpOfFeeOnlyHolderKeepsCooldown() public {
        _enter(USER, 1000e6, 1000e6);
        vm.warp(vm.getBlockTimestamp() + 10 days);

        _enter(PLATFORM, 100e6, 100e6);

        (uint256 highWaterMark, uint40 lastRegularUpdate) = protector.hwm_registry(PLATFORM);
        assertEq(lpToken.balanceOf(PLATFORM), 5e6 + 100e6);
        assertEq(highWaterMark, 100e6);
        assertEq(lastRegularUpdate, 0);
    }

    function test_IncreaseUserLiquidity_PlatformPaysNoEntryFee() public {
        _enter(PLATFORM, 1000e6, 1000e6);

        assertEq(mainToken.balanceOf(address(protector)), 1000e6);
        assertEq(lpToken.balanceOf(PLATFORM), 1000e6);
        assertEq(lpToken.balanceOf(PILOT), 0);
        (uint256 highWaterMark,) = protector.hwm_registry(PLATFORM);
        assertEq(highWaterMark, 1000e6);
    }

    function test_IncreaseUserLiquidity_PilotPaysEntryFeeAndReceivesItsShare() public {
        _enter(PILOT, 1000e6, 1000e6);

        assertEq(lpToken.balanceOf(PILOT), 990e6 + 5e6);
        assertEq(lpToken.balanceOf(PLATFORM), 5e6);
        (uint256 highWaterMark,) = protector.hwm_registry(PILOT);
        assertEq(highWaterMark, 990e6);
    }

    function test_IncreaseUserLiquidity_WhitelistAdmitsOnlyWhitelistedUsers() public {
        Config memory config = _buildConfig(params, new IProtocolReaderV2[](0), new bytes32[](0));
        config.whitelist_enabled = true;
        _deployConfig(config);
        mainToken.mint(USER, 1000e6);
        vm.prank(USER);
        mainToken.approve(address(protector), 1000e6);

        vm.expectRevert(bytes("E_21"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1000e6, USER, "");

        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PILOT_PRIVATE_KEY, protector, keccak256(abi.encode(ProtectorExtension.toggleWhitelisted.selector, USER))
        );
        vm.prank(PLATFORM);
        ProtectorExtension(payable(address(protector))).toggleWhitelisted(USER, signature);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1000e6, USER, "");

        assertEq(lpToken.balanceOf(USER), 990e6);
    }

    function test_IncreaseUserLiquidity_FundedEmptyProtectorNeedsConfirmerSignature() public {
        mainToken.mint(address(protector), 100e6);
        mainToken.mint(USER, 1000e6);
        vm.prank(USER);
        mainToken.approve(address(protector), 1000e6);
        bytes32 callHash =
            keccak256(abi.encode(ProtectorV2.increaseUserLiquidity.selector, 1000e6, USER));

        vm.expectRevert(bytes("E_23"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1000e6, USER, "");

        bytes memory callerSignature =
            ConfirmationSignatures.signConfirmationWithNonce(PLATFORM_PRIVATE_KEY, protector, callHash);
        vm.expectRevert(bytes("E_23"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1000e6, USER, callerSignature);

        bytes memory confirmerSignature =
            ConfirmationSignatures.signConfirmationWithNonce(PILOT_PRIVATE_KEY, protector, callHash);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1000e6, USER, confirmerSignature);

        assertEq(mainToken.balanceOf(USER), 0);
        assertEq(lpToken.balanceOf(USER), 990e6);
        (uint256 highWaterMark,) = protector.hwm_registry(USER);
        assertEq(highWaterMark, 1089e6);
    }

    function test_IncreaseUserLiquidity_RejectsZeroLpAmount() public {
        vm.expectRevert(bytes("E_25"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(0, USER, "");
    }

    function test_IncreaseUserLiquidity_RejectsEntryAtZeroDiscountFactor() public {
        MockBalanceReader reader = new MockBalanceReader();
        _deployWithReader(params, reader);
        _enter(USER, 1000e6, 1000e6);
        reader.addBalance(IERC20Extended(address(mainToken)), 1000e6, true);
        mainToken.mint(OTHER_USER, 1000e6);
        vm.prank(OTHER_USER);
        mainToken.approve(address(protector), 1000e6);

        vm.expectRevert(bytes("E_25"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1000e6, OTHER_USER, "");
    }

    function test_IncreaseUserLiquidity_EnforcesMaxTvlIncludingTheEntry() public {
        params.max_mt_total_tvl = 1000e6;
        _deploy(params);
        _enter(USER, 600e6, 600e6);
        mainToken.mint(OTHER_USER, 400e6 + 1);
        vm.prank(OTHER_USER);
        mainToken.approve(address(protector), 400e6 + 1);

        vm.expectRevert(bytes("E_22"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(400e6 + 1, OTHER_USER, "");

        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(400e6, OTHER_USER, "");
        assertEq(protector.getMainTokenTotalBalance(), 1000e6);
    }

    function test_IncreaseUserLiquidity_RejectsEntryThatLeavesUserNoLp() public {
        params.entry_fee = 10000;
        _deploy(params);
        mainToken.mint(USER, 1000e6);
        vm.prank(USER);
        mainToken.approve(address(protector), 1000e6);

        vm.expectRevert(bytes("E_24"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1000e6, USER, "");
    }

    function test_IncreaseUserLiquidity_RejectsCallerOtherThanPilotOrPlatform() public {
        mainToken.mint(USER, 1000e6);
        vm.prank(USER);
        mainToken.approve(address(protector), 1000e6);

        vm.expectRevert(bytes("E_03"));
        vm.prank(USER);
        protector.increaseUserLiquidity(1000e6, USER, "");
    }

    function test_IncreaseUserLiquidity_RejectsWhilePaused() public {
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");

        vm.expectRevert(bytes("E_01"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1000e6, USER, "");
    }

    function test_RequestUserLiquidityDecrease_ExitsAtOnceWhenAllValueIsInMainToken() public {
        _enter(USER, 1000e6, 1000e6);

        vm.expectEmit(address(protector));
        emit DecreaseCompleted(USER, POINTS_SCALE);
        vm.prank(USER);
        protector.requestUserLiquidityDecrease(POINTS_SCALE);

        assertEq(mainToken.balanceOf(USER), 985_050_000);
        assertEq(lpToken.balanceOf(USER), 0);
        assertEq(lpToken.balanceOf(PLATFORM), 5e6 + 4_950_000);
        assertEq(lpToken.totalSupply(), 14_950_000);
        assertEq(mainToken.balanceOf(address(protector)), 14_950_000);
        (uint256 highWaterMark,) = protector.hwm_registry(USER);
        assertEq(highWaterMark, 0);
    }

    function test_RequestUserLiquidityDecrease_PartialShareIsOnlyRequested() public {
        _enter(USER, 1000e6, 1000e6);

        vm.expectEmit(address(protector));
        emit DecreaseRequested(USER, 0.5e18);
        vm.prank(USER);
        protector.requestUserLiquidityDecrease(0.5e18);

        assertEq(lpToken.balanceOf(USER), 990e6);
        assertEq(mainToken.balanceOf(USER), 0);
    }

    function test_RequestUserLiquidityDecrease_ExitsAtOnceWithinExitFee() public {
        _enter(USER, 1000e6, 1000e6);
        wethFeed.setAnswer(2500e8);
        mainToken.burn(address(protector), 5e6);
        weth.mint(address(protector), 0.0024 ether);

        vm.expectEmit(address(protector));
        emit DecreaseRequested(USER, POINTS_SCALE);
        vm.prank(USER);
        protector.requestUserLiquidityDecrease(POINTS_SCALE);

        assertEq(lpToken.balanceOf(USER), 990e6);
        assertEq(mainToken.balanceOf(USER), 0);

        weth.burn(address(protector), 0.0004 ether);
        assertEq(protector.getMainTokenTotalBalance(), 1000e6);

        vm.expectEmit(address(protector));
        emit DecreaseCompleted(USER, POINTS_SCALE);
        vm.prank(USER);
        protector.requestUserLiquidityDecrease(POINTS_SCALE);

        assertEq(lpToken.balanceOf(USER), 0);
        assertEq(mainToken.balanceOf(USER), 985_050_000);
    }

    function test_RequestUserLiquidityDecrease_RejectsShareOutsideRange() public {
        _enter(USER, 1000e6, 1000e6);

        vm.expectRevert(bytes("E_31"));
        vm.prank(USER);
        protector.requestUserLiquidityDecrease(0);

        vm.expectRevert(bytes("E_31"));
        vm.prank(USER);
        protector.requestUserLiquidityDecrease(POINTS_SCALE + 1);
    }

    function test_RequestUserLiquidityDecrease_RejectsCallerWithoutLp() public {
        _enter(USER, 1000e6, 1000e6);

        vm.expectRevert(bytes("E_30"));
        vm.prank(OTHER_USER);
        protector.requestUserLiquidityDecrease(POINTS_SCALE);
    }

    function test_RequestUserLiquidityDecrease_RejectsWhilePaused() public {
        _enter(USER, 1000e6, 1000e6);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");

        vm.expectRevert(bytes("E_01"));
        vm.prank(USER);
        protector.requestUserLiquidityDecrease(POINTS_SCALE);
    }

    function test_DecreaseUserLiquidity_PartialExitChargesHwmFeeThenPaysNetOfExitFee() public {
        _enter(USER, 1000e6, 1000e6);
        mainToken.mint(address(protector), 100e6);

        vm.prank(PILOT);
        protector.decreaseUserLiquidity(0.5e18, USER);

        assertEq(mainToken.balanceOf(USER), 531_927_000);
        assertEq(lpToken.balanceOf(USER), 486e6);
        assertEq(lpToken.balanceOf(PILOT), 5e6 + 9e6);
        assertEq(lpToken.balanceOf(PLATFORM), 5e6 + 9e6 + 2_430_000);
        assertEq(lpToken.totalSupply(), 516_430_000);
        assertEq(protector.getDiscountFactor(), 1.1e27);
        (uint256 highWaterMark,) = protector.hwm_registry(USER);
        assertEq(highWaterMark, 544_500_000);
    }

    function test_DecreaseUserLiquidity_PlatformPaysNoExitFee() public {
        _enter(PLATFORM, 1000e6, 1000e6);

        vm.prank(PILOT);
        protector.decreaseUserLiquidity(POINTS_SCALE, PLATFORM);

        assertEq(mainToken.balanceOf(PLATFORM), 1000e6);
        assertEq(lpToken.totalSupply(), 0);
        assertEq(mainToken.balanceOf(address(protector)), 0);
    }

    function test_DecreaseUserLiquidity_PilotPaysExitFeeButNoHwmFee() public {
        _enter(PILOT, 1000e6, 1000e6);
        mainToken.mint(address(protector), 100e6);

        vm.prank(PLATFORM);
        protector.decreaseUserLiquidity(POINTS_SCALE, PILOT);

        assertEq(mainToken.balanceOf(PILOT), 1_089_027_500);
        assertEq(lpToken.balanceOf(PILOT), 0);
        assertEq(lpToken.balanceOf(PLATFORM), 5e6 + 4_975_000);
        (uint256 highWaterMark,) = protector.hwm_registry(PILOT);
        assertEq(highWaterMark, 0);
    }

    function test_DecreaseUserLiquidity_RejectsZeroShare() public {
        _enter(USER, 1000e6, 1000e6);

        vm.expectRevert(bytes("E_31"));
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(0, USER);
    }

    /// Unlike requestUserLiquidityDecrease (E_31), the share is not range-checked: the LP burn refuses it.
    function test_DecreaseUserLiquidity_RejectsShareAboveWholeBalance() public {
        _enter(USER, 1000e6, 1000e6);
        _enter(OTHER_USER, 10_000e6, 10_000e6);

        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, USER, 990e6, 1980e6));
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(2 * POINTS_SCALE, USER);

        vm.expectRevert(stdError.arithmeticError);
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(type(uint256).max, USER);

        assertEq(lpToken.balanceOf(USER), 990e6);
        assertEq(mainToken.balanceOf(USER), 0);
    }

    function test_DecreaseUserLiquidity_RejectsUserWithoutLp() public {
        _enter(USER, 1000e6, 1000e6);

        vm.expectRevert(bytes("E_30"));
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(POINTS_SCALE, OTHER_USER);
    }

    function test_DecreaseUserLiquidity_RejectsExitLargerThanMainTokenOnHand() public {
        MockBalanceReader reader = new MockBalanceReader();
        _deployWithReader(params, reader);
        _enter(USER, 1000e6, 1000e6);
        reader.addBalance(IERC20Extended(address(mainToken)), 900e6, false);
        mainToken.burn(address(protector), 900e6);

        vm.expectRevert(bytes("E_32"));
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(POINTS_SCALE, USER);

        vm.prank(PILOT);
        protector.decreaseUserLiquidity(0.1e18, USER);
        assertEq(mainToken.balanceOf(USER), 98_505_000);
    }

    function test_DecreaseUserLiquidity_NonPositiveNavBurnsLpAndPaysNothing() public {
        MockBalanceReader reader = new MockBalanceReader();
        _deployWithReader(params, reader);
        _enter(USER, 1000e6, 1000e6);
        reader.addBalance(IERC20Extended(address(mainToken)), 1000e6, true);

        vm.prank(PILOT);
        protector.decreaseUserLiquidity(POINTS_SCALE, USER);

        assertEq(mainToken.balanceOf(USER), 0);
        assertEq(lpToken.balanceOf(USER), 0);
        assertEq(mainToken.balanceOf(address(protector)), 1000e6);
    }

    function test_DecreaseUserLiquidity_RejectsCallerOtherThanPilotOrPlatform() public {
        _enter(USER, 1000e6, 1000e6);

        vm.expectRevert(bytes("E_03"));
        vm.prank(USER);
        protector.decreaseUserLiquidity(POINTS_SCALE, USER);
    }

    function test_DecreaseUserLiquidity_RejectsWhilePaused() public {
        _enter(USER, 1000e6, 1000e6);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");

        vm.expectRevert(bytes("E_01"));
        vm.prank(PLATFORM);
        protector.decreaseUserLiquidity(POINTS_SCALE, USER);
    }

    function test_IncreaseUserLiquidity_RejectsReentryFromInsideBatch() public {
        MockReentrantHolder holder = _deployWithReentrantHolder();
        bytes memory reentrantEntry = abi.encodeCall(ProtectorV2.increaseUserLiquidity, (1e6, address(holder), ""));
        holder.setReentrantCall(reentrantEntry);

        _runBatch(_reentrantAction(holder));

        assertFalse(holder.reentrantCallSucceeded());
        assertEq(
            holder.reentrantCallResult(),
            abi.encodeWithSelector(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector)
        );
    }

    function test_DecreaseUserLiquidity_RejectsReentryFromInsideBatch() public {
        MockReentrantHolder holder = _deployWithReentrantHolder();
        holder.setReentrantCall(abi.encodeCall(ProtectorV2.decreaseUserLiquidity, (POINTS_SCALE, USER)));

        _runBatch(_reentrantAction(holder));

        assertFalse(holder.reentrantCallSucceeded());
        assertEq(
            holder.reentrantCallResult(),
            abi.encodeWithSelector(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector)
        );
        assertEq(lpToken.balanceOf(USER), 990e6);
    }

    function _deployWithReentrantHolder() internal returns (MockReentrantHolder holder) {
        MockToken[] memory dexTokens = new MockToken[](1);
        dexTokens[0] = mainToken;
        MockPriceFeed[] memory dexFeeds = new MockPriceFeed[](1);
        dexFeeds[0] = mainTokenFeed;
        MockDex dex = new MockDex(dexTokens, dexFeeds, makeAddr("lossReceiver"));
        _deployWithReader(params, new MockProtocolReader(dex, new MockFlashLender()));
        _enter(USER, 1000e6, 1000e6);
        holder = new MockReentrantHolder(address(protector));
    }

    function _reentrantAction(MockReentrantHolder holder) internal view returns (ProtocolAction memory action) {
        action = _readerSlotAction(0, 0, "");
        action.contract_index = 0;
        action.approved_tokens = new IERC20Extended[](1);
        action.approved_tokens[0] = IERC20Extended(address(holder));
        action.approved_amounts = new uint256[](1);
        action.data =
            abi.encodeCall(MockDex.deposit, (address(mainToken), 0, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT));
    }
}
