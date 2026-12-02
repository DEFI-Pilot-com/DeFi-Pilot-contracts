// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Config, ProtectorV2, ProtocolAction, TokenConfig, AUX_RATE_SCALE} from "../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {AuxRateReader} from "../../src/protocolReaders/AuxRateReader.sol";
import {OraclePriceMath} from "../../src/protocolReaders/libraries/OraclePriceMath.sol";
import {GmxLibrary} from "../../src/protocolReaders/gmxLibrary.sol";
import {ProtectorBridgeV1} from "../../src/libraries/protector-viewer/ProtectorBridge.sol";
import {TokenAmount} from "../../src/libraries/protector-viewer/IProtocolViewModule.sol";
import {MockToken} from "../helpers/MockToken.sol";
import {MockPriceFeed} from "../helpers/MockPriceFeed.sol";

contract M11ProtectorHarnessTest is ProtectorV2 {
    constructor(Config memory config) ProtectorV2(config) {}

    function convertPair(uint8 firstIndex, uint256 firstAmount, uint8 secondIndex, uint256 secondAmount)
        external view returns (uint256 firstValue, uint256 secondValue)
    {
        int256[] memory cache = new int256[](TOKEN_COUNT);
        firstValue = _convertToMainToken(firstIndex, firstAmount, getToken(firstIndex), cache);
        secondValue = _convertToMainToken(secondIndex, secondAmount, getToken(secondIndex), cache);
    }
}

contract M11OracleHarnessTest {
    function usdPrice(ProtectorV2 protector, uint8 index) external view returns (uint256 numerator, uint256 scale) {
        (, uint256[] memory prices, TokenConfig[] memory configs) = protector.getTokensInfo(true, true, false);
        return OraclePriceMath.normalizedPrice(prices, configs, index, protector);
    }

    function gmxPrice(ProtectorV2 protector, IERC20Extended token) external view returns (bool priced, uint256 price) {
        return GmxLibrary._getTokenPriceE30(protector, token);
    }
}

