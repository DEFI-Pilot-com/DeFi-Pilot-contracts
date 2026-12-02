// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {CoreForkBase} from "./CoreForkBase.sol";

/// @notice Ethereum has no DeploymentConfigV2 template of the Protector and no sequencer feed: the stand builds the
///         Protector from the template limits and the chain's own tokens.
contract CoreEthereumForkTest is CoreForkBase {
    // block pinned by the brief of 27.10.2026 (Alchemy RPC from .env)
    uint256 internal constant FORK_BLOCK = 26286000;
    // developers.circle.com/cctp/concepts/supported-chains-and-domains
    uint32 internal constant CCTP_DOMAIN = 0;

    // developers.circle.com/stablecoins/usdc-contract-addresses; aave-address-book AaveV3Ethereum USDC_UNDERLYING
    address internal constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    // aave-address-book AaveV3Ethereum WETH_UNDERLYING (WETH9)
    address internal constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    // aave-address-book AaveV3Ethereum rETH_UNDERLYING
    address internal constant RETH = 0xae78736Cd615f374D3085123A210448E74Fc6393;

    // Chainlink reference-data-directory feeds-mainnet.json: usdc-usd, eth-usd, reth-eth
    address internal constant USDC_USD = 0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6;
    address internal constant ETH_USD = 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419;
    address internal constant RETH_ETH = 0x536218f9E9Eb48863970252233c8F271f554C2d0;

    function setUp() external {
        _forkWithProductionReader("ALCHEMY_ETHEREUM_URL", FORK_BLOCK);
        ethUsdFeed = ETH_USD;
    }

    function test_Cctp_ChainContractsMatchCircle() external view {
        _assertCircleCctp(CCTP_DOMAIN);
    }

    function test_CoreCycle_EntryAaveInterestHwmAndExit() external {
        _coreCycle(USDC, USDC_USD, WETH, ETH_USD, address(0));
    }

    function test_Nav_NativeCountedAsWrappedNative() external {
        _nativeCountedAsWrappedNative(Coin(USDC, USDC_USD, true), Coin(WETH, ETH_USD, true));
    }

    function test_Nav_EthDenominatedFeedConvertsThroughEthUsd() external {
        _ethDenominatedFeedConvertsThroughEthUsd(
            Coin(USDC, USDC_USD, true), Coin(WETH, ETH_USD, true), Coin(RETH, RETH_ETH, false)
        );
    }
}
