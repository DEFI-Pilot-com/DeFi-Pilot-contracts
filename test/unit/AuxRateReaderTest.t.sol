// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Config, ProtectorV2, ProtocolAction, TokenConfig, AUX_RATE_SCALE} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {AuxRateReader} from "../../src/protocolReaders/AuxRateReader.sol";
import {MockERC20ExtendedTest} from "./ProtectorV2Test.t.sol";

contract AuxRateReaderTest is Test {
    address internal constant SUSDS = 0x5875eEE11Cf8398102FdAd704C9E96607675467a;
    address internal constant SUSDS_USDS_FEED = 0x906B24a339b848369B24Dc9Ed368b947fB9693bf;
    address internal constant USDS_USD_FEED = 0x2330aaE3bca5F05169d5f4597964D44522F62930;
    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant CBBTC = 0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf;
    address internal constant CBBTC_FEED = 0x07DA0E54543a844a80ABE69c8A12F22B3aA59f9D;

    uint8 internal constant READER_INDEX = 0;
    uint8 internal constant SUSDS_AUX_INDEX = 0;
    uint8 internal constant CBBTC_AUX_INDEX = 1;

    address internal PILOT = makeAddr("pilot");
    address internal PLATFORM = makeAddr("platform");
    address internal ADMIN = makeAddr("admin");

    AuxRateReader internal reader;
    ProtectorV2 internal protector;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_BASE_URL"));

        reader = new AuxRateReader(ADMIN);

        AuxRateReader.AuxFeed[] memory susdsFeeds = new AuxRateReader.AuxFeed[](2);
        susdsFeeds[0] = AuxRateReader.AuxFeed({
            feed: IChainlinkAggregator(SUSDS_USDS_FEED),
            heartbeat_minutes: 1440
        });
        susdsFeeds[1] = AuxRateReader.AuxFeed({
            feed: IChainlinkAggregator(USDS_USD_FEED),
            heartbeat_minutes: 1440
        });
        vm.prank(ADMIN);
        reader.addAuxToken(IERC20Extended(SUSDS), false, 18, true, 0.5e18, 5e18, susdsFeeds);

        AuxRateReader.AuxFeed[] memory cbbtcFeeds = new AuxRateReader.AuxFeed[](1);
        cbbtcFeeds[0] = AuxRateReader.AuxFeed({
            feed: IChainlinkAggregator(CBBTC_FEED),
            heartbeat_minutes: 1440
        });
        vm.prank(ADMIN);
        reader.addAuxToken(IERC20Extended(CBBTC), false, 8, true, 1_000e18, 1_000_000e18, cbbtcFeeds);

        protector = new ProtectorV2(_buildConfig(address(reader)));
    }

    function test_GetAuxRates_MatchesFeedChain() external view {
        (uint8[] memory indexes, uint256[] memory rates) = reader.getAuxRates(protector, bytes32(uint256(1)));

        assertEq(rates.length, 1);
        assertEq(uint256(indexes[0]), uint256(SUSDS_AUX_INDEX));
        assertEq(rates[0], _expectedRate());
    }

    function test_GetAuxRate_RateIsWethWeiPerSusdsWei() external view {
        uint256 rate = reader.getAuxRate(protector, SUSDS_AUX_INDEX);

        uint256 wethPerWholeSusds = Math.mulDiv(rate, 10 ** 18, AUX_RATE_SCALE);
        assertGt(wethPerWholeSusds, 1e12);
        assertLt(wethPerWholeSusds, 1e17);
    }

    function test_GetTokenBalances_ReportsRawAmountForAuxToken() external {
        uint256 susdsAmount = 1000 * 10 ** 18;
        deal(SUSDS, address(protector), susdsAmount);

        (IERC20Extended[] memory tokens, uint256[] memory amounts,) =
            reader.getTokenBalances(protector, bytes32(uint256(1)));

        assertEq(amounts.length, 1);
        assertEq(address(tokens[0]), SUSDS);
        assertEq(amounts[0], susdsAmount);
    }

    function test_GetMainTokenTotalBalance_ScalesEightDecimalAuxToken() external {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(CBBTC_AUX_INDEX), hex"00"),
            relative_amount_slot_indexes: new bytes(0)
        });
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        int256 before = protector.getMainTokenTotalBalance();

        uint256 cbbtcAmount = 3 * 10 ** 8;
        deal(CBBTC, address(protector), cbbtcAmount);

        (, int256 pBtc,,,) = IChainlinkAggregator(CBBTC_FEED).latestRoundData();
        TokenConfig memory weth = protector.getToken(protector.MAIN_TOKEN_INDEX());
        (, int256 pWeth,,,) = weth.price_feed.latestRoundData();

        uint256 rate = Math.mulDiv(AUX_RATE_SCALE, uint256(pBtc), 10 ** IChainlinkAggregator(CBBTC_FEED).decimals());
        rate = Math.mulDiv(
            rate,
            10 ** (uint256(weth.price_feed.decimals()) + uint256(weth.token_decimals)),
            uint256(pWeth) * 10 ** uint256(8)
        );

        uint256 gained = uint256(protector.getMainTokenTotalBalance() - before);
        assertEq(gained, Math.mulDiv(cbbtcAmount, rate, AUX_RATE_SCALE));
        assertGt(gained, 3 * 10e18);
        assertLt(gained, 3 * 200e18);
    }

    function test_GetTokenBalances_EmptyWhenNoAuxBalance() external view {
        (, uint256[] memory amounts,) = reader.getTokenBalances(protector, bytes32(uint256(1)));
        assertEq(amounts.length, 0);
    }

    function test_GetMainTokenTotalBalance_IncludesAuxToken() external {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(SUSDS_AUX_INDEX), hex"00"),
            relative_amount_slot_indexes: new bytes(0)
        });
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        int256 before = protector.getMainTokenTotalBalance();

        uint256 susdsAmount = 1000 * 10 ** 18;
        deal(SUSDS, address(protector), susdsAmount);

        int256 afterDeal = protector.getMainTokenTotalBalance();
        assertEq(afterDeal - before, int256(Math.mulDiv(susdsAmount, _expectedRate(), AUX_RATE_SCALE)));
    }

    function test_GetAuxRate_ZeroBeforeReaderDataActivation() external view {
        assertEq(protector.getAuxRate(SUSDS_AUX_INDEX), 0);
    }

    function test_GetAuxRate_FallsBackToReaderOutsideTransaction() external {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(SUSDS_AUX_INDEX), hex"00"),
            relative_amount_slot_indexes: new bytes(0)
        });
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(protector.getAuxRate(SUSDS_AUX_INDEX), _expectedRate());
    }

    function test_LoadAuxRates_PinsRateForTheWholeTransaction() external {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(SUSDS_AUX_INDEX), hex"00"),
            relative_amount_slot_indexes: new bytes(0)
        });
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        uint256 pinned = _expectedRate();

        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        (, int256 answer,, uint256 updatedAt, uint80 round) =
            IChainlinkAggregator(SUSDS_USDS_FEED).latestRoundData();
        vm.mockCall(
            SUSDS_USDS_FEED,
            abi.encodeWithSelector(IChainlinkAggregator.latestRoundData.selector),
            abi.encode(round, answer * 2, updatedAt, updatedAt, round)
        );

        assertEq(protector.getAuxRate(SUSDS_AUX_INDEX), pinned, "transient rate must survive a feed move");
        assertGt(reader.getAuxRate(protector, SUSDS_AUX_INDEX), pinned, "reader itself follows the feed");
    }

    function test_GetAuxRates_RevertsOnStaleFeed() external {
        (, int256 answer,,, uint80 round) = IChainlinkAggregator(SUSDS_USDS_FEED).latestRoundData();
        uint256 staleAt = block.timestamp - 1441 minutes;
        vm.mockCall(
            SUSDS_USDS_FEED,
            abi.encodeWithSelector(IChainlinkAggregator.latestRoundData.selector),
            abi.encode(round, answer, staleAt, staleAt, round)
        );

        vm.expectRevert(bytes("ARR: bad price"));
        reader.getAuxRates(protector, bytes32(uint256(1)));
    }

    function test_Constructor_RejectsAuxReaderIndexPastReaderList() external {
        Config memory config = _buildConfig(address(reader));
        config.aux_reader_index = 2;

        vm.expectRevert(bytes("E_18"));
        new ProtectorV2(config);
    }

    function test_GetAuxRate_ZeroWhenAuxReaderDisabled() external {
        Config memory config = _buildConfig(address(reader));
        config.aux_reader_index = 0;
        ProtectorV2 plain = new ProtectorV2(config);

        assertEq(plain.getAuxRate(SUSDS_AUX_INDEX), 0);
        assertEq(plain.getAuxTokensInfo(false).length, 0);
    }

    function test_GetAuxRate_ThreeFeedChain() external {
        IChainlinkAggregator[3] memory feeds = [
            IChainlinkAggregator(SUSDS_USDS_FEED),
            IChainlinkAggregator(USDS_USD_FEED),
            IChainlinkAggregator(SUSDS_USDS_FEED)
        ];

        AuxRateReader threeFeedReader = new AuxRateReader(ADMIN);
        AuxRateReader.AuxFeed[] memory auxFeeds = new AuxRateReader.AuxFeed[](3);
        for (uint256 i = 0; i < feeds.length; i++) {
            auxFeeds[i] = AuxRateReader.AuxFeed({feed: feeds[i], heartbeat_minutes: 1440});
        }
        vm.prank(ADMIN);
        threeFeedReader.addAuxToken(IERC20Extended(SUSDS), false, 18, true, 0.5e18, 5e18, auxFeeds);

        uint256 expected = AUX_RATE_SCALE;
        for (uint256 i = 0; i < feeds.length; i++) {
            (, int256 answer,,,) = feeds[i].latestRoundData();
            expected = Math.mulDiv(expected, uint256(answer), 10 ** feeds[i].decimals());
        }
        TokenConfig memory weth = protector.getToken(protector.MAIN_TOKEN_INDEX());
        (, int256 pWeth,,,) = weth.price_feed.latestRoundData();
        expected = Math.mulDiv(
            expected,
            10 ** (uint256(weth.price_feed.decimals()) + uint256(weth.token_decimals)),
            uint256(pWeth) * 10 ** uint256(18)
        );

        assertEq(threeFeedReader.getAuxRate(protector, SUSDS_AUX_INDEX), expected);
    }

    function test_AddAuxToken_AppendsAtNextIndex() external {
        MockERC20ExtendedTest extraToken = new MockERC20ExtendedTest("Extra", "EXTRA", 18);
        AuxRateReader.AuxFeed[] memory feeds = new AuxRateReader.AuxFeed[](1);
        feeds[0] = AuxRateReader.AuxFeed({
            feed: IChainlinkAggregator(USDS_USD_FEED),
            heartbeat_minutes: 1440
        });

        vm.prank(ADMIN);
        reader.addAuxToken(IERC20Extended(address(extraToken)), false, 18, true, 0.1e18, 10e18, feeds);

        IERC20Extended[] memory listed = reader.getAuxTokens(bytes32(uint256(1) << 2), false);
        assertEq(listed.length, 3);
        assertEq(address(listed[0]), address(0));
        assertEq(address(listed[1]), address(0));
        assertEq(address(listed[2]), address(extraToken));

        (, int256 usdsPrice,,,) = IChainlinkAggregator(USDS_USD_FEED).latestRoundData();
        TokenConfig memory weth = protector.getToken(protector.MAIN_TOKEN_INDEX());
        (, int256 pWeth,,,) = weth.price_feed.latestRoundData();
        uint256 expected =
            Math.mulDiv(AUX_RATE_SCALE, uint256(usdsPrice), 10 ** IChainlinkAggregator(USDS_USD_FEED).decimals());
        expected = Math.mulDiv(
            expected,
            10 ** (uint256(weth.price_feed.decimals()) + uint256(weth.token_decimals)),
            uint256(pWeth) * 10 ** uint256(extraToken.decimals())
        );
        assertEq(reader.getAuxRate(protector, 2), expected);
    }

    function test_SetAuxTokenFeeds_RepricesToken() external {
        AuxRateReader.AuxFeed[] memory feeds = new AuxRateReader.AuxFeed[](1);
        feeds[0] = AuxRateReader.AuxFeed({
            feed: IChainlinkAggregator(USDS_USD_FEED),
            heartbeat_minutes: 1440
        });

        vm.prank(ADMIN);
        reader.setAuxTokenFeeds(SUSDS_AUX_INDEX, true, feeds);

        (, int256 usdsPrice,,,) = IChainlinkAggregator(USDS_USD_FEED).latestRoundData();
        TokenConfig memory weth = protector.getToken(protector.MAIN_TOKEN_INDEX());
        (, int256 pWeth,,,) = weth.price_feed.latestRoundData();
        uint256 expected =
            Math.mulDiv(AUX_RATE_SCALE, uint256(usdsPrice), 10 ** IChainlinkAggregator(USDS_USD_FEED).decimals());
        expected = Math.mulDiv(
            expected,
            10 ** (uint256(weth.price_feed.decimals()) + uint256(weth.token_decimals)),
            uint256(pWeth) * 10 ** uint256(18)
        );

        assertEq(reader.getAuxRate(protector, SUSDS_AUX_INDEX), expected);
    }

    function test_SetAuxTokenEnabled_DisabledTokenKeepsBeingPricedAndBlocksActivation() external {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(SUSDS_AUX_INDEX), hex"00"),
            relative_amount_slot_indexes: new bytes(0)
        });
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        int256 beforeDeal = protector.getMainTokenTotalBalance();
        uint256 susdsAmount = 1000 * 10 ** 18;
        deal(SUSDS, address(protector), susdsAmount);

        vm.prank(ADMIN);
        reader.setAuxTokenEnabled(SUSDS_AUX_INDEX, false);

        assertEq(
            protector.getMainTokenTotalBalance() - beforeDeal,
            int256(Math.mulDiv(susdsAmount, _expectedRate(), AUX_RATE_SCALE))
        );
        assertEq(reader.getAuxRate(protector, SUSDS_AUX_INDEX), _expectedRate());
        (, uint256[] memory rates) = reader.getAuxRates(protector, bytes32(uint256(1)));
        assertEq(rates.length, 1);
        assertEq(rates[0], _expectedRate());
        assertFalse(reader.checkReaderData(protector, SUSDS_AUX_INDEX, hex"00"));

        vm.prank(ADMIN);
        reader.setAuxTokenEnabled(SUSDS_AUX_INDEX, true);
        assertTrue(reader.checkReaderData(protector, SUSDS_AUX_INDEX, hex"00"));
        assertEq(reader.getAuxRate(protector, SUSDS_AUX_INDEX), _expectedRate());
    }

    function _expectedRate() internal view returns (uint256 rate) {
        (, int256 p1,,,) = IChainlinkAggregator(SUSDS_USDS_FEED).latestRoundData();
        (, int256 p2,,,) = IChainlinkAggregator(USDS_USD_FEED).latestRoundData();
        TokenConfig memory weth = protector.getToken(protector.MAIN_TOKEN_INDEX());
        (, int256 pWeth,,,) = weth.price_feed.latestRoundData();

        rate = Math.mulDiv(AUX_RATE_SCALE, uint256(p1), 10 ** IChainlinkAggregator(SUSDS_USDS_FEED).decimals());
        rate = Math.mulDiv(rate, uint256(p2), 10 ** IChainlinkAggregator(USDS_USD_FEED).decimals());
        rate = Math.mulDiv(
            rate,
            10 ** (uint256(weth.price_feed.decimals()) + uint256(weth.token_decimals)),
            uint256(pWeth) * 10 ** uint256(18)
        );
    }

    function _buildConfig(address auxReader) internal view returns (Config memory config) {
        config = DeploymentConfigV2.getBaseMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(auxReader);
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.aux_reader_index = 1;
        config.action_lock_seconds = 1;
    }
}
