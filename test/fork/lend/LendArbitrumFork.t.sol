// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {LendCometBorrowForkBase} from "./LendForkBase.sol";

/// @notice Arbitrum: the tests every chain runs (LendForkBase, LendCometBorrowForkBase) and the markets of Arbitrum.
contract LendArbitrumForkTest is LendCometBorrowForkBase {
    // block pinned by the brief of 27.10.2026 (Alchemy RPC from .env)
    uint256 internal constant FORK_BLOCK = 518850000;

    // aave-dao/aave-address-book src/AaveV3Arbitrum.sol: AaveV3Arbitrum.POOL, AAVE_PROTOCOL_DATA_PROVIDER,
    // POOL_CONFIGURATOR, ACL_MANAGER, ORACLE and AaveV3ArbitrumAssets.*_UNDERLYING
    address internal constant AAVE_POOL = 0x794a61358D6845594F94dc1DB02A252b5b4814aD;
    address internal constant AAVE_DATA_PROVIDER = 0x243Aa95cAC2a25651eda86e80bEe66114413c43b;
    address internal constant AAVE_POOL_CONFIGURATOR = 0x8145eddDf43f50276641b55bd3AD95944510021E;
    address internal constant AAVE_ACL_MANAGER = 0xa72636CbcAa8F5FF95B2cc47F3CDEe83F3294a0B;
    address internal constant AAVE_ORACLE = 0xb56c2F0B653B2e0b10C9b928C8580Ac5Df02C7C7;
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant USDC_E = 0xFF970A61A04b1cA14834A43f5dE4533eBDDB5CC8;
    address internal constant USDT0 = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;
    address internal constant WSTETH = 0x5979D7b546E38E414F7E9822514be443A4800529;
    address internal constant ARB = 0x912CE59144191C1204E64559FE8253a0e49E6548;
    address internal constant GHO = 0x7dfF72693f6A4149b17e7C6314655f6A9F7c8B33;
    address internal constant LINK = 0xf97f4df75117a78c1A5a0DBb814Af92458539FB4;

    // compound-finance/comet deployments/arbitrum/{usdc.e,usdc,usdt,weth}/roots.json: comet, configurator, rewards,
    // COMP (usdt/roots.json)
    address internal constant COMET_CONFIGURATOR = 0xb21b06D71c75973babdE35b49fFDAc3F82Ad3775;
    address internal constant COMET_REWARDS = 0x88730d254A2f7e6AC8388c3198aFd694bA9f7fae;
    address internal constant COMET_USDC_E = 0xA5EDBDD9646f8dFF606d7448e414884C7d905dCA;
    address internal constant COMET_USDC = 0x9c4ec768c28520B50860ea7a15bd7213a9fF58bf;
    address internal constant COMET_USDT = 0xd98Be00b5D27fc98112BdE293e487f8D4cA57d07;
    address internal constant COMET_WETH = 0x6f7D514bbD4aFf3BcD1140B7344b32f063dEe486;
    address internal constant COMP = 0x354A6dA3fcde098F8389cad84b0182725c6C91dE;

    // Uniswap V3 USDC/WETH 0.05 % pool 0xC6962004f452bE9203591991D15f6b388e09E8D0, checked on the pinned block
    // through getPool of the V3 factory 0x1F98431c8aD98523631AE4a59f267346ea31F984 (developers.uniswap.org)
    uint24 internal constant USDC_WETH_FEE = 500;

    // developers.merkl.xyz/resources/chains-and-contracts: Distributor
    address internal constant MERKL_DISTRIBUTOR = 0x3Ef3D8bA38EBe18DB133cEc108f4D14CE00Dd9Ae;

    // Chainlink reference-data-directory feeds-ethereum-mainnet-arbitrum-1.json, standard (non-SVR) paths;
    // ETH/USD, USDC/USD and the sequencer feed are the ones of DeploymentConfigV2.getArbitrumMainnetConfig.
    // USDC.e is priced by USDC / USD, USDT0 by USDT / USD.
    address internal constant ETH_USD = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant USDC_USD = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant USDT_USD = 0x3f3f5dF88dC9F13eac63DF89EC16ef6e7E25DdE7;
    address internal constant WSTETH_ETH = 0xb523AE262D20A936BC152e6023996e46FDC2A95D;
    address internal constant ARB_USD = 0xb2A824043730FE05F3DA2efaFa1CBbe83fa548D6;
    address internal constant GHO_USD = 0x3c786e934F23375Ca345C9b8D5aD54838796E8e7;
    address internal constant COMP_USD = 0xe7C53FFd03Eb6ceF7d208bC4C13446c76d1E5884;
    address internal constant SEQUENCER_FEED = 0xFdB631F5EE196F0ed6FAa767959853A9F217697D;

    function setUp() external {
        _forkWithProductionReader("ALCHEMY_ARBITRUM_URL", FORK_BLOCK);
    }

    /// @dev ARB is an LTV-0 reserve of the Arbitrum market.
    function _chain() internal pure override returns (ChainSetup memory) {
        return ChainSetup({
            weth: WETH,
            usdc: USDC,
            ethUsdFeed: ETH_USD,
            usdcUsdFeed: USDC_USD,
            sequencerFeed: SEQUENCER_FEED,
            aavePoolConfigurator: AAVE_POOL_CONFIGURATOR,
            aaveAclManager: AAVE_ACL_MANAGER,
            aaveOracle: AAVE_ORACLE,
            ltvZeroAsset: ARB,
            ltvZeroFeed: ARB_USD,
            ltvZeroAmount: 10_000 ether,
            comp: COMP,
            compUsdFeed: COMP_USD,
            cometUsdc: COMET_USDC,
            merklReward: ARB,
            merklRewardFeed: ARB_USD,
            merklRewardAmount: 300 ether,
            merklForeignReward: LINK,
            merklForeignRewardAmount: 40 ether,
            usdcWethFee: USDC_WETH_FEE
        });
    }

    function test_ConfigAddressesMatchOfficialRegistries() external view {
        _assertReaderConfig(AAVE_POOL, AAVE_DATA_PROVIDER, COMET_CONFIGURATOR, COMET_REWARDS);
        assertEq(chainConfig.merklDistributor, MERKL_DISTRIBUTOR, "Merkl distributor of the chain config");
    }

    function test_AaveCollateralOnlyAssetBorrowsWeth() external {
        _deployProtector(WSTETH, WSTETH_ETH, false);
        _fund(WSTETH, 10 ether);
        _fund(WETH, 0.1 ether);

        _aaveCycle(WSTETH, 10 ether, WETH, 4 ether);
    }

    function test_AaveGhoBorrowAndLend() external {
        _deployProtector(GHO, GHO_USD, true);
        _enter(10 ether);
        _fund(GHO, 1_100 ether);

        _aaveCycle(WETH, 10 ether, GHO, 5_000 ether);
        _aaveCycle(GHO, 1_000 ether, USDC, 0);
    }

    function test_CometUsdcEMarket() external {
        _deployProtector(USDC_E, USDC_USD, true);
        _fund(USDC_E, 10_100e6);
        _fund(WETH, 5 ether);

        _cometLendCycle(COMET_USDC_E, 10_000e6);
        _cometBorrowCycle(COMET_USDC_E, WETH, 5 ether, 5_000e6);
    }

    function test_CometUsdcMarket() external {
        _deployProtector(address(0), address(0), true);
        _fund(USDC, 10_100e6);
        _fund(WETH, 5 ether);

        _cometLendCycle(COMET_USDC, 10_000e6);
        _cometBorrowCycle(COMET_USDC, WETH, 5 ether, 5_000e6);
    }

    function test_CometUsdtMarket() external {
        _deployProtector(USDT0, USDT_USD, true);
        _fund(USDT0, 10_100e6);
        _fund(WETH, 5 ether);

        _cometLendCycle(COMET_USDT, 10_000e6);
        _cometBorrowCycle(COMET_USDT, WETH, 5 ether, 5_000e6);
    }

    function test_CometWethMarket() external {
        _deployProtector(address(0), address(0), true);
        _fund(WETH, 5.1 ether);
        _fund(USDC, 10_000e6);

        _cometLendCycle(COMET_WETH, 5 ether);
        _cometBorrowCycle(COMET_WETH, USDC, 10_000e6, 1 ether);
    }
}
