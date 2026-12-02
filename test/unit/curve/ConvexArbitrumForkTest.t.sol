// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtectorExtension, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ICurveMetaRegistry} from "../../../src/interfaces/curve/ICurveMetaRegistry.sol";
import {IRewardContract} from "../../../src/interfaces/convex/IRewardContract.sol";
import {IStaker} from "../../../src/interfaces/convex/IStaker.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {CurveForkTestBase} from "./CurveForkTestBase.sol";

interface ICurveTwoCoinPool {
    function add_liquidity(uint256[2] calldata amounts, uint256 min_mint_amount) external returns (uint256);
}

/// @notice Arbitrum fork at a pinned block: the sidechain ConvexRewardPool of pid 7 (Curve USDC.e/USDT 2pool) against
///         the reward library's replay of its checkpoint. Feeds are Chainlink's on Arbitrum, the same as in
///         test/fuzz/readers/CurveConvexForkProperties.t.sol; protocol addresses from
///         ProtocolAddressesConfig.getArbitrumMainnetConfig().
contract ConvexArbitrumForkTest is CurveForkTestBase {
    uint256 internal constant FORK_BLOCK = 518_500_000;

    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant USDT = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;
    address internal constant USDC_E = 0xFF970A61A04b1cA14834A43f5dE4533eBDDB5CC8;
    address internal constant CRV = 0x11cDb42B0EB46D95f990BeDD4695A6e3fA034978;

    address internal constant WETH_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant USDC_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant USDT_FEED = 0x3f3f5dF88dC9F13eac63DF89EC16ef6e7E25DdE7;
    address internal constant USDC_E_FEED = 0x88AC7Bca36567525A866138F03a6F6844868E0Bc;
    address internal constant CRV_FEED = 0xaebDA2c976cfd1eE1977Eac079B4382acb849325;

    address internal constant CONVEX_CURVE_LP_TOKEN = 0x7f90122BF0700F9E7e1F688fe926940E8839F353;
    uint256 internal constant CONVEX_PID = 7;
    address internal constant CONVEX_REWARD_POOL = 0x971E732B5c91A59AEa8aa5B0c763E6d648362CF8;

    uint8 internal constant CURVE_INDEX = 1;
    uint8 internal constant CONVEX_DEPOSIT_INDEX = 33;
    uint8 internal constant CONVEX_REWARDS_INDEX = 65;

    address internal CONVEX_BOOSTER = ProtocolAddressesConfig.getArbitrumMainnetConfig().convexBooster;
    address internal CONVEX_META_REGISTRY = ProtocolAddressesConfig.getArbitrumMainnetConfig().convexMetaRegistry;
    address internal CURVE_STABLESWAP_NG_FACTORY =
        ProtocolAddressesConfig.getArbitrumMainnetConfig().curveStableswapNgFactory;

    address internal curvePool;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"), FORK_BLOCK);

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
        protector = new ProtectorV2(_buildConfig());
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");

        curvePool = ICurveMetaRegistry(CONVEX_META_REGISTRY).get_pool_from_lp_token(CONVEX_CURVE_LP_TOKEN);
        deal(USDC_E, address(protector), 10_000e6);
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(CURVE_INDEX, abi.encode(curvePool));
        actions[1] = _action(
            CURVE_INDEX,
            USDC_E,
            10_000e6,
            abi.encodeWithSelector(ICurveTwoCoinPool.add_liquidity.selector, [uint256(10_000e6), 0], uint256(0))
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");

        uint256 lpAmount = IERC20Extended(CONVEX_CURVE_LP_TOKEN).balanceOf(address(protector));
        actions = new ProtocolAction[](3);
        actions[0] = _activateContract(CONVEX_DEPOSIT_INDEX, abi.encode(CONVEX_PID));
        actions[1] = _activateContract(CONVEX_REWARDS_INDEX, abi.encode(CONVEX_REWARD_POOL));
        actions[2] = _action(
            CONVEX_DEPOSIT_INDEX,
            CONVEX_CURVE_LP_TOKEN,
            lpAmount,
            abi.encodeCall(IStaker.deposit, (CONVEX_PID, lpAmount))
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
    }

    function test_PerformMultipleActions_ClaimAfterTwoGaugeWeeksPaysExactlyTheReport() external {
        vm.warp(block.timestamp + 15 days);
        vm.roll(block.number + 1);
        (IERC20Extended[] memory tokens, uint256[] memory amounts,) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << CONVEX_REWARDS_INDEX));
        uint256[] memory balancesBefore = new uint256[](tokens.length);
        for (uint256 i; i < tokens.length; i++) {
            balancesBefore[i] = tokens[i].balanceOf(address(protector));
        }
        assertGt(tokens.length, 0, "nothing accrued, nothing to compare");

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _action(
            CONVEX_REWARDS_INDEX, address(0), 0, abi.encodeCall(IRewardContract.getReward, (address(protector)))
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");

        for (uint256 i; i < tokens.length; i++) {
            assertEq(tokens[i].balanceOf(address(protector)) - balancesBefore[i], amounts[i], tokens[i].symbol());
        }
    }

    function test_GetTokenBalances_StakedLpValuedLikeTheSameFreeLp() external view {
        uint256 staked = IERC20Extended(CONVEX_REWARD_POOL).balanceOf(address(protector));
        (IERC20Extended[] memory tokens, uint256[] memory amounts,) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << CONVEX_DEPOSIT_INDEX));
        uint256 totalSupply = IERC20Extended(CONVEX_CURVE_LP_TOKEN).totalSupply();
        uint256[8] memory poolBalances = ICurveMetaRegistry(CONVEX_META_REGISTRY).get_balances(curvePool);
        address[8] memory coins = ICurveMetaRegistry(CONVEX_META_REGISTRY).get_coins(curvePool);

        assertGt(staked, 0);
        for (uint256 i; i < tokens.length; i++) {
            for (uint256 c; c < 8; c++) {
                if (coins[c] != address(tokens[i])) continue;
                // both coins trade at $1, so the invariant split equals the pro-rata balance within the fee drift
                assertApproxEqRel(amounts[i], poolBalances[c] * staked / totalSupply, 0.01e18, tokens[i].symbol());
            }
        }
    }

    function _buildConfig() internal view returns (Config memory config) {
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(USDC);
        config.native_wrapper = IERC20Extended(WETH);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(USDC);
        config.action_lock_seconds = 1;
        config.accumulated_decrease_expiry_seconds = 1 days;
        config.accumulated_decrease_limit = 0.05e18;
        config.action_balance_delta_limit = 0.01e18;
        config.action_balance_rounding_limit = 0.001e18;
        config.max_mt_total_tvl = type(uint128).max;
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);

        address[2][5] memory tokens =
            [[WETH, WETH_FEED], [USDC, USDC_FEED], [USDT, USDT_FEED], [USDC_E, USDC_E_FEED], [CRV, CRV_FEED]];
        config.tokens = new TokenConfig[](tokens.length);
        for (uint256 i; i < tokens.length; i++) {
            config.tokens[i] = TokenConfig({
                token: IERC20Extended(tokens[i][0]),
                token_decimals: IERC20Extended(tokens[i][0]).decimals(),
                price_feed: IChainlinkAggregator(tokens[i][1]),
                heartbeat_minutes: type(uint16).max,
                feed_decimals: IChainlinkAggregator(tokens[i][1]).decimals(),
                is_usd_denominated: true,
                is_synthetic: false
            });
            for (uint256 j = i; j > 0 && config.tokens[j].token < config.tokens[j - 1].token; j--) {
                (config.tokens[j], config.tokens[j - 1]) = (config.tokens[j - 1], config.tokens[j]);
            }
        }
    }
}
