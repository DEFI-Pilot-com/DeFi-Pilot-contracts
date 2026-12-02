// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ChainlinkAuxPriceFeed} from "../../src/protocolReaders/auxPriceFeeds/ChainlinkAuxPriceFeed.sol";
import {MockPriceFeed} from "../helpers/MockPriceFeed.sol";

contract ChainlinkAuxPriceFeedTest is Test {
    uint256 internal constant NOW = 1_700_000_000;

    MockPriceFeed internal feed;
    ChainlinkAuxPriceFeed internal auxFeed;

    function setUp() public {
        vm.warp(NOW);
        feed = new MockPriceFeed(1.1e18, 18);
        auxFeed = new ChainlinkAuxPriceFeed(IChainlinkAggregator(address(feed)));
    }

    function test_Constructor_BindsFeedAndReadsItsDecimals() public view {
        assertEq(address(auxFeed.FEED()), address(feed));
        assertEq(auxFeed.DECIMALS(), 18);
    }

    function test_LatestPrice_ReturnsAnswerDecimalsAndUpdateTime() public {
        _setRound(1.2e18, NOW - 600);

        (uint256 price, uint8 decimals, uint256 updatedAt) = auxFeed.latestPrice();

        assertEq(price, 1.2e18);
        assertEq(decimals, 18);
        assertEq(updatedAt, NOW - 600);
    }

    function test_LatestPrice_KeepsDecimalsReadAtDeployment() public {
        vm.mockCall(address(feed), abi.encodeCall(IChainlinkAggregator.decimals, ()), abi.encode(uint8(8)));

        (, uint8 decimals,) = auxFeed.latestPrice();

        assertEq(decimals, 18);
    }

    function test_LatestPrice_LeavesStalenessToTheCaller() public {
        _setRound(1.2e18, 1);

        (uint256 price,, uint256 updatedAt) = auxFeed.latestPrice();

        assertEq(price, 1.2e18);
        assertEq(updatedAt, 1);
    }

    function test_LatestPrice_RevertsOnZeroAnswer() public {
        feed.setAnswer(0);

        vm.expectRevert(bytes("CAPF: bad price"));
        auxFeed.latestPrice();
    }

    function test_LatestPrice_RevertsOnNegativeAnswer() public {
        feed.setAnswer(-1);

        vm.expectRevert(bytes("CAPF: bad price"));
        auxFeed.latestPrice();
    }

    function _setRound(int256 answer, uint256 updatedAt) internal {
        vm.mockCall(
            address(feed),
            abi.encodeWithSelector(IChainlinkAggregator.latestRoundData.selector),
            abi.encode(uint80(7), answer, updatedAt, updatedAt, uint80(7))
        );
    }
}
