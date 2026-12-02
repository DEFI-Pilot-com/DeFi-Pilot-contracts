// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {stdError} from "forge-std/Test.sol";
import {
    ProtectorV2,
    ProtectorExtension,
    Config,
    TokenConfig,
    ActionType,
    AUX_RATE_SCALE
} from "../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {AuxRateReader} from "../../src/protocolReaders/AuxRateReader.sol";
import {MockProtectorTestBase, MainTokenKind, ProtectorParams} from "../helpers/MockProtectorTestBase.sol";
import {MockToken} from "../helpers/MockToken.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MockPriceFeed} from "../helpers/MockPriceFeed.sol";

contract AuxRateReaderMockTest is MockProtectorTestBase {
    uint8 internal constant ARB_AUX_INDEX = 0;
    uint8 internal constant CBBTC_AUX_INDEX = 1;
    uint16 internal constant AUX_HEARTBEAT_MINUTES = 60;
    uint256 internal constant NOW = 1_700_000_000;

    event AuxTokenConfigChanged(uint8 indexed aux_index);

    AuxRateReader internal auxReader;
    address internal AUX_ADMIN = makeAddr("auxAdmin");
    MockToken internal arb;
    MockPriceFeed internal arbUsdFeed;
    MockToken internal cbBtc;
    MockPriceFeed internal cbBtcEthFeed;

    function setUp() public {
        vm.warp(NOW);
        ProtectorParams memory params = ProtectorParams(MainTokenKind.USDC, 0, 0, 0, 0, 0, type(uint128).max);
        _deployTokens(params);
        auxReader = new AuxRateReader(AUX_ADMIN);
        arb = new MockToken("Arbitrum", "ARB", 18, false);
        arbUsdFeed = new MockPriceFeed(0.5e8, 8);
        cbBtc = new MockToken("Coinbase BTC", "cbBTC", 8, false);
        cbBtcEthFeed = new MockPriceFeed(20e18, 18);
        vm.startPrank(AUX_ADMIN);
        auxReader.addAuxToken(IERC20Extended(address(arb)), false, 18, true, 0.01e18, 100e18, _chain(arbUsdFeed));
        auxReader.addAuxToken(IERC20Extended(address(cbBtc)), false, 8, false, 1e18, 100e18, _chain(cbBtcEthFeed));
        vm.stopPrank();

        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(auxReader));
        Config memory config = _buildConfig(params, readers, new bytes32[](1));
        config.action_lock_seconds = 1;
        config.aux_reader_index = 1;
        protector = new ProtectorV2(config);
    }

    function test_Constructor_RejectsZeroAdmin() public {
        vm.expectRevert(bytes("ARR: zero admin"));
        new AuxRateReader(address(0));
    }

    function test_Constructor_SetsAdmin() public view {
        assertEq(auxReader.admin(), AUX_ADMIN);
    }

    function test_RegistrySetters_OnlyAdmin() public {
        AuxRateReader.AuxFeed[] memory feeds = _chain(arbUsdFeed);
        IERC20Extended token = _newToken(18);

        vm.startPrank(PILOT);
        vm.expectRevert(bytes("ARR: not admin"));
        auxReader.addAuxToken(token, false, 18, true, 1, 1e30, feeds);
        vm.expectRevert(bytes("ARR: not admin"));
        auxReader.setAuxTokenFeeds(ARB_AUX_INDEX, true, feeds);
        vm.expectRevert(bytes("ARR: not admin"));
        auxReader.setAuxTokenBounds(ARB_AUX_INDEX, 1, 2);
        vm.expectRevert(bytes("ARR: not admin"));
        auxReader.setAuxTokenEnabled(ARB_AUX_INDEX, false);
        vm.stopPrank();
    }

    function test_AddAuxToken_ListsEnabledTokenAtNextIndex() public {
        MockToken op = new MockToken("Optimism", "OP", 18, false);
        AuxRateReader.AuxFeed[] memory feeds = _chain(new MockPriceFeed(1e8, 8));

        vm.expectEmit(true, true, true, true, address(auxReader));
        emit AuxTokenConfigChanged(2);
        vm.prank(AUX_ADMIN);
        auxReader.addAuxToken(IERC20Extended(address(op)), false, 18, true, 0.1e18, 10e18, feeds);

        IERC20Extended[] memory listed = auxReader.getAuxTokens(bytes32(uint256(1) << 2), false);
        assertEq(listed.length, 3);
        assertEq(address(listed[2]), address(op));
        assertTrue(auxReader.checkReaderData(protector, 2, hex"00"));
    }

    function test_AddAuxToken_RejectsZeroToken() public {
        vm.prank(AUX_ADMIN);
        vm.expectRevert(bytes("ARR: bad token"));
        auxReader.addAuxToken(IERC20Extended(address(0)), true, 18, true, 0.01e18, 100e18, _chain(arbUsdFeed));
    }

    function test_AddAuxToken_RejectsAlreadyListedToken() public {
        vm.prank(AUX_ADMIN);
        vm.expectRevert(bytes("ARR: bad token"));
        auxReader.addAuxToken(IERC20Extended(address(arb)), false, 18, true, 0.01e18, 100e18, _chain(arbUsdFeed));
    }

    function test_AddAuxToken_RejectsDecimalsDifferentFromToken() public {
        MockToken op = new MockToken("Optimism", "OP", 18, false);

        vm.prank(AUX_ADMIN);
        vm.expectRevert(bytes("ARR: decimals"));
        auxReader.addAuxToken(IERC20Extended(address(op)), false, 6, true, 0.01e18, 100e18, _chain(arbUsdFeed));
    }

    function test_AddAuxToken_SyntheticTokenNeedsNoDecimals() public {
        IERC20Extended indexToken = IERC20Extended(makeAddr("gmxIndexToken"));

        vm.prank(AUX_ADMIN);
        auxReader.addAuxToken(indexToken, true, 30, true, 0.01e18, 100e18, _chain(arbUsdFeed));

        assertEq(address(auxReader.getAuxTokens(bytes32(uint256(1) << 2), true)[2]), address(indexToken));
        assertEq(address(auxReader.getAuxTokens(bytes32(uint256(1) << 2), false)[2]), address(0));
    }

    function test_AddAuxToken_RejectsZeroMinPrice() public {
        IERC20Extended token = _newToken(18);
        vm.prank(AUX_ADMIN);
        vm.expectRevert(bytes("ARR: bad bounds"));
        auxReader.addAuxToken(token, false, 18, true, 0, 100e18, _chain(arbUsdFeed));
    }

    function test_AddAuxToken_RejectsMinPriceAboveMaxPrice() public {
        IERC20Extended token = _newToken(18);
        vm.prank(AUX_ADMIN);
        vm.expectRevert(bytes("ARR: bad bounds"));
        auxReader.addAuxToken(token, false, 18, true, 0.5e18 + 1, 0.5e18, _chain(arbUsdFeed));
    }

    function test_AddAuxToken_AcceptsPriceExactlyOnEqualBounds() public {
        IERC20Extended token = _newToken(18);
        vm.prank(AUX_ADMIN);
        auxReader.addAuxToken(token, false, 18, true, 0.5e18, 0.5e18, _chain(arbUsdFeed));

        (uint256 minPrice, uint256 maxPrice) = auxReader.getAuxTokenBounds(2);
        assertEq(minPrice, 0.5e18);
        assertEq(maxPrice, 0.5e18);
    }

    function test_AddAuxToken_RejectsEmptyFeedChain() public {
        IERC20Extended token = _newToken(18);
        vm.prank(AUX_ADMIN);
        vm.expectRevert(bytes("ARR: no feeds"));
        auxReader.addAuxToken(token, false, 18, true, 0.01e18, 100e18, new AuxRateReader.AuxFeed[](0));
    }

    function test_AddAuxToken_RejectsStaleFeed() public {
        IERC20Extended token = _newToken(18);
        _setRound(arbUsdFeed, 0.5e8, NOW - uint256(AUX_HEARTBEAT_MINUTES) * 60);

        vm.prank(AUX_ADMIN);
        vm.expectRevert(bytes("ARR: bad price"));
        auxReader.addAuxToken(token, false, 18, true, 0.01e18, 100e18, _chain(arbUsdFeed));
    }

    function test_AddAuxToken_RejectsZeroHeartbeat() public {
        IERC20Extended token = _newToken(18);
        AuxRateReader.AuxFeed[] memory feeds = new AuxRateReader.AuxFeed[](1);
        feeds[0] = AuxRateReader.AuxFeed(IChainlinkAggregator(address(arbUsdFeed)), 0);

        vm.prank(AUX_ADMIN);
        vm.expectRevert(bytes("ARR: bad price"));
        auxReader.addAuxToken(token, false, 18, true, 0.01e18, 100e18, feeds);
    }

    function test_AddAuxToken_RejectsNonPositiveFeedPrice() public {
        IERC20Extended token = _newToken(18);
        MockPriceFeed zeroFeed = new MockPriceFeed(0, 8);
        MockPriceFeed negativeFeed = new MockPriceFeed(-1e8, 8);

        vm.startPrank(AUX_ADMIN);
        vm.expectRevert(bytes("ARR: bad price"));
        auxReader.addAuxToken(token, false, 18, true, 0.01e18, 100e18, _chain(zeroFeed));
        vm.expectRevert(bytes("ARR: bad price"));
        auxReader.addAuxToken(token, false, 18, true, 0.01e18, 100e18, _chain(negativeFeed));
        vm.stopPrank();
    }

    function test_AddAuxToken_RejectsPriceOutsideBounds() public {
        IERC20Extended token = _newToken(18);
        vm.startPrank(AUX_ADMIN);
        vm.expectRevert(bytes("ARR: out of bounds"));
        auxReader.addAuxToken(token, false, 18, true, 0.5e18 + 1, 100e18, _chain(arbUsdFeed));
        vm.expectRevert(bytes("ARR: out of bounds"));
        auxReader.addAuxToken(token, false, 18, true, 0.01e18, 0.5e18 - 1, _chain(arbUsdFeed));
        vm.stopPrank();
    }

    function test_AddAuxToken_BoundsAreInFeedChainDenomination() public {
        MockToken wbtc = new MockToken("Wrapped BTC", "WBTC", 8, false);

        vm.prank(AUX_ADMIN);
        vm.expectRevert(bytes("ARR: out of bounds"));
        auxReader.addAuxToken(
            IERC20Extended(address(wbtc)), false, 8, false, 30_000e18, 100_000e18, _chain(cbBtcEthFeed)
        );
    }

    function test_AddAuxToken_RejectsTokenPastMaxAuxTokens() public {
        vm.startPrank(AUX_ADMIN);
        for (uint256 i = 2; i < 255; i++) {
            auxReader.addAuxToken(
                IERC20Extended(address(uint160(0x10000 + i))), true, 18, true, 0.01e18, 100e18, _chain(arbUsdFeed)
            );
        }
        vm.expectRevert(bytes("ARR: too many tokens"));
        auxReader.addAuxToken(
            IERC20Extended(address(uint160(0x20000))), true, 18, true, 0.01e18, 100e18, _chain(arbUsdFeed)
        );
        vm.stopPrank();

        assertEq(auxReader.getAuxTokens(bytes32(0), true).length, 255);
    }

    function test_GetAuxTokenBounds_ReturnsBoundsInListingScale() public view {
        (uint256 minPrice, uint256 maxPrice) = auxReader.getAuxTokenBounds(CBBTC_AUX_INDEX);

        assertEq(minPrice, 1e18);
        assertEq(maxPrice, 100e18);
    }

    function test_SetAuxTokenFeeds_ReplacesTheWholeChain() public {
        MockPriceFeed ethUsdFeed = new MockPriceFeed(3000e8, 8);
        AuxRateReader.AuxFeed[] memory twoFeeds = new AuxRateReader.AuxFeed[](2);
        twoFeeds[0] = AuxRateReader.AuxFeed(IChainlinkAggregator(address(cbBtcEthFeed)), AUX_HEARTBEAT_MINUTES);
        twoFeeds[1] = AuxRateReader.AuxFeed(IChainlinkAggregator(address(ethUsdFeed)), AUX_HEARTBEAT_MINUTES);
        vm.startPrank(AUX_ADMIN);
        auxReader.setAuxTokenBounds(CBBTC_AUX_INDEX, 1e18, 100_000e18);
        auxReader.setAuxTokenFeeds(CBBTC_AUX_INDEX, true, twoFeeds);

        assertEq(auxReader.getAuxRate(protector, CBBTC_AUX_INDEX), 600 * AUX_RATE_SCALE, "20 ETH x 3000 USD");

        AuxRateReader.AuxFeed[] memory oneFeed = _chain(new MockPriceFeed(50_000e8, 8));
        vm.expectEmit(true, true, true, true, address(auxReader));
        emit AuxTokenConfigChanged(CBBTC_AUX_INDEX);
        auxReader.setAuxTokenFeeds(CBBTC_AUX_INDEX, true, oneFeed);
        vm.stopPrank();

        assertEq(auxReader.getAuxRate(protector, CBBTC_AUX_INDEX), 500 * AUX_RATE_SCALE, "old feeds dropped");
    }

    function test_SetAuxTokenFeeds_RejectsChainOutsideCurrentBounds() public {
        AuxRateReader.AuxFeed[] memory feeds = _chain(new MockPriceFeed(200e8, 8));

        vm.prank(AUX_ADMIN);
        vm.expectRevert(bytes("ARR: out of bounds"));
        auxReader.setAuxTokenFeeds(ARB_AUX_INDEX, true, feeds);

        assertEq(auxReader.getAuxRate(protector, ARB_AUX_INDEX), 5e32, "previous chain kept");
    }

    function test_SetAuxTokenFeeds_RevertsOnUnlistedIndex() public {
        vm.prank(AUX_ADMIN);
        vm.expectRevert(stdError.indexOOBError);
        auxReader.setAuxTokenFeeds(2, true, _chain(arbUsdFeed));
    }

    function test_SetAuxTokenBounds_AcceptsBoundsExcludingPriceThenRatesRevert() public {
        vm.expectEmit(true, true, true, true, address(auxReader));
        emit AuxTokenConfigChanged(ARB_AUX_INDEX);
        vm.prank(AUX_ADMIN);
        auxReader.setAuxTokenBounds(ARB_AUX_INDEX, 1e18, 2e18);

        (uint256 minPrice, uint256 maxPrice) = auxReader.getAuxTokenBounds(ARB_AUX_INDEX);
        assertEq(minPrice, 1e18);
        assertEq(maxPrice, 2e18);
        vm.expectRevert(bytes("ARR: out of bounds"));
        auxReader.getAuxRate(protector, ARB_AUX_INDEX);
        vm.expectRevert(bytes("ARR: out of bounds"));
        auxReader.getAuxRates(protector, bytes32(uint256(1)));
    }

    function test_SetAuxTokenBounds_RejectsBadBounds() public {
        vm.startPrank(AUX_ADMIN);
        vm.expectRevert(bytes("ARR: bad bounds"));
        auxReader.setAuxTokenBounds(ARB_AUX_INDEX, 0, 1e18);
        vm.expectRevert(bytes("ARR: bad bounds"));
        auxReader.setAuxTokenBounds(ARB_AUX_INDEX, 2e18, 1e18);
        vm.stopPrank();
    }

    function test_SetAuxTokenEnabled_OnlyBlocksNewActivations() public {
        vm.expectEmit(true, true, true, true, address(auxReader));
        emit AuxTokenConfigChanged(ARB_AUX_INDEX);
        vm.prank(AUX_ADMIN);
        auxReader.setAuxTokenEnabled(ARB_AUX_INDEX, false);

        assertFalse(auxReader.checkReaderData(protector, ARB_AUX_INDEX, hex"00"));
        assertEq(address(auxReader.getAuxTokens(bytes32(uint256(1)), false)[0]), address(arb));
        assertEq(auxReader.getAuxRate(protector, ARB_AUX_INDEX), 5e32);

        vm.prank(AUX_ADMIN);
        auxReader.setAuxTokenEnabled(ARB_AUX_INDEX, true);
        assertTrue(auxReader.checkReaderData(protector, ARB_AUX_INDEX, hex"00"));
    }

    function test_GetLibraryInfo_DescribesWholeIndexRange() public view {
        string[] memory info = auxReader.getLibraryInfo();

        assertEq(info.length, 1);
        assertEq(info[0], "0-254 AuxRateReader (aux token rates, no actions)");
    }

    function test_GetAuxTokens_ReturnsOnlyActiveIndexes() public view {
        IERC20Extended[] memory none = auxReader.getAuxTokens(bytes32(0), true);
        IERC20Extended[] memory second = auxReader.getAuxTokens(bytes32(uint256(1) << CBBTC_AUX_INDEX), false);
        IERC20Extended[] memory all = auxReader.getAuxTokens(bytes32(type(uint256).max), false);

        assertEq(none.length, 2);
        assertEq(address(none[0]), address(0));
        assertEq(address(none[1]), address(0));
        assertEq(address(second[0]), address(0));
        assertEq(address(second[1]), address(cbBtc));
        assertEq(all.length, 2, "flag bits past the registry are ignored");
        assertEq(address(all[0]), address(arb));
        assertEq(address(all[1]), address(cbBtc));
    }

    function test_GetAuxRate_UsdTokenInUsdMainToken() public view {
        // 0.5 USD per ARB = 0.5e6 USDC units per 1e18 ARB units
        assertEq(auxReader.getAuxRate(protector, ARB_AUX_INDEX), 5e32);
    }

    function test_GetAuxRate_EthTokenInUsdMainTokenBridgesThroughWeth() public view {
        // 20 ETH x 3000 USD = 60 000 USDC = 60 000e6 units per 1e8 cbBTC units
        assertEq(auxReader.getAuxRate(protector, CBBTC_AUX_INDEX), 600 * AUX_RATE_SCALE);
    }

    function test_GetAuxRate_FollowsMainTokenPrice() public {
        usdcFeed.setAnswer(0.5e8);

        assertEq(auxReader.getAuxRate(protector, ARB_AUX_INDEX), 1e33, "USDC at 0.5 USD doubles the rate");
    }

    function test_GetAuxRate_MultiFeedChainWithMixedFeedDecimals() public {
        IERC20Extended token = _newToken(18);
        MockPriceFeed tokenEthFeed = new MockPriceFeed(0.05e18, 18);
        MockPriceFeed ethUsdFeed = new MockPriceFeed(3000e8, 8);
        AuxRateReader.AuxFeed[] memory feeds = new AuxRateReader.AuxFeed[](2);
        feeds[0] = AuxRateReader.AuxFeed(IChainlinkAggregator(address(tokenEthFeed)), AUX_HEARTBEAT_MINUTES);
        feeds[1] = AuxRateReader.AuxFeed(IChainlinkAggregator(address(ethUsdFeed)), AUX_HEARTBEAT_MINUTES);

        vm.prank(AUX_ADMIN);
        auxReader.addAuxToken(token, false, 18, true, 100e18, 200e18, feeds);

        // 0.05 ETH x 3000 USD = 150 USD = 150e6 USDC units per 1e18 token units
        assertEq(auxReader.getAuxRate(protector, 2), 1.5e35);
    }

    function test_GetAuxRate_UsdTokenInEthDenominatedMainToken() public {
        ProtectorV2 stEthProtector = _deployStEthMainProtector(new MockPriceFeed(1e18, 18));

        // 0.5 USD / 3000 USD per ETH, stETH = 1 ETH: stETH wei per ARB wei = 1 / 6000
        assertEq(auxReader.getAuxRate(stEthProtector, ARB_AUX_INDEX), AUX_RATE_SCALE / 6000);
    }

    function test_GetAuxRate_EthTokenInEthDenominatedMainTokenSkipsWethFeed() public {
        ProtectorV2 stEthProtector = _deployStEthMainProtector(new MockPriceFeed(0.5e18, 18));
        _setRound(wethFeed, 3000e8, 1);

        // 20 ETH per cbBTC, stETH = 0.5 ETH: 40e18 stETH wei per 1e8 cbBTC units
        assertEq(auxReader.getAuxRate(stEthProtector, CBBTC_AUX_INDEX), 4e11 * AUX_RATE_SCALE);
    }

    function test_GetAuxRate_EthTokenOnBnbChainBridgesThroughEthNotWrappedNative() public {
        MockToken wbnb = new MockToken("Wrapped BNB", "WBNB", 18, false);
        MockPriceFeed bnbUsdFeed = new MockPriceFeed(600e8, 8);
        MockToken wstEth = new MockToken("Wrapped stETH", "wstETH", 18, false);
        AuxRateReader.AuxFeed[] memory feeds = _chain(new MockPriceFeed(1.2e18, 18));
        vm.prank(AUX_ADMIN);
        auxReader.addAuxToken(IERC20Extended(address(wstEth)), false, 18, false, 1e18, 2e18, feeds);
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(auxReader));
        Config memory config =
            _buildConfig(ProtectorParams(MainTokenKind.USDC, 0, 0, 0, 0, 0, 0), readers, new bytes32[](1));
        config.action_lock_seconds = 1;
        config.aux_reader_index = 1;
        config.native_wrapper = IERC20Extended(address(wbnb));
        TokenConfig[] memory tokens = new TokenConfig[](3);
        tokens[0] = config.tokens[0];
        tokens[1] = config.tokens[1];
        tokens[2] = _buildTokenConfig(wbnb, bnbUsdFeed);
        for (uint256 i = 2; i > 0 && tokens[i].token < tokens[i - 1].token; i--) {
            (tokens[i], tokens[i - 1]) = (tokens[i - 1], tokens[i]);
        }
        config.tokens = tokens;
        ProtectorV2 bnbProtector = new ProtectorV2(config);

        // Owner rule 56: native via WBNB, ETH-denominated feeds via ETH/USD. 1.2 ETH x 3000 USD = 3600 USD per wstETH
        assertEq(auxReader.getAuxRate(bnbProtector, 2), 3.6e36, "D-VW-6: priced through BNB/USD instead of ETH/USD");
    }

    function test_GetAuxRate_UnknownIndexIsZero() public view {
        assertEq(auxReader.getAuxRate(protector, 2), 0);
        assertEq(auxReader.getAuxRate(protector, type(uint8).max), 0);
    }

    function test_GetAuxRate_RevertsWhenRateRoundsToZero() public {
        vm.prank(AUX_ADMIN);
        auxReader.addAuxToken(IERC20Extended(makeAddr("dust")), true, 60, true, 0.01e18, 100e18, _chain(arbUsdFeed));

        vm.expectRevert(bytes("ARR: no price"));
        auxReader.getAuxRate(protector, 2);
    }

    function test_GetAuxRates_ReturnsRoundedToZeroRateAsZero() public {
        vm.prank(AUX_ADMIN);
        auxReader.addAuxToken(IERC20Extended(makeAddr("dust")), true, 60, true, 0.01e18, 100e18, _chain(arbUsdFeed));

        (uint8[] memory indexes, uint256[] memory rates) = auxReader.getAuxRates(protector, bytes32(uint256(1) << 2));

        assertEq(indexes.length, 1);
        assertEq(indexes[0], 2);
        assertEq(rates[0], 0);
    }

    function test_GetAuxRates_ReturnsActiveIndexesAscending() public view {
        (uint8[] memory indexes, uint256[] memory rates) = auxReader.getAuxRates(protector, bytes32(type(uint256).max));

        assertEq(indexes.length, 2);
        assertEq(indexes[0], ARB_AUX_INDEX);
        assertEq(indexes[1], CBBTC_AUX_INDEX);
        assertEq(rates[0], 5e32);
        assertEq(rates[1], 600 * AUX_RATE_SCALE);
    }

    function test_GetAuxRates_ReadsMainTokenAndWethFeedsOncePerCall() public {
        MockToken wbtc = new MockToken("Wrapped BTC", "WBTC", 8, false);
        AuxRateReader.AuxFeed[] memory feeds = _chain(new MockPriceFeed(19e18, 18));
        vm.prank(AUX_ADMIN);
        auxReader.addAuxToken(IERC20Extended(address(wbtc)), false, 8, false, 1e18, 100e18, feeds);
        bytes memory latestRound = abi.encodeWithSelector(IChainlinkAggregator.latestRoundData.selector);

        vm.expectCall(address(usdcFeed), latestRound, 1);
        vm.expectCall(address(wethFeed), latestRound, 1);
        (, uint256[] memory rates) = auxReader.getAuxRates(protector, bytes32(uint256(0x7)));

        assertEq(rates[1], 600 * AUX_RATE_SCALE);
        assertEq(rates[2], 570 * AUX_RATE_SCALE, "19 ETH x 3000 USD per 1e8 units");
    }

    function test_GetAuxRates_EmptyForNoActiveIndex() public view {
        (uint8[] memory indexes, uint256[] memory rates) = auxReader.getAuxRates(protector, bytes32(0));

        assertEq(indexes.length, 0);
        assertEq(rates.length, 0);
    }

    function test_GetAuxRates_BadFeedOfInactiveTokenIsIgnored() public {
        _setRound(cbBtcEthFeed, 20e18, 1);

        (uint8[] memory indexes, uint256[] memory rates) = auxReader.getAuxRates(protector, bytes32(uint256(1)));

        assertEq(indexes.length, 1);
        assertEq(rates[0], 5e32);
    }

    function test_GetAuxRates_RevertsOnStaleFeedOfActiveToken() public {
        _setRound(cbBtcEthFeed, 20e18, NOW - uint256(AUX_HEARTBEAT_MINUTES) * 60 - 1);

        vm.expectRevert(bytes("ARR: bad price"));
        auxReader.getAuxRates(protector, bytes32(uint256(3)));
    }

    function test_GetAuxRates_RevertsOnPriceOutsideBounds() public {
        arbUsdFeed.setAnswer(100e8 + 1);

        vm.expectRevert(bytes("ARR: out of bounds"));
        auxReader.getAuxRates(protector, bytes32(uint256(1)));
    }

    function test_GetAuxRate_RevertsOnNonPositiveFeedPrice() public {
        arbUsdFeed.setAnswer(-1);

        vm.expectRevert(bytes("ARR: bad price"));
        auxReader.getAuxRate(protector, ARB_AUX_INDEX);
    }

    function test_GetAuxRate_RevertsOnStaleMainTokenFeed() public {
        _setRound(usdcFeed, 1e8, NOW - uint256(type(uint16).max) * 60);

        vm.expectRevert(bytes("ARR: bad price"));
        auxReader.getAuxRate(protector, ARB_AUX_INDEX);
    }

    function test_GetAuxRate_RevertsOnStaleWethFeedWhenBridging() public {
        _setRound(wethFeed, 3000e8, NOW - uint256(type(uint16).max) * 60);

        assertEq(auxReader.getAuxRate(protector, ARB_AUX_INDEX), 5e32, "no bridge, WETH feed not needed");
        vm.expectRevert(bytes("ARR: bad price"));
        auxReader.getAuxRate(protector, CBBTC_AUX_INDEX);
    }

    function test_GetAuxRate_FreshnessBoundaryMatchesProtector() public {
        IERC20Extended token = _newToken(18);
        vm.prank(AUX_ADMIN);
        AuxRateReader.AuxFeed[] memory feeds = _chainWithHeartbeat(wethFeed, type(uint16).max);
        auxReader.addAuxToken(token, false, 18, true, 1e18, 1e6 * 1e18, feeds);
        uint8 wethIndex = protector.WETH_INDEX();
        uint256 heartbeatSeconds = uint256(type(uint16).max) * 60;

        _setRound(wethFeed, 3000e8, NOW - heartbeatSeconds + 1);
        assertEq(auxReader.getAuxRate(protector, 2), 3000 * AUX_RATE_SCALE / 1e12);
        assertEq(protector.getMainTokenValue(wethIndex, 1e18), 3000e6);

        _setRound(wethFeed, 3000e8, NOW - heartbeatSeconds);
        vm.expectRevert(bytes("ARR: bad price"));
        auxReader.getAuxRate(protector, 2);
        vm.expectRevert(bytes("E_61"));
        protector.getMainTokenValue(wethIndex, 1e18);
    }

    function test_CheckReaderData_AcceptsOnlySingleZeroByteForEnabledNonBasketToken() public view {
        assertTrue(auxReader.checkReaderData(protector, ARB_AUX_INDEX, hex"00"));
        assertFalse(auxReader.checkReaderData(protector, ARB_AUX_INDEX, ""));
        assertFalse(auxReader.checkReaderData(protector, ARB_AUX_INDEX, hex"01"));
        assertFalse(auxReader.checkReaderData(protector, ARB_AUX_INDEX, hex"0000"));
        assertFalse(auxReader.checkReaderData(protector, 2, hex"00"));
    }

    function test_CheckReaderData_RejectsBasketToken() public {
        vm.prank(AUX_ADMIN);
        auxReader.addAuxToken(IERC20Extended(address(weth)), false, 18, true, 1e18, 1e6 * 1e18, _chain(wethFeed));

        assertFalse(auxReader.checkReaderData(protector, 2, hex"00"));
    }

    function test_CheckReaderData_RejectsSyntheticBasketToken() public {
        IERC20Extended indexToken = IERC20Extended(makeAddr("gmxIndexToken"));
        vm.prank(AUX_ADMIN);
        auxReader.addAuxToken(indexToken, true, 18, true, 0.01e18, 100e18, _chain(arbUsdFeed));
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(auxReader));
        Config memory config =
            _buildConfig(ProtectorParams(MainTokenKind.USDC, 0, 0, 0, 0, 0, 0), readers, new bytes32[](1));
        config.action_lock_seconds = 1;
        config.aux_reader_index = 1;
        TokenConfig[] memory tokens = new TokenConfig[](3);
        tokens[0] = config.tokens[0];
        tokens[1] = config.tokens[1];
        tokens[2] =
            TokenConfig(indexToken, 18, IChainlinkAggregator(address(arbUsdFeed)), type(uint16).max, 8, true, true);
        for (uint256 i = 2; i > 0 && tokens[i].token < tokens[i - 1].token; i--) {
            (tokens[i], tokens[i - 1]) = (tokens[i - 1], tokens[i]);
        }
        config.tokens = tokens;
        ProtectorV2 syntheticProtector = new ProtectorV2(config);

        assertFalse(auxReader.checkReaderData(syntheticProtector, 2, hex"00"));
        assertTrue(auxReader.checkReaderData(syntheticProtector, ARB_AUX_INDEX, hex"00"));
    }

    /// @dev Master 97f6f90f: the registry answers only for a Protector that uses it as its aux reader.
    function test_CheckReaderData_RejectsAProtectorWhoseAuxReaderIsAnother() public {
        ProtectorV2 otherProtector = _deployWithReaderButNotAsAux();

        assertFalse(auxReader.checkReaderData(otherProtector, ARB_AUX_INDEX, hex"00"));
        assertTrue(auxReader.checkReaderData(protector, ARB_AUX_INDEX, hex"00"));
    }

    function test_GetTokenBalances_RevertsForAProtectorWhoseAuxReaderIsAnother() public {
        ProtectorV2 otherProtector = _deployWithReaderButNotAsAux();
        arb.mint(address(otherProtector), 7e18);

        vm.expectRevert(bytes("ARR: not aux reader"));
        auxReader.getTokenBalances(otherProtector, bytes32(uint256(1)));
    }

    function test_GetActionType_AllowsNoActions() public view {
        (ActionType bySelector, address selectorCallee, address selectorReceiver) =
            auxReader.getActionTypeBySelector(protector, ARB_AUX_INDEX, IERC20.transfer.selector);
        (ActionType byCalldata, address calldataCallee, address calldataReceiver) =
            auxReader.getActionTypeByCalldata(protector, ARB_AUX_INDEX, abi.encodeCall(IERC20.transfer, (PILOT, 1)));

        assertEq(uint8(bySelector), uint8(ActionType.NOT_ALLOWED));
        assertEq(selectorCallee, address(0));
        assertEq(selectorReceiver, address(0));
        assertEq(uint8(byCalldata), uint8(ActionType.NOT_ALLOWED));
        assertEq(calldataCallee, address(0));
        assertEq(calldataReceiver, address(0));
    }

    function test_GetTokenBalances_ReportsHeldActiveNonSyntheticTokens() public {
        IERC20Extended indexToken = IERC20Extended(makeAddr("gmxIndexToken"));
        vm.prank(AUX_ADMIN);
        auxReader.addAuxToken(indexToken, true, 18, true, 0.01e18, 100e18, _chain(arbUsdFeed));
        MockToken op = new MockToken("Optimism", "OP", 18, false);
        vm.prank(AUX_ADMIN);
        auxReader.addAuxToken(IERC20Extended(address(op)), false, 18, true, 0.01e18, 100e18, _chain(arbUsdFeed));
        arb.mint(address(protector), 7e18);
        op.mint(address(protector), 3e18);

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            auxReader.getTokenBalances(protector, bytes32(uint256(0x7)));

        assertEq(tokens.length, 1, "zero cbBTC, synthetic and inactive OP are not reported");
        assertEq(amounts.length, 1);
        assertEq(isDebt.length, 1);
        assertEq(address(tokens[0]), address(arb));
        assertEq(amounts[0], 7e18);
        assertFalse(isDebt[0]);
    }

    function test_GetTokenBalances_FullListIsNotTrimmed() public {
        arb.mint(address(protector), 1);
        cbBtc.mint(address(protector), 2);

        (IERC20Extended[] memory tokens, uint256[] memory amounts,) =
            auxReader.getTokenBalances(protector, bytes32(uint256(0x3)));

        assertEq(tokens.length, 2);
        assertEq(address(tokens[1]), address(cbBtc));
        assertEq(amounts[1], 2);
    }

    function _deployStEthMainProtector(MockPriceFeed stEthEthFeed) internal returns (ProtectorV2 stEthProtector) {
        mainToken = new MockToken("Lido stETH", "stETH", 18, false);
        mainTokenFeed = stEthEthFeed;
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(auxReader));
        Config memory config =
            _buildConfig(ProtectorParams(MainTokenKind.WBTC, 0, 0, 0, 0, 0, 0), readers, new bytes32[](1));
        config.action_lock_seconds = 1;
        config.aux_reader_index = 1;
        for (uint256 i = 0; i < config.tokens.length; i++) {
            if (config.tokens[i].token != IERC20Extended(address(mainToken))) continue;
            config.tokens[i].feed_decimals = 18;
            config.tokens[i].is_usd_denominated = false;
        }
        stEthProtector = new ProtectorV2(config);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(stEthProtector))).toggleActiveState("");
    }

    /// The registry is a reader of the Protector, but aux_reader_index is zero: AUX_READER is address(0).
    function _deployWithReaderButNotAsAux() internal returns (ProtectorV2 otherProtector) {
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(auxReader));
        Config memory config =
            _buildConfig(ProtectorParams(MainTokenKind.USDC, 0, 0, 0, 0, 0, 0), readers, new bytes32[](1));
        config.action_lock_seconds = 1;
        otherProtector = new ProtectorV2(config);
        assertEq(otherProtector.AUX_READER(), address(0));
    }

    function _newToken(uint8 decimals) internal returns (IERC20Extended) {
        return IERC20Extended(address(new MockToken("Token", "TKN", decimals, false)));
    }

    function _chain(MockPriceFeed feed) internal pure returns (AuxRateReader.AuxFeed[] memory feeds) {
        return _chainWithHeartbeat(feed, AUX_HEARTBEAT_MINUTES);
    }

    function _chainWithHeartbeat(MockPriceFeed feed, uint16 heartbeatMinutes)
        internal
        pure
        returns (AuxRateReader.AuxFeed[] memory feeds)
    {
        feeds = new AuxRateReader.AuxFeed[](1);
        feeds[0] = AuxRateReader.AuxFeed(IChainlinkAggregator(address(feed)), heartbeatMinutes);
    }

    function _setRound(MockPriceFeed feed, int256 answer, uint256 updatedAt) internal {
        vm.mockCall(
            address(feed),
            abi.encodeWithSelector(IChainlinkAggregator.latestRoundData.selector),
            abi.encode(uint80(7), answer, updatedAt, updatedAt, uint80(7))
        );
    }
}
