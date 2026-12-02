// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {LendForkBase} from "./LendForkBase.sol";

/// @notice Polygon: the tests every chain runs (LendForkBase) and the markets of Polygon. Both Comet markets are wound
///         down (every collateral cap is zero), so the Comet borrowing tests of the other chains do not apply.
contract LendPolygonForkTest is LendForkBase {
    // block pinned by the brief of 27.10.2026 (Alchemy RPC from .env)
    uint256 internal constant FORK_BLOCK = 96286000;

    // aave-dao/aave-address-book src/AaveV3Polygon.sol: AaveV3Polygon.POOL, AAVE_PROTOCOL_DATA_PROVIDER,
    // POOL_CONFIGURATOR, ACL_MANAGER, ORACLE and AaveV3PolygonAssets.*_UNDERLYING
    address internal constant AAVE_POOL = 0x794a61358D6845594F94dc1DB02A252b5b4814aD;
    address internal constant AAVE_DATA_PROVIDER = 0x243Aa95cAC2a25651eda86e80bEe66114413c43b;
    address internal constant AAVE_POOL_CONFIGURATOR = 0x8145eddDf43f50276641b55bd3AD95944510021E;
    address internal constant AAVE_ACL_MANAGER = 0xa72636CbcAa8F5FF95B2cc47F3CDEe83F3294a0B;
    address internal constant AAVE_ORACLE = 0xb023e699F5a33916Ea823A16485e259257cA8Bd1;
    address internal constant WETH = 0x7ceB23fD6bC0adD59E62ac25578270cFf1b9f619;
    address internal constant USDC = 0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359;
    address internal constant USDT0 = 0xc2132D05D31c914a87C6611C10748AEb04B58e8F;
    address internal constant WPOL = 0x0d500B1d8E8eF31E21C99d1Db9A6444d3ADf1270;
    address internal constant LINK = 0x53E0bca35eC356BD5ddDFebbD1Fc0fD03FaBad39;

    // compound-finance/comet deployments/polygon/{usdc,usdt}/roots.json: comet, configurator, rewards, COMP
    // (usdt/roots.json); USDC.e is the baseToken() of the usdc market
    address internal constant COMET_CONFIGURATOR = 0x83E0F742cAcBE66349E3701B171eE2487a26e738;
    address internal constant COMET_REWARDS = 0x45939657d1CA34A8FA39A924B71D28Fe8431e581;
    address internal constant COMET_USDC = 0xF25212E676D1F7F89Cd72fFEe66158f541246445;
    address internal constant COMET_USDT = 0xaeB318360f27748Acb200CE616E389A6C9409a07;
    address internal constant USDC_E = 0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174;
    address internal constant COMP = 0x8505b9d2254A7Ae468c0E9dd10Ccea3A837aef5c;

    // Uniswap V3 USDC/WETH 0.05 % pool 0xA4D8c89f0c20efbe54cBa9e7e7a7E509056228D9, checked on the pinned block
    // through getPool of the V3 factory 0x1F98431c8aD98523631AE4a59f267346ea31F984 (developers.uniswap.org)
    uint24 internal constant USDC_WETH_FEE = 500;

    // developers.merkl.xyz/resources/chains-and-contracts: Distributor
    address internal constant MERKL_DISTRIBUTOR = 0x3Ef3D8bA38EBe18DB133cEc108f4D14CE00Dd9Ae;

    // Chainlink reference-data-directory feeds-matic-mainnet.json, standard (non-SVR) paths; WPOL is priced by
    // MATIC/USD, the bridged USDC.e by USDC/USD. No sequencer feed on Polygon PoS.
    address internal constant ETH_USD = 0xF9680D99D6C9589e2a93a78A04A279e509205945;
    address internal constant USDC_USD = 0xfE4A8cc5b5B2366C1B58Bea3858e81843581b2F7;
    address internal constant USDT_USD = 0x0A6513e40db6EB1b165753AD52E80663aeA50545;
    address internal constant MATIC_USD = 0xAB594600376Ec9fD91F8e885dADF0CE036862dE0;
    address internal constant LINK_USD = 0xd9FFdb71EbE7496cC440152d43986Aae0AB76665;
    address internal constant COMP_USD = 0x2A8758b7257102461BC958279054e372C2b1bDE6;

    function setUp() external {
        _forkWithProductionReader("ALCHEMY_POLYGON_URL", FORK_BLOCK);
    }

    /// @dev LINK is an LTV-0 reserve of the Polygon market.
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
            merklReward: WPOL,
            merklRewardFeed: MATIC_USD,
            merklRewardAmount: 5_000 ether,
            merklForeignReward: LINK,
            merklForeignRewardAmount: 40 ether,
            usdcWethFee: USDC_WETH_FEE
        });
    }

    /// @dev Native POL is accounted through WPOL; WETH stays the ETH / USD bridge (decision 190).
    function _nativeCoin() internal pure override returns (Coin memory) {
        return Coin(WPOL, MATIC_USD, true);
    }

    function test_ConfigAddressesMatchOfficialRegistries() external view {
        _assertReaderConfig(AAVE_POOL, AAVE_DATA_PROVIDER, COMET_CONFIGURATOR, COMET_REWARDS);
        assertEq(chainConfig.merklDistributor, MERKL_DISTRIBUTOR, "Merkl distributor of the chain config");
    }

    function test_AaveCollateralOnlyAssetBorrowsStablecoin() external {
        _deployProtector(WPOL, MATIC_USD, true);
        _fund(WPOL, 100_000 ether);
        _fund(USDC, 100e6);

        _aaveCycle(WPOL, 100_000 ether, USDC, 5_000e6);
    }

    /// @dev The market is wound down (every collateral cap is zero): lending only.
    function test_CometUsdcMarketLendsOnly() external {
        _deployProtector(USDC_E, USDC_USD, true);
        _fund(USDC_E, 10_000e6);

        _cometLendCycle(COMET_USDC, 10_000e6);
        _cometRemove();
    }

    /// @dev The market is wound down (every collateral cap is zero): lending only.
    function test_CometUsdtMarketLendsOnly() external {
        _deployProtector(USDT0, USDT_USD, true);
        _fund(USDT0, 10_000e6);

        _cometLendCycle(COMET_USDT, 10_000e6);
        _cometRemove();
    }
}
