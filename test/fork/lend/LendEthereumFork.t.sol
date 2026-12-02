// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {LendCometBorrowForkBase} from "./LendForkBase.sol";

/// @notice Ethereum: the tests every chain runs (LendForkBase, LendCometBorrowForkBase) and the markets of Ethereum.
contract LendEthereumForkTest is LendCometBorrowForkBase {
    // block pinned by the brief of 27.10.2026 (Alchemy RPC from .env)
    uint256 internal constant FORK_BLOCK = 26286000;

    // aave-dao/aave-address-book src/AaveV3Ethereum.sol: AaveV3Ethereum.POOL, AAVE_PROTOCOL_DATA_PROVIDER,
    // POOL_CONFIGURATOR, ACL_MANAGER, ORACLE and AaveV3EthereumAssets.*_UNDERLYING
    address internal constant AAVE_POOL = 0x87870Bca3F3fD6335C3F4ce8392D69350B4fA4E2;
    address internal constant AAVE_DATA_PROVIDER = 0x0a16f2FCC0D44FaE41cc54e079281D84A363bECD;
    address internal constant AAVE_POOL_CONFIGURATOR = 0x64b761D848206f447Fe2dd461b0c635Ec39EbB27;
    address internal constant AAVE_ACL_MANAGER = 0xc2aaCf6553D20d1e9d78E365AAba8032af9c85b0;
    address internal constant AAVE_ORACLE = 0x54586bE62E3c3580375aE3723C145253060Ca0C2;
    address internal constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address internal constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address internal constant USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;
    address internal constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;
    address internal constant WSTETH = 0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0;
    address internal constant LINK = 0x514910771AF9Ca656af840dff83E8264EcF986CA;
    address internal constant GHO = 0x40D16FC0246aD3160Ccc09B8D0D3A2cD28aE6C2f;
    address internal constant USDS = 0xdC035D45d973E3EC169d2276DDab16f1e407384F;

    // compound-finance/comet deployments/mainnet/{usdc,usds,usdt,wbtc,weth,wsteth}/roots.json: comet, configurator,
    // rewards, COMP
    address internal constant COMET_CONFIGURATOR = 0x316f9708bB98af7dA9c68C1C3b5e79039cD336E3;
    address internal constant COMET_REWARDS = 0x1B0e765F6224C21223AeA2af16c1C46E38885a40;
    address internal constant COMP = 0xc00e94Cb662C3520282E6f5717214004A7f26888;
    address internal constant COMET_USDC = 0xc3d688B66703497DAA19211EEdff47f25384cdc3;
    address internal constant COMET_USDS = 0x5D409e56D886231aDAf00c8775665AD0f9897b56;
    address internal constant COMET_USDT = 0x3Afdc9BCA9213A35503b077a6072F3D0d5AB0840;
    address internal constant COMET_WBTC = 0xe85Dc543813B8c2CFEaAc371517b925a166a9293;
    address internal constant COMET_WETH = 0xA17581A9E3356d9A858b789D68B4d866e593aE94;
    address internal constant COMET_WSTETH = 0x3D0bb1ccaB520A66e607822fC55BC921738fAFE3;

    // Uniswap V3 USDC/WETH 0.05 % pool 0x88e6A0c2dDD26FEEb64F039a2c41296FcB3f5640, checked on the pinned block
    // through getPool of the V3 factory 0x1F98431c8aD98523631AE4a59f267346ea31F984 (developers.uniswap.org)
    uint24 internal constant USDC_WETH_FEE = 500;

    // developers.merkl.xyz/resources/chains-and-contracts: Distributor
    address internal constant MERKL_DISTRIBUTOR = 0x3Ef3D8bA38EBe18DB133cEc108f4D14CE00Dd9Ae;

    // Chainlink reference-data-directory feeds-mainnet.json, standard (non-SVR) paths; WBTC is priced by BTC / USD
    address internal constant ETH_USD = 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419;
    address internal constant USDC_USD = 0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6;
    address internal constant USDT_USD = 0x3E7d1eAB13ad0104d2750B8863b489D65364e32D;
    address internal constant BTC_USD = 0xF4030086522a5bEEa4988F8cA5B36dbC97BeE88c;
    address internal constant WSTETH_USD = 0x164b276057258d81941e97B0a900D4C7B358bCe0;
    address internal constant LINK_USD = 0x2c1d072e956AFFC0D435Cb7AC38EF18d24d9127c;
    address internal constant GHO_USD = 0x3f12643D3f6f874d39C2a4c9f2Cd6f2DbAC877FC;
    address internal constant USDS_USD = 0xfF30586cD0F29eD462364C7e81375FC0C71219b1;
    address internal constant COMP_USD = 0xdbd020CAeF83eFd542f4De03e3cF0C28A4428bd5;

    function setUp() external {
        _forkWithProductionReader("ALCHEMY_ETHEREUM_URL", FORK_BLOCK);
    }

    /// @dev No sequencer feed on Ethereum. LINK is an LTV-0 reserve of the Core market.
    function _chain() internal pure override returns (ChainSetup memory) {
        return ChainSetup({
            weth: WETH,
            usdc: USDC,
            ethUsdFeed: ETH_USD,
            usdcUsdFeed: USDC_USD,
            sequencerFeed: address(0),
            aavePoolConfigurator: AAVE_POOL_CONFIGURATOR,
            aaveAclManager: AAVE_ACL_MANAGER,
            aaveOracle: AAVE_ORACLE,
            ltvZeroAsset: LINK,
            ltvZeroFeed: LINK_USD,
            ltvZeroAmount: 1_000 ether,
            comp: COMP,
            compUsdFeed: COMP_USD,
            cometUsdc: COMET_USDC,
            merklReward: COMP,
            merklRewardFeed: COMP_USD,
            merklRewardAmount: 25 ether,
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
        _deployProtector(WSTETH, WSTETH_USD, true);
        _fund(WSTETH, 10 ether);
        _fund(WETH, 0.1 ether);

        _aaveCycle(WSTETH, 10 ether, WETH, 4 ether);
    }

    /// @dev GHO can not be supplied on the Core market (supply cap 1): borrow only.
    function test_AaveGhoBorrowAgainstWeth() external {
        _deployProtector(GHO, GHO_USD, true);
        _enter(10 ether);
        _fund(GHO, 100 ether);

        _aaveCycle(WETH, 10 ether, GHO, 5_000 ether);
    }

    function test_CometUsdcMarket() external {
        _deployProtector(address(0), address(0), true);
        _fund(USDC, 10_100e6);
        _fund(WETH, 5 ether);

        _cometLendCycle(COMET_USDC, 10_000e6);
        _cometBorrowCycle(COMET_USDC, WETH, 5 ether, 5_000e6);
    }

    function test_CometUsdsMarket() external {
        _deployProtector(USDS, USDS_USD, true);
        _fund(USDS, 10_100 ether);
        _fund(WETH, 5 ether);

        _cometLendCycle(COMET_USDS, 10_000 ether);
        _cometBorrowCycle(COMET_USDS, WETH, 5 ether, 5_000 ether);
    }

    function test_CometUsdtMarket() external {
        _deployProtector(USDT, USDT_USD, true);
        _fund(USDT, 10_100e6);
        _fund(WETH, 5 ether);

        _cometLendCycle(COMET_USDT, 10_000e6);
        _cometBorrowCycle(COMET_USDT, WETH, 5 ether, 5_000e6);
    }

    function test_CometWbtcMarket() external {
        _deployProtector(WBTC, BTC_USD, true);
        _fund(WBTC, 0.21e8);
        _fund(USDC, 20_000e6);

        _cometLendCycle(COMET_WBTC, 0.2e8);
        _cometBorrowCycle(COMET_WBTC, USDC, 20_000e6, 0.05e8);
    }

    function test_CometWethMarket() external {
        _deployProtector(address(0), address(0), true);
        _fund(WETH, 5.1 ether);
        _fund(USDC, 10_000e6);

        _cometLendCycle(COMET_WETH, 5 ether);
        _cometBorrowCycle(COMET_WETH, USDC, 10_000e6, 1 ether);
    }

    function test_CometWstethMarket() external {
        _deployProtector(WSTETH, WSTETH_USD, true);
        _fund(WSTETH, 2.1 ether);
        _fund(WETH, 5 ether);

        _cometLendCycle(COMET_WSTETH, 2 ether);
        _cometBorrowCycle(COMET_WSTETH, WETH, 5 ether, 1 ether);
    }
}
