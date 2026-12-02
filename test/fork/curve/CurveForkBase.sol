// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ICCTPTokenMessengerV2, ICCTPMessageTransmitterV2} from "../../../src/interfaces/circle/CCTPV2Interfaces.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

interface ILido {
    function submit(address referral) external payable returns (uint256);
}

/// @notice Shared stand of the CURVE fork group: a ProtectorV2 over the real ProdReader2 (and ProdReader1 for the
///         native wrap) on the brief's pinned blocks, Chainlink feeds from the official Reference Data Directory,
///         and the independent value of a position measured by running the protocol's own exit on a state snapshot.
abstract contract CurveForkBase is ProtectorTestBase {
    // pinned blocks of the brief (27.10.2026)
    uint256 internal constant ETH_BLOCK = 26286000;
    uint256 internal constant ARB_BLOCK = 518850000;

    // production template limits (DeploymentConfigV2.getArbitrumMainnetConfig)
    uint256 internal constant DELTA_LIMIT = 1e16;
    uint256 internal constant ROUNDING_LIMIT = 1e15;
    uint256 internal constant ACCUMULATED_LIMIT = 5e16;
    // NAV of the positions may exceed what their exit pays only by rounding, the template's 0.1 %; no proxy-feed
    // allowance is added: a stableswap LP is valued at its cheapest coin, so a feed can only put it below the exit, and
    // in a cryptoswap pool a proxy price moves NAV and the exit together (EURS/USDC keeps its gap with EURS priced at
    // the pool's own EMA instead of the EUR/USD feed)
    uint256 internal constant NAV_ABOVE_EXIT_LIMIT = 1e15;
    // below the exit the valuation is conservative by design (cheapest coin, invariant at oracle prices) and allowed
    // down to the 1 % action limit, past which the guard refuses the entry itself
    uint256 internal constant NAV_BELOW_EXIT_LIMIT = 1e16;
    // below a cent the comparison is price rounding of wei amounts, not valuation
    uint256 internal constant NAV_DUST_USD = 1e16;
    // ProdReader1 slot of NativeUnWrapLibrary
    uint8 internal constant NATIVE_SLOT = 3;
    uint256 internal constant NO_NATIVE = type(uint256).max;

    // Ethereum tokens (coins of the Curve pools in api.curve.finance/v1/getPools/ethereum/*)
    address internal constant ETH_WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address internal constant ETH_USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address internal constant ETH_USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;
    address internal constant ETH_DAI = 0x6B175474E89094C44Da98b954EedeAC495271d0F;
    address internal constant ETH_WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;
    address internal constant ETH_CRVUSD = 0xf939E0A03FB07F59A73314E73794Be0E57ac1b4E;
    address internal constant ETH_CRV = 0xD533a949740bb3306d119CC777fa900bA034cd52;
    address internal constant ETH_CVX = 0x4e3FBD56CD56c3e72c1403e103b45Db9da5B9D2B;
    address internal constant ETH_STETH = 0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84;
    address internal constant ETH_LUSD = 0x5f98805A4E8be255a32880FDeC7F6728C6568bA0;
    address internal constant ETH_FRAX = 0x853d955aCEf822Db058eb8505911ED77F175b99e;
    address internal constant ETH_PYUSD = 0x6c3ea9036406852006290770BEdFcAbA0e23A0e8;
    address internal constant ETH_RLUSD = 0x8292Bb45bf1Ee4d140127049757C2E0fF06317eD;
    address internal constant ETH_DOLA = 0x865377367054516e17014CcdED1e7d814EDC9ce4;
    address internal constant ETH_SUSDE = 0x9D39A5DE30e57443BfF2A8307A4256c8797A3497;
    address internal constant ETH_WEETH = 0xCd5fE23C85820F7B72D0926FC9b05b43E359b7ee;
    address internal constant ETH_YFI = 0x0bc529c00C6401aEF6D220BE8C6Ea1667F6Ad93e;
    address internal constant ETH_CBBTC = 0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf;
    address internal constant ETH_EURS = 0xdB25f211AB05b1c97D595516F45794528a807ad8;
    address internal constant ETH_MUSD = 0xe2f2a5C287993345a840Db3B0845fbC70f5935a5;
    address internal constant ETH_CJPY = 0x1cfa5641c01406aB8AC350dEd7d735ec41298372;
    address internal constant ETH_LINK = 0x514910771AF9Ca656af840dff83E8264EcF986CA;
    address internal constant ETH_TBTC = 0x18084fbA666a33d37592fA2633fD49a74DD93a88;
    address internal constant ETH_3CRV = 0x6c3F90f043a72FA612cbac8115EE7e52BDe6E490;
    // LP of Curve Strategic USD Reserves (USDC/USDT NG pool, its own LP), the base of the USD1 metapool
    address internal constant ETH_USD_RESERVES_LP = 0x4f493B7dE8aAC7d55F71853688b1F7C8F0243C85;
    address internal constant ETH_PXETH = 0x04C154b66CB340F3Ae24111CC767e0184Ed00Cc6;
    address internal constant ETH_ETHPLUS = 0xE72B141DF173b999AE7c1aDcbF60Cc9833Ce56a8;
    address internal constant ETH_USD1 = 0x8d0D000Ee44948FC98c9B98A4FA4921476f08B0d;
    address internal constant ETH_STLINK = 0xb8b295df2cd735b15BE5Eb419517Aa626fc43cD5;

    // Ethereum feeds: reference-data-directory.vercel.app/feeds-mainnet.json (Chainlink RDD)
    address internal constant ETH_ETH_USD_FEED = 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419;
    address internal constant ETH_USDC_FEED = 0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6;
    address internal constant ETH_USDT_FEED = 0x3E7d1eAB13ad0104d2750B8863b489D65364e32D;
    address internal constant ETH_DAI_FEED = 0xAed0c38402a5d19df6E4c03F4E2DceD6e29c1ee9;
    address internal constant ETH_BTC_FEED = 0xF4030086522a5bEEa4988F8cA5B36dbC97BeE88c;
    address internal constant ETH_CRVUSD_FEED = 0xEEf0C605546958c1f899b6fB336C20671f9cD49F;
    address internal constant ETH_CRV_FEED = 0xCd627aA160A6fA45Eb793D19Ef54f5062F20f33f;
    address internal constant ETH_CVX_FEED = 0xd962fC30A72A84cE50161031391756Bf2876Af5D;
    address internal constant ETH_STETH_FEED = 0xCfE54B5cD566aB89272946F602D76Ea879CAb4a8;
    address internal constant ETH_LUSD_FEED = 0x3D7aE7E594f2f2091Ad8798313450130d0Aba3a0;
    address internal constant ETH_FRAX_FEED = 0xB9E1E3A9feFf48998E45Fa90847ed4D467E8BcfD;
    address internal constant ETH_PYUSD_FEED = 0x8f1dF6D7F2db73eECE86a18b4381F4707b918FB1;
    address internal constant ETH_RLUSD_FEED = 0x26C46B7aD0012cA71F2298ada567dC9Af14E7f2A;
    address internal constant ETH_DOLA_FEED = 0xE33592594f72Cc7ec8a05788be8E8455746C3a32;
    address internal constant ETH_SUSDE_FEED = 0xFF3BC18cCBd5999CE63E788A1c250a88626aD099;
    address internal constant ETH_WEETH_ETH_FEED = 0x5c9C449BbC9a6075A2c061dF312a35fd1E05fF22;
    address internal constant ETH_YFI_FEED = 0xA027702dbb89fbd58938e4324ac03B58d812b0E1;
    address internal constant ETH_CBBTC_FEED = 0x2665701293fCbEB223D11A08D826563EDcCE423A;
    address internal constant ETH_EUR_FEED = 0xb49f677943BC038e9857d61E7d053CaA2C1734C1;
    address internal constant ETH_LINK_FEED = 0x2c1d072e956AFFC0D435Cb7AC38EF18d24d9127c;
    address internal constant ETH_TBTC_FEED = 0x8350b7De6a6a2C1368E7D4Bd968190e13E354297;
    address internal constant ETH_USD1_FEED = 0xF0d9bb015Cd7BfAb877B7156146dc09Bf461370d;
    address internal constant ETH_JPY_FEED = 0xBcE206caE7f0ec07b545EddE332A47C2F75bbeb3;

    // Arbitrum tokens (coins of the Curve pools in api.curve.finance/v1/getPools/arbitrum/*)
    address internal constant ARB_WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant ARB_USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant ARB_USDC_E = 0xFF970A61A04b1cA14834A43f5dE4533eBDDB5CC8;
    address internal constant ARB_USDT = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;
    address internal constant ARB_WBTC = 0x2f2a2543B76A4166549F7aaB2e75Bef0aefC5B0f;
    address internal constant ARB_TBTC = 0x6c84a8f1c29108F47a79964b5Fe888D4f4D0dE40;
    address internal constant ARB_CRVUSD = 0x498Bf2B1e120FeD3ad3D42EA2165E9b73f99C1e5;
    address internal constant ARB_CRV = 0x11cDb42B0EB46D95f990BeDD4695A6e3fA034978;
    address internal constant ARB_CVX = 0xaAFcFD42c9954C6689ef1901e03db742520829c5;
    address internal constant ARB_WSTETH = 0x5979D7b546E38E414F7E9822514be443A4800529;
    address internal constant ARB_FRAX = 0x17FC002b466eEc40DaE837Fc4bE5c67993ddBd6F;
    address internal constant ARB_FRXETH = 0x178412e79c25968a32e89b11f63B33F733770c2A;
    address internal constant ARB_RSR = 0xCa5Ca9083702c56b481D1eec86F1776FDbd2e594;
    address internal constant ARB_ARB = 0x912CE59144191C1204E64559FE8253a0e49E6548;
    address internal constant ARB_BRAT = 0xC4ed6Aba5373D78E160F4df39e011F078Be54df8;
    address internal constant ARB_UNIETH = 0x3d15fD46CE9e551498328B1C83071D9509E2C3a0;
    address internal constant ARB_XUSD = 0xe80772Eaf6e2E18B651F160Bc9158b2A5caFCA65;
    // LP of the FRAXBP factory pool (its own LP), the base of the xUSD metapool
    address internal constant ARB_FRAXBP_LP = 0xC9B8a3FDECB9D5b218d02555a8Baf332E5B740d5;

    // Arbitrum feeds: reference-data-directory.vercel.app/feeds-ethereum-mainnet-arbitrum-1.json (Chainlink RDD)
    address internal constant ARB_ETH_USD_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant ARB_USDC_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant ARB_USDT_FEED = 0x3f3f5dF88dC9F13eac63DF89EC16ef6e7E25DdE7;
    address internal constant ARB_WBTC_FEED = 0xd0C7101eACbB49F3deCcCc166d238410D6D46d57;
    address internal constant ARB_TBTC_FEED = 0xE808488e8627F6531bA79a13A9E0271B39abEb1C;
    address internal constant ARB_CRVUSD_FEED = 0x0a32255dd4BB6177C994bAAc73E0606fDD568f66;
    address internal constant ARB_CRV_FEED = 0xaebDA2c976cfd1eE1977Eac079B4382acb849325;
    address internal constant ARB_CVX_FEED = 0x851175a919f36c8e30197c09a9A49dA932c2CC00;
    address internal constant ARB_WSTETH_ETH_FEED = 0xb523AE262D20A936BC152e6023996e46FDC2A95D;
    address internal constant ARB_FRAX_FEED = 0x0809E3d38d1B4214958faf06D8b1B1a2b73f2ab8;
    address internal constant ARB_FRXETH_ETH_FEED = 0x1bD872f3A606471787B1a304cE0356e4e87Af930;
    address internal constant ARB_RSR_FEED = 0xcfF9349ec6d027f20fC9360117fef4a1Ad38B488;
    address internal constant ARB_ARB_FEED = 0xb2A824043730FE05F3DA2efaFa1CBbe83fa548D6;
    address internal constant ARB_BRL_FEED = 0x04b7384473A2aDF1903E3a98aCAc5D62ba8C2702;
    address internal constant ARB_UNIETH_ETH_FEED = 0xF18BE32dB91591A7256d738C166FA195a17457DA;

    /// @notice Curve pool under test: coins in pool order (address(0) for native ETH or a coin left out), its LP
    ///         token, and the call shape: uint256[] amounts (StableSwap-NG) or fixed arrays, an optional trailing bool
    ///         (use_eth / use_underlying) with its value, and the index of the coin sent as native ETH.
    struct Pool {
        address pool;
        address lp;
        address[] coins;
        bool dynamic;
        bool withFlag;
        bool flag;
        uint256 nativeIndex;
    }

    ProdReader2 internal reader2;
    ProdReader1 internal reader1;
    uint8 internal r1;
    uint8 internal r2;
    bool internal isEthereum;
    address internal mainToken;
    address internal weth;
    address internal usdc;
    address[] internal basket;
    mapping(address => address) internal feedOf;
    mapping(address => bool) internal ethFeed;

    // --- stand ---

    /// @notice Forks the chain at the pinned block, deploys ProdReader2 (and ProdReader1 when native is needed) with
    ///         the chain's Curve, Convex and Stake DAO addresses from ProtocolAddressesConfig, and a Protector
    ///         holding `tokens` (native placeholders skipped) plus WETH and USDC, main token USDC, production limits.
    function _stand(bool ethereum, address[] memory tokens, bool withNativeReader) internal {
        isEthereum = ethereum;
        ProtocolAddressesConfig.Dev1ReaderConfig memory addr;
        if (ethereum) {
            vm.createSelectFork(vm.envString("ALCHEMY_ETHEREUM_URL"), ETH_BLOCK);
            addr = ProtocolAddressesConfig.getEthereumMainnetConfig();
            weth = ETH_WETH;
            usdc = ETH_USDC;
            _ethFeeds();
        } else {
            vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"), ARB_BLOCK);
            addr = ProtocolAddressesConfig.getArbitrumMainnetConfig();
            weth = ARB_WETH;
            usdc = ARB_USDC;
            _arbFeeds();
        }
        mainToken = usdc;

        reader2 = new ProdReader2(
            addr.curveMetaRegistry,
            addr.curveStableswapNgFactory,
            addr.convexMetaRegistry,
            addr.convexBooster,
            addr.stakeDaoMetaRegistry,
            addr.stakeDaoAccountant,
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0)
        );
        IProtocolReaderV2[] memory readers;
        if (withNativeReader) {
            reader1 = new ProdReader1(
                address(0),
                address(0),
                address(0),
                address(0),
                weth,
                address(0),
                address(0),
                address(0),
                address(0),
                address(0),
                address(0),
                address(0),
                address(0),
                address(0),
                address(0),
                address(0),
                address(0),
                address(0),
                address(0),
                address(0),
                address(0),
                address(0),
                address(0),
                address(0),
                address(0),
                address(0),
                address(0),
                address(0),
                address(0)
            );
            readers = new IProtocolReaderV2[](2);
            bool r2First = address(reader2) < address(reader1);
            r2 = r2First ? 0 : 1;
            r1 = r2First ? 1 : 0;
            readers[r2] = IProtocolReaderV2(address(reader2));
            readers[r1] = IProtocolReaderV2(address(reader1));
        } else {
            readers = new IProtocolReaderV2[](1);
            readers[0] = IProtocolReaderV2(address(reader2));
            r2 = 0;
        }
        this.deployStandProtector(ethereum, tokens, readers);
    }

    /// @dev Behind an external self-call, out of _stand: since Config gained native_wrapper (master ea0cb5ef) the
    ///      stand no longer compiles under via-IR as one function ("stack too deep").
    function deployStandProtector(bool ethereum, address[] calldata tokens, IProtocolReaderV2[] calldata readers)
        external
    {
        require(msg.sender == address(this), "self only");
        address[] memory all = new address[](tokens.length + 2);
        all[0] = weth;
        all[1] = usdc;
        for (uint256 i; i < tokens.length; i++) {
            all[i + 2] = tokens[i];
        }
        basket = _sortUnique(all);

        Config memory config = ethereum ? _ethereumConfig() : DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(mainToken);
        config.accumulated_decrease_limit = ACCUMULATED_LIMIT;
        config.action_balance_delta_limit = DELTA_LIMIT;
        config.action_balance_rounding_limit = ROUNDING_LIMIT;
        config.tokens = new TokenConfig[](basket.length);
        for (uint256 i; i < basket.length; i++) {
            config.tokens[i] = _tokenConfig(basket[i]);
        }
        config.protocol_readers = readers;
        config.contract_permissions = new bytes32[](readers.length);
        for (uint256 i; i < readers.length; i++) {
            config.contract_permissions[i] = bytes32(type(uint256).max);
        }
        config.native_wrapper = IERC20Extended(weth);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(usdc);
        config.action_lock_seconds = 1;
        config.aux_reader_index = 0;
        protector = new ProtectorV2(config);
    }

    /// @notice DeploymentConfigV2 has no Ethereum template: the Arbitrum one without the sequencer feed and CCTP, with
    ///         a TVL cap in USDC units.
    function _ethereumConfig() internal pure returns (Config memory config) {
        config.whitelist_enabled = false;
        config.accumulated_decrease_expiry_seconds = 1 days;
        config.max_mt_total_tvl = 1e15;
        config.hwm_fee = 1500;
        config.hwm_fee_proportion = 5000;
        config.exit_fee = 10;
        config.entry_fee = 0;
        config.regular_hwm_fee_cooldown_seconds = 30 days;
        config.sequencer_feed_address = IChainlinkAggregator(address(0));
        config.cctp_domain = 0;
        config.cctp_token_messenger = ICCTPTokenMessengerV2(address(0));
        config.cctp_message_transmitter = ICCTPMessageTransmitterV2(address(0));
    }

    function _ethFeeds() internal {
        _feed(ETH_WETH, ETH_ETH_USD_FEED, false);
        _feed(ETH_USDC, ETH_USDC_FEED, false);
        _feed(ETH_USDT, ETH_USDT_FEED, false);
        _feed(ETH_DAI, ETH_DAI_FEED, false);
        _feed(ETH_WBTC, ETH_BTC_FEED, false);
        _feed(ETH_CRVUSD, ETH_CRVUSD_FEED, false);
        _feed(ETH_CRV, ETH_CRV_FEED, false);
        _feed(ETH_CVX, ETH_CVX_FEED, false);
        _feed(ETH_STETH, ETH_STETH_FEED, false);
        _feed(ETH_LUSD, ETH_LUSD_FEED, false);
        _feed(ETH_FRAX, ETH_FRAX_FEED, false);
        _feed(ETH_PYUSD, ETH_PYUSD_FEED, false);
        _feed(ETH_RLUSD, ETH_RLUSD_FEED, false);
        _feed(ETH_DOLA, ETH_DOLA_FEED, false);
        _feed(ETH_SUSDE, ETH_SUSDE_FEED, false);
        _feed(ETH_WEETH, ETH_WEETH_ETH_FEED, true);
        _feed(ETH_YFI, ETH_YFI_FEED, false);
        _feed(ETH_CBBTC, ETH_CBBTC_FEED, false);
        _feed(ETH_LINK, ETH_LINK_FEED, false);
        _feed(ETH_TBTC, ETH_TBTC_FEED, false);
        _feed(ETH_USD1, ETH_USD1_FEED, false);
        // proxies: EURS has no own feed in RDD and tracks EUR; mStable mUSD has none and is a basket of USD coins
        _feed(ETH_EURS, ETH_EUR_FEED, false);
        _feed(ETH_MUSD, ETH_USDC_FEED, false);
        // proxies: pxETH and ETH+ are ETH liquid-staking/index tokens without an own feed in RDD; CJPY tracks JPY
        _feed(ETH_PXETH, ETH_ETH_USD_FEED, false);
        _feed(ETH_ETHPLUS, ETH_ETH_USD_FEED, false);
        _feed(ETH_CJPY, ETH_JPY_FEED, false);
        // proxy: stLINK (stake.link, rebasing 1:1 to staked LINK) has no feed in RDD; its listed pools take it through
        // aux (DECISIONS 104), here the basket prices it as LINK
        _feed(ETH_STLINK, ETH_LINK_FEED, false);
        // proxies: LP of a USD base pool has no feed; priced as USDC only so that a metapool refusal can not come from
        // an unpriced base LP coin
        _feed(ETH_3CRV, ETH_USDC_FEED, false);
        _feed(ETH_USD_RESERVES_LP, ETH_USDC_FEED, false);
    }

    function _arbFeeds() internal {
        _feed(ARB_WETH, ARB_ETH_USD_FEED, false);
        _feed(ARB_USDC, ARB_USDC_FEED, false);
        _feed(ARB_USDT, ARB_USDT_FEED, false);
        _feed(ARB_WBTC, ARB_WBTC_FEED, false);
        _feed(ARB_TBTC, ARB_TBTC_FEED, false);
        _feed(ARB_CRVUSD, ARB_CRVUSD_FEED, false);
        _feed(ARB_CRV, ARB_CRV_FEED, false);
        _feed(ARB_CVX, ARB_CVX_FEED, false);
        _feed(ARB_WSTETH, ARB_WSTETH_ETH_FEED, true);
        _feed(ARB_FRAX, ARB_FRAX_FEED, false);
        _feed(ARB_FRXETH, ARB_FRXETH_ETH_FEED, true);
        _feed(ARB_RSR, ARB_RSR_FEED, false);
        _feed(ARB_ARB, ARB_ARB_FEED, false);
        _feed(ARB_UNIETH, ARB_UNIETH_ETH_FEED, true);
        // proxies: bridged USDC.e is USDC; BRAt is a tokenized BRL; Overnight xUSD is a USD stablecoin without a feed
        _feed(ARB_USDC_E, ARB_USDC_FEED, false);
        _feed(ARB_XUSD, ARB_USDC_FEED, false);
        _feed(ARB_BRAT, ARB_BRL_FEED, false);
        // proxy: the FRAXBP LP, see the Ethereum base LPs
        _feed(ARB_FRAXBP_LP, ARB_USDC_FEED, false);
    }

    function _feed(address token, address priceFeed, bool ethDenominated) internal {
        feedOf[token] = priceFeed;
        ethFeed[token] = ethDenominated;
    }

    function _tokenConfig(address token) internal view returns (TokenConfig memory) {
        address priceFeed = feedOf[token];
        require(priceFeed != address(0), "no feed for basket token");
        return TokenConfig({
            token: IERC20Extended(token),
            token_decimals: IERC20Extended(token).decimals(),
            price_feed: IChainlinkAggregator(priceFeed),
            // a pinned block plus reward warps of up to two weeks: staleness is not what these tests check
            heartbeat_minutes: type(uint16).max,
            feed_decimals: IChainlinkAggregator(priceFeed).decimals(),
            is_usd_denominated: !ethFeed[token],
            is_synthetic: false
        });
    }

    /// @notice Sorted copy of `list` without duplicates and without address(0).
    function _sortUnique(address[] memory list) internal pure returns (address[] memory out) {
        for (uint256 i = 1; i < list.length; i++) {
            address key = list[i];
            uint256 j = i;
            while (j > 0 && list[j - 1] > key) {
                list[j] = list[j - 1];
                j--;
            }
            list[j] = key;
        }
        uint256 n;
        for (uint256 i; i < list.length; i++) {
            if (list[i] != address(0) && (i == 0 || list[i] != list[i - 1])) n++;
        }
        out = new address[](n);
        n = 0;
        for (uint256 i; i < list.length; i++) {
            if (list[i] != address(0) && (i == 0 || list[i] != list[i - 1])) out[n++] = list[i];
        }
    }

    // --- independent valuation ---

    /// @notice USD value (1e18) of `amount` of a basket token at its configured Chainlink feed.
    function _usd(address token, uint256 amount) internal view returns (uint256) {
        if (amount == 0) return 0;
        IChainlinkAggregator priceFeed = IChainlinkAggregator(feedOf[token]);
        require(address(priceFeed) != address(0), "no feed");
        (, int256 answer,,,) = priceFeed.latestRoundData();
        uint256 value = amount * uint256(answer) * 1e18 / 10 ** priceFeed.decimals();
        if (ethFeed[token]) {
            IChainlinkAggregator ethUsd = IChainlinkAggregator(feedOf[weth]);
            (, int256 ethAnswer,,,) = ethUsd.latestRoundData();
            value = value * uint256(ethAnswer) / 10 ** ethUsd.decimals();
        }
        return value / 10 ** IERC20Extended(token).decimals();
    }

    /// @notice NAV of the Protector in USD (1e18).
    function _navUsd() internal view returns (uint256) {
        int256 nav = protector.getMainTokenTotalBalance();
        require(nav >= 0, "negative NAV");
        return _usd(mainToken, uint256(nav));
    }

    /// @notice USD value of the Protector's own basket token balances, native ETH counted as WETH.
    function _heldUsd() internal view returns (uint256 total) {
        for (uint256 i; i < basket.length; i++) {
            uint256 amount = IERC20Extended(basket[i]).balanceOf(address(protector));
            if (basket[i] == weth) amount += address(protector).balance;
            total += _usd(basket[i], amount);
        }
    }

    /// @notice Calls `target` as the Protector itself, outside its batch, bubbling up a revert.
    function _callAsProtector(address target, bytes memory data) internal {
        vm.prank(address(protector));
        (bool ok, bytes memory ret) = target.call(data);
        if (!ok) {
            assembly {
                revert(add(ret, 32), mload(ret))
            }
        }
    }

    /// @notice What a balanced exit of all the Protector's LP of `p` pays it in basket tokens, in USD, measured on a
    ///         snapshot that is reverted afterwards.
    function _exitUsd(Pool memory p) internal returns (uint256 paid) {
        uint256 lp = _lpOf(p);
        if (lp == 0) return 0;
        uint256 snap = vm.snapshotState();
        uint256 before = _heldUsd();
        _callAsProtector(p.pool, _removeData(p, lp));
        paid = _heldUsd() - before;
        vm.revertToState(snap);
    }

    /// @notice What exiting all metapool LP into base LP and then all base LP pays the Protector (reverted snapshot).
    function _metaExitUsd(Pool memory base, Pool memory meta) internal returns (uint256 paid) {
        uint256 snap = vm.snapshotState();
        uint256 before = _heldUsd();
        if (_lpOf(meta) != 0) _callAsProtector(meta.pool, _removeData(meta, _lpOf(meta)));
        if (_lpOf(base) != 0) _callAsProtector(base.pool, _removeData(base, _lpOf(base)));
        paid = _heldUsd() - before;
        vm.revertToState(snap);
    }

    /// @notice NAV must be the held basket tokens plus what the positions pay on exit: not above the exit by more than
    ///         NAV_ABOVE_EXIT_LIMIT and not below it by more than NAV_BELOW_EXIT_LIMIT, each plus a cent of rounding.
    function _assertNav(string memory step, uint256 exitUsd) internal view {
        uint256 nav = _navUsd();
        uint256 held = _heldUsd();
        assertGe(nav + NAV_DUST_USD, held, string.concat(step, ": NAV below the held tokens"));
        uint256 positions = nav > held ? nav - held : 0;
        assertLe(
            positions,
            exitUsd + exitUsd * NAV_ABOVE_EXIT_LIMIT / 1e18 + NAV_DUST_USD,
            string.concat(step, ": NAV of the positions above their exit")
        );
        assertGe(
            positions + exitUsd * NAV_BELOW_EXIT_LIMIT / 1e18 + NAV_DUST_USD,
            exitUsd,
            string.concat(step, ": NAV of the positions below their exit")
        );
    }

    // --- batches ---

    function _action(uint8 slot, bytes memory data, address[] memory tokens, uint256[] memory amounts, uint256 value)
        internal
        view
        returns (ProtocolAction memory a)
    {
        IERC20Extended[] memory approved = new IERC20Extended[](tokens.length);
        for (uint256 i; i < tokens.length; i++) {
            approved[i] = IERC20Extended(tokens[i]);
        }
        a = ProtocolAction({
            reader_index: r2,
            contract_index: slot,
            approved_tokens: approved,
            approved_amounts: amounts,
            donation_mt_amount: 0,
            native_value: value,
            data: data,
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _plain(uint8 slot, bytes memory data) internal view returns (ProtocolAction memory) {
        return _action(slot, data, new address[](0), new uint256[](0), 0);
    }

    function _activation(uint8 slot, bytes memory payload) internal view returns (ProtocolAction memory a) {
        a = _activateContract(slot, payload);
        a.reader_index = r2;
    }

    /// @notice One action in a batch of the pilot.
    function _run(ProtocolAction memory a) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = a;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function _activate(uint8 slot, bytes memory payload) internal {
        _run(_activation(slot, payload));
    }

    /// @notice Activates `slot` unless its gate refuses `payload`; a refusal must be E_43 (reader data rejected), any
    ///         other revert fails the test.
    /// @return accepted True if the slot is now active.
    function _tryActivate(uint8 slot, bytes memory payload) internal returns (bool accepted) {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activation(slot, payload);
        vm.prank(PILOT);
        try protector.performMultipleActions(actions, new bytes(0)) {
            accepted = true;
        } catch Error(string memory reason) {
            assertEq(reason, "E_43", "activation refused for another reason");
        }
    }

    /// @notice Native unwrap of `amount` WETH through ProdReader1 NativeUnWrapLibrary.
    function _unwrap(uint256 amount) internal {
        _nativeBatch(abi.encodeWithSignature("withdraw(uint256)", amount), 0);
    }

    /// @notice Wraps all native ETH of the Protector back into WETH.
    function _wrapAll() internal {
        uint256 amount = address(protector).balance;
        if (amount != 0) _nativeBatch(abi.encodeWithSignature("deposit()"), amount);
    }

    function _nativeBatch(bytes memory data, uint256 value) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(NATIVE_SLOT, hex"00");
        actions[0].reader_index = r1;
        actions[1] = _plain(NATIVE_SLOT, data);
        actions[1].reader_index = r1;
        actions[1].native_value = value;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    // --- Curve pools: fixtures and the call shapes allowed by curveLibrary ---

    function _pool(address pool, address lp, address[] memory coins, bool dynamic)
        internal
        pure
        returns (Pool memory p)
    {
        p.pool = pool;
        p.lp = lp;
        p.coins = coins;
        p.dynamic = dynamic;
        p.nativeIndex = NO_NATIVE;
    }

    function _addData(Pool memory p, uint256[] memory amounts) internal pure returns (bytes memory) {
        if (p.dynamic) {
            if (p.withFlag) {
                return abi.encodeWithSignature("add_liquidity(uint256[],uint256,bool)", amounts, 0, p.flag);
            }
            return abi.encodeWithSignature("add_liquidity(uint256[],uint256)", amounts, 0);
        }
        if (amounts.length == 2) {
            uint256[2] memory a = [amounts[0], amounts[1]];
            if (p.withFlag) return abi.encodeWithSignature("add_liquidity(uint256[2],uint256,bool)", a, 0, p.flag);
            return abi.encodeWithSignature("add_liquidity(uint256[2],uint256)", a, 0);
        }
        if (amounts.length == 3) {
            uint256[3] memory a = [amounts[0], amounts[1], amounts[2]];
            if (p.withFlag) return abi.encodeWithSignature("add_liquidity(uint256[3],uint256,bool)", a, 0, p.flag);
            return abi.encodeWithSignature("add_liquidity(uint256[3],uint256)", a, 0);
        }
        uint256[4] memory b = [amounts[0], amounts[1], amounts[2], amounts[3]];
        if (p.withFlag) return abi.encodeWithSignature("add_liquidity(uint256[4],uint256,bool)", b, 0, p.flag);
        return abi.encodeWithSignature("add_liquidity(uint256[4],uint256)", b, 0);
    }

    function _removeData(Pool memory p, uint256 lp) internal pure returns (bytes memory) {
        uint256 n = p.coins.length;
        if (p.dynamic) {
            uint256[] memory mins = new uint256[](n);
            if (p.withFlag) {
                return abi.encodeWithSignature("remove_liquidity(uint256,uint256[],bool)", lp, mins, p.flag);
            }
            return abi.encodeWithSignature("remove_liquidity(uint256,uint256[])", lp, mins);
        }
        if (n == 2) {
            uint256[2] memory m;
            if (p.withFlag) return abi.encodeWithSignature("remove_liquidity(uint256,uint256[2],bool)", lp, m, p.flag);
            return abi.encodeWithSignature("remove_liquidity(uint256,uint256[2])", lp, m);
        }
        if (n == 3) {
            uint256[3] memory m;
            if (p.withFlag) return abi.encodeWithSignature("remove_liquidity(uint256,uint256[3],bool)", lp, m, p.flag);
            return abi.encodeWithSignature("remove_liquidity(uint256,uint256[3])", lp, m);
        }
        uint256[4] memory m4;
        if (p.withFlag) return abi.encodeWithSignature("remove_liquidity(uint256,uint256[4],bool)", lp, m4, p.flag);
        return abi.encodeWithSignature("remove_liquidity(uint256,uint256[4])", lp, m4);
    }

    /// @notice add_liquidity on the slot's pool approving every non-native coin with a non-zero amount; the native
    ///         coin's amount goes as the action's native value.
    function _addAction(uint8 slot, Pool memory p, uint256[] memory amounts)
        internal
        view
        returns (ProtocolAction memory)
    {
        uint256 value = p.nativeIndex == NO_NATIVE ? 0 : amounts[p.nativeIndex];
        uint256 count;
        for (uint256 i; i < amounts.length; i++) {
            if (amounts[i] != 0 && i != p.nativeIndex) count++;
        }
        address[] memory tokens = new address[](count);
        uint256[] memory approvals = new uint256[](count);
        count = 0;
        for (uint256 i; i < amounts.length; i++) {
            if (amounts[i] == 0 || i == p.nativeIndex) continue;
            tokens[count] = p.coins[i];
            approvals[count++] = amounts[i];
        }
        return _action(slot, _addData(p, amounts), tokens, approvals, value);
    }

    function _removeAction(uint8 slot, Pool memory p, uint256 lp) internal view returns (ProtocolAction memory) {
        return _plain(slot, _removeData(p, lp));
    }

    function _lpOf(Pool memory p) internal view returns (uint256) {
        return IERC20Extended(p.lp).balanceOf(address(protector));
    }

    /// @notice Sum of the Protector's allowances of the pool's coins to the pool.
    function _allowanceLeft(Pool memory p) internal view returns (uint256 total) {
        for (uint256 i; i < p.coins.length; i++) {
            if (p.coins[i] != address(0)) total += IERC20Extended(p.coins[i]).allowance(address(protector), p.pool);
        }
    }

    /// @notice Active-slot flags of ProdReader2.
    function _flags() internal view returns (bytes32) {
        return bytes32(protector.reader_data(protector.getProtocolReader(r2), type(uint8).max));
    }

    // --- lists and funding ---

    function _list(address a0, address a1) internal pure returns (address[] memory list) {
        list = new address[](2);
        (list[0], list[1]) = (a0, a1);
    }

    function _list(address a0, address a1, address a2) internal pure returns (address[] memory list) {
        list = new address[](3);
        (list[0], list[1], list[2]) = (a0, a1, a2);
    }

    function _list(address a0, address a1, address a2, address a3) internal pure returns (address[] memory list) {
        list = new address[](4);
        (list[0], list[1], list[2], list[3]) = (a0, a1, a2, a3);
    }

    function _list(address a0, address a1, address a2, address a3, address a4)
        internal
        pure
        returns (address[] memory list)
    {
        list = new address[](5);
        (list[0], list[1], list[2], list[3], list[4]) = (a0, a1, a2, a3, a4);
    }

    function _arr(uint256 a0, uint256 a1) internal pure returns (uint256[] memory a) {
        a = new uint256[](2);
        (a[0], a[1]) = (a0, a1);
    }

    function _arr(uint256 a0, uint256 a1, uint256 a2) internal pure returns (uint256[] memory a) {
        a = new uint256[](3);
        (a[0], a[1], a[2]) = (a0, a1, a2);
    }

    /// @notice Gives the Protector stETH minted through Lido (stETH balances are shares, deal can not write them).
    function _giveStEth(uint256 amount) internal {
        address minter = makeAddr("stETH minter");
        vm.deal(minter, amount);
        vm.startPrank(minter);
        ILido(ETH_STETH).submit{value: amount}(address(0));
        IERC20Extended(ETH_STETH).transfer(address(protector), IERC20Extended(ETH_STETH).balanceOf(minter));
        vm.stopPrank();
    }

    /// @notice Adds `amount` of a token to the Protector's balance.
    function _give(address token, uint256 amount) internal {
        deal(token, address(protector), IERC20Extended(token).balanceOf(address(protector)) + amount);
    }
}
