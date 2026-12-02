// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {ProtectorV2, TokenConfig} from "../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {CurveLpValuation} from "../../src/protocolReaders/libraries/CurveLpValuation.sol";
import {BalanceReport, newReport} from "../../src/protocolReaders/libraries/BalanceAccumulator.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ICurveMetaRegistry} from "../../src/interfaces/curve/ICurveMetaRegistry.sol";

contract CurveValuationBasket {
    IERC20Extended[] internal tokens;
    uint256[] internal prices;
    TokenConfig[] internal configs;

    function setCoins(address[] memory coins, uint256[] memory values, uint8[] memory decimals) external {
        delete tokens;
        delete prices;
        delete configs;
        for (uint256 i; i < coins.length; i++) {
            tokens.push(IERC20Extended(coins[i]));
            prices.push(values[i]);
            configs.push();
            configs[i].token = IERC20Extended(coins[i]);
            configs[i].token_decimals = decimals[i];
            configs[i].feed_decimals = 18;
            configs[i].is_usd_denominated = true;
        }
    }

    function getTokensInfo(bool, bool, bool)
        external
        view
        returns (IERC20Extended[] memory, uint256[] memory, TokenConfig[] memory)
    {
        return (tokens, prices, configs);
    }
}

contract CurvePriceScaleMock {
    uint256[2] internal scales;

    function setScales(uint256 first, uint256 second) external {
        scales = [first, second];
    }

    function price_scale() external view returns (uint256) {
        return scales[0];
    }

    function price_scale(uint256 i) external view returns (uint256) {
        return scales[i];
    }
}

contract CurveValuationHarness {
    function lpPosition(ProtectorV2 protector, ICurveMetaRegistry registry, address pool, uint256 amount)
        external
        view
        returns (BalanceReport memory report)
    {
        report = newReport(8);
        CurveLpValuation.addLpBalances(
            report, protector, registry, pool, CurveLpValuation.lpToken(registry, pool), amount
        );
    }

    function cryptoswap(
        ProtectorV2 protector,
        address pool,
        CurveLpValuation.PoolCoins memory coins,
        CurveLpValuation.Position memory position
    ) external view returns (BalanceReport memory report) {
        report = newReport(8);
        CurveLpValuation._addCryptoswapBalances(report, protector, pool, coins, position);
    }

    function stableswap(
        ProtectorV2 protector,
        CurveLpValuation.PoolCoins memory coins,
        CurveLpValuation.Position memory position
    ) external view returns (BalanceReport memory report) {
        report = newReport(8);
        CurveLpValuation._addStableswapBalances(report, protector, coins, position);
    }
}

