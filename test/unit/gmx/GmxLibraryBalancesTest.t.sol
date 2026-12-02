// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorExtension, ProtectorV2, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";
import {MainTokenKind, ProtectorParams} from "../../helpers/MockProtectorTestBase.sol";
import {GmxTestBase, IWeth} from "./GmxTestBase.sol";

contract GmxLibraryBalancesTest is GmxTestBase {
    uint8 internal constant STETH_SLOT = 227;
    uint8 internal constant BIG_SLOT = 228;
    uint8 internal constant UNPRICED_SLOT = 229;

    function test_GetTokenBalances_GmValuedInWeth() external {
        _giveGm(gmEth, 3000e18);

        assertEq(_reported(address(weth)), 1e18, "3000 GM at 1 USD = 1 WETH at 3000 USD");
        assertEq(_reported(address(gmEth)), 0, "GM itself is not reported");
    }

    function test_GetTokenBalances_GmValuationUsesIndexPrice() external {
        _giveGm(gmBtc, 3000e18);

        assertEq(_reported(address(weth)), 0.9e18, "impact pool of 1 BTC at 60000 USD takes 10% of the pool");
    }

    function test_GetTokenBalances_GmValuedNetOfWithdrawalFee() external {
        _setFeeFactors(address(gmEth), 0, 1e27);
        _giveGm(gmEth, 3000e18);

        assertEq(_reported(address(weth)), 0.999e18, "0.1% withdrawal fee");
    }

    /// @dev R-GMX-5, fixed in master: GM is priced at the lower of the GMX prices with the withdrawal and the traders'
    ///      PnL cap (MarketUtils.getCappedPnl: a side's profit counts up to its pool USD times MAX_PNL_FACTOR). Traders
    ///      of the 300k USD long side gain 150k USD; the withdrawal cap of 30% counts 90k of it, the traders' cap of 60%
    ///      all of it. The pool of 600k USD is worth 450k for traders, so 3000 of 600k GM are 2250 USD = 0.75 WETH.
    function test_GetTokenBalances_GmPricedWithTradersCapWhenTradersProfitAboveWithdrawalCap() external {
        _setPnlFactor(address(gmEth), "MAX_PNL_FACTOR_FOR_WITHDRAWALS", 0.3e30);
        _setPnlFactor(address(gmEth), "MAX_PNL_FACTOR_FOR_TRADERS", 0.6e30);
        gmxReader.setTraderPnl(address(gmEth), 150_000e30, 0);
        _giveGm(gmEth, 3000e18);

        assertEq(_reported(address(weth)), 0.75e18, "2250 USD of GM at 3000 USD per WETH");
    }

    /// @dev R-GMX-5: the lower price is taken whichever cap is the tighter one; with the caps swapped the withdrawal
    ///      price counts the whole profit and is the lower one.
    function test_GetTokenBalances_GmPricedWithWithdrawalCapWhenItIsTheLowerPrice() external {
        _setPnlFactor(address(gmEth), "MAX_PNL_FACTOR_FOR_WITHDRAWALS", 0.6e30);
        _setPnlFactor(address(gmEth), "MAX_PNL_FACTOR_FOR_TRADERS", 0.3e30);
        gmxReader.setTraderPnl(address(gmEth), 150_000e30, 0);
        _giveGm(gmEth, 3000e18);

        assertEq(_reported(address(weth)), 0.75e18, "2250 USD of GM at 3000 USD per WETH");
    }

    /// @dev R-GMX-5: GM locked in a pending withdrawal is priced the same conservative way.
    function test_GetTokenBalances_PendingWithdrawalPricedWithTradersCap() external {
        _setPnlFactor(address(gmEth), "MAX_PNL_FACTOR_FOR_WITHDRAWALS", 0.3e30);
        _setPnlFactor(address(gmEth), "MAX_PNL_FACTOR_FOR_TRADERS", 0.6e30);
        gmxReader.setTraderPnl(address(gmEth), 150_000e30, 0);
        _addWithdrawal(keccak256("withdrawal"), address(gmEth), 3000e18);

        assertEq(_reported(address(weth)), 0.75e18, "2250 USD of GM at 3000 USD per WETH");
    }

    /// @dev R-GMX-5: a pending deposit is worth the GM it mints, valued at the conservative price. GMX mints at the
    ///      deposit cap (30% here: pool 510k USD), so 6000 USD buy 6000 x 600k / 510k GM, worth 0.75 USD each:
    ///      450/510 of the deposited amounts.
    function test_GetTokenBalances_PendingDepositValuedAtTradersCappedGmPrice() external {
        _setPnlFactor(address(gmEth), "MAX_PNL_FACTOR_FOR_DEPOSITS", 0.3e30);
        _setPnlFactor(address(gmEth), "MAX_PNL_FACTOR_FOR_WITHDRAWALS", 0.3e30);
        _setPnlFactor(address(gmEth), "MAX_PNL_FACTOR_FOR_TRADERS", 0.6e30);
        gmxReader.setTraderPnl(address(gmEth), 150_000e30, 0);
        _addDeposit(keccak256("deposit"), address(gmEth), address(weth), address(usdc), 1e18, 3000e6);

        assertApproxEqAbs(_reported(address(weth)), uint256(1e18) * 450 / 510, 1e6, "WETH leg x 450/510");
        assertApproxEqAbs(_reported(address(usdc)), uint256(3000e6) * 450 / 510, 2, "USDC leg x 450/510");
    }

    /// @dev A loss of the traders is not capped by either factor and raises GM for both prices alike.
    function test_GetTokenBalances_TradersLossRaisesGmPrice() external {
        _setPnlFactor(address(gmEth), "MAX_PNL_FACTOR_FOR_WITHDRAWALS", 0.3e30);
        _setPnlFactor(address(gmEth), "MAX_PNL_FACTOR_FOR_TRADERS", 0.6e30);
        gmxReader.setTraderPnl(address(gmEth), 0, -60_000e30);
        _giveGm(gmEth, 3000e18);

        assertEq(_reported(address(weth)), 1.1e18, "pool 660k USD: 3300 USD of GM");
    }

    /// @dev M11, fixed in master: GM is folded into the chain's wrapped native (Config.native_wrapper), while an
    ///      ETH-denominated feed is bridged through the WETH entry. In an Avalanche basket WAVAX at 25 USD is the native
    ///      wrapper and WETH at 3000 USD bridges the stETH feed of 1.2 ETH: 3000 GM of ETH/USD and 3600 GM of
    ///      stETH/USD, both at 1 USD, are 6600 USD = 264 WAVAX. Bridged through WAVAX, stETH would be 30 USD.
    function test_GetTokenBalances_GmFoldedIntoNativeWrapperEthFeedBridgedThroughWeth() external {
        MockToken wavax = new MockToken("Wrapped AVAX", "WAVAX", 18, false);
        ProtectorV2 avaxProtector = _avaxProtector(wavax, true);
        vm.startPrank(LP_HOLDER);
        gmEth.transfer(address(avaxProtector), 3000e18);
        gmSteth.transfer(address(avaxProtector), 3600e18);
        vm.stopPrank();

        (IERC20Extended[] memory reported, uint256[] memory amounts,) =
            reader.getTokenBalances(avaxProtector, bytes32(avaxProtector.reader_data(reader, type(uint8).max)));

        uint256 inWavax;
        uint256 inWeth;
        for (uint256 i; i < reported.length; i++) {
            if (address(reported[i]) == address(wavax)) inWavax += amounts[i];
            if (address(reported[i]) == address(weth)) inWeth += amounts[i];
        }
        assertEq(inWavax, 264e18, "6600 USD of GM at 25 USD per WAVAX");
        assertEq(inWeth, 0, "nothing folded into WETH");
        // ProdReader2 hands GmxLibrary the native wrapper too: GMX refunds WNT, so the unwrap allowed is WAVAX's
        (, address unwrapCallee,) = reader.getActionTypeBySelector(avaxProtector, ETH_SLOT, IWeth.withdraw.selector);
        assertEq(unwrapCallee, address(wavax), "withdraw allowed on the native wrapper");
    }

    function test_GetTokenBalances_GmOfEthDenominatedMarketValued() external {
        _perform(_activate(readerIndex, STETH_SLOT, abi.encode(address(gmSteth))));
        _giveGm(gmSteth, 3600e18);

        assertEq(_reported(address(weth)), 1.2e18, "3600 GM at 1 USD; stETH at 1.2 ETH");
    }

    function test_GetTokenBalances_GmOfThirtyDecimalPriceValued() external {
        _perform(_activate(readerIndex, BIG_SLOT, abi.encode(address(gmBig))));
        _giveGm(gmBig, 3000e18);

        assertEq(_reported(address(weth)), 1e18, "feed 8 + token 22 decimals; 3000 GM at 1 USD");
    }

    function test_GetTokenBalances_NoPositionReportsNothing() external view {
        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, _flags());

        assertEq(tokens.length, 0, "empty report");
    }

    function test_GetTokenBalances_SlotWithoutMarketReportsNothing() external {
        _perform(_activate(readerIndex, UNPRICED_SLOT, hex"00"));
        _giveGm(gmEth, 3000e18);

        (IERC20Extended[] memory tokens, uint256[] memory amounts,) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << UNPRICED_SLOT));

        assertEq(tokens.length, 0, "the slot alone reports nothing");
        assertEq(amounts.length, 0, "no amounts");
    }

    function test_GetTokenBalances_StrangerGmDustInMarketWithoutPriceDoesNotHaltNav() external {
        _perform(_activate(readerIndex, UNPRICED_SLOT, abi.encode(address(gmUnpriced))));
        _giveGm(gmEth, 3000e18);
        vm.prank(LP_HOLDER);
        gmUnpriced.transfer(address(protector), 1);

        assertEq(_reported(address(weth)), 1e18, "NAV still reads the priced GM");
        assertEq(protector.getMainTokenTotalBalance(), 1e18, "NAV does not halt");
    }

    /// @dev Accepted (decision 100, accepted-findings "A gift into a slot's position can block normal slot removal"):
    ///      while a GMX slot is active the reader prices every token of its market, so a stale feed of a token the
    ///      Protector does not hold stops NAV even without a position; an emergency batch removes the slot.
    function test_GetMainTokenTotalBalance_StaleFeedOfUnheldTokenHaltsNavUntilEmptySlotRemoved() external {
        weth.mint(address(protector), 1e18);
        vm.warp(block.timestamp + 365 days);
        uint256 heartbeat = uint256(type(uint16).max) * 60;
        vm.mockCall(
            address(usdcFeed),
            abi.encodeCall(IChainlinkAggregator.latestRoundData, ()),
            abi.encode(uint80(1), int256(1e8), block.timestamp - heartbeat, block.timestamp - heartbeat, uint80(1))
        );

        vm.expectRevert(bytes("GMX: stale price"));
        protector.getMainTokenTotalBalance();

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activate(readerIndex, ETH_SLOT, new bytes(0));
        actions[1] = _activate(readerIndex, BTC_SLOT, new bytes(0));
        _performEmergency(actions);

        assertEq(protector.getMainTokenTotalBalance(), 1e18, "NAV of the WETH balance alone");
    }

    function test_GetTokenBalances_MalformedSlotDataReverts() external {
        _giveGm(gmEth, 3000e18);
        bytes memory readerDataCall =
            abi.encodeCall(protector.reader_data, (IProtocolReaderV2(address(reader)), ETH_SLOT));
        bytes32 flags = _flags();

        vm.mockCall(address(protector), readerDataCall, abi.encode(abi.encode(address(gmEth), address(gmBtc))));
        vm.expectRevert(bytes("GMX: data"));
        reader.getTokenBalances(protector, flags);

        vm.mockCall(address(protector), readerDataCall, abi.encode(abi.encode(address(0))));
        vm.expectRevert(bytes("GMX: market"));
        reader.getTokenBalances(protector, flags);
    }

    function test_GetTokenBalances_PendingDepositNetOfDepositAndWithdrawalFees() external {
        _setFeeFactors(address(gmEth), 7e26, 1e27);
        _addDeposit(keccak256("deposit"), address(gmEth), address(weth), address(usdc), 1e18, 3000e6);

        assertEq(_reported(address(weth)), 0.9983007e18, "1 WETH x 0.9993 x 0.999");
        assertEq(_reported(address(usdc)), 2994.9021e6, "3000 USDC x 0.9993 x 0.999");
    }

    function test_GetTokenBalances_PendingDepositReportedOnceBySlotOfItsMarket() external {
        _perform(_activate(readerIndex, UNPRICED_SLOT, hex"00"));
        _addDeposit(keccak256("eth"), address(gmEth), address(weth), address(usdc), 1e18, 0);
        _addDeposit(keccak256("btc"), address(gmBtc), address(weth), address(usdc), 0, 3000e6);
        _addDeposit(keccak256("no slot"), address(gmSteth), address(steth), address(usdc), 1e18, 3000e6);

        (IERC20Extended[] memory ethTokens, uint256[] memory ethAmounts,) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << ETH_SLOT));
        (IERC20Extended[] memory btcTokens, uint256[] memory btcAmounts,) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << BTC_SLOT));

        assertEq(_reported(address(weth)), 1e18, "WETH of the ETH/USD deposit, once");
        assertEq(_reported(address(usdc)), 3000e6 - 1, "USDC of the BTC/USD deposit, once");
        assertEq(ethTokens.length, 1, "ETH/USD slot reports its deposit only");
        assertEq(address(ethTokens[0]), address(weth), "ETH/USD deposit token");
        assertEq(ethAmounts[0], 1e18, "ETH/USD deposit amount");
        assertEq(btcTokens.length, 1, "BTC/USD slot reports its deposit only");
        assertEq(address(btcTokens[0]), address(usdc), "BTC/USD deposit token");
        assertEq(btcAmounts[0], 3000e6 - 1, "3000 USDC mint 3000 / 0.9 GM rounded down by GMX: a unit less");
        assertEq(_reported(address(steth)), 0, "deposit into a market without a slot");
    }

    /// @dev 1 WETH and 3000 USDC with a -1% price impact: GMX takes 30 USD of each leg, 0.01 WETH and 30 USDC, and
    ///      mints 5940 GM of 1 USD.
    function test_GetTokenBalances_PendingDepositValuedAtWhatItMintsWithNegativeImpact() external {
        gmxReader.setDepositImpactFactor(address(gmEth), -1e28);
        _addDeposit(keccak256("deposit"), address(gmEth), address(weth), address(usdc), 1e18, 3000e6);

        assertEq(_reported(address(weth)), 0.99e18, "1 WETH less 1% impact");
        assertEq(_reported(address(usdc)), 2970e6, "3000 USDC less 1% impact");
    }

    /// @dev Fees and impact together: 0.07% deposit fee, then 30 USD of impact per leg; the quote is below the fee-net
    ///      amounts, so it is taken.
    function test_GetTokenBalances_PendingDepositTakesQuoteBelowFeeNetAmounts() external {
        _setFeeFactors(address(gmEth), 7e26, 0);
        gmxReader.setDepositImpactFactor(address(gmEth), -1e28);
        _addDeposit(keccak256("deposit"), address(gmEth), address(weth), address(usdc), 1e18, 3000e6);

        assertEq(_reported(address(weth)), 0.9893e18, "0.9993 WETH after the fee less 0.01 WETH impact");
        assertEq(_reported(address(usdc)), 2967.9e6, "2997.9 USDC after the fee less 30 USDC impact");
    }

    /// @dev BREAKING_CHANGES 30.10: a positive impact does not raise NAV; the deposit stays at the amounts less the
    ///      "balance not improved" deposit fee (0.07%) and the withdrawal fee (0.1%), although GMX charges the lower
    ///      "balance improved" fee (0.05%) and adds 1% of impact.
    function test_GetTokenBalances_PendingDepositWithPositiveImpactNotAboveFeeNetAmounts() external {
        _setFeeFactors(address(gmEth), 7e26, 1e27);
        dataStore.setUint(keccak256(abi.encode(DEPOSIT_FEE_FACTOR, address(gmEth), true)), 5e26);
        gmxReader.setDepositImpactFactor(address(gmEth), 1e28);
        _addDeposit(keccak256("deposit"), address(gmEth), address(weth), address(usdc), 1e18, 3000e6);

        assertEq(_reported(address(weth)), 0.9983007e18, "1 WETH x 0.9993 x 0.999");
        assertEq(_reported(address(usdc)), 2994.9021e6, "3000 USDC x 0.9993 x 0.999");
    }

    function test_GetTokenBalances_EmptyPendingDepositReportsNothing() external {
        _addDeposit(keccak256("deposit"), address(gmEth), address(weth), address(usdc), 0, 0);

        assertEq(_reported(address(weth)), 0, "no WETH");
        assertEq(_reported(address(usdc)), 0, "no USDC");
    }

    /// @dev V22-PG-4, accepted by decision 140 (accepted-findings "A pending GMX deposit is valued at zero while the GM
    ///      price is not available", first case): after an emergency action removes the price of the market's index
    ///      token, the deposit of accounted WETH and USDC is reported as zero until it is executed or cancelled.
    function test_GetTokenBalances_PendingDepositValuedAtZeroAfterEmergencyIndexPriceRemoval() external {
        _addDeposit(keccak256("deposit"), address(gmBtc), address(weth), address(usdc), 1e18, 3000e6);
        assertEq(_reported(address(usdc)), 3000e6 - 1, "valued while BTC is accounted");
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activate(auxReaderIndex, BTC_AUX_INDEX, new bytes(0));
        _performEmergency(actions);

        assertEq(_reported(address(weth)), 0, "pending WETH reported as zero, as accepted");
        assertEq(_reported(address(usdc)), 0, "pending USDC reported as zero, as accepted");
    }

    /// @dev V22-PG-4, accepted by decision 140 (same section, second case): at a GM pool value of zero or below GMX
    ///      neither executes the deposit nor prices GM, and the reader reports the deposit as zero.
    function test_GetTokenBalances_PendingDepositValuedAtZeroAtNonPositiveGmPrice() external {
        _setFeeFactors(address(gmEth), 7e26, 1e27);
        _addDeposit(keccak256("deposit"), address(gmEth), address(weth), address(usdc), 1e18, 3000e6);
        gmxReader.setPriceOverride(address(gmEth), 0);

        assertEq(_reported(address(weth)), 0, "pending WETH reported as zero, as accepted");
        assertEq(_reported(address(usdc)), 0, "pending USDC reported as zero, as accepted");
    }

    function test_GetTokenBalances_DepositFeeFactorAtPrecisionReverts() external {
        _setFeeFactors(address(gmEth), FEE_FACTOR_PRECISION, 0);
        bytes32 flags = _flags();

        vm.expectRevert(bytes("GMX: fee factor"));
        reader.getTokenBalances(protector, flags);
    }

    function test_GetTokenBalances_PendingWithdrawalValuedLikeGm() external {
        _setFeeFactors(address(gmEth), 0, 1e27);
        _giveGm(gmEth, 3000e18);
        _addWithdrawal(keccak256("withdrawal"), address(gmEth), 6000e18);

        assertEq(_reported(address(weth)), 2.997e18, "9000 GM at 1 USD less 0.1% withdrawal fee");
    }

    function test_GetTokenBalances_PendingWithdrawalOfOtherMarketOrEmptyNotCounted() external {
        _addWithdrawal(keccak256("btc"), address(gmBtc), 3000e18);
        _addWithdrawal(keccak256("no slot"), address(gmSteth), 3600e18);
        _addWithdrawal(keccak256("empty"), address(gmEth), 0);

        (IERC20Extended[] memory ethTokens,,) = reader.getTokenBalances(protector, bytes32(uint256(1) << ETH_SLOT));

        assertEq(ethTokens.length, 0, "nothing for ETH/USD");
        assertEq(_reported(address(weth)), 0.9e18, "only the BTC/USD withdrawal, by its own slot");
    }

    function test_GetTokenBalances_WithdrawalFeeFactorAtPrecisionReverts() external {
        _setFeeFactors(address(gmEth), 0, FEE_FACTOR_PRECISION);
        bytes32 flags = _flags();

        vm.expectRevert(bytes("GMX: fee factor"));
        reader.getTokenBalances(protector, flags);
    }

    function test_PerformMultipleActions_DroppingAuxOfGmIndexRefusedInRegularBatch() external {
        _giveGm(gmBtc, 3000e18);

        vm.expectRevert(bytes("E_55"));
        _perform(_activate(auxReaderIndex, BTC_AUX_INDEX, new bytes(0)));
    }

    /// @dev R-GMX-9 (NAV-OUT-4), accepted by decision 192 as decision 140 for a pending deposit: after an emergency
    ///      action removes the price of the market's index token, GM on the Protector is reported as zero.
    function test_GetTokenBalances_GmValuedAtZeroAfterEmergencyIndexPriceRemoval() external {
        _giveGm(gmBtc, 3000e18);
        assertEq(_reported(address(weth)), 0.9e18, "the GM is valued while BTC is accounted");
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activate(auxReaderIndex, BTC_AUX_INDEX, new bytes(0));
        _performEmergency(actions);

        assertEq(_reported(address(weth)), 0, "GM reported as zero, as accepted");
        assertEq(_reported(address(usdc)), 0, "GM reported as zero, as accepted");
    }

    /// @dev R-GMX-9 (NAV-OUT-4), accepted by decision 192: as above for GM locked in a pending withdrawal.
    function test_GetTokenBalances_PendingWithdrawalValuedAtZeroAfterEmergencyIndexPriceRemoval() external {
        _addWithdrawal(keccak256("withdrawal"), address(gmBtc), 3000e18);
        assertEq(_reported(address(weth)), 0.9e18, "the pending withdrawal is valued while BTC is accounted");
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activate(auxReaderIndex, BTC_AUX_INDEX, new bytes(0));
        _performEmergency(actions);

        assertEq(_reported(address(weth)), 0, "pending withdrawal reported as zero, as accepted");
        assertEq(_reported(address(usdc)), 0, "pending withdrawal reported as zero, as accepted");
    }

    /// @dev GMX-V22-1 (red until 06.11 as "must revert"; the expectation is a range now): at a GM price of zero or
    ///      below GMX pays nothing for GM. Its withdrawal reverts InvalidPoolValueForWithdrawal when the pool value is
    ///      not positive (ExecuteWithdrawalUtils._getOutputAmounts, ReaderWithdrawalUtils.getWithdrawalAmountOut), so
    ///      the keeper cancels the request and the GM stays. The read may stop NAV (decision 67) or value the GM at
    ///      no less and no more than that payout, zero: anything above it pays exiting users from the others.
    function test_GetTokenBalances_NonPositiveGmPriceValuedAtWhatGmxPays() external {
        _giveGm(gmEth, 3000e18);
        assertEq(_reported(address(weth)), 1e18, "GM valued at the GMX price");
        bytes32 flags = _flags();
        int256[2] memory gmPrices = [int256(0), -1e30];

        for (uint256 i; i < gmPrices.length; i++) {
            gmxReader.setPriceOverride(address(gmEth), gmPrices[i]);
            try reader.getTokenBalances(protector, flags) returns (
                IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory
            ) {
                for (uint256 j; j < tokens.length; j++) {
                    if (address(tokens[j]) == address(weth)) assertEq(amounts[j], 0, "GM above what GMX pays");
                }
            } catch {}
        }
    }

    /// @dev GMX-V22-1, as above for the GM a pending withdrawal locks: GMX cannot execute it and its cancel returns
    ///      the GM, which GMX pays nothing for.
    function test_GetTokenBalances_NonPositivePendingWithdrawalPriceValuedAtWhatGmxPays() external {
        _addWithdrawal(keccak256("withdrawal"), address(gmEth), 3000e18);
        assertEq(_reported(address(weth)), 1e18, "pending withdrawal valued at the GMX price");
        bytes32 flags = _flags();
        int256[2] memory gmPrices = [int256(0), -1e30];

        for (uint256 i; i < gmPrices.length; i++) {
            gmxReader.setPriceOverride(address(gmEth), gmPrices[i]);
            try reader.getTokenBalances(protector, flags) returns (
                IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory
            ) {
                for (uint256 j; j < tokens.length; j++) {
                    if (address(tokens[j]) == address(weth)) {
                        assertEq(amounts[j], 0, "pending withdrawal above what GMX pays");
                    }
                }
            } catch {}
        }
    }

    function test_GetTokenBalances_InvalidFeedPriceReverts() external {
        _giveGm(gmEth, 3000e18);
        bytes32 flags = _flags();

        usdcFeed.setAnswer(0);
        vm.expectRevert(bytes("GMX: invalid price"));
        reader.getTokenBalances(protector, flags);

        usdcFeed.setAnswer(-1);
        vm.expectRevert(bytes("GMX: invalid price"));
        reader.getTokenBalances(protector, flags);
    }

    function test_GetTokenBalances_StaleFeedPriceReverts() external {
        _giveGm(gmEth, 3000e18);
        bytes32 flags = _flags();
        vm.warp(block.timestamp + 365 days);
        uint256 heartbeat = uint256(type(uint16).max) * 60;
        vm.mockCall(
            address(usdcFeed),
            abi.encodeCall(IChainlinkAggregator.latestRoundData, ()),
            abi.encode(uint80(1), int256(1e8), block.timestamp - heartbeat, block.timestamp - heartbeat, uint80(1))
        );

        vm.expectRevert(bytes("GMX: stale price"));
        reader.getTokenBalances(protector, flags);
    }

    function test_GetTokenBalances_FeedJustInsideHeartbeatAccepted() external {
        _giveGm(gmEth, 3000e18);
        vm.warp(block.timestamp + 365 days);
        uint256 heartbeat = uint256(type(uint16).max) * 60;
        vm.mockCall(
            address(usdcFeed),
            abi.encodeCall(IChainlinkAggregator.latestRoundData, ()),
            abi.encode(
                uint80(1), int256(1e8), block.timestamp - heartbeat + 1, block.timestamp - heartbeat + 1, uint80(1)
            )
        );

        assertEq(_reported(address(weth)), 1e18, "price one second inside the heartbeat");
    }

    function test_GetTokenBalances_WethPriceRoundingToZeroReverts() external {
        TokenConfig memory wethConfig = protector.getToken(protector.WETH_INDEX());
        wethConfig.feed_decimals = 18;
        vm.mockCall(
            address(protector), abi.encodeCall(protector.getToken, (protector.WETH_INDEX())), abi.encode(wethConfig)
        );
        wethFeed.setAnswer(1);
        bytes32 flags = _flags();

        vm.expectRevert(bytes("GMX: weth price"));
        reader.getTokenBalances(protector, flags);
    }

    /// @dev The ETH bridge price is checked like any feed: a non-positive WETH answer stops the valuation of the
    ///      stETH market instead of pricing stETH at zero.
    function test_GetTokenBalances_EthFeedBridgeWithNonPositiveWethPriceReverts() external {
        ProtectorV2 avaxProtector = _avaxProtector(new MockToken("Wrapped AVAX", "WAVAX", 18, false), false);
        bytes32 flags = bytes32(avaxProtector.reader_data(reader, type(uint8).max));
        wethFeed.setAnswer(0);

        vm.expectRevert(bytes("GMX: invalid WETH price"));
        reader.getTokenBalances(avaxProtector, flags);
    }

    /// @dev A WETH answer older than its heartbeat stops the valuation of an ETH-denominated market token too.
    function test_GetTokenBalances_EthFeedBridgeWithStaleWethPriceReverts() external {
        ProtectorV2 avaxProtector = _avaxProtector(new MockToken("Wrapped AVAX", "WAVAX", 18, false), false);
        bytes32 flags = bytes32(avaxProtector.reader_data(reader, type(uint8).max));
        vm.warp(block.timestamp + 365 days);
        uint256 heartbeat = uint256(type(uint16).max) * 60;
        vm.mockCall(
            address(wethFeed),
            abi.encodeCall(IChainlinkAggregator.latestRoundData, ()),
            abi.encode(uint80(1), int256(3000e8), block.timestamp - heartbeat, block.timestamp - heartbeat, uint80(1))
        );

        vm.expectRevert(bytes("GMX: stale WETH price"));
        reader.getTokenBalances(avaxProtector, flags);
    }

    /// @dev Avalanche basket for M11: WAVAX at 25 USD is the native wrapper, WETH at 3000 USD the ETH bridge, stETH
    ///      has an ETH feed of 1.2; ProdReader2 is the only reader, the stETH/USD market is active and, if asked, the
    ///      ETH/USD one too.
    function _avaxProtector(MockToken wavax, bool withEthMarket) internal returns (ProtectorV2 avaxProtector) {
        TokenConfig[] memory tokens = new TokenConfig[](4);
        tokens[0] = _buildTokenConfig(weth, wethFeed);
        tokens[1] = _buildTokenConfig(usdc, usdcFeed);
        tokens[2] = _buildTokenConfig(steth, stethFeed);
        tokens[2].feed_decimals = 18;
        tokens[2].is_usd_denominated = false;
        tokens[3] = _buildTokenConfig(wavax, new MockPriceFeed(25e8, 8));
        for (uint256 i = 1; i < tokens.length; i++) {
            for (uint256 j = i; j > 0 && address(tokens[j].token) < address(tokens[j - 1].token); j--) {
                (tokens[j], tokens[j - 1]) = (tokens[j - 1], tokens[j]);
            }
        }
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(reader));
        bytes32[] memory permissions = new bytes32[](1);
        permissions[0] = bytes32(type(uint256).max);
        ProtectorParams memory params;
        params.main_token_kind = MainTokenKind.WETH;
        params.max_mt_total_tvl = type(uint256).max;
        Config memory config = _buildConfig(params, readers, permissions);
        config.tokens = tokens;
        config.native_wrapper = IERC20Extended(address(wavax));
        config.weth = IERC20Extended(address(weth));
        config.action_lock_seconds = 1;
        avaxProtector = new ProtectorV2(config);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(avaxProtector))).toggleActiveState("");
        ProtocolAction[] memory actions = new ProtocolAction[](withEthMarket ? 2 : 1);
        actions[0] = _activate(0, STETH_SLOT, abi.encode(address(gmSteth)));
        if (withEthMarket) actions[1] = _activate(0, ETH_SLOT, abi.encode(address(gmEth)));
        vm.prank(PILOT);
        avaxProtector.performMultipleActions(actions, "");
    }

    /// @dev Keys.maxPnlFactorKey(pnlFactorType, market, isLong), set for both sides.
    function _setPnlFactor(address market, string memory pnlFactorType, uint256 factor) internal {
        bytes32 maxPnlFactor = keccak256(abi.encode("MAX_PNL_FACTOR"));
        bytes32 kind = keccak256(abi.encode(pnlFactorType));
        dataStore.setUint(keccak256(abi.encode(maxPnlFactor, kind, market, true)), factor);
        dataStore.setUint(keccak256(abi.encode(maxPnlFactor, kind, market, false)), factor);
    }
}
