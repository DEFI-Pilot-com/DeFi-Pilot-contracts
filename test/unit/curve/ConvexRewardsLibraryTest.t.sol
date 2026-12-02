// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IExtraRewardPool} from "../../../src/interfaces/convex/IExtraRewardPool.sol";
import {IRewardContract} from "../../../src/interfaces/convex/IRewardContract.sol";
import {IRewardContractL1} from "../../../src/interfaces/convex/IRewardContractL1.sol";
import {IRewardHook} from "../../../src/interfaces/convex/IRewardHook.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {CurveReaderTestBase} from "./CurveReaderTestBase.sol";
import {
    MockBaseRewardPool,
    MockExtraRewardPool,
    MockConvexRewardPool,
    MockChildGauge,
    MockChildGaugeFactory,
    MockRewardHook
} from "./CurveProtocolMocks.sol";

/// @notice Convex reward slots. On Ethereum the report is earned() of the BaseRewardPool and its extra pools. On
///         sidechains it replays ConvexRewardPool's next checkpoint: CRV minted by the gauge factory (ChildGauge
///         week-by-week integration), gauge extra rewards and reward hook entries flow into the pool, the platform fee
///         is cut from CRV (slot 0) only, and the new balance is spread over the total stake at scale 1e20.
///         Sidechain stand: 1000 staked, 100 of them by the Protector; slot 0 CRV with 50 CRV accounted (remaining) and
///         10 CRV newly arrived; slot 1 USDT; platform fee 20 %; the Protector has 5 CRV stored claimable and an
///         integral 1e18 behind the pool's.
contract ConvexRewardsLibraryTest is CurveReaderTestBase {
    uint256 internal constant PID = 7;
    uint256 internal constant CRV_INTEGRAL = 5e20;
    uint256 internal constant WEEK = 7 days;

    address internal VOTER_PROXY = makeAddr("voter proxy");
    address internal OTHER_STAKERS = makeAddr("other stakers");

    MockConvexRewardPool internal rewardPool;
    MockChildGauge internal gauge;
    MockChildGaugeFactory internal gaugeFactory;
    MockRewardHook internal hook;

    function setUp() public override {
        super.setUp();
        gauge = new MockChildGauge();
        gaugeFactory = new MockChildGaugeFactory();
        hook = new MockRewardHook();
        rewardPool = new MockConvexRewardPool(PID, address(gauge), VOTER_PROXY, address(crv));
        booster.setPoolInfoL2(
            PID, address(_deployStablePool()), address(gauge), address(rewardPool), false, address(gaugeFactory)
        );
        booster.setPlatformFees(2000);
        gauge.setPeriod(1, block.timestamp, 0);

        rewardPool.addReward(address(crv), CRV_INTEGRAL, 50e18);
        rewardPool.addReward(address(usdt), 0, 0);
        rewardPool.mint(address(protector), 100e18);
        rewardPool.mint(OTHER_STAKERS, 900e18);
        rewardPool.setAccount(address(crv), address(protector), CRV_INTEGRAL - 1e18, 5e18);
        crv.mint(address(rewardPool), 60e18);
    }

    function test_GetActionTypeBySelector_SidechainClaimAllowedWithRounding() external {
        _activate(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool)));

        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, CONVEX_REWARDS_INDEX, IRewardContract.getReward.selector);

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        assertEq(callee, address(rewardPool));
        assertEq(receiver, address(rewardPool));
    }

    function test_GetActionTypeBySelector_ForwardingAndRedirectingClaimsRefused() external {
        _activate(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool)));
        // getReward(account, forwardTo) and setRewardRedirect would send the Protector's rewards elsewhere
        bytes4[3] memory refused = [
            bytes4(keccak256("getReward(address,address)")),
            bytes4(keccak256("setRewardRedirect(address)")),
            IRewardContractL1.getReward.selector
        ];

        for (uint256 i; i < refused.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeBySelector(protector, CONVEX_REWARDS_INDEX, refused[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
            assertEq(callee, address(0));
            assertEq(receiver, address(0));
        }
    }

    function test_GetActionTypeBySelector_EthereumClaimAllowedWithoutBalanceDecrease() external {
        vm.chainId(ETHEREUM_CHAIN_ID);
        MockBaseRewardPool baseRewardPool = _deployBaseRewardPool();
        _activate(CONVEX_REWARDS_INDEX, abi.encode(address(baseRewardPool)));

        (ActionType claimType, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, CONVEX_REWARDS_INDEX, IRewardContractL1.getReward.selector);
        (ActionType sidechainType,,) =
            reader.getActionTypeBySelector(protector, CONVEX_REWARDS_INDEX, IRewardContract.getReward.selector);

        assertEq(uint8(claimType), uint8(ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE));
        assertEq(callee, address(baseRewardPool));
        assertEq(receiver, address(baseRewardPool));
        assertEq(uint8(sidechainType), uint8(ActionType.NOT_ALLOWED));
    }

    function test_GetActionTypeBySelector_SlotWithoutRewardPoolRefused() external {
        _activate(CONVEX_REWARDS_INDEX, hex"00");
        (ActionType emptySlot,,) =
            reader.getActionTypeBySelector(protector, CONVEX_REWARDS_INDEX, IRewardContract.getReward.selector);

        _mockReaderData(CONVEX_REWARDS_INDEX, abi.encode(address(0)));
        (ActionType zeroPool,,) =
            reader.getActionTypeBySelector(protector, CONVEX_REWARDS_INDEX, IRewardContract.getReward.selector);

        assertEq(uint8(emptySlot), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(zeroPool), uint8(ActionType.NOT_ALLOWED));
    }

    function test_CheckReaderData_RewardPoolOfItsOwnPidAccepted() external view {
        assertTrue(_checkReaderData(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool))));
    }

    function test_CheckReaderData_PoolNotRegisteredForItsPidRefused() external {
        MockConvexRewardPool impostor = new MockConvexRewardPool(PID, address(gauge), VOTER_PROXY, address(crv));
        MockConvexRewardPool unknownPid = new MockConvexRewardPool(99, address(gauge), VOTER_PROXY, address(crv));

        assertFalse(_checkReaderData(CONVEX_REWARDS_INDEX, abi.encode(address(impostor))));
        assertFalse(_checkReaderData(CONVEX_REWARDS_INDEX, abi.encode(address(unknownPid))));
        assertFalse(_checkReaderData(CONVEX_REWARDS_INDEX, abi.encode(address(gauge))));
    }

    function test_CheckReaderData_RewardPoolOfShortPoolInfoRefused() external {
        booster.setPoolInfoAnswer(PID, abi.encode(address(1), address(gauge), address(rewardPool), false));

        assertFalse(_checkReaderData(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool))));
    }

    function test_CheckReaderData_EthereumRewardPoolCheckedThroughPid() external {
        vm.chainId(ETHEREUM_CHAIN_ID);
        MockBaseRewardPool baseRewardPool = _deployBaseRewardPool();
        MockBaseRewardPool impostor = new MockBaseRewardPool(PID, address(crv));

        assertTrue(_checkReaderData(CONVEX_REWARDS_INDEX, abi.encode(address(baseRewardPool))));
        assertFalse(_checkReaderData(CONVEX_REWARDS_INDEX, abi.encode(address(impostor))));
        assertFalse(_checkReaderData(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool))), "no pid()");

        booster.setPoolInfoL2(PID, address(1), address(gauge), address(baseRewardPool), false, address(gaugeFactory));
        assertFalse(_checkReaderData(CONVEX_REWARDS_INDEX, abi.encode(address(baseRewardPool))), "5-word poolInfo");
    }

    function test_CheckReaderData_MalformedOrDuplicatePayloadRefused() external {
        MockConvexRewardPool otherPool = new MockConvexRewardPool(8, address(gauge), VOTER_PROXY, address(crv));
        booster.setPoolInfoL2(8, address(1), address(gauge), address(otherPool), false, address(gaugeFactory));
        _activate(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool)));
        _activate(CONVEX_REWARDS_INDEX + 1, abi.encode(address(otherPool)));

        assertFalse(_checkReaderData(CONVEX_REWARDS_LAST_INDEX, abi.encode(address(rewardPool))));
        assertFalse(_checkReaderData(CONVEX_REWARDS_LAST_INDEX, abi.encodePacked(address(rewardPool))));
        assertFalse(_checkReaderData(CONVEX_REWARDS_LAST_INDEX, abi.encode(address(0))));
        assertTrue(_checkReaderData(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool))));
    }

    function test_CheckReaderData_ChainWithoutConvexRefuses() external {
        ProdReader2 withoutConvex =
            _deployReader(address(registry), address(ngFactory), address(0), address(accountant));

        assertFalse(withoutConvex.checkReaderData(protector, CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool))));
    }

    function test_GetTokenBalances_EthereumReportsEarnedOfMainAndExtraPools() external {
        vm.chainId(ETHEREUM_CHAIN_ID);
        MockBaseRewardPool baseRewardPool = _deployBaseRewardPool();
        MockExtraRewardPool usdtRewards = new MockExtraRewardPool(address(usdt));
        MockExtraRewardPool moreCrvRewards = new MockExtraRewardPool(address(crv));
        MockExtraRewardPool retiredRewards = new MockExtraRewardPool(address(0));
        baseRewardPool.addExtraReward(address(usdtRewards));
        baseRewardPool.addExtraReward(address(retiredRewards));
        baseRewardPool.addExtraReward(address(moreCrvRewards));
        baseRewardPool.setEarned(address(protector), 12e18);
        usdtRewards.setEarned(address(protector), 7e6);
        retiredRewards.setEarned(address(protector), 1e18);
        moreCrvRewards.setEarned(address(protector), 3e18);
        _activate(CONVEX_REWARDS_INDEX, abi.encode(address(baseRewardPool)));

        (uint256 crvAmount,) = _reported(CONVEX_REWARDS_INDEX, address(crv));
        (uint256 usdtAmount,) = _reported(CONVEX_REWARDS_INDEX, address(usdt));

        assertEq(crvAmount, 15e18);
        assertEq(usdtAmount, 7e6);
    }

    function test_GetTokenBalances_SidechainReportsStoredClaimablePlusNextCheckpointShare() external {
        _activate(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool)));

        (uint256 crvAmount,) = _reported(CONVEX_REWARDS_INDEX, address(crv));

        // 5 stored + 100 * 1e18 / 1e20 behind + 10 % of the 10 new CRV after the 20 % fee
        assertEq(crvAmount, 5e18 + 1e18 + 0.8e18);
    }

    function test_GetTokenBalances_GaugeExtraRewardArrivesWithoutPlatformFee() external {
        gauge.setClaimableReward(VOTER_PROXY, address(usdt), 3e6);
        usdt.mint(address(rewardPool), 1e6);
        _activate(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool)));

        (uint256 usdtAmount,) = _reported(CONVEX_REWARDS_INDEX, address(usdt));

        assertEq(usdtAmount, 0.4e6);
    }

    function test_GetTokenBalances_CrvMintedByGaugeFactoryCountedWeekByWeek() external {
        uint256 boundary = (block.timestamp / WEEK + 1) * WEEK;
        vm.warp(boundary + 4 days);
        crv.burn(address(rewardPool), 10e18);
        gauge.setPeriod(3, boundary - 3 days, 1e18);
        gauge.setWorkingSupply(4_000e18);
        gauge.setInflationRate((boundary - 3 days) / WEEK, 1e15);
        gauge.setInflationRate(boundary / WEEK, 2e15);
        gauge.setUser(VOTER_PROXY, 1_000e18, 1e18, 500e18);
        gaugeFactory.setMinted(VOTER_PROXY, address(gauge), 500e18);
        crv.mint(address(gaugeFactory), 1_000_000e18);
        _activate(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool)));

        (uint256 crvAmount,) = _reported(CONVEX_REWARDS_INDEX, address(crv));

        // ChildGauge._checkpoint: 3 days at 1e15 CRV/s, then 4 days at 2e15, over a working supply of 4000
        uint256 invSupplyGrowth = 1e15 * 1e18 * 3 days / 4_000e18 + 2e15 * 1e18 * 4 days / 4_000e18;
        uint256 minted = 1_000e18 * invSupplyGrowth / 1e18;
        assertEq(minted, 237.6e18);
        assertEq(crvAmount, 6e18 + 100e18 * ((minted - minted * 2000 / 10000) * 1e20 / 1_000e18) / 1e20);
    }

    function test_GetTokenBalances_GaugeWithoutWorkingSupplyOrNewMintAddsNoCrv() external {
        vm.warp(block.timestamp + 3 days);
        crv.mint(address(gaugeFactory), 1_000_000e18);
        gauge.setInflationRate(block.timestamp / WEEK, 1e15);
        gauge.setUser(VOTER_PROXY, 1_000e18, 0, 500e18);
        gaugeFactory.setMinted(VOTER_PROXY, address(gauge), 500e18);
        _activate(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool)));

        (uint256 crvAmount,) = _reported(CONVEX_REWARDS_INDEX, address(crv));

        assertEq(crvAmount, 6.8e18);
    }

    function test_GetTokenBalances_RewardHookEntriesCountedOncePerEntry() external {
        MockExtraRewardPool usdtEntry = new MockExtraRewardPool(address(usdt));
        MockExtraRewardPool crvEntry = new MockExtraRewardPool(address(crv));
        usdtEntry.setEarned(address(rewardPool), 2e6);
        crvEntry.setEarned(address(rewardPool), 1e18);
        hook.addPoolReward(address(rewardPool), address(usdtEntry));
        hook.addPoolReward(address(rewardPool), address(usdtEntry));
        hook.addPoolReward(address(rewardPool), address(crvEntry));
        rewardPool.setRewardHook(address(hook));
        _activate(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool)));

        (uint256 crvAmount,) = _reported(CONVEX_REWARDS_INDEX, address(crv));
        (uint256 usdtAmount,) = _reported(CONVEX_REWARDS_INDEX, address(usdt));

        // the second getReward of a repeated entry pays nothing; hook CRV lands in slot 0 and pays the fee
        assertEq(usdtAmount, 0.2e6);
        assertEq(crvAmount, 6e18 + 0.88e18);
    }

    function test_GetTokenBalances_ShutDownPoolPullsNothingIntoTheCheckpoint() external {
        gauge.setClaimableReward(VOTER_PROXY, address(usdt), 3e6);
        MockExtraRewardPool crvEntry = new MockExtraRewardPool(address(crv));
        crvEntry.setEarned(address(rewardPool), 1e18);
        hook.addPoolReward(address(rewardPool), address(crvEntry));
        rewardPool.setRewardHook(address(hook));
        _activate(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool)));
        booster.setPoolInfoL2(PID, address(1), address(gauge), address(rewardPool), true, address(gaugeFactory));

        (uint256 crvAmount,) = _reported(CONVEX_REWARDS_INDEX, address(crv));
        (uint256 usdtAmount,) = _reported(CONVEX_REWARDS_INDEX, address(usdt));

        assertEq(crvAmount, 6.8e18);
        assertEq(usdtAmount, 0);
    }

    function test_GetTokenBalances_WithoutStakeOnlyStoredClaimableCounts() external {
        _activate(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool)));
        rewardPool.burn(address(protector), 100e18);

        (uint256 crvAmount,) = _reported(CONVEX_REWARDS_INDEX, address(crv));

        assertEq(crvAmount, 5e18);
    }

    function test_GetTokenBalances_EmptyPoolKeepsStoredIntegral() external {
        _activate(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool)));
        rewardPool.burn(OTHER_STAKERS, 900e18);
        rewardPool.burn(address(protector), 100e18);
        rewardPool.setAccount(address(crv), address(protector), CRV_INTEGRAL, 5e18);

        (uint256 crvAmount,) = _reported(CONVEX_REWARDS_INDEX, address(crv));

        assertEq(crvAmount, 5e18);
    }

    function test_GetTokenBalances_NoNewBalanceOrAllOfItTakenAsFeeAddsNothing() external {
        _activate(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool)));
        rewardPool.setAccount(address(crv), address(protector), CRV_INTEGRAL, 5e18);

        booster.setPlatformFees(10000);
        (uint256 allFee,) = _reported(CONVEX_REWARDS_INDEX, address(crv));

        crv.burn(address(rewardPool), 20e18);
        (uint256 belowRemaining,) = _reported(CONVEX_REWARDS_INDEX, address(crv));

        assertEq(allFee, 5e18);
        assertEq(belowRemaining, 5e18);
    }

    function test_GetTokenBalances_InvalidatedRewardSlotSkipped() external {
        rewardPool.addReward(address(0), 0, 0);
        _activate(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool)));

        (IERC20Extended[] memory tokens,,) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << CONVEX_REWARDS_INDEX));

        assertEq(tokens.length, 1);
        assertEq(address(tokens[0]), address(crv));
    }

    function test_GetTokenBalances_PoolWithoutRewardsOrSlotWithoutPoolReportsNothing() external {
        MockConvexRewardPool noRewards = new MockConvexRewardPool(8, address(gauge), VOTER_PROXY, address(crv));
        booster.setPoolInfoL2(8, address(1), address(gauge), address(noRewards), false, address(gaugeFactory));
        _activate(CONVEX_REWARDS_INDEX, abi.encode(address(noRewards)));
        _activate(CONVEX_REWARDS_LAST_INDEX, hex"00");

        (IERC20Extended[] memory withoutRewards,,) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << CONVEX_REWARDS_INDEX));
        (IERC20Extended[] memory withoutPool,,) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << CONVEX_REWARDS_LAST_INDEX));

        assertEq(withoutRewards.length, 0);
        assertEq(withoutPool.length, 0);
    }

    function test_GetTokenBalances_MalformedPayloadReverts() external {
        _mockReaderData(CONVEX_REWARDS_INDEX, abi.encodePacked(address(rewardPool)));
        vm.expectRevert("CVXR: data");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CONVEX_REWARDS_INDEX));

        _mockReaderData(CONVEX_REWARDS_INDEX, abi.encode(address(0)));
        vm.expectRevert("CVXR: pool");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CONVEX_REWARDS_INDEX));
    }

    /// @dev NAV-OUT-5 = D-CVX-6, accepted: accepted-findings.md, "A broken valuation dependency halts NAV reads by
    ///      design", Convex reward hook reads. A failing poolRewardLength counts as no hook reward, as the pool's claim
    ///      swallows a failed hook; the rest of the checkpoint is still reported.
    function test_GetTokenBalances_FailingRewardHookCountsAsNoHookReward() external {
        MockExtraRewardPool usdtEntry = new MockExtraRewardPool(address(usdt));
        usdtEntry.setEarned(address(rewardPool), 2e6);
        hook.addPoolReward(address(rewardPool), address(usdtEntry));
        rewardPool.setRewardHook(address(hook));
        _activate(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool)));
        vm.mockCallRevert(address(hook), abi.encodeCall(IRewardHook.poolRewardLength, (address(rewardPool))), "");

        (uint256 usdtAmount,) = _reported(CONVEX_REWARDS_INDEX, address(usdt));
        (uint256 crvAmount,) = _reported(CONVEX_REWARDS_INDEX, address(crv));

        assertEq(usdtAmount, 0);
        assertEq(crvAmount, 6.8e18);
    }

    /// @dev NAV-OUT-5, accepted as above; intended behaviour per the NatSpec of _pendingClaims
    ///      (convexRewardsLibrary.sol:146, "an entry without code makes the whole hook pay nothing") and its check
    ///      at :176.
    function test_GetTokenBalances_RewardHookEntryWithoutCodeMakesTheHookPayNothing() external {
        MockExtraRewardPool usdtEntry = new MockExtraRewardPool(address(usdt));
        usdtEntry.setEarned(address(rewardPool), 2e6);
        hook.addPoolReward(address(rewardPool), address(usdtEntry));
        hook.addPoolReward(address(rewardPool), makeAddr("destroyed entry"));
        rewardPool.setRewardHook(address(hook));
        _activate(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool)));

        (uint256 usdtAmount,) = _reported(CONVEX_REWARDS_INDEX, address(usdt));
        (uint256 crvAmount,) = _reported(CONVEX_REWARDS_INDEX, address(crv));

        assertEq(usdtAmount, 0);
        assertEq(crvAmount, 6.8e18);
    }

    /// @dev NAV-OUT-5, accepted as above: an entry whose rewardToken() or earned() reverts counts as 0, the other
    ///      entries still count.
    function test_GetTokenBalances_RewardHookEntryFailingToAnswerCountsAsZero() external {
        MockExtraRewardPool usdtEntry = new MockExtraRewardPool(address(usdt));
        MockExtraRewardPool crvEntry = new MockExtraRewardPool(address(crv));
        usdtEntry.setEarned(address(rewardPool), 2e6);
        crvEntry.setEarned(address(rewardPool), 1e18);
        hook.addPoolReward(address(rewardPool), address(usdtEntry));
        hook.addPoolReward(address(rewardPool), address(crvEntry));
        rewardPool.setRewardHook(address(hook));
        _activate(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool)));

        vm.mockCallRevert(address(crvEntry), abi.encodeCall(IExtraRewardPool.earned, (address(rewardPool))), "");
        (uint256 crvWithoutEarned,) = _reported(CONVEX_REWARDS_INDEX, address(crv));
        (uint256 usdtWithoutEarned,) = _reported(CONVEX_REWARDS_INDEX, address(usdt));
        vm.clearMockedCalls();
        vm.mockCallRevert(address(crvEntry), abi.encodeCall(IExtraRewardPool.rewardToken, ()), "");
        (uint256 crvWithoutToken,) = _reported(CONVEX_REWARDS_INDEX, address(crv));

        assertEq(crvWithoutEarned, 6.8e18, "failing earned() counted");
        assertEq(crvWithoutToken, 6.8e18, "failing rewardToken() counted");
        assertEq(usdtWithoutEarned, 0.2e6, "the working entry dropped");
    }

    /// @dev accepted-findings.md, as above: try does not catch a hook address without code, so NAV reverts.
    function test_GetTokenBalances_RewardHookWithoutCodeStopsNav() external {
        _activate(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool)));
        rewardPool.setRewardHook(makeAddr("hook without code"));

        vm.expectRevert(bytes(""));
        reader.getTokenBalances(protector, bytes32(uint256(1) << CONVEX_REWARDS_INDEX));
    }

    /// @dev NAV-OUT-5 (convexRewardsLibrary.sol:228-230), accepted by decision 127 (CURVE-1, 09.11: "the current
    ///      behaviour with accrued CRV on Convex is fine"): while the gauge factory and the gauge together hold less CRV
    ///      than the mint owes, the accrued CRV is reported as zero and NAV keeps reading.
    function test_GetTokenBalances_UnpayableGaugeMintReportedAsZero() external {
        vm.warp(block.timestamp + 1 days);
        gauge.setWorkingSupply(4_000e18);
        gauge.setInflationRate(block.timestamp / WEEK, 1e15);
        gauge.setUser(VOTER_PROXY, 1_000e18, 0, 0);
        crv.mint(address(gaugeFactory), 1e18);
        _activate(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool)));

        (uint256 crvAmount,) = _reported(CONVEX_REWARDS_INDEX, address(crv));

        // the stand's 6.8 CRV (5 stored, 1 behind, 0.8 of the pool's balance), nothing of the 21.6 CRV mint the
        // factory can not pay
        assertEq(crvAmount, 6.8e18, "unpayable gauge mint reported as zero, as accepted");
    }

    /// @dev DECISIONS 91: a reward in a token outside the basket and outside aux stays out of NAV.
    function test_GetTokenBalances_GaugeRewardTokenOutsideBasketAndAuxNotCounted() external {
        MockToken newReward = new MockToken("New Reward", "NEW", 18, false);
        _activate(CONVEX_REWARDS_INDEX, abi.encode(address(rewardPool)));
        int256 navBefore = protector.getMainTokenTotalBalance();

        gauge.setRewardToken(0, address(newReward));
        gauge.setClaimableReward(VOTER_PROXY, address(newReward), 1_000e18);

        (uint256 newRewardAmount,) = _reported(CONVEX_REWARDS_INDEX, address(newReward));
        assertEq(newRewardAmount, 0, "reward in a token outside the basket and aux reported");
        assertEq(protector.getMainTokenTotalBalance(), navBefore, "reward in an unaccounted token entered NAV");
    }

    function _deployBaseRewardPool() internal returns (MockBaseRewardPool baseRewardPool) {
        baseRewardPool = new MockBaseRewardPool(PID, address(crv));
        booster.setPoolInfoL1(PID, address(1), address(baseRewardPool), false);
    }
}
