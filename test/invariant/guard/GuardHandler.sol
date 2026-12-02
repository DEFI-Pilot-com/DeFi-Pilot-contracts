// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ProtectorV2, ProtocolAction, ActionType} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";
import {MockDex, DexOperationKind, ExecutedOperation} from "../utils/MockDex.sol";
import {MockFlashLender} from "../utils/MockFlashLender.sol";
import {MockProtocolReader} from "../utils/MockProtocolReader.sol";

contract GuardHandler is Test {
    uint256 internal constant POINTS_SCALE = 1e18;
    uint256 internal constant DISCOUNT_FACTOR_SCALE = 1e27;
    uint256 internal constant BPS_SCALE = 10000;
    uint8 internal constant READER_INDEX = 0;
    uint8 internal constant DEX_INDEX = 0;
    uint8 internal constant LENDER_INDEX = 1;
    uint8 internal constant AMOUNT_ARGUMENT_INDEX = 1;

    ProtectorV2 public immutable protector;
    MockDex public immutable dex;
    MockFlashLender public immutable lender;
    address public immutable pilot;
    address public immutable platform;
    uint256 public immutable entryTotalBalanceCap;
    MockToken[] public tokens;
    MockPriceFeed[] public feeds;
    address[] public actors;

    uint256 public windowMaxTotalBalance;
    uint256 public windowLoss;
    uint256 public windowActionCount;
    uint256 public worstExcess;
    uint256 public windowRelativeLoss;
    uint256 public windowRelativeAllowance;
    uint256 public lastSuccessfulBatchTimestamp;
    bool public isCollateralizedBeforeBatch;

    uint256 public successfulBatchCount;
    uint256 public revertedBatchCount;
    uint256 public nonPositiveBalanceBatchCount;

    uint256 public violations;
    string public firstViolation;
    uint256 public holderLossViolations;
    string public firstHolderLossViolation;

    ActionType[8] internal declarableActionTypes = [
        ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE,
        ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE,
        ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE_AND_NEGATIVE_BALANCE_CHANGE,
        ActionType.ALLOWED_WITH_BALANCE_INCREASE,
        ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT,
        ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
        ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT,
        ActionType.ALLOWED_WITH_CALLBACK_AND_BALANCE_DELTA_LIMIT
    ];

    constructor(
        ProtectorV2 protectorUnderTest,
        MockProtocolReader protocolReader,
        address pilotAddress,
        address platformAddress,
        address[] memory holders,
        MockToken[] memory protectorTokens,
        MockPriceFeed[] memory protectorFeeds
    ) {
        protector = protectorUnderTest;
        dex = protocolReader.dex();
        lender = protocolReader.lender();
        pilot = pilotAddress;
        platform = platformAddress;
        for (uint256 i = 0; i < protectorTokens.length; i++) {
            tokens.push(protectorTokens[i]);
            feeds.push(protectorFeeds[i]);
        }
        for (uint256 i = 0; i < holders.length; i++) {
            actors.push(holders[i]);
        }
        actors.push(pilotAddress);
        actors.push(makeAddr("newcomer"));
        entryTotalBalanceCap = _getTotalBalance() * 100;
        lastSuccessfulBatchTimestamp = block.timestamp;
    }

    function runBatch(
        uint256[4] calldata actionKinds,
        uint256[4] calldata amountSeeds,
        uint256[4] calldata lossBpsSeeds,
        uint8 actionCountSeed,
        bool hasForgedSignature
    ) external {
        uint256 actionCount = bound(actionCountSeed, 1, 4);
        ProtocolAction[] memory actions = new ProtocolAction[](actionCount);
        ActionType[] memory declaredTypes = new ActionType[](actionCount);
        uint256 donationTotal;
        for (uint256 i = 0; i < actionCount; i++) {
            (actions[i], declaredTypes[i]) = _buildFuzzedDexAction(actionKinds[i], amountSeeds[i], lossBpsSeeds[i]);
            donationTotal += actions[i].donation_mt_amount;
        }
        bytes memory signature = hasForgedSignature ? _getForgedSignature(actionKinds[0]) : bytes("");
        _fundPilotDonations(donationTotal);
        _executeBatchAndCheck(actions, declaredTypes, signature);
    }

    function runLossySwaps(uint256 tokenSeed, uint256 shareSeed, uint256 lossBpsSeed, uint8 swapCountSeed) external {
        uint256 swapCount = bound(swapCountSeed, 1, 4);
        uint256 tokenOutIndex = tokenSeed % tokens.length;
        MockToken tokenOut = tokens[tokenOutIndex];
        MockToken tokenIn = tokens[(tokenOutIndex + 1 + (tokenSeed >> 8) % (tokens.length - 1)) % tokens.length];
        uint256 amount = tokenOut.balanceOf(address(protector)) * bound(shareSeed, 5000, BPS_SCALE) / BPS_SCALE;
        ProtocolAction[] memory actions = new ProtocolAction[](swapCount);
        ActionType[] memory declaredTypes = new ActionType[](swapCount);
        for (uint256 i = 0; i < swapCount; i++) {
            if (amount == 0) return;
            uint256 lossBps = bound(lossBpsSeed >> (16 * i), 1, 100);
            uint256 amountIn = _getValueInOtherToken(tokenOut, amount, tokenIn, BPS_SCALE - lossBps);
            declaredTypes[i] = ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT;
            actions[i] = _dexSwap(address(tokenOut), amount, address(tokenIn), amountIn, declaredTypes[i]);
            (tokenOut, tokenIn, amount) = (tokenIn, tokenOut, amountIn);
        }
        _executeBatchAndCheck(actions, declaredTypes, "");
    }

    function _executeBatchAndCheck(
        ProtocolAction[] memory actions,
        ActionType[] memory declaredTypes,
        bytes memory signature
    ) internal {
        uint256 actionCount = actions.length;
        dex.clearExecutedOperations();

        uint256 totalBalanceBefore = _getTotalBalance();
        _openWindowIfExpired(totalBalanceBefore);
        isCollateralizedBeforeBatch = dex.isCollateralized(address(protector));
        uint256 lpSupplyBefore = protector.LP_TOKEN().totalSupply();

        vm.prank(pilot);
        (bool success,) =
            address(protector).call(abi.encodeCall(ProtectorV2.performMultipleActions, (actions, signature)));
        if (!success) {
            revertedBatchCount++;
            return;
        }
        successfulBatchCount++;

        _checkWindowLoss(totalBalanceBefore, actionCount);

        _check(protector.LP_TOKEN().totalSupply() == lpSupplyBefore, "a batch changed the LP supply");
        for (uint256 i = 0; i < tokens.length; i++) {
            _check(tokens[i].allowance(address(protector), address(dex)) == 0, "allowance left to the dex");
            _check(tokens[i].allowance(address(protector), address(lender)) == 0, "allowance left to the lender");
        }
        ExecutedOperation[] memory operations = dex.getExecutedOperations();
        if (operations.length != actionCount) {
            _check(false, "a successful batch did not run every dex action once");
            return;
        }
        for (uint256 i = 0; i < actionCount; i++) {
            _check(
                _isActionTypeRuleFollowed(
                    declaredTypes[i], operations, i, 1, actions[i].donation_mt_amount, actions[i].native_value
                ),
                "an action broke the rule of its declared type"
            );
        }
    }

    function runFlashLoanBatch(
        uint256 loanAmountSeed,
        uint256[4] calldata actionKinds,
        uint256[4] calldata amountSeeds,
        uint256[4] calldata lossBpsSeeds,
        uint8 actionCountSeed
    ) external {
        uint256 nestedActionCount = bound(actionCountSeed, 1, 4);
        ProtocolAction[] memory nestedActions = new ProtocolAction[](nestedActionCount);
        ActionType[] memory nestedDeclaredTypes = new ActionType[](nestedActionCount);
        uint256 nestedNativeValueTotal;
        for (uint256 i = 0; i < nestedActionCount; i++) {
            (nestedActions[i], nestedDeclaredTypes[i]) =
                _buildFuzzedDexAction(actionKinds[i], amountSeeds[i], lossBpsSeeds[i]);
            if (i > 0) nestedActions[i].donation_mt_amount = 0;
            nestedNativeValueTotal += nestedActions[i].native_value;
        }
        address mainToken = address(protector.MAIN_TOKEN());
        uint256 loanAmount = bound(loanAmountSeed, 1, IERC20Extended(mainToken).balanceOf(address(protector)) + 1);
        dex.clearExecutedOperations();
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _flashLoan(mainToken, loanAmount, nestedActions);

        uint256 totalBalanceBefore = _getTotalBalance();
        _openWindowIfExpired(totalBalanceBefore);
        isCollateralizedBeforeBatch = dex.isCollateralized(address(protector));
        uint256 lpSupplyBefore = protector.LP_TOKEN().totalSupply();

        vm.prank(pilot);
        (bool success,) = address(protector).call(abi.encodeCall(ProtectorV2.performMultipleActions, (actions, "")));
        if (!success) {
            revertedBatchCount++;
            return;
        }
        successfulBatchCount++;

        _checkWindowLoss(totalBalanceBefore, 1 + nestedActionCount);

        _check(protector.LP_TOKEN().totalSupply() == lpSupplyBefore, "a batch changed the LP supply");
        for (uint256 i = 0; i < tokens.length; i++) {
            _check(tokens[i].allowance(address(protector), address(dex)) == 0, "allowance left to the dex");
            _check(tokens[i].allowance(address(protector), address(lender)) == 0, "allowance left to the lender");
        }
        ExecutedOperation[] memory operations = dex.getExecutedOperations();
        if (operations.length != nestedActionCount) {
            _check(false, "a successful flash loan did not run every nested dex action once");
            return;
        }
        for (uint256 i = 0; i < nestedActionCount; i++) {
            _check(nestedActions[i].donation_mt_amount == 0, "a nested action with a donation went through");
            _check(
                _isActionTypeRuleFollowed(nestedDeclaredTypes[i], operations, i, 1, 0, nestedActions[i].native_value),
                "a nested action broke the rule of its declared type"
            );
        }
        _check(
            _isActionTypeRuleFollowed(
                ActionType.ALLOWED_WITH_CALLBACK_AND_BALANCE_DELTA_LIMIT,
                operations,
                0,
                nestedActionCount,
                0,
                nestedNativeValueTotal
            ),
            "the flash loan action broke the rule of its declared type"
        );
    }

    function movePriceOfNonMainToken(uint256 tokenSeed, uint256 bpsSeed, bool isUp) external {
        uint256 tokenIndex = tokenSeed % tokens.length;
        if (address(tokens[tokenIndex]) == address(protector.MAIN_TOKEN())) return;
        int256 price = feeds[tokenIndex].answer();
        int256 priceChange = price * int256(bound(bpsSeed, 0, 2000)) / int256(BPS_SCALE);
        int256 newPrice = isUp ? price + priceChange : price - priceChange;
        if (newPrice > 0) feeds[tokenIndex].setAnswer(newPrice);
    }

    function warpTime(uint256 secondsSeed) external {
        vm.warp(block.timestamp + bound(secondsSeed, 1, 2 days));
    }

    function enterStrategy(uint256 actorSeed, uint256 amountSeed) external {
        vm.warp(block.timestamp + 1); // action lock of the previous batch
        address user = actors[actorSeed % actors.length];
        uint256 totalBalance = _getTotalBalance();
        uint256 discountFactor = protector.getDiscountFactor();
        uint256 lpSupplyBefore = protector.LP_TOKEN().totalSupply();
        if (discountFactor == 0 || lpSupplyBefore == 0 || totalBalance > entryTotalBalanceCap) return;
        MockToken mainToken = MockToken(address(protector.MAIN_TOKEN()));
        uint256 maxMainTokenAmount = 2 * totalBalance + 10 ** mainToken.decimals();
        uint256 lpAmount = bound(amountSeed, 1, maxMainTokenAmount) * DISCOUNT_FACTOR_SCALE / discountFactor;
        if (lpAmount == 0) return;
        uint256 mainTokenAmount = Math.mulDiv(lpAmount, discountFactor, DISCOUNT_FACTOR_SCALE, Math.Rounding.Ceil);

        mainToken.mint(user, mainTokenAmount);
        vm.prank(user);
        mainToken.approve(address(protector), mainTokenAmount);
        vm.prank(platform);
        protector.increaseUserLiquidity(lpAmount, user, "");

        _check(protector.LP_TOKEN().totalSupply() == lpSupplyBefore + lpAmount, "minted LP != lp amount");
        _check(protector.getDiscountFactor() >= discountFactor, "discount factor fell on entry");
    }

    function exitStrategy(uint256 actorSeed, uint256 pointsSeed) external {
        vm.warp(block.timestamp + 1); // action lock of the previous batch
        address user = actors[actorSeed % actors.length];
        uint256 lpBalance = protector.LP_TOKEN().balanceOf(user);
        if (lpBalance == 0) return;
        uint256 points = bound(pointsSeed, 1, POINTS_SCALE);
        uint256 lpBurned = lpBalance * points / POINTS_SCALE;
        if (lpBurned == protector.LP_TOKEN().totalSupply()) return;
        uint256 discountFactor = protector.getDiscountFactor();
        uint256 payoutAmount = lpBurned * discountFactor / DISCOUNT_FACTOR_SCALE;

        if (payoutAmount > protector.MAIN_TOKEN().balanceOf(address(protector))) {
            vm.expectRevert(bytes("E_32"));
            vm.prank(platform);
            protector.decreaseUserLiquidity(points, user);
            return;
        }

        vm.prank(platform);
        protector.decreaseUserLiquidity(points, user);

        _check(protector.getDiscountFactor() >= discountFactor, "discount factor fell on exit");
    }

    function _openWindowIfExpired(uint256 totalBalanceBefore) internal {
        if (block.timestamp >= lastSuccessfulBatchTimestamp + protector.ACCUMULATED_DECREASE_EXPIRY_SECONDS()) {
            windowMaxTotalBalance = totalBalanceBefore;
            windowLoss = 0;
            windowActionCount = 0;
            windowRelativeLoss = 0;
            windowRelativeAllowance = 0;
        }
        if (totalBalanceBefore > windowMaxTotalBalance) windowMaxTotalBalance = totalBalanceBefore;
    }

    function _checkWindowLoss(uint256 totalBalanceBefore, uint256 actionCount) internal {
        lastSuccessfulBatchTimestamp = block.timestamp;
        uint256 totalBalanceAfter = _getTotalBalance();
        if (totalBalanceBefore == 0 || (totalBalanceAfter == 0 && !isCollateralizedBeforeBatch)) {
            nonPositiveBalanceBatchCount++;
            return;
        }
        if (totalBalanceAfter > windowMaxTotalBalance) windowMaxTotalBalance = totalBalanceAfter;
        uint256 batchLoss = totalBalanceAfter < totalBalanceBefore ? totalBalanceBefore - totalBalanceAfter : 0;
        windowLoss += batchLoss;
        windowActionCount += actionCount;

        uint256 allowedLoss = windowMaxTotalBalance * protector.ACCUMULATED_DECREASE_LIMIT() / POINTS_SCALE
            + windowActionCount * _getDeltaFloorBound();
        if (windowLoss > allowedLoss) {
            uint256 excess = windowLoss - allowedLoss;
            if (excess > worstExcess) worstExcess = excess;
            _check(false, "the pilot lost more than the accumulated decrease limit allows");
        }

        uint256 batchDustAllowance = actionCount * _getDeltaFloorBound();
        if (batchLoss > batchDustAllowance) {
            windowRelativeLoss +=
                Math.mulDiv(batchLoss - batchDustAllowance, POINTS_SCALE, totalBalanceBefore, Math.Rounding.Ceil);
        }
        windowRelativeAllowance += actionCount;
        if (windowRelativeLoss > protector.ACCUMULATED_DECREASE_LIMIT() + windowRelativeAllowance) {
            if (holderLossViolations == 0) {
                firstHolderLossViolation = "a holder lost more than the accumulated decrease limit allows";
            }
            holderLossViolations++;
        }
    }

    function _buildFuzzedDexAction(uint256 actionKind, uint256 amountSeed, uint256 lossBpsSeed)
        internal
        view
        returns (ProtocolAction memory action, ActionType declaredType)
    {
        uint256 operation = (actionKind & 0xff) % 6;
        uint256 tokenOutIndex = ((actionKind >> 8) & 0xff) % tokens.length;
        MockToken tokenOut = tokens[tokenOutIndex];
        MockToken tokenIn = tokens[((actionKind >> 16) & 0xff) % tokens.length];
        declaredType = declarableActionTypes[((actionKind >> 24) & 0xff) % declarableActionTypes.length];
        uint256 relativeAmountMode = ((actionKind >> 32) & 0xff) % 3;
        bool hasDonation = ((actionKind >> 40) & 0xff) % 4 == 1;
        bool hasNativeValue = ((actionKind >> 48) & 0xff) % 4 == 1;

        uint256 walletBalance = tokenOut.balanceOf(address(protector));
        uint256 position = dex.positions(address(protector), address(tokenOut));
        uint256 debt = dex.debts(address(protector), address(tokenOut));
        uint256 amount = bound(amountSeed, 1, walletBalance + 1);
        if (operation == 2 || operation == 5) amount = bound(amountSeed, 0, position);
        if (operation == 4) amount = bound(amountSeed, 0, debt);

        uint256 relativeAmountPoints = amountSeed % (POINTS_SCALE + 1);
        uint256 relativeAmountSlot;
        if (relativeAmountMode == 1) {
            uint256 nativeBalance = tokenOutIndex == protector.NATIVE_INDEX() ? address(protector).balance : 0;
            amount = (walletBalance + nativeBalance) * relativeAmountPoints / POINTS_SCALE;
            relativeAmountSlot = ((tokens.length + tokenOutIndex) << 64) | relativeAmountPoints;
        } else if (relativeAmountMode == 2) {
            amount = position > debt ? (position - debt) * relativeAmountPoints / POINTS_SCALE : 0;
            relativeAmountSlot = ((2 * tokens.length + tokenOutIndex) << 64) | relativeAmountPoints;
        }
        uint256 amountArgument = relativeAmountMode == 0 ? amount : relativeAmountSlot;

        if (operation == 0) {
            uint256 amountIn =
                _getValueInOtherToken(tokenOut, amount, tokenIn, BPS_SCALE - bound(lossBpsSeed, 0, BPS_SCALE));
            action = _dexSwap(address(tokenOut), amountArgument, address(tokenIn), amountIn, declaredType);
        } else if (operation == 1) {
            action = _dexDeposit(address(tokenOut), amountArgument, declaredType);
        } else if (operation == 2) {
            action = _dexWithdraw(address(tokenOut), amountArgument, declaredType);
        } else if (operation == 3) {
            action = _dexBorrow(address(tokenOut), amountArgument, declaredType);
        } else if (operation == 4) {
            action = _dexRepay(address(tokenOut), amountArgument, declaredType);
        } else {
            action = _dexLeak(address(tokenOut), amountArgument, declaredType);
        }

        if (relativeAmountMode != 0) {
            action.relative_amount_slot_indexes = abi.encodePacked(AMOUNT_ARGUMENT_INDEX);
            if (action.approved_amounts.length > 0) action.approved_amounts[0] = type(uint256).max;
        }
        if (hasDonation) {
            uint256 mainTokenBalance = protector.MAIN_TOKEN().balanceOf(address(protector));
            action.donation_mt_amount = 1 + amountSeed % (mainTokenBalance / 100 + 1);
        }
        if (hasNativeValue) action.native_value = lossBpsSeed % (address(protector).balance + 2);
    }

    function _fundPilotDonations(uint256 donationTotal) internal {
        if (donationTotal == 0) return;
        MockToken mainToken = MockToken(address(protector.MAIN_TOKEN()));
        mainToken.mint(pilot, donationTotal);
        vm.prank(pilot);
        mainToken.approve(address(protector), donationTotal);
    }

    function _isActionTypeRuleFollowed(
        ActionType declaredType,
        ExecutedOperation[] memory operations,
        uint256 firstOperationIndex,
        uint256 operationCount,
        uint256 donationAmount,
        uint256 nativeValue
    ) internal view returns (bool) {
        int256[] memory walletDeltas = new int256[](tokens.length);
        int256[] memory protocolDeltas = new int256[](tokens.length);
        bool isDebtChanged =
            _addOperationDeltas(operations, firstOperationIndex, operationCount, walletDeltas, protocolDeltas);
        walletDeltas[protector.MAIN_TOKEN_INDEX()] += int256(donationAmount);
        walletDeltas[protector.NATIVE_INDEX()] -= int256(nativeValue);

        uint256 increase;
        uint256 decrease;
        for (uint8 i = 0; i < tokens.length; i++) {
            (uint256 walletIncrease, uint256 walletDecrease) = _getValueChange(i, walletDeltas[i]);
            (uint256 protocolIncrease, uint256 protocolDecrease) = _getValueChange(i, protocolDeltas[i]);
            increase += walletIncrease + protocolIncrease;
            decrease += walletDecrease + protocolDecrease;
        }

        if (declaredType == ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE) return increase == 0 && decrease == 0;
        if (declaredType == ActionType.ALLOWED_WITH_BALANCE_INCREASE) return increase > decrease;
        if (declaredType == ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE) return increase >= decrease;
        if (declaredType == ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE_AND_NEGATIVE_BALANCE_CHANGE) {
            return increase >= decrease && !isDebtChanged;
        }
        if (declaredType == ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT && increase >= decrease) {
            return true;
        }
        if (increase == 0) return decrease <= _getDeltaFloorBound();
        if (decrease == 0) return !isDebtChanged;
        uint256 relativeLimit = declaredType == ActionType.ALLOWED_WITH_BALANCE_ROUNDING
            ? protector.ACTION_BALANCE_ROUNDING_LIMIT()
            : protector.ACTION_BALANCE_DELTA_LIMIT();
        uint256 balanceDelta = increase > decrease ? increase - decrease : decrease - increase;
        uint256 maxRelativeDelta = (increase > decrease ? increase : decrease) * relativeLimit / POINTS_SCALE;
        return balanceDelta <= maxRelativeDelta || balanceDelta <= _getDeltaFloorBound();
    }

    function _addOperationDeltas(
        ExecutedOperation[] memory operations,
        uint256 firstOperationIndex,
        uint256 operationCount,
        int256[] memory walletDeltas,
        int256[] memory protocolDeltas
    ) internal view returns (bool isDebtChanged) {
        int256[] memory debtDeltas = new int256[](tokens.length);
        for (uint256 i = firstOperationIndex; i < firstOperationIndex + operationCount; i++) {
            ExecutedOperation memory operation = operations[i];
            uint256 tokenOutIndex = _getTokenIndex(operation.tokenOut);
            int256 amountOut = int256(operation.amountOut);
            if (operation.kind == DexOperationKind.SWAP) {
                walletDeltas[tokenOutIndex] -= amountOut;
                walletDeltas[_getTokenIndex(operation.tokenIn)] += int256(operation.amountIn);
            } else if (operation.kind == DexOperationKind.DEPOSIT) {
                walletDeltas[tokenOutIndex] -= amountOut;
                protocolDeltas[tokenOutIndex] += amountOut;
            } else if (operation.kind == DexOperationKind.WITHDRAW) {
                protocolDeltas[tokenOutIndex] -= amountOut;
                walletDeltas[tokenOutIndex] += amountOut;
            } else if (operation.kind == DexOperationKind.BORROW) {
                protocolDeltas[tokenOutIndex] -= amountOut;
                walletDeltas[tokenOutIndex] += amountOut;
                debtDeltas[tokenOutIndex] += amountOut;
            } else if (operation.kind == DexOperationKind.REPAY) {
                walletDeltas[tokenOutIndex] -= amountOut;
                protocolDeltas[tokenOutIndex] += amountOut;
                debtDeltas[tokenOutIndex] -= amountOut;
            } else {
                protocolDeltas[tokenOutIndex] -= amountOut;
            }
        }
        for (uint256 i = 0; i < tokens.length; i++) {
            if (debtDeltas[i] != 0) isDebtChanged = true;
        }
    }

    function _getValueChange(uint8 tokenIndex, int256 delta)
        internal
        view
        returns (uint256 increase, uint256 decrease)
    {
        if (delta > 0) increase = protector.getMainTokenValue(tokenIndex, uint256(delta));
        if (delta < 0) decrease = protector.getMainTokenValue(tokenIndex, uint256(-delta));
    }

    function _getTokenIndex(address token) internal view returns (uint256) {
        for (uint256 i = 0; i < tokens.length; i++) {
            if (address(tokens[i]) == token) return i;
        }
        revert("unknown token");
    }

    function _getValueInOtherToken(MockToken fromToken, uint256 amount, MockToken toToken, uint256 bps)
        internal
        view
        returns (uint256)
    {
        uint256 mainTokenValue = _getMainTokenValue(fromToken, amount) * bps / BPS_SCALE;
        uint256 mainTokenValueOfOneToToken = _getMainTokenValue(toToken, 10 ** toToken.decimals());
        if (mainTokenValueOfOneToToken == 0) return 0;
        return Math.mulDiv(mainTokenValue, 10 ** toToken.decimals(), mainTokenValueOfOneToToken);
    }

    function _getMainTokenValue(MockToken token, uint256 amount) internal view returns (uint256) {
        for (uint8 i = 0; i < tokens.length; i++) {
            if (address(protector.getToken(i).token) == address(token)) return protector.getMainTokenValue(i, amount);
        }
        return 0;
    }

    function _getDeltaFloorBound() internal view returns (uint256 floorBound) {
        floorBound = 1;
        for (uint8 i = 0; i < tokens.length; i++) {
            if (address(protector.getToken(i).token) == address(protector.MAIN_TOKEN())) continue;
            floorBound += 2 + protector.getMainTokenValue(i, 1) + 1;
        }
    }

    function _getTotalBalance() internal view returns (uint256) {
        int256 totalBalance = protector.getMainTokenTotalBalance();
        return totalBalance > 0 ? uint256(totalBalance) : 0;
    }

    function _getForgedSignature(uint256 seed) internal pure returns (bytes memory) {
        return abi.encodePacked(keccak256(abi.encode(seed, 1)), keccak256(abi.encode(seed, 2)), uint8(27));
    }

    function _check(bool isFollowed, string memory rule) internal {
        if (isFollowed) return;
        if (violations == 0) firstViolation = rule;
        violations++;
    }

    // --- MockDex actions ---

    function _dexSwap(address tokenOut, uint256 amountOut, address tokenIn, uint256 amountIn, ActionType declaredType)
        internal
        pure
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(tokenOut);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amountOut;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: DEX_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeCall(MockDex.swap, (tokenOut, amountOut, tokenIn, amountIn, declaredType)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _dexDeposit(address token, uint256 amount, ActionType declaredType)
        internal
        pure
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(token);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: DEX_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeCall(MockDex.deposit, (token, amount, declaredType)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _dexWithdraw(address token, uint256 amount, ActionType declaredType)
        internal
        pure
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: DEX_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeCall(MockDex.withdraw, (token, amount, declaredType)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _dexBorrow(address token, uint256 amount, ActionType declaredType)
        internal
        pure
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: DEX_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeCall(MockDex.borrow, (token, amount, declaredType)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _dexRepay(address token, uint256 amount, ActionType declaredType)
        internal
        pure
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(token);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: DEX_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeCall(MockDex.repay, (token, amount, declaredType)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _dexLeak(address token, uint256 amount, ActionType declaredType)
        internal
        pure
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: DEX_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeCall(MockDex.leak, (token, amount, declaredType)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    // --- MockFlashLender actions ---

    function _flashLoan(address token, uint256 amount, ProtocolAction[] memory nestedActions)
        internal
        pure
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(token);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: LENDER_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeCall(
                MockFlashLender.flashLoan,
                (token, amount, abi.encodeCall(ProtectorV2.performCallbackActions, (nestedActions)))
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
