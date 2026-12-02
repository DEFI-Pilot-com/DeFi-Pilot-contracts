// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {stdError} from "forge-std/Test.sol";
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
import {
    Balances,
    BalanceReport,
    newReport,
    allocateBalances,
    findPriceSlot,
    isAccountable
} from "../../src/protocolReaders/libraries/BalanceAccumulator.sol";
import {MockProtectorTestBase, MainTokenKind, ProtectorParams} from "../helpers/MockProtectorTestBase.sol";
import {MockToken} from "../helpers/MockToken.sol";
import {MockPriceFeed} from "../helpers/MockPriceFeed.sol";

contract BalanceAccumulatorHarness {
    function report(uint256 capacity, IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt)
        external
        pure
        returns (BalanceReport memory balanceReport)
    {
        balanceReport = newReport(capacity);
        for (uint256 i = 0; i < tokens.length; i++) {
            balanceReport.reportBalance(tokens[i], amounts[i], isDebt[i]);
        }
    }

    function allocate(ProtectorV2 protector) external view returns (Balances memory) {
        return allocateBalances(protector);
    }

    function accumulate(
        ProtectorV2 protector,
        IERC20Extended[] memory tokens,
        uint256[] memory amounts,
        bool[] memory isDebt
    ) external view returns (IERC20Extended[] memory, uint256[] memory, bool[] memory) {
        Balances memory balances = allocateBalances(protector);
        for (uint256 i = 0; i < tokens.length; i++) {
            balances.addBalance(tokens[i], amounts[i], isDebt[i]);
        }
        return balances.toArrays();
    }

    function accumulateReport(
        ProtectorV2 protector,
        IERC20Extended[] memory tokens,
        uint256[] memory amounts,
        bool[] memory isDebt
    ) external view returns (IERC20Extended[] memory, uint256[] memory, bool[] memory) {
        BalanceReport memory balanceReport = newReport(tokens.length);
        for (uint256 i = 0; i < tokens.length; i++) {
            balanceReport.reportBalance(tokens[i], amounts[i], isDebt[i]);
        }
        Balances memory balances = allocateBalances(protector);
        balances.addAll(balanceReport);
        return balances.toArrays();
    }

    function findSlot(ProtectorV2 protector, IERC20Extended[] memory basket, IERC20Extended token)
        external
        view
        returns (bool, uint16)
    {
        return findPriceSlot(protector, basket, token);
    }

    function priceSlot(ProtectorV2 protector, IERC20Extended[] memory basket, IERC20Extended token)
        external
        view
        returns (bool, uint16)
    {
        return allocateBalances(protector).priceSlot(basket, token);
    }

    function accountable(ProtectorV2 protector, IERC20Extended token) external view returns (bool) {
        return isAccountable(allocateBalances(protector), token);
    }
}

