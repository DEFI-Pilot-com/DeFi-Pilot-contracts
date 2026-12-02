// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {CoreForkBase} from "./CoreForkBase.sol";

contract CoreOptimismForkTest is CoreForkBase {
    // block pinned by the brief of 27.10.2026 (Alchemy RPC from .env)
    uint256 internal constant FORK_BLOCK = 158768000;
    // developers.circle.com/cctp/concepts/supported-chains-and-domains
    uint32 internal constant CCTP_DOMAIN = 2;

    // developers.circle.com/stablecoins/usdc-contract-addresses; aave-address-book AaveV3Optimism USDCn_UNDERLYING
    address internal constant USDC = 0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85;
    // aave-address-book AaveV3Optimism WETH_UNDERLYING (the DeploymentConfigV2 template WETH)
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    // docs.lido.fi/deployed-contracts (Optimism); aave-address-book wstETH_UNDERLYING
    address internal constant WSTETH = 0x1F32b1c2345538c0c6f582fCB022739c4A194Ebb;

    // Chainlink reference-data-directory feeds-ethereum-mainnet-optimism-1.json: usdc-usd, eth-usd, wsteth-eth,
    // l2-sequencer-uptime-status-feed (all but wstETH/ETH are the template ones)
    address internal constant USDC_USD = 0x16a9FA2FDa030272Ce99B29CF780dFA30361E0f3;
    address internal constant ETH_USD = 0x13e3Ee699D1909E989722E753853AE30b17e08c5;
    address internal constant WSTETH_ETH = 0x524299Ab0987a7c4B3c8022a35669DdcdC715a10;
    address internal constant SEQUENCER_FEED = 0x371EAD81c9102C9BF4874A9075FFFf170F2Ee389;

    function setUp() external {
        _forkWithProductionReader("ALCHEMY_OP_URL", FORK_BLOCK);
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