contract M11IndexSeparationTest is Test {
    address internal PILOT = makeAddr("pilot");
    address internal PLATFORM = makeAddr("platform");
    MockToken internal pol;
    MockToken internal weth;
    MockToken internal usdc;
    MockToken internal btc;
    MockPriceFeed internal polUsdFeed;
    MockPriceFeed internal ethUsdFeed;
    MockPriceFeed internal usdcUsdFeed;
    MockPriceFeed internal btcEthFeed;
    ProtectorBridgeV1 internal bridge;

    function setUp() external {
        vm.chainId(137);
        pol = new MockToken("Wrapped POL", "WPOL", 18, false);
        weth = new MockToken("Wrapped Ether", "WETH", 18, false);
        usdc = new MockToken("USD Coin", "USDC", 6, false);
        btc = new MockToken("Wrapped BTC", "WBTC", 8, false);
        polUsdFeed = new MockPriceFeed(0.08e8, 8);
        ethUsdFeed = new MockPriceFeed(1825e8, 8);
        usdcUsdFeed = new MockPriceFeed(1e8, 8);
        btcEthFeed = new MockPriceFeed(20e18, 18);
        bridge = new ProtectorBridgeV1(address(0));
    }

    function test_PolygonEthFeedUsesWethInsteadOfPol() external {
        M11ProtectorHarnessTest protector = new M11ProtectorHarnessTest(_buildConfig(true, false, address(0)));
        btc.mint(address(protector), 1e8);

        assertEq(protector.getMainTokenTotalBalance(), 36_500e6);
        (, uint8 btcIndex) = bridge.tryResolveIndex(address(protector), address(btc));
        (uint256 priceUsd, bool fresh) = bridge.basketPriceUsd(address(protector), btcIndex);
        assertEq(priceUsd, 36_500e8);
        assertTrue(fresh);
        assertEq(bridge.tokenToUsd(address(protector), address(btc), 1e8), 36_500e8);
    }

    function test_BridgedEthValueIsSixtyThousandUsdc() external {
        polUsdFeed.setAnswer(600e8);
        ethUsdFeed.setAnswer(3000e8);
        M11ProtectorHarnessTest protector = new M11ProtectorHarnessTest(_buildConfig(true, false, address(0)));
        btc.mint(address(protector), 1e8);

        assertEq(protector.getMainTokenTotalBalance(), 60_000e6);
        assertEq(bridge.tokenToUsd(address(protector), address(btc), 1e8), 60_000e8);
    }

    function test_PolygonNativeBalanceUsesPolPrice() external {
        M11ProtectorHarnessTest protector = new M11ProtectorHarnessTest(_buildConfig(true, false, address(0)));
        int256 navBefore = protector.getMainTokenTotalBalance();
        vm.deal(address(this), 1 ether);
        (bool sent,) = address(protector).call{value: 1 ether}("");
        assertTrue(sent);

        assertEq(protector.getMainTokenTotalBalance() - navBefore, 80_000);
        TokenAmount memory nativeAmount = bridge.toTokenAmount(address(protector), address(0), 1 ether);
        assertTrue(nativeAmount.priced);
        assertEq(nativeAmount.usdValue, 0.08e8);
        assertEq(nativeAmount.mainTokenValue, 80_000);
        assertEq(bridge.nativeIndex(address(protector)), protector.NATIVE_INDEX());
    }

    function test_PublicGettersReturnDistinctNativeAndWethIndexes() external {
        M11ProtectorHarnessTest protector = new M11ProtectorHarnessTest(_buildConfig(true, false, address(0)));
        (, uint8 nativeIndex) = bridge.tryResolveIndex(address(protector), address(pol));
        (, uint8 wethIndex) = bridge.tryResolveIndex(address(protector), address(weth));

        assertTrue(nativeIndex != wethIndex);
        assertEq(protector.NATIVE_INDEX(), nativeIndex);
        assertEq(protector.WETH_INDEX(), wethIndex);
        assertEq(bridge.nativeIndex(address(protector)), nativeIndex);
        assertEq(bridge.wethIndex(address(protector)), wethIndex);
    }

    function test_PublicGettersReturnCoincidentIndexes() external {
        Config memory config = _buildConfig(true, false, address(0));
        config.native_wrapper = weth;
        M11ProtectorHarnessTest protector = new M11ProtectorHarnessTest(config);
        (, uint8 wethIndex) = bridge.tryResolveIndex(address(protector), address(weth));

        assertEq(protector.NATIVE_INDEX(), wethIndex);
        assertEq(protector.WETH_INDEX(), wethIndex);
        assertEq(bridge.nativeIndex(address(protector)), bridge.wethIndex(address(protector)));
    }

    function test_SeparatePriceCachesWorkInBothOrders() external {
        M11ProtectorHarnessTest protector = new M11ProtectorHarnessTest(_buildConfig(true, false, address(0)));
        (, uint8 btcIndex) = bridge.tryResolveIndex(address(protector), address(btc));
        uint8 nativeIndex = protector.NATIVE_INDEX();
        (uint256 nativeFirst, uint256 btcSecond) = protector.convertPair(nativeIndex, 1 ether, btcIndex, 1e8);
        (uint256 btcFirst, uint256 nativeSecond) = protector.convertPair(btcIndex, 1e8, nativeIndex, 1 ether);

        assertEq(nativeFirst, 80_000);
        assertEq(nativeSecond, 80_000);
        assertEq(btcFirst, 36_500e6);
        assertEq(btcSecond, 36_500e6);
    }

    function test_UsdToEthMainUsesWethBridge() external {
        M11ProtectorHarnessTest protector = new M11ProtectorHarnessTest(_buildConfig(true, true, address(0)));

        assertEq(protector.getMainTokenValue(protector.USDC_INDEX(), 36_500e6), 1e8);
        assertEq(protector.getMainTokenValue(protector.NATIVE_INDEX(), 1 ether), 219);
        assertEq(protector.getMainTokenValue(protector.WETH_INDEX(), 1 ether), 5e6);
        assertEq(bridge.usdToMainToken(address(protector), 36_500e8), 1e8);
    }

    function test_AuxEthFeedUsesWethBridge() external {
        AuxRateReader reader = new AuxRateReader(address(this));
        AuxRateReader.AuxFeed[] memory feeds = new AuxRateReader.AuxFeed[](1);
        feeds[0] = AuxRateReader.AuxFeed(btcEthFeed, 1 hours / 60);
        reader.addAuxToken(btc, false, 8, false, 1e18, 100e18, feeds);
        M11ProtectorHarnessTest protector = new M11ProtectorHarnessTest(_buildConfig(false, false, address(reader)));
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = ProtocolAction({
            reader_index: 0,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: hex"0000",
            relative_amount_slot_indexes: new bytes(0)
        });
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
        btc.mint(address(protector), 1e8);

        assertEq(protector.getAuxRate(0), 36_500e6 * AUX_RATE_SCALE / 1e8);
        assertEq(protector.getMainTokenTotalBalance(), 36_500e6);
        TokenAmount memory amount = bridge.toTokenAmount(address(protector), address(btc), 1e8);
        assertTrue(amount.priced);
        assertEq(amount.usdValue, 36_500e8);
        assertEq(amount.mainTokenValue, 36_500e6);
    }

    function test_OracleAndGmxPricesUseWethBridge() external {
        M11ProtectorHarnessTest protector = new M11ProtectorHarnessTest(_buildConfig(true, false, address(0)));
        M11OracleHarnessTest oracle = new M11OracleHarnessTest();
        (, uint8 btcIndex) = bridge.tryResolveIndex(address(protector), address(btc));
        (uint256 numerator, uint256 scale) = oracle.usdPrice(protector, btcIndex);
        (bool priced, uint256 priceE30) = oracle.gmxPrice(protector, btc);

        assertEq(numerator * 1e8 / 10 ** scale, 36_500);
        assertTrue(priced);
        assertEq(priceE30, 36_500e30 / 1e8);
    }

    function test_CoincidentIndexesPreserveArbitrumAndBaseValuation() external {
        uint256[2] memory chainIds = [uint256(42161), uint256(8453)];
        for (uint256 i; i < chainIds.length; i++) {
            vm.chainId(chainIds[i]);
            Config memory config = _buildConfig(true, false, address(0));
            config.native_wrapper = weth;
            M11ProtectorHarnessTest protector = new M11ProtectorHarnessTest(config);
            vm.deal(address(protector), 1 ether);
            weth.mint(address(protector), 1 ether);
            btc.mint(address(protector), 1e8);
            usdc.mint(address(protector), 100e6);

            assertEq(protector.getMainTokenTotalBalance(), 40_250e6);
            assertEq(bridge.tokenToUsd(address(protector), address(weth), 1 ether), 1825e8);
            assertEq(bridge.nativeIndex(address(protector)), bridge.wethIndex(address(protector)));
        }
    }

    function test_ConstructorRejectsMissingNativeWrapper() external {
        Config memory config = _buildConfig(true, false, address(0));
        config.native_wrapper = IERC20Extended(makeAddr("missing native"));

        vm.expectRevert(bytes("E_19"));
        new M11ProtectorHarnessTest(config);
    }

    function test_ConstructorRejectsMissingWeth() external {
        Config memory config = _buildConfig(true, false, address(0));
        config.weth = IERC20Extended(makeAddr("missing weth"));

        vm.expectRevert(bytes("E_19"));
        new M11ProtectorHarnessTest(config);
    }

    function test_ConstructorRejectsSyntheticNativeWrapper() external {
        Config memory config = _buildConfig(true, false, address(0));
        for (uint256 i; i < config.tokens.length; i++) {
            if (address(config.tokens[i].token) == address(pol)) config.tokens[i].is_synthetic = true;
        }

        vm.expectRevert(bytes("E_16"));
        new M11ProtectorHarnessTest(config);
    }

    function _buildConfig(bool btcInBasket, bool ethMain, address reader) internal view returns (Config memory config) {
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = ethMain ? btc : usdc;
        config.native_wrapper = pol;
        config.weth = weth;
        config.usdc = usdc;
        config.action_lock_seconds = 1;
        config.accumulated_decrease_expiry_seconds = 1 days;
        config.accumulated_decrease_limit = 5e16;
        config.action_balance_delta_limit = 1e16;
        config.action_balance_rounding_limit = 1e15;
        config.max_mt_total_tvl = type(uint128).max;
        config.tokens = new TokenConfig[](btcInBasket ? 4 : 3);
        config.tokens[0] = TokenConfig(pol, 18, polUsdFeed, 1 hours / 60, 8, true, false);
        config.tokens[1] = TokenConfig(weth, 18, ethUsdFeed, 1 hours / 60, 8, true, false);
        config.tokens[2] = TokenConfig(usdc, 6, usdcUsdFeed, 1 hours / 60, 8, true, false);
        if (btcInBasket) config.tokens[3] = TokenConfig(btc, 8, btcEthFeed, 1 hours / 60, 18, false, false);
        for (uint256 i; i < config.tokens.length; i++) {
            for (uint256 j = i + 1; j < config.tokens.length; j++) {
                if (address(config.tokens[j].token) < address(config.tokens[i].token)) {
                    (config.tokens[i], config.tokens[j]) = (config.tokens[j], config.tokens[i]);
                }
            }
        }
        if (reader != address(0)) {
            config.protocol_readers = new IProtocolReaderV2[](1);
            config.protocol_readers[0] = IProtocolReaderV2(reader);
            config.contract_permissions = new bytes32[](1);
            config.contract_permissions[0] = bytes32(type(uint256).max);
            config.aux_reader_index = 1;
        }
    }
}
