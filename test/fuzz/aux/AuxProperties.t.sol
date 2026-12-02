// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ProtectorV2, ProtectorExtension, ProtocolAction, Config} from "../../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {AuxRateReader} from "../../../src/protocolReaders/AuxRateReader.sol";
import {MockProtectorTestBase, MainTokenKind, ProtectorParams} from "../../helpers/MockProtectorTestBase.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";

contract AuxProperties is MockProtectorTestBase {
    uint8 internal constant ARB_AUX_INDEX = 0;
    uint8 internal constant CBBTC_AUX_INDEX = 1;
    uint8 internal constant WETH_AUX_INDEX = 2;
    uint256 internal constant HOLDER_DEPOSIT = 10_000e6;

    AuxRateReader internal auxReader;
    address internal AUX_ADMIN = makeAddr("auxAdmin");
    address internal HOLDER = makeAddr("holder");
    MockToken internal arb;
    MockPriceFeed internal arbUsdFeed;
    MockToken internal cbBtc;
    MockPriceFeed internal cbBtcEthFeed;

    function setUp() public {
        ProtectorParams memory params = ProtectorParams(MainTokenKind.USDC, 0, 0, 0, 0, 0, type(uint128).max);
        _deployTokens(params);
        auxReader = new AuxRateReader(AUX_ADMIN);
        arb = new MockToken("Arbitrum", "ARB", 18, false);
        arbUsdFeed = new MockPriceFeed(0.5e8, 8);
        cbBtc = new MockToken("Coinbase BTC", "cbBTC", 8, false);
        cbBtcEthFeed = new MockPriceFeed(20e8, 8);
        _listAuxToken(arb, arbUsdFeed, true, 18, 0.01e18, 100e18);
        _listAuxToken(cbBtc, cbBtcEthFeed, false, 8, 1e18, 100e18);

        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(auxReader));
        Config memory config = _buildConfig(params, readers, new bytes32[](1));
        config.aux_reader_index = 1;
        protector = new ProtectorV2(config);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");

        mainToken.mint(HOLDER, HOLDER_DEPOSIT);
        vm.prank(HOLDER);
        mainToken.approve(address(protector), HOLDER_DEPOSIT);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(HOLDER_DEPOSIT, HOLDER, "");

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(ARB_AUX_INDEX, hex"00");
        actions[1] = _activateContract(CBBTC_AUX_INDEX, hex"00");

        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        vm.warp(block.timestamp + 1);
    }

    function testFuzz_GetMainTokenTotalBalance_AuxTokensValuedAtFeedPrice(
        uint256 arbBalance,
        uint256 cbBtcBalance,
        uint256 arbPrice,
        uint256 cbBtcPrice
    ) public {
        arbBalance = bound(arbBalance, 0, 1e9 * 1e18);
        cbBtcBalance = bound(cbBtcBalance, 0, 1e4 * 1e8);
        arbUsdFeed.setAnswer(int256(bound(arbPrice, 0.02e8, 99e8)));
        cbBtcEthFeed.setAnswer(int256(bound(cbBtcPrice, 1.01e8, 99e8)));
        arb.mint(address(protector), arbBalance);
        cbBtc.mint(address(protector), cbBtcBalance);

        uint256 auxValueInNav = uint256(protector.getMainTokenTotalBalance()) - mainToken.balanceOf(address(protector));
        uint256 expectedAuxValue = _getExpectedAuxValueInUsdc(arbBalance, cbBtcBalance);

        assertLe(auxValueInNav, expectedAuxValue, "aux valued above its feed price");
        assertLe(expectedAuxValue - auxValueInNav, 2, "aux valued more than a rounding below its feed price");
    }

    function testFuzz_SetAuxTokenEnabled_DisablingDoesNotMoveNav(uint256 arbBalance) public {
        arb.mint(address(protector), bound(arbBalance, 1, 1e9 * 1e18));
        int256 navBefore = protector.getMainTokenTotalBalance();

        vm.prank(AUX_ADMIN);
        auxReader.setAuxTokenEnabled(ARB_AUX_INDEX, false);

        assertEq(protector.getMainTokenTotalBalance(), navBefore, "disabling moved NAV");
    }

    function testFuzz_AddAuxToken_ListingKeepsIndexesAndNav(uint256 arbBalance) public {
        arb.mint(address(protector), bound(arbBalance, 1, 1e9 * 1e18));
        int256 navBefore = protector.getMainTokenTotalBalance();
        IERC20Extended[] memory auxTokensBefore = protector.getAuxTokensInfo(false);

        MockToken extraToken = new MockToken("Extra", "EXT", 18, false);
        _listAuxToken(extraToken, new MockPriceFeed(1e8, 8), true, 18, 0.01e18, 100e18);
        extraToken.mint(address(protector), 1e18);

        IERC20Extended[] memory auxTokensAfter = protector.getAuxTokensInfo(false);
        for (uint256 i = 0; i < auxTokensBefore.length; i++) {
            assertEq(address(auxTokensAfter[i]), address(auxTokensBefore[i]), "listing moved an aux index");
        }
        assertEq(protector.getMainTokenTotalBalance(), navBefore, "listing moved NAV");
    }

    function testFuzz_GetMainTokenTotalBalance_PriceOutOfBoundsReverts(uint256 price, bool belowMinPrice) public {
        arb.mint(address(protector), 1000e18);
        if (belowMinPrice) arbUsdFeed.setAnswer(int256(bound(price, 1, 0.01e8 - 1)));
        else arbUsdFeed.setAnswer(int256(bound(price, 100e8 + 1, 1e20)));

        vm.expectRevert(bytes("ARR: out of bounds"));
        protector.getMainTokenTotalBalance();

        vm.prank(PILOT);
        vm.expectRevert(bytes("ARR: out of bounds"));
        protector.decreaseUserLiquidity(1e18, HOLDER);

        vm.prank(PILOT);
        vm.expectRevert(bytes("ARR: out of bounds"));
        protector.performMultipleActions(new ProtocolAction[](0), new bytes(0));
    }

    function testFuzz_AuxRateReader_OnlyAdminChangesRegistry(address caller) public {
        vm.assume(caller != AUX_ADMIN);
        AuxRateReader.AuxFeed[] memory feeds = new AuxRateReader.AuxFeed[](1);
        feeds[0] = AuxRateReader.AuxFeed(IChainlinkAggregator(address(arbUsdFeed)), 60);

        vm.startPrank(caller);
        vm.expectRevert(bytes("ARR: not admin"));
        auxReader.addAuxToken(IERC20Extended(address(1)), false, 18, true, 1, 2, feeds);
        vm.expectRevert(bytes("ARR: not admin"));
        auxReader.setAuxTokenFeeds(ARB_AUX_INDEX, true, feeds);
        vm.expectRevert(bytes("ARR: not admin"));
        auxReader.setAuxTokenBounds(ARB_AUX_INDEX, 1, 2);
        vm.expectRevert(bytes("ARR: not admin"));
        auxReader.setAuxTokenEnabled(ARB_AUX_INDEX, false);
        vm.stopPrank();
    }

    function test_PerformMultipleActions_BasketTokenAndDisabledAuxTokenCanNotBeActivated() public {
        _listAuxToken(weth, wethFeed, true, 18, 1e18, 1e6 * 1e18);

        ProtocolAction[] memory basketTokenActions = new ProtocolAction[](1);
        basketTokenActions[0] = _activateContract(WETH_AUX_INDEX, hex"00");

        vm.prank(PILOT);
        vm.expectRevert(bytes("E_43"));
        protector.performMultipleActions(basketTokenActions, new bytes(0));

        vm.prank(AUX_ADMIN);
        auxReader.setAuxTokenEnabled(CBBTC_AUX_INDEX, false);

        ProtocolAction[] memory disabledTokenActions = new ProtocolAction[](1);
        disabledTokenActions[0] = _activateContract(CBBTC_AUX_INDEX, hex"00");

        vm.prank(PILOT);
        vm.expectRevert(bytes("E_43"));
        protector.performMultipleActions(disabledTokenActions, new bytes(0));
    }

    function _listAuxToken(
        MockToken token,
        MockPriceFeed feed,
        bool isUsdDenominated,
        uint8 tokenDecimals,
        uint256 minPrice,
        uint256 maxPrice
    ) internal {
        AuxRateReader.AuxFeed[] memory feeds = new AuxRateReader.AuxFeed[](1);
        feeds[0] = AuxRateReader.AuxFeed(IChainlinkAggregator(address(feed)), type(uint16).max);
        vm.prank(AUX_ADMIN);
        auxReader.addAuxToken(IERC20Extended(address(token)), false, tokenDecimals, isUsdDenominated, minPrice, maxPrice, feeds);
    }

    function _getExpectedAuxValueInUsdc(uint256 arbBalance, uint256 cbBtcBalance) internal view returns (uint256) {
        uint256 usdcPrice = uint256(usdcFeed.answer());
        uint256 arbValue = Math.mulDiv(arbBalance, uint256(arbUsdFeed.answer()) * 1e6, 1e18 * usdcPrice);
        uint256 cbBtcValue = Math.mulDiv(
            cbBtcBalance, uint256(cbBtcEthFeed.answer()) * uint256(wethFeed.answer()) * 1e6, 1e8 * 1e8 * usdcPrice
        );
        return arbValue + cbBtcValue;
    }
}
