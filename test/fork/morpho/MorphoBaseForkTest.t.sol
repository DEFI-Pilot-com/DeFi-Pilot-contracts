// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {TokenConfig} from "../../../src/ProtectorV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {MorphoForkBase} from "./MorphoForkBase.sol";

contract MorphoBaseForkTest is MorphoForkBase {
    uint256 internal constant FORK_BLOCK = 53_173_000;

    // docs.morpho.org/developers/contracts/addresses (Base)
    address internal constant MORPHO = 0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb;
    address internal constant VAULT_V2_FACTORY = 0x4501125508079A99ebBebCE205DeC9593C2b5857;
    // developers.uniswap.org deployments (Base): Universal Router, Permit2
    address internal constant UNIVERSAL_ROUTER = 0x6fF5693b99212Da76ad316178A184AB56D299b43;
    address internal constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    // Chainlink L2 sequencer uptime feed, as in DeploymentConfigV2.getBaseMainnetConfig
    address internal constant SEQUENCER_FEED = 0xBCF85224fc0756B9Fa45aA7892530B47e10b6433;

    // Tokens as returned by Morpho.idToMarketParams and VaultV2.asset of the positions below
    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant CBBTC = 0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf;
    address internal constant USDE = 0x5d3a1Ff2b6BAb83b63cd9AD0787074081a52ef34;
    address internal constant WSTETH = 0xc1CBa3fCea344f92D9239c08C0568f6F2F0ee452;

    // Chainlink Reference Data Directory, feeds-ethereum-mainnet-base-1.json (checked on-chain at FORK_BLOCK)
    address internal constant USDC_USD_FEED = 0x7e860098F58bBFC8648a4311b374B1D669a2bc6B;
    address internal constant ETH_USD_FEED = 0x71041dddad3595F9CEd3DcCFBe3D1F4b0a16Bb70;
    address internal constant CBBTC_USD_FEED = 0x07DA0E54543a844a80ABE69c8A12F22B3aA59f9D;
    address internal constant USDE_USD_FEED = 0x790181e93e9F4Eedb5b864860C12e4d2CffFe73B;
    // WSTETH / ETH, 18 decimals: an ETH-denominated feed, converted through ETH / USD
    address internal constant WSTETH_ETH_FEED = 0x43a5C292A453A3bF3606fa856197f09D7B74251a;

    // Morpho Blue markets of the Base allow-list; oracle type and supply from the Morpho API on 27.10.2026
    // cbBTC/USDC 86%, ChainlinkOracleV2, $1.79B
    bytes32 internal constant CBBTC_USDC = 0x9103c3b4e834476c9a62ea009ba2c884ee42e94e6e314a26f04d312434191836;
    // USDe/USDC 91.5%, custom oracle, $367M
    bytes32 internal constant USDE_USDC = 0x54cf9be57fdfa6457a660991907434ff9d295c465a603a50126ff647d50b7354;
    // wstETH/WETH 94.5%, WETH loan, $6M
    bytes32 internal constant WSTETH_WETH = 0x3a4048c64ba1b375330d376b1ce40e4047d03b47ab4d48af484edec9fec801ba;
    // WETH/USDC 86%, ChainlinkOracleV2, $107M
    bytes32 internal constant WETH_USDC = 0x8793cf302b8ffd655ab97bd1c695dbd967807e8367a65cb2f4edaf1380ba1bda;

    // Morpho Vault V2 of the Base allow-list; liquidity adapter MorphoMarketV1AdapterV2 read on-chain at FORK_BLOCK
    // steakUSDC, $147M
    address internal constant STEAK_USDC = 0xbeef0e0834849aCC03f0089F01f4F1Eeb06873C9;
    // steakETH, WETH asset, $1.8M
    address internal constant STEAK_ETH = 0xbeef00f0A818894a2Cf111644A5098421611100E;

    // Uniswap V3 USDC/WETH 0.05%, pool 0xd0b53D9277642d899DF5C87A3966A349A798F224 (factory getPool at FORK_BLOCK)
    uint24 internal constant USDC_WETH_FEE = 500;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_BASE_URL"), FORK_BLOCK);
        TokenConfig[] memory tokens = new TokenConfig[](5);
        tokens[0] = _token(USDC, USDC_USD_FEED, true);
        tokens[1] = _token(WETH, ETH_USD_FEED, true);
        tokens[2] = _token(CBBTC, CBBTC_USD_FEED, true);
        tokens[3] = _token(USDE, USDE_USD_FEED, true);
        tokens[4] = _token(WSTETH, WSTETH_ETH_FEED, false);
        _deployStand(MORPHO, VAULT_V2_FACTORY, UNIVERSAL_ROUTER, PERMIT2, USDC, WETH, SEQUENCER_FEED, tokens);
    }

    function test_Config_MorphoAddressesMatchOfficialRegistry() external pure {
        ProtocolAddressesConfig.Dev1ReaderConfig memory config = ProtocolAddressesConfig.getBaseMainnetConfig();
        assertEq(config.morphoMarket, MORPHO);
        assertEq(config.morphoVaultV2Factory, VAULT_V2_FACTORY);
    }

    function test_BlueLender_CbBtcUsdc_ChainlinkOracleV2Market() external {
        _lenderLifecycle(CBBTC_USDC, 15_000e6);
    }

    function test_BlueBorrower_CbBtcUsdc_ChainlinkOracleV2Market() external {
        _borrowerLifecycle(CBBTC_USDC, 0.5e8, 15_000e6);
    }

    function test_BlueBorrower_UsdeUsdc_CustomOracleMarket() external {
        _borrowerLifecycle(USDE_USDC, 10_000e18, 6_000e6);
    }

    function test_BlueBothSides_WstEthWeth_EthDenominatedCollateralFeed() external {
        _bothSidesLifecycle(WSTETH_WETH, 2e18, 3e18, 2.5e18);
    }

    function test_VaultV2_SteakUsdc_LiquidityAdapterVault() external {
        _vaultLifecycle(STEAK_USDC, 10_000e6, 5_000e6, 4_000e6);
    }

    function test_VaultV2_SteakEth_WethVaultWithLiquidityAdapter() external {
        _vaultLifecycle(STEAK_ETH, 4e18, 1e18, 2e18);
    }

    function test_FlashLoan_WethUsdc_LeverageOpenAndClose() external {
        _flashLeverageCycle(WETH_USDC, 1e18, USDC_WETH_FEE);
    }
}
