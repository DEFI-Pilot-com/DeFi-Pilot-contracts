// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ActionType, Config, ProtectorV2, ProtectorExtension, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {
    ApproxParams,
    IPActionSwapPTV3,
    LimitOrderData,
    SwapType,
    TokenInput,
    TokenOutput
} from "../../../src/interfaces/pendle/IPActionSwapPTV3.sol";
import {IPActionMiscV3} from "../../../src/interfaces/pendle/IPActionMiscV3.sol";
import {IPGaugeController} from "../../../src/interfaces/pendle/IPGaugeController.sol";
import {IPMarket} from "../../../src/interfaces/pendle/IPMarket.sol";
import {IPendleMarketFactory} from "../../../src/interfaces/pendle/IPendleMarketFactory.sol";
import {IPendlePYLpOracle} from "../../../src/interfaces/pendle/IPendlePYLpOracle.sol";
import {ISYToken} from "../../../src/interfaces/pendle/ISYToken.sol";
import {AuxRateReader} from "../../../src/protocolReaders/AuxRateReader.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {ProtectorParams} from "../../helpers/MockProtectorTestBase.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";
import {
    MockPendleGaugeController,
    MockPendleMarket,
    MockPendleMarketFactory,
    MockPendleOracle,
    MockPendleRouter,
    MockPendleSY,
    MockPendleYt
} from "./PendleMocks.sol";
import {PendleTestBase} from "./PendleTestBase.sol";

/// @dev Other router actions, from pendle-core-v2-public (ActionSwapPTV3, ActionMiscV3).
interface IPendleRouterOtherActions {
    function swapExactPtForSy(
        address receiver,
        address market,
        uint256 exactPtIn,
        uint256 minSyOut,
        LimitOrderData calldata limit
    ) external returns (uint256 netSyOut, uint256 netSyFee);
    function redeemPyToSy(address receiver, address YT, uint256 netPyIn, uint256 minSyOut)
        external
        returns (uint256 netSyOut);
}

