// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {MarketParams} from "../../../src/interfaces/morpho/IMorphoMarket.sol";
import {IMorphoVault} from "../../../src/interfaces/morpho/IMorphoVault.sol";
import {IVaultV2Extra, MorphoForkBase} from "./MorphoForkBase.sol";

/// @notice Interest over 30 days on every slot type of a chain: a lender market, a borrower market and Vault V2
///         deposits. Vault V2 accrues once per transaction, so a chain contract enters the positions in setUp and the
///         test runs as a later transaction. After 30 days the NAV must equal the independent estimate, and closing
///         everything must pay that NAV out.
abstract contract MorphoAccrualForkBase is MorphoForkBase {
    // second slot of the Morpho Blue market range of ProdReader1 (MORPHO_MARKET_RANGE_START + 1)
    uint8 internal constant MARKET_INDEX_2 = 30;

    bytes32 internal lenderMarket;
    bytes32 internal borrowerMarket;
    address[] internal vaults;

    function test_Accrual_ThirtyDaysOnEverySlotTypeThenExitPaysTheNav() external {
        MarketParams memory lender = _params(lenderMarket);
        MarketParams memory borrower = _params(borrowerMarket);
        IMorphoVault vault = IMorphoVault(vaults[0]);
        _assertNav(_portfolioNav(lender, borrower), "fresh transaction");
        uint256 supplied = _supplyExit(lender);
        uint256 owed = _debtExit(borrower);
        uint256 vaultAssets = IVaultV2Extra(address(vault)).previewRedeem(vault.balanceOf(address(protector)));

        vm.warp(block.timestamp + 30 days);
        assertGt(_supplyExit(lender), supplied, "supply interest");
        assertGt(_debtExit(borrower), owed, "debt interest");
        uint256 vaultAssetsAccrued = IVaultV2Extra(address(vault)).previewRedeem(vault.balanceOf(address(protector)));
        assertGt(vaultAssetsAccrued, vaultAssets, "vault interest");
        _coverDebt(borrower);
        int256 navAccrued = _portfolioNav(lender, borrower);
        _assertNav(navAccrued, "accrued");

        (uint256 supplyShares,,) = _position(lender);
        (, uint256 borrowShares, uint256 collateral) = _position(borrower);
        ProtocolAction[] memory exit = new ProtocolAction[](5 + 2 * vaults.length);
        exit[0] = _withdraw(MARKET_INDEX, lender, 0, supplyShares);
        exit[1] = _repay(MARKET_INDEX_2, borrower, 0, borrowShares, type(uint256).max);
        exit[2] = _withdrawCollateral(MARKET_INDEX_2, borrower, collateral);
        exit[3] = _activateContract(MARKET_INDEX, "");
        exit[4] = _activateContract(MARKET_INDEX_2, "");
        for (uint256 i; i < vaults.length; i++) {
            uint8 index = VAULT_INDEX + uint8(i);
            exit[5 + 2 * i] = _redeem(index, IMorphoVault(vaults[i]).balanceOf(address(protector)));
            exit[6 + 2 * i] = _activateContract(index, "");
        }
        _run(exit);
        assertEq(_flags(), 0, "every slot freed");
        _assertNav(navAccrued, "exit pays the NAV");
    }

    /// @dev One batch: the lender market in slot MARKET_INDEX, the borrower market in MARKET_INDEX_2 and one deposit
    ///      per vault from VAULT_INDEX on.
    function _enterPortfolio(
        uint256 supplyAmount,
        uint256 collateralAmount,
        uint256 borrowAmount,
        uint256[] memory deposits
    ) internal {
        MarketParams memory lender = _params(lenderMarket);
        MarketParams memory borrower = _params(borrowerMarket);
        _give(lender.loanToken, supplyAmount);
        _give(borrower.collateralToken, collateralAmount);
        ProtocolAction[] memory enter = new ProtocolAction[](5 + 2 * vaults.length);
        enter[0] = _activateContract(MARKET_INDEX, abi.encode(lenderMarket));
        enter[1] = _supply(MARKET_INDEX, lender, supplyAmount);
        enter[2] = _activateContract(MARKET_INDEX_2, abi.encode(borrowerMarket));
        enter[3] = _supplyCollateral(MARKET_INDEX_2, borrower, collateralAmount);
        enter[4] = _borrow(MARKET_INDEX_2, borrower, borrowAmount);
        for (uint256 i; i < vaults.length; i++) {
            uint8 index = VAULT_INDEX + uint8(i);
            _give(IMorphoVault(vaults[i]).asset(), deposits[i]);
            enter[5 + 2 * i] = _activateContract(index, abi.encode(vaults[i]));
            enter[6 + 2 * i] = _deposit(index, vaults[i], deposits[i]);
        }
        _run(enter);
    }

    /// @dev Exit estimate of the whole portfolio: withdrawing all supply shares and repaying all borrow shares, both
    ///      simulated on Morpho, the collateral as held, every vault position by its own previewRedeem.
    function _portfolioNav(MarketParams memory lender, MarketParams memory borrower) internal returns (int256) {
        (,, uint256 collateral) = _position(borrower);
        address[] memory tokens = new address[](3 + vaults.length);
        int256[] memory amounts = new int256[](3 + vaults.length);
        (tokens[0], amounts[0]) = (lender.loanToken, int256(_supplyExit(lender)));
        (tokens[1], amounts[1]) = (borrower.loanToken, -int256(_debtExit(borrower)));
        (tokens[2], amounts[2]) = (borrower.collateralToken, int256(collateral));
        for (uint256 i; i < vaults.length; i++) {
            tokens[3 + i] = IMorphoVault(vaults[i]).asset();
            amounts[3 + i] =
                int256(IVaultV2Extra(vaults[i]).previewRedeem(IMorphoVault(vaults[i]).balanceOf(address(protector))));
        }
        return _nav(tokens, amounts);
    }
}

