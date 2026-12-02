// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {TokenConfig} from "../../../src/ProtectorV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {AuxRateReader} from "../../../src/protocolReaders/AuxRateReader.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {MorphoForkBase} from "./MorphoForkBase.sol";

contract MorphoArbitrumForkTest is MorphoForkBase {
    uint256 internal constant FORK_BLOCK = 518_850_000;

    // docs.morpho.org/developers/contracts/addresses (Arbitrum)
    address internal constant MORPHO = 0x6c247b1F6182318877311737BaC0844bAa518F5e;
    address internal constant VAULT_V2_FACTORY = 0x6b46fa3cc9EBF8aB230aBAc664E37F2966Bf7971;
    // developers.uniswap.org deployments (Arbitrum): Universal Router, Permit2
    address internal constant UNIVERSAL_ROUTER = 0xA51afAFe0263b40EdaEf0Df8781eA9aa03E381a3;
    address internal constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    // Chainlink L2 sequencer uptime feed, as in DeploymentConfigV2.getArbitrumMainnetConfig
    address internal constant SEQUENCER_FEED = 0xFdB631F5EE196F0ed6FAa767959853A9F217697D;

    // Tokens as returned by Morpho.idToMarketParams and VaultV2.asset of the positions below
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant WBTC = 0x2f2a2543B76A4166549F7aaB2e75Bef0aefC5B0f;
    address internal constant USDT0 = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;
    address internal constant WEETH = 0x35751007a407ca6FEFfE80b3cB397736D2cf4dbe;
    address internal constant SUSDS = 0xdDb46999F8891663a8F2828d25298f70416d7610;

    // Chainlink Reference Data Directory, feeds-ethereum-mainnet-arbitrum-1.json (checked on-chain at FORK_BLOCK)
    address internal constant USDC_USD_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant ETH_USD_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant WBTC_USD_FEED = 0xd0C7101eACbB49F3deCcCc166d238410D6D46d57;
    address internal constant USDT_USD_FEED = 0x3f3f5dF88dC9F13eac63DF89EC16ef6e7E25DdE7; // USDT0 priced as USDT
    // weETH / ETH, 18 decimals: an ETH-denominated feed, converted through ETH / USD
    address internal constant WEETH_ETH_FEED = 0xE141425bc1594b8039De6390db1cDaf4397EA22b;
    // sUSDS has no USD or ETH feed on Arbitrum: priced in the aux registry as sUSDS / USDS (18 decimals) x USDS / USD
    address internal constant SUSDS_USDS_FEED = 0x2483326d19f780Fb082f333Fe124e4C075B207ba;
    address internal constant USDS_USD_FEED = 0x37833E5b3fbbEd4D613a3e0C354eF91A42B81eeB;

    // Morpho Blue markets of the Arbitrum allow-list; oracle type and supply from the Morpho API on 27.10.2026
    // WBTC/USDC 86%, ChainlinkOracleV2, $2M
    bytes32 internal constant WBTC_USDC = 0xe6392ff19d10454b099d692b58c361ef93e31af34ed1ef78232e07c78fe99169;
    // weETH/USDT0 86%, custom oracle, $20k (liquidity 1.6k USDT0 at FORK_BLOCK)
    bytes32 internal constant WEETH_USDT0 = 0xe0432ceb599fbe41defbd62fe8e914824af9d891a0a92c39de7063176c8e480b;
    // sUSDS/USDC 94.5%, ChainlinkOracleV2, ERC4626 share as collateral, $360k (liquidity 40k USDC)
    bytes32 internal constant SUSDS_USDC = 0x77fe2f7c2dd6f4da6bc5f445b06052ff8df55cb70cfce9afc16ec3c69a5fd3a3;
    // WETH/USDC 86%, ChainlinkOracleV2, $140k (liquidity 14k USDC at FORK_BLOCK)
    bytes32 internal constant WETH_USDC = 0xca83d02be579485cc10945c9597a6141e772f1cf0e0aa28d09a327b6cbd8642c;

    // Morpho Vault V2 of the Arbitrum allow-list, adapters read on-chain at FORK_BLOCK
    // gtusdcp, liquidity adapter MorphoMarketV1AdapterV2, $181k
    address internal constant GT_USDC_PRIME = 0x610D151aE40662AE148cdBaaE1Ea5904b6AFAE78;
    // KPK_USDC_Yield, no liquidity adapter (idle only), 2 990 USDC
    address internal constant KPK_USDC_YIELD = 0x5837e4189819637853a357aF36650902347F5e73;

    // Uniswap V3 USDC/WETH 0.05%, pool 0xC6962004f452bE9203591991D15f6b388e09E8D0 (factory getPool at FORK_BLOCK)
    uint24 internal constant USDC_WETH_FEE = 500;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"), FORK_BLOCK);
        TokenConfig[] memory tokens = new TokenConfig[](5);
        tokens[0] = _token(USDC, USDC_USD_FEED, true);
        tokens[1] = _token(WETH, ETH_USD_FEED, true);
        tokens[2] = _token(WBTC, WBTC_USD_FEED, true);
        tokens[3] = _token(USDT0, USDT_USD_FEED, true);
        tokens[4] = _token(WEETH, WEETH_ETH_FEED, false);
        withAuxReader = true;
        _deployStand(MORPHO, VAULT_V2_FACTORY, UNIVERSAL_ROUTER, PERMIT2, USDC, WETH, SEQUENCER_FEED, tokens);
    }

    function test_Config_MorphoAddressesMatchOfficialRegistry() external pure {
        ProtocolAddressesConfig.Dev1ReaderConfig memory config = ProtocolAddressesConfig.getArbitrumMainnetConfig();
        assertEq(config.morphoMarket, MORPHO);
        assertEq(config.morphoVaultV2Factory, VAULT_V2_FACTORY);
    }

    function test_BlueLender_WbtcUsdc_ChainlinkOracleV2Market() external {
        _lenderLifecycle(WBTC_USDC, 10_000e6);
    }

    function test_BlueBorrower_WbtcUsdc_ChainlinkOracleV2Market() external {
        _borrowerLifecycle(WBTC_USDC, 0.2e8, 6_000e6);
    }

    function test_BlueBorrower_WeEthUsdt0_CustomOracleEthDenominatedCollateral() external {
        _borrowerLifecycle(WEETH_USDT0, 0.5e18, 600e6);
    }

    function test_BlueBorrower_SUsdsUsdc_Erc4626CollateralPricedByAuxFeedChain() external {
        AuxRateReader.AuxFeed[] memory feeds = new AuxRateReader.AuxFeed[](2);
        feeds[0] = AuxRateReader.AuxFeed(IChainlinkAggregator(SUSDS_USDS_FEED), HEARTBEAT_MINUTES);
        feeds[1] = AuxRateReader.AuxFeed(IChainlinkAggregator(USDS_USD_FEED), HEARTBEAT_MINUTES);
        _listAux(SUSDS, true, feeds);
        _borrowerLifecycle(SUSDS_USDC, 1_000e18, 600e6);
    }

    function test_VaultV2_GtUsdcPrime_LiquidityAdapterVault() external {
        _vaultLifecycle(GT_USDC_PRIME, 10_000e6, 5_000e6, 4_000e6);
    }

    function test_VaultV2_KpkUsdcYield_IdleOnlyVault() external {
        _vaultLifecycle(KPK_USDC_YIELD, 1_000e6, 500e6, 400e6);
    }

    function test_FlashLoan_WethUsdc_LeverageOpenAndClose() external {
        _flashLeverageCycle(WETH_USDC, 0.3e18, USDC_WETH_FEE);
    }
}
