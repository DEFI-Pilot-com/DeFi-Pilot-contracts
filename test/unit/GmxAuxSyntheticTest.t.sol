// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ProdReader2} from "../../src/protocolReaders/ProdReader2.sol";
import {AuxRateReader} from "../../src/protocolReaders/AuxRateReader.sol";

contract GmxAuxSyntheticTest is Test {
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant WBTC = 0x2f2a2543B76A4166549F7aaB2e75Bef0aefC5B0f;
    address internal constant BTC = 0x47904963fc8b2340414262125aF798B9655E58Cd;
    uint8 internal constant BTC_SYNTHETIC_DECIMALS = 8;

    address internal constant WETH_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant USDC_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant WBTC_FEED = 0xd0C7101eACbB49F3deCcCc166d238410D6D46d57;
    address internal constant BTC_FEED = 0xd0e9220a422bA14676DC34042f5f70c6fbc3F7AF;

    address internal constant GMX_BTC_USD_MARKET = 0x47c031236e19d024b42f8AE6780E44A573170703;
    uint8 internal constant GMX_BTC_USD_MARKET_INDEX = 226;
    uint8 internal constant BTC_AUX_INDEX = 0;

    address internal PILOT = makeAddr("pilot");
    address internal PLATFORM = makeAddr("platform");
    address internal ADMIN = makeAddr("admin");

    ProdReader2 internal reader;
    AuxRateReader internal auxReader;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"));

        reader = _deployBalanceReader();

        auxReader = new AuxRateReader(ADMIN);
        AuxRateReader.AuxFeed[] memory btcFeeds = new AuxRateReader.AuxFeed[](1);
        btcFeeds[0] = AuxRateReader.AuxFeed({
            feed: IChainlinkAggregator(BTC_FEED),
            heartbeat_minutes: 1440
        });
        vm.prank(ADMIN);
        auxReader.addAuxToken(IERC20Extended(BTC), true, BTC_SYNTHETIC_DECIMALS, true, 1_000e18, 1_000_000e18, btcFeeds);
    }

    function test_GetTokenBalances_GMX_BTCUSD_SyntheticIndexInAux_MatchesBasket() external {
        uint256 gmBalance = 10 * 1e18;

        ProtectorV2 basketProtector = new ProtectorV2(_buildConfig(true));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = ProtocolAction({
            reader_index: 0,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(GMX_BTC_USD_MARKET_INDEX), abi.encode(GMX_BTC_USD_MARKET)),
            relative_amount_slot_indexes: new bytes(0)
        });
        vm.prank(PILOT);
        basketProtector.performMultipleActions(actions, new bytes(0));
        deal(GMX_BTC_USD_MARKET, address(basketProtector), gmBalance);

        ProtectorV2 auxProtector = new ProtectorV2(_buildConfig(false));
        bool readerFirst = address(reader) < address(auxReader);
        uint8 gmxReaderIndex = readerFirst ? 0 : 1;
        uint8 auxReaderIndex = readerFirst ? 1 : 0;

        actions = new ProtocolAction[](2);
        actions[0] = ProtocolAction({
            reader_index: auxReaderIndex,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(BTC_AUX_INDEX), hex"00"),
            relative_amount_slot_indexes: new bytes(0)
        });
        actions[1] = ProtocolAction({
            reader_index: gmxReaderIndex,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(GMX_BTC_USD_MARKET_INDEX), abi.encode(GMX_BTC_USD_MARKET)),
            relative_amount_slot_indexes: new bytes(0)
        });
        vm.prank(PILOT);
        auxProtector.performMultipleActions(actions, new bytes(0));
        deal(GMX_BTC_USD_MARKET, address(auxProtector), gmBalance);

        bytes32 btcFlag = bytes32(uint256(1) << BTC_AUX_INDEX);
        assertEq(address(auxReader.getAuxTokens(btcFlag, false)[BTC_AUX_INDEX]), address(0));
        assertEq(address(auxReader.getAuxTokens(btcFlag, true)[BTC_AUX_INDEX]), BTC);
        assertEq(address(auxProtector.getAuxTokensInfo(false)[BTC_AUX_INDEX]), address(0));
        assertEq(address(auxProtector.getAuxTokensInfo(true)[BTC_AUX_INDEX]), BTC);

        bytes32 basketFlags = bytes32(basketProtector.reader_data(IProtocolReaderV2(address(reader)), type(uint8).max));
        (IERC20Extended[] memory basketTokens, uint256[] memory basketAmounts,) =
            reader.getTokenBalances(basketProtector, basketFlags);

        bytes32 auxFlags = bytes32(auxProtector.reader_data(IProtocolReaderV2(address(reader)), type(uint8).max));
        (IERC20Extended[] memory auxTokens, uint256[] memory auxAmounts,) =
            reader.getTokenBalances(auxProtector, auxFlags);

        uint256 basketWeth = _amountOf(basketTokens, basketAmounts, WETH);
        assertGt(basketWeth, 0);
        assertApproxEqRel(_amountOf(auxTokens, auxAmounts, WETH), basketWeth, 1e12);
    }

    function _deployBalanceReader() internal returns (ProdReader2) {
        ProtocolAddressesConfig.Dev1ReaderConfig memory config =
            ProtocolAddressesConfig.getArbitrumMainnetConfig();

        return new ProdReader2(
            config.curveMetaRegistry,
            config.curveStableswapNgFactory,
            config.convexMetaRegistry,
            config.convexBooster,
            config.stakeDaoMetaRegistry,
            config.stakeDaoAccountant,
            config.pendleRouter,
            config.pendleOracle,
            config.pendleMarketFactory,
            config.pendleMarketFactoryV3,
            config.pendleMarketFactoryV4,
            config.pendleMarketFactoryV5,
            config.pendleMarketFactoryV6,
            address(0),
            config.fluidLendingResolver,
            config.fluidVaultResolver,
            address(0),
            address(0),
            address(0),
            config.gmxDataStore,
            config.gmxReader,
            config.gmxRouter,
            config.gmxApprovalRouter
        );
    }

    function _buildConfig(bool btcInBasket) internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(WETH);
        config.native_wrapper = IERC20Extended(WETH);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(USDC);

        if (btcInBasket) {
            config.tokens = new TokenConfig[](4);
            config.tokens[0] = _tokenConfig(WBTC, WBTC_FEED, false);
            config.tokens[1] = _tokenConfig(BTC, BTC_FEED, true);
            config.tokens[2] = _tokenConfig(WETH, WETH_FEED, false);
            config.tokens[3] = _tokenConfig(USDC, USDC_FEED, false);

            config.protocol_readers = new IProtocolReaderV2[](1);
            config.protocol_readers[0] = IProtocolReaderV2(address(reader));
            config.contract_permissions = new bytes32[](1);
            config.contract_permissions[0] = bytes32(type(uint256).max);
            return config;
        }

        config.tokens = new TokenConfig[](3);
        config.tokens[0] = _tokenConfig(WBTC, WBTC_FEED, false);
        config.tokens[1] = _tokenConfig(WETH, WETH_FEED, false);
        config.tokens[2] = _tokenConfig(USDC, USDC_FEED, false);

        bool readerFirst = address(reader) < address(auxReader);
        config.protocol_readers = new IProtocolReaderV2[](2);
        config.protocol_readers[0] = IProtocolReaderV2(readerFirst ? address(reader) : address(auxReader));
        config.protocol_readers[1] = IProtocolReaderV2(readerFirst ? address(auxReader) : address(reader));
        config.contract_permissions = new bytes32[](2);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.contract_permissions[1] = bytes32(type(uint256).max);
        config.aux_reader_index = readerFirst ? 2 : 1;
    }

    function _tokenConfig(address token, address priceFeed, bool isSynthetic)
        internal
        view
        returns (TokenConfig memory)
    {
        return TokenConfig({
            token: IERC20Extended(token),
            token_decimals: isSynthetic ? BTC_SYNTHETIC_DECIMALS : IERC20Extended(token).decimals(),
            price_feed: IChainlinkAggregator(priceFeed),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(priceFeed).decimals(),
            is_usd_denominated: true,
            is_synthetic: isSynthetic
        });
    }

    function _amountOf(IERC20Extended[] memory tokens, uint256[] memory amounts, address token)
        internal pure returns (uint256)
    {
        for (uint256 i = 0; i < tokens.length; i++) if (address(tokens[i]) == token) return amounts[i];
        revert("token not reported");
    }
}