contract MorphoEthereumAccrualForkTest is MorphoAccrualForkBase {
    // block pinned by the brief of 27.10.2026 (Alchemy RPC from .env)
    uint256 internal constant FORK_BLOCK = 26_286_000;

    // docs.morpho.org/developers/contracts/addresses (Ethereum)
    address internal constant MORPHO = 0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb;
    address internal constant VAULT_V2_FACTORY = 0xA1D94F746dEfa1928926b84fB2596c06926C0405;

    // Tokens as returned by Morpho.idToMarketParams and VaultV2.asset of the positions below
    address internal constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address internal constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address internal constant CBBTC = 0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf;
    address internal constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;
    address internal constant PYUSD = 0x6c3ea9036406852006290770BEdFcAbA0e23A0e8;
    address internal constant USDS = 0xdC035D45d973E3EC169d2276DDab16f1e407384F;

    // Chainlink Reference Data Directory, feeds-mainnet.json (description checked on-chain at FORK_BLOCK)
    address internal constant USDC_USD_FEED = 0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6;
    address internal constant ETH_USD_FEED = 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419;
    address internal constant CBBTC_USD_FEED = 0x2665701293fCbEB223D11A08D826563EDcCE423A;
    address internal constant BTC_USD_FEED = 0xF4030086522a5bEEa4988F8cA5B36dbC97BeE88c; // WBTC priced as BTC
    address internal constant PYUSD_USD_FEED = 0x8f1dF6D7F2db73eECE86a18b4381F4707b918FB1;
    address internal constant USDS_USD_FEED = 0xfF30586cD0F29eD462364C7e81375FC0C71219b1;

    // Morpho Blue markets of the Ethereum allow-list; oracle type and supply from the Morpho API on 27.10.2026
    // cbBTC/USDC 86%, ChainlinkOracleV2, $343M
    bytes32 internal constant CBBTC_USDC = 0x64d65c9a2d91c36d56fbc42d69e979335320169b3df63bf92789e2c8883fcc64;
    // WBTC/USDC 86%, ChainlinkOracle v1, $128M
    bytes32 internal constant WBTC_USDC = 0x3a85e619751152991742810df6ec69ce473daef99e28a64ab2340d7b7ccfee49;

    // Morpho Vault V2 of the Ethereum allow-list; liquidity adapter read on-chain at FORK_BLOCK
    // steakUSDC, liquidity adapter MorphoMarketV1AdapterV2, $110M
    address internal constant STEAK_USDC = 0xbeef088055857739C12CD3765F20b7679Def0f51;
    // senPYUSDmain, no liquidity adapter (idle only), management fee 1%/year, $367M
    address internal constant SEN_PYUSD_MAIN = 0xb576765fB15505433aF24FEe2c0325895C559FB2;
    // steakETH, WETH asset, liquidity adapter MorphoMarketV1AdapterV2, $25M
    address internal constant STEAK_ETH = 0xbeef0046fcab1dE47E41fB75BB3dC4Dfc94108E3;
    // skyMoneyUsdsFlagship, USDS (18 decimals), no liquidity adapter, $40M
    address internal constant SKY_USDS_FLAGSHIP = 0xE15fcC81118895b67b6647BBd393182dF44E11E0;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ETHEREUM_URL"), FORK_BLOCK);
        TokenConfig[] memory tokens = new TokenConfig[](6);
        tokens[0] = _token(USDC, USDC_USD_FEED, true);
        tokens[1] = _token(WETH, ETH_USD_FEED, true);
        tokens[2] = _token(CBBTC, CBBTC_USD_FEED, true);
        tokens[3] = _token(WBTC, BTC_USD_FEED, true);
        tokens[4] = _token(PYUSD, PYUSD_USD_FEED, true);
        tokens[5] = _token(USDS, USDS_USD_FEED, true);
        _deployStand(MORPHO, VAULT_V2_FACTORY, address(0), address(0), USDC, WETH, address(0), tokens);

        lenderMarket = CBBTC_USDC;
        borrowerMarket = WBTC_USDC;
        vaults.push(STEAK_USDC);
        vaults.push(SEN_PYUSD_MAIN);
        vaults.push(STEAK_ETH);
        vaults.push(SKY_USDS_FLAGSHIP);
        uint256[] memory deposits = new uint256[](4);
        deposits[0] = 10_000e6;
        deposits[1] = 10_000e6;
        deposits[2] = 4e18;
        deposits[3] = 10_000e18;
        _enterPortfolio(10_000e6, 0.3e8, 8_000e6, deposits);
    }
}

