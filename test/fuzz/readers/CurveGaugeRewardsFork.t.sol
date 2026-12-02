// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {CurveGaugeRewards} from "../../../src/protocolReaders/libraries/CurveGaugeRewards.sol";
import {ICurveEmissionToken} from "../../../src/interfaces/curve/ICurveGaugeRewards.sol";

interface ICurveGaugeCheckpoint {
    function claimable_tokens(address account) external returns (uint256);
}

interface ICurveGaugeControllerCheckpoint {
    function checkpoint_gauge(address gauge) external;
}

contract CurveGaugeRewardsHarness {
    function claimable(address gauge, address account, address minter, address crv) external view returns (uint256) {
        return CurveGaugeRewards.claimable(gauge, account, minter, crv);
    }
}

contract CurveGaugeRewardsFork is Test {
    address constant GAUGE = 0x9da75997624C697444958aDeD6790bfCa96Af19A;
    address constant LOCKER = 0x52f541764E6e90eeBc5c21Ff570De0e2D63766B6;
    address constant MINTER = 0xd061D61a4d941c39E5453435B6345Dc261C2fcE0;
    address constant CRV = 0xD533a949740bb3306d119CC777fa900bA034cd52;
    CurveGaugeRewardsHarness harness;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ETHEREUM_URL"), 26_450_000);
        harness = new CurveGaugeRewardsHarness();
    }

    function test_MainnetProjectedRewardsMatchCheckpoint() external {
        vm.warp(block.timestamp + 1 days);
        uint256 projected = harness.claimable(GAUGE, LOCKER, MINTER, CRV);
        assertGt(projected, 0);
        assertEq(projected, ICurveGaugeCheckpoint(GAUGE).claimable_tokens(LOCKER));
    }

    function test_MainnetProjectedRewardsMatchCheckpointAcrossWeeks() external {
        vm.warp(block.timestamp + 15 days);
        ICurveGaugeControllerCheckpoint(0x2F50D538606Fa9EDD2B11E2446BEb18C9D5846bB).checkpoint_gauge(GAUGE);
        uint256 projected = harness.claimable(GAUGE, LOCKER, MINTER, CRV);
        assertGt(projected, 0);
        assertEq(projected, ICurveGaugeCheckpoint(GAUGE).claimable_tokens(LOCKER));
    }

    function test_MainnetProjectedRewardsMatchCheckpointAcrossEmissionEpoch() external {
        vm.warp(ICurveEmissionToken(CRV).start_epoch_time() + 365 days + 123);
        ICurveGaugeControllerCheckpoint(0x2F50D538606Fa9EDD2B11E2446BEb18C9D5846bB).checkpoint_gauge(GAUGE);
        uint256 projected = harness.claimable(GAUGE, LOCKER, MINTER, CRV);
        assertGt(projected, 0);
        assertEq(projected, ICurveGaugeCheckpoint(GAUGE).claimable_tokens(LOCKER));
    }

    function test_MainnetStaleControllerCapsProjection() external {
        vm.warp(block.timestamp + 15 days);
        uint256 stale_projection = harness.claimable(GAUGE, LOCKER, MINTER, CRV);
        ICurveGaugeControllerCheckpoint(0x2F50D538606Fa9EDD2B11E2446BEb18C9D5846bB).checkpoint_gauge(GAUGE);
        uint256 projected = harness.claimable(GAUGE, LOCKER, MINTER, CRV);
        assertLt(stale_projection, projected);
        assertEq(projected, ICurveGaugeCheckpoint(GAUGE).claimable_tokens(LOCKER));
    }

    function test_LegacyGaugeProjectedRewardsMatchCheckpoint() external {
        address legacy_gauge = 0x182B723a58739a9c974cFDB385ceaDb237453c28;
        vm.warp(block.timestamp + 15 days);
        ICurveGaugeControllerCheckpoint(0x2F50D538606Fa9EDD2B11E2446BEb18C9D5846bB).checkpoint_gauge(legacy_gauge);
        uint256 projected = harness.claimable(legacy_gauge, LOCKER, MINTER, CRV);
        assertEq(projected, ICurveGaugeCheckpoint(legacy_gauge).claimable_tokens(LOCKER));
    }
}
