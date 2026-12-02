// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {TokenConfig} from "../../../src/ProtectorV2.sol";
import {IVaultV2Factory} from "../../../src/interfaces/morpho/IVaultV2Factory.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {MorphoForkBase} from "./MorphoForkBase.sol";

contract MorphoPolygonForkTest is MorphoForkBase {
    uint256 internal constant FORK_BLOCK = 96_286_000;

    // docs.morpho.org/developers/contracts/addresses (Polygon PoS)
    address internal constant MORPHO = 0x1bF0c2541F820E775182832f06c0B7Fc27A25f67;
    address internal constant VAULT_V2_FACTORY = 0xC11a53eE9B1eCc7a068D8e40F8F17926584F97Cf;
    // Universal Router as in ProtocolAddressesConfig.getPolygonMainnetConfig, Permit2 (developers.uniswap.org)
    address internal constant UNIVERSAL_ROUTER = 0x1095692A6237d83C6a72F3F5eFEdb9A670C49223;
    address internal constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;

    // Tokens as returned by Morpho.idToMarketParams of the market below; WETH is the bridged ETH
    address internal constant USDC = 0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359;
    // Native POL is accounted through WPOL, WETH stays the ETH / USD bridge (decision 190); MATIC / USD from
    // Chainlink feeds-matic-mainnet.json, as in LendPolygonFork.
    address internal constant WPOL = 0x0d500B1d8E8eF31E21C99d1Db9A6444d3ADf1270;
    address internal constant MATIC_USD_FEED = 0xAB594600376Ec9fD91F8e885dADF0CE036862dE0;
    address internal constant WETH = 0x7ceB23fD6bC0adD59E62ac25578270cFf1b9f619;
    address internal constant WBTC = 0x1BFD67037B42Cf73acF2047067bd4F2C47D9BfD6;

    // Chainlink Reference Data Directory, feeds-matic-mainnet.json (checked on-chain at FORK_BLOCK)
    address internal constant USDC_USD_FEED = 0xfE4A8cc5b5B2366C1B58Bea3858e81843581b2F7;
    address internal constant ETH_USD_FEED = 0xF9680D99D6C9589e2a93a78A04A279e509205945;
    address internal constant WBTC_USD_FEED = 0xDE31F8bFBD8c84b5360CFACCa3539B938dd78ae6;

    // The single market of the Polygon allow-list: WBTC/USDC 86%, ChainlinkOracleV2, $840k (liquidity 176k USDC)
    bytes32 internal constant WBTC_USDC = 0x1cfe584af3db05c7f39d60e458a87a8b2f6b5d8c6125631984ec489f1d13553b;

    // FeatherFrxUSD, a live Vault V2 ($200k, Morpho API), while the Polygon vault allow-list is empty
    address internal constant FEATHER_FRXUSD_V2 = 0x922c843349e3Bd9e4C3572171DfCa5e08836151F;

    // Uniswap V3 WBTC/USDC 0.05%, pool 0x32FAE204835e08b9374493d6B4628FD1F87DD045 (factory getPool at FORK_BLOCK)
    uint24 internal constant WBTC_USDC_FEE = 500;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_POLYGON_URL"), FORK_BLOCK);
        TokenConfig[] memory tokens = new TokenConfig[](4);
        tokens[0] = _token(USDC, USDC_USD_FEED, true);
        tokens[1] = _token(WETH, ETH_USD_FEED, true);
        tokens[2] = _token(WBTC, WBTC_USD_FEED, true);
        tokens[3] = _token(WPOL, MATIC_USD_FEED, true);
        nativeWrapper = WPOL;
        _deployStand(MORPHO, VAULT_V2_FACTORY, UNIVERSAL_ROUTER, PERMIT2, USDC, WETH, address(0), tokens);
    }

    function test_Config_MorphoAddressesMatchOfficialRegistry() external pure {
        ProtocolAddressesConfig.Dev1ReaderConfig memory config = ProtocolAddressesConfig.getPolygonMainnetConfig();
        assertEq(config.morphoMarket, MORPHO);
        assertEq(config.morphoVaultV2Factory, VAULT_V2_FACTORY);
    }

    function test_BlueLender_WbtcUsdc_ChainlinkOracleV2Market() external {
        _lenderLifecycle(WBTC_USDC, 10_000e6);
    }

    function test_BlueBorrower_WbtcUsdc_ChainlinkOracleV2Market() external {
        _borrowerLifecycle(WBTC_USDC, 0.1e8, 3_000e6);
    }

    function test_FlashLoan_WbtcUsdc_LeverageOpenAndClose() external {
        _flashLeverageCycle(WBTC_USDC, 0.005e8, WBTC_USDC_FEE);
    }

    function test_Boundary_VaultV2OnPolygonIsRejected() external {
        assertTrue(IVaultV2Factory(VAULT_V2_FACTORY).isVaultV2(FEATHER_FRXUSD_V2));
        _runReverts(_activateContract(VAULT_INDEX, abi.encode(FEATHER_FRXUSD_V2)), bytes("E_43"));
    }
}