contract MorphoBaseAccrualForkTest is MorphoAccrualForkBase {
    // block pinned by the brief of 27.10.2026 (Alchemy RPC from .env)
    uint256 internal constant FORK_BLOCK = 53_173_000;

    // docs.morpho.org/developers/contracts/addresses (Base)
    address internal constant MORPHO = 0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb;
    address internal constant VAULT_V2_FACTORY = 0x4501125508079A99ebBebCE205DeC9593C2b5857;
    // Chainlink L2 sequencer uptime feed, as in DeploymentConfigV2.getBaseMainnetConfig
    address internal constant SEQUENCER_FEED = 0xBCF85224fc0756B9Fa45aA7892530B47e10b6433;

    // Tokens as returned by Morpho.idToMarketParams and VaultV2.asset of the positions below
    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant CBBTC = 0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf;

    // Chainlink Reference Data Directory, feeds-ethereum-mainnet-base-1.json (checked on-chain at FORK_BLOCK)
    address internal constant USDC_USD_FEED = 0x7e860098F58bBFC8648a4311b374B1D669a2bc6B;
    address internal constant ETH_USD_FEED = 0x71041dddad3595F9CEd3DcCFBe3D1F4b0a16Bb70;
    address internal constant CBBTC_USD_FEED = 0x07DA0E54543a844a80ABE69c8A12F22B3aA59f9D;

    // Morpho Blue markets of the Base allow-list; oracle type and supply from the Morpho API on 27.10.2026
    // cbBTC/USDC 86%, ChainlinkOracleV2, $1.79B
    bytes32 internal constant CBBTC_USDC = 0x9103c3b4e834476c9a62ea009ba2c884ee42e94e6e314a26f04d312434191836;
    // WETH/USDC 86%, ChainlinkOracleV2, $107M
    bytes32 internal constant WETH_USDC = 0x8793cf302b8ffd655ab97bd1c695dbd967807e8367a65cb2f4edaf1380ba1bda;

    // Morpho Vault V2 of the Base allow-list; liquidity adapter MorphoMarketV1AdapterV2 read on-chain at FORK_BLOCK
    // steakUSDC, $147M
    address internal constant STEAK_USDC = 0xbeef0e0834849aCC03f0089F01f4F1Eeb06873C9;
    // steakETH, WETH asset, $1.8M
    address internal constant STEAK_ETH = 0xbeef00f0A818894a2Cf111644A5098421611100E;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_BASE_URL"), FORK_BLOCK);
        TokenConfig[] memory tokens = new TokenConfig[](3);
        tokens[0] = _token(USDC, USDC_USD_FEED, true);
        tokens[1] = _token(WETH, ETH_USD_FEED, true);
        tokens[2] = _token(CBBTC, CBBTC_USD_FEED, true);
        _deployStand(MORPHO, VAULT_V2_FACTORY, address(0), address(0), USDC, WETH, SEQUENCER_FEED, tokens);

        lenderMarket = CBBTC_USDC;
        borrowerMarket = WETH_USDC;
        vaults.push(STEAK_USDC);
        vaults.push(STEAK_ETH);
        uint256[] memory deposits = new uint256[](2);
        deposits[0] = 10_000e6;
        deposits[1] = 4e18;
        _enterPortfolio(10_000e6, 4e18, 4_000e6, deposits);
    }
}

