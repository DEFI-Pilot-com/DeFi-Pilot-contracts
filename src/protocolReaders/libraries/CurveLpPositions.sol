// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ICurveMetaRegistry} from "../../interfaces/curve/ICurveMetaRegistry.sol";

struct CurveLpPosition {
    ICurveMetaRegistry registry;
    address pool;
    address lp_token;
    address balance_token;
    uint256 amount;
}

struct CurveLpPositions {
    CurveLpPosition[] items;
    uint256 count;
}

using {addCurveLpPosition} for CurveLpPositions global;

function allocateCurveLpPositions(uint256 active_slots) pure returns (CurveLpPositions memory positions) {
    uint256 capacity;
    while (active_slots != 0) {
        active_slots &= active_slots - 1;
        capacity++;
    }
    positions.items = new CurveLpPosition[](capacity);
}

function addCurveLpPosition(CurveLpPositions memory positions, CurveLpPosition memory position) pure {
    if (position.amount == 0) return;
    for (uint256 i; i < positions.count; i++) {
        CurveLpPosition memory previous = positions.items[i];
        if (previous.balance_token != position.balance_token) continue;
        require(
            previous.registry == position.registry && previous.pool == position.pool
                && previous.lp_token == position.lp_token && previous.amount == position.amount,
            "CRV: position"
        );
        return;
    }
    positions.items[positions.count] = position;
    positions.count++;
}
