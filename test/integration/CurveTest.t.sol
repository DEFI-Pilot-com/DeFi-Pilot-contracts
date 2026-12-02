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
import {ProdReader2} from "../../src/protocolReaders/ProdReader2.sol";
import {ProtectorTestBase} from "../helpers/ProtectorTestBase.sol";

contract CurveTest is ProtectorTestBase {
    enum CurveTestNetwork {
        ARBITRUM,
        ETHEREUM
    }

    address internal constant ARB_WBTC = 0x2f2a2543B76A4166549F7aaB2e75Bef0aefC5B0f;
    address internal constant ARB_WEETH = 0x35751007a407ca6FEFfE80b3cB397736D2cf4dbe;
    address internal constant ARB_CRVUSD = 0x498Bf2B1e120FeD3ad3D42EA2165E9b73f99C1e5;
    address internal constant ARB_WST_ETH = 0x5979D7b546E38E414F7E9822514be443A4800529;
    address internal constant ARB_USDE = 0x5d3a1Ff2b6BAb83b63cd9AD0787074081a52ef34;
    address internal constant ARB_TBTC = 0x6c84a8f1c29108F47a79964b5Fe888D4f4D0dE40;
    address internal constant ARB_WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant ARB_USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant ARB_RETH = 0xEC70Dcb4A1EFa46b8F2D97C310C9c4790ba5ffA8;
    address internal constant ARB_USDT = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;
    address internal constant ARB_USDC_E = 0xFF970A61A04b1cA14834A43f5dE4533eBDDB5CC8;

    // WBTC, tBTC and crvUSD feeds: test/fork/curve/CurveForkBase.sol (Chainlink RDD for Arbitrum)
    address internal constant ARB_WBTC_FEED = 0xd0C7101eACbB49F3deCcCc166d238410D6D46d57;
    address internal constant ARB_WEETH_FEED = 0xE141425bc1594b8039De6390db1cDaf4397EA22b;
    address internal constant ARB_CRVUSD_FEED = 0x0a32255dd4BB6177C994bAAc73E0606fDD568f66;
    address internal constant ARB_WST_ETH_FEED = 0xb523AE262D20A936BC152e6023996e46FDC2A95D;
    address internal constant ARB_USDE_FEED = 0x88AC7Bca36567525A866138F03a6F6844868E0Bc;
    address internal constant ARB_TBTC_FEED = 0xE808488e8627F6531bA79a13A9E0271B39abEb1C;
    address internal constant ARB_WETH_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant ARB_USDC_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant ARB_RETH_FEED = 0xD6aB2298946840262FcC278fF31516D39fF611eF;
    address internal constant ARB_USDT_FEED = 0x3f3f5dF88dC9F13eac63DF89EC16ef6e7E25DdE7;

    address internal constant ETH_A_USDT = 0x3Ed3B47Dd13EC9a98b44e6204A523E766B225811;
    address internal constant ETH_A_DAI = 0x028171bCA77440897B824Ca71D1c56caC55b68A3;
    address internal constant ETH_WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;
    address internal constant ETH_STETH = 0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84;
    address internal constant ETH_A_USDC = 0xBcca60bB61934080951369a648Fb03DF4F96263C;
    address internal constant ETH_DAI = 0x6B175474E89094C44Da98b954EedeAC495271d0F;
    address internal constant ETH_USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address internal constant ETH_WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address internal constant ETH_USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;

    address internal constant ETH_WBTC_FEED = 0xF4030086522a5bEEa4988F8cA5B36dbC97BeE88c;
    address internal constant ETH_DAI_FEED = 0xAed0c38402a5d19df6E4c03F4E2DceD6e29c1ee9;
    address internal constant ETH_USDC_FEED = 0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6;
    // stETH/USD: test/fork/curve/CurveForkBase.sol (Chainlink RDD for Ethereum)
    address internal constant ETH_STETH_FEED = 0xCfE54B5cD566aB89272946F602D76Ea879CAb4a8;
    address internal constant ETH_WETH_FEED = 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419;
    address internal constant ETH_USDT_FEED = 0x3E7d1eAB13ad0104d2750B8863b489D65364e32D;

    address internal ARB_CURVE_META_REGISTRY = ProtocolAddressesConfig.getArbitrumMainnetConfig().curveMetaRegistry;
    address internal ETH_CURVE_META_REGISTRY = ProtocolAddressesConfig.getEthereumMainnetConfig().curveMetaRegistry;
    address internal ARB_CURVE_STABLESWAP_NG_FACTORY =
        ProtocolAddressesConfig.getArbitrumMainnetConfig().curveStableswapNgFactory;
    address internal ETH_CURVE_STABLESWAP_NG_FACTORY =
        ProtocolAddressesConfig.getEthereumMainnetConfig().curveStableswapNgFactory;

    // Pools of the reader's allow list (CurveLpValuation.allowedPools); coins read on chain 20.11.2026
    // old 2pool, USDC.e/USDT0, add_liquidity(uint256[2],uint256), the pool is its own LP
    address internal constant ARB_TWO_POOL = 0x7f90122BF0700F9E7e1F688fe926940E8839F353;
    // StableSwap NG, WBTC/tBTC, dynamic arrays
    address internal constant ARB_BTC_NG_POOL = 0x186cF879186986A20aADFb7eAD50e3C20cb26CeC;
    // tricrypto NG, crvUSD/WBTC/WETH, add_liquidity(uint256[3],uint256,bool use_eth)
    address internal constant ARB_TRICRYPTO_CRVUSD_POOL = 0x82670f35306253222F8a165869B28c64739ac62e;
    // factory plain pool, ETH/stETH, native ETH is coin 0, payable add_liquidity(uint256[2],uint256)
    address internal constant ETH_STETH_POOL = 0x21E27a5E5513D6e65C4f830167390997aA84843a;
    address internal constant ETH_THREE_POOL = 0xbEbc44782C7dB0a1A60Cb6fe97d0b483032FF1C7;

    uint8 internal constant ARB_TWO_POOL_INDEX = 9;
    uint8 internal constant ARB_BTC_NG_POOL_INDEX = 10;
    uint8 internal constant ARB_TRICRYPTO_CRVUSD_POOL_INDEX = 13;
    uint8 internal constant ETH_STETH_POOL_INDEX = 9;
    uint8 internal constant ETH_THREE_POOL_INDEX = 9;
    uint256 internal constant CURVE_TEST_ACTION_BALANCE_DELTA_LIMIT = 5e16;

    bytes4 internal constant CURVE_ADD_LIQUIDITY_DYNAMIC_SELECTOR =
        bytes4(keccak256("add_liquidity(uint256[],uint256)"));
    bytes4 internal constant CURVE_REMOVE_LIQUIDITY_DYNAMIC_SELECTOR =
        bytes4(keccak256("remove_liquidity(uint256,uint256[])"));
    bytes4 internal constant CURVE_ADD_LIQUIDITY_TWO_SELECTOR = bytes4(keccak256("add_liquidity(uint256[2],uint256)"));
    bytes4 internal constant CURVE_REMOVE_LIQUIDITY_TWO_SELECTOR =
        bytes4(keccak256("remove_liquidity(uint256,uint256[2])"));
    bytes4 internal constant CURVE_ADD_LIQUIDITY_THREE_SELECTOR = bytes4(keccak256("add_liquidity(uint256[3],uint256)"));
    bytes4 internal constant CURVE_ADD_LIQUIDITY_THREE_USE_ETH_SELECTOR =
        bytes4(keccak256("add_liquidity(uint256[3],uint256,bool)"));
    bytes4 internal constant CURVE_REMOVE_LIQUIDITY_THREE_USE_ETH_SELECTOR =
        bytes4(keccak256("remove_liquidity(uint256,uint256[3],bool)"));
    bytes4 internal constant CURVE_ADD_LIQUIDITY_FOUR_SELECTOR = bytes4(keccak256("add_liquidity(uint256[4],uint256)"));
    bytes4 internal constant CURVE_REMOVE_LIQUIDITY_FOUR_SELECTOR =
        bytes4(keccak256("remove_liquidity(uint256,uint256[4])"));

    ProdReader2 internal reader;

    function test_PerformMultipleActions_CurveAddLiquidityTwo() external {
        uint256 amount = 100 * 1e6;

        _setupProtectorWithMainToken(ARB_WST_ETH, CurveTestNetwork.ARBITRUM);
        deal(ARB_USDC_E, address(protector), amount);
        deal(ARB_USDT, address(protector), amount);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(ARB_TWO_POOL_INDEX, abi.encode(ARB_TWO_POOL));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _curveAddLiquidityTwo(ARB_TWO_POOL_INDEX, [ARB_USDC_E, ARB_USDT], [amount, amount]);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        IERC20Extended lpToken =
            IERC20Extended(ICurveMetaRegistry(ARB_CURVE_META_REGISTRY).get_lp_token(ARB_TWO_POOL));
        assertGt(lpToken.balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(ARB_USDC_E).allowance(address(protector), ARB_TWO_POOL), 0);
        assertEq(IERC20Extended(ARB_USDT).allowance(address(protector), ARB_TWO_POOL), 0);
    }

    function test_PerformMultipleActions_CurveRemoveLiquidityTwo() external {
        uint256 amount = 100 * 1e6;

        _setupProtectorWithMainToken(ARB_WST_ETH, CurveTestNetwork.ARBITRUM);
        deal(ARB_USDC_E, address(protector), amount);
        deal(ARB_USDT, address(protector), amount);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](2);
        prepareActions[0] = _activateContract(ARB_TWO_POOL_INDEX, abi.encode(ARB_TWO_POOL));
        prepareActions[1] = _curveAddLiquidityTwo(ARB_TWO_POOL_INDEX, [ARB_USDC_E, ARB_USDT], [amount, amount]);
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        IERC20Extended lpToken =
            IERC20Extended(ICurveMetaRegistry(ARB_CURVE_META_REGISTRY).get_lp_token(ARB_TWO_POOL));
        uint256 lpBalance = lpToken.balanceOf(address(protector));
        uint256 lpToBurn = lpBalance / 2;

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _curveRemoveLiquidityTwo(ARB_TWO_POOL_INDEX, lpToBurn);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(lpToken.balanceOf(address(protector)), lpBalance - lpToBurn);
        assertGt(
            IERC20Extended(ARB_USDC_E).balanceOf(address(protector))
                + IERC20Extended(ARB_USDT).balanceOf(address(protector)),
            0
        );
    }

    function test_PerformMultipleActions_CurveRemoveLiquidityTwoMax() external {
        uint256 amount = 100 * 1e6;

        _setupProtectorWithMainToken(ARB_WST_ETH, CurveTestNetwork.ARBITRUM);
        deal(ARB_USDC_E, address(protector), amount);
        deal(ARB_USDT, address(protector), amount);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](2);
        prepareActions[0] = _activateContract(ARB_TWO_POOL_INDEX, abi.encode(ARB_TWO_POOL));
        prepareActions[1] = _curveAddLiquidityTwo(ARB_TWO_POOL_INDEX, [ARB_USDC_E, ARB_USDT], [amount, amount]);
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        IERC20Extended lpToken =
            IERC20Extended(ICurveMetaRegistry(ARB_CURVE_META_REGISTRY).get_lp_token(ARB_TWO_POOL));
        uint256 lpToBurn = lpToken.balanceOf(address(protector));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _curveRemoveLiquidityTwo(ARB_TWO_POOL_INDEX, lpToBurn);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(lpToken.balanceOf(address(protector)), 0);
        assertGt(
            IERC20Extended(ARB_USDC_E).balanceOf(address(protector))
                + IERC20Extended(ARB_USDT).balanceOf(address(protector)),
            0
        );
    }

    function test_PerformMultipleActions_CurveAddLiquidityDynamic() external {
        uint256 amount8 = 100_000;
        uint256 amount18 = amount8 * 1e10;

        _setupProtectorWithMainToken(ARB_WST_ETH, CurveTestNetwork.ARBITRUM);
        deal(ARB_WBTC, address(protector), amount8);
        deal(ARB_TBTC, address(protector), amount18);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(ARB_BTC_NG_POOL_INDEX, abi.encode(ARB_BTC_NG_POOL));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        address[] memory tokens = new address[](2);
        tokens[0] = ARB_WBTC;
        tokens[1] = ARB_TBTC;
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = amount8;
        amounts[1] = amount18;

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _curveAddLiquidityDynamic(ARB_BTC_NG_POOL_INDEX, tokens, amounts);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        IERC20Extended lpToken =
            IERC20Extended(ICurveMetaRegistry(ARB_CURVE_META_REGISTRY).get_lp_token(ARB_BTC_NG_POOL));
        assertGt(lpToken.balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(ARB_WBTC).allowance(address(protector), ARB_BTC_NG_POOL), 0);
        assertEq(IERC20Extended(ARB_TBTC).allowance(address(protector), ARB_BTC_NG_POOL), 0);
    }

    function test_PerformMultipleActions_CurveRemoveLiquidityDynamic() external {
        uint256 amount8 = 100_000;
        uint256 amount18 = amount8 * 1e10;

        _setupProtectorWithMainToken(ARB_WST_ETH, CurveTestNetwork.ARBITRUM);
        deal(ARB_WBTC, address(protector), amount8);
        deal(ARB_TBTC, address(protector), amount18);

        address[] memory tokens = new address[](2);
        tokens[0] = ARB_WBTC;
        tokens[1] = ARB_TBTC;
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = amount8;
        amounts[1] = amount18;

        ProtocolAction[] memory prepareActions = new ProtocolAction[](2);
        prepareActions[0] = _activateContract(ARB_BTC_NG_POOL_INDEX, abi.encode(ARB_BTC_NG_POOL));
        prepareActions[1] = _curveAddLiquidityDynamic(ARB_BTC_NG_POOL_INDEX, tokens, amounts);
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        IERC20Extended lpToken =
            IERC20Extended(ICurveMetaRegistry(ARB_CURVE_META_REGISTRY).get_lp_token(ARB_BTC_NG_POOL));
        uint256 lpBalance = lpToken.balanceOf(address(protector));
        uint256 lpToBurn = lpBalance / 2;

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _curveRemoveLiquidityDynamic(ARB_BTC_NG_POOL_INDEX, address(lpToken), lpToBurn, 2);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(lpToken.balanceOf(address(protector)), lpBalance - lpToBurn);
        assertGt(
            IERC20Extended(ARB_WBTC).balanceOf(address(protector))
                + IERC20Extended(ARB_TBTC).balanceOf(address(protector)),
            0
        );
        assertEq(lpToken.allowance(address(protector), ARB_BTC_NG_POOL), 0);
    }

    function test_PerformMultipleActions_CurveRemoveLiquidityDynamicMax() external {
        uint256 amount8 = 100_000;
        uint256 amount18 = amount8 * 1e10;

        _setupProtectorWithMainToken(ARB_WST_ETH, CurveTestNetwork.ARBITRUM);
        deal(ARB_WBTC, address(protector), amount8);
        deal(ARB_TBTC, address(protector), amount18);

        address[] memory tokens = new address[](2);
        tokens[0] = ARB_WBTC;
        tokens[1] = ARB_TBTC;
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = amount8;
        amounts[1] = amount18;

        ProtocolAction[] memory prepareActions = new ProtocolAction[](2);
        prepareActions[0] = _activateContract(ARB_BTC_NG_POOL_INDEX, abi.encode(ARB_BTC_NG_POOL));
        prepareActions[1] = _curveAddLiquidityDynamic(ARB_BTC_NG_POOL_INDEX, tokens, amounts);
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        IERC20Extended lpToken =
            IERC20Extended(ICurveMetaRegistry(ARB_CURVE_META_REGISTRY).get_lp_token(ARB_BTC_NG_POOL));
        uint256 lpToBurn = lpToken.balanceOf(address(protector));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _curveRemoveLiquidityDynamic(ARB_BTC_NG_POOL_INDEX, address(lpToken), lpToBurn, 2);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(lpToken.balanceOf(address(protector)), 0);
        assertGt(
            IERC20Extended(ARB_WBTC).balanceOf(address(protector))
                + IERC20Extended(ARB_TBTC).balanceOf(address(protector)),
            0
        );
        assertEq(lpToken.allowance(address(protector), ARB_BTC_NG_POOL), 0);
    }

    function test_PerformMultipleActions_CurveAddLiquidityThreeEthFlag() external {
        uint256 crvUsdAmount = 5 * 1e18;
        uint256 wbtcAmount = 5 * 1e3;
        uint256 wethAmount = 1 * 1e15;

        _setupProtectorWithMainToken(ARB_WST_ETH, CurveTestNetwork.ARBITRUM);
        deal(ARB_CRVUSD, address(protector), crvUsdAmount);
        deal(ARB_WBTC, address(protector), wbtcAmount);
        deal(ARB_WETH, address(protector), wethAmount);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(ARB_TRICRYPTO_CRVUSD_POOL_INDEX, abi.encode(ARB_TRICRYPTO_CRVUSD_POOL));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _curveAddLiquidityThreeEthFlag(
            ARB_TRICRYPTO_CRVUSD_POOL_INDEX, [ARB_CRVUSD, ARB_WBTC, ARB_WETH], [crvUsdAmount, wbtcAmount, wethAmount]
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        IERC20Extended lpToken =
            IERC20Extended(ICurveMetaRegistry(ARB_CURVE_META_REGISTRY).get_lp_token(ARB_TRICRYPTO_CRVUSD_POOL));
        assertGt(lpToken.balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(ARB_CRVUSD).allowance(address(protector), ARB_TRICRYPTO_CRVUSD_POOL), 0);
        assertEq(IERC20Extended(ARB_WBTC).allowance(address(protector), ARB_TRICRYPTO_CRVUSD_POOL), 0);
        assertEq(IERC20Extended(ARB_WETH).allowance(address(protector), ARB_TRICRYPTO_CRVUSD_POOL), 0);
    }

    function test_PerformMultipleActions_CurveRemoveLiquidityThreeEthFlag() external {
        uint256 crvUsdAmount = 5 * 1e18;
        uint256 wbtcAmount = 5 * 1e3;
        uint256 wethAmount = 1 * 1e15;

        _setupProtectorWithMainToken(ARB_WST_ETH, CurveTestNetwork.ARBITRUM);
        deal(ARB_CRVUSD, address(protector), crvUsdAmount);
        deal(ARB_WBTC, address(protector), wbtcAmount);
        deal(ARB_WETH, address(protector), wethAmount);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](2);
        prepareActions[0] = _activateContract(ARB_TRICRYPTO_CRVUSD_POOL_INDEX, abi.encode(ARB_TRICRYPTO_CRVUSD_POOL));
        prepareActions[1] = _curveAddLiquidityThreeEthFlag(
            ARB_TRICRYPTO_CRVUSD_POOL_INDEX, [ARB_CRVUSD, ARB_WBTC, ARB_WETH], [crvUsdAmount, wbtcAmount, wethAmount]
        );
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        IERC20Extended lpToken =
            IERC20Extended(ICurveMetaRegistry(ARB_CURVE_META_REGISTRY).get_lp_token(ARB_TRICRYPTO_CRVUSD_POOL));
        uint256 lpBalance = lpToken.balanceOf(address(protector));
        uint256 lpToBurn = lpBalance / 2;

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _curveRemoveLiquidityThreeEthFlag(ARB_TRICRYPTO_CRVUSD_POOL_INDEX, address(lpToken), lpToBurn);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(lpToken.balanceOf(address(protector)), lpBalance - lpToBurn);
        assertGt(
            IERC20Extended(ARB_CRVUSD).balanceOf(address(protector))
                + IERC20Extended(ARB_TBTC).balanceOf(address(protector))
                + IERC20Extended(ARB_WETH).balanceOf(address(protector)),
            0
        );
        assertEq(lpToken.allowance(address(protector), ARB_TRICRYPTO_CRVUSD_POOL), 0);
    }

    function test_PerformMultipleActions_CurveRemoveLiquidityThreeEthFlagMax() external {
        uint256 crvUsdAmount = 5 * 1e18;
        uint256 wbtcAmount = 5 * 1e3;
        uint256 wethAmount = 1 * 1e15;

        _setupProtectorWithMainToken(ARB_WST_ETH, CurveTestNetwork.ARBITRUM);
        deal(ARB_CRVUSD, address(protector), crvUsdAmount);
        deal(ARB_WBTC, address(protector), wbtcAmount);
        deal(ARB_WETH, address(protector), wethAmount);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](2);
        prepareActions[0] = _activateContract(ARB_TRICRYPTO_CRVUSD_POOL_INDEX, abi.encode(ARB_TRICRYPTO_CRVUSD_POOL));
        prepareActions[1] = _curveAddLiquidityThreeEthFlag(
            ARB_TRICRYPTO_CRVUSD_POOL_INDEX, [ARB_CRVUSD, ARB_WBTC, ARB_WETH], [crvUsdAmount, wbtcAmount, wethAmount]
        );
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        IERC20Extended lpToken =
            IERC20Extended(ICurveMetaRegistry(ARB_CURVE_META_REGISTRY).get_lp_token(ARB_TRICRYPTO_CRVUSD_POOL));
        uint256 lpToBurn = lpToken.balanceOf(address(protector));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _curveRemoveLiquidityThreeEthFlag(ARB_TRICRYPTO_CRVUSD_POOL_INDEX, address(lpToken), lpToBurn);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(lpToken.balanceOf(address(protector)), 0);
        assertGt(
            IERC20Extended(ARB_CRVUSD).balanceOf(address(protector))
                + IERC20Extended(ARB_TBTC).balanceOf(address(protector))
                + IERC20Extended(ARB_WETH).balanceOf(address(protector)),
            0
        );
        assertEq(lpToken.allowance(address(protector), ARB_TRICRYPTO_CRVUSD_POOL), 0);
    }

    // Disabled on 2026-11-20 because the reader allowlist (CurveLpValuation.allowedPools)
    // has no four-coin Curve pool on any network. The reader rejects such pools with E_43.
    // Re-enable this test on the network where a four-coin pool is added to the allowlist.
    /*
    function test_PerformMultipleActions_CurveAddLiquidityFour() external {
        uint256 amount = 100 * 1e6;

        _setupProtectorWithMainToken(BASE_WST_ETH, CurveTestNetwork.BASE);
        deal(BASE_USDC, address(protector), amount);
        deal(BASE_USDBC, address(protector), amount);
        deal(BASE_AXLUSDC, address(protector), amount);
        deal(BASE_CRVUSD, address(protector), amount);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(BASE_FOUR_TOKEN_POOL_INDEX, abi.encode(BASE_FOUR_TOKEN_POOL));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _curveAddLiquidityFour(
            BASE_FOUR_TOKEN_POOL_INDEX, [BASE_USDC, BASE_USDBC, BASE_AXLUSDC, BASE_CRVUSD], [amount, amount, amount, amount]
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        IERC20Extended lpToken =
            IERC20Extended(ICurveMetaRegistry(BASE_CURVE_META_REGISTRY).get_lp_token(BASE_FOUR_TOKEN_POOL));
        assertGt(lpToken.balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(BASE_USDC).allowance(address(protector), BASE_FOUR_TOKEN_POOL), 0);
        assertEq(IERC20Extended(BASE_USDBC).allowance(address(protector), BASE_FOUR_TOKEN_POOL), 0);
        assertEq(IERC20Extended(BASE_AXLUSDC).allowance(address(protector), BASE_FOUR_TOKEN_POOL), 0);
        assertEq(IERC20Extended(BASE_CRVUSD).allowance(address(protector), BASE_FOUR_TOKEN_POOL), 0);
    }

    function test_PerformMultipleActions_CurveRemoveLiquidityFour() external {
        uint256 amount = 100 * 1e6;

        _setupProtectorWithMainToken(BASE_WST_ETH, CurveTestNetwork.BASE);
        deal(BASE_USDC, address(protector), amount);
        deal(BASE_USDBC, address(protector), amount);
        deal(BASE_AXLUSDC, address(protector), amount);
        deal(BASE_CRVUSD, address(protector), amount);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](2);
        prepareActions[0] = _activateContract(BASE_FOUR_TOKEN_POOL_INDEX, abi.encode(BASE_FOUR_TOKEN_POOL));
        prepareActions[1] = _curveAddLiquidityFour(
            BASE_FOUR_TOKEN_POOL_INDEX, [BASE_USDC, BASE_USDBC, BASE_AXLUSDC, BASE_CRVUSD], [amount, amount, amount, amount]
        );
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        IERC20Extended lpToken =
            IERC20Extended(ICurveMetaRegistry(BASE_CURVE_META_REGISTRY).get_lp_token(BASE_FOUR_TOKEN_POOL));
        uint256 lpBalance = lpToken.balanceOf(address(protector));
        uint256 lpToBurn = lpBalance / 2;

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _curveRemoveLiquidityFour(BASE_FOUR_TOKEN_POOL_INDEX, address(lpToken), lpToBurn);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(lpToken.balanceOf(address(protector)), lpBalance - lpToBurn);
        assertGt(
            IERC20Extended(BASE_USDC).balanceOf(address(protector))
                + IERC20Extended(BASE_USDBC).balanceOf(address(protector))
                + IERC20Extended(BASE_AXLUSDC).balanceOf(address(protector))
                + IERC20Extended(BASE_CRVUSD).balanceOf(address(protector)),
            0
        );
        assertEq(lpToken.allowance(address(protector), BASE_FOUR_TOKEN_POOL), 0);
    }
    */

    function test_PerformMultipleActions_CurveAddLiquidityThreeNative() external {
        uint256 value = 1 ether;

        _setupProtectorWithMainToken(ARB_WST_ETH, CurveTestNetwork.ARBITRUM);
        deal(address(protector), value);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(ARB_TRICRYPTO_CRVUSD_POOL_INDEX, abi.encode(ARB_TRICRYPTO_CRVUSD_POOL));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _curveAddLiquidityThreeNative(ARB_TRICRYPTO_CRVUSD_POOL_INDEX, 2, value);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        IERC20Extended lpToken =
            IERC20Extended(ICurveMetaRegistry(ARB_CURVE_META_REGISTRY).get_lp_token(ARB_TRICRYPTO_CRVUSD_POOL));
        assertGt(lpToken.balanceOf(address(protector)), 0);
    }

    function test_PerformMultipleActions_CurveRemoveLiquidityThreeNative() external {
        uint256 value = 1 ether;

        _setupProtectorWithMainToken(ARB_WST_ETH, CurveTestNetwork.ARBITRUM);
        deal(address(protector), value);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](2);
        prepareActions[0] = _activateContract(ARB_TRICRYPTO_CRVUSD_POOL_INDEX, abi.encode(ARB_TRICRYPTO_CRVUSD_POOL));
        prepareActions[1] = _curveAddLiquidityThreeNative(ARB_TRICRYPTO_CRVUSD_POOL_INDEX, 2, value);
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        IERC20Extended lpToken =
            IERC20Extended(ICurveMetaRegistry(ARB_CURVE_META_REGISTRY).get_lp_token(ARB_TRICRYPTO_CRVUSD_POOL));
        uint256 lpBalance = lpToken.balanceOf(address(protector));
        uint256 lpToBurn = lpBalance / 2;
        uint256 nativeBefore = address(protector).balance;

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _curveRemoveLiquidityThreeNative(ARB_TRICRYPTO_CRVUSD_POOL_INDEX, address(lpToken), lpToBurn);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(lpToken.balanceOf(address(protector)), lpBalance - lpToBurn);
        assertGt(address(protector).balance, nativeBefore);
        assertEq(lpToken.allowance(address(protector), ARB_TRICRYPTO_CRVUSD_POOL), 0);
    }

    function test_PerformMultipleActions_CurveRemoveLiquidityThreeNativeMax() external {
        uint256 value = 1 ether;

        _setupProtectorWithMainToken(ARB_WST_ETH, CurveTestNetwork.ARBITRUM);
        deal(address(protector), value);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](2);
        prepareActions[0] = _activateContract(ARB_TRICRYPTO_CRVUSD_POOL_INDEX, abi.encode(ARB_TRICRYPTO_CRVUSD_POOL));
        prepareActions[1] = _curveAddLiquidityThreeNative(ARB_TRICRYPTO_CRVUSD_POOL_INDEX, 2, value);
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        IERC20Extended lpToken =
            IERC20Extended(ICurveMetaRegistry(ARB_CURVE_META_REGISTRY).get_lp_token(ARB_TRICRYPTO_CRVUSD_POOL));
        uint256 lpToBurn = lpToken.balanceOf(address(protector));
        uint256 nativeBefore = address(protector).balance;

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _curveRemoveLiquidityThreeNative(ARB_TRICRYPTO_CRVUSD_POOL_INDEX, address(lpToken), lpToBurn);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(lpToken.balanceOf(address(protector)), 0);
        assertGt(address(protector).balance, nativeBefore);
        assertEq(lpToken.allowance(address(protector), ARB_TRICRYPTO_CRVUSD_POOL), 0);
    }

    function test_PerformMultipleActions_CurveAddLiquidityTwoNative() external {
        uint256 value = 1 ether;

        _setupProtectorWithMainToken(ETH_WETH, CurveTestNetwork.ETHEREUM);
        deal(address(protector), value);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(ETH_STETH_POOL_INDEX, abi.encode(ETH_STETH_POOL));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _curveAddLiquidityTwoNative(ETH_STETH_POOL_INDEX, 0, value);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        IERC20Extended lpToken =
            IERC20Extended(ICurveMetaRegistry(ETH_CURVE_META_REGISTRY).get_lp_token(ETH_STETH_POOL));
        assertGt(lpToken.balanceOf(address(protector)), 0);
    }

    function test_PerformMultipleActions_CurveAddLiquidityThree() external {
        uint256 amount18 = 100 * 1e18;
        uint256 amount6 = 100 * 1e6;

        _setupProtectorWithMainToken(ETH_WETH, CurveTestNetwork.ETHEREUM);
        deal(ETH_DAI, address(protector), amount18);
        deal(ETH_USDC, address(protector), amount6);
        deal(ETH_USDT, address(protector), amount6);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(ETH_THREE_POOL_INDEX, abi.encode(ETH_THREE_POOL));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] =
            _curveAddLiquidityThree(ETH_THREE_POOL_INDEX, [ETH_DAI, ETH_USDC, ETH_USDT], [amount18, amount6, amount6]);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        IERC20Extended lpToken =
            IERC20Extended(ICurveMetaRegistry(ETH_CURVE_META_REGISTRY).get_lp_token(ETH_THREE_POOL));
        assertGt(lpToken.balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(ETH_DAI).allowance(address(protector), ETH_THREE_POOL), 0);
        assertEq(IERC20Extended(ETH_USDC).allowance(address(protector), ETH_THREE_POOL), 0);
        assertEq(IERC20Extended(ETH_USDT).allowance(address(protector), ETH_THREE_POOL), 0);
    }

    function _setupProtectorWithMainToken(address mainToken, CurveTestNetwork network) internal {
        Config memory config;
        if (network == CurveTestNetwork.ETHEREUM) {
            vm.createSelectFork(vm.envString("ALCHEMY_ETHEREUM_URL"));
            _deployReader(ETH_CURVE_META_REGISTRY, ETH_CURVE_STABLESWAP_NG_FACTORY);
            config = _buildEthereumConfig(mainToken, IProtocolReaderV2(address(reader)));
        } else {
            vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"));
            _deployReader(ARB_CURVE_META_REGISTRY, ARB_CURVE_STABLESWAP_NG_FACTORY);
            config = _buildArbitrumConfig(mainToken, IProtocolReaderV2(address(reader)));
        }

        protector = new ProtectorV2(config);
    }

    function _deployReader(address curveMetaRegistry, address curveStableswapNgFactory) internal {
        reader = new ProdReader2(
            curveMetaRegistry,
            curveStableswapNgFactory,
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
            address(0),
            address(0),
            address(0)
        );
    }

    function _buildArbitrumConfig(address mainToken, IProtocolReaderV2 protocolReader)
        internal
        view
        returns (Config memory config)
    {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(mainToken);
        config.action_balance_delta_limit = CURVE_TEST_ACTION_BALANCE_DELTA_LIMIT;
        config.tokens = new TokenConfig[](11);
        config.tokens[0] = _buildTokenConfig(ARB_WBTC, ARB_WBTC_FEED, true);
        config.tokens[1] = _buildTokenConfig(ARB_WEETH, ARB_WEETH_FEED, false);
        config.tokens[2] = _buildTokenConfig(ARB_CRVUSD, ARB_CRVUSD_FEED, true);
        config.tokens[3] = _buildTokenConfig(ARB_WST_ETH, ARB_WST_ETH_FEED, false);
        config.tokens[4] = _buildTokenConfig(ARB_USDE, ARB_USDE_FEED, true);
        config.tokens[5] = _buildTokenConfig(ARB_TBTC, ARB_TBTC_FEED, true);
        config.tokens[6] = _buildTokenConfig(ARB_WETH, ARB_WETH_FEED, true);
        config.tokens[7] = _buildTokenConfig(ARB_USDC, ARB_USDC_FEED, true);
        config.tokens[8] = _buildTokenConfig(ARB_RETH, ARB_RETH_FEED, false);
        config.tokens[9] = _buildTokenConfig(ARB_USDT, ARB_USDT_FEED, true);
        // bridged USDC.e has no own feed; priced by USDC/USD as in test/fork/curve/CurveForkBase.sol
        config.tokens[10] = _buildTokenConfig(ARB_USDC_E, ARB_USDC_FEED, true);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = protocolReader;
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.native_wrapper = IERC20Extended(ARB_WETH);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(ARB_USDC);
    }

    function _buildEthereumConfig(address mainToken, IProtocolReaderV2 protocolReader)
        internal
        view
        returns (Config memory config)
    {
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(mainToken);
        config.whitelist_enabled = false;
        config.accumulated_decrease_expiry_seconds = 1 days;
        config.max_mt_total_tvl = 100000 ether;
        config.hwm_fee = 1500;
        config.hwm_fee_proportion = 5000;
        config.exit_fee = 10;
        config.entry_fee = 0;
        config.regular_hwm_fee_cooldown_seconds = 30 days;
        config.action_lock_seconds = 1;
        _applyEthereumRiskLimits(config);

        config.tokens = new TokenConfig[](9);
        config.tokens[0] = _buildTokenConfig(ETH_A_DAI, ETH_DAI_FEED, true);
        config.tokens[1] = _buildTokenConfig(ETH_WBTC, ETH_WBTC_FEED, true);
        config.tokens[2] = _buildTokenConfig(ETH_A_USDT, ETH_USDT_FEED, true);
        config.tokens[3] = _buildTokenConfig(ETH_DAI, ETH_DAI_FEED, true);
        config.tokens[4] = _buildTokenConfig(ETH_USDC, ETH_USDC_FEED, true);
        config.tokens[5] = _buildTokenConfig(ETH_STETH, ETH_STETH_FEED, true);
        config.tokens[6] = _buildTokenConfig(ETH_A_USDC, ETH_USDC_FEED, true);
        config.tokens[7] = _buildTokenConfig(ETH_WETH, ETH_WETH_FEED, true);
        config.tokens[8] = _buildTokenConfig(ETH_USDT, ETH_USDT_FEED, true);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = protocolReader;
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.native_wrapper = IERC20Extended(ETH_WETH);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(ETH_USDC);
        config.sequencer_feed_address = IChainlinkAggregator(address(0));
        config.cctp_domain = 0;
        config.cctp_token_messenger = ICCTPTokenMessengerV2(address(0));
        config.cctp_message_transmitter = ICCTPMessageTransmitterV2(address(0));
    }

    function _applyEthereumRiskLimits(Config memory config) internal pure {
        config.accumulated_decrease_limit = 5e16;
        config.action_balance_delta_limit = CURVE_TEST_ACTION_BALANCE_DELTA_LIMIT;
        config.action_balance_rounding_limit = 1e15;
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
            heartbeat_minutes: 1 days / 60,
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

    function _curveAddLiquidityTwoNative(uint8 slotIndex, uint256 nativeCoinIndex, uint256 amount)
        internal
        pure
        returns (ProtocolAction memory)
    {
        uint256[2] memory amounts;
        amounts[nativeCoinIndex] = amount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: amount,
            data: abi.encodeWithSelector(CURVE_ADD_LIQUIDITY_TWO_SELECTOR, amounts, uint256(0)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _curveRemoveLiquidityTwo(uint8 slotIndex, uint256 lpAmount) internal pure returns (ProtocolAction memory) {
        uint256[2] memory minAmounts;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(CURVE_REMOVE_LIQUIDITY_TWO_SELECTOR, lpAmount, minAmounts),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _curveAddLiquidityDynamic(uint8 slotIndex, address[] memory tokens, uint256[] memory amounts)
        internal
        pure
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](tokens.length);
        for (uint256 i; i < tokens.length; i++) {
            approvedTokens[i] = IERC20Extended(tokens[i]);
        }

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: amounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(CURVE_ADD_LIQUIDITY_DYNAMIC_SELECTOR, amounts, uint256(0)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _curveRemoveLiquidityDynamic(uint8 slotIndex, address lpToken, uint256 lpAmount, uint256 coinsCount)
        internal
        pure
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(lpToken);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = lpAmount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(CURVE_REMOVE_LIQUIDITY_DYNAMIC_SELECTOR, lpAmount, new uint256[](coinsCount)),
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

    function _curveAddLiquidityThreeEthFlag(uint8 slotIndex, address[3] memory tokens, uint256[3] memory amounts)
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
            data: abi.encodeWithSelector(CURVE_ADD_LIQUIDITY_THREE_USE_ETH_SELECTOR, amounts, uint256(0), false),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _curveAddLiquidityThreeNative(uint8 slotIndex, uint256 nativeCoinIndex, uint256 amount)
        internal
        pure
        returns (ProtocolAction memory)
    {
        uint256[3] memory amounts;
        amounts[nativeCoinIndex] = amount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: amount,
            data: abi.encodeWithSelector(CURVE_ADD_LIQUIDITY_THREE_USE_ETH_SELECTOR, amounts, uint256(0), true),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _curveRemoveLiquidityThreeEthFlag(uint8 slotIndex, address lpToken, uint256 lpAmount)
        internal
        pure
        returns (ProtocolAction memory)
    {
        uint256[3] memory minAmounts;
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(lpToken);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = lpAmount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(CURVE_REMOVE_LIQUIDITY_THREE_USE_ETH_SELECTOR, lpAmount, minAmounts, false),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _curveRemoveLiquidityThreeNative(uint8 slotIndex, address lpToken, uint256 lpAmount)
        internal
        pure
        returns (ProtocolAction memory)
    {
        uint256[3] memory minAmounts;
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(lpToken);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = lpAmount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(CURVE_REMOVE_LIQUIDITY_THREE_USE_ETH_SELECTOR, lpAmount, minAmounts, true),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _curveAddLiquidityFour(uint8 slotIndex, address[4] memory tokens, uint256[4] memory amounts)
        internal
        pure
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](4);
        uint256[] memory approvedAmounts = new uint256[](4);
        for (uint256 i; i < 4; i++) {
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
            data: abi.encodeWithSelector(CURVE_ADD_LIQUIDITY_FOUR_SELECTOR, amounts, uint256(0)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _curveRemoveLiquidityFour(uint8 slotIndex, address lpToken, uint256 lpAmount)
        internal
        pure
        returns (ProtocolAction memory)
    {
        uint256[4] memory minAmounts;
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(lpToken);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = lpAmount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(CURVE_REMOVE_LIQUIDITY_FOUR_SELECTOR, lpAmount, minAmounts),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
