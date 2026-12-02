// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {console2} from "forge-std/console2.sol";
import {CurveValuationBasket, CurveValuationHarness} from "../../unit/CurveCryptoswapValuationTest.t.sol";
import {ProtectorV2, ProtectorExtension, Config, TokenConfig, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {ICurvePool} from "../../../src/interfaces/curve/ICurvePool.sol";
import {ICurveMetaRegistry} from "../../../src/interfaces/curve/ICurveMetaRegistry.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {BalanceReport} from "../../../src/protocolReaders/libraries/BalanceAccumulator.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";

interface IWstETHRate {
    function stEthPerToken() external view returns (uint256);
}

contract CurveCryptoswapValuationForkTest is Test {
    function test_EthereumSixCryptoswapPools() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ETHEREUM_URL"));
        ICurveMetaRegistry registry =
            ICurveMetaRegistry(ProtocolAddressesConfig.getEthereumMainnetConfig().curveMetaRegistry);
        uint256 btc = uint256(IChainlinkAggregator(0xF4030086522a5bEEa4988F8cA5B36dbC97BeE88c).latestAnswer()) * 1e10;
        uint256 eth = uint256(IChainlinkAggregator(0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419).latestAnswer()) * 1e10;
        uint256 usdt = uint256(IChainlinkAggregator(0x3E7d1eAB13ad0104d2750B8863b489D65364e32D).latestAnswer()) * 1e10;
        uint256 usdc = uint256(IChainlinkAggregator(0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6).latestAnswer()) * 1e10;
        _checkPool(registry, 0xf5f5B97624542D72A9E06f04804Bf81baA15e2B4, [usdt, btc, eth]);
        _checkPool(registry, 0xD51a44d3FaE010294C616388b506AcdA1bfAAE46, [usdt, btc, eth]);
        _checkPool(registry, 0x7F86Bf177Dd4F3494b841a37e810A34dD56c829B, [usdc, btc, eth]);
        uint256 wsteth = Math.mulDiv(eth, IWstETHRate(0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0).stEthPerToken(), 1e18);
        _checkPool(registry, 0x2889302a794dA87fBF1D6Db415C1492194663D13, [uint256(1e18), btc, wsteth]);
        _checkPool(registry, 0x8a4f252812dFF2A8636E4F7EB249d8FC2E3bd77f, [uint256(1e18), btc, eth]);
        _checkEntryRejected(registry, 0x8a4f252812dFF2A8636E4F7EB249d8FC2E3bd77f, [uint256(1e18), btc, eth]);
        _checkPool(registry, 0x80466c64868E1ab14a1Ddf27A676C3fcBE638Fe5, [usdt, btc, eth]);
    }

    function test_ArbitrumTwoCryptoswapPools() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"));
        ICurveMetaRegistry registry =
            ICurveMetaRegistry(ProtocolAddressesConfig.getArbitrumMainnetConfig().curveMetaRegistry);
        uint256 btc = uint256(IChainlinkAggregator(0x6ce185860a4963106506C203335A2910413708e9).latestAnswer()) * 1e10;
        uint256 eth = uint256(IChainlinkAggregator(0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612).latestAnswer()) * 1e10;
        uint256 usdt = uint256(IChainlinkAggregator(0x3f3f5dF88dC9F13eac63DF89EC16ef6e7E25DdE7).latestAnswer()) * 1e10;
        _checkPool(registry, 0x960ea3e3C7FB317332d990873d354E18d7645590, [usdt, btc, eth]);
        _checkPool(registry, 0x82670f35306253222F8a165869B28c64739ac62e, [uint256(1e18), btc, eth]);
        _checkEntryRejected(registry, 0x82670f35306253222F8a165869B28c64739ac62e, [uint256(1e18), btc, eth]);
    }

    function _checkEntryRejected(ICurveMetaRegistry registry, address pool, uint256[3] memory prices) internal {
        prices[1] = Math.mulDiv(prices[0], ICurvePool(pool).price_scale(0), 2e18);
        address stableFactory = block.chainid == 1
            ? ProtocolAddressesConfig.getEthereumMainnetConfig().curveStableswapNgFactory
            : ProtocolAddressesConfig.getArbitrumMainnetConfig().curveStableswapNgFactory;
        ProdReader2 reader = new ProdReader2(
            address(registry),
            stableFactory,
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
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
        Config memory config;
        config.pilot = address(this);
        config.platform = address(0xBEEF);
        config.action_lock_seconds = 1;
        config.action_balance_delta_limit = 0.01e18;
        config.action_balance_rounding_limit = 0.001e18;
        config.accumulated_decrease_limit = 0.05e18;
        config.max_mt_total_tvl = type(uint128).max;
        config.tokens = new TokenConfig[](3);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = reader;
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(uint256(2));
        address[8] memory coins = registry.get_coins(pool);
        config.main_token = IERC20Extended(coins[0]);
        config.usdc = IERC20Extended(coins[0]);
        config.native_wrapper = IERC20Extended(coins[2]);
        config.weth = config.native_wrapper;
        for (uint256 i; i < 3; i++) {
            config.tokens[i].token = IERC20Extended(coins[i]);
            config.tokens[i].token_decimals = IERC20Extended(coins[i]).decimals();
            config.tokens[i].price_feed = new MockPriceFeed(int256(prices[i]), 18);
            config.tokens[i].feed_decimals = 18;
            config.tokens[i].is_usd_denominated = true;
            config.tokens[i].heartbeat_minutes = type(uint16).max;
        }
        for (uint256 i; i < 3; i++) {
            for (uint256 j = i + 1; j < 3; j++) {
                if (address(config.tokens[j].token) < address(config.tokens[i].token)) {
                    (config.tokens[i], config.tokens[j]) = (config.tokens[j], config.tokens[i]);
                }
            }
        }
        ProtectorV2 protector = new ProtectorV2(config);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = ProtocolAction({
            reader_index: 0,
            contract_index: 255,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(uint8(1)), abi.encode(pool)),
            relative_amount_slot_indexes: new bytes(0)
        });
        protector.performMultipleActions(actions, "");
        uint256[8] memory balances = registry.get_balances(pool);
        uint256[3] memory amounts;
        IERC20Extended[] memory approved = new IERC20Extended[](3);
        uint256[] memory allowances = new uint256[](3);
        for (uint256 i; i < 3; i++) {
            amounts[i] = balances[i] / 10_000;
            deal(coins[i], address(protector), amounts[i]);
            approved[i] = IERC20Extended(coins[i]);
            allowances[i] = amounts[i];
        }
        actions[0].contract_index = 1;
        actions[0].approved_tokens = approved;
        actions[0].approved_amounts = allowances;
        actions[0].data = abi.encodeWithSignature("add_liquidity(uint256[3],uint256)", amounts, uint256(0));
        vm.expectRevert(bytes("E_56"));
        protector.performMultipleActions(actions, "");
        for (uint256 i; i < 3; i++) {
            assertEq(IERC20Extended(coins[i]).balanceOf(address(protector)), amounts[i]);
            assertEq(IERC20Extended(coins[i]).allowance(address(protector), pool), 0);
        }
        assertEq(IERC20Extended(registry.get_lp_token(pool)).balanceOf(address(protector)), 0);
    }

    function _checkPool(ICurveMetaRegistry registry, address pool, uint256[3] memory prices) internal {
        CurveValuationHarness harness = new CurveValuationHarness();
        CurveValuationBasket basket = new CurveValuationBasket();
        address[8] memory poolCoins = registry.get_coins(pool);
        uint256[8] memory balances = registry.get_balances(pool);
        address[] memory coins = new address[](3);
        uint256[] memory values = new uint256[](3);
        uint8[] memory decimals = new uint8[](3);
        for (uint256 i; i < 3; i++) {
            coins[i] = poolCoins[i];
            values[i] = prices[i];
            decimals[i] = IERC20Extended(coins[i]).decimals();
        }
        basket.setCoins(coins, values, decimals);
        address lp = registry.get_lp_token(pool);
        if (lp == address(0)) lp = pool;
        uint256 supply = IERC20Extended(lp).totalSupply();
        uint256 lpAmount = supply / 1000;
        uint256 gasBefore = gasleft();
        BalanceReport memory report =
            harness.lpPosition(ProtectorV2(payable(address(basket))), registry, pool, lpAmount);
        uint256 gasUsed = gasBefore - gasleft();
        uint256 value;
        for (uint256 i; i < report.count; i++) {
            for (uint256 j; j < 3; j++) {
                if (address(report.tokens[i]) == coins[j]) {
                    value += Math.mulDiv(report.amounts[i], prices[j], 10 ** decimals[j]);
                }
            }
        }
        uint256 spot;
        for (uint256 i; i < 3; i++) {
            spot += Math.mulDiv(Math.mulDiv(balances[i], lpAmount, supply), prices[i], 10 ** decimals[i]);
        }
        assertGt(value, 0);
        assertLe(value, spot);
        uint256 product = prices[0] * prices[1] * prices[2];
        uint256 root = 1 << (Math.log2(product) / 3 + 1);
        for (uint256 i; i < 8; i++) {
            root = (2 * root + product / (root * root)) / 3;
        }
        if (root > product / root / root) root--;
        uint256 oldValue =
            Math.mulDiv(Math.mulDiv(lpAmount, ICurvePool(pool).get_virtual_price(), 1e18), root, 1e18) * 3;
        assertLe(value, oldValue);
        console2.log("pool", pool);
        console2.log("old value USD e18", oldValue);
        console2.log("new value USD e18", value);
        console2.log("reduction bps", Math.mulDiv(oldValue - value, 10_000, oldValue));
        console2.log("valuation gas", gasUsed);
    }
}
