// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {AuxRateReader} from "../../../src/protocolReaders/AuxRateReader.sol";
import {LendCometBorrowForkBase} from "./LendForkBase.sol";

/// @notice Base: the tests every chain runs (LendForkBase, LendCometBorrowForkBase) and the markets of Base.
contract LendBaseForkTest is LendCometBorrowForkBase {
    // block pinned by the brief of 27.10.2026 (Alchemy RPC from .env)
    uint256 internal constant FORK_BLOCK = 53173000;

    // aave-dao/aave-address-book src/AaveV3Base.sol: AaveV3Base.POOL, AAVE_PROTOCOL_DATA_PROVIDER, POOL_CONFIGURATOR,
    // ACL_MANAGER, ORACLE and AaveV3BaseAssets.*_UNDERLYING
    address internal constant AAVE_POOL = 0xA238Dd80C259a72e81d7e4664a9801593F98d1c5;
    address internal constant AAVE_DATA_PROVIDER = 0x0F43731EB8d45A581f4a36DD74F5f358bc90C73A;
    address internal constant AAVE_POOL_CONFIGURATOR = 0x5731a04B1E775f0fdd454Bf70f3335886e9A96be;
    address internal constant AAVE_ACL_MANAGER = 0x43955b0899Ab7232E3a454cf84AedD22Ad46FD33;
    address internal constant AAVE_ORACLE = 0x2Cc0Fc26eD4563A5ce5e8bdcfe1A2878676Ae156;
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address internal constant CBETH = 0x2Ae3F1Ec7F1F5012CFEab0185bfc7aa3cf0DEc22;
    address internal constant GHO = 0x6Bb7a212910682DCFdbd5BCBb3e28FB4E8da10Ee;
    address internal constant AAVE = 0x63706e401c06ac8513145b7687A14804d17f814b;

    // compound-finance/comet deployments/base/{aero,usdbc,usdc,usds,weth}/roots.json: comet, configurator, rewards,
    // COMP (aero/roots.json); base tokens are the markets' baseToken(); sUSDS is the collateral of
    // deployments/base/usds/configuration.json
    address internal constant COMET_CONFIGURATOR = 0x45939657d1CA34A8FA39A924B71D28Fe8431e581;
    address internal constant COMET_REWARDS = 0x123964802e6ABabBE1Bc9547D72Ef1B69B00A6b1;
    address internal constant COMET_AERO = 0x784efeB622244d2348d4F2522f8860B96fbEcE89;
    address internal constant COMET_USDBC = 0x9c4ec768c28520B50860ea7a15bd7213a9fF58bf;
    address internal constant COMET_USDC = 0xb125E6687d4313864e53df431d5425969c15Eb2F;
    address internal constant COMET_USDS = 0x2c776041CCFe903071AF44aa147368a9c8EEA518;
    address internal constant COMET_WETH = 0x46e6b214b524310239732D51387075E0e70970bf;
    address internal constant AERO = 0x940181a94A35A4569E4529A3CDfB74e38FD98631;
    address internal constant USDBC = 0xd9aAEc86B65D86f6A7B5B1b0c42FFA531710b6CA;
    address internal constant USDS = 0x820C137fa70C8691f0e44Dc420a5e53c168921Dc;
    address internal constant SUSDS = 0x5875eEE11Cf8398102FdAd704C9E96607675467a;
    address internal constant COMP = 0x9e1028F5F1D5eDE59748FFceE5532509976840E0;

    // Uniswap V3 USDC/WETH 0.05 % pool 0xd0b53D9277642d899DF5C87A3966A349A798F224, checked on the pinned block
    // through getPool of the V3 factory 0x33128a8fC17869897dcE68Ed026d694621f6FDfD (developers.uniswap.org)
    uint24 internal constant USDC_WETH_FEE = 500;

    // developers.merkl.xyz/resources/chains-and-contracts: Distributor
    address internal constant MERKL_DISTRIBUTOR = 0x3Ef3D8bA38EBe18DB133cEc108f4D14CE00Dd9Ae;

    // Chainlink reference-data-directory feeds-ethereum-mainnet-base-1.json, standard (non-SVR) paths;
    // ETH/USD, USDC/USD and the sequencer feed are the ones of DeploymentConfigV2.getBaseMainnetConfig.
    // USDbC is the bridged USDC and has no own feed: it is priced by USDC/USD. sUSDS has no USD feed: its feed chain
    // in the aux registry is "sUSDS / USDS Exchange Rate" (18 decimals) times "USDS / USD".
    address internal constant ETH_USD = 0x71041dddad3595F9CEd3DcCFBe3D1F4b0a16Bb70;
    address internal constant USDC_USD = 0x7e860098F58bBFC8648a4311b374B1D669a2bc6B;
    address internal constant CBETH_ETH = 0x806b4Ac04501c29769051e42783cF04dCE41440b;
    address internal constant GHO_USD = 0x42868EFcee13C0E71af89c04fF7d96f5bec479b0;
    address internal constant AAVE_USD = 0x3d6774EF702A10b20FCa8Ed40FC022f7E4938e07;
    address internal constant AERO_USD = 0x4EC5970fC728C5f65ba413992CD5fF6FD70fcfF0;
    address internal constant USDS_USD = 0x2330aaE3bca5F05169d5f4597964D44522F62930;
    address internal constant SUSDS_USDS_RATE = 0x906B24a339b848369B24Dc9Ed368b947fB9693bf;
    address internal constant COMP_USD = 0x9DDa783DE64A9d1A60c49ca761EbE528C35BA428;
    address internal constant SEQUENCER_FEED = 0xBCF85224fc0756B9Fa45aA7892530B47e10b6433;

    function setUp() external {
        _forkWithProductionReader("ALCHEMY_BASE_URL", FORK_BLOCK);
    }

    /// @dev AAVE is an LTV-0 reserve of the Base market.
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
            ltvZeroAsset: AAVE,
            ltvZeroFeed: AAVE_USD,
            ltvZeroAmount: 100 ether,
            comp: COMP,
            compUsdFeed: COMP_USD,
            cometUsdc: COMET_USDC,
            merklReward: AERO,
            merklRewardFeed: AERO_USD,
            merklRewardAmount: 500 ether,
            merklForeignReward: AAVE,
            merklForeignRewardAmount: 3 ether,
            usdcWethFee: USDC_WETH_FEE
        });
    }

    function test_ConfigAddressesMatchOfficialRegistries() external view {
        _assertReaderConfig(AAVE_POOL, AAVE_DATA_PROVIDER, COMET_CONFIGURATOR, COMET_REWARDS);
        assertEq(chainConfig.merklDistributor, MERKL_DISTRIBUTOR, "Merkl distributor of the chain config");
    }

    function test_AaveCollateralOnlyAssetBorrowsWeth() external {
        _deployProtector(CBETH, CBETH_ETH, false);
        _fund(CBETH, 10 ether);
        _fund(WETH, 0.1 ether);

        _aaveCycle(CBETH, 10 ether, WETH, 4 ether);
    }

    function test_AaveGhoBorrowAndLend() external {
        _deployProtector(GHO, GHO_USD, true);
        _enter(10 ether);
        _fund(GHO, 1_100 ether);

        _aaveCycle(WETH, 10 ether, GHO, 5_000 ether);
        _aaveCycle(GHO, 1_000 ether, USDC, 0);
    }

    function test_CometAeroMarket() external {
        _deployProtector(AERO, AERO_USD, true);
        _fund(AERO, 10_100 ether);
        _fund(WETH, 5 ether);

        _cometLendCycle(COMET_AERO, 10_000 ether);
        _cometBorrowCycle(COMET_AERO, WETH, 5 ether, 2_000 ether);
    }

    /// @dev The market is wound down (every collateral cap is zero): lending only.
    function test_CometUsdbcMarketLendsOnly() external {
        _deployProtector(USDBC, USDC_USD, true);
        _fund(USDBC, 10_000e6);

        _cometLendCycle(COMET_USDBC, 10_000e6);
        _cometRemove();
    }

    function test_CometUsdcMarket() external {
        _deployProtector(address(0), address(0), true);
        _fund(USDC, 10_100e6);
        _fund(WETH, 5 ether);

        _cometLendCycle(COMET_USDC, 10_000e6);
        _cometBorrowCycle(COMET_USDC, WETH, 5 ether, 5_000e6);
    }

    /// @dev The only open collateral of this market is sUSDS. It is not in the basket: the Protector holds and values
    ///      it as an aux token, priced by its feed chain in the aux registry.
    function test_CometUsdsMarket() external {
        withAuxReader = true;
        _deployProtector(USDS, USDS_USD, true);
        AuxRateReader.AuxFeed[] memory feeds = new AuxRateReader.AuxFeed[](2);
        feeds[0] = AuxRateReader.AuxFeed(IChainlinkAggregator(SUSDS_USDS_RATE), HEARTBEAT_MINUTES);
        feeds[1] = AuxRateReader.AuxFeed(IChainlinkAggregator(USDS_USD), HEARTBEAT_MINUTES);
        _listAux(SUSDS, feeds);
        _fund(USDS, 10_100 ether);
        _fund(SUSDS, 10_000 ether);

        _cometLendCycle(COMET_USDS, 10_000 ether);
        _cometBorrowCycle(COMET_USDS, SUSDS, 10_000 ether, 5_000 ether);
    }

    function test_CometWethMarket() external {
        _deployProtector(address(0), address(0), true);
        _fund(WETH, 5.1 ether);
        _fund(USDC, 10_000e6);

        _cometLendCycle(COMET_WETH, 5 ether);
        _cometBorrowCycle(COMET_WETH, USDC, 10_000e6, 1 ether);
    }
}
