// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {CoreForkBase} from "./CoreForkBase.sol";

contract CoreArbitrumForkTest is CoreForkBase {
    // block pinned by the brief of 27.10.2026 (Alchemy RPC from .env)
    uint256 internal constant FORK_BLOCK = 518850000;
    // developers.circle.com/cctp/concepts/supported-chains-and-domains
    uint32 internal constant CCTP_DOMAIN = 3;

    // developers.circle.com/stablecoins/usdc-contract-addresses; aave-address-book AaveV3Arbitrum USDCn_UNDERLYING
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    // aave-address-book AaveV3Arbitrum WETH_UNDERLYING (the DeploymentConfigV2 template WETH)
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    // docs.lido.fi/deployed-contracts (Arbitrum); aave-address-book wstETH_UNDERLYING
    address internal constant WSTETH = 0x5979D7b546E38E414F7E9822514be443A4800529;

    // Chainlink reference-data-directory feeds-ethereum-mainnet-arbitrum-1.json, standard paths usdc-usd, eth-usd,
    // wsteth-eth and l2-sequencer-uptime-status-feed (the first, second and fourth are the template ones)
    address internal constant USDC_USD = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant ETH_USD = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant WSTETH_ETH = 0xb523AE262D20A936BC152e6023996e46FDC2A95D;
    address internal constant SEQUENCER_FEED = 0xFdB631F5EE196F0ed6FAa767959853A9F217697D;

    function setUp() external {
        _forkWithProductionReader("ALCHEMY_ARBITRUM_URL", FORK_BLOCK);
        ethUsdFeed = ETH_USD;
    }

    function test_Cctp_ChainContractsMatchCircle() external view {
        _assertTemplateCctp(CCTP_DOMAIN);
    }

    function test_CoreCycle_EntryAaveInterestHwmAndExit() external {
        _coreCycle(USDC, USDC_USD, WETH, ETH_USD, SEQUENCER_FEED);
    }

    function test_Nav_NativeCountedAsWrappedNative() external {
        _nativeCountedAsWrappedNative(Coin(USDC, USDC_USD, true), Coin(WETH, ETH_USD, true));
    }

    function test_Nav_EthDenominatedFeedConvertsThroughEthUsd() external {
        _ethDenominatedFeedConvertsThroughEthUsd(
            Coin(USDC, USDC_USD, true), Coin(WETH, ETH_USD, true), Coin(WSTETH, WSTETH_ETH, false)
        );
    }

    function test_Sequencer_DownStopsOnlyRegularBatches() external {
        _sequencerDownStopsOnlyRegularBatches(USDC, USDC_USD, WETH, ETH_USD, SEQUENCER_FEED);
    }
}
