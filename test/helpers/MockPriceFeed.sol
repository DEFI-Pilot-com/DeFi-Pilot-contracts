// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";

contract MockPriceFeed is IChainlinkAggregator {
    int256 public answer;
    uint8 private immutable feedDecimals;

    constructor(int256 initialAnswer, uint8 decimalsOfFeed) {
        answer = initialAnswer;
        feedDecimals = decimalsOfFeed;
    }

    function setAnswer(int256 newAnswer) external {
        answer = newAnswer;
    }

    function decimals() external view returns (uint8) {
        return feedDecimals;
    }

    function description() external pure returns (string memory) {
        return "mock feed";
    }

    function version() external pure returns (uint256) {
        return 1;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (1, answer, block.timestamp, block.timestamp, 1);
    }

    function getRoundData(uint80) external view returns (uint80, int256, uint256, uint256, uint80) {
        return (1, answer, block.timestamp, block.timestamp, 1);
    }

    function latestAnswer() external view returns (int256) {
        return answer;
    }
}
