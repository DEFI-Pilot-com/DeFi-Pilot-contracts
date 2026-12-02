// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {stdError} from "forge-std/Test.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {
    ProtectorV2,
    ProtectorExtension,
    ProtocolAction,
    Config,
    TokenConfig,
    AUX_BALANCE_OFFSET
} from "../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {AuxRateReader} from "../../src/protocolReaders/AuxRateReader.sol";
import {OraclePriceMath} from "../../src/protocolReaders/libraries/OraclePriceMath.sol";
import {MockProtectorTestBase, MainTokenKind, ProtectorParams} from "../helpers/MockProtectorTestBase.sol";
import {MockToken} from "../helpers/MockToken.sol";
import {MockPriceFeed} from "../helpers/MockPriceFeed.sol";

contract OraclePriceMathHarness {
    function normalizedPrice(
        uint256[] memory prices,
        TokenConfig[] memory configs,
        uint8 tokenIndex,
        ProtectorV2 protector
    ) external view returns (uint256, uint256) {
        return OraclePriceMath.normalizedPrice(prices, configs, tokenIndex, protector);
    }

    function normalizedPriceAux(
        uint256[] memory prices,
        TokenConfig[] memory configs,
        uint8 auxIndex,
        ProtectorV2 protector
    ) external view returns (uint256, uint256) {
        return OraclePriceMath.normalizedPriceAux(prices, configs, auxIndex, protector);
    }

    function normalizedPriceBySlot(
        uint256[] memory prices,
        TokenConfig[] memory configs,
        uint16 slot,
        ProtectorV2 protector
    ) external view returns (uint256, uint256) {
        return OraclePriceMath.normalizedPriceBySlot(prices, configs, slot, protector);
    }

    function fairSqrtPriceX96(
        uint256[] memory prices,
        TokenConfig[] memory configs,
        uint16 slot0,
        uint16 slot1,
        ProtectorV2 protector
    ) external view returns (uint160) {
        return OraclePriceMath.fairSqrtPriceX96(prices, configs, slot0, slot1, protector);
    }
}

