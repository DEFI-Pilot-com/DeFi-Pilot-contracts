// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IRewardContractL1} from "../../../src/interfaces/convex/IRewardContractL1.sol";
import {IStakerL1} from "../../../src/interfaces/convex/IStakerL1.sol";
import {IStashTokenWrapper} from "../../../src/interfaces/convex/IStashTokenWrapper.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";

contract ConvexL1RewardsForkProperties is ProtectorTestBase {
    address internal constant BOOSTER = 0xF403C135812408BFbE8713b5A23a04b3D48AAE31;
    address internal constant PYUSD = 0x6c3ea9036406852006290770BEdFcAbA0e23A0e8;
    address internal constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address internal constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address internal constant CRV = 0xD533a949740bb3306d119CC777fa900bA034cd52;
    address internal constant LP_TOKEN = 0x383E6b4437b59fff47B619CBA855CA29342A8559;
    address internal constant REWARD_POOL = 0xc583e81bB36A1F620A804D8AF642B63b0ceEb5c0;
    address internal constant EXTRA_POOL = 0x22A0a706Aa423E2257e4217be2268e0374b9229f;
    address internal constant STASH_WRAPPER = 0x85D81Ee851D36423A5784CD3Cb6f1a1193Cb5978;
    uint8 internal constant CONVEX_REWARDS_INDEX = 65;

    function test_PerformMultipleActions_WrappedPyusdRewardPreservesNav() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ETHEREUM_URL"), 26_450_000);

        ProdReader2 reader = new ProdReader2(
            address(0),
            address(0),
            address(0),
            BOOSTER,
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0)
        );
        MockPriceFeed usdFeed = new MockPriceFeed(1e8, 8);
        MockPriceFeed wethFeed = new MockPriceFeed(3_000e8, 8);
        Config memory config;
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(PYUSD);
        config.native_wrapper = IERC20Extended(WETH);
        config.weth = IERC20Extended(WETH);
        config.usdc = IERC20Extended(USDC);
        config.action_lock_seconds = 1;
        config.accumulated_decrease_expiry_seconds = 1 days;
        config.accumulated_decrease_limit = 5e16;
        config.action_balance_delta_limit = 1e16;
        config.action_balance_rounding_limit = 1e15;
        config.max_mt_total_tvl = type(uint128).max;
        config.tokens = new TokenConfig[](4);
        config.tokens[0] = TokenConfig(IERC20Extended(PYUSD), 6, usdFeed, 60, 8, true, false);
        config.tokens[1] = TokenConfig(IERC20Extended(USDC), 6, usdFeed, 60, 8, true, false);
        config.tokens[2] = TokenConfig(IERC20Extended(WETH), 18, wethFeed, 60, 8, true, false);
        config.tokens[3] = TokenConfig(IERC20Extended(CRV), 18, usdFeed, 60, 8, true, false);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(uint256(1) << CONVEX_REWARDS_INDEX);
        protector = new ProtectorV2(config);

        assertEq(IRewardContractL1(REWARD_POOL).pid(), 270);
        assertEq(IRewardContractL1(EXTRA_POOL).rewardToken(), STASH_WRAPPER);
        assertEq(IStashTokenWrapper(STASH_WRAPPER).token(), PYUSD);

        uint256 stakeAmount = 100_000 ether;
        deal(LP_TOKEN, address(protector), stakeAmount);
        vm.startPrank(address(protector));
        IERC20Extended(LP_TOKEN).approve(BOOSTER, stakeAmount);
        IStakerL1(BOOSTER).deposit(270, stakeAmount, true);
        IERC20Extended(LP_TOKEN).approve(BOOSTER, 0);
        vm.stopPrank();
        assertEq(IERC20Extended(REWARD_POOL).balanceOf(address(protector)), stakeAmount);
        assertEq(IERC20Extended(LP_TOKEN).allowance(address(protector), BOOSTER), 0);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(CONVEX_REWARDS_INDEX, abi.encode(REWARD_POOL));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        vm.warp(block.timestamp + 1 days);
        uint256 pendingPyusd = IRewardContractL1(EXTRA_POOL).earned(address(protector));
        assertGt(pendingPyusd, 0);
        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << CONVEX_REWARDS_INDEX));
        uint256 reportedPyusd;
        for (uint256 i; i < tokens.length; i++) {
            assertTrue(address(tokens[i]) != STASH_WRAPPER);
            if (address(tokens[i]) == PYUSD) {
                assertFalse(isDebt[i]);
                reportedPyusd += amounts[i];
            }
        }
        assertEq(reportedPyusd, pendingPyusd);
        uint256 pyusdBefore = IERC20Extended(PYUSD).balanceOf(address(protector));
        int256 navBefore = protector.getMainTokenTotalBalance();

        actions[0] = _convexClaimRewards();
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(PYUSD).balanceOf(address(protector)) - pyusdBefore, pendingPyusd);
        assertEq(IRewardContractL1(EXTRA_POOL).earned(address(protector)), 0);
        assertEq(protector.getMainTokenTotalBalance(), navBefore);
        assertEq(IERC20Extended(REWARD_POOL).balanceOf(address(protector)), stakeAmount);
    }

    // --- Convex actions ---

    function _convexClaimRewards() internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: CONVEX_REWARDS_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IRewardContractL1.getReward.selector, address(protector), true),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
