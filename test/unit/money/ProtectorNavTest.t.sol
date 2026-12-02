// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtocolAction, ActionType, TokenConfig} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {MainTokenKind, ProtectorParams} from "../../helpers/MockProtectorTestBase.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";
import {MockDex} from "../../invariant/utils/MockDex.sol";
import {MockFlashLender} from "../../invariant/utils/MockFlashLender.sol";
import {MockProtocolReader} from "../../invariant/utils/MockProtocolReader.sol";
import {MockBalanceReader} from "./utils/MockBalanceReader.sol";
import {MockAuxReader} from "./utils/MockAuxReader.sol";
import {MoneyUnitTestBase} from "./MoneyUnitTestBase.sol";

contract ProtectorNavTest is MoneyUnitTestBase {
    ProtectorParams internal params = ProtectorParams(MainTokenKind.USDC, 0, 0, 2000, 5000, 30 days, type(uint128).max);

    MockToken internal wbtc;
    MockPriceFeed internal wbtcFeed;
    MockToken internal usdt;
    MockPriceFeed internal usdtFeed;
    IERC20Extended internal syntheticToken = IERC20Extended(makeAddr("syntheticToken"));
    MockPriceFeed internal syntheticFeed;

    MockToken internal auxToken;
    IERC20Extended internal syntheticAuxToken = IERC20Extended(makeAddr("syntheticAuxToken"));
    MockToken internal inactiveAuxToken;

    MockBalanceReader internal balanceReader;
    MockAuxReader internal auxReader;
    MockDex internal dex;
    uint8 internal balanceReaderIndex;
    uint8 internal auxReaderIndex;
    uint8 internal dexReaderIndex;

    uint8 internal wethIndex;
    uint8 internal usdcIndex;
    uint8 internal wbtcIndex;
    uint8 internal usdtIndex;
    uint8 internal syntheticIndex;

    function setUp() public {
        _deployTokens(params);
        wbtc = new MockToken("Wrapped BTC", "WBTC", 8, false);
        wbtcFeed = new MockPriceFeed(60000e8, 8);
        usdt = new MockToken("Tether USD", "USDT", 6, true);
        usdtFeed = new MockPriceFeed(0.999e8, 8);
        syntheticFeed = new MockPriceFeed(2e8, 8);

        auxToken = new MockToken("Aux Token", "AUX", 18, false);
        inactiveAuxToken = new MockToken("Inactive Aux Token", "IAUX", 18, false);
        auxReader = new MockAuxReader();
        auxReader.addAuxToken(auxToken, false, 2e33);
        auxReader.addAuxToken(syntheticAuxToken, true, 5e33);
        auxReader.addAuxToken(inactiveAuxToken, false, 1e33);

        MockToken[] memory dexTokens = new MockToken[](3);
        (dexTokens[0], dexTokens[1], dexTokens[2]) = (usdc, weth, auxToken);
        MockPriceFeed[] memory dexFeeds = new MockPriceFeed[](3);
        (dexFeeds[0], dexFeeds[1], dexFeeds[2]) = (usdcFeed, wethFeed, new MockPriceFeed(2e8, 8));
        dex = new MockDex(dexTokens, dexFeeds, makeAddr("lossReceiver"));
        balanceReader = new MockBalanceReader();

        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](3);
        (readers[0], readers[1], readers[2]) =
        (balanceReader, auxReader, new MockProtocolReader(dex, new MockFlashLender()));
        _sortReaders(readers);
        bytes32[] memory permissions = new bytes32[](3);
        for (uint8 i = 0; i < 3; i++) {
            permissions[i] = bytes32(type(uint256).max);
            if (readers[i] == balanceReader) balanceReaderIndex = i;
            else if (readers[i] == auxReader) auxReaderIndex = i;
            else dexReaderIndex = i;
        }

        TokenConfig[] memory basket = _buildSortedTokenConfigs();
        TokenConfig[] memory tokens = new TokenConfig[](5);
        (tokens[0], tokens[1]) = (basket[0], basket[1]);
        tokens[2] = _buildTokenConfig(wbtc, wbtcFeed);
        tokens[3] = _buildTokenConfig(usdt, usdtFeed);
        tokens[4] = TokenConfig(syntheticToken, 18, syntheticFeed, type(uint16).max, 8, true, true);
        Config memory config = _buildConfig(params, readers, permissions);
        config.tokens = _sortTokens(tokens);
        config.aux_reader_index = auxReaderIndex + 1;
        _deployConfig(config);
        wethIndex = _indexOf(weth);
        usdcIndex = _indexOf(usdc);
        wbtcIndex = _indexOf(wbtc);
        usdtIndex = _indexOf(usdt);
        syntheticIndex = _indexOf(syntheticToken);

        ProtocolAction[] memory actions = new ProtocolAction[](4);
        actions[0] = _readerSlotAction(balanceReaderIndex, 0, hex"00");
        actions[1] = _readerSlotAction(dexReaderIndex, 0, hex"00");
        actions[2] = _readerSlotAction(auxReaderIndex, 0, hex"00");
        actions[3] = _readerSlotAction(auxReaderIndex, 1, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
        vm.warp(block.timestamp + 1);
    }

    function test_GetMainTokenTotalBalance_SumsWalletBalancesAtFeedPrices() public {
        weth.mint(address(protector), 1e18);
        usdc.mint(address(protector), 1000e6);
        wbtc.mint(address(protector), 0.5e8);
        usdt.mint(address(protector), 250e6);

        assertEq(protector.getMainTokenTotalBalance(), 3000e6 + 1000e6 + 30_000e6 + 249_750_000);
    }

    function test_GetMainTokenTotalBalance_CountsNativeBalanceAsWeth() public {
        vm.deal(OUTSIDER, 2 ether);
        vm.prank(OUTSIDER);
        (bool success,) = payable(address(protector)).call{value: 2 ether}("");
        weth.mint(address(protector), 1e18);

        assertTrue(success);
        assertEq(address(protector).balance, 2 ether);
        assertEq(protector.getMainTokenTotalBalance(), 9000e6);
    }

    function test_GetMainTokenTotalBalance_AddsProtocolPositionsAndSubtractsDebts() public {
        usdc.mint(address(protector), 1000e6);
        balanceReader.addBalance(weth, 2e18, false);
        balanceReader.addBalance(wbtc, 0.05e8, true);

        assertEq(protector.getMainTokenTotalBalance(), 1000e6 + 6000e6 - 3000e6);
    }

    function test_GetMainTokenTotalBalance_TokenWithDebtAboveBalanceCountsNegative() public {
        usdc.mint(address(protector), 5000e6);
        weth.mint(address(protector), 0.4e18);
        balanceReader.addBalance(weth, 1e18, true);

        assertEq(protector.getMainTokenTotalBalance(), 5000e6 - 1800e6);
    }

    function test_GetDiscountFactor_ZeroWhenNavIsNotPositive() public {
        assertEq(protector.getDiscountFactor(), DISCOUNT_FACTOR_SCALE);
        _enter(USER, 1000e6, 1000e6);
        balanceReader.addBalance(usdc, 2000e6, true);

        assertEq(protector.getMainTokenTotalBalance(), -1000e6);
        assertEq(protector.getDiscountFactor(), 0);
    }

    function test_GetDiscountFactor_RoundsDown() public {
        _enter(USER, 3, 3);
        usdc.mint(address(protector), 1);

        assertEq(protector.getDiscountFactor(), 1_333_333_333_333_333_333_333_333_333);
    }

    function test_GetMainTokenTotalBalance_CountsSyntheticTokenOnlyThroughReaders() public {
        balanceReader.addBalance(syntheticToken, 10e18, false);

        assertEq(address(syntheticToken).code.length, 0);
        assertEq(protector.getMainTokenTotalBalance(), 20e6);
    }

    function test_GetMainTokenTotalBalance_SkipsFeedOfTokenNotHeld() public {
        usdc.mint(address(protector), 1000e6);
        wethFeed.setAnswer(0);
        vm.mockCallRevert(address(wbtcFeed), abi.encodeCall(IChainlinkAggregator.latestRoundData, ()), "feed down");

        assertEq(protector.getMainTokenTotalBalance(), 1000e6);
    }

    function test_GetMainTokenTotalBalance_RevertsOnNonPositivePriceOfHeldToken() public {
        weth.mint(address(protector), 1);

        wethFeed.setAnswer(0);
        vm.expectRevert(bytes("E_60"));
        protector.getMainTokenTotalBalance();

        wethFeed.setAnswer(-1);
        vm.expectRevert(bytes("E_60"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetMainTokenTotalBalance_RevertsOnStalePriceOfHeldToken() public {
        vm.warp(100 days);
        weth.mint(address(protector), 1e18);
        uint256 heartbeatSeconds = uint256(type(uint16).max) * 60;

        vm.mockCall(
            address(wethFeed),
            abi.encodeCall(IChainlinkAggregator.latestRoundData, ()),
            abi.encode(
                uint80(1),
                int256(3000e8),
                vm.getBlockTimestamp() - heartbeatSeconds,
                vm.getBlockTimestamp() - heartbeatSeconds,
                uint80(1)
            )
        );
        vm.expectRevert(bytes("E_61"));
        protector.getMainTokenTotalBalance();

        vm.mockCall(
            address(wethFeed),
            abi.encodeCall(IChainlinkAggregator.latestRoundData, ()),
            abi.encode(
                uint80(1),
                int256(3000e8),
                vm.getBlockTimestamp(),
                vm.getBlockTimestamp() - heartbeatSeconds + 1,
                uint80(1)
            )
        );
        assertEq(protector.getMainTokenTotalBalance(), 3000e6);
    }

    function test_GetMainTokenTotalBalance_NeedsMainTokenPriceOnlyForOtherTokens() public {
        usdc.mint(address(protector), 1000e6);
        usdcFeed.setAnswer(0);
        assertEq(protector.getMainTokenTotalBalance(), 1000e6);

        weth.mint(address(protector), 1);
        vm.expectRevert(bytes("E_60"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetMainTokenTotalBalance_ReadsEachFeedOncePerCall() public {
        weth.mint(address(protector), 1e18);
        wbtc.mint(address(protector), 1e8);
        balanceReader.addBalance(weth, 1e18, false);

        vm.expectCall(address(usdcFeed), abi.encodeCall(IChainlinkAggregator.latestRoundData, ()), 1);
        vm.expectCall(address(wethFeed), abi.encodeCall(IChainlinkAggregator.latestRoundData, ()), 1);
        assertEq(protector.getMainTokenTotalBalance(), 6000e6 + 60_000e6);
    }

    function test_GetMainTokenTotalBalance_UsesPricesPinnedByBatchForTheRestOfTheTransaction() public {
        weth.mint(address(protector), 1e18);
        usdc.mint(address(protector), 1000e6);
        _runBatch(_readerSlotAction(balanceReaderIndex, 0, hex"00"));

        wethFeed.setAnswer(4000e8);

        assertEq(protector.getMainTokenTotalBalance(), 4000e6);
    }

    function test_GetMainTokenTotalBalance_RevertsOnTokenItCannotPrice() public {
        MockToken strangerToken = new MockToken("Stranger", "STR", 18, false);
        balanceReader.addBalance(strangerToken, 1, false);

        vm.expectRevert(bytes("E_64"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetMainTokenTotalBalance_IgnoresZeroAmountOfUnknownToken() public {
        MockToken strangerToken = new MockToken("Stranger", "STR", 18, false);
        balanceReader.addBalance(strangerToken, 0, false);
        usdc.mint(address(protector), 1000e6);

        assertEq(protector.getMainTokenTotalBalance(), 1000e6);
    }

    function test_GetMainTokenTotalBalance_RevertsOnBalanceAboveInt256() public {
        usdc.mint(address(protector), 2 ** 255);

        vm.expectRevert(bytes("E_04"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetMainTokenTotalBalance_AddsAuxBalanceAtAuxRate() public {
        usdc.mint(address(protector), 100e6);
        auxToken.mint(address(protector), 5e18);

        assertEq(protector.getMainTokenTotalBalance(), 110e6);
    }

    function test_GetMainTokenTotalBalance_SubtractsAuxDebtAtAuxRate() public {
        usdc.mint(address(protector), 100e6);
        balanceReader.addBalance(auxToken, 2e18, true);

        assertEq(protector.getMainTokenTotalBalance(), 96e6);
    }

    function test_GetMainTokenTotalBalance_IgnoresInactiveAuxToken() public {
        usdc.mint(address(protector), 100e6);
        inactiveAuxToken.mint(address(protector), 5e18);

        assertEq(protector.getMainTokenTotalBalance(), 100e6);
    }

    function test_GetMainTokenTotalBalance_RevertsOnZeroRateOfHeldAuxToken() public {
        auxToken.mint(address(protector), 1);
        auxReader.setRate(0, 0);

        vm.expectRevert(bytes("E_62"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetAuxRate_ReadsActiveIndexesFromAuxReader() public {
        assertEq(protector.getAuxRate(0), 2e33);
        assertEq(protector.getAuxRate(1), 5e33);
        assertEq(protector.getAuxRate(2), 0);

        auxReader.setRate(0, 3e33);
        assertEq(protector.getAuxRate(0), 3e33);
    }

    function test_GetAuxRate_UsesRatePinnedByBatchForTheRestOfTheTransaction() public {
        auxReader.setRate(1, 0);
        _runBatch(_readerSlotAction(balanceReaderIndex, 0, hex"00"));

        auxReader.setRate(0, 3e33);
        auxReader.setRate(1, 7e33);

        assertEq(protector.getAuxRate(0), 2e33);
        assertEq(protector.getAuxRate(1), 7e33);
    }

    function test_GetAuxRate_ZeroWithoutAuxReader() public {
        _deploy(params);

        assertEq(protector.AUX_READER(), address(0));
        assertEq(protector.getAuxRate(0), 0);
        assertEq(protector.getAuxTokensInfo(true).length, 0);
    }

    function test_GetAuxTokensInfo_ListsActiveAuxTokensByIndex() public view {
        IERC20Extended[] memory withoutSynthetic = protector.getAuxTokensInfo(false);
        IERC20Extended[] memory withSynthetic = protector.getAuxTokensInfo(true);

        assertEq(withoutSynthetic.length, 3);
        assertEq(address(withoutSynthetic[0]), address(auxToken));
        assertEq(address(withoutSynthetic[1]), address(0));
        assertEq(address(withoutSynthetic[2]), address(0));
        assertEq(address(withSynthetic[0]), address(auxToken));
        assertEq(address(withSynthetic[1]), address(syntheticAuxToken));
        assertEq(address(withSynthetic[2]), address(0));
    }

    function test_PerformMultipleActions_MoveBetweenWalletAndProtocolIsNoChange() public {
        usdc.mint(address(protector), 1000e6);

        _runBatch(
            _dexAction(
                abi.encodeCall(MockDex.deposit, (address(usdc), 400e6, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT)),
                usdc,
                400e6
            )
        );
        assertEq(dex.positions(address(protector), address(usdc)), 400e6);
        assertEq(protector.getMainTokenTotalBalance(), 1000e6);

        _runBatch(
            _dexAction(
                abi.encodeCall(MockDex.withdraw, (address(usdc), 400e6, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT)),
                usdc,
                0
            )
        );
        assertEq(usdc.balanceOf(address(protector)), 1000e6);
        assertEq(protector.getMainTokenTotalBalance(), 1000e6);
    }

    function test_PerformMultipleActions_ProtocolLossIsSeenAsDecrease() public {
        usdc.mint(address(protector), 1000e6);
        weth.mint(address(protector), 1e18);
        _runBatch(
            _dexAction(
                abi.encodeCall(MockDex.deposit, (address(usdc), 400e6, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT)),
                usdc,
                400e6
            )
        );

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _dexAction(
            abi.encodeCall(MockDex.leak, (address(usdc), 10, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT)), usdc, 0
        );
        vm.expectRevert(bytes("E_56"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
    }

    function test_PerformMultipleActions_SwapIntoAndOutOfAuxTokenIsValuedAtAuxRate() public {
        usdc.mint(address(protector), 1000e6);

        _runBatch(
            _dexAction(
                abi.encodeCall(
                    MockDex.swap,
                    (address(usdc), 100e6, address(auxToken), 50e18, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT)
                ),
                usdc,
                100e6
            )
        );
        assertEq(protector.getMainTokenTotalBalance(), 1000e6);

        _runBatch(
            _dexAction(
                abi.encodeCall(
                    MockDex.swap,
                    (address(auxToken), 50e18, address(usdc), 100e6, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT)
                ),
                auxToken,
                50e18
            )
        );
        assertEq(auxToken.balanceOf(address(protector)), 0);
        assertEq(protector.getMainTokenTotalBalance(), 1000e6);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _dexAction(
            abi.encodeCall(
                MockDex.swap,
                (address(usdc), 100e6, address(auxToken), 45e18, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT)
            ),
            usdc,
            100e6
        );
        vm.expectRevert(bytes("E_56"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
    }

    function test_GetMainTokenValue_ConvertsAtFeedPricesAndDecimals() public {
        wethFeed.setAnswer(3000_12345678);

        assertEq(protector.getMainTokenValue(wethIndex, 1.5e18), 4_500_185_185);
        assertEq(protector.getMainTokenValue(wbtcIndex, 1), 600);
        assertEq(protector.getMainTokenValue(usdtIndex, 250e6), 249_750_000);
        assertEq(protector.getMainTokenValue(syntheticIndex, 1e18), 2e6);
    }

    function test_GetMainTokenValue_SkipsFeedsForMainTokenAndZeroAmount() public {
        usdcFeed.setAnswer(0);
        wethFeed.setAnswer(0);

        assertEq(protector.getMainTokenValue(usdcIndex, 123e6), 123e6);
        assertEq(protector.getMainTokenValue(wethIndex, 0), 0);
    }

    function test_GetMainTokenValue_RevertsOnUnknownIndex() public {
        vm.expectRevert(bytes("E_08"));
        protector.getMainTokenValue(5, 1);
    }

    function test_GetTokensInfo_ReturnsTokensPricesAndConfigs() public view {
        (IERC20Extended[] memory tokens, uint256[] memory prices, TokenConfig[] memory configs) =
            protector.getTokensInfo(true, true, false);

        assertEq(tokens.length, 5);
        assertEq(address(tokens[wethIndex]), address(weth));
        assertEq(address(tokens[syntheticIndex]), address(syntheticToken));
        assertEq(prices[wethIndex], 3000e8);
        assertEq(prices[usdcIndex], 1e8);
        assertEq(prices[wbtcIndex], 60000e8);
        assertEq(prices[usdtIndex], 0.999e8);
        assertEq(prices[syntheticIndex], 2e8);
        assertEq(address(configs[usdtIndex].token), address(usdt));
        assertEq(address(configs[usdtIndex].price_feed), address(usdtFeed));
        assertEq(configs[usdtIndex].token_decimals, 6);
        assertTrue(configs[syntheticIndex].is_synthetic);
    }

    function test_GetTokensInfo_SkipsSyntheticTokensAndUnrequestedParts() public view {
        (IERC20Extended[] memory tokens, uint256[] memory prices, TokenConfig[] memory configs) =
            protector.getTokensInfo(false, false, true);

        assertEq(tokens.length, 5);
        assertEq(address(tokens[syntheticIndex]), address(0));
        assertEq(address(tokens[wbtcIndex]), address(wbtc));
        assertEq(prices.length, 0);
        assertEq(configs.length, 0);
    }

    function test_GetTokensInfo_RevertsOnBrokenFeedOnlyWhenPricesRequested() public {
        wbtcFeed.setAnswer(0);

        (IERC20Extended[] memory tokens,,) = protector.getTokensInfo(false, true, false);
        assertEq(address(tokens[wbtcIndex]), address(wbtc));

        vm.expectRevert(bytes("E_60"));
        protector.getTokensInfo(true, false, false);
    }

    function test_GetProtocolReader_RevertsOnUnknownIndex() public {
        assertEq(address(protector.getProtocolReader(balanceReaderIndex)), address(balanceReader));

        vm.expectRevert(bytes("E_09"));
        protector.getProtocolReader(3);
    }

    function test_GetMainTokenValue_BridgesEthDenominatedFeedThroughWethInUsdProtector() public {
        MockToken stakedEth = new MockToken("Staked ETH", "XETH", 18, false);
        TokenConfig[] memory tokens = new TokenConfig[](3);
        tokens[0] = _buildTokenConfig(weth, wethFeed);
        tokens[1] = _buildTokenConfig(usdc, usdcFeed);
        tokens[2] = TokenConfig(stakedEth, 18, new MockPriceFeed(1.2e18, 18), type(uint16).max, 18, false, false);
        Config memory config = _buildConfig(params, new IProtocolReaderV2[](0), new bytes32[](0));
        config.tokens = _sortTokens(tokens);
        _deployConfig(config);

        assertEq(protector.getMainTokenValue(_indexOf(stakedEth), 2e18), 7200e6);
    }

    function test_GetMainTokenValue_BridgesUsdFeedsThroughWethInEthDenominatedProtector() public {
        MockToken stakedEth = new MockToken("Staked ETH", "XETH", 18, false);
        mainToken = new MockToken("Restaked ETH", "METH", 18, false);
        mainTokenFeed = new MockPriceFeed(1.05e18, 18);
        TokenConfig[] memory tokens = new TokenConfig[](4);
        tokens[0] = _buildTokenConfig(weth, wethFeed);
        tokens[1] = _buildTokenConfig(usdc, usdcFeed);
        tokens[2] = TokenConfig(stakedEth, 18, new MockPriceFeed(1.2e18, 18), type(uint16).max, 18, false, false);
        tokens[3] = TokenConfig(mainToken, 18, mainTokenFeed, type(uint16).max, 18, false, false);
        Config memory config = _buildConfig(params, new IProtocolReaderV2[](0), new bytes32[](0));
        config.tokens = _sortTokens(tokens);
        _deployConfig(config);

        assertEq(protector.getMainTokenValue(_indexOf(usdc), 1000e6), 317_460_317_460_317_460);
        assertEq(protector.getMainTokenValue(_indexOf(weth), 1e18), 952_380_952_380_952_380);
        assertEq(protector.getMainTokenValue(_indexOf(stakedEth), 1e18), 1_142_857_142_857_142_857);
    }

    function _dexAction(bytes memory data, MockToken approvedToken, uint256 approvedAmount)
        internal
        view
        returns (ProtocolAction memory action)
    {
        action = _readerSlotAction(dexReaderIndex, 0, "");
        action.contract_index = 0;
        action.data = data;
        action.approved_tokens = new IERC20Extended[](1);
        action.approved_tokens[0] = approvedToken;
        action.approved_amounts = new uint256[](1);
        action.approved_amounts[0] = approvedAmount;
    }
}
