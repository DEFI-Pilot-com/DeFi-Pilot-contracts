// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtectorExtension, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ICurveMetaRegistry} from "../../../src/interfaces/curve/ICurveMetaRegistry.sol";
import {IStaker} from "../../../src/interfaces/convex/IStaker.sol";
import {IRewardContract} from "../../../src/interfaces/convex/IRewardContract.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

interface ICurveTwoPool {
    function add_liquidity(uint256[2] calldata amounts, uint256 min_mint) external returns (uint256);
}

/// forge-config: default.fuzz.runs = 10
contract CurveConvexForkProperties is ProtectorTestBase {
    address internal constant WST_ETH = 0x5979D7b546E38E414F7E9822514be443A4800529;
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant USDT = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;
    address internal constant USDC_E = 0xFF970A61A04b1cA14834A43f5dE4533eBDDB5CC8;
    address internal constant CRV = 0x11cDb42B0EB46D95f990BeDD4695A6e3fA034978;

    address internal constant WST_ETH_FEED = 0xb523AE262D20A936BC152e6023996e46FDC2A95D;
    address internal constant WETH_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant USDC_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant USDT_FEED = 0x3f3f5dF88dC9F13eac63DF89EC16ef6e7E25DdE7;
    address internal constant USDC_E_FEED = 0x88AC7Bca36567525A866138F03a6F6844868E0Bc;
    address internal constant CRV_FEED = 0xaebDA2c976cfd1eE1977Eac079B4382acb849325;

    address internal CONVEX_BOOSTER = ProtocolAddressesConfig.getArbitrumMainnetConfig().convexBooster;
    address internal CONVEX_META_REGISTRY = ProtocolAddressesConfig.getArbitrumMainnetConfig().convexMetaRegistry;
    address internal CURVE_STABLESWAP_NG_FACTORY =
        ProtocolAddressesConfig.getArbitrumMainnetConfig().curveStableswapNgFactory;
    address internal constant CONVEX_CURVE_LP_TOKEN = 0x7f90122BF0700F9E7e1F688fe926940E8839F353;
    uint256 internal constant CONVEX_PID = 7;
    address internal constant CONVEX_REWARD_POOL = 0x971E732B5c91A59AEa8aa5B0c763E6d648362CF8;

    uint8 internal constant CURVE_POOL_INDEX = 9;
    uint8 internal constant CONVEX_DEPOSIT_INDEX = 41;
    uint8 internal constant CONVEX_REWARDS_INDEX = 73;

    ProdReader2 internal reader;
    address internal holder = makeAddr("holder");
    address internal curvePool;

    function setUp() external {
        // Pinned: CRV emission of the pid 7 Curve gauge (0xCE5F...Af6f) is zero from week 2966 (05.11.2026).
        // Block 513320361 (09.10.2026 21:30 UTC) is in week 2962 (inflation_rate 1431180), and so is the end of
        // the reward test's warp of up to 12 h. All six feeds updated within 30 min of the block, so with the
        // 1-day heartbeat they stay fresh across the warp.
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"), 513320361);

        reader = new ProdReader2(
            CONVEX_META_REGISTRY,
            CURVE_STABLESWAP_NG_FACTORY,
            CONVEX_META_REGISTRY,
            CONVEX_BOOSTER,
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

        protector = new ProtectorV2(_buildConfigWithReader());
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState(new bytes(0));

        deal(WST_ETH, holder, 5 ether);
        vm.prank(holder);
        IERC20Extended(WST_ETH).approve(address(protector), 5 ether);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(5 ether, holder, new bytes(0));

        curvePool = ICurveMetaRegistry(CONVEX_META_REGISTRY).get_pool_from_lp_token(CONVEX_CURVE_LP_TOKEN);
        deal(USDC_E, address(protector), 10_000e6);

        ProtocolAction[] memory curveActions = new ProtocolAction[](2);
        curveActions[0] = _activateContract(CURVE_POOL_INDEX, abi.encode(curvePool));
        curveActions[1] = _curveAddLiquidityTwo(CURVE_POOL_INDEX, [uint256(10_000e6), 0], USDC_E, 10_000e6);
        vm.prank(PILOT);
        protector.performMultipleActions(curveActions, new bytes(0));

        uint256 lpBalance = IERC20Extended(CONVEX_CURVE_LP_TOKEN).balanceOf(address(protector));

        ProtocolAction[] memory convexActions = new ProtocolAction[](2);
        convexActions[0] = _activateContract(CONVEX_DEPOSIT_INDEX, abi.encode(CONVEX_PID));
        convexActions[1] = _convexStake(CONVEX_DEPOSIT_INDEX, CONVEX_PID, CONVEX_CURVE_LP_TOKEN, lpBalance);
        vm.prank(PILOT);
        protector.performMultipleActions(convexActions, new bytes(0));

        assertEq(IERC20Extended(CONVEX_CURVE_LP_TOKEN).balanceOf(address(protector)), 0, "free LP left after the setup");
    }

    function testFuzz_GetMainTokenTotalBalance_OutsiderDustLpDoesNotStopProtector(uint256 dust) external {
        address outsider = makeAddr("outsider");
        deal(USDC_E, outsider, 1e6);
        vm.startPrank(outsider);
        IERC20Extended(USDC_E).approve(curvePool, 1e6);
        uint256 mintedLp = ICurveTwoPool(curvePool).add_liquidity([uint256(1e6), 0], 0);
        vm.stopPrank();

        // The baseline is taken after the outsider's add_liquidity: it changes the pool composition, and the
        // reader's per-coin round-down on the new split may move NAV by a fraction of a unit regardless of dust.
        // Between the two reads only the dust transfer happens.
        int256 navBefore = protector.getMainTokenTotalBalance();

        uint256 dustAmount = bound(dust, 1, mintedLp);
        vm.prank(outsider);
        IERC20Extended(CONVEX_CURVE_LP_TOKEN).transfer(address(protector), dustAmount);

        (bool navSuccess,) = address(protector).staticcall(abi.encodeCall(ProtectorV2.getMainTokenTotalBalance, ()));
        assertTrue(navSuccess, "dust LP of an outsider stopped NAV");
        assertGe(protector.getMainTokenTotalBalance(), navBefore, "dust lowered NAV");

        vm.prank(holder);
        protector.requestUserLiquidityDecrease(0.5e18);
        vm.prank(PILOT);
        protector.performMultipleActions(new ProtocolAction[](0), new bytes(0));
    }

    function testFuzz_PerformMultipleActions_ConvexGetRewardBringsExactlyPendingRewards(uint256 elapsed) external {
        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(CONVEX_REWARDS_INDEX, abi.encode(CONVEX_REWARD_POOL));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        vm.warp(block.timestamp + bound(elapsed, 1 hours, 12 hours));
        vm.roll(block.number + 1);

        (IERC20Extended[] memory tokens, uint256[] memory amounts,) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << CONVEX_REWARDS_INDEX));
        uint256 pendingCrv;
        uint256[] memory balancesBefore = new uint256[](tokens.length);
        for (uint256 i = 0; i < tokens.length; i++) {
            if (address(tokens[i]) == CRV) pendingCrv += amounts[i];
            balancesBefore[i] = tokens[i].balanceOf(address(protector));
        }
        assertGt(pendingCrv, 0, "the pool reported no pending CRV, nothing to compare");

        ProtocolAction[] memory claimActions = new ProtocolAction[](1);
        claimActions[0] = _convexGetReward(CONVEX_REWARDS_INDEX);
        vm.prank(PILOT);
        protector.performMultipleActions(claimActions, new bytes(0));

        for (uint256 i = 0; i < tokens.length; i++) {
            assertEq(
                tokens[i].balanceOf(address(protector)) - balancesBefore[i],
                amounts[i],
                "received reward differs from the pending reward report"
            );
        }
    }

    function test_PerformMultipleActions_CurveConvexSetupLeavesNoAllowance() external view {
        assertEq(IERC20Extended(USDC_E).allowance(address(protector), curvePool), 0, "allowance left to the pool");
        assertEq(
            IERC20Extended(CONVEX_CURVE_LP_TOKEN).allowance(address(protector), CONVEX_BOOSTER),
            0,
            "allowance left to the booster"
        );
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.action_lock_seconds = 1;
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(WST_ETH);
        config.tokens = new TokenConfig[](6);
        config.tokens[0] = _buildTokenConfig(CRV, CRV_FEED);
        config.tokens[1] = _buildTokenConfig(WST_ETH, WST_ETH_FEED);
        config.tokens[2] = _buildTokenConfig(WETH, WETH_FEED);
        config.tokens[3] = _buildTokenConfig(USDC, USDC_FEED);
        config.tokens[4] = _buildTokenConfig(USDT, USDT_FEED);
        config.tokens[5] = _buildTokenConfig(USDC_E, USDC_E_FEED);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.native_wrapper = IERC20Extended(WETH);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(USDC);
        config.aux_reader_index = 0;
    }

    function _buildTokenConfig(address token, address priceFeed) internal view returns (TokenConfig memory) {
        return TokenConfig({
            token: IERC20Extended(token),
            token_decimals: IERC20Extended(token).decimals(),
            price_feed: IChainlinkAggregator(priceFeed),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(priceFeed).decimals(),
            is_usd_denominated: true,
            is_synthetic: false
        });
    }

    // --- Curve actions ---

    function _curveAddLiquidityTwo(
        uint8 slotIndex,
        uint256[2] memory amounts,
        address approvedToken,
        uint256 approvedAmount
    ) internal pure returns (ProtocolAction memory) {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(approvedToken);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = approvedAmount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeCall(ICurveTwoPool.add_liquidity, (amounts, uint256(0))),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    // --- Convex actions ---

    function _convexStake(uint8 slotIndex, uint256 pid, address lpToken, uint256 amount)
        internal
        pure
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(lpToken);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IStaker.deposit.selector, pid, amount),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _convexGetReward(uint8 slotIndex) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IRewardContract.getReward.selector, address(protector)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
