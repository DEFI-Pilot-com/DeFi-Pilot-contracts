// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {
    ProtectorExtension,
    HWMFeeCharged,
    RegularHWMFeesDistributed,
    HighWaterMarkUpdated
} from "../../../src/ProtectorV2.sol";
import {MainTokenKind, ProtectorParams} from "../../helpers/MockProtectorTestBase.sol";
import {MoneyUnitTestBase} from "./MoneyUnitTestBase.sol";

contract ProtectorHwmTest is MoneyUnitTestBase {
    ProtectorParams internal params =
        ProtectorParams(MainTokenKind.USDC, 100, 50, 2000, 5000, 30 days, type(uint128).max);

    address[] internal users;

    function setUp() public {
        _deploy(params);
        users.push(USER);
    }

    function test_ChargeRegularHWMFees_ChargesFeeOnGrowthAboveHwm() public {
        _enter(USER, 1000e6, 1000e6);
        mainToken.mint(address(protector), 100e6);
        vm.warp(vm.getBlockTimestamp() + 30 days);

        vm.expectEmit(address(protector));
        emit HWMFeeCharged(USER, 18e6, 1089e6);
        vm.expectEmit(address(protector));
        emit HighWaterMarkUpdated(USER, 990e6, 1089e6);
        vm.expectEmit(address(protector));
        emit RegularHWMFeesDistributed(18e6);
        vm.prank(PILOT);
        protector.chargeRegularHWMFees(users);

        assertEq(lpToken.balanceOf(USER), 972e6);
        assertEq(lpToken.balanceOf(PILOT), 5e6 + 9e6);
        assertEq(lpToken.balanceOf(PLATFORM), 5e6 + 9e6);
        assertEq(lpToken.totalSupply(), 1000e6);
        assertEq(protector.getDiscountFactor(), 1.1e27);
        (uint256 highWaterMark, uint40 lastRegularUpdate) = protector.hwm_registry(USER);
        assertEq(highWaterMark, 1089e6);
        assertEq(lastRegularUpdate, vm.getBlockTimestamp());
    }

    function test_ChargeRegularHWMFees_RejectsUserInsideCooldown() public {
        _enter(USER, 1000e6, 1000e6);
        mainToken.mint(address(protector), 100e6);
        uint256 entryTime = vm.getBlockTimestamp();

        vm.warp(entryTime + 30 days - 1);
        vm.expectRevert(bytes("E_70"));
        vm.prank(PILOT);
        protector.chargeRegularHWMFees(users);

        vm.warp(entryTime + 30 days);
        vm.prank(PILOT);
        protector.chargeRegularHWMFees(users);
        assertEq(lpToken.balanceOf(USER), 972e6);

        vm.warp(entryTime + 60 days - 1);
        vm.expectRevert(bytes("E_70"));
        vm.prank(PILOT);
        protector.chargeRegularHWMFees(users);
    }

    function test_ChargeRegularHWMFees_OneUserInsideCooldownRevertsWholeBatch() public {
        _enter(USER, 1000e6, 1000e6);
        vm.warp(vm.getBlockTimestamp() + 10 days);
        _enter(OTHER_USER, 1000e6, 1000e6);
        mainToken.mint(address(protector), 200e6);
        vm.warp(vm.getBlockTimestamp() + 20 days);
        users.push(OTHER_USER);

        vm.expectRevert(bytes("E_70"));
        vm.prank(PILOT);
        protector.chargeRegularHWMFees(users);
        assertEq(lpToken.balanceOf(USER), 990e6);
    }

    function test_ChargeRegularHWMFees_ChargesOnlyNetGrowthOfAllEntries() public {
        params.entry_fee = 0;
        _deploy(params);
        uint256 firstEntryTime = vm.getBlockTimestamp();
        _enter(USER, 100e6, 100e6);
        mainToken.mint(address(protector), 50e6);
        vm.warp(firstEntryTime + 1 days);
        _enter(USER, 100e6, 150e6);
        mainToken.burn(address(protector), 60e6);
        vm.warp(firstEntryTime + 30 days);

        vm.prank(PILOT);
        protector.chargeRegularHWMFees(users);

        assertEq(lpToken.balanceOf(USER), 200e6);
        (uint256 highWaterMark,) = protector.hwm_registry(USER);
        assertEq(highWaterMark, 250e6);

        mainToken.mint(address(protector), 20e6);
        vm.warp(firstEntryTime + 60 days);
        vm.prank(PILOT);
        protector.chargeRegularHWMFees(users);

        assertEq(lpToken.balanceOf(USER), 200e6 - 1_538_461);
        assertEq(lpToken.balanceOf(PILOT), 769_230);
        assertEq(lpToken.balanceOf(PLATFORM), 769_231);
        (highWaterMark,) = protector.hwm_registry(USER);
        assertEq(highWaterMark, 260e6);
    }

    function test_ChargeRegularHWMFees_RoundsFeeDownInFavourOfUser() public {
        _enter(USER, 1000e6, 1000e6);
        mainToken.mint(address(protector), 101);
        vm.warp(vm.getBlockTimestamp() + 30 days);

        vm.prank(PLATFORM);
        protector.chargeRegularHWMFees(users);

        assertEq(lpToken.balanceOf(USER), 990e6 - 19);
        assertEq(lpToken.balanceOf(PILOT), 5e6 + 9);
        assertEq(lpToken.balanceOf(PLATFORM), 5e6 + 10);
        (uint256 highWaterMark,) = protector.hwm_registry(USER);
        assertEq(highWaterMark, 990_000_099);
    }

    function test_ChargeRegularHWMFees_NoFeeWithoutGrowthButCooldownRestarts() public {
        _enter(USER, 1000e6, 1000e6);
        mainToken.burn(address(protector), 100e6);
        vm.warp(vm.getBlockTimestamp() + 30 days);

        vm.expectEmit(address(protector));
        emit RegularHWMFeesDistributed(0);
        vm.prank(PILOT);
        protector.chargeRegularHWMFees(users);

        assertEq(lpToken.balanceOf(USER), 990e6);
        (uint256 highWaterMark, uint40 lastRegularUpdate) = protector.hwm_registry(USER);
        assertEq(highWaterMark, 990e6);
        assertEq(lastRegularUpdate, vm.getBlockTimestamp());
    }

    function test_ChargeRegularHWMFees_RolesPayNoFeeButTheirHwmRises() public {
        _enter(PILOT, 1000e6, 1000e6);
        mainToken.mint(address(protector), 100e6);
        vm.warp(vm.getBlockTimestamp() + 30 days);
        users[0] = PILOT;
        users.push(PLATFORM);

        vm.prank(PLATFORM);
        protector.chargeRegularHWMFees(users);

        assertEq(lpToken.balanceOf(PILOT), 995e6);
        assertEq(lpToken.balanceOf(PLATFORM), 5e6);
        (uint256 pilotHighWaterMark,) = protector.hwm_registry(PILOT);
        (uint256 platformHighWaterMark,) = protector.hwm_registry(PLATFORM);
        assertEq(pilotHighWaterMark, 1_094_500_000);
        assertEq(platformHighWaterMark, 5_500_000);
    }

    function test_ChargeRegularHWMFees_PilotProportionOfTenThousandSendsAllFeesToPilot() public {
        params.hwm_fee_proportion = 10000;
        _deploy(params);
        _enter(USER, 1000e6, 1000e6);
        mainToken.mint(address(protector), 100e6);
        vm.warp(vm.getBlockTimestamp() + 30 days);

        vm.prank(PILOT);
        protector.chargeRegularHWMFees(users);

        assertEq(lpToken.balanceOf(PILOT), 10e6 + 18e6);
        assertEq(lpToken.balanceOf(PLATFORM), 0);
    }

    function test_ChargeRegularHWMFees_ZeroPilotProportionSendsAllFeesToPlatform() public {
        params.hwm_fee_proportion = 0;
        _deploy(params);
        _enter(USER, 1000e6, 1000e6);
        mainToken.mint(address(protector), 100e6);
        vm.warp(vm.getBlockTimestamp() + 30 days);

        vm.prank(PILOT);
        protector.chargeRegularHWMFees(users);

        assertEq(lpToken.balanceOf(PILOT), 0);
        assertEq(lpToken.balanceOf(PLATFORM), 10e6 + 18e6);
    }

    function test_ChargeRegularHWMFees_RejectsCallerOtherThanPilotOrPlatform() public {
        _enter(USER, 1000e6, 1000e6);
        vm.warp(vm.getBlockTimestamp() + 30 days);

        vm.expectRevert(bytes("E_03"));
        vm.prank(USER);
        protector.chargeRegularHWMFees(users);
    }

    function test_ChargeRegularHWMFees_RejectsWhilePaused() public {
        _enter(USER, 1000e6, 1000e6);
        vm.warp(vm.getBlockTimestamp() + 30 days);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");

        vm.expectRevert(bytes("E_01"));
        vm.prank(PILOT);
        protector.chargeRegularHWMFees(users);
    }

    function test_DecreaseUserLiquidity_ChargesHwmFeeInsideCooldown() public {
        _enter(USER, 1000e6, 1000e6);
        mainToken.mint(address(protector), 100e6);

        vm.prank(PLATFORM);
        protector.decreaseUserLiquidity(POINTS_SCALE, USER);

        assertEq(lpToken.balanceOf(PILOT), 5e6 + 9e6);
        assertEq(lpToken.balanceOf(PLATFORM), 5e6 + 9e6 + 4_860_000);
        assertEq(mainToken.balanceOf(USER), 1_063_854_000);
    }

    function test_DecreaseUserLiquidity_PartialExitLeavesProportionalHwmForLaterGrowth() public {
        _enter(USER, 1000e6, 1000e6);
        mainToken.mint(address(protector), 100e6);
        vm.prank(PLATFORM);
        protector.decreaseUserLiquidity(0.5e18, USER);
        vm.warp(vm.getBlockTimestamp() + 30 days);

        vm.prank(PLATFORM);
        protector.chargeRegularHWMFees(users);
        assertEq(lpToken.balanceOf(USER), 486e6);

        mainToken.mint(address(protector), 51_643_000);
        vm.warp(vm.getBlockTimestamp() + 30 days);
        vm.prank(PLATFORM);
        protector.chargeRegularHWMFees(users);

        assertEq(lpToken.balanceOf(USER), 486e6 - 6_450_000);
        (uint256 highWaterMark,) = protector.hwm_registry(USER);
        assertEq(highWaterMark, 583_200_000);
    }
}
