// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Config, ProtectorV2, TokenConfig} from "../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {ProtectorBridgeV1} from "../../src/libraries/protector-viewer/ProtectorBridge.sol";
import {
    BalanceCalculator,
    ExplainedBalanceComponent,
    TokenPrice
} from "../../src/libraries/protector-viewer/BalanceCalculator.sol";
import {TokenAmount} from "../../src/libraries/protector-viewer/IProtocolViewModule.sol";
import {MockToken} from "../helpers/MockToken.sol";
import {MockPriceFeed} from "../helpers/MockPriceFeed.sol";

/// Master ea0cb5ef (M11): the viewer values the native coin as config.native_wrapper (NATIVE_INDEX), as NAV does.
/// Stand "Polygon": USDC main at 1 USD, WPOL at 0.25 USD, WETH at 3000 USD; the Protector holds 1 WETH and 4 POL.
/// A native row priced as WETH would read 12 000 USD instead of 1 USD.
contract ViewerNativeIndexTest is Test {
    address internal PILOT = makeAddr("pilot");
    address internal PLATFORM = makeAddr("platform");
    MockToken internal wpol;
    MockToken internal weth;
    MockToken internal usdc;
    ProtectorV2 internal protector;
    ProtectorBridgeV1 internal bridge;
    BalanceCalculator internal calculator;

    function setUp() public {
        vm.chainId(137);
        wpol = new MockToken("Wrapped POL", "WPOL", 18, false);
        weth = new MockToken("Wrapped Ether", "WETH", 18, false);
        usdc = new MockToken("USD Coin", "USDC", 6, false);
        TokenConfig[] memory tokens = new TokenConfig[](3);
        tokens[0] = TokenConfig(wpol, 18, new MockPriceFeed(0.25e8, 8), 60, 8, true, false);
        tokens[1] = TokenConfig(weth, 18, new MockPriceFeed(3000e8, 8), 60, 8, true, false);
        tokens[2] = TokenConfig(usdc, 6, new MockPriceFeed(1e8, 8), 60, 8, true, false);
        for (uint256 i = 1; i < tokens.length; i++) {
            for (uint256 j = i; j > 0 && address(tokens[j].token) < address(tokens[j - 1].token); j--) {
                (tokens[j], tokens[j - 1]) = (tokens[j - 1], tokens[j]);
            }
        }
        Config memory config;
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = usdc;
        config.native_wrapper = wpol;
        config.weth = weth;
        config.usdc = usdc;
        config.action_lock_seconds = 1;
        config.max_mt_total_tvl = type(uint128).max;
        config.tokens = tokens;
        protector = new ProtectorV2(config);
        bridge = new ProtectorBridgeV1(address(0));
        calculator = new BalanceCalculator(address(bridge));

        weth.mint(address(protector), 1 ether);
        vm.deal(address(protector), 4 ether);
    }

    function test_CalculateAllBalances_NativeRowIsValuedAsTheWrappedNative() public view {
        ExplainedBalanceComponent[] memory rows = calculator.calculateAllBalances(address(protector), address(0));

        assertEq(rows.length, 4, "three basket rows and the native row");
        ExplainedBalanceComponent memory native = rows[3];
        assertEq(native.name, "native");
        assertEq(native.token_address, address(0));
        assertEq(native.token_value, 4 ether);
        assertEq(native.usd_value, 1e8, "4 POL at 0.25 USD");
        assertEq(native.main_token_value, 1e6, "1 USDC");
        assertFalse(native.from_price_reader);
    }

    function test_CalculateAllBalances_RowsSumUpToNav() public view {
        ExplainedBalanceComponent[] memory rows = calculator.calculateAllBalances(address(protector), address(0));
        uint256 sum;
        for (uint256 i; i < rows.length; i++) sum += rows[i].main_token_value;

        assertEq(protector.getMainTokenTotalBalance(), 3001e6, "1 WETH at 3000 USD and 4 POL at 0.25 USD");
        assertEq(sum, 3001e6);
    }

    function test_CollectTokenPrices_NativeRowCarriesTheWrappedNativePrice() public view {
        TokenPrice[] memory prices = calculator.collectTokenPrices(address(protector), address(0));

        assertEq(prices.length, 4, "three basket prices and the native one");
        TokenPrice memory native = prices[3];
        assertEq(native.name, "native");
        assertEq(native.token_address, address(0));
        assertEq(native.usd_price, 0.25e8);
        assertTrue(native.is_fresh);
    }

    function test_GetTokenPrice_NativeIsPricedAsTheWrappedNative() public view {
        assertEq(calculator.getTokenPrice(address(protector), IERC20Extended(address(0)), address(0)), 0.25e8);
        assertEq(calculator.getTokenPrice(address(protector), weth, address(0)), 3000e8);
    }

    function test_Bridge_NativeResolvesToTheWrappedNativeIndexAndPrice() public view {
        (bool found, uint8 index) = bridge.tryResolveIndex(address(protector), address(0));
        TokenAmount memory native = bridge.toTokenAmount(address(protector), address(0), 4 ether);

        assertTrue(found);
        assertEq(index, protector.NATIVE_INDEX());
        assertEq(address(protector.getToken(index).token), address(wpol));
        assertEq(native.token, address(0));
        assertEq(native.symbol, "WPOL");
        assertEq(native.decimals, 18);
        assertEq(native.usdValue, 1e8, "4 POL at 0.25 USD");
        assertEq(native.mainTokenValue, 1e6);
    }
}
