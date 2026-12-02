// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {
    ICurveGaugeRewards,
    ICurveRewardsMinter,
    ICurveEmissionToken,
    ICurveRewardsController
} from "../../interfaces/curve/ICurveGaugeRewards.sol";

library CurveGaugeRewards {
    uint256 internal constant WEEK = 7 days;
    uint256 internal constant YEAR = 365 days;
    uint256 internal constant RATE_REDUCTION_COEFFICIENT = 1189207115002721024;

    function claimable(address gauge, address account, address minter, address crv) internal view returns (uint256) {
        ICurveGaugeRewards source = ICurveGaugeRewards(gauge);
        uint256 period = source.period();
        (bool unsigned_period, bytes memory period_data) =
            gauge.staticcall(abi.encodeWithSignature("period_timestamp(uint256)", period));
        uint256 previous_time;
        uint256 integral;
        if (unsigned_period) {
            previous_time = abi.decode(period_data, (uint256));
            integral = source.integrate_inv_supply(period);
        } else {
            require(period <= uint256(uint128(type(int128).max)), "SDAO: gauge period");
            (bool success, bytes memory data) =
                gauge.staticcall(abi.encodeWithSignature("period_timestamp(int128)", int128(uint128(period))));
            require(success, "SDAO: gauge period");
            previous_time = abi.decode(data, (uint256));
            (success, data) =
                gauge.staticcall(abi.encodeWithSignature("integrate_inv_supply(int128)", int128(uint128(period))));
            require(success, "SDAO: gauge integral");
            integral = abi.decode(data, (uint256));
        }
        uint256 working_supply = source.working_supply();

        if (block.timestamp > previous_time && working_supply != 0) {
            if (block.chainid == 1) {
                integral = _mainnetIntegral(gauge, minter, crv, previous_time, integral, working_supply);
            } else {
                uint256 week_time = Math.min((previous_time + WEEK) / WEEK * WEEK, block.timestamp);
                for (uint256 i; i < 256; i++) {
                    integral += source.inflation_rate(previous_time / WEEK) * 1e18 * (week_time - previous_time)
                        / working_supply;
                    if (week_time == block.timestamp) break;
                    previous_time = week_time;
                    week_time = Math.min(week_time + WEEK, block.timestamp);
                }
            }
        }

        uint256 accrued = source.integrate_fraction(account)
            + source.working_balances(account) * (integral - source.integrate_inv_supply_of(account)) / 1e18;
        return accrued - ICurveRewardsMinter(minter).minted(account, gauge);
    }

    function _mainnetIntegral(
        address gauge,
        address minter,
        address crv,
        uint256 previous_time,
        uint256 integral,
        uint256 working_supply
    ) private view returns (uint256) {
        ICurveGaugeRewards source = ICurveGaugeRewards(gauge);
        (bool packed, bytes memory data) = gauge.staticcall(abi.encodeWithSignature("inflation_params()"));
        uint256 rate;
        uint256 future_epoch;
        if (packed) {
            uint256 params = abi.decode(data, (uint256));
            rate = uint216(params);
            future_epoch = params >> 216;
        } else {
            rate = source.inflation_rate();
            future_epoch = source.future_epoch_time();
        }

        uint256 new_rate = rate;
        bool killed = source.is_killed();
        if (future_epoch >= previous_time) {
            new_rate = ICurveEmissionToken(crv).rate();
            if (block.timestamp >= ICurveEmissionToken(crv).start_epoch_time() + YEAR) {
                new_rate = new_rate * 1e18 / RATE_REDUCTION_COEFFICIENT;
            }
        }
        if (killed) {
            rate = 0;
            if (packed) new_rate = 0;
        }

        ICurveRewardsController controller = ICurveRewardsController(ICurveRewardsMinter(minter).controller());
        uint256 filled = Math.min(controller.time_weight(gauge), controller.time_total());
        uint256 end_time = Math.min(block.timestamp, filled);
        if (previous_time >= end_time) return integral;

        uint256 week_time = Math.min((previous_time + WEEK) / WEEK * WEEK, end_time);
        for (uint256 i; i < 500; i++) {
            uint256 weight = controller.gauge_relative_weight(gauge, previous_time / WEEK * WEEK);
            if (future_epoch >= previous_time && future_epoch < week_time) {
                integral += rate * weight * (future_epoch - previous_time) / working_supply;
                rate = new_rate;
                integral += rate * weight * (week_time - future_epoch) / working_supply;
            } else {
                integral += rate * weight * (week_time - previous_time) / working_supply;
            }
            if (week_time == end_time) break;
            previous_time = week_time;
            week_time = Math.min(week_time + WEEK, end_time);
        }
        return integral;
    }
}
