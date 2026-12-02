// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {CurveGaugeRewards} from "../../../src/protocolReaders/libraries/CurveGaugeRewards.sol";
import {
    MockChildGauge,
    MockChildGaugeFactory,
    MockMainnetGauge,
    MockCurveEmissionToken,
    MockCurveMinter,
    MockGaugeController
} from "./CurveProtocolMocks.sol";

/// @notice CurveGaugeRewards.claimable projects an account's unminted CRV. The sidechain projection integrates
///         inflation_rate(week) week by week. The Ethereum projection uses rate * relative weight up to the
///         controller's checkpoint limit, switching to the next epoch rate at future_epoch_time.
contract CurveGaugeRewardsTest is Test {
    uint256 internal constant WEEK = 7 days;
    uint256 internal constant YEAR = 365 days;
    uint256 internal constant RATE_REDUCTION_COEFFICIENT = 1189207115002721024;

    address internal ACCOUNT = makeAddr("locker");

    uint256 internal boundary;

    function setUp() public {
        vm.warp(1_760_000_000);
        boundary = (block.timestamp / WEEK + 1) * WEEK;
    }

    // ------------------------------------------------------------------
    //  Sidechain ChildGauge
    // ------------------------------------------------------------------

    /// @dev The numbers of ConvexRewardsLibraryTest.CrvMintedByGaugeFactoryCountedWeekByWeek: 3 days at 1e15 CRV/s,
    ///      then 4 days at 2e15, over a working supply of 4000, for a working balance of 1000.
    function test_Claimable_SidechainIntegratesInflationRateWeekByWeek() external {
        (MockChildGauge gauge, MockChildGaugeFactory factory) = _childGauge();
        vm.warp(boundary + 4 days);
        gauge.setPeriod(3, boundary - 3 days, 1e18);
        gauge.setWorkingSupply(4_000e18);
        gauge.setInflationRate((boundary - 3 days) / WEEK, 1e15);
        gauge.setInflationRate(boundary / WEEK, 2e15);
        gauge.setUser(ACCOUNT, 1_000e18, 1e18, 500e18);
        factory.setMinted(ACCOUNT, address(gauge), 500e18);

        assertEq(this.claimableOf(address(gauge), address(factory), address(0)), 237.6e18);
    }

    /// @dev Nothing to integrate when the gauge was checkpointed this second or nobody works in it: the stored
    ///      fraction plus the account's share of the stored integral, minus what was minted.
    function test_Claimable_SidechainWithoutElapsedTimeOrWorkingSupplyUsesStoredIntegral() external {
        (MockChildGauge gauge, MockChildGaugeFactory factory) = _childGauge();
        gauge.setPeriod(3, block.timestamp, 5e18);
        gauge.setWorkingSupply(1_000e18);
        gauge.setInflationRate(block.timestamp / WEEK, 1e15);
        gauge.setUser(ACCOUNT, 100e18, 2e18, 40e18);
        factory.setMinted(ACCOUNT, address(gauge), 10e18);

        // 40 stored + 100 * (5 - 2) - 10 minted
        assertEq(this.claimableOf(address(gauge), address(factory), address(0)), 330e18);

        vm.warp(block.timestamp + 1 days);
        gauge.setWorkingSupply(0);
        assertEq(this.claimableOf(address(gauge), address(factory), address(0)), 330e18);
    }

    // ------------------------------------------------------------------
    //  Gauges with int128 periods (LiquidityGauge V1-V5)
    // ------------------------------------------------------------------

    /// @dev A gauge whose period getters take int128: the uint256 call fails and the int128 ones are read.
    function test_Claimable_GaugeWithInt128PeriodReadThroughTheInt128Getters() external {
        MockMainnetGauge gauge = new MockMainnetGauge();
        MockCurveMinter minter = new MockCurveMinter(address(0));
        gauge.setPeriod(12, block.timestamp, 5e18);
        gauge.setWorkingSupply(1_000e18);
        gauge.setUser(ACCOUNT, 100e18, 2e18, 40e18);
        minter.setMinted(ACCOUNT, address(gauge), 10e18);
        _dropUint256PeriodGetter(gauge, 12);

        assertEq(this.claimableOf(address(gauge), address(minter), address(0)), 330e18);
    }

    function test_Claimable_Int128GaugeThatCanNotAnswerReverts() external {
        MockMainnetGauge gauge = new MockMainnetGauge();
        MockCurveMinter minter = new MockCurveMinter(address(0));

        // a period that does not fit int128
        uint256 hugePeriod = uint256(uint128(type(int128).max)) + 1;
        gauge.setPeriod(hugePeriod, block.timestamp, 0);
        _dropUint256PeriodGetter(gauge, hugePeriod);
        vm.expectRevert("SDAO: gauge period");
        this.claimableOf(address(gauge), address(minter), address(0));

        gauge.setPeriod(12, block.timestamp, 0);
        _dropUint256PeriodGetter(gauge, 12);
        vm.mockCallRevert(address(gauge), abi.encodeWithSignature("period_timestamp(int128)", int128(12)), "");
        vm.expectRevert("SDAO: gauge period");
        this.claimableOf(address(gauge), address(minter), address(0));

        vm.clearMockedCalls();
        _dropUint256PeriodGetter(gauge, 12);
        vm.mockCallRevert(address(gauge), abi.encodeWithSignature("integrate_inv_supply(int128)", int128(12)), "");
        vm.expectRevert("SDAO: gauge integral");
        this.claimableOf(address(gauge), address(minter), address(0));
    }

    // ------------------------------------------------------------------
    //  Ethereum LiquidityGauge
    // ------------------------------------------------------------------

    /// @dev Older gauge without inflation_params(): rate 1 CRV/s, epoch already passed, weight 40 % in the week
    ///      before the boundary and 60 % after it. 3 days * 0.4 + 2 days * 0.6, a tenth of it to the account.
    function test_Claimable_EthereumIntegratesRateTimesRelativeWeightPerWeek() external {
        (MockMainnetGauge gauge, MockCurveMinter minter, MockGaugeController controller, MockCurveEmissionToken crv) =
            _mainnetStand();
        vm.mockCallRevert(address(gauge), abi.encodeWithSignature("inflation_params()"), "");
        gauge.setInflation(1e18, boundary - 10 days);
        controller.setWeight(address(gauge), boundary - WEEK, 0.4e18);
        controller.setWeight(address(gauge), boundary, 0.6e18);

        uint256 claimable = this.claimableOf(address(gauge), address(minter), address(crv));

        assertEq(claimable, 20_736e18);
        assertEq(claimable, 100e18 * (1e18 * 0.4e18 * 3 days / 1_000e18 + 1e18 * 0.6e18 * 2 days / 1_000e18) / 1e18);
    }

    /// @dev Packed inflation_params(); the epoch ends one day after the boundary, so the second week runs one day
    ///      at the old rate and one at the new one. The new rate is the token's, cut by the yearly reduction once a
    ///      year has passed since the token's epoch start.
    function test_Claimable_EthereumSwitchesToTheNextEpochRateInsideTheWeek() external {
        (MockMainnetGauge gauge, MockCurveMinter minter, MockGaugeController controller, MockCurveEmissionToken crv) =
            _mainnetStand();
        gauge.setInflation(1e18, boundary + 1 days);
        controller.setWeight(address(gauge), boundary - WEEK, 0.4e18);
        controller.setWeight(address(gauge), boundary, 0.6e18);

        crv.setEmission(0.8e18, block.timestamp - YEAR);
        uint256 reducedRate = 0.8e18 * uint256(1e18) / RATE_REDUCTION_COEFFICIENT;
        assertEq(
            this.claimableOf(address(gauge), address(minter), address(crv)),
            _mainnetShare(0.4e18, 1e18, 3 days, 0.6e18, 1e18, 1 days, reducedRate, 1 days)
        );

        crv.setEmission(0.8e18, block.timestamp - YEAR + 1);
        assertEq(
            this.claimableOf(address(gauge), address(minter), address(crv)),
            _mainnetShare(0.4e18, 1e18, 3 days, 0.6e18, 1e18, 1 days, 0.8e18, 1 days)
        );
    }

    /// @dev A killed gauge accrues nothing at the current rate. A packed gauge zeroes the next epoch rate too; an
    ///      older gauge only zeroes the current one, so it accrues again from the epoch switch, as the gauge itself.
    function test_Claimable_KilledGaugeStopsTheCurrentRate() external {
        (MockMainnetGauge gauge, MockCurveMinter minter, MockGaugeController controller, MockCurveEmissionToken crv) =
            _mainnetStand();
        gauge.setInflation(1e18, boundary + 1 days);
        gauge.setKilled(true);
        gauge.setUser(ACCOUNT, 100e18, 0, 50e18);
        minter.setMinted(ACCOUNT, address(gauge), 20e18);
        controller.setWeight(address(gauge), boundary - WEEK, 0.4e18);
        controller.setWeight(address(gauge), boundary, 0.6e18);
        crv.setEmission(0.8e18, block.timestamp);

        assertEq(this.claimableOf(address(gauge), address(minter), address(crv)), 30e18);

        vm.mockCallRevert(address(gauge), abi.encodeWithSignature("inflation_params()"), "");
        assertEq(
            this.claimableOf(address(gauge), address(minter), address(crv)),
            30e18 + 100e18 * (0.8e18 * 0.6e18 * 1 days / 1_000e18) / 1e18
        );
    }

    function test_Claimable_EthereumControllerBehindTheCurrentWeekCapsProjection() external {
        (MockMainnetGauge gauge, MockCurveMinter minter, MockGaugeController controller, MockCurveEmissionToken crv) =
            _mainnetStand();
        vm.warp(boundary + WEEK + 2 days);
        gauge.setInflation(1e18, boundary - 10 days);
        controller.setWeight(address(gauge), boundary - WEEK, 0.4e18);
        controller.setWeight(address(gauge), boundary, 0.6e18);

        controller.setCheckpoints(address(gauge), boundary, boundary + WEEK);
        assertEq(this.claimableOf(address(gauge), address(minter), address(crv)), 10_368e18);

        controller.setCheckpoints(address(gauge), boundary + WEEK, boundary);
        assertEq(this.claimableOf(address(gauge), address(minter), address(crv)), 10_368e18);

        gauge.setPeriod(4, boundary, 1e18);
        assertEq(this.claimableOf(address(gauge), address(minter), address(crv)), 100e18);
    }

    // ------------------------------------------------------------------
    //  Helpers
    // ------------------------------------------------------------------

    function claimableOf(address gauge, address minter, address crv) external view returns (uint256) {
        return CurveGaugeRewards.claimable(gauge, ACCOUNT, minter, crv);
    }

    function _childGauge() internal returns (MockChildGauge gauge, MockChildGaugeFactory factory) {
        gauge = new MockChildGauge();
        factory = new MockChildGaugeFactory();
        gauge.setFactory(address(factory));
    }

    /// @dev Ethereum stand two days after a week boundary; last checkpoint three days before it; account 100 of
    ///      1000 working, nothing stored or minted; controller checkpointed through the next week boundary.
    function _mainnetStand()
        internal
        returns (MockMainnetGauge gauge, MockCurveMinter minter, MockGaugeController controller, MockCurveEmissionToken crv)
    {
        vm.chainId(1);
        vm.warp(boundary + 2 days);
        gauge = new MockMainnetGauge();
        controller = new MockGaugeController();
        minter = new MockCurveMinter(address(controller));
        crv = new MockCurveEmissionToken();
        gauge.setPeriod(4, boundary - 3 days, 0);
        gauge.setWorkingSupply(1_000e18);
        gauge.setUser(ACCOUNT, 100e18, 0, 0);
        controller.setCheckpoints(address(gauge), boundary + WEEK, boundary + WEEK);
    }

    /// @dev The account's tenth of: first week weight * rate * time, then the second week at the old rate until the
    ///      epoch switch and at the new rate after it, each step divided by the working supply as the gauge does.
    function _mainnetShare(
        uint256 firstWeight,
        uint256 firstRate,
        uint256 firstTime,
        uint256 secondWeight,
        uint256 oldRate,
        uint256 oldTime,
        uint256 newRate,
        uint256 newTime
    ) internal pure returns (uint256) {
        uint256 integral = firstRate * firstWeight * firstTime / 1_000e18;
        integral += oldRate * secondWeight * oldTime / 1_000e18;
        integral += newRate * secondWeight * newTime / 1_000e18;
        return 100e18 * integral / 1e18;
    }

    function _dropUint256PeriodGetter(MockMainnetGauge gauge, uint256 period) internal {
        vm.mockCallRevert(address(gauge), abi.encodeWithSignature("period_timestamp(uint256)", period), "");
    }
}
