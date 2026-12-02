// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ICurveMetaRegistry} from "../../src/interfaces/curve/ICurveMetaRegistry.sol";
import {ProdReader2} from "../../src/protocolReaders/ProdReader2.sol";
import {AuxRateReader} from "../../src/protocolReaders/AuxRateReader.sol";

contract CurveAuxTokenTest is Test {
    // pinned blocks of the fork tests (27.10.2026); Base: the block of the fork group's research calls
    uint256 internal constant ETH_BLOCK = 26_286_000;
    uint256 internal constant BASE_BLOCK = 53_173_000;

    address internal constant BASE_WETH = 0x4200000000000000000000000000000000000006;
    address internal constant BASE_EURC = 0x60a3E35Cc302bFA44Cb288Bc5a4F316Fdb1adb42;
    address internal constant BASE_USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address internal constant BASE_WETH_FEED = 0x71041dddad3595F9CEd3DcCFBe3D1F4b0a16Bb70;
    address internal constant BASE_EURC_FEED = 0x9867186e52d2F1C2c565CDA6E747101Fa56501e0;
    address internal constant BASE_USD_FEED = 0x7e860098F58bBFC8648a4311b374B1D669a2bc6B;
    address internal constant BASE_EURC_USDC_POOL = 0x1C53971800C111a32B7889177C56E3488cfe0BE0;

    address internal constant ETH_WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;
    address internal constant ETH_USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address internal constant ETH_WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address internal constant ETH_USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;
    address internal constant ETH_WBTC_FEED = 0xF4030086522a5bEEa4988F8cA5B36dbC97BeE88c;
    address internal constant ETH_USDC_FEED = 0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6;
    address internal constant ETH_WETH_FEED = 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419;
    address internal constant ETH_USDT_FEED = 0x3E7d1eAB13ad0104d2750B8863b489D65364e32D;
    address internal constant ETH_TRICRYPTO2_POOL = 0xD51a44d3FaE010294C616388b506AcdA1bfAAE46;
    // PayPool PYUSD/USDC, item 7 of the Ethereum list in curve-whitelist-final-2026-11-06.md; PYUSD/USD feed:
    // reference-data-directory.vercel.app/feeds-mainnet.json (Chainlink RDD)
    address internal constant ETH_PAYPOOL = 0x383E6b4437b59fff47B619CBA855CA29342A8559;
    address internal constant ETH_PYUSD = 0x6c3ea9036406852006290770BEdFcAbA0e23A0e8;
    address internal constant ETH_PYUSD_FEED = 0x8f1dF6D7F2db73eECE86a18b4381F4707b918FB1;

    address internal BASE_CURVE_META_REGISTRY = ProtocolAddressesConfig.getBaseMainnetConfig().curveMetaRegistry;
    address internal ETH_CURVE_META_REGISTRY = ProtocolAddressesConfig.getEthereumMainnetConfig().curveMetaRegistry;
    address internal BASE_CURVE_STABLESWAP_NG_FACTORY =
        ProtocolAddressesConfig.getBaseMainnetConfig().curveStableswapNgFactory;
    address internal ETH_CURVE_STABLESWAP_NG_FACTORY =
        ProtocolAddressesConfig.getEthereumMainnetConfig().curveStableswapNgFactory;

    uint8 internal constant CURVE_POOL_INDEX = 9;
    uint8 internal constant AUX_TOKEN_INDEX = 0;

    address internal PILOT = makeAddr("pilot");
    address internal PLATFORM = makeAddr("platform");
    address internal ADMIN = makeAddr("admin");

    ProdReader2 internal reader;
    AuxRateReader internal auxReader;

    /// @dev The stableswap coin in aux, on a listed pool: until 02963106 this ran on Base EURC/USDC, which the empty
    ///      Base list now refuses (test_CheckReaderData_BaseCurvePoolRefused).
    function test_GetTokenBalances_StableswapPyusdInAux_MatchesBasket() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ETHEREUM_URL"), ETH_BLOCK);
        _deployReaders(ETH_CURVE_META_REGISTRY, ETH_CURVE_STABLESWAP_NG_FACTORY);

        AuxRateReader.AuxFeed[] memory pyusdFeeds = new AuxRateReader.AuxFeed[](1);
        pyusdFeeds[0] = AuxRateReader.AuxFeed({feed: IChainlinkAggregator(ETH_PYUSD_FEED), heartbeat_minutes: 1440});
        vm.prank(ADMIN);
        auxReader.addAuxToken(IERC20Extended(ETH_PYUSD), false, 6, true, 0.1e18, 10e18, pyusdFeeds);

        Config memory basketConfig = _ethereumConfig();
        basketConfig.tokens = new TokenConfig[](3);
        basketConfig.tokens[0] = _tokenConfig(ETH_PYUSD, ETH_PYUSD_FEED);
        basketConfig.tokens[1] = _tokenConfig(ETH_USDC, ETH_USDC_FEED);
        basketConfig.tokens[2] = _tokenConfig(ETH_WETH, ETH_WETH_FEED);
        ProtectorV2 basketProtector = new ProtectorV2(_withReaders(basketConfig, false));

        Config memory auxConfig = _ethereumConfig();
        auxConfig.tokens = new TokenConfig[](2);
        auxConfig.tokens[0] = _tokenConfig(ETH_USDC, ETH_USDC_FEED);
        auxConfig.tokens[1] = _tokenConfig(ETH_WETH, ETH_WETH_FEED);
        ProtectorV2 auxProtector = new ProtectorV2(_withReaders(auxConfig, true));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = ProtocolAction({
            reader_index: 0,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(CURVE_POOL_INDEX), abi.encode(ETH_PAYPOOL)),
            relative_amount_slot_indexes: new bytes(0)
        });
        vm.prank(PILOT);
        basketProtector.performMultipleActions(actions, new bytes(0));

        bool readerFirst = address(reader) < address(auxReader);
        actions = new ProtocolAction[](2);
        actions[0] = ProtocolAction({
            reader_index: readerFirst ? 1 : 0,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(AUX_TOKEN_INDEX), hex"00"),
            relative_amount_slot_indexes: new bytes(0)
        });
        actions[1] = ProtocolAction({
            reader_index: readerFirst ? 0 : 1,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(CURVE_POOL_INDEX), abi.encode(ETH_PAYPOOL)),
            relative_amount_slot_indexes: new bytes(0)
        });
        vm.prank(PILOT);
        auxProtector.performMultipleActions(actions, new bytes(0));

        deal(ETH_PAYPOOL, address(basketProtector), 1_000e18);
        deal(ETH_PAYPOOL, address(auxProtector), 1_000e18);

        (IERC20Extended[] memory basketTokens, uint256[] memory basketAmounts,) = reader.getTokenBalances(
            basketProtector, bytes32(basketProtector.reader_data(IProtocolReaderV2(address(reader)), type(uint8).max))
        );
        (IERC20Extended[] memory auxTokens, uint256[] memory auxAmounts,) = reader.getTokenBalances(
            auxProtector, bytes32(auxProtector.reader_data(IProtocolReaderV2(address(reader)), type(uint8).max))
        );

        assertGt(_amountOf(basketTokens, basketAmounts, ETH_PYUSD), 0);
        assertGt(_amountOf(basketTokens, basketAmounts, ETH_USDC), 0);
        assertApproxEqRel(
            _amountOf(auxTokens, auxAmounts, ETH_PYUSD), _amountOf(basketTokens, basketAmounts, ETH_PYUSD), 1e12
        );
        assertApproxEqRel(
            _amountOf(auxTokens, auxAmounts, ETH_USDC), _amountOf(basketTokens, basketAmounts, ETH_USDC), 1e12
        );
    }

    /// @dev BREAKING_CHANGES 2026-11-06: chains other than Ethereum, Arbitrum and Robinhood list no Curve pool.
    function test_CheckReaderData_BaseCurvePoolRefused() external {
        vm.createSelectFork(vm.envString("ALCHEMY_BASE_URL"), BASE_BLOCK);
        _deployReaders(BASE_CURVE_META_REGISTRY, BASE_CURVE_STABLESWAP_NG_FACTORY);
        Config memory config = DeploymentConfigV2.getBaseMainnetConfig();
        config.main_token = IERC20Extended(BASE_WETH);
        config.native_wrapper = IERC20Extended(BASE_WETH);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(BASE_USDC);
        config.tokens = new TokenConfig[](3);
        config.tokens[0] = _tokenConfig(BASE_WETH, BASE_WETH_FEED);
        config.tokens[1] = _tokenConfig(BASE_EURC, BASE_EURC_FEED);
        config.tokens[2] = _tokenConfig(BASE_USDC, BASE_USD_FEED);
        ProtectorV2 baseProtector = new ProtectorV2(_withReaders(config, false));
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = ProtocolAction({
            reader_index: 0,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(CURVE_POOL_INDEX), abi.encode(BASE_EURC_USDC_POOL)),
            relative_amount_slot_indexes: new bytes(0)
        });

        assertFalse(reader.checkReaderData(baseProtector, CURVE_POOL_INDEX, abi.encode(BASE_EURC_USDC_POOL)));
        vm.expectRevert(bytes("E_43"));
        vm.prank(PILOT);
        baseProtector.performMultipleActions(actions, new bytes(0));
    }

    function test_GetTokenBalances_CryptoswapWbtcInAux_MatchesBasket() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ETHEREUM_URL"), ETH_BLOCK);
        _deployReaders(ETH_CURVE_META_REGISTRY, ETH_CURVE_STABLESWAP_NG_FACTORY);

        AuxRateReader.AuxFeed[] memory wbtcFeeds = new AuxRateReader.AuxFeed[](1);
        wbtcFeeds[0] = AuxRateReader.AuxFeed({feed: IChainlinkAggregator(ETH_WBTC_FEED), heartbeat_minutes: 1440});
        vm.prank(ADMIN);
        auxReader.addAuxToken(IERC20Extended(ETH_WBTC), false, 8, true, 1_000e18, 1_000_000e18, wbtcFeeds);

        Config memory basketConfig = _ethereumConfig();
        basketConfig.tokens = new TokenConfig[](4);
        basketConfig.tokens[0] = _tokenConfig(ETH_WBTC, ETH_WBTC_FEED);
        basketConfig.tokens[1] = _tokenConfig(ETH_USDC, ETH_USDC_FEED);
        basketConfig.tokens[2] = _tokenConfig(ETH_WETH, ETH_WETH_FEED);
        basketConfig.tokens[3] = _tokenConfig(ETH_USDT, ETH_USDT_FEED);
        ProtectorV2 basketProtector = new ProtectorV2(_withReaders(basketConfig, false));

        Config memory auxConfig = _ethereumConfig();
        auxConfig.tokens = new TokenConfig[](3);
        auxConfig.tokens[0] = _tokenConfig(ETH_USDC, ETH_USDC_FEED);
        auxConfig.tokens[1] = _tokenConfig(ETH_WETH, ETH_WETH_FEED);
        auxConfig.tokens[2] = _tokenConfig(ETH_USDT, ETH_USDT_FEED);
        ProtectorV2 auxProtector = new ProtectorV2(_withReaders(auxConfig, true));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = ProtocolAction({
            reader_index: 0,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(CURVE_POOL_INDEX), abi.encode(ETH_TRICRYPTO2_POOL)),
            relative_amount_slot_indexes: new bytes(0)
        });
        vm.prank(PILOT);
        basketProtector.performMultipleActions(actions, new bytes(0));

        bool readerFirst = address(reader) < address(auxReader);
        actions = new ProtocolAction[](2);
        actions[0] = ProtocolAction({
            reader_index: readerFirst ? 1 : 0,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(AUX_TOKEN_INDEX), hex"00"),
            relative_amount_slot_indexes: new bytes(0)
        });
        actions[1] = ProtocolAction({
            reader_index: readerFirst ? 0 : 1,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(CURVE_POOL_INDEX), abi.encode(ETH_TRICRYPTO2_POOL)),
            relative_amount_slot_indexes: new bytes(0)
        });
        vm.prank(PILOT);
        auxProtector.performMultipleActions(actions, new bytes(0));

        address lpToken = ICurveMetaRegistry(ETH_CURVE_META_REGISTRY).get_lp_token(ETH_TRICRYPTO2_POOL);
        deal(lpToken, address(basketProtector), 10e18);
        deal(lpToken, address(auxProtector), 10e18);

        (IERC20Extended[] memory basketTokens, uint256[] memory basketAmounts,) = reader.getTokenBalances(
            basketProtector, bytes32(basketProtector.reader_data(IProtocolReaderV2(address(reader)), type(uint8).max))
        );
        (IERC20Extended[] memory auxTokens, uint256[] memory auxAmounts,) = reader.getTokenBalances(
            auxProtector, bytes32(auxProtector.reader_data(IProtocolReaderV2(address(reader)), type(uint8).max))
        );

        assertGt(_amountOf(basketTokens, basketAmounts, ETH_WBTC), 0);
        assertApproxEqRel(
            _amountOf(auxTokens, auxAmounts, ETH_WBTC), _amountOf(basketTokens, basketAmounts, ETH_WBTC), 1e12
        );
        assertApproxEqRel(
            _amountOf(auxTokens, auxAmounts, ETH_WETH), _amountOf(basketTokens, basketAmounts, ETH_WETH), 1e12
        );
        assertApproxEqRel(
            _amountOf(auxTokens, auxAmounts, ETH_USDT), _amountOf(basketTokens, basketAmounts, ETH_USDT), 1e12
        );
    }

    function _deployReaders(address curveMetaRegistry, address curveStableswapNgFactory) internal {
        reader = new ProdReader2(
            curveMetaRegistry,
            curveStableswapNgFactory,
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
        auxReader = new AuxRateReader(ADMIN);
    }

    function _withReaders(Config memory config, bool withAux) internal view returns (Config memory) {
        config.action_lock_seconds = 1;
        config.pilot = PILOT;
        config.platform = PLATFORM;
        if (!withAux) {
            config.protocol_readers = new IProtocolReaderV2[](1);
            config.protocol_readers[0] = IProtocolReaderV2(address(reader));
            config.contract_permissions = new bytes32[](1);
            config.contract_permissions[0] = bytes32(type(uint256).max);
            return config;
        }

        bool readerFirst = address(reader) < address(auxReader);
        config.protocol_readers = new IProtocolReaderV2[](2);
        config.protocol_readers[0] = IProtocolReaderV2(readerFirst ? address(reader) : address(auxReader));
        config.protocol_readers[1] = IProtocolReaderV2(readerFirst ? address(auxReader) : address(reader));
        config.contract_permissions = new bytes32[](2);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.contract_permissions[1] = bytes32(type(uint256).max);
        config.aux_reader_index = readerFirst ? 2 : 1;
        return config;
    }

    function _ethereumConfig() internal pure returns (Config memory config) {
        config.main_token = IERC20Extended(ETH_WETH);
        config.native_wrapper = IERC20Extended(ETH_WETH);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(ETH_USDC);
        config.accumulated_decrease_expiry_seconds = 1 days;
        config.max_mt_total_tvl = 100000 ether;
        config.hwm_fee = 1500;
        config.hwm_fee_proportion = 5000;
        config.exit_fee = 10;
        config.regular_hwm_fee_cooldown_seconds = 30 days;
        config.accumulated_decrease_limit = 5e16;
        config.action_balance_delta_limit = 5e16;
        config.action_balance_rounding_limit = 1e15;
    }

    function _tokenConfig(address token, address priceFeed) internal view returns (TokenConfig memory) {
        return TokenConfig({
            token: IERC20Extended(token),
            token_decimals: IERC20Extended(token).decimals(),
            price_feed: IChainlinkAggregator(priceFeed),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(priceFeed).decimals(),
            is_usd_denominated: true,
            is_synthetic: false
        });
    }

    function _amountOf(IERC20Extended[] memory tokens, uint256[] memory amounts, address token)
        internal
        pure
        returns (uint256)
    {
        for (uint256 i = 0; i < tokens.length; i++) {
            if (address(tokens[i]) == token) return amounts[i];
        }
        revert("token not reported");
    }
}
