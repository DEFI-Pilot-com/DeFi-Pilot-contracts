// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {TokenConfig} from "../../../src/ProtectorV2.sol";
import {IVaultV2Factory} from "../../../src/interfaces/morpho/IVaultV2Factory.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {MorphoForkBase} from "./MorphoForkBase.sol";

contract MorphoOptimismForkTest is MorphoForkBase {
    uint256 internal constant FORK_BLOCK = 158_768_000;

    // docs.morpho.org/developers/contracts/addresses (OP Mainnet)
    address internal constant MORPHO = 0xce95AfbB8EA029495c66020883F87aaE8864AF92;
    address internal constant VAULT_V2_FACTORY = 0x6128b680b277Bf4Df80DFE9D8c55A498660870ef;
    // developers.uniswap.org deployments (Optimism): Universal Router, Permit2
    address internal constant UNIVERSAL_ROUTER = 0x851116D9223fabED8E56C0E6b8Ad0c31d98B3507;
    address internal constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    // Chainlink L2 sequencer uptime feed, as in DeploymentConfigV2.getOptimismMainnetConfig
    address internal constant SEQUENCER_FEED = 0x371EAD81c9102C9BF4874A9075FFFf170F2Ee389;

    // Tokens as returned by Morpho.idToMarketParams of the markets below
    address internal constant USDC = 0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85;
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant WSTETH = 0x1F32b1c2345538c0c6f582fCB022739c4A194Ebb;
    address internal constant WBTC = 0x68f180fcCe6836688e9084f035309E29Bf0A2095;

    // Chainlink Reference Data Directory, feeds-ethereum-mainnet-optimism-1.json (checked on-chain at FORK_BLOCK)
    address internal constant USDC_USD_FEED = 0x16a9FA2FDa030272Ce99B29CF780dFA30361E0f3;
    address internal constant ETH_USD_FEED = 0x13e3Ee699D1909E989722E753853AE30b17e08c5;
    address internal constant WSTETH_USD_FEED = 0x698B585CbC4407e2D54aa898B2600B53C68958f7;
    address internal constant WBTC_USD_FEED = 0x718A5788b89454aAE3A028AE9c111A29Be6c2a6F;

    // Morpho Blue markets of the Optimism allow-list; oracle type and supply from the Morpho API on 27.10.2026
    // WBTC/USDC 86%, ChainlinkOracleV2, $470k (liquidity 35k USDC at FORK_BLOCK)
    bytes32 internal constant WBTC_USDC = 0x8e77af0efaf4a3d59f37126c77f6f0ee7b56bcb1363c0986b8f6087b93ba833e;
    // wstETH/WETH 94.5%, WETH loan, $3.2M (liquidity 303 WETH at FORK_BLOCK)
    bytes32 internal constant WSTETH_WETH = 0xba3c3f6e38c5767a2c288fe5d8bb2bd493a8de3b573e7f0d3c17eddd6b6ac861;

    // Re7WETH, a live Vault V2 ($3.2M, Morpho API), while the Optimism vault allow-list is empty
    address internal constant RE7_WETH_V2 = 0x3d63934715b6D4c4DFbBC1a00Fe2A2145079DD76;

    // Uniswap V3 WETH/wstETH 0.01%, pool 0x04F6C85A1B00F6D9B75f91FD23835974Cc07E65c (factory getPool at FORK_BLOCK)
    uint24 internal constant WETH_WSTETH_FEE = 100;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_OP_URL"), FORK_BLOCK);
        TokenConfig[] memory tokens = new TokenConfig[](4);
        tokens[0] = _token(USDC, USDC_USD_FEED, true);
        tokens[1] = _token(WETH, ETH_USD_FEED, true);
        tokens[2] = _token(WSTETH, WSTETH_USD_FEED, true);
        tokens[3] = _token(WBTC, WBTC_USD_FEED, true);
        _deployStand(MORPHO, VAULT_V2_FACTORY, UNIVERSAL_ROUTER, PERMIT2, USDC, WETH, SEQUENCER_FEED, tokens);
    }

    function test_Config_MorphoAddressesMatchOfficialRegistry() external pure {
        ProtocolAddressesConfig.Dev1ReaderConfig memory config = ProtocolAddressesConfig.getOptimismMainnetConfig();
        assertEq(config.morphoMarket, MORPHO);
        assertEq(config.morphoVaultV2Factory, VAULT_V2_FACTORY);
    }

    function test_BlueLender_WbtcUsdc_ChainlinkOracleV2Market() external {
        _lenderLifecycle(WBTC_USDC, 10_000e6);
    }

    function test_BlueBorrower_WbtcUsdc_ChainlinkOracleV2Market() external {
        _borrowerLifecycle(WBTC_USDC, 0.1e8, 3_000e6);
    }

    function test_BlueBothSides_WstEthWeth_WethLoanMarket() external {
        _bothSidesLifecycle(WSTETH_WETH, 1e18, 1.5e18, 1.2e18);
    }

    function test_FlashLoan_WstEthWeth_LeverageOpenAndClose() external {
        _flashLeverageCycle(WSTETH_WETH, 0.2e18, WETH_WSTETH_FEE);
    }

    function test_Boundary_VaultV2OnOptimismIsRejected() external {
        assertTrue(IVaultV2Factory(VAULT_V2_FACTORY).isVaultV2(RE7_WETH_V2));
        _runReverts(_activateContract(VAULT_INDEX, abi.encode(RE7_WETH_V2)), bytes("E_43"));
    }
}
