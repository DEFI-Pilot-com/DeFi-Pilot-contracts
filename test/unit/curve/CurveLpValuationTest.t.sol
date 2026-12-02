// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {stdError} from "forge-std/StdError.sol";
import {TokenConfig} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ICurvePool} from "../../../src/interfaces/curve/ICurvePool.sol";
import {ICurveMetaRegistry} from "../../../src/interfaces/curve/ICurveMetaRegistry.sol";
import {AuxRateReader} from "../../../src/protocolReaders/AuxRateReader.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";
import {CurveReaderTestBase} from "./CurveReaderTestBase.sol";
import {MockCurvePool} from "./CurveProtocolMocks.sol";

/// @notice Curve LP valuation: stableswap at lp * virtual_price in the cheapest coin; cryptoswap at the invariant share
///         (N * lp * virtual_price * geometric mean of the price scales) times the cheapest oracle price of a coin
///         against its price scale (BREAKING_CHANGES 2026-11-05); both split by the pool's spot composition.
contract CurveLpValuationTest is CurveReaderTestBase {
    address internal constant NATIVE_ETH = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    MockCurvePool internal stablePool;
    MockCurvePool internal cryptoPool;

    function setUp() public override {
        super.setUp();
        stablePool = _deployStablePool();
        cryptoPool = _deployCryptoPool();
    }

    function test_GetTokenBalances_BalancedStablePoolReportsProRataCoins() external {
        _activate(CURVE_INDEX, abi.encode(address(stablePool)));
        _moveLp(stablePool, address(protector), 25_000e18);

        (uint256 daiAmount,) = _reported(CURVE_INDEX, address(dai));
        (uint256 usdcAmount,) = _reported(CURVE_INDEX, address(usdc));
        (uint256 usdtAmount, uint256 usdtDebt) = _reported(CURVE_INDEX, address(usdt));

        // 1 % of the supply: invariant share 25000 * 1.2 = $30000, one third of each balance
        assertEq(daiAmount, 10_000e18);
        assertEq(usdcAmount, 10_000e6);
        assertEq(usdtAmount, 10_000e6);
        assertEq(usdtDebt, 0);
    }

    function test_GetMainTokenTotalBalance_CountsLpPositionOnce() external {
        _activate(CURVE_INDEX, abi.encode(address(stablePool)));
        int256 navBefore = protector.getMainTokenTotalBalance();

        _moveLp(stablePool, address(protector), 25_000e18);

        assertEq(protector.getMainTokenTotalBalance() - navBefore, 30_000e6);
    }

    function test_GetTokenBalances_DepeggedCoinValuesInvariantShareAtCheapestCoin() external {
        _activate(CURVE_INDEX, abi.encode(address(stablePool)));
        _moveLp(stablePool, address(protector), 25_000e18);
        usdtFeed.setAnswer(0.95e8);

        (uint256 daiAmount,) = _reported(CURVE_INDEX, address(dai));
        (uint256 usdcAmount,) = _reported(CURVE_INDEX, address(usdc));
        (uint256 usdtAmount,) = _reported(CURVE_INDEX, address(usdt));

        // $30000 of invariant redeemed in USDT is worth $28500; spot shares are worth $10000, $10000 and $9500
        assertEq(daiAmount, uint256(10_000e18) * 28_500 / 29_500);
        assertEq(usdcAmount, uint256(10_000e6) * 28_500 / 29_500);
        assertEq(usdtAmount, uint256(10_000e6) * 28_500 / 29_500);
    }

    function test_GetTokenBalances_DonationToStablePoolBalancesDoesNotRaiseValue() external {
        _activate(CURVE_INDEX, abi.encode(address(stablePool)));
        _moveLp(stablePool, address(protector), 25_000e18);
        uint256[] memory donated = new uint256[](3);
        donated[0] = 3_000_000e18;
        donated[1] = 1_500_000e6;
        donated[2] = 1_500_000e6;
        registry.setBalances(address(stablePool), donated);

        (uint256 daiAmount,) = _reported(CURVE_INDEX, address(dai));
        (uint256 usdcAmount,) = _reported(CURVE_INDEX, address(usdc));
        (uint256 usdtAmount,) = _reported(CURVE_INDEX, address(usdt));

        assertEq(daiAmount, 15_000e18);
        assertEq(usdcAmount, 7_500e6);
        assertEq(usdtAmount, 7_500e6);
    }

    function test_GetTokenBalances_StoredRatesConvertInvariantShareIntoCoinUnits() external {
        uint256[] memory rates = new uint256[](2);
        rates[0] = 1e30;
        rates[1] = 1.1e18;
        MockCurvePool ratedPool = _deployRatedPool(abi.encode(rates));
        _activate(CURVE_INDEX, abi.encode(address(ratedPool)));
        _moveLp(ratedPool, address(protector), 21_000e18);

        (uint256 usdcAmount,) = _reported(CURVE_INDEX, address(usdc));
        (uint256 daiAmount,) = _reported(CURVE_INDEX, address(dai));

        // invariant share 21000 redeems for 21000 USDC or 21000 / 1.1 DAI at $1: the DAI side is cheaper
        uint256 target = uint256(21_000e18) * 1e18 / 1.1e18;
        assertApproxEqAbs(usdcAmount, uint256(10_000e6) * target / 20_000e18, 1);
        assertApproxEqAbs(daiAmount, uint256(10_000e18) * target / 20_000e18, 1e6);
    }

    function test_GetTokenBalances_FixedAndDynamicStoredRatesAnswersReadTheSame() external {
        MockCurvePool fixedPool = _deployRatedPool(abi.encode([uint256(1e30), uint256(1.1e18)]));
        _activate(CURVE_INDEX, abi.encode(address(fixedPool)));
        _moveLp(fixedPool, address(protector), 21_000e18);
        (uint256 fixedDai,) = _reported(CURVE_INDEX, address(dai));

        uint256[] memory rates = new uint256[](2);
        rates[0] = 1e30;
        rates[1] = 1.1e18;
        fixedPool.setStoredRatesAnswer(abi.encode(rates));
        (uint256 dynamicDai,) = _reported(CURVE_INDEX, address(dai));

        assertEq(dynamicDai, fixedDai);
        assertLt(fixedDai, 10_000e18);
    }

    function test_GetTokenBalances_MalformedStoredRatesAnswerFallsBackToPlainRates() external {
        bytes[6] memory answers = [
            bytes(""),
            bytes.concat(abi.encode([uint256(1e30), uint256(1.1e18)]), hex"00"),
            abi.encode([uint256(1e30), 1.1e18, 1, 1, 1, 1, 1, 1, 1]),
            abi.encode([uint256(32), 3, 1e30, 1.1e18]),
            abi.encode([uint256(32), 0]),
            abi.encode([uint256(1e30), 1.1e18, 1, 1, 1, 1, 1, 1, 1, 1, 1])
        ];
        MockCurvePool ratedPool = _deployRatedPool(answers[0]);
        _activate(CURVE_INDEX, abi.encode(address(ratedPool)));
        _moveLp(ratedPool, address(protector), 21_000e18);

        for (uint256 i; i < answers.length; i++) {
            ratedPool.setStoredRatesAnswer(answers[i]);
            (uint256 usdcAmount,) = _reported(CURVE_INDEX, address(usdc));
            (uint256 daiAmount,) = _reported(CURVE_INDEX, address(dai));
            // plain rates: 21000 of invariant is $21000 in either coin, split by the $10000 / $10000 spot
            assertEq(usdcAmount, 10_500e6, vm.toString(i));
            assertEq(daiAmount, 10_500e18, vm.toString(i));
        }
    }

    function test_GetTokenBalances_StoredRatesShorterThanCoinListRevert() external {
        MockCurvePool ratedPool = _deployRatedPool(abi.encode(uint256(1e30)));
        _activate(CURVE_INDEX, abi.encode(address(ratedPool)));
        _moveLp(ratedPool, address(protector), 21_000e18);

        vm.expectRevert("CRV: rate");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));
    }

    function test_GetTokenBalances_LendingPoolWithoutStoredRatesValuedInUnderlyingCoins() external {
        MockToken lpToken = new MockToken("Curve aDAI/aUSDC", "a2CRV", 18, false);
        MockCurvePool lendingPool = _newPool(1.1e18, false);
        lpToken.mint(LP_HOLDER, 2_000_000e18);
        address[] memory wrapped = new address[](2);
        wrapped[0] = address(new MockToken("Aave DAI", "aDAI", 18, false));
        wrapped[1] = address(new MockToken("Aave USDC", "aUSDC", 6, false));
        address[] memory underlying = new address[](2);
        underlying[0] = address(dai);
        underlying[1] = address(usdc);
        uint256[] memory balances = new uint256[](2);
        balances[0] = 1_100_000e18;
        balances[1] = 1_100_000e6;
        registry.setPool(address(lendingPool), address(lpToken), wrapped, balances);
        registry.setUnderlying(address(lendingPool), underlying, balances);
        _activate(CURVE_INDEX, abi.encode(address(lendingPool)));
        _moveLp(lpToken, address(protector), 20_000e18);

        (uint256 daiAmount,) = _reported(CURVE_INDEX, address(dai));
        (uint256 usdcAmount,) = _reported(CURVE_INDEX, address(usdc));

        assertEq(daiAmount, 11_000e18);
        assertEq(usdcAmount, 11_000e6);
    }

    function test_GetTokenBalances_AuxCoinPricedThroughItsAuxRate() external {
        address[] memory coins = new address[](2);
        coins[0] = address(usdc);
        coins[1] = address(eurc);
        uint256[] memory balances = new uint256[](2);
        balances[0] = 1_000_000e6;
        balances[1] = 1_000_000e6;
        MockCurvePool eurPool = _newPool(1e18, false);
        eurPool.mint(LP_HOLDER, 2_000_000e18);
        registry.setPool(address(eurPool), address(eurPool), coins, balances);
        _activate(CURVE_INDEX, abi.encode(address(eurPool)));
        _moveLp(eurPool, address(protector), 20_000e18);

        (uint256 usdcAmount,) = _reported(CURVE_INDEX, address(usdc));
        (uint256 eurcAmount,) = _reported(CURVE_INDEX, address(eurc));

        // invariant share 20000 is $20000 in USDC and $22000 in EURC; spot shares are worth $10000 and $11000
        assertApproxEqRel(usdcAmount, uint256(10_000e6) * 20 / 21, 1e9);
        assertApproxEqRel(eurcAmount, uint256(10_000e6) * 20 / 21, 1e9);
    }

    function test_GetTokenBalances_DustLpOfOutsiderNeitherRevertsNorCounts() external {
        _activate(CURVE_INDEX, abi.encode(address(stablePool)));
        int256 navBefore = protector.getMainTokenTotalBalance();

        _moveLp(stablePool, address(protector), 1);

        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));
        assertEq(tokens.length, 0);
        assertEq(protector.getMainTokenTotalBalance(), navBefore);
    }

    function test_GetTokenBalances_ZeroLpSupplyReverts() external {
        _activate(CURVE_INDEX, abi.encode(address(stablePool)));
        _moveLp(stablePool, address(protector), 25_000e18);
        vm.mockCall(address(stablePool), abi.encodeWithSignature("totalSupply()"), abi.encode(uint256(0)));

        vm.expectRevert("CRV: lp supply");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));
    }

    function test_GetTokenBalances_ZeroOrFailingVirtualPriceReverts() external {
        _activate(CURVE_INDEX, abi.encode(address(stablePool)));
        _moveLp(stablePool, address(protector), 25_000e18);

        stablePool.setVirtualPrice(0);
        vm.expectRevert("CRV: virtual price");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));

        vm.mockCallRevert(address(stablePool), abi.encodeCall(ICurvePool.get_virtual_price, ()), "pool broken");
        vm.expectRevert("pool broken");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));
    }

    function test_GetTokenBalances_EmptiedCoinBalanceReverts() external {
        _activate(CURVE_INDEX, abi.encode(address(stablePool)));
        _moveLp(stablePool, address(protector), 25_000e18);
        uint256[] memory balances = new uint256[](3);
        balances[0] = 1_000_000e18;
        balances[2] = 1_000_000e6;
        registry.setBalances(address(stablePool), balances);

        vm.expectRevert("CRV: pool balance");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));
    }

    function test_GetTokenBalances_RegistryWithoutCoinsReverts() external {
        _activate(CURVE_INDEX, abi.encode(address(stablePool)));
        _moveLp(stablePool, address(protector), 25_000e18);
        registry.setPool(address(stablePool), address(stablePool), new address[](0), new uint256[](0));

        vm.expectRevert("CRV: no coins");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));
    }

    function test_GetTokenBalances_CoinDecimalsAbove36Revert() external {
        MockToken wideToken = new MockToken("Wide", "WIDE", 37, false);
        AuxRateReader.AuxFeed[] memory feeds = new AuxRateReader.AuxFeed[](1);
        feeds[0] = AuxRateReader.AuxFeed({
            feed: IChainlinkAggregator(address(new MockPriceFeed(1e8, 8))), heartbeat_minutes: type(uint16).max
        });
        vm.prank(ADMIN);
        auxReader.addAuxToken(IERC20Extended(address(wideToken)), false, 37, true, 0.5e18, 2e18, feeds);
        _setAuxActive(1, true);
        address[] memory coins = new address[](2);
        coins[0] = address(usdc);
        coins[1] = address(wideToken);
        uint256[] memory balances = new uint256[](2);
        balances[0] = 1_000_000e6;
        balances[1] = 1_000_000e37;
        registry.setPool(address(stablePool), address(stablePool), coins, balances);
        _activate(CURVE_INDEX, abi.encode(address(stablePool)));
        _moveLp(stablePool, address(protector), 25_000e18);

        vm.expectRevert("CRV: decimals");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));
    }

    function test_GetTokenBalances_StaleFeedOfPoolCoinStopsNav() external {
        _activate(CURVE_INDEX, abi.encode(address(stablePool)));
        _moveLp(stablePool, address(protector), 25_000e18);
        _makeStale(address(usdtFeed));

        vm.expectRevert(bytes("E_61"));
        protector.getMainTokenTotalBalance();
    }

    /// @dev NAV-OUT-6, accepted: accepted-findings.md, "A broken valuation dependency halts NAV reads by design",
    ///      get_underlying_coins: when it fails the valuation falls back to the pool's own (wrapped) coins, which are
    ///      not accounted, and the position is reported as absent; the owner accepts this residual.
    function test_GetTokenBalances_FailedUnderlyingCoinsLookupFallsBackToWrappedCoins() external {
        address[] memory wrapped = new address[](3);
        wrapped[0] = address(new MockToken("Aave DAI", "aDAI", 18, false));
        wrapped[1] = address(new MockToken("Aave USDC", "aUSDC", 6, false));
        wrapped[2] = address(new MockToken("Aave USDT", "aUSDT", 6, false));
        address[] memory underlying = new address[](3);
        underlying[0] = address(dai);
        underlying[1] = address(usdc);
        underlying[2] = address(usdt);
        uint256[] memory balances = new uint256[](3);
        balances[0] = 1_000_000e18;
        balances[1] = 1_000_000e6;
        balances[2] = 1_000_000e6;
        registry.setPool(address(stablePool), address(stablePool), wrapped, balances);
        registry.setUnderlying(address(stablePool), underlying, balances);
        _activate(CURVE_INDEX, abi.encode(address(stablePool)));
        _moveLp(stablePool, address(protector), 25_000e18);
        vm.mockCallRevert(
            address(registry),
            abi.encodeCall(ICurveMetaRegistry.get_underlying_coins, (address(stablePool))),
            bytes("registry down")
        );

        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));
        assertEq(tokens.length, 0);
    }

    function test_GetTokenBalances_NativeEthCoinOfStablePoolReportedAsWeth() external {
        address[] memory coins = new address[](2);
        coins[0] = NATIVE_ETH;
        coins[1] = address(weth);
        uint256[] memory balances = new uint256[](2);
        balances[0] = 1_000e18;
        balances[1] = 1_000e18;
        MockCurvePool ethPool = _newPool(1e18, false);
        ethPool.mint(LP_HOLDER, 2_000e18);
        registry.setPool(address(ethPool), address(ethPool), coins, balances);
        _activate(CURVE_INDEX, abi.encode(address(ethPool)));
        _moveLp(ethPool, address(protector), 20e18);

        (uint256 wethAmount,) = _reported(CURVE_INDEX, address(weth));

        assertEq(wethAmount, 20e18);
    }

    function test_GetTokenBalances_FailedUnderlyingBalancesLookupReverts() external {
        _activate(CURVE_INDEX, abi.encode(address(stablePool)));
        _moveLp(stablePool, address(protector), 25_000e18);
        vm.mockCallRevert(
            address(registry), abi.encodeCall(ICurveMetaRegistry.get_underlying_balances, (address(stablePool))), ""
        );

        vm.expectRevert("CRV: pool balance");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));
    }

    function test_GetTokenBalances_BalancedTwoCoinCryptoPoolReportsProRataCoins() external {
        _activate(CURVE_INDEX, abi.encode(address(cryptoPool)));
        _moveLp(cryptoPool, address(protector), 500e18);

        (uint256 usdcAmount,) = _reported(CURVE_INDEX, address(usdc));
        (uint256 wethAmount,) = _reported(CURVE_INDEX, address(weth));

        // 1 % of a $6M pool balanced at the oracle price: 2 * lp * vp * sqrt(1 * 3000) = $60000
        assertApproxEqRel(usdcAmount, 30_000e6, 1e9);
        assertApproxEqRel(wethAmount, 10e18, 1e9);
    }

    function test_GetTokenBalances_BalancedThreeCoinCryptoPoolReportsProRataCoins() external {
        MockCurvePool triPool = _newPool(1_062658569182611066, true);
        triPool.mint(LP_HOLDER, 5_000e18);
        address[] memory coins = new address[](3);
        coins[0] = address(usdc);
        coins[1] = address(wbtc);
        coins[2] = address(weth);
        uint256[] memory balances = new uint256[](3);
        balances[0] = 3_000_000e6;
        balances[1] = 50e8;
        balances[2] = 1_000e18;
        registry.setPool(address(triPool), address(triPool), coins, balances);
        triPool.setTricryptoPriceScales(60_000e18, 3_000e18);
        _activate(CURVE_INDEX, abi.encode(address(triPool)));
        _moveLp(triPool, address(protector), 50e18);

        (uint256 usdcAmount,) = _reported(CURVE_INDEX, address(usdc));
        (uint256 wbtcAmount,) = _reported(CURVE_INDEX, address(wbtc));
        (uint256 wethAmount,) = _reported(CURVE_INDEX, address(weth));

        // price scales at the oracle, 60000 and 3000 USDC: D = 9M, xcp = D / 3 / cbrt(60000 * 3000) = 5313.29e18,
        // supply 5000; 1 % of D at $1 per USDC unit = $90000
        assertApproxEqRel(usdcAmount, 30_000e6, 1e9);
        assertApproxEqAbs(wbtcAmount, 0.5e8, 1);
        assertApproxEqRel(wethAmount, 10e18, 1e9);
    }

    function test_GetTokenBalances_DonationToCryptoPoolBalancesDoesNotRaiseValue() external {
        _activate(CURVE_INDEX, abi.encode(address(cryptoPool)));
        _moveLp(cryptoPool, address(protector), 500e18);
        uint256[] memory donated = new uint256[](2);
        donated[0] = 6_000_000e6;
        donated[1] = 2_000e18;
        registry.setBalances(address(cryptoPool), donated);

        (uint256 usdcAmount,) = _reported(CURVE_INDEX, address(usdc));
        (uint256 wethAmount,) = _reported(CURVE_INDEX, address(weth));

        assertApproxEqRel(usdcAmount, 30_000e6, 1e9);
        assertApproxEqRel(wethAmount, 10e18, 1e9);
    }

    function test_GetTokenBalances_NativeEthCoinOfCryptoPoolReportedAsWeth() external {
        address[] memory coins = new address[](2);
        coins[0] = address(usdc);
        coins[1] = NATIVE_ETH;
        uint256[] memory balances = new uint256[](2);
        balances[0] = 3_000_000e6;
        balances[1] = 1_000e18;
        registry.setPool(address(cryptoPool), address(cryptoPool), coins, balances);
        _activate(CURVE_INDEX, abi.encode(address(cryptoPool)));
        _moveLp(cryptoPool, address(protector), 500e18);

        (uint256 wethAmount,) = _reported(CURVE_INDEX, address(weth));

        assertApproxEqRel(wethAmount, 10e18, 1e9);
    }

    function test_GetTokenBalances_CryptoPoolWithWrongCoinCountReverts() external {
        _activate(CURVE_INDEX, abi.encode(address(cryptoPool)));
        _moveLp(cryptoPool, address(protector), 500e18);
        address[] memory coins = new address[](4);
        coins[0] = address(usdc);
        coins[1] = address(weth);
        coins[2] = address(wbtc);
        coins[3] = address(dai);
        uint256[] memory balances = new uint256[](4);
        balances[0] = 1;
        balances[1] = 1;
        balances[2] = 1;
        balances[3] = 1;
        registry.setPool(address(cryptoPool), address(cryptoPool), coins, balances);

        vm.expectRevert("CRV: coin count");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));

        coins = new address[](1);
        coins[0] = address(usdc);
        registry.setPool(address(cryptoPool), address(cryptoPool), coins, balances);
        vm.expectRevert("CRV: coin count");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));
    }

    function test_GetTokenBalances_CryptoPoolMissingFromRegistryReverts() external {
        _activate(CURVE_INDEX, abi.encode(address(cryptoPool)));
        _moveLp(cryptoPool, address(protector), 500e18);
        address poolAddress = address(cryptoPool);
        vm.mockCallRevert(address(registry), abi.encodeCall(ICurveMetaRegistry.get_coins, (poolAddress)), "");
        vm.mockCallRevert(address(registry), abi.encodeCall(ICurveMetaRegistry.get_balances, (poolAddress)), "");

        vm.expectRevert("CRV: coin count");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));
    }

    function test_GetTokenBalances_EmptiedCryptoCoinBalanceReverts() external {
        _activate(CURVE_INDEX, abi.encode(address(cryptoPool)));
        _moveLp(cryptoPool, address(protector), 500e18);
        uint256[] memory balances = new uint256[](2);
        balances[0] = 3_000_000e6;
        registry.setBalances(address(cryptoPool), balances);

        vm.expectRevert("CRV: pool balance");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));
    }

    function test_GetTokenBalances_CryptoCoinPriceBelowOneUnitReverts() external {
        _useBasketFeedDecimals(address(weth), 40);
        _activate(CURVE_INDEX, abi.encode(address(cryptoPool)));
        _moveLp(cryptoPool, address(protector), 500e18);

        vm.expectRevert("CRV: coin price");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));
    }

    function test_GetTokenBalances_CryptoFeedScaleAbove77Reverts() external {
        _useBasketFeedDecimals(address(weth), 78);
        _activate(CURVE_INDEX, abi.encode(address(cryptoPool)));
        _moveLp(cryptoPool, address(protector), 500e18);

        vm.expectRevert("CRV: feed scale");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));
    }

    /// @dev H5 for two coins on a pool balanced at its price scale p (USDC per WETH): x0 USDC and x0 / p WETH,
    ///      D = 2 * x0, virtual price = sqrt(D / 2 * D / (2 * p)) / supply (Curve's get_xcp). The LP is worth its
    ///      share of D times the cheaper of $1 per USDC and the oracle WETH price over p, and never more than its share
    ///      of the balances.
    function testFuzz_GetTokenBalances_TwoCoinValueIsTheShareOfDAtTheCheaperCoin(uint256 scaleSeed, uint256 priceSeed)
        external
    {
        uint256 scale = bound(scaleSeed, 1_000e18, 9_000e18);
        uint256 wethUsd = bound(priceSeed, 1_000, 9_000);
        uint256 x0 = 3_000_000e18;
        uint256 wethBalance = x0 * 1e18 / scale;
        uint256 virtualPrice = Math.sqrt(x0 * wethBalance) * 1e18 / 50_000e18;
        MockCurvePool pool = _newPool(virtualPrice, true);
        pool.mint(LP_HOLDER, 50_000e18);
        pool.setPrices(scale, scale);
        address[] memory coins = new address[](2);
        coins[0] = address(usdc);
        coins[1] = address(weth);
        uint256[] memory balances = new uint256[](2);
        balances[0] = 3_000_000e6;
        balances[1] = wethBalance;
        registry.setPool(address(pool), address(pool), coins, balances);
        wethFeed.setAnswer(int256(wethUsd * 1e8));
        _activate(CURVE_INDEX, abi.encode(address(pool)));
        _moveLp(pool, address(protector), 500e18);

        (uint256 usdcAmount,) = _reported(CURVE_INDEX, address(usdc));
        (uint256 wethAmount,) = _reported(CURVE_INDEX, address(weth));

        uint256 value = usdcAmount * 1e12 + wethAmount * wethUsd;
        uint256 shareOfD = 2 * x0 / 100;
        uint256 expected = Math.min(shareOfD, shareOfD * wethUsd * 1e18 / scale);
        uint256 proRata = 30_000e18 + wethBalance / 100 * wethUsd;
        assertApproxEqRel(value, expected, 1e12);
        assertLe(value, proRata + proRata / 1e12);
    }

    /// @dev BREAKING_CHANGES 2026-11-05: the oracle price product is gone, so feed answers near 1e30 no longer revert;
    ///      a price scale product above uint256 does.
    function test_GetTokenBalances_PriceScaleProductOverflowReverts() external {
        MockCurvePool triPool = _deployTriPool(1e18, 1e18);
        _activate(CURVE_INDEX, abi.encode(address(triPool)));
        _moveLp(triPool, address(protector), 1e24);
        usdcFeed.setAnswer(1e30);
        usdtFeed.setAnswer(1e30);
        daiFeed.setAnswer(1e30);
        (uint256 usdcAmount,) = _reported(CURVE_INDEX, address(usdc));
        assertEq(usdcAmount, 1e12);

        // 1e18 * 1e30 * 1e30 is above 2^256 - 1 = 1.16e77
        triPool.setTricryptoPriceScales(1e30, 1e30);
        vm.expectRevert(stdError.arithmeticError);
        reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));
    }

    function test_GetTokenBalances_ZeroOrMissingPriceScaleReverts() external {
        _activate(CURVE_INDEX, abi.encode(address(cryptoPool)));
        _moveLp(cryptoPool, address(protector), 500e18);

        cryptoPool.setPrices(0, 3000e18);
        vm.expectRevert("CRV: price scale");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));

        vm.mockCallRevert(address(cryptoPool), abi.encodeWithSignature("price_scale()"), "no price_scale");
        vm.expectRevert("no price_scale");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));
    }

    function test_GetTokenBalances_ThreeCoinZeroPriceScaleReverts() external {
        MockCurvePool triPool = _deployTriPool(1e18, 0);
        _activate(CURVE_INDEX, abi.encode(address(triPool)));
        _moveLp(triPool, address(protector), 1e24);

        vm.expectRevert("CRV: price scale");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));
    }

    /// @dev floor(cbrt(1e18 * 1e18 * (1e18 - 1))) = 1e18 - 1, because (1e18 - 1)^3 = 1e54 - 3e36 + 3e18 - 1 is below
    ///      the product 1e54 - 1e36 and 1e54 is above it. Rounding the root up would value the position above its
    ///      share.
    function test_GetTokenBalances_CubeRootOfPriceScaleProductRoundsDown() external {
        MockCurvePool triPool = _deployTriPool(1e18, 1e18 - 1);
        _activate(CURVE_INDEX, abi.encode(address(triPool)));
        _moveLp(triPool, address(protector), 1e24);

        (uint256 usdcAmount,) = _reported(CURVE_INDEX, address(usdc));
        (uint256 daiAmount,) = _reported(CURVE_INDEX, address(dai));

        // the whole supply: 3 * 1e24 * (1e18 - 1) / 1e18 = $3M - 3e-12 at $1 per unit, over spot $1M of each coin
        assertEq(usdcAmount, 999_999_999_999);
        assertEq(daiAmount, 1e24 - 1e6);
    }

    /// @dev Audit B: the final decrement of the cube root is reachable. With price scales 6.40000000000000004800e34
    ///      and 1 the product is 6.4e52 + 4.8e35; eight Newton steps from 2^59 end at 4e17 + 1, while
    ///      (4e17 + 1)^3 = 6.4e52 + 4.8e35 + 1.2e18 + 1 is above the product, so floor(cbrt) is 4e17 and the
    ///      decrement must run. DAI $1, CRV priced at $1e17 so that 10 wei is $1, WETH at $1: the cheapest coin
    ///      against its scale is DAI, the position is the whole supply, 1e18 at virtual price 1, and its value is
    ///      3 * 4e17 = 1.2e18, a third of it in each $1 of spot; without the decrement DAI and WETH would each come
    ///      out one wei higher.
    function test_GetTokenBalances_CubeRootDecrementOfNewtonOvershootRuns() external {
        MockCurvePool triPool = _newPool(1e18, true);
        triPool.mint(LP_HOLDER, 1e18);
        address[] memory coins = new address[](3);
        coins[0] = address(dai);
        coins[1] = address(crv);
        coins[2] = address(weth);
        uint256[] memory balances = new uint256[](3);
        balances[0] = 1e18;
        balances[1] = 10;
        balances[2] = 1e18;
        registry.setPool(address(triPool), address(triPool), coins, balances);
        triPool.setTricryptoPriceScales(64000000000000000480000000000000000, 1);
        crvFeed.setAnswer(1e25);
        wethFeed.setAnswer(1e8);
        _activate(CURVE_INDEX, abi.encode(address(triPool)));
        _moveLp(triPool, address(protector), 1e18);

        (uint256 daiAmount,) = _reported(CURVE_INDEX, address(dai));
        (uint256 crvAmount,) = _reported(CURVE_INDEX, address(crv));
        (uint256 wethAmount,) = _reported(CURVE_INDEX, address(weth));

        assertEq(daiAmount, 4e17);
        assertEq(crvAmount, 4);
        assertEq(wethAmount, 4e17);
    }

    /// @dev H5 lower bound for three coins: WBTC 10 % above its price scale, WETH 10 % below; the cheapest coin against
    ///      its scale (WETH) sets the unit price, so the LP is worth less than its pro-rata balances at the oracle.
    function test_GetTokenBalances_ThreeCoinCryptoPoolValuedAtTheCheapestCoinAgainstItsScale() external {
        MockCurvePool triPool = _newPool(1_062658569182611066, true);
        triPool.mint(LP_HOLDER, 5_000e18);
        address[] memory coins = new address[](3);
        coins[0] = address(usdc);
        coins[1] = address(wbtc);
        coins[2] = address(weth);
        uint256[] memory balances = new uint256[](3);
        balances[0] = 3_000_000e6;
        balances[1] = 50e8;
        balances[2] = 1_000e18;
        registry.setPool(address(triPool), address(triPool), coins, balances);
        triPool.setTricryptoPriceScales(60_000e18, 3_000e18);
        _activate(CURVE_INDEX, abi.encode(address(triPool)));
        _moveLp(triPool, address(protector), 50e18);
        wbtcFeed.setAnswer(66_000e8);
        wethFeed.setAnswer(2_700e8);

        (uint256 usdcAmount,) = _reported(CURVE_INDEX, address(usdc));
        (uint256 wbtcAmount,) = _reported(CURVE_INDEX, address(wbtc));
        (uint256 wethAmount,) = _reported(CURVE_INDEX, address(weth));

        // 1 % of D = 90000 units at min(1, 66000 / 60000, 2700 / 3000) = $0.9 each: $81000; the pro-rata balances,
        // 30000 USDC, 0.5 WBTC and 10 WETH, are worth $30000 + $33000 + $27000 = $90000
        uint256 value = usdcAmount * 1e12 + wbtcAmount * 66_000e10 + wethAmount * 2_700;
        assertApproxEqRel(value, 81_000e18, 1e12);
        assertApproxEqRel(usdcAmount, uint256(81_000e6) * 30 / 90, 1e12);
    }

    function _deployRatedPool(bytes memory storedRates) internal returns (MockCurvePool ratedPool) {
        ratedPool = _newPool(1e18, false);
        ratedPool.mint(LP_HOLDER, 2_100_000e18);
        ratedPool.setStoredRatesAnswer(storedRates);
        address[] memory coins = new address[](2);
        coins[0] = address(usdc);
        coins[1] = address(dai);
        uint256[] memory balances = new uint256[](2);
        balances[0] = 1_000_000e6;
        balances[1] = 1_000_000e18;
        registry.setPool(address(ratedPool), address(ratedPool), coins, balances);
    }

    function _useBasketFeedDecimals(address token, uint8 feedDecimals) internal {
        TokenConfig[] memory tokenConfigs = _basketTokenConfigs();
        for (uint256 i; i < tokenConfigs.length; i++) {
            if (address(tokenConfigs[i].token) == token) tokenConfigs[i].feed_decimals = feedDecimals;
        }
        protector = _deployCurveProtector(tokenConfigs);
    }

    /// @dev Tricrypto USDC/USDT/DAI pool at $1 each, balanced at the given price scales of USDT and DAI against USDC:
    ///      1M of each coin, supply 1e24 at virtual price 1, all of it held by LP_HOLDER.
    function _deployTriPool(uint256 usdtScale, uint256 daiScale) internal returns (MockCurvePool triPool) {
        triPool = _newPool(1e18, true);
        triPool.mint(LP_HOLDER, 1e24);
        address[] memory coins = new address[](3);
        coins[0] = address(usdc);
        coins[1] = address(usdt);
        coins[2] = address(dai);
        uint256[] memory balances = new uint256[](3);
        balances[0] = 1e12;
        balances[1] = 1e12;
        balances[2] = 1e24;
        registry.setPool(address(triPool), address(triPool), coins, balances);
        triPool.setTricryptoPriceScales(usdtScale, daiScale);
    }
}