contract MorphoArbitrumAccrualForkTest is MorphoAccrualForkBase {
    // block pinned by the brief of 27.10.2026 (Alchemy RPC from .env)
    uint256 internal constant FORK_BLOCK = 518_850_000;

    // docs.morpho.org/developers/contracts/addresses (Arbitrum)
    address internal constant MORPHO = 0x6c247b1F6182318877311737BaC0844bAa518F5e;
    address internal constant VAULT_V2_FACTORY = 0x6b46fa3cc9EBF8aB230aBAc664E37F2966Bf7971;
    // Chainlink L2 sequencer uptime feed, as in DeploymentConfigV2.getArbitrumMainnetConfig
    address internal constant SEQUENCER_FEED = 0xFdB631F5EE196F0ed6FAa767959853A9F217697D;

    // Tokens as returned by Morpho.idToMarketParams and VaultV2.asset of the positions below
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant WBTC = 0x2f2a2543B76A4166549F7aaB2e75Bef0aefC5B0f;

    // Chainlink Reference Data Directory, feeds-ethereum-mainnet-arbitrum-1.json (checked on-chain at FORK_BLOCK)
    address internal constant USDC_USD_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant ETH_USD_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant WBTC_USD_FEED = 0xd0C7101eACbB49F3deCcCc166d238410D6D46d57;

    // Morpho Blue markets of the Arbitrum allow-list; oracle type and supply from the Morpho API on 27.10.2026
    // WBTC/USDC 86%, ChainlinkOracleV2, $2M
    bytes32 internal constant WBTC_USDC = 0xe6392ff19d10454b099d692b58c361ef93e31af34ed1ef78232e07c78fe99169;
    // WETH/USDC 86%, ChainlinkOracleV2, $140k (liquidity 14k USDC at FORK_BLOCK)
    bytes32 internal constant WETH_USDC = 0xca83d02be579485cc10945c9597a6141e772f1cf0e0aa28d09a327b6cbd8642c;

    // Morpho Vault V2 of the Arbitrum allow-list, adapters read on-chain at FORK_BLOCK
    // gtusdcp, liquidity adapter MorphoMarketV1AdapterV2, $181k
    address internal constant GT_USDC_PRIME = 0x610D151aE40662AE148cdBaaE1Ea5904b6AFAE78;
    // KPK_USDC_Yield, no liquidity adapter (idle only), 2 990 USDC
    address internal constant KPK_USDC_YIELD = 0x5837e4189819637853a357aF36650902347F5e73;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"), FORK_BLOCK);
        TokenConfig[] memory tokens = new TokenConfig[](3);
        tokens[0] = _token(USDC, USDC_USD_FEED, true);
        tokens[1] = _token(WETH, ETH_USD_FEED, true);
        tokens[2] = _token(WBTC, WBTC_USD_FEED, true);
        _deployStand(MORPHO, VAULT_V2_FACTORY, address(0), address(0), USDC, WETH, SEQUENCER_FEED, tokens);

        lenderMarket = WBTC_USDC;
        borrowerMarket = WETH_USDC;
        vaults.push(GT_USDC_PRIME);
        vaults.push(KPK_USDC_YIELD);
        uint256[] memory deposits = new uint256[](2);
        deposits[0] = 10_000e6;
        deposits[1] = 1_000e6;
        _enterPortfolio(10_000e6, 1e18, 1_000e6, deposits);
    }
}
