// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {
    ApproxParams,
    IPActionSwapPTV3,
    LimitOrderData,
    SwapData,
    TokenInput
} from "../../../src/interfaces/pendle/IPActionSwapPTV3.sol";
import {IPMarket} from "../../../src/interfaces/pendle/IPMarket.sol";
import {IPendlePYLpOracle} from "../../../src/interfaces/pendle/IPendlePYLpOracle.sol";
import {ISYToken} from "../../../src/interfaces/pendle/ISYToken.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

contract AllWhitelistedGaugeController {
    function isWhitelisted(address) external pure returns (bool) {
        return true;
    }
}

/// forge-config: default.fuzz.runs = 8
contract PendleForkProperties is ProtectorTestBase {
    address internal constant WE_ETH = 0xCd5fE23C85820F7B72D0926FC9b05b43E359b7ee;
    address internal constant WST_ETH = 0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0;
    address internal constant USDE = 0x4c9EDD5852cd905f086C759E8383e09bff1E68B3;
    address internal constant SUSDE = 0x9D39A5DE30e57443BfF2A8307A4256c8797A3497;
    address internal constant STETH = 0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84;
    address internal constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address internal constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address internal constant USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;

    address internal constant WE_ETH_FEED = 0x5c9C449BbC9a6075A2c061dF312a35fd1E05fF22;
    address internal constant WST_ETH_FEED = 0x164b276057258d81941e97B0a900D4C7B358bCe0;
    address internal constant USDE_FEED = 0xa569d910839Ae8865Da8F8e70FfFb0cBA869F961;
    address internal constant SUSDE_FEED = 0xFF3BC18cCBd5999CE63E788A1c250a88626aD099;
    address internal constant STETH_FEED = 0xCfE54B5cD566aB89272946F602D76Ea879CAb4a8;
    address internal constant WETH_FEED = 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419;
    address internal constant USDC_FEED = 0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6;
    address internal constant USDT_FEED = 0x3E7d1eAB13ad0104d2750B8863b489D65364e32D;

    address internal PENDLE_ROUTER = ProtocolAddressesConfig.getEthereumMainnetConfig().pendleRouter;
    address internal PENDLE_ORACLE = ProtocolAddressesConfig.getEthereumMainnetConfig().pendleOracle;
    address internal PENDLE_MARKET_FACTORY = ProtocolAddressesConfig.getEthereumMainnetConfig().pendleMarketFactory;
    address internal PENDLE_MARKET_FACTORY_V3 = ProtocolAddressesConfig.getEthereumMainnetConfig().pendleMarketFactoryV3;
    address internal PENDLE_MARKET_FACTORY_V4 = ProtocolAddressesConfig.getEthereumMainnetConfig().pendleMarketFactoryV4;
    address internal PENDLE_MARKET_FACTORY_V5 = ProtocolAddressesConfig.getEthereumMainnetConfig().pendleMarketFactoryV5;
    address internal PENDLE_MARKET_FACTORY_V6 = ProtocolAddressesConfig.getEthereumMainnetConfig().pendleMarketFactoryV6;
    address internal constant PENDLE_WSTETH_MARKET = 0x34280882267ffa6383B363E278B027Be083bBe3b;

    uint8 internal constant STETH_INDEX = 4;
    uint8 internal constant PENDLE_WSTETH_MARKET_INDEX = 137;

    ProdReader2 internal reader;
    address internal pendleWstethPt;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ETHEREUM_URL"));

        (, pendleWstethPt,) = IPMarket(PENDLE_WSTETH_MARKET).readTokens();
        (bool expirySuccess, bytes memory expiryData) = pendleWstethPt.staticcall(abi.encodeWithSignature("expiry()"));
        if (!expirySuccess || block.timestamp >= abi.decode(expiryData, (uint256))) vm.skip(true);

        reader = _deployReader(address(new AllWhitelistedGaugeController()));
        protector = new ProtectorV2(_buildConfigWithReader(reader));
    }

    function testFuzz_GetMainTokenTotalBalance_PtUsesTwapRate(uint256 amountIn) external {
        amountIn = bound(amountIn, 0.001 ether, 1 ether);
        deal(WST_ETH, address(protector), amountIn);

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(PENDLE_WSTETH_MARKET_INDEX, abi.encode(PENDLE_WSTETH_MARKET));
        actions[1] = _pendleBuyPt(PENDLE_WSTETH_MARKET_INDEX, PENDLE_WSTETH_MARKET, WST_ETH, amountIn);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        uint256 ptBalance = IERC20Extended(pendleWstethPt).balanceOf(address(protector));
        assertGt(ptBalance, 0, "no PT bought");

        uint256 ptInAssetAtTwap =
            ptBalance * IPendlePYLpOracle(PENDLE_ORACLE).getPtToAssetRate(PENDLE_WSTETH_MARKET, 900) / 1e18;
        uint256 ptValueCap = protector.getMainTokenValue(STETH_INDEX, ptInAssetAtTwap);
        uint256 walletBalance = IERC20Extended(WST_ETH).balanceOf(address(protector));
        uint256 ptValueInNav = uint256(protector.getMainTokenTotalBalance()) - walletBalance;

        assertApproxEqAbs(ptValueInNav, ptValueCap, 1, "PT value differs from Pendle TWAP");
        assertEq(
            IERC20Extended(WST_ETH).allowance(address(protector), PENDLE_ROUTER), 0, "allowance left to the router"
        );
    }

    function test_PerformMultipleActions_SamePtInSecondSlotReverts() external {
        ProtocolAction[] memory firstSlotActions = new ProtocolAction[](1);
        firstSlotActions[0] = _activateContract(PENDLE_WSTETH_MARKET_INDEX, abi.encode(PENDLE_WSTETH_MARKET));
        vm.prank(PILOT);
        protector.performMultipleActions(firstSlotActions, new bytes(0));

        ProtocolAction[] memory secondSlotActions = new ProtocolAction[](1);
        secondSlotActions[0] = _activateContract(PENDLE_WSTETH_MARKET_INDEX + 1, abi.encode(PENDLE_WSTETH_MARKET));
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_43"));
        protector.performMultipleActions(secondSlotActions, new bytes(0));
    }

    function test_PerformMultipleActions_ZeroGaugeControllerRefusesEveryMarket() external {
        ProdReader2 readerWithoutGauge = _deployReader(address(0));
        ProtectorV2 protectorWithoutGauge = new ProtectorV2(_buildConfigWithReader(readerWithoutGauge));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(PENDLE_WSTETH_MARKET_INDEX, abi.encode(PENDLE_WSTETH_MARKET));
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_43"));
        protectorWithoutGauge.performMultipleActions(actions, new bytes(0));
    }

    function _deployReader(address gaugeController) internal returns (ProdReader2) {
        return new ProdReader2(
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            PENDLE_ROUTER,
            PENDLE_ORACLE,
            PENDLE_MARKET_FACTORY,
            PENDLE_MARKET_FACTORY_V3,
            PENDLE_MARKET_FACTORY_V4,
            PENDLE_MARKET_FACTORY_V5,
            PENDLE_MARKET_FACTORY_V6,
            gaugeController,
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

    function _buildConfigWithReader(ProdReader2 protocolReader) internal view returns (Config memory config) {
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(WST_ETH);
        config.accumulated_decrease_expiry_seconds = 1 days;
        config.accumulated_decrease_limit = 5e16;
        config.action_balance_delta_limit = 1e16;
        config.action_balance_rounding_limit = 1e15;
        config.action_lock_seconds = 1;
        config.max_mt_total_tvl = 100000 ether;
        config.tokens = new TokenConfig[](8);
        config.tokens[0] = _buildTokenConfig(USDE, USDE_FEED, true);
        config.tokens[1] = _buildTokenConfig(WST_ETH, WST_ETH_FEED, true);
        config.tokens[2] = _buildTokenConfig(SUSDE, SUSDE_FEED, true);
        config.tokens[3] = _buildTokenConfig(USDC, USDC_FEED, true);
        config.tokens[4] = _buildTokenConfig(STETH, STETH_FEED, true);
        config.tokens[5] = _buildTokenConfig(WETH, WETH_FEED, true);
        config.tokens[6] = _buildTokenConfig(WE_ETH, WE_ETH_FEED, false);
        config.tokens[7] = _buildTokenConfig(USDT, USDT_FEED, true);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(protocolReader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.native_wrapper = IERC20Extended(WETH);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(USDC);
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

    // --- Pendle actions ---

    function _pendleBuyPt(uint8 slotIndex, address market, address tokenIn, uint256 amountIn)
        internal
        view
        returns (ProtocolAction memory)
    {
        SwapData memory emptySwap;
        LimitOrderData memory emptyLimit;
        (address sy,,) = IPMarket(market).readTokens();
        uint256 minPtOut = ISYToken(sy).previewDeposit(tokenIn, amountIn) * 1e18
            / IPendlePYLpOracle(PENDLE_ORACLE).getPtToSyRate(market, 900) * 995 / 1000;

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(tokenIn);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amountIn;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                IPActionSwapPTV3.swapExactTokenForPt.selector,
                address(protector),
                market,
                minPtOut,
                ApproxParams(0, type(uint256).max, 0, 256, 1e14),
                TokenInput({
                    tokenIn: tokenIn,
                    netTokenIn: amountIn,
                    tokenMintSy: tokenIn,
                    pendleSwap: address(0),
                    swapData: emptySwap
                }),
                emptyLimit
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
