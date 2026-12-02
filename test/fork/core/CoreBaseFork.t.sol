// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {CoreForkBase} from "./CoreForkBase.sol";

contract CoreBaseForkTest is CoreForkBase {
    // block pinned by the brief of 27.10.2026 (Alchemy RPC from .env)
    uint256 internal constant FORK_BLOCK = 53173000;
    // developers.circle.com/cctp/concepts/supported-chains-and-domains
    uint32 internal constant CCTP_DOMAIN = 6;

    // developers.circle.com/stablecoins/usdc-contract-addresses; aave-address-book AaveV3Base USDC_UNDERLYING
    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    // aave-address-book AaveV3Base WETH_UNDERLYING (the DeploymentConfigV2 template WETH, the WETH9 predeploy)
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    // docs.lido.fi/deployed-contracts (Base); aave-address-book wstETH_UNDERLYING
    address internal constant WSTETH = 0xc1CBa3fCea344f92D9239c08C0568f6F2F0ee452;

    // Chainlink reference-data-directory feeds-ethereum-mainnet-base-1.json: usdc-usd, wsteth-eth,
    // l2-sequencer-uptime-status-feed; ETH/USD is the secondaryProxyAddress of eth-usd-shared-svr-2. USDC/USD,
    // ETH/USD and the sequencer feed are the template ones.
    address internal constant USDC_USD = 0x7e860098F58bBFC8648a4311b374B1D669a2bc6B;
    address internal constant ETH_USD = 0x71041dddad3595F9CEd3DcCFBe3D1F4b0a16Bb70;
    address internal constant WSTETH_ETH = 0x43a5C292A453A3bF3606fa856197f09D7B74251a;
    address internal constant SEQUENCER_FEED = 0xBCF85224fc0756B9Fa45aA7892530B47e10b6433;

    function setUp() external {
        _forkWithProductionReader("ALCHEMY_BASE_URL", FORK_BLOCK);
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
