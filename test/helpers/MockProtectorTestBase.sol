// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, ProtectorExtension, Config, TokenConfig} from "../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ProtectorTestBase} from "./ProtectorTestBase.sol";
import {MockToken} from "./MockToken.sol";
import {MockPriceFeed} from "./MockPriceFeed.sol";

enum MainTokenKind {
    USDC,
    USDT,
    WBTC,
    WETH
}

struct ProtectorParams {
    MainTokenKind main_token_kind;
    uint256 entry_fee;
    uint256 exit_fee;
    uint256 hwm_fee;
    uint256 hwm_fee_proportion;
    uint40 regular_hwm_fee_cooldown_seconds;
    uint256 max_mt_total_tvl;
}

abstract contract MockProtectorTestBase is ProtectorTestBase {
    uint256 internal PILOT_PRIVATE_KEY = uint256(keccak256(abi.encodePacked("pilot")));
    uint256 internal PLATFORM_PRIVATE_KEY = uint256(keccak256(abi.encodePacked("platform")));

    MockToken internal mainToken;
    MockToken internal weth;
    MockToken internal usdc;
    MockPriceFeed internal mainTokenFeed;
    MockPriceFeed internal wethFeed;
    MockPriceFeed internal usdcFeed;

    function _deployTokens(ProtectorParams memory params) internal {
        weth = new MockToken("Wrapped Ether", "WETH", 18, false);
        wethFeed = new MockPriceFeed(3000e8, 8);
        usdc = new MockToken("USD Coin", "USDC", 6, false);
        usdcFeed = new MockPriceFeed(1e8, 8);
        if (params.main_token_kind == MainTokenKind.USDC) {
            mainToken = usdc;
            mainTokenFeed = usdcFeed;
        } else if (params.main_token_kind == MainTokenKind.WETH) {
            mainToken = weth;
            mainTokenFeed = wethFeed;
        } else if (params.main_token_kind == MainTokenKind.USDT) {
            mainToken = new MockToken("Tether USD", "USDT", 6, true);
            mainTokenFeed = new MockPriceFeed(1e8, 8);
        } else {
            mainToken = new MockToken("Wrapped BTC", "WBTC", 8, false);
            mainTokenFeed = new MockPriceFeed(60000e8, 8);
        }
    }

    function _deployProtector(ProtectorParams memory params) internal {
        _deployProtector(params, new IProtocolReaderV2[](0), new bytes32[](0));
    }

    function _deployProtector(ProtectorParams memory params, IProtocolReaderV2[] memory readers, bytes32[] memory permissions)
        internal
    {
        protector = new ProtectorV2(_buildConfig(params, readers, permissions));

        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");
    }

    function _buildConfig(ProtectorParams memory params, IProtocolReaderV2[] memory readers, bytes32[] memory permissions)
        internal
        view
        returns (Config memory config)
    {
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = mainToken;
        config.whitelist_enabled = false;
        config.accumulated_decrease_expiry_seconds = 1 days;
        config.accumulated_decrease_limit = 0.05e18;
        config.action_balance_delta_limit = 0.01e18;
        config.action_balance_rounding_limit = 0.001e18;
        config.max_mt_total_tvl = params.max_mt_total_tvl;
        config.hwm_fee = params.hwm_fee;
        config.hwm_fee_proportion = params.hwm_fee_proportion;
        config.exit_fee = params.exit_fee;
        config.entry_fee = params.entry_fee;
        config.regular_hwm_fee_cooldown_seconds = params.regular_hwm_fee_cooldown_seconds;
        config.action_lock_seconds = 1;
        config.tokens = _buildSortedTokenConfigs();
        config.protocol_readers = readers;
        config.contract_permissions = permissions;
        config.native_wrapper = weth;
        config.weth = config.native_wrapper;
        config.usdc = usdc;
    }

    function _buildSortedTokenConfigs() internal view returns (TokenConfig[] memory tokenConfigs) {
        bool mainTokenIsListed = address(mainToken) == address(usdc) || address(mainToken) == address(weth);
        uint256 tokenCount = mainTokenIsListed ? 2 : 3;
        tokenConfigs = new TokenConfig[](tokenCount);
        tokenConfigs[0] = _buildTokenConfig(weth, wethFeed);
        tokenConfigs[1] = _buildTokenConfig(usdc, usdcFeed);
        if (!mainTokenIsListed) tokenConfigs[2] = _buildTokenConfig(mainToken, mainTokenFeed);
        for (uint256 i = 1; i < tokenCount; i++) {
            for (uint256 j = i; j > 0 && address(tokenConfigs[j].token) < address(tokenConfigs[j - 1].token); j--) {
                TokenConfig memory swappedConfig = tokenConfigs[j];
                tokenConfigs[j] = tokenConfigs[j - 1];
                tokenConfigs[j - 1] = swappedConfig;
            }
        }
    }

    function _buildTokenConfig(MockToken token, MockPriceFeed feed) internal view returns (TokenConfig memory tokenConfig) {
        tokenConfig.token = IERC20Extended(address(token));
        tokenConfig.token_decimals = token.decimals();
        tokenConfig.price_feed = IChainlinkAggregator(address(feed));
        tokenConfig.heartbeat_minutes = type(uint16).max;
        tokenConfig.feed_decimals = 8;
        tokenConfig.is_usd_denominated = true;
        tokenConfig.is_synthetic = false;
    }
}
