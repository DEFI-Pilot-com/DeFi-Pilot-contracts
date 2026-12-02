// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {CoreForkBase} from "./CoreForkBase.sol";

/// @notice Polygon has no DeploymentConfigV2 template of the Protector and no sequencer feed. The Protector's
///         wrapped native token is WPOL (owner decision 56: native POL is accounted through WPOL), ETH-denominated
///         feeds must still be converted through ETH/USD (owner decision 49): since master ea0cb5ef native_wrapper is
///         WPOL and weth is the bridged WETH with the ETH/USD feed, both in the basket (owner decision 190).
contract CorePolygonForkTest is CoreForkBase {
    // block pinned by the brief of 27.10.2026 (Alchemy RPC from .env)
    uint256 internal constant FORK_BLOCK = 96286000;
    // developers.circle.com/cctp/concepts/supported-chains-and-domains
    uint32 internal constant CCTP_DOMAIN = 7;

    // developers.circle.com/stablecoins/usdc-contract-addresses; aave-address-book AaveV3Polygon USDCn_UNDERLYING
    address internal constant USDC = 0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359;
    // aave-address-book AaveV3Polygon WPOL_UNDERLYING; ProtocolAddressesConfig.getPolygonMainnetConfig wrappedNative
    address internal constant WPOL = 0x0d500B1d8E8eF31E21C99d1Db9A6444d3ADf1270;
    // aave-address-book AaveV3Polygon WETH_UNDERLYING
    address internal constant WETH = 0x7ceB23fD6bC0adD59E62ac25578270cFf1b9f619;
    // aave-address-book AaveV3Polygon wstETH_UNDERLYING
    address internal constant WSTETH = 0x03b54A6e9a984069379fae1a4fC4dBAE93B3bCCD;

    // Chainlink reference-data-directory feeds-matic-mainnet.json: usdc-usd, matic-usd (POL), eth-usd, wsteth-eth
    address internal constant USDC_USD = 0xfE4A8cc5b5B2366C1B58Bea3858e81843581b2F7;
    address internal constant POL_USD = 0xAB594600376Ec9fD91F8e885dADF0CE036862dE0;
    address internal constant ETH_USD = 0xF9680D99D6C9589e2a93a78A04A279e509205945;
    address internal constant WSTETH_ETH = 0x10f964234cae09cB6a9854B56FF7D4F38Cda5E6a;

    function setUp() external {
        _forkWithProductionReader("ALCHEMY_POLYGON_URL", FORK_BLOCK);
        ethUsdFeed = ETH_USD;
    }

    function test_Cctp_ChainContractsMatchCircle() external view {
        _assertCircleCctp(CCTP_DOMAIN);
    }

    function test_CoreCycle_EntryAaveInterestHwmAndExit() external {
        _coreCycle(Coin(USDC, USDC_USD, true), Coin(WPOL, POL_USD, true), Coin(WETH, ETH_USD, true), address(0));
    }

    function test_Nav_NativeCountedAsWrappedNative() external {
        _nativeCountedAsWrappedNative(
            Coin(USDC, USDC_USD, true), Coin(WPOL, POL_USD, true), Coin(WETH, ETH_USD, true)
        );
    }

    /// @notice Red on 9e5f2fed and 02963106 (D-VW-6, M11): the Protector bridged an ETH-denominated feed through the
    ///         price of its wrapped native token, POL/USD on Polygon. Fixed in master ea0cb5ef by the separate weth.
    function test_Nav_EthDenominatedFeedConvertsThroughEthUsd() external {
        _ethDenominatedFeedConvertsThroughEthUsd(
            Coin(USDC, USDC_USD, true), Coin(WPOL, POL_USD, true), Coin(WETH, ETH_USD, true), Coin(WSTETH, WSTETH_ETH, false)
        );
    }
}