contract OraclePriceMathTest is MockProtectorTestBase {
    uint8 internal constant ARB_AUX_INDEX = 0;
    uint256 internal constant Q192 = 1 << 192;
    uint256 internal constant HOLDER_DEPOSIT = 10_000e6;

    OraclePriceMathHarness internal harness;
    AuxRateReader internal auxReader;
    address internal AUX_ADMIN = makeAddr("auxAdmin");
    address internal HOLDER = makeAddr("holder");
    MockToken internal arb;
    uint256[] internal prices;
    TokenConfig[] internal configs;
    uint8 internal usdcIndex;
    uint8 internal wethIndex;

    function setUp() public {
        ProtectorParams memory params = ProtectorParams(MainTokenKind.USDC, 0, 0, 0, 0, 0, type(uint128).max);
        _deployTokens(params);
        harness = new OraclePriceMathHarness();
        auxReader = new AuxRateReader(AUX_ADMIN);
        arb = new MockToken("Arbitrum", "ARB", 18, false);
        AuxRateReader.AuxFeed[] memory feeds = new AuxRateReader.AuxFeed[](1);
        feeds[0] = AuxRateReader.AuxFeed(IChainlinkAggregator(address(new MockPriceFeed(0.5e8, 8))), type(uint16).max);
        vm.prank(AUX_ADMIN);
        auxReader.addAuxToken(IERC20Extended(address(arb)), false, 18, true, 0.01e18, 100e18, feeds);

        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(auxReader));
        Config memory config = _buildConfig(params, readers, new bytes32[](1));
        config.action_lock_seconds = 1;
        config.aux_reader_index = 1;
        protector = new ProtectorV2(config);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");

        mainToken.mint(HOLDER, HOLDER_DEPOSIT);
        vm.prank(HOLDER);
        mainToken.approve(address(protector), HOLDER_DEPOSIT);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(HOLDER_DEPOSIT, HOLDER, "");

        usdcIndex = protector.USDC_INDEX();
        wethIndex = protector.WETH_INDEX();
        (, uint256[] memory basketPrices, TokenConfig[] memory basketConfigs) =
            protector.getTokensInfo(true, true, false);
        prices = basketPrices;
        for (uint256 i = 0; i < basketConfigs.length; i++) {
            configs.push(basketConfigs[i]);
        }
    }

    function test_NormalizedPrice_UsdTokenIsFeedPricePerSmallestUnit() public view {
        (uint256 numerator, uint256 scale) = harness.normalizedPrice(prices, configs, usdcIndex, protector);

        _assertUsdValue(numerator, scale, 1, 6);
    }

    function test_NormalizedPrice_WethIsFeedPricePerWei() public view {
        (uint256 numerator, uint256 scale) = harness.normalizedPrice(prices, configs, wethIndex, protector);

        _assertUsdValue(numerator, scale, 3000, 18);
    }

    function test_NormalizedPrice_EthDenominatedTokenIsConvertedThroughWeth() public {
        configs[usdcIndex].is_usd_denominated = false;
        configs[usdcIndex].feed_decimals = 18;
        configs[usdcIndex].token_decimals = 18;
        prices[usdcIndex] = 1.2e18;

        (uint256 numerator, uint256 scale) = harness.normalizedPrice(prices, configs, usdcIndex, protector);

        // 1.2 ETH x 3000 USD per 1e18 units
        _assertUsdValue(numerator, scale, 3600, 18);
    }

    function test_NormalizedPrice_EthTokenOnBnbChainIsConvertedThroughEthNotWrappedNative() public {
        MockToken wbnb = new MockToken("Wrapped BNB", "WBNB", 18, false);
        MockToken wstEth = new MockToken("Wrapped stETH", "wstETH", 18, false);
        Config memory config = _buildConfig(
            ProtectorParams(MainTokenKind.USDC, 0, 0, 0, 0, 0, 0), new IProtocolReaderV2[](0), new bytes32[](0)
        );
        config.action_lock_seconds = 1;
        config.native_wrapper = IERC20Extended(address(wbnb));
        TokenConfig[] memory tokens = new TokenConfig[](4);
        tokens[0] = config.tokens[0];
        tokens[1] = config.tokens[1];
        tokens[2] = _buildTokenConfig(wbnb, new MockPriceFeed(600e8, 8));
        tokens[3] = _buildTokenConfig(wstEth, new MockPriceFeed(1.2e18, 18));
        tokens[3].feed_decimals = 18;
        tokens[3].is_usd_denominated = false;
        for (uint256 i = 1; i < tokens.length; i++) {
            for (uint256 j = i; j > 0 && tokens[j].token < tokens[j - 1].token; j--) {
                (tokens[j], tokens[j - 1]) = (tokens[j - 1], tokens[j]);
            }
        }
        config.tokens = tokens;
        ProtectorV2 bnbProtector = new ProtectorV2(config);
        uint8 wstEthIndex;
        for (uint8 i = 0; i < tokens.length; i++) {
            if (tokens[i].token == IERC20Extended(address(wstEth))) wstEthIndex = i;
        }
        (, uint256[] memory bnbPrices, TokenConfig[] memory bnbConfigs) = bnbProtector.getTokensInfo(true, true, false);

        (uint256 numerator, uint256 scale) = harness.normalizedPrice(bnbPrices, bnbConfigs, wstEthIndex, bnbProtector);

        // Owner rule 56: native via WBNB, ETH-denominated feeds via ETH/USD. 1.2 ETH x 3000 USD per 1e18 units
        assertEq(numerator * 1e18, 3600 * 10 ** scale, "D-VW-6: priced through BNB/USD instead of ETH/USD");
    }

    function test_NormalizedPriceAux_IsAuxRateTimesMainTokenValue() public {
        _activateArb();

        (uint256 numerator, uint256 scale) = harness.normalizedPriceAux(prices, configs, ARB_AUX_INDEX, protector);

        // 0.5 USD per 1e18 ARB units
        _assertUsdValue(numerator, scale, 5, 19);
    }

    function test_NormalizedPriceAux_RevertsOnInactiveAuxIndex() public {
        vm.expectRevert(bytes("OPM: zero aux rate"));
        harness.normalizedPriceAux(prices, configs, ARB_AUX_INDEX, protector);
    }

    function test_NormalizedPriceBySlot_SplitsBasketAndAuxAtOffset() public {
        _activateArb();

        (uint256 basketNumerator, uint256 basketScale) =
            harness.normalizedPriceBySlot(prices, configs, usdcIndex, protector);
        (uint256 auxNumerator, uint256 auxScale) =
            harness.normalizedPriceBySlot(prices, configs, AUX_BALANCE_OFFSET + ARB_AUX_INDEX, protector);

        _assertUsdValue(basketNumerator, basketScale, 1, 6);
        _assertUsdValue(auxNumerator, auxScale, 5, 19);
    }

    function test_FairSqrtPriceX96_IsSqrtOfToken1UnitsPerToken0Unit() public view {
        uint160 sqrtPriceX96 = harness.fairSqrtPriceX96(prices, configs, usdcIndex, wethIndex, protector);

        // 1 USDC = 1/3000 ETH: 1e18 / 3000 / 1e6 wei per USDC unit = 333 333 333.33
        assertEq(Math.mulDiv(sqrtPriceX96, sqrtPriceX96, Q192), 333_333_333);
    }

    function test_FairSqrtPriceX96_SwappedTokensGiveReciprocalPrice() public view {
        uint160 usdcWeth = harness.fairSqrtPriceX96(prices, configs, usdcIndex, wethIndex, protector);
        uint160 wethUsdc = harness.fairSqrtPriceX96(prices, configs, wethIndex, usdcIndex, protector);

        assertApproxEqRel(uint256(usdcWeth) * uint256(wethUsdc), Q192, 1e6);
    }

    function test_FairSqrtPriceX96_AuxTokenSlot() public {
        _activateArb();

        uint160 sqrtPriceX96 =
            harness.fairSqrtPriceX96(prices, configs, AUX_BALANCE_OFFSET + ARB_AUX_INDEX, usdcIndex, protector);

        // 0.5 USD per 1e18 ARB units = 5e-13 USDC units per ARB unit
        assertApproxEqAbs(sqrtPriceX96, Math.sqrt(Q192 / 2e12), 1);
    }

    function test_FairSqrtPriceX96_RatioAboveTwoPow64KeepsPrecision() public {
        configs[usdcIndex].token_decimals = 8;
        prices[usdcIndex] = 60_000e8;
        configs[wethIndex].token_decimals = 18;
        prices[wethIndex] = 100;

        uint160 sqrtPriceX96 = harness.fairSqrtPriceX96(prices, configs, usdcIndex, wethIndex, protector);

        // 60 000 USD per 1e8 units against 1e-6 USD per 1e18 units: 6e20 token1 units per token0 unit
        assertApproxEqRel(Math.mulDiv(sqrtPriceX96, sqrtPriceX96, Q192), 6e20, 1e3);
    }

    function test_FairSqrtPriceX96_RatioJustBelowTwoPow128FitsUint160() public {
        _setPlainUsdConfig(usdcIndex, 3e38);
        _setPlainUsdConfig(wethIndex, 1);

        uint160 sqrtPriceX96 = harness.fairSqrtPriceX96(prices, configs, usdcIndex, wethIndex, protector);

        assertApproxEqRel(Math.mulDiv(sqrtPriceX96, sqrtPriceX96, Q192), 3e38, 1e3);
    }

    function test_FairSqrtPriceX96_RevertsOnRatioOfTwoPow128() public {
        _setPlainUsdConfig(usdcIndex, 1 << 128);
        _setPlainUsdConfig(wethIndex, 1);

        vm.expectRevert(bytes("OPM: sqrtPriceX96 overflow"));
        harness.fairSqrtPriceX96(prices, configs, usdcIndex, wethIndex, protector);
    }

    function test_FairSqrtPriceX96_RevertsOnZeroPrice() public {
        prices[wethIndex] = 0;

        vm.expectRevert(bytes("OPM: zero price"));
        harness.fairSqrtPriceX96(prices, configs, usdcIndex, wethIndex, protector);
    }

    function test_FairSqrtPriceX96_RevertsOnInactiveAuxSlot() public {
        vm.expectRevert(bytes("OPM: zero aux rate"));
        harness.fairSqrtPriceX96(prices, configs, usdcIndex, AUX_BALANCE_OFFSET + ARB_AUX_INDEX, protector);
    }

    function test_FairSqrtPriceX96_RevertsOnScaleAlignmentOverflow() public {
        configs[wethIndex].feed_decimals = 70;

        vm.expectRevert(stdError.arithmeticError);
        harness.fairSqrtPriceX96(prices, configs, usdcIndex, wethIndex, protector);
    }

    function test_FairSqrtPriceX96_Token0WithLargerScale() public {
        configs[usdcIndex].token_decimals = 30;
        prices[usdcIndex] = 1e8;
        _setPlainUsdConfig(wethIndex, 1);

        uint160 sqrtPriceX96 = harness.fairSqrtPriceX96(prices, configs, usdcIndex, wethIndex, protector);

        // 1 USD per 1e30 units against 1 USD per unit: price 1e-30, sqrt 1e-15
        assertApproxEqAbs(sqrtPriceX96, Math.sqrt(Q192 / 1e30), 1);
    }

    function _activateArb() internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(ARB_AUX_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function _setPlainUsdConfig(uint8 index, uint256 price) internal {
        configs[index].token_decimals = 0;
        configs[index].feed_decimals = 0;
        configs[index].is_usd_denominated = true;
        prices[index] = price;
    }

    function _assertUsdValue(uint256 numerator, uint256 scale, uint256 expectedNumerator, uint256 expectedScale)
        internal
        pure
    {
        assertEq(numerator * 10 ** expectedScale, expectedNumerator * 10 ** scale, "USD value of one smallest unit");
    }
}