contract BalanceAccumulatorTest is MockProtectorTestBase {
    uint8 internal constant ARB_AUX_INDEX = 0;
    uint8 internal constant CBBTC_AUX_INDEX = 1;
    uint8 internal constant INDEX_AUX_INDEX = 2;
    uint256 internal constant HOLDER_DEPOSIT = 10_000e6;

    BalanceAccumulatorHarness internal harness;
    AuxRateReader internal auxReader;
    address internal AUX_ADMIN = makeAddr("auxAdmin");
    address internal HOLDER = makeAddr("holder");
    MockToken internal arb;
    MockToken internal cbBtc;
    IERC20Extended internal indexToken = IERC20Extended(makeAddr("gmxIndexToken"));
    IERC20Extended internal stranger = IERC20Extended(makeAddr("strangerToken"));
    IERC20Extended internal usdcToken;
    IERC20Extended internal wethToken;

    function setUp() public {
        ProtectorParams memory params = ProtectorParams(MainTokenKind.USDC, 0, 0, 0, 0, 0, type(uint128).max);
        _deployTokens(params);
        harness = new BalanceAccumulatorHarness();
        auxReader = new AuxRateReader(AUX_ADMIN);
        arb = new MockToken("Arbitrum", "ARB", 18, false);
        cbBtc = new MockToken("Coinbase BTC", "cbBTC", 8, false);
        AuxRateReader.AuxFeed[] memory feeds = new AuxRateReader.AuxFeed[](1);
        feeds[0] = AuxRateReader.AuxFeed(IChainlinkAggregator(address(new MockPriceFeed(1e8, 8))), type(uint16).max);
        vm.startPrank(AUX_ADMIN);
        auxReader.addAuxToken(IERC20Extended(address(arb)), false, 18, true, 0.01e18, 100e18, feeds);
        auxReader.addAuxToken(IERC20Extended(address(cbBtc)), false, 8, true, 0.01e18, 100e18, feeds);
        auxReader.addAuxToken(indexToken, true, 30, true, 0.01e18, 100e18, feeds);
        vm.stopPrank();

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

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(ARB_AUX_INDEX, hex"00");
        actions[1] = _activateContract(INDEX_AUX_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        usdcToken = IERC20Extended(address(usdc));
        wethToken = IERC20Extended(address(weth));
    }

    function test_NewReport_IsEmptyWithRequestedCapacity() public view {
        IERC20Extended[] memory noTokens = new IERC20Extended[](0);

        BalanceReport memory balanceReport = harness.report(3, noTokens, new uint256[](0), new bool[](0));

        assertEq(balanceReport.count, 0);
        assertEq(balanceReport.tokens.length, 3);
        assertEq(balanceReport.amounts.length, 3);
        assertEq(balanceReport.is_debt.length, 3);
    }

    function test_ReportBalance_MergesSameTokenAndDebtFlag() public view {
        IERC20Extended[] memory tokens = new IERC20Extended[](4);
        (tokens[0], tokens[1], tokens[2], tokens[3]) = (usdcToken, usdcToken, usdcToken, wethToken);
        uint256[] memory amounts = new uint256[](4);
        (amounts[0], amounts[1], amounts[2], amounts[3]) = (1, 2, 5, 7);
        bool[] memory isDebt = new bool[](4);
        (isDebt[0], isDebt[1], isDebt[2], isDebt[3]) = (false, false, true, false);

        BalanceReport memory balanceReport = harness.report(3, tokens, amounts, isDebt);

        assertEq(balanceReport.count, 3);
        assertEq(address(balanceReport.tokens[0]), address(usdc));
        assertEq(balanceReport.amounts[0], 3);
        assertFalse(balanceReport.is_debt[0]);
        assertEq(address(balanceReport.tokens[1]), address(usdc));
        assertEq(balanceReport.amounts[1], 5);
        assertTrue(balanceReport.is_debt[1]);
        assertEq(address(balanceReport.tokens[2]), address(weth));
        assertEq(balanceReport.amounts[2], 7);
    }

    function test_ReportBalance_SkipsZeroAmountAndZeroToken() public view {
        IERC20Extended[] memory tokens = new IERC20Extended[](4);
        (tokens[0], tokens[1], tokens[2], tokens[3]) = (usdcToken, IERC20Extended(address(0)), wethToken, wethToken);
        uint256[] memory amounts = new uint256[](4);
        (amounts[0], amounts[1], amounts[2], amounts[3]) = (0, 4, 0, 0);
        bool[] memory isDebt = new bool[](4);
        (isDebt[0], isDebt[1], isDebt[2], isDebt[3]) = (false, false, true, false);

        BalanceReport memory balanceReport = harness.report(1, tokens, amounts, isDebt);

        assertEq(balanceReport.count, 0);
    }

    function test_ReportBalance_KeepsTokensThatCanNotBePriced() public view {
        IERC20Extended[] memory tokens = new IERC20Extended[](4);
        (tokens[0], tokens[1], tokens[2], tokens[3]) = (stranger, stranger, stranger, stranger);
        uint256[] memory amounts = new uint256[](4);
        (amounts[0], amounts[1], amounts[2], amounts[3]) = (1, 1, 1, 1);

        BalanceReport memory balanceReport = harness.report(1, tokens, amounts, new bool[](4));

        assertEq(balanceReport.count, 1);
        assertEq(address(balanceReport.tokens[0]), address(stranger));
        assertEq(balanceReport.amounts[0], 4);
    }

    function test_ReportBalance_PanicsPastCapacity() public {
        IERC20Extended[] memory tokens = new IERC20Extended[](4);
        (tokens[0], tokens[1], tokens[2], tokens[3]) = (usdcToken, wethToken, wethToken, wethToken);
        uint256[] memory amounts = new uint256[](4);
        (amounts[0], amounts[1], amounts[2], amounts[3]) = (1, 1, 1, 1);

        vm.expectRevert(stdError.indexOOBError);
        harness.report(1, tokens, amounts, new bool[](4));
    }

    function test_AllocateBalances_LoadsBasketAndActiveNonSyntheticAuxTokens() public view {
        Balances memory balances = harness.allocate(protector);

        assertEq(balances.basket.length, 2);
        assertEq(address(balances.basket[protector.USDC_INDEX()]), address(usdc));
        assertEq(address(balances.basket[protector.WETH_INDEX()]), address(weth));
        assertEq(balances.aux.length, 3);
        assertEq(address(balances.aux[ARB_AUX_INDEX]), address(arb));
        assertEq(address(balances.aux[CBBTC_AUX_INDEX]), address(0), "inactive");
        assertEq(address(balances.aux[INDEX_AUX_INDEX]), address(0), "synthetic");
        assertEq(balances.tokens.length, 10, "asset and debt entry per basket token and aux slot");
        assertEq(balances.count, 0);
    }

    function test_AllocateBalances_BasketIncludesSyntheticBasketToken() public {
        IERC20Extended syntheticToken = IERC20Extended(makeAddr("syntheticBasketToken"));
        Config memory config = _buildConfig(
            ProtectorParams(MainTokenKind.USDC, 0, 0, 0, 0, 0, 0), new IProtocolReaderV2[](0), new bytes32[](0)
        );
        config.action_lock_seconds = 1;
        TokenConfig[] memory tokens = new TokenConfig[](3);
        tokens[0] = config.tokens[0];
        tokens[1] = config.tokens[1];
        tokens[2] =
            TokenConfig(syntheticToken, 18, IChainlinkAggregator(address(usdcFeed)), type(uint16).max, 8, true, true);
        for (uint256 i = 2; i > 0 && tokens[i].token < tokens[i - 1].token; i--) {
            (tokens[i], tokens[i - 1]) = (tokens[i - 1], tokens[i]);
        }
        config.tokens = tokens;
        ProtectorV2 syntheticProtector = new ProtectorV2(config);

        Balances memory balances = harness.allocate(syntheticProtector);
        IERC20Extended[] memory reportedTokens = new IERC20Extended[](1);
        reportedTokens[0] = syntheticToken;
        uint256[] memory reportedAmounts = new uint256[](1);
        reportedAmounts[0] = 9;
        (IERC20Extended[] memory reported, uint256[] memory amounts,) =
            harness.accumulate(syntheticProtector, reportedTokens, reportedAmounts, new bool[](1));

        assertEq(balances.basket.length, 3);
        assertEq(balances.aux.length, 0);
        assertEq(balances.tokens.length, 6);
        assertEq(reported.length, 1);
        assertEq(address(reported[0]), address(syntheticToken));
        assertEq(amounts[0], 9);
    }

    function test_AddBalance_MergesAccountableEntriesAndTrims() public view {
        IERC20Extended[] memory tokens = new IERC20Extended[](4);
        (tokens[0], tokens[1], tokens[2], tokens[3]) = (usdcToken, IERC20Extended(address(arb)), usdcToken, usdcToken);
        uint256[] memory amounts = new uint256[](4);
        (amounts[0], amounts[1], amounts[2], amounts[3]) = (1, 5, 2, 4);
        bool[] memory isDebt = new bool[](4);
        (isDebt[0], isDebt[1], isDebt[2], isDebt[3]) = (false, false, false, true);

        (IERC20Extended[] memory reported, uint256[] memory reportedAmounts, bool[] memory reportedDebt) =
            harness.accumulate(protector, tokens, amounts, isDebt);

        assertEq(reported.length, 3);
        assertEq(reportedAmounts.length, 3);
        assertEq(reportedDebt.length, 3);
        assertEq(address(reported[0]), address(usdc));
        assertEq(reportedAmounts[0], 3);
        assertFalse(reportedDebt[0]);
        assertEq(address(reported[1]), address(arb));
        assertEq(reportedAmounts[1], 5);
        assertEq(address(reported[2]), address(usdc));
        assertEq(reportedAmounts[2], 4);
        assertTrue(reportedDebt[2]);
    }

    function test_AddBalance_DropsAssetInTokenThatCanNotBePriced() public view {
        IERC20Extended[] memory tokens = new IERC20Extended[](4);
        (tokens[0], tokens[1], tokens[2], tokens[3]) = (stranger, cbBtc, indexToken, wethToken);
        uint256[] memory amounts = new uint256[](4);
        (amounts[0], amounts[1], amounts[2], amounts[3]) = (1, 2, 3, 4);

        (IERC20Extended[] memory reported, uint256[] memory reportedAmounts,) =
            harness.accumulate(protector, tokens, amounts, new bool[](4));

        assertEq(reported.length, 1, "unknown, inactive aux and synthetic aux assets are skipped");
        assertEq(address(reported[0]), address(weth));
        assertEq(reportedAmounts[0], 4);
    }

    function test_AddBalance_RevertsOnDebtInTokenThatCanNotBePriced() public {
        IERC20Extended[] memory tokens = new IERC20Extended[](1);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 1;
        bool[] memory isDebt = new bool[](1);
        isDebt[0] = true;

        tokens[0] = stranger;
        vm.expectRevert(bytes("BAL: debt token"));
        harness.accumulate(protector, tokens, amounts, isDebt);

        tokens[0] = IERC20Extended(address(cbBtc));
        vm.expectRevert(bytes("BAL: debt token"));
        harness.accumulate(protector, tokens, amounts, isDebt);
    }

    function test_AddBalance_SkipsZeroAmountAndZeroToken() public view {
        IERC20Extended[] memory tokens = new IERC20Extended[](4);
        (tokens[0], tokens[1], tokens[2], tokens[3]) = (usdcToken, IERC20Extended(address(0)), stranger, wethToken);
        uint256[] memory amounts = new uint256[](4);
        (amounts[0], amounts[1], amounts[2], amounts[3]) = (0, 1, 0, 0);
        bool[] memory isDebt = new bool[](4);
        (isDebt[0], isDebt[1], isDebt[2], isDebt[3]) = (true, true, true, true);

        (IERC20Extended[] memory reported,,) = harness.accumulate(protector, tokens, amounts, isDebt);

        assertEq(reported.length, 0);
    }

    function test_AddBalance_FillsWholeCapacity() public {
        Config memory config = _buildConfig(
            ProtectorParams(MainTokenKind.USDC, 0, 0, 0, 0, 0, 0), new IProtocolReaderV2[](0), new bytes32[](0)
        );
        config.action_lock_seconds = 1;
        ProtectorV2 plainProtector = new ProtectorV2(config);
        IERC20Extended[] memory tokens = new IERC20Extended[](4);
        (tokens[0], tokens[1], tokens[2], tokens[3]) = (usdcToken, usdcToken, wethToken, wethToken);
        uint256[] memory amounts = new uint256[](4);
        (amounts[0], amounts[1], amounts[2], amounts[3]) = (1, 2, 3, 4);
        bool[] memory isDebt = new bool[](4);
        (isDebt[0], isDebt[1], isDebt[2], isDebt[3]) = (false, true, false, true);

        (IERC20Extended[] memory reported, uint256[] memory reportedAmounts, bool[] memory reportedDebt) =
            harness.accumulate(plainProtector, tokens, amounts, isDebt);

        assertEq(reported.length, 4);
        assertEq(address(reported[3]), address(weth));
        assertEq(reportedAmounts[3], 4);
        assertTrue(reportedDebt[3]);
    }

    function test_AddAll_MergesLibraryReportThroughTheFilter() public view {
        IERC20Extended[] memory tokens = new IERC20Extended[](4);
        (tokens[0], tokens[1], tokens[2], tokens[3]) = (usdcToken, stranger, usdcToken, IERC20Extended(address(arb)));
        uint256[] memory amounts = new uint256[](4);
        (amounts[0], amounts[1], amounts[2], amounts[3]) = (1, 2, 3, 6);

        (IERC20Extended[] memory reported, uint256[] memory reportedAmounts,) =
            harness.accumulateReport(protector, tokens, amounts, new bool[](4));

        assertEq(reported.length, 2);
        assertEq(address(reported[0]), address(usdc));
        assertEq(reportedAmounts[0], 4);
        assertEq(address(reported[1]), address(arb));
        assertEq(reportedAmounts[1], 6);
    }

    function test_AddAll_RevertsOnReportedDebtInTokenThatCanNotBePriced() public {
        IERC20Extended[] memory tokens = new IERC20Extended[](1);
        tokens[0] = stranger;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 1;
        bool[] memory isDebt = new bool[](1);
        isDebt[0] = true;

        vm.expectRevert(bytes("BAL: debt token"));
        harness.accumulateReport(protector, tokens, amounts, isDebt);
    }

    function test_FindPriceSlot_BasketIndexThenAuxOffset() public view {
        (IERC20Extended[] memory basket,,) = protector.getTokensInfo(false, false, true);

        (bool usdcFound, uint16 usdcSlot) = harness.findSlot(protector, basket, usdcToken);
        (bool arbFound, uint16 arbSlot) = harness.findSlot(protector, basket, IERC20Extended(address(arb)));
        (bool cbBtcFound, uint16 cbBtcSlot) = harness.findSlot(protector, basket, IERC20Extended(address(cbBtc)));
        (bool indexFound,) = harness.findSlot(protector, basket, indexToken);
        (bool strangerFound,) = harness.findSlot(protector, basket, stranger);

        assertTrue(usdcFound);
        assertEq(usdcSlot, protector.USDC_INDEX());
        assertTrue(arbFound);
        assertEq(arbSlot, AUX_BALANCE_OFFSET + ARB_AUX_INDEX);
        assertFalse(cbBtcFound, "inactive aux");
        assertEq(cbBtcSlot, 0);
        assertFalse(indexFound, "synthetic aux");
        assertFalse(strangerFound);
    }

    function test_FindPriceSlot_ReadsAuxRegistryFresh() public {
        (IERC20Extended[] memory basket,,) = protector.getTokensInfo(false, false, true);
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(CBBTC_AUX_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        (bool found, uint16 slot) = harness.findSlot(protector, basket, IERC20Extended(address(cbBtc)));

        assertTrue(found);
        assertEq(slot, AUX_BALANCE_OFFSET + CBBTC_AUX_INDEX);
    }

    /// P-MONEY-15 / R-AUX-12 (C-24): address(0) must not match the empty entry of an inactive aux index.
    function test_PriceSlot_UsesAuxListLoadedIntoAccumulator() public view {
        (IERC20Extended[] memory basket,,) = protector.getTokensInfo(false, false, true);

        (bool wethFound, uint16 wethSlot) = harness.priceSlot(protector, basket, wethToken);
        (bool arbFound, uint16 arbSlot) = harness.priceSlot(protector, basket, IERC20Extended(address(arb)));
        (bool cbBtcFound, uint16 cbBtcSlot) = harness.priceSlot(protector, basket, IERC20Extended(address(cbBtc)));

        assertTrue(wethFound);
        assertEq(wethSlot, protector.WETH_INDEX());
        assertTrue(arbFound);
        assertEq(arbSlot, AUX_BALANCE_OFFSET + ARB_AUX_INDEX);
        assertFalse(cbBtcFound);
        assertEq(cbBtcSlot, 0);
    }

    /// P-MONEY-15 / R-AUX-12 (C-24), the same match through the aux list loaded into the accumulator.
    function test_IsAccountable_BasketAndActiveNonSyntheticAuxOnly() public view {
        assertTrue(harness.accountable(protector, usdcToken));
        assertTrue(harness.accountable(protector, wethToken));
        assertTrue(harness.accountable(protector, IERC20Extended(address(arb))));
        assertFalse(harness.accountable(protector, IERC20Extended(address(cbBtc))));
        assertFalse(harness.accountable(protector, indexToken));
        assertFalse(harness.accountable(protector, stranger));
    }
}
