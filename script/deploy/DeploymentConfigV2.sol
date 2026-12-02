// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, TokenConfig} from "../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ICCTPTokenMessengerV2, ICCTPMessageTransmitterV2} from "../../src/interfaces/circle/CCTPV2Interfaces.sol";

library DeploymentConfigV2 {
    function getEthereumMainnetConfig() internal view returns (Config memory config) {
        config = getExampleStrategyConfig();
        config.tokens = new TokenConfig[](2);
        config.tokens[0] = getTokenConfig({
            token: 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48,
            price_feed: 0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6,
            heartbeat_seconds: 23 hours,
            is_usd_denominated: true,
            is_synthetic: false,
            synthetic_decimals: 0
        });
        config.tokens[1] = getTokenConfig({
            token: 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2,
            price_feed: 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419,
            heartbeat_seconds: 1 hours,
            is_usd_denominated: true,
            is_synthetic: false,
            synthetic_decimals: 0
        });
        config.usdc = config.tokens[0].token;
        config.main_token = config.tokens[1].token;
        config.native_wrapper = config.main_token;
        config.weth = config.main_token;
        _configureCCTP(config, 0);
    }

    function getArbitrumMainnetConfig() internal view returns (Config memory config) {
        config = getExampleStrategyConfig();
        config.tokens = new TokenConfig[](2);
        config.tokens[0] = getTokenConfig({
            token: 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1,
            price_feed: 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612,
            heartbeat_seconds: 1755 seconds,
            is_usd_denominated: true,
            is_synthetic: false,
            synthetic_decimals: 0
        });
        config.tokens[1] = getTokenConfig({
            token: 0xaf88d065e77c8cC2239327C5EDb3A432268e5831,
            price_feed: 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3,
            heartbeat_seconds: 255 seconds,
            is_usd_denominated: true,
            is_synthetic: false,
            synthetic_decimals: 0
        });
        config.main_token = config.tokens[0].token;
        config.native_wrapper = config.main_token;
        config.weth = config.main_token;
        config.usdc = config.tokens[1].token;
        config.sequencer_feed_address = IChainlinkAggregator(0xFdB631F5EE196F0ed6FAa767959853A9F217697D);
        _configureCCTP(config, 3);
    }

    function getBaseMainnetConfig() internal view returns (Config memory config) {
        config = getExampleStrategyConfig();
        config.tokens = new TokenConfig[](2);
        config.tokens[0] = getTokenConfig({
            token: 0x4200000000000000000000000000000000000006,
            price_feed: 0x5731Ae06077c79A3B292498940211E0aE7130bd3,
            heartbeat_seconds: 20 minutes,
            is_usd_denominated: true,
            is_synthetic: false,
            synthetic_decimals: 0
        });
        config.tokens[1] = getTokenConfig({
            token: 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913,
            price_feed: 0x7e860098F58bBFC8648a4311b374B1D669a2bc6B,
            heartbeat_seconds: 1 days,
            is_usd_denominated: true,
            is_synthetic: false,
            synthetic_decimals: 0
        });
        config.main_token = config.tokens[0].token;
        config.native_wrapper = config.main_token;
        config.weth = config.main_token;
        config.usdc = config.tokens[1].token;
        config.sequencer_feed_address = IChainlinkAggregator(0xBCF85224fc0756B9Fa45aA7892530B47e10b6433);
        _configureCCTP(config, 6);
    }

    function getOptimismMainnetConfig() internal view returns (Config memory config) {
        config = getExampleStrategyConfig();
        config.tokens = new TokenConfig[](2);
        config.tokens[0] = getTokenConfig({
            token: 0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85,
            price_feed: 0x16a9FA2FDa030272Ce99B29CF780dFA30361E0f3,
            heartbeat_seconds: 1 days,
            is_usd_denominated: true,
            is_synthetic: false,
            synthetic_decimals: 0
        });
        config.tokens[1] = getTokenConfig({
            token: 0x4200000000000000000000000000000000000006,
            price_feed: 0x13e3Ee699D1909E989722E753853AE30b17e08c5,
            heartbeat_seconds: 20 minutes,
            is_usd_denominated: true,
            is_synthetic: false,
            synthetic_decimals: 0
        });
        config.usdc = config.tokens[0].token;
        config.main_token = config.tokens[1].token;
        config.native_wrapper = config.main_token;
        config.weth = config.main_token;
        config.sequencer_feed_address = IChainlinkAggregator(0x371EAD81c9102C9BF4874A9075FFFf170F2Ee389);
        _configureCCTP(config, 2);
    }

    function getPolygonMainnetConfig() internal view returns (Config memory config) {
        config = getExampleStrategyConfig();
        config.tokens = new TokenConfig[](3);
        config.tokens[0] = getTokenConfig({
            token: 0x0d500B1d8E8eF31E21C99d1Db9A6444d3ADf1270,
            price_feed: 0xAB594600376Ec9fD91F8e885dADF0CE036862dE0,
            heartbeat_seconds: 27 seconds,
            is_usd_denominated: true,
            is_synthetic: false,
            synthetic_decimals: 0
        });
        config.tokens[1] = getTokenConfig({
            token: 0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359,
            price_feed: 0xfE4A8cc5b5B2366C1B58Bea3858e81843581b2F7,
            heartbeat_seconds: 27 seconds,
            is_usd_denominated: true,
            is_synthetic: false,
            synthetic_decimals: 0
        });
        config.tokens[2] = getTokenConfig({
            token: 0x7ceB23fD6bC0adD59E62ac25578270cFf1b9f619,
            price_feed: 0xF9680D99D6C9589e2a93a78A04A279e509205945,
            heartbeat_seconds: 27 seconds,
            is_usd_denominated: true,
            is_synthetic: false,
            synthetic_decimals: 0
        });
        config.native_wrapper = config.tokens[0].token;
        config.usdc = config.tokens[1].token;
        config.main_token = config.tokens[2].token;
        config.weth = config.main_token;
        _configureCCTP(config, 7);
    }

    function getBscMainnetConfig() internal view returns (Config memory config) {
        config = getExampleStrategyConfig();
        config.tokens = new TokenConfig[](3);
        config.tokens[0] = getTokenConfig({
            token: 0x2170Ed0880ac9A755fd29B2688956BD959F933F8,
            price_feed: 0x9ef1B8c0E4F7dc8bF5719Ea496883DC6401d5b2e,
            heartbeat_seconds: 1 minutes,
            is_usd_denominated: true,
            is_synthetic: false,
            synthetic_decimals: 0
        });
        config.tokens[1] = getTokenConfig({
            token: 0x8AC76a51cc950d9822D68b83fE1Ad97B32Cd580d,
            price_feed: 0x51597f405303C4377E36123cBc172b13269EA163,
            heartbeat_seconds: 15 minutes,
            is_usd_denominated: true,
            is_synthetic: false,
            synthetic_decimals: 0
        });
        config.tokens[2] = getTokenConfig({
            token: 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c,
            price_feed: 0x0567F2323251f0Aab15c8dFb1967E4e8A7D42aeE,
            heartbeat_seconds: 27 seconds,
            is_usd_denominated: true,
            is_synthetic: false,
            synthetic_decimals: 0
        });
        config.weth = config.tokens[0].token;
        config.usdc = config.tokens[1].token;
        config.main_token = config.tokens[2].token;
        config.native_wrapper = config.main_token;
    }

    function getRobinhoodChainConfig() internal view returns (Config memory config) {
        config = getExampleStrategyConfig();
        config.tokens = new TokenConfig[](2);
        config.tokens[0] = getTokenConfig({
            token: 0x0Bd7D308f8E1639FAb988df18A8011f41EAcAD73,
            price_feed: 0x78F3556b67E17Df817D51Ef5a990cDaF09E8d3A9,
            heartbeat_seconds: 1 days,
            is_usd_denominated: true,
            is_synthetic: false,
            synthetic_decimals: 0
        });
        config.tokens[1] = getTokenConfig({
            token: 0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168,
            price_feed: 0x61B7e5650328764B076A108EFF5fa7282a1B9aD2,
            heartbeat_seconds: 1 days,
            is_usd_denominated: true,
            is_synthetic: false,
            synthetic_decimals: 0
        });
        config.main_token = config.tokens[0].token;
        config.native_wrapper = config.main_token;
        config.weth = config.main_token;

        // USDG fills the required basket slot because USDC migration is disabled on this preset.
        config.usdc = config.tokens[1].token;
    }

    function getConfigByChainId(uint256 chainId) internal view returns (Config memory) {
        if (chainId == 1) return getEthereumMainnetConfig();
        if (chainId == 42161) return getArbitrumMainnetConfig();
        if (chainId == 8453) return getBaseMainnetConfig();
        if (chainId == 10) return getOptimismMainnetConfig();
        if (chainId == 137) return getPolygonMainnetConfig();
        if (chainId == 56) return getBscMainnetConfig();
        if (chainId == 4663) return getRobinhoodChainConfig();
        revert("Unsupported chain ID");
    }

    function getNetworkNameByChainId(uint256 chainId) internal pure returns (string memory) {
        if (chainId == 1) return "Ethereum Mainnet";
        if (chainId == 42161) return "Arbitrum Mainnet";
        if (chainId == 8453) return "Base Mainnet";
        if (chainId == 10) return "Optimism Mainnet";
        if (chainId == 137) return "Polygon Mainnet";
        if (chainId == 56) return "BSC Mainnet";
        if (chainId == 4663) return "Robinhood Chain";
        revert("Unsupported chain ID");
    }

    function getExampleStrategyConfig() private pure returns (Config memory config) {
        config.accumulated_decrease_expiry_seconds = 1 days;
        config.accumulated_decrease_limit = 1e16; // 1% accumulated loss
        config.action_balance_delta_limit = 5e15; // 0.5% relative action delta
        config.action_balance_rounding_limit = 1e15; // 0.1% relative rounding limit
        config.max_mt_total_tvl = 100 ether; // 100 main tokens, each with 18 decimals
        config.hwm_fee = 1500; // 15% performance fee
        config.hwm_fee_proportion = 5000; // 50% of entry and performance fees goes to the Pilot
        config.entry_fee = 0;
        config.exit_fee = 10; // 0.1% exit fee
        config.regular_hwm_fee_cooldown_seconds = 30 days;
        config.action_lock_seconds = 1 minutes;
        config.protocol_readers = new IProtocolReaderV2[](0);
        config.contract_permissions = new bytes32[](0);
    }

    function getTokenConfig(
        address token,
        address price_feed,
        uint32 heartbeat_seconds,
        bool is_usd_denominated,
        bool is_synthetic,
        uint8 synthetic_decimals
    ) internal view returns (TokenConfig memory) {
        return TokenConfig({
            token: IERC20Extended(token),
            token_decimals: is_synthetic ? synthetic_decimals : IERC20Extended(token).decimals(),
            price_feed: IChainlinkAggregator(price_feed),
            heartbeat_minutes: uint16((heartbeat_seconds + 59) / 60),
            feed_decimals: IChainlinkAggregator(price_feed).decimals(),
            is_usd_denominated: is_usd_denominated,
            is_synthetic: is_synthetic
        });
    }

    function _configureCCTP(Config memory config, uint32 domain) private pure {
        config.cctp_domain = domain;
        config.cctp_token_messenger = ICCTPTokenMessengerV2(0x28b5a0e9C621a5BadaA536219b3a228C8168cf5d);
        config.cctp_message_transmitter = ICCTPMessageTransmitterV2(0x81D40F21F12A8F0E3252Bccb954D722d4c464B64);
    }
}
