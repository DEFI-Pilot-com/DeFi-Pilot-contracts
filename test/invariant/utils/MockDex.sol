// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType} from "../../../src/ProtectorV2.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";

enum DexOperationKind {
    SWAP,
    DEPOSIT,
    WITHDRAW,
    BORROW,
    REPAY,
    LEAK
}

struct ExecutedOperation {
    DexOperationKind kind;
    address tokenOut;
    uint256 amountOut;
    address tokenIn;
    uint256 amountIn;
}

contract MockDex {
    uint256 internal constant COLLATERAL_FACTOR_BPS = 9000;
    uint256 internal constant BPS_SCALE = 10000;

    address public immutable lossReceiver;
    MockToken[] public tokens;
    MockPriceFeed[] public feeds;
    mapping(address => mapping(address => uint256)) public positions;
    mapping(address => mapping(address => uint256)) public debts;
    ExecutedOperation[] internal executedOperations;

    constructor(MockToken[] memory dexTokens, MockPriceFeed[] memory dexFeeds, address receiverOfLosses) {
        tokens = dexTokens;
        feeds = dexFeeds;
        lossReceiver = receiverOfLosses;
    }

    function getTokenCount() external view returns (uint256) {
        return tokens.length;
    }

    function getExecutedOperations() external view returns (ExecutedOperation[] memory) {
        return executedOperations;
    }

    function clearExecutedOperations() external {
        delete executedOperations;
    }

    function swap(address tokenOut, uint256 amountOut, address tokenIn, uint256 amountIn, ActionType)
        external
        payable
    {
        MockToken(tokenOut).transferFrom(msg.sender, lossReceiver, amountOut);
        MockToken(tokenIn).mint(msg.sender, amountIn);
        _recordOperation(DexOperationKind.SWAP, tokenOut, amountOut, tokenIn, amountIn);
    }

    function deposit(address token, uint256 amount, ActionType) external payable {
        MockToken(token).transferFrom(msg.sender, address(this), amount);
        positions[msg.sender][token] += amount;
        _recordOperation(DexOperationKind.DEPOSIT, token, amount, address(0), 0);
    }

    function withdraw(address token, uint256 amount, ActionType) external payable {
        positions[msg.sender][token] -= amount;
        MockToken(token).transfer(msg.sender, amount);
        require(isCollateralized(msg.sender), "MockDex: undercollateralized");
        _recordOperation(DexOperationKind.WITHDRAW, token, amount, address(0), 0);
    }

    function borrow(address token, uint256 amount, ActionType) external payable {
        debts[msg.sender][token] += amount;
        MockToken(token).mint(msg.sender, amount);
        require(isCollateralized(msg.sender), "MockDex: undercollateralized");
        _recordOperation(DexOperationKind.BORROW, token, amount, address(0), 0);
    }

    function repay(address token, uint256 amount, ActionType) external payable {
        MockToken(token).transferFrom(msg.sender, address(this), amount);
        debts[msg.sender][token] -= amount;
        _recordOperation(DexOperationKind.REPAY, token, amount, address(0), 0);
    }

    function leak(address token, uint256 amount, ActionType) external payable {
        positions[msg.sender][token] -= amount;
        MockToken(token).transfer(lossReceiver, amount);
        _recordOperation(DexOperationKind.LEAK, token, amount, address(0), 0);
    }

    function isCollateralized(address account) public view returns (bool) {
        uint256 collateralValue;
        uint256 debtValue;
        for (uint256 i = 0; i < tokens.length; i++) {
            uint256 price = uint256(feeds[i].answer());
            uint256 unit = 10 ** tokens[i].decimals();
            collateralValue += positions[account][address(tokens[i])] * price / unit;
            debtValue += debts[account][address(tokens[i])] * price / unit;
        }
        return debtValue * BPS_SCALE <= collateralValue * COLLATERAL_FACTOR_BPS;
    }

    function _recordOperation(
        DexOperationKind kind,
        address tokenOut,
        uint256 amountOut,
        address tokenIn,
        uint256 amountIn
    ) internal {
        if (msg.value > 0) payable(lossReceiver).transfer(msg.value);
        executedOperations.push(ExecutedOperation(kind, tokenOut, amountOut, tokenIn, amountIn));
    }
}
