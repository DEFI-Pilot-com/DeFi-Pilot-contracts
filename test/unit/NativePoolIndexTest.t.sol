// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Config, ProtectorV2, TokenConfig} from "../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {ICurveMetaRegistry} from "../../src/interfaces/curve/ICurveMetaRegistry.sol";
import {UniswapV4PoolLibrary} from "../../src/protocolReaders/uniswapV4PoolLibrary.sol";
import {CurveLpValuation} from "../../src/protocolReaders/libraries/CurveLpValuation.sol";
import {BalanceReport, newReport} from "../../src/protocolReaders/libraries/BalanceAccumulator.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PositionInfo, PositionInfoLibrary} from "v4-periphery/src/libraries/PositionInfoLibrary.sol";
import {MockToken} from "../helpers/MockToken.sol";
import {MockPriceFeed} from "../helpers/MockPriceFeed.sol";

contract NativePoolPositionManagerTest {
    address internal immutable stablecoin;

    constructor(address token) {
        stablecoin = token;
    }

    function getPoolAndPositionInfo(uint256) external view returns (PoolKey memory key, PositionInfo info) {
        key = PoolKey(Currency.wrap(address(0)), Currency.wrap(stablecoin), 3000, 60, IHooks(address(0)));
        info = PositionInfoLibrary.initialize(key, -887220, 887220);
    }
}

contract NativePoolManagerTest {
    function extsload(bytes32) external pure returns (bytes32) {
        return bytes32(0);
    }

    function extsload(bytes32, uint256 length) external pure returns (bytes32[] memory data) {
        data = new bytes32[](length);
        if (length == 3) data[0] = bytes32(uint256(1e18));
    }
}

contract NativeCurvePoolTest {
    function get_virtual_price() external pure returns (uint256) {
        return 1e18;
    }
}

contract NativeCurveRegistryTest {
    address internal immutable stablecoin;

    constructor(address token) {
        stablecoin = token;
    }

    function get_underlying_coins(address) external view returns (address[8] memory coins) {
        coins[0] = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;
        coins[1] = stablecoin;
    }

    function get_underlying_balances(address) external pure returns (uint256[8] memory balances) {
        balances[0] = 1000e18;
        balances[1] = 80e6;
    }
}

contract NativePoolValuationHarnessTest {
    function uniswapV4Position(ProtectorV2 protector, IPoolManager poolManager, address positionManager)
        external view returns (BalanceReport memory report)
    {
        (IERC20Extended[] memory tokens, uint256[] memory prices, TokenConfig[] memory configs) =
            protector.getTokensInfo(true, true, true);
        report = newReport(2);
        UniswapV4PoolLibrary._addPositionAmounts(
            report, protector, poolManager, positionManager, tokens, prices, configs, 1
        );
    }

    function curvePosition(ProtectorV2 protector, ICurveMetaRegistry registry, address pool, address lpToken, uint256 amount)
        external view returns (BalanceReport memory report)
    {
        report = newReport(2);
        CurveLpValuation.addLpBalances(report, protector, registry, pool, lpToken, amount);
    }
}

contract NativePoolIndexTest is Test {
    MockToken internal wrappedPol;
    MockToken internal weth;
    MockToken internal usdc;
    ProtectorV2 internal protector;
    NativePoolValuationHarnessTest internal harness;

    function setUp() external {
        vm.chainId(137);
        wrappedPol = new MockToken("Wrapped POL", "WPOL", 18, false);
        weth = new MockToken("Wrapped Ether", "WETH", 18, false);
        usdc = new MockToken("USD Coin", "USDC", 6, false);
        MockPriceFeed polFeed = new MockPriceFeed(0.08e8, 8);
        MockPriceFeed ethFeed = new MockPriceFeed(1825e8, 8);
        MockPriceFeed usdFeed = new MockPriceFeed(1e8, 8);
        Config memory config;
        config.pilot = makeAddr("pilot");
        config.platform = makeAddr("platform");
        config.main_token = usdc;
        config.native_wrapper = wrappedPol;
        config.weth = weth;
        config.usdc = usdc;
        config.action_lock_seconds = 1;
        config.accumulated_decrease_expiry_seconds = 1 days;
        config.max_mt_total_tvl = type(uint128).max;
        config.tokens = new TokenConfig[](3);
        config.tokens[0] = TokenConfig(wrappedPol, 18, polFeed, 60, 8, true, false);
        config.tokens[1] = TokenConfig(weth, 18, ethFeed, 60, 8, true, false);
        config.tokens[2] = TokenConfig(usdc, 6, usdFeed, 60, 8, true, false);
        for (uint256 i; i < config.tokens.length; i++) {
            for (uint256 j = i + 1; j < config.tokens.length; j++) {
                if (address(config.tokens[j].token) < address(config.tokens[i].token)) {
                    (config.tokens[i], config.tokens[j]) = (config.tokens[j], config.tokens[i]);
                }
            }
        }
        protector = new ProtectorV2(config);
        harness = new NativePoolValuationHarnessTest();
    }

    function test_UniswapV4NativePositionIsReportedAsPol() external {
        NativePoolManagerTest poolManager = new NativePoolManagerTest();
        NativePoolPositionManagerTest positionManager = new NativePoolPositionManagerTest(address(usdc));
        BalanceReport memory report = harness.uniswapV4Position(
            protector, IPoolManager(address(poolManager)), address(positionManager)
        );

        assertEq(report.count, 2);
        assertEq(address(report.tokens[0]), address(wrappedPol));
        assertEq(address(report.tokens[1]), address(usdc));
        assertGt(report.amounts[0], 0);
        assertGt(report.amounts[1], 0);
        assertFalse(report.is_debt[0]);
        uint256 nativeValue = protector.getMainTokenValue(protector.NATIVE_INDEX(), report.amounts[0]);
        assertEq(nativeValue, report.amounts[0] * 80_000 / 1e18);
    }

    function test_CurveNativeLpPositionIsReportedAsPol() external {
        NativeCurvePoolTest pool = new NativeCurvePoolTest();
        NativeCurveRegistryTest registry = new NativeCurveRegistryTest(address(usdc));
        MockToken lpToken = new MockToken("Curve LP", "CRVLP", 18, false);
        lpToken.mint(address(protector), 1e18);
        BalanceReport memory report = harness.curvePosition(
            protector,
            ICurveMetaRegistry(address(registry)),
            address(pool),
            address(lpToken),
            lpToken.balanceOf(address(protector))
        );

        assertEq(report.count, 2);
        assertEq(address(report.tokens[0]), address(wrappedPol));
        assertEq(address(report.tokens[1]), address(usdc));
        assertEq(report.amounts[0], 0.5e18);
        assertEq(report.amounts[1], 40_000);
        assertEq(
            protector.getMainTokenValue(protector.NATIVE_INDEX(), report.amounts[0]) + report.amounts[1],
            80_000
        );
    }
}
