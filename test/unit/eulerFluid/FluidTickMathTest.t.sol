// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {FluidTickMath} from "../../../src/protocolReaders/libraries/FluidTickMath.sol";

contract FluidTickMathHarness {
    function getRatioAtTick(int256 tick) external pure returns (uint256) {
        return FluidTickMath.getRatioAtTick(tick);
    }

    function getTickAtRatio(uint256 ratioX96) external pure returns (int256, uint256) {
        return FluidTickMath.getTickAtRatio(ratioX96);
    }
}

/// @notice FluidTickMath against the definition of Fluid's TickMath: ratioX96 = 1.0015^tick x 2^96 for ticks in
///         [-32767, 32767], and getTickAtRatio rounds the tick down. Expected ratios are floor(1.0015^tick x 2^96)
///         computed with 120-digit decimals; the library's fixed-point product may differ by 1e-15 of the value or
///         one unit. Mid points are 1.0015^(tick + 0.5) x 2^96.
contract FluidTickMathTest is Test {
    /// @dev Lowest tick of the library, -MAX_TICK: the library no longer exports MIN_TICK.
    int24 internal constant MIN_TICK = -FluidTickMath.MAX_TICK;

    FluidTickMathHarness internal math = new FluidTickMathHarness();

    function test_GetRatioAtTick_MatchesThePowerOf1_0015() external view {
        _assertRatio(-32767, 37075071);
        _assertRatio(-32766, 37130684);
        _assertRatio(-21846, 476591828299451);
        _assertRatio(-10923, 6144875493081961946225);
        _assertRatio(-5000, 44066792013099769541451890);
        _assertRatio(-1, 79109498266864041531247079716);
        _assertRatio(0, 79228162514264337593543950336);
        _assertRatio(1, 79347004758035734099934266261);
        _assertRatio(2, 79466025265172787701084167660);
        _assertRatio(5000, 142445171264581316651711997085259);
        _assertRatio(10922, 1019988149827500015725977456980119102);
        _assertRatio(21845, 13151086134802354881603145641432785257450279);
        _assertRatio(32766, 169054295820796777464023780275713939224088954838218);
        _assertRatio(32767, 169307877264527972630219815946127510132925088270476);
    }

    function test_GetRatioAtTick_BoundsAreTheLibraryConstants() external view {
        assertEq(math.getRatioAtTick(FluidTickMath.MAX_TICK), FluidTickMath.MAX_RATIOX96);
        assertEq(math.getRatioAtTick(0), FluidTickMath.ZERO_TICK_SCALED_RATIO);
        assertLe(math.getRatioAtTick(MIN_TICK), FluidTickMath.MIN_RATIOX96);
    }

    function test_GetRatioAtTick_OutOfRangeReverts() external {
        vm.expectRevert();
        math.getRatioAtTick(32768);
        vm.expectRevert();
        math.getRatioAtTick(-32768);
    }

    function test_GetTickAtRatio_RoundsDownBetweenTicks() external view {
        _assertTick(37102867, -32767);
        _assertTick(476949138229661, -21846);
        _assertTick(6149482422750511764071, -10923);
        _assertTick(79168808157689333993211664473, -1);
        _assertTick(79287561369925867994201481970, 0);
        _assertTick(79406492711980756796192784193, 1);
        _assertTick(1020752854283155757020661210289904910, 10922);
        _assertTick(13160945753431940515151473784062754270439113, 21845);
        _assertTick(169181039031768169888621229184263234524023373933615, 32766);
    }

    /// @dev Both directions truncate their fixed-point factors, so the ratio of a tick may read back one tick lower,
    ///      never higher.
    function test_GetTickAtRatio_OfATicksRatioIsThatTickOrOneBelow() external view {
        int24[7] memory ticks = [int24(-20000), -777, -1, 0, 1, 777, 20000];
        for (uint256 i; i < ticks.length; i++) {
            uint256 ratio = math.getRatioAtTick(ticks[i]);
            (int256 tick, uint256 perfectRatio) = math.getTickAtRatio(ratio);
            assertLe(tick, ticks[i], "not above the tick");
            assertGe(tick, int256(ticks[i]) - 1, "at most one tick below");
            assertLe(perfectRatio, ratio, "perfect ratio not above the input");
        }
    }

    function test_GetTickAtRatio_RangeBoundsAcceptedAndOutsideReverts() external {
        (int256 maxTick,) = math.getTickAtRatio(FluidTickMath.MAX_RATIOX96);
        assertEq(maxTick, FluidTickMath.MAX_TICK);
        (int256 minTick,) = math.getTickAtRatio(FluidTickMath.MIN_RATIOX96);
        assertEq(minTick, MIN_TICK);

        vm.expectRevert();
        math.getTickAtRatio(FluidTickMath.MAX_RATIOX96 + 1);
        vm.expectRevert();
        math.getTickAtRatio(FluidTickMath.MIN_RATIOX96 - 1);
    }

    function _assertRatio(int256 tick, uint256 expected) internal view {
        assertApproxEqAbs(math.getRatioAtTick(tick), expected, expected / 1e15 + 1, "ratio at tick");
    }

    /// @dev The perfect ratio is the tick's own ratio, so it lies within 0.15 % below the mid point.
    function _assertTick(uint256 ratio, int256 expectedTick) internal view {
        (int256 tick, uint256 perfectRatio) = math.getTickAtRatio(ratio);
        assertEq(tick, expectedTick, "tick rounded down");
        assertLe(perfectRatio, ratio, "perfect ratio not above the input");
        assertApproxEqRel(perfectRatio, math.getRatioAtTick(expectedTick), 1e9, "perfect ratio is the tick's ratio");
    }
}
