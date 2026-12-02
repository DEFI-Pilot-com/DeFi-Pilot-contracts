// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorExtension, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IPMarket} from "../../../src/interfaces/pendle/IPMarket.sol";
import {PendleTest} from "../../integration/PendleTest.t.sol";

contract PendleTwapForkTest is PendleTest {
    function test_BatchLargeSaleStillEnforcesRouterMinimum() external {
        (, address pt,) = IPMarket(PENDLE_WSTETH_MARKET).readTokens();
        deal(pt, address(protector), 409.67 ether);
        ProtocolAction[] memory activate = new ProtocolAction[](1);
        activate[0] = _activateContract(PENDLE_WSTETH_MARKET_INDEX, abi.encode(PENDLE_WSTETH_MARKET));
        vm.prank(PILOT);
        protector.performMultipleActions(activate, "");

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _pendleSellPt(PENDLE_WSTETH_MARKET_INDEX, PENDLE_WSTETH_MARKET, WST_ETH, 40.967 ether);
        vm.prank(PILOT);
        vm.expectRevert(bytes("Slippage: INSUFFICIENT_TOKEN_OUT"));
        protector.performMultipleActions(actions, "");

        assertEq(IERC20Extended(pt).balanceOf(address(protector)), 409.67 ether);
        assertEq(IERC20Extended(WST_ETH).balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(pt).allowance(address(protector), PENDLE_ROUTER), 0);
    }

    function test_BatchPartialOneOf409Pt() external {
        (, address pt,) = IPMarket(PENDLE_WSTETH_MARKET).readTokens();
        deal(pt, address(protector), 409.67 ether);
        ProtocolAction[] memory activate = new ProtocolAction[](1);
        activate[0] = _activateContract(PENDLE_WSTETH_MARKET_INDEX, abi.encode(PENDLE_WSTETH_MARKET));
        vm.prank(PILOT);
        protector.performMultipleActions(activate, "");

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _pendleSellPt(PENDLE_WSTETH_MARKET_INDEX, PENDLE_WSTETH_MARKET, WST_ETH, 1 ether);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");

        assertEq(IERC20Extended(pt).balanceOf(address(protector)), 408.67 ether);
        assertGt(IERC20Extended(WST_ETH).balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(pt).allowance(address(protector), PENDLE_ROUTER), 0);
    }

    function test_BatchPartialSaleThenFullHolderExit() external {
        address holder = makeAddr("holder");
        uint256 deposit = 0.01 ether;
        (, address pt,) = IPMarket(PENDLE_WSTETH_MARKET).readTokens();
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");
        deal(WST_ETH, holder, deposit);
        vm.prank(holder);
        IERC20Extended(WST_ETH).approve(address(protector), deposit);
        vm.prank(PILOT);
        protector.increaseUserLiquidity(deposit, holder, "");

        ProtocolAction[] memory buy = new ProtocolAction[](2);
        buy[0] = _activateContract(PENDLE_WSTETH_MARKET_INDEX, abi.encode(PENDLE_WSTETH_MARKET));
        buy[1] = _pendleBuyPt(PENDLE_WSTETH_MARKET_INDEX, PENDLE_WSTETH_MARKET, WST_ETH, deposit);
        vm.prank(PILOT);
        protector.performMultipleActions(buy, "");
        uint256 ptBalance = IERC20Extended(pt).balanceOf(address(protector));

        ProtocolAction[] memory partialSale = new ProtocolAction[](1);
        partialSale[0] = _pendleSellPt(PENDLE_WSTETH_MARKET_INDEX, PENDLE_WSTETH_MARKET, WST_ETH, ptBalance / 10);
        vm.prank(PILOT);
        protector.performMultipleActions(partialSale, "");
        assertEq(IERC20Extended(pt).balanceOf(address(protector)), ptBalance - ptBalance / 10);

        ProtocolAction[] memory sellRest = new ProtocolAction[](1);
        sellRest[0] =
            _pendleSellPt(PENDLE_WSTETH_MARKET_INDEX, PENDLE_WSTETH_MARKET, WST_ETH, ptBalance - ptBalance / 10);
        vm.prank(PILOT);
        protector.performMultipleActions(sellRest, "");
        assertEq(IERC20Extended(pt).balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(pt).allowance(address(protector), PENDLE_ROUTER), 0);
        uint256 cash = IERC20Extended(WST_ETH).balanceOf(address(protector));
        vm.warp(block.timestamp + 1);
        uint256 holderLp = protector.LP_TOKEN().balanceOf(holder);
        uint256 expectedPayout =
            (holderLp - holderLp * protector.EXIT_FEE() / 1e4) * protector.getDiscountFactor() / 1e27;
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(1e18, holder);
        assertEq(protector.LP_TOKEN().balanceOf(holder), 0);
        assertEq(IERC20Extended(WST_ETH).balanceOf(holder), expectedPayout);
        assertEq(IERC20Extended(WST_ETH).balanceOf(address(protector)), cash - expectedPayout);
    }

    function test_BatchReaderTwapStableAcrossRealSale() external {
        uint256 deposit = 0.01 ether;
        deal(WST_ETH, address(protector), deposit);
        ProtocolAction[] memory buy = new ProtocolAction[](2);
        buy[0] = _activateContract(PENDLE_WSTETH_MARKET_INDEX, abi.encode(PENDLE_WSTETH_MARKET));
        buy[1] = _pendleBuyPt(PENDLE_WSTETH_MARKET_INDEX, PENDLE_WSTETH_MARKET, WST_ETH, deposit);
        vm.prank(PILOT);
        protector.performMultipleActions(buy, "");
        (, address pt,) = IPMarket(PENDLE_WSTETH_MARKET).readTokens();
        uint256 ptBalance = IERC20Extended(pt).balanceOf(address(protector));
        bytes32 flags = _getActiveContractFlags();
        (, uint256[] memory beforeSale,) = reader.getTokenBalances(protector, flags);
        assertEq(beforeSale.length, 1);

        uint256 sold = ptBalance / 10;
        ProtocolAction[] memory sale = new ProtocolAction[](1);
        sale[0] = _pendleSellPt(PENDLE_WSTETH_MARKET_INDEX, PENDLE_WSTETH_MARKET, WST_ETH, sold);
        vm.prank(PILOT);
        protector.performMultipleActions(sale, "");
        (, uint256[] memory afterSale,) = reader.getTokenBalances(protector, flags);
        assertEq(afterSale.length, 1);
        assertApproxEqAbs(afterSale[0], beforeSale[0] * (ptBalance - sold) / ptBalance, 1);
    }
}
