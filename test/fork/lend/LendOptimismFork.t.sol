// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {LendCometBorrowForkBase} from "./LendForkBase.sol";

/// @notice Optimism: the tests every chain runs (LendForkBase, LendCometBorrowForkBase) and the markets of Optimism.
contract LendOptimismForkTest is LendCometBorrowForkBase {
    // block pinned by the brief of 27.10.2026 (Alchemy RPC from .env)
    uint256 internal constant FORK_BLOCK = 158768000;

    // aave-dao/aave-address-book src/AaveV3Optimism.sol: AaveV3Optimism.POOL, AAVE_PROTOCOL_DATA_PROVIDER,
    // POOL_CONFIGURATOR, ACL_MANAGER, ORACLE and AaveV3OptimismAssets.*_UNDERLYING
    address internal constant AAVE_POOL = 0x794a61358D6845594F94dc1DB02A252b5b4814aD;
    address internal constant AAVE_DATA_PROVIDER = 0x243Aa95cAC2a25651eda86e80bEe66114413c43b;
    address internal constant AAVE_POOL_CONFIGURATOR = 0x8145eddDf43f50276641b55bd3AD95944510021E;
    address internal constant AAVE_ACL_MANAGER = 0xa72636CbcAa8F5FF95B2cc47F3CDEe83F3294a0B;
    address internal constant AAVE_ORACLE = 0xD81eb3728a631871a7eBBaD631b5f424909f0c77;
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85;
    address internal constant USDT = 0x94b008aA00579c1307B0EF2c499aD98a8ce58e58;
    address internal constant WSTETH = 0x1F32b1c2345538c0c6f582fCB022739c4A194Ebb;
    address internal constant OP = 0x4200000000000000000000000000000000000042;
    address internal constant LINK = 0x350a791Bfc2C21F9Ed5d10980Dad2e2638ffa7f6;

    // compound-finance/comet deployments/optimism/{usdc,usdt,weth}/roots.json: comet, configurator, rewards, COMP
    // (usdt/roots.json)
    address internal constant COMET_CONFIGURATOR = 0x84E93EC6170ED630f5ebD89A1AAE72d4F63f2713;
    address internal constant COMET_REWARDS = 0x443EA0340cb75a160F31A440722dec7b5bc3C2E9;
    address internal constant COMET_USDC = 0x2e44e174f7D53F0212823acC11C01A11d58c5bCB;
    address internal constant COMET_USDT = 0x995E394b8B2437aC8Ce61Ee0bC610D617962B214;
    address internal constant COMET_WETH = 0xE36A30D249f7761327fd973001A32010b521b6Fd;
    address internal constant COMP = 0x7e7d4467112689329f7E06571eD0E8CbAd4910eE;

    // Uniswap V3 USDC/WETH 0.05 % pool 0x1fb3cf6e48F1E7B10213E7b6d87D4c073C7Fdb7b, checked on the pinned block
    // through getPool of the V3 factory 0x1F98431c8aD98523631AE4a59f267346ea31F984 (developers.uniswap.org)
    uint24 internal constant USDC_WETH_FEE = 500;

    // developers.merkl.xyz/resources/chains-and-contracts: Distributor
    address internal constant MERKL_DISTRIBUTOR = 0x3Ef3D8bA38EBe18DB133cEc108f4D14CE00Dd9Ae;

    // Chainlink reference-data-directory feeds-ethereum-mainnet-optimism-1.json, standard (non-SVR) paths;
    // ETH/USD, USDC/USD and the sequencer feed are the ones of DeploymentConfigV2.getOptimismMainnetConfig
    address internal constant ETH_USD = 0x13e3Ee699D1909E989722E753853AE30b17e08c5;
    address internal constant USDC_USD = 0x16a9FA2FDa030272Ce99B29CF780dFA30361E0f3;
    address internal constant USDT_USD = 0xECef79E109e997bCA29c1c0897ec9d7b03647F5E;
    address internal constant WSTETH_USD = 0x698B585CbC4407e2D54aa898B2600B53C68958f7;
    address internal constant OP_USD = 0x0D276FC14719f9292D5C1eA2198673d1f4269246;
    address internal constant COMP_USD = 0xe1011160d78a80E2eEBD60C228EEf7af4Dfcd4d7;
    address internal constant SEQUENCER_FEED = 0x371EAD81c9102C9BF4874A9075FFFf170F2Ee389;

    function setUp() external {
        _forkWithProductionReader("ALCHEMY_OP_URL", FORK_BLOCK);
    }

    /// @dev OP is an LTV-0 reserve of the Optimism market.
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
            ltvZeroAsset: OP,
            ltvZeroFeed: OP_USD,
            ltvZeroAmount: 10_000 ether,
            comp: COMP,
            compUsdFeed: COMP_USD,
            cometUsdc: COMET_USDC,
            merklReward: OP,
            merklRewardFeed: OP_USD,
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
        _deployProtector(WSTETH, WSTETH_USD, true);
        _fund(WSTETH, 10 ether);
        _fund(WETH, 0.1 ether);

        _aaveCycle(WSTETH, 10 ether, WETH, 4 ether);
    }

    function test_CometUsdcMarket() external {
        _deployProtector(address(0), address(0), true);
        _fund(USDC, 10_100e6);
        _fund(WETH, 5 ether);

        _cometLendCycle(COMET_USDC, 10_000e6);
        _cometBorrowCycle(COMET_USDC, WETH, 5 ether, 5_000e6);
    }

    function test_CometUsdtMarket() external {
        _deployProtector(USDT, USDT_USD, true);
        _fund(USDT, 10_100e6);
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
