// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ProtectorV2, ProtectorExtension} from "../../../src/ProtectorV2.sol";
import {LpToken} from "../../../src/LpToken.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";

contract MoneyHandler is Test {
    uint256 internal constant DISCOUNT_FACTOR_SCALE = 1e27;
    uint256 internal constant POINTS_SCALE = 1e18;
    uint256 internal constant FEE_SCALE = 1e4;

    struct Snapshot {
        uint256 totalBalance;
        uint256 lpSupply;
        uint256 discountFactor;
        uint256 userLp;
        uint256 pilotLp;
        uint256 platformLp;
        uint256 highWaterMark;
    }

    ProtectorV2 public immutable protector;
    LpToken public immutable lpToken;
    MockToken public immutable mainToken;
    uint256 internal immutable mainTokenUnit;

    address public pilot;
    address public platform;
    address[] public actors;
    address public outsider;
    mapping(address => uint256) internal privateKeyOf;

    mapping(address => uint256) public expectedHighWaterMark;
    mapping(address => uint40) public expectedLastRegularUpdate;

    uint256 public violations;
    string public firstViolation;
    uint256 public highWaterMarkViolations;
    string public firstHighWaterMarkViolation;
    uint256 public cooldownViolations;

    uint256 public depositedAmount;
    uint256 public profitAmount;
    uint256 public lossAmount;
    uint256 public paidOutAmount;
    uint256 internal rotationCount;

    constructor(
        ProtectorV2 protectorUnderTest,
        address pilotAddress,
        uint256 pilotKey,
        address platformAddress,
        uint256 platformKey
    ) {
        protector = protectorUnderTest;
        lpToken = protectorUnderTest.LP_TOKEN();
        mainToken = MockToken(address(protectorUnderTest.MAIN_TOKEN()));
        pilot = pilotAddress;
        platform = platformAddress;
        mainTokenUnit = 10 ** mainToken.decimals();
        for (uint256 i = 0; i < 5; i++) {
            (address user, uint256 userKey) = makeAddrAndKey(string.concat("user", vm.toString(i)));
            actors.push(user);
            privateKeyOf[user] = userKey;
        }
        actors.push(pilotAddress);
        actors.push(platformAddress);
        privateKeyOf[pilotAddress] = pilotKey;
        privateKeyOf[platformAddress] = platformKey;
        outsider = makeAddr("outsider");
    }

    function getActorCount() external view returns (uint256) {
        return actors.length;
    }

    function enterStrategy(uint256 actorSeed, uint256 lpAmountSeed, bool byPilot) external {
        address user = actors[actorSeed % actors.length];
        address caller = byPilot ? pilot : platform;
        uint256 discountFactor = protector.getDiscountFactor();
        if (discountFactor == 0) return;
        uint256 maxMainTokenAmount = mainTokenUnit * 1e7;
        uint256 maxLpAmount = Math.mulDiv(maxMainTokenAmount, DISCOUNT_FACTOR_SCALE, discountFactor);
        if (maxLpAmount == 0) return;
        uint256 lpAmount = bound(lpAmountSeed, 1, maxLpAmount);
        uint256 mainTokenAmount = Math.mulDiv(lpAmount, discountFactor, DISCOUNT_FACTOR_SCALE, Math.Rounding.Ceil);

        Snapshot memory snapshot = _takeSnapshot(user);
        mainToken.mint(user, mainTokenAmount);
        vm.startPrank(user);
        if (mainToken.allowance(user, address(protector)) != 0) mainToken.approve(address(protector), 0);
        mainToken.approve(address(protector), mainTokenAmount);
        vm.stopPrank();
        uint256 userMainTokenBefore = mainToken.balanceOf(user);

        bytes memory signature = "";
        if (snapshot.lpSupply == 0 && snapshot.totalBalance > 0) {
            signature = ConfirmationSignatures.signConfirmationWithNonce(
                privateKeyOf[byPilot ? platform : pilot],
                protector,
                keccak256(abi.encode(ProtectorV2.increaseUserLiquidity.selector, lpAmount, user))
            );
        }

        uint256 entryFee = user == platform ? 0 : lpAmount * protector.ENTRY_FEE() / FEE_SCALE;
        uint256 userLpAmount = lpAmount - entryFee;
        bool isAboveMaxTvl = snapshot.totalBalance + mainTokenAmount > protector.MAX_MT_TOTAL_TVL();
        if (isAboveMaxTvl || userLpAmount == 0) {
            vm.expectRevert(bytes(isAboveMaxTvl ? "E_22" : "E_24"));
            vm.prank(caller);
            protector.increaseUserLiquidity(lpAmount, user, signature);
            vm.prank(user);
            mainToken.approve(address(protector), 0);
            return;
        }

        vm.prank(caller);
        protector.increaseUserLiquidity(lpAmount, user, signature);

        uint256 pilotFeeShare = entryFee * protector.HWM_FEE_PROPORTION() / FEE_SCALE;
        depositedAmount += userMainTokenBefore - mainToken.balanceOf(user);
        _check(
            userMainTokenBefore - mainToken.balanceOf(user) == mainTokenAmount,
            "charged main token != ceil(lp amount * discount factor)"
        );
        _check(mainToken.allowance(user, address(protector)) == 0, "charged less than approved");
        _check(lpToken.totalSupply() == snapshot.lpSupply + lpAmount, "minted LP != lp amount");
        _check(
            lpToken.balanceOf(user)
                == snapshot.userLp + userLpAmount + (user == pilot ? pilotFeeShare : 0)
                    + (user == platform ? entryFee - pilotFeeShare : 0),
            "holder LP after entry != holder LP before + LP minted to the holder"
        );
        if (user != pilot && user != platform) {
            _check(lpToken.balanceOf(pilot) == snapshot.pilotLp + pilotFeeShare, "pilot share of the entry fee");
            _check(
                lpToken.balanceOf(platform) == snapshot.platformLp + entryFee - pilotFeeShare,
                "platform share of the entry fee"
            );
        }
        _check(
            uint256(protector.getMainTokenTotalBalance()) == snapshot.totalBalance + mainTokenAmount,
            "total balance after entry != total balance before + deposit"
        );
        _check(
            snapshot.lpSupply == 0 || protector.getDiscountFactor() >= snapshot.discountFactor,
            "discount factor fell on entry"
        );

        uint256 mintedValue = Math.mulDiv(snapshot.totalBalance + mainTokenAmount, userLpAmount, lpToken.totalSupply());
        uint256 previousHighWaterMark = snapshot.userLp == 0 ? 0 : expectedHighWaterMark[user];
        expectedHighWaterMark[user] = previousHighWaterMark + mintedValue;
        if (snapshot.userLp == 0) expectedLastRegularUpdate[user] = uint40(block.timestamp);
        (uint256 highWaterMark, uint40 lastRegularUpdate) = protector.hwm_registry(user);
        _check(
            highWaterMark == (snapshot.userLp == 0 ? 0 : snapshot.highWaterMark) + mintedValue,
            "entry does not add the minted value to the stored high water mark"
        );
        _checkHighWaterMark(
            highWaterMark == expectedHighWaterMark[user], "entry does not add the minted value to the high water mark"
        );
        if (lastRegularUpdate != expectedLastRegularUpdate[user]) cooldownViolations++;
    }

    function exitByRole(uint256 actorSeed, uint256 pointsSeed, bool byPilot) external {
        address user = actors[actorSeed % actors.length];
        uint256 points = bound(pointsSeed, 1, POINTS_SCALE);
        _exitAndCheck(user, points, byPilot ? pilot : platform, false);
    }

    function exitBySelf(uint256 actorSeed, uint256 pointsSeed, bool wholeBalance) external {
        address user = actors[actorSeed % actors.length];
        uint256 points = wholeBalance ? POINTS_SCALE : bound(pointsSeed, 1, POINTS_SCALE);
        bool isExecutedImmediately = points == POINTS_SCALE
            && mainToken.balanceOf(address(protector)) == uint256(protector.getMainTokenTotalBalance());
        if (isExecutedImmediately) {
            _exitAndCheck(user, points, user, true);
            return;
        }

        Snapshot memory snapshot = _takeSnapshot(user);
        if (snapshot.userLp == 0) {
            vm.expectRevert(bytes("E_30"));
            vm.prank(user);
            protector.requestUserLiquidityDecrease(points);
            return;
        }

        vm.prank(user);
        protector.requestUserLiquidityDecrease(points);

        _check(
            lpToken.totalSupply() == snapshot.lpSupply && lpToken.balanceOf(user) == snapshot.userLp,
            "an exit request changed LP"
        );
        (uint256 highWaterMark,) = protector.hwm_registry(user);
        _check(highWaterMark == snapshot.highWaterMark, "an exit request changed the high water mark");
    }

    function chargeRegularHwmFees(uint256 userMaskSeed, bool byPilot) external {
        uint256 userCount;
        address[] memory candidates = new address[](actors.length);
        for (uint256 i = 0; i < actors.length; i++) {
            if ((userMaskSeed >> i) & 1 == 0) continue;
            (, uint40 lastRegularUpdate) = protector.hwm_registry(actors[i]);
            if (block.timestamp < uint256(lastRegularUpdate) + protector.REGULAR_HWM_FEE_COOLDOWN()) continue;
            candidates[userCount++] = actors[i];
        }
        if (userCount == 0) return;
        address[] memory users = new address[](userCount);
        for (uint256 i = 0; i < userCount; i++) {
            users[i] = candidates[i];
        }

        uint256 discountFactor = protector.getDiscountFactor();
        uint256 lpSupplyBefore = lpToken.totalSupply();
        uint256[] memory expectedFeeLp = new uint256[](userCount);
        uint256[] memory lpBalanceBefore = new uint256[](userCount);
        uint256 totalFeeLp;
        for (uint256 i = 0; i < userCount; i++) {
            (expectedFeeLp[i],) = _getExpectedHwmFee(users[i], discountFactor);
            lpBalanceBefore[i] = lpToken.balanceOf(users[i]);
            totalFeeLp += expectedFeeLp[i];
        }
        uint256 pilotLpBefore = lpToken.balanceOf(pilot);
        uint256 platformLpBefore = lpToken.balanceOf(platform);

        vm.prank(byPilot ? pilot : platform);
        protector.chargeRegularHWMFees(users);

        _check(lpToken.totalSupply() == lpSupplyBefore, "HWM fees changed the LP supply");
        _check(protector.getDiscountFactor() == discountFactor, "HWM fees changed the discount factor");
        uint256 pilotFeeShare = totalFeeLp * protector.HWM_FEE_PROPORTION() / FEE_SCALE;
        bool areRolesCharged;
        for (uint256 i = 0; i < userCount; i++) {
            address user = users[i];
            if (user == pilot || user == platform) {
                areRolesCharged = true;
                continue;
            }
            _check(
                lpToken.balanceOf(user) == lpBalanceBefore[i] - expectedFeeLp[i],
                "HWM fee burned != fee owed on the growth above the high water mark"
            );
        }
        if (!areRolesCharged) {
            _check(lpToken.balanceOf(pilot) == pilotLpBefore + pilotFeeShare, "pilot share of the HWM fees");
            _check(
                lpToken.balanceOf(platform) == platformLpBefore + totalFeeLp - pilotFeeShare,
                "platform share of the HWM fees"
            );
        }
        for (uint256 i = 0; i < userCount; i++) {
            address user = users[i];
            uint256 valueBeforeFee = lpBalanceBefore[i] * discountFactor / DISCOUNT_FACTOR_SCALE;
            if (valueBeforeFee > expectedHighWaterMark[user]) expectedHighWaterMark[user] = valueBeforeFee;
            (uint256 highWaterMark, uint40 lastRegularUpdate) = protector.hwm_registry(user);
            _check(lastRegularUpdate == uint40(block.timestamp), "regular charge did not set the last regular update");
            expectedLastRegularUpdate[user] = uint40(block.timestamp);
            _checkHighWaterMark(
                highWaterMark == expectedHighWaterMark[user],
                "regular charge did not raise the high water mark to the value before the fee"
            );
        }
    }

    function applyStrategyProfitOrLoss(uint256 amountSeed, bool isProfit) external {
        uint256 protectorBalance = mainToken.balanceOf(address(protector));
        if (isProfit) {
            uint256 profit = bound(amountSeed, 0, protectorBalance / 2 + mainTokenUnit * 1000);
            mainToken.mint(address(protector), profit);
            profitAmount += profit;
        } else {
            uint256 loss = bound(amountSeed, 0, protectorBalance);
            mainToken.burn(address(protector), loss);
            lossAmount += loss;
        }
    }

    function rotateRole(bool replacePilot, uint256 newRoleSeed) external {
        address newAddress = actors[newRoleSeed % actors.length];
        if (newAddress == pilot || newAddress == platform) return;
        address caller = replacePilot ? platform : pilot;
        address replacedAddress = replacePilot ? pilot : platform;
        bytes32 salt = keccak256(abi.encode(newRoleSeed, rotationCount++));
        bytes32 replacementHash = keccak256(abi.encode(newAddress, salt));
        uint256 lpSupplyBefore = lpToken.totalSupply();
        uint256 newAddressLpBefore = lpToken.balanceOf(newAddress);
        uint256 replacedAddressLpBefore = lpToken.balanceOf(replacedAddress);

        vm.prank(replacedAddress);
        ProtectorExtension(payable(address(protector))).setReplacementHash(replacementHash);
        vm.prank(caller);
        ProtectorExtension(payable(address(protector))).replaceCounterpart(newAddress, salt);

        address currentRoleHolder = replacePilot ? protector.pilot() : protector.platform();
        _check(currentRoleHolder == newAddress, "a registered replacement did not move the role");
        if (currentRoleHolder != newAddress) return;
        _check(
            lpToken.totalSupply() == lpSupplyBefore && lpToken.balanceOf(newAddress) == newAddressLpBefore
                && lpToken.balanceOf(replacedAddress) == replacedAddressLpBefore,
            "rotation changed LP"
        );
        if (replacePilot) pilot = newAddress;
        else platform = newAddress;
    }

    function warpTime(uint256 secondsSeed) external {
        vm.warp(block.timestamp + bound(secondsSeed, 1, 45 days));
    }

    function callForbiddenFunction(uint256 actorSeed, uint8 functionKind) external {
        address user = actors[actorSeed % actors.length];
        address victim = actors[(actorSeed % actors.length + 1) % actors.length];
        uint256 lpAmount = lpToken.balanceOf(user) == 0 ? 1 : lpToken.balanceOf(user);
        if (functionKind % 5 == 0) {
            vm.expectRevert(bytes("Transfers are disabled"));
            vm.prank(user);
            lpToken.transfer(victim, lpAmount);
        } else if (functionKind % 5 == 1) {
            vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, outsider));
            vm.prank(outsider);
            lpToken.transferFrom(user, outsider, lpAmount);
        } else if (functionKind % 5 == 2) {
            vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, outsider));
            vm.prank(outsider);
            lpToken.mint(outsider, 1);
        } else if (functionKind % 5 == 3) {
            if (user == pilot || user == platform) return;
            vm.expectRevert(bytes("E_03"));
            vm.prank(user);
            protector.increaseUserLiquidity(1, user, "");
        } else {
            vm.expectRevert(bytes("E_03"));
            vm.prank(outsider);
            protector.decreaseUserLiquidity(POINTS_SCALE, user);
        }
    }

    function _exitAndCheck(address user, uint256 points, address caller, bool isSelfRequest) internal {
        uint256 lpBalanceBefore = lpToken.balanceOf(user);
        if (lpBalanceBefore == 0) return;
        Snapshot memory snapshot = _takeSnapshot(user);

        (uint256 hwmFeeLp, uint256 valueBeforeFee) = _getExpectedHwmFee(user, snapshot.discountFactor);
        uint256 highWaterMarkAfterCharge =
            valueBeforeFee > expectedHighWaterMark[user] ? valueBeforeFee : expectedHighWaterMark[user];
        uint256 lpAfterHwmFee = lpBalanceBefore - hwmFeeLp;
        uint256 lpBurned = lpAfterHwmFee * points / POINTS_SCALE;
        uint256 exitFee = user == platform ? 0 : lpBurned * protector.EXIT_FEE() / FEE_SCALE;
        uint256 payoutAmount = (lpBurned - exitFee) * snapshot.discountFactor / DISCOUNT_FACTOR_SCALE;
        uint256 userMainTokenBefore = mainToken.balanceOf(user);

        bool isPayoutAboveBalance = payoutAmount > mainToken.balanceOf(address(protector));
        if (lpAfterHwmFee == 0 || isPayoutAboveBalance) {
            vm.expectRevert(bytes(lpAfterHwmFee == 0 ? "E_30" : "E_32"));
            vm.prank(caller);
            if (isSelfRequest) protector.requestUserLiquidityDecrease(points);
            else protector.decreaseUserLiquidity(points, user);
            return;
        }

        vm.prank(caller);
        if (isSelfRequest) protector.requestUserLiquidityDecrease(points);
        else protector.decreaseUserLiquidity(points, user);

        paidOutAmount += mainToken.balanceOf(user) - userMainTokenBefore;
        _check(
            mainToken.balanceOf(user) - userMainTokenBefore == payoutAmount,
            "payout != floor((LP burned - exit fee) * discount factor)"
        );
        _check(
            lpToken.totalSupply() + lpBurned == snapshot.lpSupply + exitFee,
            "LP supply after exit != LP supply before - LP burned + exit fee"
        );
        _check(
            lpToken.totalSupply() == 0 || protector.getDiscountFactor() >= snapshot.discountFactor,
            "discount factor fell on exit"
        );
        (uint256 highWaterMark,) = protector.hwm_registry(user);
        uint256 storedHighWaterMarkAfterCharge =
            valueBeforeFee > snapshot.highWaterMark ? valueBeforeFee : snapshot.highWaterMark;
        _check(
            highWaterMark == Math.mulDiv(storedHighWaterMarkAfterCharge, lpAfterHwmFee - lpBurned, lpAfterHwmFee),
            "exit did not lower the stored high water mark in proportion to the LP burned"
        );
        expectedHighWaterMark[user] = Math.mulDiv(highWaterMarkAfterCharge, lpAfterHwmFee - lpBurned, lpAfterHwmFee);
        _checkHighWaterMark(
            highWaterMark == expectedHighWaterMark[user],
            "exit did not lower the high water mark in proportion to the LP burned"
        );
    }

    function _takeSnapshot(address user) internal view returns (Snapshot memory snapshot) {
        int256 totalBalance = protector.getMainTokenTotalBalance();
        snapshot.totalBalance = totalBalance > 0 ? uint256(totalBalance) : 0;
        snapshot.lpSupply = lpToken.totalSupply();
        snapshot.discountFactor = protector.getDiscountFactor();
        snapshot.userLp = lpToken.balanceOf(user);
        snapshot.pilotLp = lpToken.balanceOf(pilot);
        snapshot.platformLp = lpToken.balanceOf(platform);
        (snapshot.highWaterMark,) = protector.hwm_registry(user);
    }

    function _getExpectedHwmFee(address user, uint256 discountFactor)
        internal
        view
        returns (uint256 feeLp, uint256 valueBeforeFee)
    {
        valueBeforeFee = lpToken.balanceOf(user) * discountFactor / DISCOUNT_FACTOR_SCALE;
        (uint256 highWaterMark,) = protector.hwm_registry(user);
        if (valueBeforeFee > highWaterMark && user != pilot && user != platform && discountFactor > 0) {
            feeLp = (valueBeforeFee - highWaterMark) * protector.HWM_FEE() * DISCOUNT_FACTOR_SCALE / FEE_SCALE
                / discountFactor;
        }
    }

    function _check(bool isFollowed, string memory rule) internal {
        if (isFollowed) return;
        if (violations == 0) firstViolation = rule;
        violations++;
    }

    function _checkHighWaterMark(bool isFollowed, string memory rule) internal {
        if (isFollowed) return;
        if (highWaterMarkViolations == 0) firstHighWaterMarkViolation = rule;
        highWaterMarkViolations++;
    }
}
