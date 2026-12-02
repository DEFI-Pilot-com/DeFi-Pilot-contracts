// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {ICurveMetaRegistry} from "../../../src/interfaces/curve/ICurveMetaRegistry.sol";
import {IRewardContract} from "../../../src/interfaces/convex/IRewardContract.sol";
import {IRewardContractL1} from "../../../src/interfaces/convex/IRewardContractL1.sol";
import {IStaker} from "../../../src/interfaces/convex/IStaker.sol";
import {IStakerL1} from "../../../src/interfaces/convex/IStakerL1.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {CurveReaderTestBase} from "./CurveReaderTestBase.sol";
import {MockCurvePool} from "./CurveProtocolMocks.sol";

/// @notice Convex deposit slots: Booster.deposit and the reward pool's withdrawals, and the staked LP reported as the
///         Curve pool coins. Sidechain booster poolInfo is (lptoken, gauge, rewards, shutdown, factory); Ethereum's is
///         (lptoken, token, gauge, crvRewards, stash, shutdown).
contract ConvexDepositLibraryTest is CurveReaderTestBase {
    uint256 internal constant PID = 7;
    uint256 internal constant OTHER_PID = 8;

    MockCurvePool internal pool;
    MockToken internal rewardPool;
    address internal GAUGE = makeAddr("gauge");
    address internal GAUGE_FACTORY = makeAddr("gauge factory");

    function setUp() public override {
        super.setUp();
        pool = _deployStablePool();
        rewardPool = new MockToken("Curve.fi Convex Deposit", "cvx3crv", 18, false);
        booster.setPoolInfoL2(PID, address(pool), GAUGE, address(rewardPool), false, GAUGE_FACTORY);
    }

    function test_GetActionTypeBySelector_SidechainDepositAndWithdrawalsGoToCalldataCheck() external view {
        bytes4[3] memory allowed =
            [IStaker.deposit.selector, IRewardContract.withdraw.selector, IRewardContract.withdrawAll.selector];
        bytes4[3] memory ethereumOnly = [
            IStakerL1.deposit.selector,
            IRewardContractL1.withdrawAndUnwrap.selector,
            IRewardContractL1.withdrawAllAndUnwrap.selector
        ];

        for (uint256 i; i < 3; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeBySelector(protector, CONVEX_DEPOSIT_INDEX, allowed[i]);
            assertEq(uint8(actionType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
            assertEq(callee, address(booster));
            assertEq(receiver, address(booster));

            (actionType, callee, receiver) =
                reader.getActionTypeBySelector(protector, CONVEX_DEPOSIT_INDEX, ethereumOnly[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
            assertEq(callee, address(0));
            assertEq(receiver, address(0));
        }
    }

    function test_GetActionTypeBySelector_EthereumDepositAndUnwrappingWithdrawalsGoToCalldataCheck() external {
        vm.chainId(ETHEREUM_CHAIN_ID);
        bytes4[3] memory allowed = [
            IStakerL1.deposit.selector,
            IRewardContractL1.withdrawAndUnwrap.selector,
            IRewardContractL1.withdrawAllAndUnwrap.selector
        ];
        // BaseRewardPool.withdraw(uint256,bool) on Ethereum pays the cvx deposit token, which nothing reports
        bytes4[3] memory sidechainOnly =
            [IStaker.deposit.selector, IRewardContract.withdraw.selector, IRewardContract.withdrawAll.selector];

        for (uint256 i; i < 3; i++) {
            (ActionType actionType, address callee,) =
                reader.getActionTypeBySelector(protector, CONVEX_DEPOSIT_INDEX, allowed[i]);
            assertEq(uint8(actionType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
            assertEq(callee, address(booster));

            (actionType, callee,) = reader.getActionTypeBySelector(protector, CONVEX_DEPOSIT_INDEX, sidechainOnly[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
            assertEq(callee, address(0));
        }
    }

    function test_GetActionTypeBySelector_ChainWithoutConvexRefusesEverything() external {
        ProdReader2 withoutConvex =
            _deployReader(address(registry), address(ngFactory), address(0), address(accountant));

        (ActionType actionType, address callee, address receiver) =
            withoutConvex.getActionTypeBySelector(protector, CONVEX_DEPOSIT_INDEX, IStaker.deposit.selector);

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, address(0));
        assertEq(receiver, address(0));
    }

    function test_GetActionTypeBySelector_OtherSelectorsRefused() external view {
        bytes4[3] memory refused = [
            IRewardContract.getReward.selector,
            bytes4(keccak256("depositAll(uint256)")),
            bytes4(keccak256("emergencyWithdraw(uint256)"))
        ];

        for (uint256 i; i < refused.length; i++) {
            (ActionType actionType,,) = reader.getActionTypeBySelector(protector, CONVEX_DEPOSIT_INDEX, refused[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
        }
    }

    function test_GetActionTypeByCalldata_DepositIntoSlotPidAllowedWithRounding() external {
        _activate(CONVEX_DEPOSIT_INDEX, abi.encode(PID));

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector, CONVEX_DEPOSIT_INDEX, abi.encodeWithSelector(IStaker.deposit.selector, PID, 100e18)
        );

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        assertEq(callee, address(booster));
        assertEq(receiver, address(booster));
    }

    function test_GetActionTypeByCalldata_DepositIntoOtherPidOrMalformedRefused() external {
        _activate(CONVEX_DEPOSIT_INDEX, abi.encode(PID));
        bytes[3] memory refused = [
            abi.encodeWithSelector(IStaker.deposit.selector, OTHER_PID, 100e18),
            bytes.concat(abi.encodeWithSelector(IStaker.deposit.selector, PID, 100e18), hex"00"),
            abi.encodeWithSelector(IStaker.deposit.selector, PID, 100e18, true)
        ];

        for (uint256 i; i < refused.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeByCalldata(protector, CONVEX_DEPOSIT_INDEX, refused[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), vm.toString(i));
            assertEq(callee, address(0));
            assertEq(receiver, address(0));
        }
    }

    function test_GetActionTypeByCalldata_EthereumDepositChecksPidOfTheStakingDeposit() external {
        vm.chainId(ETHEREUM_CHAIN_ID);
        pool = _deployStablePool();
        booster.setPoolInfoL1(PID, address(pool), address(rewardPool), false);
        _activate(CONVEX_DEPOSIT_INDEX, abi.encode(PID));

        (ActionType staked,,) = reader.getActionTypeByCalldata(
            protector, CONVEX_DEPOSIT_INDEX, abi.encodeWithSelector(IStakerL1.deposit.selector, PID, 100e18, true)
        );
        (ActionType otherPid,,) = reader.getActionTypeByCalldata(
            protector, CONVEX_DEPOSIT_INDEX, abi.encodeWithSelector(IStakerL1.deposit.selector, OTHER_PID, 100e18, true)
        );
        (ActionType shortForm,,) = reader.getActionTypeByCalldata(
            protector, CONVEX_DEPOSIT_INDEX, abi.encodeWithSelector(IStakerL1.deposit.selector, PID, 100e18)
        );

        assertEq(uint8(staked), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        assertEq(uint8(otherPid), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(shortForm), uint8(ActionType.NOT_ALLOWED));
    }

    function test_GetActionTypeByCalldata_WithdrawalsGoToSlotRewardPool() external {
        _activate(CONVEX_DEPOSIT_INDEX, abi.encode(PID));

        (ActionType withdrawType, address withdrawCallee, address withdrawReceiver) = reader.getActionTypeByCalldata(
            protector, CONVEX_DEPOSIT_INDEX, abi.encodeWithSelector(IRewardContract.withdraw.selector, 100e18, false)
        );
        (ActionType withdrawAllType, address withdrawAllCallee,) = reader.getActionTypeByCalldata(
            protector, CONVEX_DEPOSIT_INDEX, abi.encodeWithSelector(IRewardContract.withdrawAll.selector, false)
        );

        assertEq(uint8(withdrawType), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        assertEq(withdrawCallee, address(rewardPool));
        assertEq(withdrawReceiver, address(rewardPool));
        assertEq(uint8(withdrawAllType), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        assertEq(withdrawAllCallee, address(rewardPool));
    }

    function test_GetActionTypeByCalldata_EthereumWithdrawalsGoToSlotRewardPool() external {
        vm.chainId(ETHEREUM_CHAIN_ID);
        pool = _deployStablePool();
        booster.setPoolInfoL1(PID, address(pool), address(rewardPool), false);
        _activate(CONVEX_DEPOSIT_INDEX, abi.encode(PID));

        (ActionType withdrawType, address withdrawCallee,) = reader.getActionTypeByCalldata(
            protector,
            CONVEX_DEPOSIT_INDEX,
            abi.encodeWithSelector(IRewardContractL1.withdrawAndUnwrap.selector, 100e18, false)
        );
        (ActionType withdrawAllType, address withdrawAllCallee,) = reader.getActionTypeByCalldata(
            protector,
            CONVEX_DEPOSIT_INDEX,
            abi.encodeWithSelector(IRewardContractL1.withdrawAllAndUnwrap.selector, true)
        );

        assertEq(uint8(withdrawType), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        assertEq(withdrawCallee, address(rewardPool));
        assertEq(uint8(withdrawAllType), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        assertEq(withdrawAllCallee, address(rewardPool));
    }

    function test_GetActionTypeByCalldata_MalformedWithdrawalsRefused() external {
        _activate(CONVEX_DEPOSIT_INDEX, abi.encode(PID));
        bytes[2] memory refused = [
            bytes.concat(abi.encodeWithSelector(IRewardContract.withdraw.selector, 100e18, false), hex"00"),
            abi.encodeWithSelector(IRewardContract.withdrawAll.selector, false, false)
        ];

        for (uint256 i; i < refused.length; i++) {
            (ActionType actionType, address callee,) =
                reader.getActionTypeByCalldata(protector, CONVEX_DEPOSIT_INDEX, refused[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
            assertEq(callee, address(0));
        }
    }

    function test_GetActionTypeByCalldata_WithdrawalsWithoutRewardPoolRefused() external {
        _activate(CONVEX_DEPOSIT_INDEX, abi.encode(PID));
        booster.setPoolInfoL2(PID, address(pool), GAUGE, address(0), false, GAUGE_FACTORY);

        (ActionType withdrawType, address withdrawCallee,) = reader.getActionTypeByCalldata(
            protector, CONVEX_DEPOSIT_INDEX, abi.encodeWithSelector(IRewardContract.withdraw.selector, 100e18, false)
        );
        (ActionType withdrawAllType, address withdrawAllCallee,) = reader.getActionTypeByCalldata(
            protector, CONVEX_DEPOSIT_INDEX, abi.encodeWithSelector(IRewardContract.withdrawAll.selector, false)
        );

        assertEq(uint8(withdrawType), uint8(ActionType.NOT_ALLOWED));
        assertEq(withdrawCallee, address(0));
        assertEq(uint8(withdrawAllType), uint8(ActionType.NOT_ALLOWED));
        assertEq(withdrawAllCallee, address(0));
    }

    function test_GetActionTypeByCalldata_SlotWithoutPidOrOtherSelectorRefused() external {
        _activate(CONVEX_DEPOSIT_INDEX, hex"00");
        (ActionType emptySlot,,) = reader.getActionTypeByCalldata(
            protector, CONVEX_DEPOSIT_INDEX, abi.encodeWithSelector(IStaker.deposit.selector, PID, 100e18)
        );

        _activate(CONVEX_DEPOSIT_INDEX, abi.encode(PID));
        (ActionType otherSelector,,) = reader.getActionTypeByCalldata(
            protector,
            CONVEX_DEPOSIT_INDEX,
            abi.encodeWithSelector(IRewardContract.getReward.selector, address(protector))
        );

        assertEq(uint8(emptySlot), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(otherSelector), uint8(ActionType.NOT_ALLOWED));
    }

    function test_CheckReaderData_PidOfValuablePoolAccepted() external view {
        assertTrue(_checkReaderData(CONVEX_DEPOSIT_INDEX, abi.encode(PID)));
    }

    function test_CheckReaderData_PidWhoseLpTokenTheRegistryDoesNotMapIsItsOwnPool() external {
        MockCurvePool ngPool = _newPool(1.2e18, false);
        ngPool.mint(LP_HOLDER, 2_500_000e18);
        registry.setPool(address(ngPool), address(0), _stableCoins(), _stableBalances());
        booster.setPoolInfoL2(PID, address(ngPool), GAUGE, address(rewardPool), false, GAUGE_FACTORY);
        assertTrue(_checkReaderData(CONVEX_DEPOSIT_INDEX, abi.encode(PID)), "zero answer");

        vm.mockCallRevert(
            address(registry), abi.encodeCall(ICurveMetaRegistry.get_pool_from_lp_token, (address(ngPool))), ""
        );
        assertTrue(_checkReaderData(CONVEX_DEPOSIT_INDEX, abi.encode(PID)), "reverting lookup");
    }

    function test_CheckReaderData_PayloadOtherThanOnePidRefused() external view {
        assertFalse(_checkReaderData(CONVEX_DEPOSIT_INDEX, abi.encode(PID, uint256(0))));
        assertFalse(_checkReaderData(CONVEX_DEPOSIT_INDEX, abi.encodePacked(uint8(PID))));
    }

    function test_CheckReaderData_PidStoredInAnotherSlotRefused() external {
        booster.setPoolInfoL2(
            OTHER_PID, address(pool), GAUGE, address(new MockToken("cvx", "cvx", 18, false)), false, GAUGE_FACTORY
        );
        _activate(CONVEX_DEPOSIT_INDEX, abi.encode(PID));
        _activate(CONVEX_DEPOSIT_INDEX + 1, abi.encode(OTHER_PID));

        assertFalse(_checkReaderData(CONVEX_DEPOSIT_LAST_INDEX, abi.encode(PID)));
        assertTrue(_checkReaderData(CONVEX_DEPOSIT_INDEX, abi.encode(PID)));
    }

    function test_CheckReaderData_ChainWithoutConvexOrRegistryRefuses() external {
        ProdReader2 withoutConvex =
            _deployReader(address(registry), address(ngFactory), address(0), address(accountant));
        ProdReader2 withoutRegistry =
            _deployReader(address(0), address(ngFactory), address(booster), address(accountant));

        assertFalse(withoutConvex.checkReaderData(protector, CONVEX_DEPOSIT_INDEX, abi.encode(PID)));
        assertFalse(withoutRegistry.checkReaderData(protector, CONVEX_DEPOSIT_INDEX, abi.encode(PID)));
    }

    function test_CheckReaderData_UnknownPidRefused() external view {
        assertFalse(_checkReaderData(CONVEX_DEPOSIT_INDEX, abi.encode(uint256(99))));
    }

    function test_CheckReaderData_PoolInfoShorterThanTheChainLayoutRefused() external {
        booster.setPoolInfoAnswer(PID, abi.encode(address(pool), GAUGE, address(rewardPool), false));
        assertFalse(_checkReaderData(CONVEX_DEPOSIT_INDEX, abi.encode(PID)), "4 words on a sidechain");

        vm.chainId(ETHEREUM_CHAIN_ID);
        pool = _deployStablePool();
        booster.setPoolInfoL2(PID, address(pool), GAUGE, address(rewardPool), false, GAUGE_FACTORY);
        assertFalse(_checkReaderData(CONVEX_DEPOSIT_INDEX, abi.encode(PID)), "5-word sidechain layout on Ethereum");

        booster.setPoolInfoL1(PID, address(pool), address(rewardPool), false);
        assertTrue(_checkReaderData(CONVEX_DEPOSIT_INDEX, abi.encode(PID)), "6-word layout on Ethereum");
    }

    function test_CheckReaderData_PidWithoutLpTokenOrRewardPoolRefused() external {
        booster.setPoolInfoL2(PID, address(0), GAUGE, address(rewardPool), false, GAUGE_FACTORY);
        assertFalse(_checkReaderData(CONVEX_DEPOSIT_INDEX, abi.encode(PID)));

        booster.setPoolInfoL2(PID, address(pool), GAUGE, address(0), false, GAUGE_FACTORY);
        assertFalse(_checkReaderData(CONVEX_DEPOSIT_INDEX, abi.encode(PID)));
    }

    function test_CheckReaderData_PidOfPoolWithUnaccountedCoinRefused() external {
        address[] memory coins = _stableCoins();
        coins[1] = address(new MockToken("Frax", "FRAX", 18, false));
        registry.setPool(address(pool), address(pool), coins, _stableBalances());

        assertFalse(_checkReaderData(CONVEX_DEPOSIT_INDEX, abi.encode(PID)));
    }

    function test_GetTokenBalances_StakedLpReportedAsPoolCoins() external {
        _activate(CONVEX_DEPOSIT_INDEX, abi.encode(PID));
        rewardPool.mint(address(protector), 25_000e18);

        (uint256 daiAmount,) = _reported(CONVEX_DEPOSIT_INDEX, address(dai));
        (uint256 usdcAmount,) = _reported(CONVEX_DEPOSIT_INDEX, address(usdc));
        (uint256 usdtAmount,) = _reported(CONVEX_DEPOSIT_INDEX, address(usdt));

        assertEq(daiAmount, 10_000e18);
        assertEq(usdcAmount, 10_000e6);
        assertEq(usdtAmount, 10_000e6);
    }

    function test_GetTokenBalances_EthereumStakeReadsSixWordPoolInfo() external {
        vm.chainId(ETHEREUM_CHAIN_ID);
        pool = _deployStablePool();
        booster.setPoolInfoL1(PID, address(pool), address(rewardPool), false);
        _activate(CONVEX_DEPOSIT_INDEX, abi.encode(PID));
        rewardPool.mint(address(protector), 25_000e18);

        (uint256 usdcAmount,) = _reported(CONVEX_DEPOSIT_INDEX, address(usdc));

        assertEq(usdcAmount, 10_000e6);
    }

    function test_GetTokenBalances_OldPoolFoundFromItsSeparateLpToken() external {
        MockToken lpToken = new MockToken("Curve 3pool", "3CRV", 18, false);
        lpToken.mint(LP_HOLDER, 2_500_000e18);
        MockCurvePool oldPool = _newPool(1.2e18, false);
        registry.setPool(address(oldPool), address(lpToken), _stableCoins(), _stableBalances());
        booster.setPoolInfoL2(PID, address(lpToken), GAUGE, address(rewardPool), false, GAUGE_FACTORY);
        _activate(CONVEX_DEPOSIT_INDEX, abi.encode(PID));
        rewardPool.mint(address(protector), 25_000e18);

        (uint256 daiAmount,) = _reported(CONVEX_DEPOSIT_INDEX, address(dai));

        assertEq(daiAmount, 10_000e18);
    }

    function test_GetTokenBalances_MasterSlotAndConvexStakeCountLpOnce() external {
        _activate(CURVE_INDEX, abi.encode(address(pool)));
        _activate(CONVEX_DEPOSIT_INDEX, abi.encode(PID));
        _moveLp(pool, address(protector), 5_000e18);
        rewardPool.mint(address(protector), 20_000e18);

        (IERC20Extended[] memory tokens, uint256[] memory amounts,) = reader.getTokenBalances(
            protector, bytes32((uint256(1) << CURVE_INDEX) | (uint256(1) << CONVEX_DEPOSIT_INDEX))
        );
        uint256 usdcAmount;
        for (uint256 i; i < tokens.length; i++) {
            if (address(tokens[i]) == address(usdc)) usdcAmount += amounts[i];
        }

        // 5000 free LP and 20000 staked LP: 1 % of the pool in total, one third of it in USDC
        assertEq(usdcAmount, 10_000e6);
        assertEq(protector.getMainTokenTotalBalance(), 30_000e6);
    }

    function test_GetTokenBalances_StakeStaysValuedWithMasterSlotClosed() external {
        _activate(CURVE_INDEX, abi.encode(address(pool)));
        _activate(CONVEX_DEPOSIT_INDEX, abi.encode(PID));
        rewardPool.mint(address(protector), 25_000e18);
        int256 navWithMasterSlot = protector.getMainTokenTotalBalance();

        _activate(CURVE_INDEX, "");

        assertEq(protector.getMainTokenTotalBalance(), navWithMasterSlot);
        assertEq(navWithMasterSlot, 30_000e6);
    }

    function test_GetTokenBalances_NothingStakedOrNoPidReportsNothing() external {
        _activate(CONVEX_DEPOSIT_INDEX, abi.encode(PID));
        (IERC20Extended[] memory unstaked,,) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << CONVEX_DEPOSIT_INDEX));

        _activate(CONVEX_DEPOSIT_LAST_INDEX, hex"00");
        (IERC20Extended[] memory noPid,,) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << CONVEX_DEPOSIT_LAST_INDEX));

        assertEq(unstaked.length, 0);
        assertEq(noPid.length, 0);
    }

    function test_GetTokenBalances_MalformedPayloadOrLostPoolInfoReverts() external {
        _activate(CONVEX_DEPOSIT_INDEX, abi.encode(PID));
        rewardPool.mint(address(protector), 25_000e18);

        booster.setPoolInfoL2(PID, address(pool), GAUGE, address(0), false, GAUGE_FACTORY);
        vm.expectRevert("CVX: pool info");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CONVEX_DEPOSIT_INDEX));

        _mockReaderData(CONVEX_DEPOSIT_INDEX, abi.encodePacked(uint8(PID)));
        vm.expectRevert("CVX: data");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CONVEX_DEPOSIT_INDEX));
    }
}