contract PendleLibraryTest is PendleTestBase {
    uint8 internal constant PENDLE_LAST_SLOT = 160;
    uint8 internal constant SUSDE_AUX_INDEX = 0;

    uint256 internal constant PT_AMOUNT = 100e18;
    uint256 internal constant BUY_AMOUNT_IN = 97e18;
    uint256 internal constant FAIR_PT_RATE = 0.97e18;
    uint256 internal constant SY_EXCHANGE_RATE = 1.25e18;
    // 97 USDe mint 77.6 SY, which buy 100 PT at the TWAP of 0.776 SY per PT; the minimum may be 1 %, the Protector's
    // ACTION_BALANCE_DELTA_LIMIT, below that (BREAKING_CHANGES 2026-10-30, Pendle minimum output)
    uint256 internal constant BUY_MIN_PT_OUT = 99e18;
    // 100 PT are 77.6 SY at the TWAP, which redeem to 97 USDe or 77.6 sUSDe; less 1 %
    uint256 internal constant SELL_MIN_OUT = 96.03e18;
    uint256 internal constant SELL_MIN_SUSDE_OUT = 76.824e18;
    // after expiry 100 PT redeem for 80 SY, that is 100 USDe; less 1 %
    uint256 internal constant REDEEM_MIN_OUT = 99e18;

    address internal ADMIN = makeAddr("admin");
    address internal OUTSIDER = makeAddr("outsider");
    address internal UNLISTED_TOKEN = makeAddr("unlisted token");

    MockToken internal susde;
    MockToken internal pt;
    MockPendleYt internal yt;
    MockPendleSY internal sy;
    MockPendleMarket internal market;
    MockPendleOracle internal oracle;
    MockPendleMarketFactory internal factory;
    MockPendleMarketFactory internal factoryV3;
    MockPendleMarketFactory internal factoryV4;
    MockPendleMarketFactory internal factoryV5;
    MockPendleMarketFactory internal factoryV6;
    MockPendleGaugeController internal gaugeController;
    MockPendleRouter internal router;
    AuxRateReader internal auxReader;
    uint8 internal auxReaderIndex;

    function setUp() external {
        weth = new MockToken("Wrapped Ether", "WETH", 18, false);
        wethFeed = new MockPriceFeed(3000e8, 8);
        usdc = new MockToken("USD Coin", "USDC", 6, false);
        usdcFeed = new MockPriceFeed(1e8, 8);
        mainToken = new MockToken("USDe", "USDe", 18, false);
        mainTokenFeed = new MockPriceFeed(1e8, 8);
        susde = new MockToken("Staked USDe", "sUSDe", 18, false);
        pt = new MockToken("PT USDe", "PT-USDe", 18, false);
        yt = new MockPendleYt(address(pt));

        sy = new MockPendleSY(address(mainToken), 18, address(susde), 1e18);
        sy.setAssetPerShare(SY_EXCHANGE_RATE);
        factory = new MockPendleMarketFactory();
        factoryV3 = new MockPendleMarketFactory();
        factoryV4 = new MockPendleMarketFactory();
        factoryV5 = new MockPendleMarketFactory();
        factoryV6 = new MockPendleMarketFactory();
        market = new MockPendleMarket(address(factory), address(sy), address(pt), address(yt));
        factory.setValidMarket(address(market), true);
        oracle = new MockPendleOracle();
        oracle.setPtToAssetRates(address(market), FAIR_PT_RATE, FAIR_PT_RATE);
        oracle.setPtToSyRates(
            address(market), FAIR_PT_RATE * 1e18 / SY_EXCHANGE_RATE, FAIR_PT_RATE * 1e18 / SY_EXCHANGE_RATE
        );
        gaugeController = new MockPendleGaugeController();
        gaugeController.setWhitelisted(address(market), true);
        router = new MockPendleRouter();
        router.setPtPrice(FAIR_PT_RATE);

        reader = _deployReader(address(router), address(oracle), address(factory), address(gaugeController));

        auxReader = new AuxRateReader(ADMIN);
        AuxRateReader.AuxFeed[] memory susdeFeeds = new AuxRateReader.AuxFeed[](1);
        susdeFeeds[0] = AuxRateReader.AuxFeed({
            feed: IChainlinkAggregator(address(new MockPriceFeed(1.2e8, 8))), heartbeat_minutes: type(uint16).max
        });
        vm.prank(ADMIN);
        auxReader.addAuxToken(IERC20Extended(address(susde)), false, 18, true, 0.5e18, 2e18, susdeFeeds);

        bool readerFirst = address(reader) < address(auxReader);
        readerIndex = readerFirst ? 0 : 1;
        auxReaderIndex = readerFirst ? 1 : 0;
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](2);
        readers[readerIndex] = IProtocolReaderV2(address(reader));
        readers[auxReaderIndex] = IProtocolReaderV2(address(auxReader));
        bytes32[] memory permissions = new bytes32[](2);
        permissions[0] = bytes32(type(uint256).max);
        permissions[1] = bytes32(type(uint256).max);

        ProtectorParams memory params;
        params.max_mt_total_tvl = type(uint128).max;
        Config memory config = _buildConfig(params, readers, permissions);
        config.aux_reader_index = auxReaderIndex + 1;
        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");

        _activateAux(SUSDE_AUX_INDEX);
    }

    function test_GetActionTypeBySelector_SwapSelectorsNeedCalldataVerification() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));

        (ActionType buyType, address buyCallee, address buyReceiver) =
            reader.getActionTypeBySelector(protector, PENDLE_SLOT, IPActionSwapPTV3.swapExactTokenForPt.selector);
        (ActionType sellType, address sellCallee, address sellReceiver) =
            reader.getActionTypeBySelector(protector, PENDLE_SLOT, IPActionSwapPTV3.swapExactPtForToken.selector);

        assertEq(uint8(buyType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(buyCallee, address(router));
        assertEq(buyReceiver, address(router));
        assertEq(uint8(sellType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(sellCallee, address(router));
        assertEq(sellReceiver, address(router));
    }

    function test_GetActionTypeBySelector_LastSlotOfRangeNeedsCalldataVerification() external {
        _activate(PENDLE_LAST_SLOT, abi.encode(address(market)));

        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, PENDLE_LAST_SLOT, IPActionSwapPTV3.swapExactPtForToken.selector);

        assertEq(uint8(actionType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(callee, address(router));
        assertEq(receiver, address(router));
    }

    function test_GetActionTypeBySelector_EmptySlotNotAllowed() external {
        _activate(PENDLE_SLOT, hex"00");

        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, PENDLE_SLOT, IPActionSwapPTV3.swapExactTokenForPt.selector);

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeBySelector_ZeroMarketInSlotNotAllowed() external {
        _mockReaderData(PENDLE_SLOT, abi.encode(address(0)));

        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, PENDLE_SLOT, IPActionSwapPTV3.swapExactTokenForPt.selector);

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeBySelector_OtherSelectorNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        bytes4[4] memory selectors = [
            IERC20.transfer.selector,
            IERC20.approve.selector,
            IPendleRouterOtherActions.swapExactPtForSy.selector,
            IPendleRouterOtherActions.redeemPyToSy.selector
        ];

        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeBySelector(protector, PENDLE_SLOT, selectors[i]);
            _assertNotAllowed(actionType, callee, receiver);
        }
    }

    function test_GetActionTypeBySelector_WithoutRouterNotAllowed() external {
        ProdReader2 readerWithoutRouter =
            _deployReader(address(0), address(oracle), address(factory), address(gaugeController));
        vm.mockCall(
            address(protector),
            abi.encodeCall(protector.reader_data, (IProtocolReaderV2(address(readerWithoutRouter)), PENDLE_SLOT)),
            abi.encode(abi.encode(address(market)))
        );

        (ActionType actionType, address callee, address receiver) = readerWithoutRouter.getActionTypeBySelector(
            protector, PENDLE_SLOT, IPActionSwapPTV3.swapExactTokenForPt.selector
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_BuyForAccountedAssetAllowedWithIncreaseOrDeltaLimit() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _buyCalldata(
                address(protector),
                address(market),
                BUY_MIN_PT_OUT,
                _approx(),
                _input(address(mainToken), BUY_AMOUNT_IN),
                _emptyLimit()
            )
        );

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(callee, address(router));
        assertEq(receiver, address(router));
    }

    function test_PerformMultipleActions_BuyPtAtFairPricePasses() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        MockToken(address(mainToken)).mint(address(protector), 97e18);

        _perform(
            _pendleAction(
                address(mainToken),
                97e18,
                _buyCalldata(
                    address(protector),
                    address(market),
                    BUY_MIN_PT_OUT,
                    _approx(),
                    _input(address(mainToken), BUY_AMOUNT_IN),
                    _emptyLimit()
                )
            )
        );

        assertEq(pt.balanceOf(address(protector)), 100e18);
        assertEq(mainToken.balanceOf(address(protector)), 0);
        assertEq(mainToken.allowance(address(protector), address(router)), 0);
        assertEq(uint256(protector.getMainTokenTotalBalance()), 97e18);
    }

    function test_GetActionTypeByCalldata_BuyWithNativeInputAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));

        (ActionType actionType,,) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _buyCalldata(
                address(protector),
                address(market),
                BUY_MIN_PT_OUT,
                _approx(),
                _input(address(0), BUY_AMOUNT_IN),
                _emptyLimit()
            )
        );

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    function test_GetActionTypeByCalldata_BuyForOtherReceiverNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _buyCalldata(
                OUTSIDER,
                address(market),
                BUY_MIN_PT_OUT,
                _approx(),
                _input(address(mainToken), BUY_AMOUNT_IN),
                _emptyLimit()
            )
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_BuyOnOtherMarketNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        MockPendleMarket otherMarket = new MockPendleMarket(address(factory), address(sy), address(pt), address(yt));

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _buyCalldata(
                address(protector),
                address(otherMarket),
                BUY_MIN_PT_OUT,
                _approx(),
                _input(address(mainToken), BUY_AMOUNT_IN),
                _emptyLimit()
            )
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_BuyThroughAggregatorNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        TokenInput memory input = _input(address(mainToken), BUY_AMOUNT_IN);
        input.pendleSwap = OUTSIDER;
        input.swapData.swapType = SwapType.KYBERSWAP;
        input.swapData.extRouter = OUTSIDER;

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _buyCalldata(address(protector), address(market), BUY_MIN_PT_OUT, _approx(), input, _emptyLimit())
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_BuyWithLimitRouterNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        LimitOrderData memory limit = _emptyLimit();
        limit.limitRouter = OUTSIDER;

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _buyCalldata(
                address(protector),
                address(market),
                BUY_MIN_PT_OUT,
                _approx(),
                _input(address(mainToken), BUY_AMOUNT_IN),
                limit
            )
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_BuyMintingSyFromOtherTokenNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        TokenInput memory input = _input(address(mainToken), BUY_AMOUNT_IN);
        input.tokenMintSy = address(susde);

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _buyCalldata(address(protector), address(market), BUY_MIN_PT_OUT, _approx(), input, _emptyLimit())
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_BuyWithUnaccountedInputNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _buyCalldata(
                address(protector),
                address(market),
                BUY_MIN_PT_OUT,
                _approx(),
                _input(UNLISTED_TOKEN, BUY_AMOUNT_IN),
                _emptyLimit()
            )
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    /// @dev R-PENDLE-10 (M10), accepted as Low by decision 97 (30.10): an off-chain guess is not checked, the surplus
    ///      it leaves in the market is bounded by the minimum PT output, at most 1 % below the TWAP output.
    function test_GetActionTypeByCalldata_BuyWithOffchainGuessAllowedAtFairMinimum() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        ApproxParams memory approx = _approx();
        approx.guessOffchain = 99e18;
        approx.eps = 1e16;

        (ActionType allowedType,,) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _buyCalldata(
                address(protector),
                address(market),
                BUY_MIN_PT_OUT,
                approx,
                _input(address(mainToken), BUY_AMOUNT_IN),
                _emptyLimit()
            )
        );
        (ActionType refusedType,,) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _buyCalldata(
                address(protector),
                address(market),
                BUY_MIN_PT_OUT - 1,
                approx,
                _input(address(mainToken), BUY_AMOUNT_IN),
                _emptyLimit()
            )
        );

        assertEq(uint8(allowedType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(uint8(refusedType), uint8(ActionType.NOT_ALLOWED));
    }

    function test_PerformMultipleActions_BuyPtAtPumpedSpotReverts() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        MockToken(address(mainToken)).mint(address(protector), 99e18);
        oracle.setPtToAssetRates(address(market), 0.99e18, FAIR_PT_RATE);
        router.setPtPrice(0.99e18);
        TokenInput memory input = _input(address(mainToken), BUY_AMOUNT_IN);
        input.netTokenIn = 99e18;

        // the pumped market pays 100 PT; at the TWAP 99 USDe buy 102.06 PT, so the reader wants at least 101.04
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _pendleAction(
            address(mainToken),
            99e18,
            _buyCalldata(address(protector), address(market), 100e18, _approx(), input, _emptyLimit())
        );
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_41"));
        protector.performMultipleActions(actions, "");
    }

    function test_GetActionTypeByCalldata_SellForAccountedAssetAllowedWithIncreaseOrDeltaLimit() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _sellCalldata(
                address(protector), address(market), PT_AMOUNT, _output(address(mainToken), SELL_MIN_OUT), _emptyLimit()
            )
        );

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(callee, address(router));
        assertEq(receiver, address(router));
    }

    function test_PerformMultipleActions_SellPtAtFairPricePasses() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        pt.mint(address(protector), PT_AMOUNT);
        router.setPtPrice(0.968e18);

        _perform(
            _pendleAction(
                address(pt),
                PT_AMOUNT,
                _sellCalldata(
                    address(protector),
                    address(market),
                    PT_AMOUNT,
                    _output(address(mainToken), SELL_MIN_OUT),
                    _emptyLimit()
                )
            )
        );

        assertEq(pt.balanceOf(address(protector)), 0);
        assertEq(mainToken.balanceOf(address(protector)), 96.8e18);
        assertEq(pt.allowance(address(protector), address(router)), 0);
    }

    /// @dev R-PENDLE-1 (H7): the spot leg of min(spot, TWAP) is the market's last implied rate, which anyone moves
    ///      inside a block. After a PT dump the batch snapshot already values PT at the dumped spot, so a sale at that
    ///      price shows no change to the guard while the fund loses the gap to the TWAP value. Fixed in 69ebeed6: a
    ///      minimum output at the dumped price is below the TWAP output less 1 %.
    function test_PerformMultipleActions_PtSaleAtDumpedSpotReverts() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        pt.mint(address(protector), PT_AMOUNT);
        oracle.setPtToAssetRates(address(market), 0.93e18, FAIR_PT_RATE);
        router.setPtPrice(0.93e18);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _pendleAction(
            address(pt),
            PT_AMOUNT,
            _sellCalldata(
                address(protector), address(market), PT_AMOUNT, _output(address(mainToken), 93e18), _emptyLimit()
            )
        );
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_41"));
        protector.performMultipleActions(actions, "");
    }

    function test_GetActionTypeByCalldata_SellToNativeAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));

        (ActionType actionType,,) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _sellCalldata(
                address(protector), address(market), PT_AMOUNT, _output(address(0), SELL_MIN_OUT), _emptyLimit()
            )
        );

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    function test_GetActionTypeByCalldata_SellForOtherReceiverNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _sellCalldata(
                OUTSIDER, address(market), PT_AMOUNT, _output(address(mainToken), SELL_MIN_OUT), _emptyLimit()
            )
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_SellOnOtherMarketNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        MockPendleMarket otherMarket = new MockPendleMarket(address(factory), address(sy), address(pt), address(yt));

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _sellCalldata(
                address(protector),
                address(otherMarket),
                PT_AMOUNT,
                _output(address(mainToken), SELL_MIN_OUT),
                _emptyLimit()
            )
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_SellThroughAggregatorNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        TokenOutput memory output = _output(address(mainToken), SELL_MIN_OUT);
        output.pendleSwap = OUTSIDER;
        output.swapData.swapType = SwapType.ODOS;
        output.swapData.extRouter = OUTSIDER;

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector, PENDLE_SLOT, _sellCalldata(address(protector), address(market), PT_AMOUNT, output, _emptyLimit())
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_SellWithLimitRouterNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        LimitOrderData memory limit = _emptyLimit();
        limit.limitRouter = OUTSIDER;

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _sellCalldata(
                address(protector), address(market), PT_AMOUNT, _output(address(mainToken), SELL_MIN_OUT), limit
            )
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_SellRedeemingSyToOtherTokenNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        TokenOutput memory output = _output(address(mainToken), SELL_MIN_OUT);
        output.tokenRedeemSy = address(susde);

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector, PENDLE_SLOT, _sellCalldata(address(protector), address(market), PT_AMOUNT, output, _emptyLimit())
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_SellToUnaccountedTokenNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _sellCalldata(
                address(protector), address(market), PT_AMOUNT, _output(UNLISTED_TOKEN, SELL_MIN_OUT), _emptyLimit()
            )
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_UnaccountedAssetAndYieldTokenNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        sy.setAssetInfo(ISYToken.AssetType.TOKEN, UNLISTED_TOKEN);
        sy.setYieldToken(makeAddr("unlisted yield token"));

        (ActionType buyType, address buyCallee, address buyReceiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _buyCalldata(
                address(protector),
                address(market),
                BUY_MIN_PT_OUT,
                _approx(),
                _input(address(mainToken), BUY_AMOUNT_IN),
                _emptyLimit()
            )
        );
        (ActionType sellType, address sellCallee, address sellReceiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _sellCalldata(
                address(protector), address(market), PT_AMOUNT, _output(address(mainToken), SELL_MIN_OUT), _emptyLimit()
            )
        );

        _assertNotAllowed(buyType, buyCallee, buyReceiver);
        _assertNotAllowed(sellType, sellCallee, sellReceiver);
    }

    function test_GetActionTypeByCalldata_UnaccountedAssetWithoutYieldTokenNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        sy.setAssetInfo(ISYToken.AssetType.TOKEN, UNLISTED_TOKEN);
        sy.setYieldToken(address(0));

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _sellCalldata(
                address(protector), address(market), PT_AMOUNT, _output(address(mainToken), SELL_MIN_OUT), _emptyLimit()
            )
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_AccountedAuxYieldTokenAllowsSwaps() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        sy.setAssetInfo(ISYToken.AssetType.TOKEN, UNLISTED_TOKEN);

        (ActionType actionType,,) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _sellCalldata(
                address(protector),
                address(market),
                PT_AMOUNT,
                _output(address(susde), SELL_MIN_SUSDE_OUT),
                _emptyLimit()
            )
        );

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    function test_GetActionTypeByCalldata_NativeAssetAccountedAsWeth() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        sy.setAssetInfo(ISYToken.AssetType.TOKEN, address(0));
        sy.setYieldToken(UNLISTED_TOKEN);

        (ActionType actionType,,) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _buyCalldata(
                address(protector),
                address(market),
                BUY_MIN_PT_OUT,
                _approx(),
                _input(address(weth), BUY_AMOUNT_IN),
                _emptyLimit()
            )
        );

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    function test_GetActionTypeByCalldata_OtherSelectorNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));

        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeByCalldata(protector, PENDLE_SLOT, abi.encodeCall(IERC20.transfer, (OUTSIDER, 1)));

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_EmptySlotNotAllowed() external {
        _activate(PENDLE_SLOT, hex"00");

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _buyCalldata(
                address(protector),
                address(market),
                BUY_MIN_PT_OUT,
                _approx(),
                _input(address(mainToken), BUY_AMOUNT_IN),
                _emptyLimit()
            )
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_ZeroMarketInSlotNotAllowed() external {
        _mockReaderData(PENDLE_SLOT, abi.encode(address(0)));

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _buyCalldata(
                address(protector),
                address(0),
                BUY_MIN_PT_OUT,
                _approx(),
                _input(address(mainToken), BUY_AMOUNT_IN),
                _emptyLimit()
            )
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_WithoutRouterNotAllowed() external {
        ProdReader2 readerWithoutRouter =
            _deployReader(address(0), address(oracle), address(factory), address(gaugeController));
        vm.mockCall(
            address(protector),
            abi.encodeCall(protector.reader_data, (IProtocolReaderV2(address(readerWithoutRouter)), PENDLE_SLOT)),
            abi.encode(abi.encode(address(market)))
        );

        (ActionType actionType, address callee, address receiver) = readerWithoutRouter.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _buyCalldata(
                address(protector),
                address(market),
                BUY_MIN_PT_OUT,
                _approx(),
                _input(address(mainToken), BUY_AMOUNT_IN),
                _emptyLimit()
            )
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    /// @dev M-4, fixed in master (9d308b56, decision 136): PT is valued at the 15-minute TWAP alone; a spot below it,
    ///      which anyone moves inside a block, no longer lowers NAV.
    function test_GetTokenBalances_PtReportedInAssetAtTwapWhenSpotIsLower() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        pt.mint(address(protector), PT_AMOUNT);
        oracle.setPtToAssetRates(address(market), 0.95e18, FAIR_PT_RATE);

        assertEq(_reported(protector, address(mainToken)), 97e18);
        assertEq(uint256(protector.getMainTokenTotalBalance()), 97e18);
    }

    function test_GetTokenBalances_PtReportedInAssetAtTwapBelowSpot() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        pt.mint(address(protector), PT_AMOUNT);
        oracle.setPtToAssetRates(address(market), 0.99e18, FAIR_PT_RATE);

        assertEq(_reported(protector, address(mainToken)), 97e18);
    }

    function test_GetTokenBalances_AssetPreferredOverAccountedYieldToken() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        pt.mint(address(protector), PT_AMOUNT);

        assertEq(_reported(protector, address(mainToken)), 97e18);
        assertEq(_reported(protector, address(susde)), 0);
    }

    function test_GetTokenBalances_NativeAssetReportedAsWeth() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        pt.mint(address(protector), PT_AMOUNT);
        sy.setAssetInfo(ISYToken.AssetType.TOKEN, address(0));

        assertEq(_reported(protector, address(weth)), 97e18);
        assertEq(uint256(protector.getMainTokenTotalBalance()), 97e18 * 3000);
    }

    /// @dev M11, fixed in master: a PT of a market whose asset is the native coin is reported as the chain's wrapped
    ///      native (Config.native_wrapper), not as the WETH entry that bridges ETH feeds. In a Polygon basket WPOL at
    ///      0.2 USD is the native wrapper and WETH at 3000 USD is a separate entry: 97 POL are worth 19.4 USDe.
    function test_GetTokenBalances_NativeAssetReportedAsNativeWrapperNotWeth() external {
        MockToken wpol = new MockToken("Wrapped POL", "WPOL", 18, false);
        TokenConfig[] memory tokens = new TokenConfig[](4);
        tokens[0] = _buildTokenConfig(mainToken, mainTokenFeed);
        tokens[1] = _buildTokenConfig(weth, wethFeed);
        tokens[2] = _buildTokenConfig(usdc, usdcFeed);
        tokens[3] = _buildTokenConfig(wpol, new MockPriceFeed(0.2e8, 8));
        for (uint256 i = 1; i < tokens.length; i++) {
            for (uint256 j = i; j > 0 && address(tokens[j].token) < address(tokens[j - 1].token); j--) {
                (tokens[j], tokens[j - 1]) = (tokens[j - 1], tokens[j]);
            }
        }
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(reader));
        bytes32[] memory permissions = new bytes32[](1);
        permissions[0] = bytes32(type(uint256).max);
        ProtectorParams memory params;
        params.max_mt_total_tvl = type(uint128).max;
        Config memory config = _buildConfig(params, readers, permissions);
        config.tokens = tokens;
        config.native_wrapper = IERC20Extended(address(wpol));
        config.weth = IERC20Extended(address(weth));
        config.action_lock_seconds = 1;
        ProtectorV2 polygonProtector = new ProtectorV2(config);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(polygonProtector))).toggleActiveState("");
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(PENDLE_SLOT, abi.encode(address(market)));
        vm.prank(PILOT);
        polygonProtector.performMultipleActions(actions, "");
        pt.mint(address(polygonProtector), PT_AMOUNT);
        sy.setAssetInfo(ISYToken.AssetType.TOKEN, address(0));

        assertEq(_reported(polygonProtector, address(wpol)), 97e18, "100 PT at 0.97 POL");
        assertEq(_reported(polygonProtector, address(weth)), 0, "nothing reported as WETH");
        assertEq(uint256(polygonProtector.getMainTokenTotalBalance()), 19.4e18, "97 POL at 0.2 USD");
    }

    function test_GetTokenBalances_PtReportedInYieldTokenWhenAssetNotAccounted() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        pt.mint(address(protector), PT_AMOUNT);
        sy.setAssetInfo(ISYToken.AssetType.TOKEN, UNLISTED_TOKEN);
        sy.setYieldTokenPerShare(0.5e18);
        oracle.setPtToSyRates(address(market), 0.8e18, 0.81e18);

        assertEq(_reported(protector, address(susde)), 40.5e18, "100 PT x 0.81 SY (TWAP) x 0.5 sUSDe per SY");
        assertEq(_reported(protector, UNLISTED_TOKEN), 0);
        assertEq(uint256(protector.getMainTokenTotalBalance()), 48.6e18, "40.5 sUSDe at 1.2");
    }

    function test_GetTokenBalances_YieldTokenBranchTakesLowerTwap() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        pt.mint(address(protector), PT_AMOUNT);
        sy.setAssetInfo(ISYToken.AssetType.TOKEN, UNLISTED_TOKEN);
        oracle.setPtToSyRates(address(market), 0.82e18, 0.8e18);

        assertEq(_reported(protector, address(susde)), 80e18);
    }

    /// @dev M-4, fixed in master: the yield-token branch also takes the TWAP alone, a lower spot is not used.
    function test_GetTokenBalances_YieldTokenBranchTakesTwapWhenSpotIsLower() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        pt.mint(address(protector), PT_AMOUNT);
        sy.setAssetInfo(ISYToken.AssetType.TOKEN, UNLISTED_TOKEN);
        oracle.setPtToSyRates(address(market), 0.78e18, 0.8e18);

        assertEq(_reported(protector, address(susde)), 80e18);
    }

    function test_GetTokenBalances_UnaccountedAssetAndYieldTokenSkipped() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        pt.mint(address(protector), PT_AMOUNT);
        MockToken(address(mainToken)).mint(address(protector), 5e18);
        sy.setAssetInfo(ISYToken.AssetType.TOKEN, UNLISTED_TOKEN);
        sy.setYieldToken(makeAddr("unlisted yield token"));

        assertEq(_reported(protector, UNLISTED_TOKEN), 0);
        assertEq(uint256(protector.getMainTokenTotalBalance()), 5e18);
    }

    function test_GetTokenBalances_UnaccountedAssetWithoutYieldTokenSkipped() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        pt.mint(address(protector), PT_AMOUNT);
        MockToken(address(mainToken)).mint(address(protector), 5e18);
        sy.setAssetInfo(ISYToken.AssetType.TOKEN, UNLISTED_TOKEN);
        sy.setYieldToken(address(0));

        assertEq(_reported(protector, UNLISTED_TOKEN), 0);
        assertEq(uint256(protector.getMainTokenTotalBalance()), 5e18);
    }

    function test_GetTokenBalances_ZeroPtBalanceReportsNothing() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        vm.mockCallRevert(
            address(oracle), abi.encodeWithSelector(IPendlePYLpOracle.getPtToAssetRate.selector), "oracle down"
        );

        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, _readerFlags());

        assertEq(tokens.length, 0);
    }

    function test_GetTokenBalances_EmptySlotReportsNothing() external {
        _activate(PENDLE_SLOT, hex"00");
        pt.mint(address(protector), PT_AMOUNT);

        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, _readerFlags());

        assertEq(tokens.length, 0);
        assertTrue(_readerFlags() & bytes32(uint256(1) << PENDLE_SLOT) != 0, "slot not active");
    }

    function test_GetTokenBalances_PtOfTwoSlotsAddsUp() external {
        MockToken secondPt = new MockToken("PT USDe 2", "PT-USDe-2", 18, false);
        MockPendleMarket secondMarket =
            new MockPendleMarket(address(factory), address(sy), address(secondPt), address(yt));
        factory.setValidMarket(address(secondMarket), true);
        gaugeController.setWhitelisted(address(secondMarket), true);
        oracle.setPtToAssetRates(address(secondMarket), 0.9e18, 0.9e18);
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        _activate(PENDLE_LAST_SLOT, abi.encode(address(secondMarket)));
        pt.mint(address(protector), PT_AMOUNT);
        secondPt.mint(address(protector), 10e18);

        assertEq(_reported(protector, address(mainToken)), 97e18 + 9e18);
    }

    function test_GetTokenBalances_MalformedSlotDataReverts() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        _mockReaderData(PENDLE_SLOT, abi.encodePacked(address(market)));

        bytes32 flags = _readerFlags();

        vm.expectRevert(bytes("PDL: data"));
        reader.getTokenBalances(protector, flags);
    }

    function test_GetTokenBalances_ZeroMarketInSlotReverts() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        _mockReaderData(PENDLE_SLOT, abi.encode(address(0)));

        bytes32 flags = _readerFlags();

        vm.expectRevert(bytes("PDL: market"));
        reader.getTokenBalances(protector, flags);
    }

    function test_GetMainTokenTotalBalance_SyTurnedLiquidityAssetReverts() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        pt.mint(address(protector), PT_AMOUNT);
        sy.setAssetInfo(ISYToken.AssetType.LIQUIDITY, address(mainToken));

        vm.expectRevert(bytes("PDL: asset type"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetMainTokenTotalBalance_OracleFailureReverts() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        pt.mint(address(protector), PT_AMOUNT);
        vm.mockCallRevert(
            address(oracle), abi.encodeWithSelector(IPendlePYLpOracle.getPtToAssetRate.selector), "oracle down"
        );

        vm.expectRevert(bytes("oracle down"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetMainTokenTotalBalance_PreviewRedeemFailureReverts() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        pt.mint(address(protector), PT_AMOUNT);
        sy.setAssetInfo(ISYToken.AssetType.TOKEN, UNLISTED_TOKEN);
        vm.mockCallRevert(address(sy), abi.encodeWithSelector(ISYToken.previewRedeem.selector), "SY paused");

        vm.expectRevert(bytes("SY paused"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetMainTokenTotalBalance_MarketFailureReverts() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        pt.mint(address(protector), PT_AMOUNT);
        vm.mockCallRevert(address(market), abi.encodeWithSelector(IPMarket.readTokens.selector), "market down");

        vm.expectRevert(bytes("market down"));
        protector.getMainTokenTotalBalance();
    }

    function test_PerformMultipleActions_ValidMarketStored() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));

        assertEq(protector.reader_data(IProtocolReaderV2(address(reader)), PENDLE_SLOT), abi.encode(address(market)));
        assertTrue(_readerFlags() & bytes32(uint256(1) << PENDLE_SLOT) != 0);
    }

    function test_CheckReaderData_MarketOfEveryFactoryGenerationAccepted() external {
        MockPendleMarketFactory[5] memory factories = [factory, factoryV3, factoryV4, factoryV5, factoryV6];

        for (uint256 i; i < factories.length; i++) {
            market.setFactory(address(factories[i]));
            factories[i].setValidMarket(address(market), true);
            assertTrue(reader.checkReaderData(protector, PENDLE_SLOT, abi.encode(address(market))));
        }
    }

    function test_CheckReaderData_MarketWithUnaccountedAssetAccepted() external {
        sy.setAssetInfo(ISYToken.AssetType.TOKEN, UNLISTED_TOKEN);
        sy.setYieldToken(address(0));

        assertTrue(reader.checkReaderData(protector, PENDLE_SLOT, abi.encode(address(market))));
    }

    function test_CheckReaderData_WrongDataLengthRejected() external view {
        assertFalse(reader.checkReaderData(protector, PENDLE_SLOT, abi.encodePacked(address(market))));
        assertFalse(reader.checkReaderData(protector, PENDLE_SLOT, abi.encode(address(market), uint256(0))));
    }

    function test_PerformMultipleActions_ZeroMarketRejected() external {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(PENDLE_SLOT, abi.encode(address(0)));
        actions[0].reader_index = readerIndex;
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_43"));
        protector.performMultipleActions(actions, "");
    }

    function test_CheckReaderData_WithoutOracleRejected() external {
        ProdReader2 readerWithoutOracle =
            _deployReader(address(router), address(0), address(factory), address(gaugeController));

        assertFalse(readerWithoutOracle.checkReaderData(protector, PENDLE_SLOT, abi.encode(address(market))));
    }

    function test_CheckReaderData_WithoutGaugeControllerRejected() external {
        ProdReader2 readerWithoutGauge = _deployReader(address(router), address(oracle), address(factory), address(0));

        assertFalse(readerWithoutGauge.checkReaderData(protector, PENDLE_SLOT, abi.encode(address(market))));
    }

    function test_CheckReaderData_FactoryCallFailureRejected() external {
        vm.mockCallRevert(address(market), abi.encodeWithSelector(IPMarket.factory.selector), "");

        assertFalse(reader.checkReaderData(protector, PENDLE_SLOT, abi.encode(address(market))));
    }

    function test_CheckReaderData_UnknownFactoryRejected() external {
        MockPendleMarketFactory foreignFactory = new MockPendleMarketFactory();
        market.setFactory(address(foreignFactory));
        foreignFactory.setValidMarket(address(market), true);

        assertFalse(reader.checkReaderData(protector, PENDLE_SLOT, abi.encode(address(market))));
    }

    function test_CheckReaderData_MarketNotRegisteredInFactoryRejected() external {
        factory.setValidMarket(address(market), false);

        assertFalse(reader.checkReaderData(protector, PENDLE_SLOT, abi.encode(address(market))));
    }

    function test_CheckReaderData_FactoryValidationFailureRejected() external {
        vm.mockCallRevert(address(factory), abi.encodeWithSelector(IPendleMarketFactory.isValidMarket.selector), "");

        assertFalse(reader.checkReaderData(protector, PENDLE_SLOT, abi.encode(address(market))));
    }

    /// @dev Chains without some factory generation get address(0) for it (Base has no V1-V4). A market naming
    ///      address(0) as its factory matches that unset entry, and the validity read on the codeless address returns
    ///      no data, so the check stops with an empty revert instead of accepting the market.
    function test_CheckReaderData_MarketClaimingUnsetFactoryNotAccepted() external {
        ProdReader2 readerWithoutFirstFactory =
            _deployReader(address(router), address(oracle), address(0), address(gaugeController));
        market.setFactory(address(0));

        (bool success, bytes memory result) = address(readerWithoutFirstFactory)
            .staticcall(
                abi.encodeCall(ProdReader2.checkReaderData, (protector, PENDLE_SLOT, abi.encode(address(market))))
            );

        assertFalse(success, "the market is not accepted");
        assertEq(result.length, 0, "the empty answer of the codeless factory");
    }

    function test_CheckReaderData_ReadTokensFailureRejected() external {
        vm.mockCallRevert(address(market), abi.encodeWithSelector(IPMarket.readTokens.selector), "");

        assertFalse(reader.checkReaderData(protector, PENDLE_SLOT, abi.encode(address(market))));
    }

    function test_CheckReaderData_ZeroSyRejected() external {
        market.setTokens(address(0), address(pt), address(yt));

        assertFalse(reader.checkReaderData(protector, PENDLE_SLOT, abi.encode(address(market))));
    }

    function test_CheckReaderData_ZeroPtRejected() external {
        market.setTokens(address(sy), address(0), address(yt));

        assertFalse(reader.checkReaderData(protector, PENDLE_SLOT, abi.encode(address(market))));
    }

    function test_CheckReaderData_AssetInfoFailureRejected() external {
        vm.mockCallRevert(address(sy), abi.encodeWithSelector(ISYToken.assetInfo.selector), "");

        assertFalse(reader.checkReaderData(protector, PENDLE_SLOT, abi.encode(address(market))));
    }

    function test_CheckReaderData_LiquidityAssetRejected() external {
        sy.setAssetInfo(ISYToken.AssetType.LIQUIDITY, address(mainToken));

        assertFalse(reader.checkReaderData(protector, PENDLE_SLOT, abi.encode(address(market))));
    }

    function test_CheckReaderData_OracleStateFailureRejected() external {
        vm.mockCallRevert(address(oracle), abi.encodeWithSelector(IPendlePYLpOracle.getOracleState.selector), "");

        assertFalse(reader.checkReaderData(protector, PENDLE_SLOT, abi.encode(address(market))));
    }

    function test_CheckReaderData_CardinalityIncreaseRequiredRejected() external {
        oracle.setOracleState(true, true);

        assertFalse(reader.checkReaderData(protector, PENDLE_SLOT, abi.encode(address(market))));
    }

    function test_CheckReaderData_TwapWindowNotFilledRejected() external {
        oracle.setOracleState(false, false);

        assertFalse(reader.checkReaderData(protector, PENDLE_SLOT, abi.encode(address(market))));
    }

    function test_CheckReaderData_TwapRateFailureRejected() external {
        vm.mockCallRevert(
            address(oracle), abi.encodeCall(IPendlePYLpOracle.getPtToAssetRate, (address(market), uint32(900))), ""
        );

        assertFalse(reader.checkReaderData(protector, PENDLE_SLOT, abi.encode(address(market))));
    }

    function test_CheckReaderData_NotWhitelistedMarketRejected() external {
        gaugeController.setWhitelisted(address(market), false);

        assertFalse(reader.checkReaderData(protector, PENDLE_SLOT, abi.encode(address(market))));
    }

    function test_CheckReaderData_GaugeControllerFailureRejected() external {
        vm.mockCallRevert(
            address(gaugeController), abi.encodeWithSelector(IPGaugeController.isWhitelisted.selector), ""
        );

        assertFalse(reader.checkReaderData(protector, PENDLE_SLOT, abi.encode(address(market))));
    }

    function test_PerformMultipleActions_SamePtInSecondSlotRejected() external {
        MockPendleMarket marketWithSamePt =
            new MockPendleMarket(address(factoryV6), address(sy), address(pt), address(yt));
        factoryV6.setValidMarket(address(marketWithSamePt), true);
        gaugeController.setWhitelisted(address(marketWithSamePt), true);
        _activate(PENDLE_SLOT, abi.encode(address(market)));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(PENDLE_LAST_SLOT, abi.encode(address(marketWithSamePt)));
        actions[0].reader_index = readerIndex;
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_43"));
        protector.performMultipleActions(actions, "");
    }

    function test_PerformMultipleActions_SameMarketRewrittenInItsSlot() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));

        _activate(PENDLE_SLOT, abi.encode(address(market)));

        assertEq(protector.reader_data(IProtocolReaderV2(address(reader)), PENDLE_SLOT), abi.encode(address(market)));
    }

    function test_PerformMultipleActions_OtherPtInSecondSlotStored() external {
        MockToken otherPt = new MockToken("PT USDe 2", "PT-USDe-2", 18, false);
        MockPendleMarket otherMarket =
            new MockPendleMarket(address(factory), address(sy), address(otherPt), address(yt));
        factory.setValidMarket(address(otherMarket), true);
        gaugeController.setWhitelisted(address(otherMarket), true);
        _activate(PENDLE_SLOT, abi.encode(address(market)));

        _activate(PENDLE_LAST_SLOT, abi.encode(address(otherMarket)));

        assertEq(
            protector.reader_data(IProtocolReaderV2(address(reader)), PENDLE_LAST_SLOT),
            abi.encode(address(otherMarket))
        );
    }

    function test_GetActionTypeBySelector_RedeemPyToTokenNeedsCalldataVerification() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));

        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, PENDLE_SLOT, IPActionMiscV3.redeemPyToToken.selector);

        assertEq(uint8(actionType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(callee, address(router));
        assertEq(receiver, address(router));
    }

    function test_GetActionTypeByCalldata_RedeemAfterExpiryAllowedWithIncreaseOrDeltaLimit() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        _expireMarket();

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _redeemCalldata(address(protector), address(yt), PT_AMOUNT, _output(address(mainToken), REDEEM_MIN_OUT))
        );

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(callee, address(router));
        assertEq(receiver, address(router));
    }

    function test_GetActionTypeByCalldata_RedeemAtExpiryTimestampAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        market.setExpiry(block.timestamp);
        oracle.setPtToSyRates(address(market), 0.8e18, 0.8e18);

        (ActionType actionType,,) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _redeemCalldata(address(protector), address(yt), PT_AMOUNT, _output(address(mainToken), REDEEM_MIN_OUT))
        );

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    function test_GetActionTypeByCalldata_RedeemOneSecondBeforeExpiryNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        market.setExpiry(block.timestamp + 1);
        oracle.setPtToSyRates(address(market), 0.8e18, 0.8e18);

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _redeemCalldata(address(protector), address(yt), PT_AMOUNT, _output(address(mainToken), REDEEM_MIN_OUT))
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_RedeemForOtherReceiverNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        _expireMarket();

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _redeemCalldata(OUTSIDER, address(yt), PT_AMOUNT, _output(address(mainToken), REDEEM_MIN_OUT))
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_RedeemThroughOtherYtNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        _expireMarket();
        MockToken otherYt = new MockToken("YT USDe 2", "YT-USDe-2", 18, false);

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _redeemCalldata(
                address(protector), address(otherYt), PT_AMOUNT, _output(address(mainToken), REDEEM_MIN_OUT)
            )
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_RedeemThroughAggregatorOrEthWrapNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        _expireMarket();
        SwapType[2] memory swapTypes = [SwapType.KYBERSWAP, SwapType.ETH_WETH];

        for (uint256 i; i < swapTypes.length; i++) {
            TokenOutput memory output = _output(address(mainToken), REDEEM_MIN_OUT);
            output.pendleSwap = OUTSIDER;
            output.swapData.swapType = swapTypes[i];
            output.swapData.extRouter = OUTSIDER;
            (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
                protector, PENDLE_SLOT, _redeemCalldata(address(protector), address(yt), PT_AMOUNT, output)
            );
            _assertNotAllowed(actionType, callee, receiver);
        }
    }

    function test_GetActionTypeByCalldata_RedeemingSyToOtherTokenNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        _expireMarket();
        TokenOutput memory output = _output(address(mainToken), REDEEM_MIN_OUT);
        output.tokenRedeemSy = address(susde);

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector, PENDLE_SLOT, _redeemCalldata(address(protector), address(yt), PT_AMOUNT, output)
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_RedeemToUnaccountedTokenNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        _expireMarket();

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _redeemCalldata(address(protector), address(yt), PT_AMOUNT, _output(UNLISTED_TOKEN, REDEEM_MIN_OUT))
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_RedeemToNativeAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        _expireMarket();

        (ActionType actionType,,) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _redeemCalldata(address(protector), address(yt), PT_AMOUNT, _output(address(0), REDEEM_MIN_OUT))
        );

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    function test_GetActionTypeByCalldata_RedeemMinimumBelowFairLessLimitNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        _expireMarket();

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _redeemCalldata(address(protector), address(yt), PT_AMOUNT, _output(address(mainToken), REDEEM_MIN_OUT - 1))
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_RedeemWithUnaccountedAssetAndYieldTokenNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        _expireMarket();
        sy.setAssetInfo(ISYToken.AssetType.TOKEN, UNLISTED_TOKEN);
        sy.setYieldToken(makeAddr("unlisted yield token"));

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _redeemCalldata(address(protector), address(yt), PT_AMOUNT, _output(address(mainToken), REDEEM_MIN_OUT))
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_PerformMultipleActions_RedeemPtAfterExpiryPasses() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        pt.mint(address(protector), PT_AMOUNT);
        _expireMarket();
        uint256 navBefore = uint256(protector.getMainTokenTotalBalance());

        _perform(
            _pendleAction(
                address(pt),
                PT_AMOUNT,
                _redeemCalldata(address(protector), address(yt), PT_AMOUNT, _output(address(mainToken), REDEEM_MIN_OUT))
            )
        );

        assertEq(navBefore, 100e18, "matured PT valued one asset each");
        assertEq(pt.balanceOf(address(protector)), 0);
        assertEq(mainToken.balanceOf(address(protector)), 100e18);
        assertEq(pt.allowance(address(protector), address(router)), 0);
        assertEq(uint256(protector.getMainTokenTotalBalance()), 100e18);
    }

    function test_PerformMultipleActions_RedeemPtBeforeExpiryReverts() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        pt.mint(address(protector), PT_AMOUNT);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _pendleAction(
            address(pt),
            PT_AMOUNT,
            _redeemCalldata(address(protector), address(yt), PT_AMOUNT, _output(address(mainToken), REDEEM_MIN_OUT))
        );
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_41"));
        protector.performMultipleActions(actions, "");
    }

    function test_GetActionTypeByCalldata_BuyMinimumBelowFairLessLimitNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        uint256[2] memory minimums = [BUY_MIN_PT_OUT - 1, 0];

        for (uint256 i; i < minimums.length; i++) {
            (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
                protector,
                PENDLE_SLOT,
                _buyCalldata(
                    address(protector),
                    address(market),
                    minimums[i],
                    _approx(),
                    _input(address(mainToken), BUY_AMOUNT_IN),
                    _emptyLimit()
                )
            );
            _assertNotAllowed(actionType, callee, receiver);
        }
    }

    /// @dev A dumped spot makes PT cheaper in SY: at 0.7 SY per PT the spot output of 97 USDe is 110.9 PT. The minimum
    ///      is bound by the TWAP output, 100 PT, so 99 PT pass.
    function test_GetActionTypeByCalldata_BuyMinimumBoundByTwapNotSpot() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        oracle.setPtToSyRates(address(market), 0.7e18, 0.776e18);

        (ActionType actionType,,) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _buyCalldata(
                address(protector),
                address(market),
                BUY_MIN_PT_OUT,
                _approx(),
                _input(address(mainToken), BUY_AMOUNT_IN),
                _emptyLimit()
            )
        );

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    /// @dev 97 sUSDe mint 97 SY, which buy 125 PT at the TWAP; less 1 % is 123.75 PT.
    function test_GetActionTypeByCalldata_BuyWithYieldTokenMinimumFromItsSyDeposit() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));

        (ActionType allowedType,,) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _buyCalldata(
                address(protector), address(market), 123.75e18, _approx(), _input(address(susde), 97e18), _emptyLimit()
            )
        );
        (ActionType refusedType,,) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _buyCalldata(
                address(protector),
                address(market),
                123.75e18 - 1,
                _approx(),
                _input(address(susde), 97e18),
                _emptyLimit()
            )
        );

        assertEq(uint8(allowedType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(uint8(refusedType), uint8(ActionType.NOT_ALLOWED));
    }

    /// @dev With a 5 % limit the minimum may be 95 PT, so it follows the Protector's own limit.
    function test_GetActionTypeByCalldata_BuyMinimumFollowsProtectorDeltaLimit() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        vm.mockCall(address(protector), abi.encodeCall(protector.ACTION_BALANCE_DELTA_LIMIT, ()), abi.encode(5e16));

        (ActionType allowedType,,) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _buyCalldata(
                address(protector),
                address(market),
                95e18,
                _approx(),
                _input(address(mainToken), BUY_AMOUNT_IN),
                _emptyLimit()
            )
        );
        (ActionType refusedType,,) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _buyCalldata(
                address(protector),
                address(market),
                95e18 - 1,
                _approx(),
                _input(address(mainToken), BUY_AMOUNT_IN),
                _emptyLimit()
            )
        );

        assertEq(uint8(allowedType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(uint8(refusedType), uint8(ActionType.NOT_ALLOWED));
    }

    function test_GetActionTypeByCalldata_SellMinimumBelowFairLessLimitNotAllowed() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        uint256[2] memory minimums = [SELL_MIN_OUT - 1, 0];

        for (uint256 i; i < minimums.length; i++) {
            (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
                protector,
                PENDLE_SLOT,
                _sellCalldata(
                    address(protector),
                    address(market),
                    PT_AMOUNT,
                    _output(address(mainToken), minimums[i]),
                    _emptyLimit()
                )
            );
            _assertNotAllowed(actionType, callee, receiver);
        }
    }

    function test_GetActionTypeByCalldata_SellToYieldTokenMinimumFromItsSyRedemption() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _sellCalldata(
                address(protector),
                address(market),
                PT_AMOUNT,
                _output(address(susde), SELL_MIN_SUSDE_OUT - 1),
                _emptyLimit()
            )
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    /// @dev A pumped spot of 0.85 SY per PT would make the spot output 106.25 USDe; the minimum is bound by the TWAP.
    function test_GetActionTypeByCalldata_SellMinimumBoundByTwapNotSpot() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        oracle.setPtToSyRates(address(market), 0.85e18, 0.776e18);

        (ActionType actionType,,) = reader.getActionTypeByCalldata(
            protector,
            PENDLE_SLOT,
            _sellCalldata(
                address(protector), address(market), PT_AMOUNT, _output(address(mainToken), SELL_MIN_OUT), _emptyLimit()
            )
        );

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    /// @dev V22-PG-1, accepted by decision 99 (02.11): the minimum output is checked in an emergency batch too, so an
    ///      emergency sale at a dumped price goes through the maintenance reader instead.
    function test_PerformMultipleActions_EmergencySaleBelowFairMinimumRefused() external {
        _activate(PENDLE_SLOT, abi.encode(address(market)));
        pt.mint(address(protector), PT_AMOUNT);
        router.setPtPrice(0.93e18);
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _pendleAction(
            address(pt),
            PT_AMOUNT,
            _sellCalldata(
                address(protector), address(market), PT_AMOUNT, _output(address(mainToken), 93e18), _emptyLimit()
            )
        );
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY,
            protector,
            keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions))
        );

        vm.prank(PILOT);
        vm.expectRevert(bytes("E_41"));
        protector.performMultipleActions(actions, signature);
    }

    function _deployReader(address pendleRouter, address pendleOracle, address firstFactory, address gauge)
        internal
        returns (ProdReader2)
    {
        return new ProdReader2(
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            pendleRouter,
            pendleOracle,
            firstFactory,
            address(factoryV3),
            address(factoryV4),
            address(factoryV5),
            address(factoryV6),
            gauge,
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
    }

    function _activate(uint8 contractIndex, bytes memory readerData) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(contractIndex, readerData);
        actions[0].reader_index = readerIndex;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
    }

    /// @dev After expiry PT redeems for 1 / PY index SY (PendleYieldToken), and the oracle rates PT at 1 asset
    ///      (PendlePYOracleLib.getPtToAssetRateRaw): at the SY rate of 1.25 that is 0.8 SY per PT.
    function _expireMarket() internal {
        market.setExpiry(block.timestamp);
        vm.warp(block.timestamp + 1 days);
        oracle.setPtToAssetRates(address(market), 1e18, 1e18);
        oracle.setPtToSyRates(address(market), 0.8e18, 0.8e18);
        router.setPtPrice(1e18);
    }

    function _activateAux(uint8 auxIndex) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(auxIndex, hex"00");
        actions[0].reader_index = auxReaderIndex;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
    }

    function _perform(ProtocolAction memory action) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = action;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
    }

    /// @dev The Protector stores only payloads the reader accepted, so a malformed slot exists only as a mocked read.
    function _mockReaderData(uint8 contractIndex, bytes memory readerData) internal {
        vm.mockCall(
            address(protector),
            abi.encodeCall(protector.reader_data, (IProtocolReaderV2(address(reader)), contractIndex)),
            abi.encode(readerData)
        );
    }

    function _readerFlags() internal view returns (bytes32) {
        return bytes32(protector.reader_data(IProtocolReaderV2(address(reader)), type(uint8).max));
    }

    function _assertNotAllowed(ActionType actionType, address callee, address receiver) internal pure {
        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, address(0));
        assertEq(receiver, address(0));
    }
}