contract CurveCryptoswapValuationTest is Test {
    CurveValuationBasket internal basket;
    CurvePriceScaleMock internal pool;
    CurveValuationHarness internal harness;

    function setUp() external {
        basket = new CurveValuationBasket();
        pool = new CurvePriceScaleMock();
        harness = new CurveValuationHarness();
    }

    function test_TwocryptoSkewedPriceCannotOvervaluePosition() external {
        CurveLpValuation.PoolCoins memory coins = _setBasket(2, [uint256(1e18), uint256(1e18), uint256(0)]);
        coins.balances[0] = 10e18;
        coins.balances[1] = 100e18;
        pool.setScales(4e18, 0);
        CurveLpValuation.Position memory position = CurveLpValuation.Position(100e18, 100e18, 1.025e18);
        BalanceReport memory report =
            harness.cryptoswap(ProtectorV2(payable(address(basket))), address(pool), coins, position);
        uint256 value = report.amounts[0] + report.amounts[1];
        assertApproxEqAbs(value, 102.5e18, 2);
        assertLe(value, 110e18);
    }

    function test_TricryptoSkewedPriceCannotOvervaluePosition() external {
        CurveLpValuation.PoolCoins memory coins = _setBasket(3, [uint256(1e18), uint256(1e18), uint256(1e18)]);
        coins.balances[0] = 1e18;
        coins.balances[1] = 10e18;
        coins.balances[2] = 10e18;
        pool.setScales(8e18, 8e18);
        CurveLpValuation.Position memory position = CurveLpValuation.Position(10e18, 10e18, 1e18);
        BalanceReport memory report =
            harness.cryptoswap(ProtectorV2(payable(address(basket))), address(pool), coins, position);
        uint256 value = report.amounts[0] + report.amounts[1] + report.amounts[2];
        assertApproxEqAbs(value, 15e18, 3);
        assertLe(value, 21e18);
    }

    function test_CoinZeroCanSetMinimumFactor() external {
        CurveLpValuation.PoolCoins memory coins = _setBasket(2, [uint256(1e18), uint256(8e18), uint256(0)]);
        coins.balances[0] = 200e18;
        coins.balances[1] = 50e18;
        pool.setScales(4e18, 0);
        BalanceReport memory report = harness.cryptoswap(
            ProtectorV2(payable(address(basket))), address(pool), coins, CurveLpValuation.Position(100e18, 100e18, 1e18)
        );
        uint256 value = report.amounts[0] + report.amounts[1] * 8;
        assertApproxEqAbs(value, 400e18, 9);
    }

    function test_ThirdCoinCanSetMinimumFactor() external {
        CurveLpValuation.PoolCoins memory coins = _setBasket(3, [uint256(2e18), uint256(16e18), uint256(4e18)]);
        coins.balances[0] = 4e18;
        coins.balances[1] = 0.5e18;
        coins.balances[2] = 0.5e18;
        pool.setScales(8e18, 8e18);
        BalanceReport memory report = harness.cryptoswap(
            ProtectorV2(payable(address(basket))), address(pool), coins, CurveLpValuation.Position(1e18, 1e18, 1e18)
        );
        uint256 value = report.amounts[0] * 2 + report.amounts[1] * 16 + report.amounts[2] * 4;
        assertApproxEqAbs(value, 6e18, 22);
    }

    function test_OracleAlignedScalesPreserveValue() external {
        CurveLpValuation.PoolCoins memory coins = _setBasket(3, [uint256(1e18), uint256(8e18), uint256(8e18)]);
        coins.balances[0] = 4e18;
        coins.balances[1] = 0.5e18;
        coins.balances[2] = 0.5e18;
        pool.setScales(8e18, 8e18);
        BalanceReport memory report = harness.cryptoswap(
            ProtectorV2(payable(address(basket))), address(pool), coins, CurveLpValuation.Position(1e18, 1e18, 1e18)
        );
        assertEq(report.amounts[0] + report.amounts[1] * 8 + report.amounts[2] * 8, 12e18);
    }

    function test_TricryptoHalfPositionsPreserveValueWithDifferentDecimals() external {
        address[] memory tokens = new address[](3);
        tokens[0] = makeAddr("USDC");
        tokens[1] = makeAddr("WBTC");
        tokens[2] = makeAddr("WETH");
        uint256[] memory prices = new uint256[](3);
        prices[0] = 1e18;
        prices[1] = 80_000e18;
        prices[2] = 2_500e18;
        uint8[] memory decimals = new uint8[](3);
        decimals[0] = 6;
        decimals[1] = 8;
        decimals[2] = 18;
        basket.setCoins(tokens, prices, decimals);

        CurveLpValuation.PoolCoins memory coins;
        coins.coins[0] = tokens[0];
        coins.coins[1] = tokens[1];
        coins.coins[2] = tokens[2];
        coins.balances[0] = 17_000_000e6;
        coins.balances[1] = 210e8;
        coins.balances[2] = 6_100e18;
        pool.setScales(80_000e18, 2_500e18);

        uint256 lpAmount = 14_152_560_000_000_000_000;
        CurveLpValuation.Position memory position =
            CurveLpValuation.Position(lpAmount, 1e24, 27_929_607_129_052_717);
        BalanceReport memory full =
            harness.cryptoswap(ProtectorV2(payable(address(basket))), address(pool), coins, position);
        position.lp_amount = lpAmount / 2;
        BalanceReport memory half =
            harness.cryptoswap(ProtectorV2(payable(address(basket))), address(pool), coins, position);

        for (uint256 i; i < 3; i++) {
            assertLe(half.amounts[i] * 2, full.amounts[i]);
            assertLe(full.amounts[i] - half.amounts[i] * 2, 1);
        }
    }

    function test_StableswapValueAndCompositionUnchanged() external {
        CurveLpValuation.PoolCoins memory coins = _setBasket(2, [uint256(1e18), uint256(2e18), uint256(0)]);
        coins.balances[0] = 50e18;
        coins.balances[1] = 50e18;
        BalanceReport memory report = harness.stableswap(
            ProtectorV2(payable(address(basket))), coins, CurveLpValuation.Position(100e18, 100e18, 1e18)
        );
        assertEq(report.amounts[0], uint256(100e18) / 3);
        assertEq(report.amounts[1], uint256(100e18) / 3);
        coins.has_stored_rates = true;
        coins.rates[0] = 1e18;
        coins.rates[1] = 2e18;
        BalanceReport memory withRates = harness.stableswap(
            ProtectorV2(payable(address(basket))), coins, CurveLpValuation.Position(100e18, 100e18, 1e18)
        );
        assertEq(withRates.amounts[0], report.amounts[0]);
        assertEq(withRates.amounts[1], report.amounts[1]);
    }

    function test_ZeroPriceScaleReverts() external {
        CurveLpValuation.PoolCoins memory coins = _setBasket(2, [uint256(1e18), uint256(1e18), uint256(0)]);
        coins.balances[0] = coins.balances[1] = 1e18;
        pool.setScales(0, 0);
        vm.expectRevert(bytes("CRV: price scale"));
        harness.cryptoswap(
            ProtectorV2(payable(address(basket))), address(pool), coins, CurveLpValuation.Position(1e18, 1e18, 1e18)
        );
    }

    function testFuzz_ConservativeValueForExactPowerPriceScales(
        uint64 scale0,
        uint64 scale1,
        uint64 price0,
        uint64 price1,
        uint64 price2,
        bool threeCoins
    ) external {
        uint256 count = threeCoins ? 3 : 2;
        uint256[3] memory prices = [bound(price0, 1e16, 1e22), bound(price1, 1e16, 1e22), bound(price2, 1e16, 1e22)];
        uint256 a = bound(scale0, 1, 100);
        uint256 b = bound(scale1, 1, 100);
        uint256 first = (threeCoins ? a ** 3 : a ** 2) * 1e18;
        uint256 second = b ** 3 * 1e18;
        CurveLpValuation.PoolCoins memory coins = _setBasket(count, prices);
        pool.setScales(first, second);
        uint256 scaleRoot = (threeCoins ? a * b : a) * 1e18;
        coins.balances[0] = scaleRoot;
        coins.balances[1] = Math.mulDiv(scaleRoot, 1e18, first, Math.Rounding.Ceil);
        if (threeCoins) coins.balances[2] = Math.mulDiv(scaleRoot, 1e18, second, Math.Rounding.Ceil);
        BalanceReport memory report = harness.cryptoswap(
            ProtectorV2(payable(address(basket))), address(pool), coins, CurveLpValuation.Position(1e18, 1e18, 1e18)
        );
        uint256 value;
        uint256 spot;
        for (uint256 i; i < count; i++) {
            value += Math.mulDiv(report.amounts[i], prices[i], 1e18);
            spot += Math.mulDiv(coins.balances[i], prices[i], 1e18);
        }
        assertLe(value, spot);
    }

    function _setBasket(uint256 count, uint256[3] memory prices)
        internal
        returns (CurveLpValuation.PoolCoins memory coins)
    {
        address[] memory tokens = new address[](count);
        uint256[] memory values = new uint256[](count);
        uint8[] memory decimals = new uint8[](count);
        for (uint256 i; i < count; i++) {
            tokens[i] = address(uint160(i + 1));
            values[i] = prices[i];
            decimals[i] = 18;
            coins.coins[i] = tokens[i];
        }
        basket.setCoins(tokens, values, decimals);
    }
}
