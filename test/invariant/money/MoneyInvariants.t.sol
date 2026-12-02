// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {MockProtectorTestBase, MainTokenKind, ProtectorParams} from "../../helpers/MockProtectorTestBase.sol";
import {MoneyHandler} from "./MoneyHandler.sol";

abstract contract MoneyInvariantsBase is MockProtectorTestBase {
    MoneyHandler internal handler;

    function _getProtectorParams() internal virtual returns (ProtectorParams memory);

    function setUp() public {
        ProtectorParams memory params = _getProtectorParams();
        _deployTokens(params);
        _deployProtector(params);
        handler = new MoneyHandler(protector, PILOT, PILOT_PRIVATE_KEY, PLATFORM, PLATFORM_PRIVATE_KEY);
        targetContract(address(handler));
        bytes4[] memory selectors = new bytes4[](8);
        selectors[0] = MoneyHandler.enterStrategy.selector;
        selectors[1] = MoneyHandler.exitByRole.selector;
        selectors[2] = MoneyHandler.exitBySelf.selector;
        selectors[3] = MoneyHandler.chargeRegularHwmFees.selector;
        selectors[4] = MoneyHandler.applyStrategyProfitOrLoss.selector;
        selectors[5] = MoneyHandler.warpTime.selector;
        selectors[6] = MoneyHandler.callForbiddenFunction.selector;
        selectors[7] = MoneyHandler.rotateRole.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    function invariant_EveryStepFollowsTheMoneyRules() public view {
        assertEq(handler.violations(), 0, handler.firstViolation());
    }

    function invariant_LpSupplyEqualsSumOfHolders() public view {
        uint256 sumOfHolders;
        for (uint256 i = 0; i < handler.getActorCount(); i++) {
            sumOfHolders += protector.LP_TOKEN().balanceOf(handler.actors(i));
        }
        assertEq(protector.LP_TOKEN().totalSupply(), sumOfHolders, "LP supply != sum of holders");
    }

    function invariant_HighWaterMarkFollowsProportionalRule() public view {
        assertEq(handler.highWaterMarkViolations(), 0, handler.firstHighWaterMarkViolation());
        for (uint256 i = 0; i < handler.getActorCount(); i++) {
            address user = handler.actors(i);
            if (protector.LP_TOKEN().balanceOf(user) == 0) continue;
            (uint256 highWaterMark,) = protector.hwm_registry(user);
            assertEq(highWaterMark, handler.expectedHighWaterMark(user), "high water mark != proportional rule");
        }
    }

    function invariant_CooldownRestartsOnlyOnEntryIntoEmptyPosition() public view {
        assertEq(handler.cooldownViolations(), 0, "cooldown restarted on an entry into a non-empty position");
    }

    function invariant_MainTokenIsConserved() public view {
        assertEq(
            mainToken.balanceOf(address(protector)) + handler.lossAmount() + handler.paidOutAmount(),
            handler.depositedAmount() + handler.profitAmount(),
            "main token on the protector != deposited + profit - loss - paid out"
        );
    }

    function invariant_RolesStayDistinctAndNonZero() public view {
        assertTrue(
            protector.pilot() != protector.platform() && protector.pilot() != address(0)
                && protector.platform() != address(0),
            "pilot and platform are not distinct and non-zero"
        );
    }
}

/// forge-config: default.invariant.runs = 64
/// forge-config: default.invariant.depth = 120
contract MoneyUsdc is MoneyInvariantsBase {
    function _getProtectorParams() internal pure override returns (ProtectorParams memory) {
        return ProtectorParams(MainTokenKind.USDC, 10, 10, 2000, 5000, 30 days, type(uint128).max);
    }
}

/// forge-config: default.invariant.runs = 64
/// forge-config: default.invariant.depth = 120
contract MoneyUsdt is MoneyInvariantsBase {
    function _getProtectorParams() internal pure override returns (ProtectorParams memory) {
        return ProtectorParams(MainTokenKind.USDT, 10, 10, 2000, 5000, 30 days, type(uint128).max);
    }
}

/// forge-config: default.invariant.runs = 64
/// forge-config: default.invariant.depth = 120
contract MoneyWbtc is MoneyInvariantsBase {
    function _getProtectorParams() internal pure override returns (ProtectorParams memory) {
        return ProtectorParams(MainTokenKind.WBTC, 10, 10, 2000, 5000, 30 days, type(uint128).max);
    }
}

/// forge-config: default.invariant.runs = 64
/// forge-config: default.invariant.depth = 120
contract MoneyWeth is MoneyInvariantsBase {
    function _getProtectorParams() internal pure override returns (ProtectorParams memory) {
        return ProtectorParams(MainTokenKind.WETH, 10, 10, 2000, 5000, 30 days, type(uint128).max);
    }
}

/// forge-config: default.invariant.runs = 128
/// forge-config: default.invariant.depth = 120
contract MoneyRandomFees is MoneyInvariantsBase {
    function _getProtectorParams() internal override returns (ProtectorParams memory) {
        return ProtectorParams(
            MainTokenKind(vm.randomUint(0, 3)),
            vm.randomUint(0, 10000),
            vm.randomUint(0, 10000),
            vm.randomUint(0, 10000),
            vm.randomUint(0, 10000),
            uint40(vm.randomUint(0, 90 days)),
            type(uint128).max
        );
    }
}

/// forge-config: default.invariant.runs = 64
/// forge-config: default.invariant.depth = 120
contract MoneyExtremeFees is MoneyInvariantsBase {
    function _getProtectorParams() internal pure override returns (ProtectorParams memory) {
        return ProtectorParams(MainTokenKind.WBTC, 9999, 9999, 10000, 10000, 0, type(uint128).max);
    }
}
