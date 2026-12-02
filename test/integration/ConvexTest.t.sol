// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ICCTPTokenMessengerV2, ICCTPMessageTransmitterV2} from "../../src/interfaces/circle/CCTPV2Interfaces.sol";
import {ICurveMetaRegistry} from "../../src/interfaces/curve/ICurveMetaRegistry.sol";
import {IRewardContract} from "../../src/interfaces/convex/IRewardContract.sol";
import {IRewardContractL1} from "../../src/interfaces/convex/IRewardContractL1.sol";
import {IStaker} from "../../src/interfaces/convex/IStaker.sol";
import {IStakerL1} from "../../src/interfaces/convex/IStakerL1.sol";
import {ProdReader2} from "../../src/protocolReaders/ProdReader2.sol";
import {ProtectorTestBase} from "../helpers/ProtectorTestBase.sol";

contract ConvexTest is ProtectorTestBase {
    enum ConvexTestNetwork {
        ARBITRUM,
        ETHEREUM
    }

    address internal constant ARB_WE_ETH = 0x35751007a407ca6FEFfE80b3cB397736D2cf4dbe;
    address internal constant ARB_WST_ETH = 0x5979D7b546E38E414F7E9822514be443A4800529;
    address internal constant ARB_WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant ARB_USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant ARB_R_ETH = 0xEC70Dcb4A1EFa46b8F2D97C310C9c4790ba5ffA8;
    address internal constant ARB_USDT = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;
    address internal constant ARB_B_USDE = 0xFF970A61A04b1cA14834A43f5dE4533eBDDB5CC8;
    address internal constant ARB_CRV = 0x11cDb42B0EB46D95f990BeDD4695A6e3fA034978;

    address internal constant ARB_WE_ETH_FEED = 0xE141425bc1594b8039De6390db1cDaf4397EA22b;
    address internal constant ARB_WST_ETH_FEED = 0xb523AE262D20A936BC152e6023996e46FDC2A95D;
    address internal constant ARB_WETH_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant ARB_USDC_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant ARB_R_ETH_FEED = 0xD6aB2298946840262FcC278fF31516D39fF611eF;
    address internal constant ARB_USDT_FEED = 0x3f3f5dF88dC9F13eac63DF89EC16ef6e7E25DdE7;
    address internal constant ARB_B_USDE_FEED = 0x88AC7Bca36567525A866138F03a6F6844868E0Bc;
    address internal constant ARB_CRV_FEED = 0xaebDA2c976cfd1eE1977Eac079B4382acb849325;
    uint256 internal constant ARB_CRV_EMISSION_BLOCK = 513320361;

    address internal constant ETH_WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address internal constant ETH_USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address internal constant ETH_USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;
    address internal constant ETH_DAI = 0x6B175474E89094C44Da98b954EedeAC495271d0F;
    address internal constant ETH_CRV = 0xD533a949740bb3306d119CC777fa900bA034cd52;

    address internal constant ETH_WETH_FEED = 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419;
    address internal constant ETH_USDC_FEED = 0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6;
    address internal constant ETH_USDT_FEED = 0x3E7d1eAB13ad0104d2750B8863b489D65364e32D;
    address internal constant ETH_DAI_FEED = 0xAed0c38402a5d19df6E4c03F4E2DceD6e29c1ee9;

    address internal ARB_CONVEX_BOOSTER = ProtocolAddressesConfig.getArbitrumMainnetConfig().convexBooster;
    address internal ARB_CONVEX_META_REGISTRY = ProtocolAddressesConfig.getArbitrumMainnetConfig().convexMetaRegistry;
    address internal ARB_CURVE_STABLESWAP_NG_FACTORY =
        ProtocolAddressesConfig.getArbitrumMainnetConfig().curveStableswapNgFactory;
    address internal constant ARB_CONVEX_REWARD_POOL = 0x971E732B5c91A59AEa8aa5B0c763E6d648362CF8;
    address internal constant ARB_CONVEX_CURVE_LP_TOKEN = 0x7f90122BF0700F9E7e1F688fe926940E8839F353;
    uint256 internal constant ARB_CONVEX_PID = 7;

    address internal ETH_CONVEX_BOOSTER = ProtocolAddressesConfig.getEthereumMainnetConfig().convexBooster;
    address internal ETH_CONVEX_META_REGISTRY = ProtocolAddressesConfig.getEthereumMainnetConfig().convexMetaRegistry;
    address internal ETH_CURVE_STABLESWAP_NG_FACTORY =
        ProtocolAddressesConfig.getEthereumMainnetConfig().curveStableswapNgFactory;
    address internal constant ETH_CONVEX_REWARD_POOL = 0x689440f2Ff927E1f24c72F1087E1FAF471eCe1c8;
    address internal constant ETH_CONVEX_CURVE_LP_TOKEN = 0x6c3F90f043a72FA612cbac8115EE7e52BDe6E490;
    uint256 internal constant ETH_CONVEX_PID = 9;

    uint8 internal constant ARB_USDT_INDEX = 6;
    uint8 internal constant ARB_B_USDE_INDEX = 7;
    uint8 internal constant ETH_DAI_INDEX = 0;
    uint8 internal constant ETH_USDT_INDEX = 3;

    uint8 internal constant CURVE_POOL_INDEX = 9;
    uint8 internal constant CONVEX_DEPOSIT_INDEX = 41;
    uint8 internal constant CONVEX_REWARDS_INDEX = 73;

    bytes4 internal constant CURVE_ADD_LIQUIDITY_TWO_SELECTOR = bytes4(keccak256("add_liquidity(uint256[2],uint256)"));
    bytes4 internal constant CURVE_ADD_LIQUIDITY_THREE_SELECTOR = bytes4(keccak256("add_liquidity(uint256[3],uint256)"));

    ProdReader2 internal reader;

    function test_PerformMultipleActions_ConvexStake() external {
        uint256 curveAmount = 100 * 1e6;

        _setupProtector(ConvexTestNetwork.ARBITRUM);
        deal(ARB_B_USDE, address(protector), curveAmount);
        address curvePool = ICurveMetaRegistry(ARB_CONVEX_META_REGISTRY).get_pool_from_lp_token(ARB_CONVEX_CURVE_LP_TOKEN);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](3);
        prepareActions[0] = _activateContract(CURVE_POOL_INDEX, abi.encode(curvePool));
        prepareActions[1] = _curveAddLiquidityTwo(CURVE_POOL_INDEX, [ARB_B_USDE, ARB_USDT], [curveAmount, 0]);
        prepareActions[2] = _activateContract(CONVEX_DEPOSIT_INDEX, abi.encode(ARB_CONVEX_PID));
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        uint256 assets = IERC20Extended(ARB_CONVEX_CURVE_LP_TOKEN).balanceOf(address(protector));
        assertGt(assets, 0);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _convexStake(CONVEX_DEPOSIT_INDEX, ARB_CONVEX_PID, ARB_CONVEX_CURVE_LP_TOKEN, assets);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(ARB_CONVEX_CURVE_LP_TOKEN).balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(ARB_CONVEX_CURVE_LP_TOKEN).allowance(address(protector), ARB_CONVEX_BOOSTER), 0);
        assertEq(IERC20Extended(ARB_CONVEX_REWARD_POOL).balanceOf(address(protector)), assets);

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, _getActiveContractFlags());
        assertGt(_getNetProtocolBalance(tokens, amounts, isDebt, ARB_B_USDE_INDEX), 0);
        assertGt(_getNetProtocolBalance(tokens, amounts, isDebt, ARB_USDT_INDEX), 0);
    }

    function test_PerformMultipleActions_ConvexUnstake() external {
        uint256 curveAmount = 100 * 1e6;

        _setupProtector(ConvexTestNetwork.ARBITRUM);
        deal(ARB_B_USDE, address(protector), curveAmount);
        address curvePool = ICurveMetaRegistry(ARB_CONVEX_META_REGISTRY).get_pool_from_lp_token(ARB_CONVEX_CURVE_LP_TOKEN);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](3);
        prepareActions[0] = _activateContract(CURVE_POOL_INDEX, abi.encode(curvePool));
        prepareActions[1] = _curveAddLiquidityTwo(CURVE_POOL_INDEX, [ARB_B_USDE, ARB_USDT], [curveAmount, 0]);
        prepareActions[2] = _activateContract(CONVEX_DEPOSIT_INDEX, abi.encode(ARB_CONVEX_PID));
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        uint256 assets = IERC20Extended(ARB_CONVEX_CURVE_LP_TOKEN).balanceOf(address(protector));
        ProtocolAction[] memory stakeActions = new ProtocolAction[](1);
        stakeActions[0] = _convexStake(CONVEX_DEPOSIT_INDEX, ARB_CONVEX_PID, ARB_CONVEX_CURVE_LP_TOKEN, assets);
        vm.prank(PILOT);
        protector.performMultipleActions(stakeActions, new bytes(0));

        uint256 stakedBefore = IERC20Extended(ARB_CONVEX_REWARD_POOL).balanceOf(address(protector));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _convexUnstake(CONVEX_DEPOSIT_INDEX, assets / 2);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertApproxEqAbs(
            IERC20Extended(ARB_CONVEX_REWARD_POOL).balanceOf(address(protector)), stakedBefore - assets / 2, 1
        );
        assertGe(IERC20Extended(ARB_CONVEX_CURVE_LP_TOKEN).balanceOf(address(protector)), assets / 2);
    }

    function test_PerformMultipleActions_ConvexUnstakeAll() external {
        uint256 curveAmount = 100 * 1e6;

        _setupProtector(ConvexTestNetwork.ARBITRUM);
        deal(ARB_B_USDE, address(protector), curveAmount);
        address curvePool = ICurveMetaRegistry(ARB_CONVEX_META_REGISTRY).get_pool_from_lp_token(ARB_CONVEX_CURVE_LP_TOKEN);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](3);
        prepareActions[0] = _activateContract(CURVE_POOL_INDEX, abi.encode(curvePool));
        prepareActions[1] = _curveAddLiquidityTwo(CURVE_POOL_INDEX, [ARB_B_USDE, ARB_USDT], [curveAmount, 0]);
        prepareActions[2] = _activateContract(CONVEX_DEPOSIT_INDEX, abi.encode(ARB_CONVEX_PID));
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        uint256 assets = IERC20Extended(ARB_CONVEX_CURVE_LP_TOKEN).balanceOf(address(protector));
        ProtocolAction[] memory stakeActions = new ProtocolAction[](1);
        stakeActions[0] = _convexStake(CONVEX_DEPOSIT_INDEX, ARB_CONVEX_PID, ARB_CONVEX_CURVE_LP_TOKEN, assets);
        vm.prank(PILOT);
        protector.performMultipleActions(stakeActions, new bytes(0));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _convexUnstakeAll(CONVEX_DEPOSIT_INDEX);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(ARB_CONVEX_REWARD_POOL).balanceOf(address(protector)), 0);
        assertGe(IERC20Extended(ARB_CONVEX_CURVE_LP_TOKEN).balanceOf(address(protector)), assets);
    }

    function test_PerformMultipleActions_ConvexClaimRewards() external {
        uint256 curveAmount = 100 * 1e6;

        // Pinned: CRV emission of the pid 7 Curve gauge (0xCE5F...Af6f) is zero from week 2966 (05.11.2026).
        // Block 513320361 (09.10.2026 21:30 UTC) is in week 2962; the 14-day warp ends in week 2964, and
        // inflation_rate is non-zero for weeks 2962-2964 (1431180, 1142724, 724499).
        _setupProtector(ConvexTestNetwork.ARBITRUM, ARB_CRV_EMISSION_BLOCK);
        deal(ARB_B_USDE, address(protector), curveAmount);
        address curvePool = ICurveMetaRegistry(ARB_CONVEX_META_REGISTRY).get_pool_from_lp_token(ARB_CONVEX_CURVE_LP_TOKEN);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](4);
        prepareActions[0] = _activateContract(CURVE_POOL_INDEX, abi.encode(curvePool));
        prepareActions[1] = _curveAddLiquidityTwo(CURVE_POOL_INDEX, [ARB_B_USDE, ARB_USDT], [curveAmount, 0]);
        prepareActions[2] = _activateContract(CONVEX_DEPOSIT_INDEX, abi.encode(ARB_CONVEX_PID));
        prepareActions[3] = _activateContract(CONVEX_REWARDS_INDEX, abi.encode(ARB_CONVEX_REWARD_POOL));
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        uint256 assets = IERC20Extended(ARB_CONVEX_CURVE_LP_TOKEN).balanceOf(address(protector));
        ProtocolAction[] memory stakeActions = new ProtocolAction[](1);
        stakeActions[0] = _convexStake(CONVEX_DEPOSIT_INDEX, ARB_CONVEX_PID, ARB_CONVEX_CURVE_LP_TOKEN, assets);
        vm.prank(PILOT);
        protector.performMultipleActions(stakeActions, new bytes(0));

        vm.warp(block.timestamp + 14 days);
        uint256 crvBefore = IERC20Extended(ARB_CRV).balanceOf(address(protector));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _convexClaimRewards(CONVEX_REWARDS_INDEX);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertGt(IERC20Extended(ARB_CRV).balanceOf(address(protector)), crvBefore);
    }

    function test_PerformMultipleActions_ConvexStakeEthereum() external {
        uint256 curveAmount = 100 * 1e18;

        _setupProtector(ConvexTestNetwork.ETHEREUM);
        deal(ETH_DAI, address(protector), curveAmount);
        address curvePool = ICurveMetaRegistry(ETH_CONVEX_META_REGISTRY).get_pool_from_lp_token(ETH_CONVEX_CURVE_LP_TOKEN);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](3);
        prepareActions[0] = _activateContract(CURVE_POOL_INDEX, abi.encode(curvePool));
        prepareActions[1] =
            _curveAddLiquidityThree(CURVE_POOL_INDEX, [ETH_DAI, ETH_USDC, ETH_USDT], [curveAmount, 0, 0]);
        prepareActions[2] = _activateContract(CONVEX_DEPOSIT_INDEX, abi.encode(ETH_CONVEX_PID));
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        uint256 assets = IERC20Extended(ETH_CONVEX_CURVE_LP_TOKEN).balanceOf(address(protector));
        assertGt(assets, 0);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _convexStakeEthereum(CONVEX_DEPOSIT_INDEX, ETH_CONVEX_PID, ETH_CONVEX_CURVE_LP_TOKEN, assets);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(ETH_CONVEX_CURVE_LP_TOKEN).balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(ETH_CONVEX_CURVE_LP_TOKEN).allowance(address(protector), ETH_CONVEX_BOOSTER), 0);
        assertEq(IERC20Extended(ETH_CONVEX_REWARD_POOL).balanceOf(address(protector)), assets);

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, _getActiveContractFlags());
        assertGt(_getNetProtocolBalance(tokens, amounts, isDebt, ETH_DAI_INDEX), 0);
        assertGt(_getNetProtocolBalance(tokens, amounts, isDebt, ETH_USDT_INDEX), 0);
    }

    function test_PerformMultipleActions_ConvexUnstakeEthereum() external {
        uint256 curveAmount = 100 * 1e18;

        _setupProtector(ConvexTestNetwork.ETHEREUM);
        deal(ETH_DAI, address(protector), curveAmount);
        address curvePool = ICurveMetaRegistry(ETH_CONVEX_META_REGISTRY).get_pool_from_lp_token(ETH_CONVEX_CURVE_LP_TOKEN);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](3);
        prepareActions[0] = _activateContract(CURVE_POOL_INDEX, abi.encode(curvePool));
        prepareActions[1] =
            _curveAddLiquidityThree(CURVE_POOL_INDEX, [ETH_DAI, ETH_USDC, ETH_USDT], [curveAmount, 0, 0]);
        prepareActions[2] = _activateContract(CONVEX_DEPOSIT_INDEX, abi.encode(ETH_CONVEX_PID));
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        uint256 assets = IERC20Extended(ETH_CONVEX_CURVE_LP_TOKEN).balanceOf(address(protector));
        ProtocolAction[] memory stakeActions = new ProtocolAction[](1);
        stakeActions[0] = _convexStakeEthereum(CONVEX_DEPOSIT_INDEX, ETH_CONVEX_PID, ETH_CONVEX_CURVE_LP_TOKEN, assets);
        vm.prank(PILOT);
        protector.performMultipleActions(stakeActions, new bytes(0));

        uint256 stakedBefore = IERC20Extended(ETH_CONVEX_REWARD_POOL).balanceOf(address(protector));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _convexUnstakeEthereum(CONVEX_DEPOSIT_INDEX, assets / 2);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertApproxEqAbs(
            IERC20Extended(ETH_CONVEX_REWARD_POOL).balanceOf(address(protector)), stakedBefore - assets / 2, 1
        );
        assertGe(IERC20Extended(ETH_CONVEX_CURVE_LP_TOKEN).balanceOf(address(protector)), assets / 2);
    }

    function test_PerformMultipleActions_ConvexUnstakeAllEthereum() external {
        uint256 curveAmount = 100 * 1e18;

        _setupProtector(ConvexTestNetwork.ETHEREUM);
        deal(ETH_DAI, address(protector), curveAmount);
        address curvePool = ICurveMetaRegistry(ETH_CONVEX_META_REGISTRY).get_pool_from_lp_token(ETH_CONVEX_CURVE_LP_TOKEN);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](3);
        prepareActions[0] = _activateContract(CURVE_POOL_INDEX, abi.encode(curvePool));
        prepareActions[1] =
            _curveAddLiquidityThree(CURVE_POOL_INDEX, [ETH_DAI, ETH_USDC, ETH_USDT], [curveAmount, 0, 0]);
        prepareActions[2] = _activateContract(CONVEX_DEPOSIT_INDEX, abi.encode(ETH_CONVEX_PID));
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        uint256 assets = IERC20Extended(ETH_CONVEX_CURVE_LP_TOKEN).balanceOf(address(protector));
        ProtocolAction[] memory stakeActions = new ProtocolAction[](1);
        stakeActions[0] = _convexStakeEthereum(CONVEX_DEPOSIT_INDEX, ETH_CONVEX_PID, ETH_CONVEX_CURVE_LP_TOKEN, assets);
        vm.prank(PILOT);
        protector.performMultipleActions(stakeActions, new bytes(0));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _convexUnstakeAllEthereum(CONVEX_DEPOSIT_INDEX);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(ETH_CONVEX_REWARD_POOL).balanceOf(address(protector)), 0);
        assertGe(IERC20Extended(ETH_CONVEX_CURVE_LP_TOKEN).balanceOf(address(protector)), assets);
    }

    function test_PerformMultipleActions_ConvexClaimRewardsEthereum() external {
        uint256 curveAmount = 100 * 1e18;

        _setupProtector(ConvexTestNetwork.ETHEREUM);
        deal(ETH_DAI, address(protector), curveAmount);
        address curvePool = ICurveMetaRegistry(ETH_CONVEX_META_REGISTRY).get_pool_from_lp_token(ETH_CONVEX_CURVE_LP_TOKEN);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](4);
        prepareActions[0] = _activateContract(CURVE_POOL_INDEX, abi.encode(curvePool));
        prepareActions[1] =
            _curveAddLiquidityThree(CURVE_POOL_INDEX, [ETH_DAI, ETH_USDC, ETH_USDT], [curveAmount, 0, 0]);
        prepareActions[2] = _activateContract(CONVEX_DEPOSIT_INDEX, abi.encode(ETH_CONVEX_PID));
        prepareActions[3] = _activateContract(CONVEX_REWARDS_INDEX, abi.encode(ETH_CONVEX_REWARD_POOL));
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        uint256 assets = IERC20Extended(ETH_CONVEX_CURVE_LP_TOKEN).balanceOf(address(protector));
        ProtocolAction[] memory stakeActions = new ProtocolAction[](1);
        stakeActions[0] = _convexStakeEthereum(CONVEX_DEPOSIT_INDEX, ETH_CONVEX_PID, ETH_CONVEX_CURVE_LP_TOKEN, assets);
        vm.prank(PILOT);
        protector.performMultipleActions(stakeActions, new bytes(0));

        vm.warp(block.timestamp + 14 days);
        uint256 crvBefore = IERC20Extended(ETH_CRV).balanceOf(address(protector));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _convexClaimRewardsEthereum(CONVEX_REWARDS_INDEX);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertGe(IERC20Extended(ETH_CRV).balanceOf(address(protector)), crvBefore);
    }

    function _setupProtector(ConvexTestNetwork network) internal {
        _setupProtector(network, 0);
    }

    /// @param arbitrumForkBlock Arbitrum fork block, 0 = the latest block. Ignored for Ethereum.
    function _setupProtector(ConvexTestNetwork network, uint256 arbitrumForkBlock) internal {
        Config memory config;
        if (network == ConvexTestNetwork.ARBITRUM) {
            if (arbitrumForkBlock == 0) {
                vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"));
            } else {
                vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"), arbitrumForkBlock);
            }
            _deployReader(ARB_CONVEX_META_REGISTRY, ARB_CURVE_STABLESWAP_NG_FACTORY, ARB_CONVEX_BOOSTER);
            config = _buildArbitrumConfig();
        } else {
            vm.createSelectFork(vm.envString("ALCHEMY_ETHEREUM_URL"));
            _deployReader(ETH_CONVEX_META_REGISTRY, ETH_CURVE_STABLESWAP_NG_FACTORY, ETH_CONVEX_BOOSTER);
            config = _buildEthereumConfig();
        }

        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);
    }

    function _deployReader(address convexMetaRegistry, address curveStableswapNgFactory, address convexBooster)
        internal
    {
        reader = new ProdReader2(
            convexMetaRegistry,
            curveStableswapNgFactory,
            convexMetaRegistry,
            convexBooster,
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
    }

    function _buildArbitrumConfig() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(ARB_WST_ETH);
        config.tokens = new TokenConfig[](8);
        config.tokens[0] = _buildTokenConfig(ARB_CRV, ARB_CRV_FEED, true);
        config.tokens[1] = _buildTokenConfig(ARB_WE_ETH, ARB_WE_ETH_FEED, false);
        config.tokens[2] = _buildTokenConfig(ARB_WST_ETH, ARB_WST_ETH_FEED, false);
        config.tokens[3] = _buildTokenConfig(ARB_WETH, ARB_WETH_FEED, true);
        config.tokens[4] = _buildTokenConfig(ARB_USDC, ARB_USDC_FEED, true);
        config.tokens[5] = _buildTokenConfig(ARB_R_ETH, ARB_R_ETH_FEED, false);
        config.tokens[6] = _buildTokenConfig(ARB_USDT, ARB_USDT_FEED, true);
        config.tokens[7] = _buildTokenConfig(ARB_B_USDE, ARB_B_USDE_FEED, true);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.native_wrapper = IERC20Extended(ARB_WETH);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(ARB_USDC);
    }

    function _applyEthereumRiskLimits(Config memory config) internal pure {
        config.accumulated_decrease_limit = 5e16;
        config.action_balance_delta_limit = 1e16;
        config.action_balance_rounding_limit = 1e15;
    }

    function _buildEthereumConfig() internal view returns (Config memory config) {
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(ETH_WETH);

        config.whitelist_enabled = false;
        config.accumulated_decrease_expiry_seconds = 1 days;
        _applyEthereumRiskLimits(config);
        config.max_mt_total_tvl = 100000 ether;

        config.hwm_fee_proportion = 5000;
        config.hwm_fee = 1500;
        config.exit_fee = 10;
        config.entry_fee = 0;
        config.regular_hwm_fee_cooldown_seconds = 30 days;

        config.tokens = new TokenConfig[](4);
        config.tokens[0] = _buildTokenConfig(ETH_DAI, ETH_DAI_FEED, true);
        config.tokens[1] = _buildTokenConfig(ETH_USDC, ETH_USDC_FEED, true);
        config.tokens[2] = _buildTokenConfig(ETH_WETH, ETH_WETH_FEED, true);
        config.tokens[3] = _buildTokenConfig(ETH_USDT, ETH_USDT_FEED, true);

        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);

        config.native_wrapper = IERC20Extended(ETH_WETH);
        config.weth = config.native_wrapper;
        config.sequencer_feed_address = IChainlinkAggregator(address(0));
        config.usdc = IERC20Extended(ETH_USDC);
        config.cctp_domain = 0;
        config.cctp_token_messenger = ICCTPTokenMessengerV2(address(0));
        config.cctp_message_transmitter = ICCTPMessageTransmitterV2(address(0));
    }

    function _buildTokenConfig(address token, address priceFeed, bool isUsdDenominated)
        internal
        view
        returns (TokenConfig memory)
    {
        return TokenConfig({
            token: IERC20Extended(token),
            token_decimals: IERC20Extended(token).decimals(),
            price_feed: IChainlinkAggregator(priceFeed),
            heartbeat_minutes: type(uint16).max,
            feed_decimals: IChainlinkAggregator(priceFeed).decimals(),
            is_usd_denominated: isUsdDenominated,
            is_synthetic: false
        });
    }

    // --- Curve actions ---

    function _curveAddLiquidityTwo(uint8 slotIndex, address[2] memory tokens, uint256[2] memory amounts)
        internal
        pure
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](2);
        uint256[] memory approvedAmounts = new uint256[](2);
        for (uint256 i; i < 2; i++) {
            approvedTokens[i] = IERC20Extended(tokens[i]);
            approvedAmounts[i] = amounts[i];
        }

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(CURVE_ADD_LIQUIDITY_TWO_SELECTOR, amounts, uint256(0)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _curveAddLiquidityThree(uint8 slotIndex, address[3] memory tokens, uint256[3] memory amounts)
        internal
        pure
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](3);
        uint256[] memory approvedAmounts = new uint256[](3);
        for (uint256 i; i < 3; i++) {
            approvedTokens[i] = IERC20Extended(tokens[i]);
            approvedAmounts[i] = amounts[i];
        }

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(CURVE_ADD_LIQUIDITY_THREE_SELECTOR, amounts, uint256(0)),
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

    function _convexStakeEthereum(uint8 slotIndex, uint256 pid, address lpToken, uint256 amount)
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
            data: abi.encodeWithSelector(IStakerL1.deposit.selector, pid, amount, true),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _convexUnstake(uint8 slotIndex, uint256 amount) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IRewardContract.withdraw.selector, amount, false),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _convexUnstakeEthereum(uint8 slotIndex, uint256 amount) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IRewardContractL1.withdrawAndUnwrap.selector, amount, false),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _convexUnstakeAll(uint8 slotIndex) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IRewardContract.withdrawAll.selector, false),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _convexUnstakeAllEthereum(uint8 slotIndex) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IRewardContractL1.withdrawAllAndUnwrap.selector, false),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _convexClaimRewards(uint8 slotIndex) internal view returns (ProtocolAction memory) {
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

    function _convexClaimRewardsEthereum(uint8 slotIndex) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IRewardContractL1.getReward.selector, address(protector), true),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
