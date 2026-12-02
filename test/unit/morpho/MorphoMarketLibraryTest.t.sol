// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ActionType, ProtectorV2, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IMorphoBase, Id, MarketParams, Market, Position} from "../../../src/interfaces/morpho/IMorphoMarket.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {MorphoMarketLibrary} from "../../../src/protocolReaders/morphoMarketLibrary.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {MorphoTestBase} from "./MorphoTestBase.sol";
import {MockMorphoBlue, MockUtilizationIrm} from "./MorphoMocks.sol";

contract MorphoMarketLibraryTest is MorphoTestBase {
    address internal constant MORPHO_IRM = 0x66F30587FB8D4206918deb78ecA7d5eBbafD06DA;
    address internal constant ORACLE_WETH_USD = 0x282FEB10549fde52bD61A6979424Ddf18A4971A2;
    address internal constant ORACLE_WSTETH_USDC = 0x8e02a9b9Cc29d783b2fCB71C3a72651B591cae31;
    // Morpho.idToMarketParams of USDT_WSTETH_MARKET on Arbitrum at block 518 850 000
    address internal constant ORACLE_WSTETH_USDT = 0x979e4C611e4da2776404fE9346D77e95B01BfD82;
    uint256 internal constant LLTV = 860000000000000000;

    // Allow-listed Arbitrum markets: keccak256(abi.encode(marketParams)) of the params below
    Id internal constant USDC_WETH_MARKET = Id.wrap(0xca83d02be579485cc10945c9597a6141e772f1cf0e0aa28d09a327b6cbd8642c);
    Id internal constant USDC_WSTETH_MARKET =
        Id.wrap(0x33e0c8ab132390822b07e5dc95033cf250c963153320b7ffca73220664da2ea0);
    Id internal constant USDT_WETH_MARKET = Id.wrap(0xac6a118134cc4208a22534b041a83f4ac5ca42e2ab9ea732ee53c44b7deebc62);
    Id internal constant USDT_WSTETH_MARKET =
        Id.wrap(0x209fa1520640f664f59f7c1f955d52e8b81ead826edf439b48254d21d24b97a9);
    Id internal constant ETHEREUM_MARKET = Id.wrap(0x64d65c9a2d91c36d56fbc42d69e979335320169b3df63bf92789e2c8883fcc64);

    uint128 internal constant TOTAL_SUPPLY_ASSETS = 2_000e6;
    uint128 internal constant TOTAL_SUPPLY_SHARES = 2_000e6 * 1e6;
    uint128 internal constant TOTAL_BORROW_ASSETS = 1_000e6;
    uint128 internal constant TOTAL_BORROW_SHARES = 1_000e6 * 1e6;

    MockMorphoBlue internal morpho;
    MockUtilizationIrm internal irm;
    MarketParams internal usdcWethParams = MarketParams(USDC, WETH, ORACLE_WETH_USD, MORPHO_IRM, LLTV);
    MarketParams internal usdcWstethParams = MarketParams(USDC, WSTETH, ORACLE_WSTETH_USDC, MORPHO_IRM, LLTV);
    MarketParams internal usdtWethParams = MarketParams(USDT, WETH, ORACLE_WETH_USD, MORPHO_IRM, LLTV);
    MarketParams internal usdtWstethParams = MarketParams(USDT, WSTETH, ORACLE_WSTETH_USDT, MORPHO_IRM, LLTV);
    bytes internal callbackData = abi.encodeCall(ProtectorV2.performCallbackActions, (new ProtocolAction[](0)));

    function setUp() external {
        morpho = new MockMorphoBlue();
        vm.etch(MORPHO_IRM, address(new MockUtilizationIrm()).code);
        irm = MockUtilizationIrm(MORPHO_IRM);
        _deployMockStand(address(morpho), address(0));

        morpho.setMarket(USDC_WETH_MARKET, usdcWethParams, _marketState(0));
        morpho.setMarket(USDC_WSTETH_MARKET, usdcWstethParams, _marketState(0));
        morpho.setMarket(USDT_WETH_MARKET, usdtWethParams, _marketState(0));
        morpho.setMarket(USDT_WSTETH_MARKET, usdtWstethParams, _marketState(0));
    }

    function test_GetActionTypeBySelector_FlashLoanOnFlashLoanSlotNeedsCalldataVerification() external view {
        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, MORPHO_FLASH_LOAN_INDEX, IMorphoBase.flashLoan.selector);

        assertEq(uint8(actionType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(callee, address(morpho));
        assertEq(receiver, address(morpho));
    }

    function test_GetActionTypeBySelector_FlashLoanOnMarketSlotNotAllowed() external {
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET));

        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, MORPHO_MARKET_INDEX, IMorphoBase.flashLoan.selector);

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeBySelector_FlashLoanWithoutMorphoNotAllowed() external {
        ProdReader1 readerWithoutMorpho = _deployReader(address(0), address(0));

        (ActionType actionType, address callee, address receiver) = readerWithoutMorpho.getActionTypeBySelector(
            protector, MORPHO_FLASH_LOAN_INDEX, IMorphoBase.flashLoan.selector
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeBySelector_MarketCallOnFlashLoanSlotNotAllowed() external view {
        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, MORPHO_FLASH_LOAN_INDEX, IMorphoBase.supply.selector);

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeBySelector_MarketCallOnEmptySlotNotAllowed() external {
        _activate(MORPHO_MARKET_INDEX, hex"00");

        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, MORPHO_MARKET_INDEX, IMorphoBase.supply.selector);

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeBySelector_MarketCallOnZeroMarketIdNotAllowed() external {
        _mockReaderData(MORPHO_MARKET_INDEX, abi.encode(bytes32(0)));

        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, MORPHO_MARKET_INDEX, IMorphoBase.supply.selector);

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeBySelector_LenderAndBorrowerCallsNeedCalldataVerification() external {
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET));
        bytes4[6] memory selectors = [
            IMorphoBase.supply.selector,
            IMorphoBase.withdraw.selector,
            IMorphoBase.supplyCollateral.selector,
            IMorphoBase.borrow.selector,
            IMorphoBase.repay.selector,
            IMorphoBase.withdrawCollateral.selector
        ];

        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeBySelector(protector, MORPHO_MARKET_INDEX, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
            assertEq(callee, address(morpho));
            assertEq(receiver, address(morpho));
        }
    }

    function test_GetActionTypeBySelector_AuthorizationAndLiquidationNotAllowed() external {
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET));
        bytes4[5] memory selectors = [
            IMorphoBase.setAuthorization.selector,
            IMorphoBase.setAuthorizationWithSig.selector,
            IMorphoBase.liquidate.selector,
            IMorphoBase.createMarket.selector,
            IMorphoBase.accrueInterest.selector
        ];

        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeBySelector(protector, MORPHO_MARKET_INDEX, selectors[i]);
            _assertNotAllowed(actionType, callee, receiver);
        }
    }

    function test_GetActionTypeByCalldata_FlashLoanOfBasketTokenAllowedWithCallback() external view {
        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector, MORPHO_FLASH_LOAN_INDEX, abi.encodeCall(IMorphoBase.flashLoan, (USDC, 1_000e6, callbackData))
        );

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_CALLBACK_AND_BALANCE_DELTA_LIMIT));
        assertEq(callee, address(morpho));
        assertEq(receiver, address(morpho));
    }

    function test_GetActionTypeByCalldata_FlashLoanOfActiveAuxTokenAllowedWithCallback() external {
        _setAuxActive(WSTETH_AUX_INDEX, true);

        (ActionType actionType,,) = reader.getActionTypeByCalldata(
            protector, MORPHO_FLASH_LOAN_INDEX, abi.encodeCall(IMorphoBase.flashLoan, (WSTETH, 1 ether, callbackData))
        );

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_CALLBACK_AND_BALANCE_DELTA_LIMIT));
    }

    function test_GetActionTypeByCalldata_FlashLoanOfUnaccountedTokenNotAllowed() external view {
        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector, MORPHO_FLASH_LOAN_INDEX, abi.encodeCall(IMorphoBase.flashLoan, (WSTETH, 1 ether, callbackData))
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_FlashLoanOfZeroAssetsOrZeroTokenNotAllowed() external view {
        (ActionType noAssetsType, address noAssetsCallee, address noAssetsReceiver) = reader.getActionTypeByCalldata(
            protector, MORPHO_FLASH_LOAN_INDEX, abi.encodeCall(IMorphoBase.flashLoan, (USDC, 0, callbackData))
        );
        (ActionType zeroTokenType, address zeroTokenCallee, address zeroTokenReceiver) = reader.getActionTypeByCalldata(
            protector,
            MORPHO_FLASH_LOAN_INDEX,
            abi.encodeCall(IMorphoBase.flashLoan, (address(0), 1_000e6, callbackData))
        );

        _assertNotAllowed(noAssetsType, noAssetsCallee, noAssetsReceiver);
        _assertNotAllowed(zeroTokenType, zeroTokenCallee, zeroTokenReceiver);
    }

    function test_GetActionTypeByCalldata_FlashLoanCallbackOtherThanPerformCallbackActionsNotAllowed() external view {
        (ActionType shortType, address shortCallee, address shortReceiver) = reader.getActionTypeByCalldata(
            protector, MORPHO_FLASH_LOAN_INDEX, abi.encodeCall(IMorphoBase.flashLoan, (USDC, 1_000e6, hex"aabbcc"))
        );
        (ActionType otherType, address otherCallee, address otherReceiver) = reader.getActionTypeByCalldata(
            protector,
            MORPHO_FLASH_LOAN_INDEX,
            abi.encodeCall(
                IMorphoBase.flashLoan,
                (USDC, 1_000e6, abi.encodeCall(ProtectorV2.performMultipleActions, (new ProtocolAction[](0), "")))
            )
        );

        _assertNotAllowed(shortType, shortCallee, shortReceiver);
        _assertNotAllowed(otherType, otherCallee, otherReceiver);
    }

    function test_GetActionTypeByCalldata_FlashLoanOnMarketSlotNotAllowed() external {
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET));

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector, MORPHO_MARKET_INDEX, abi.encodeCall(IMorphoBase.flashLoan, (USDC, 1_000e6, callbackData))
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_FlashLoanWithoutMorphoNotAllowed() external {
        ProdReader1 readerWithoutMorpho = _deployReader(address(0), address(0));

        (ActionType actionType, address callee, address receiver) = readerWithoutMorpho.getActionTypeByCalldata(
            protector, MORPHO_FLASH_LOAN_INDEX, abi.encodeCall(IMorphoBase.flashLoan, (USDC, 1_000e6, callbackData))
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    /// @dev The borrow is backed by 10 WETH at an oracle price of 2 000 USDC: since 3fed4d0e it is health-checked.
    function test_GetActionTypeByCalldata_MarketCallsOfProtectorAllowedWithRounding() external {
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET));
        morpho.setPosition(USDC_WETH_MARKET, address(protector), Position(0, 0, 10 ether));
        vm.etch(ORACLE_WETH_USD, hex"00");
        vm.mockCall(ORACLE_WETH_USD, abi.encodeWithSignature("price()"), abi.encode(2000e24));
        bytes[] memory calls = _marketCalls(usdcWethParams, address(protector), address(protector), "");

        for (uint256 i; i < calls.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeByCalldata(protector, MORPHO_MARKET_INDEX, calls[i]);
            assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
            assertEq(callee, address(morpho));
            assertEq(receiver, address(morpho));
        }
    }

    function test_GetActionTypeByCalldata_MarketCallsOnFlashLoanSlotNotAllowed() external view {
        bytes[] memory calls = _marketCalls(usdcWethParams, address(protector), address(protector), "");

        for (uint256 i; i < calls.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeByCalldata(protector, MORPHO_FLASH_LOAN_INDEX, calls[i]);
            _assertNotAllowed(actionType, callee, receiver);
        }
    }

    function test_GetActionTypeByCalldata_MarketCallsOnEmptyOrZeroSlotNotAllowed() external {
        bytes memory supplyCall = _marketCalls(usdcWethParams, address(protector), address(protector), "")[0];
        _activate(MORPHO_MARKET_INDEX, hex"00");
        _mockReaderData(MORPHO_MARKET_INDEX + 1, abi.encode(bytes32(0)));

        (ActionType emptyType, address emptyCallee, address emptyReceiver) =
            reader.getActionTypeByCalldata(protector, MORPHO_MARKET_INDEX, supplyCall);
        (ActionType zeroType, address zeroCallee, address zeroReceiver) =
            reader.getActionTypeByCalldata(protector, MORPHO_MARKET_INDEX + 1, supplyCall);

        _assertNotAllowed(emptyType, emptyCallee, emptyReceiver);
        _assertNotAllowed(zeroType, zeroCallee, zeroReceiver);
    }

    function test_GetActionTypeByCalldata_MarketCallsForOtherMarketNotAllowed() external {
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET));
        bytes[] memory calls = _marketCalls(usdcWstethParams, address(protector), address(protector), "");

        for (uint256 i; i < calls.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeByCalldata(protector, MORPHO_MARKET_INDEX, calls[i]);
            _assertNotAllowed(actionType, callee, receiver);
        }
    }

    function test_GetActionTypeByCalldata_MarketCallsOnBehalfOfOtherAccountNotAllowed() external {
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET));
        bytes[] memory calls = _marketCalls(usdcWethParams, OUTSIDER, address(protector), "");

        for (uint256 i; i < calls.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeByCalldata(protector, MORPHO_MARKET_INDEX, calls[i]);
            _assertNotAllowed(actionType, callee, receiver);
        }
    }

    function test_GetActionTypeByCalldata_WithdrawBorrowAndWithdrawCollateralToOtherReceiverNotAllowed() external {
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET));
        bytes[] memory calls = _marketCalls(usdcWethParams, address(protector), OUTSIDER, "");

        // withdraw, borrow and withdrawCollateral are the calls that send funds to a receiver
        uint256[3] memory sending = [uint256(1), 3, 5];
        for (uint256 i; i < sending.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeByCalldata(protector, MORPHO_MARKET_INDEX, calls[sending[i]]);
            _assertNotAllowed(actionType, callee, receiver);
        }
    }

    function test_GetActionTypeByCalldata_SupplySupplyCollateralAndRepayWithCallbackDataNotAllowed() external {
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET));
        bytes[] memory calls = _marketCalls(usdcWethParams, address(protector), address(protector), hex"01");

        // supply, supplyCollateral and repay are the calls that run a Morpho callback on the sender
        uint256[3] memory withCallback = [uint256(0), 2, 4];
        for (uint256 i; i < withCallback.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeByCalldata(protector, MORPHO_MARKET_INDEX, calls[withCallback[i]]);
            _assertNotAllowed(actionType, callee, receiver);
        }
    }

    function test_GetActionTypeByCalldata_OtherMorphoCallsOnMarketSlotNotAllowed() external {
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET));

        (ActionType authType, address authCallee, address authReceiver) = reader.getActionTypeByCalldata(
            protector,
            MORPHO_MARKET_INDEX,
            abi.encodeWithSelector(IMorphoBase.setAuthorization.selector, OUTSIDER, true)
        );
        (ActionType liquidateType, address liquidateCallee, address liquidateReceiver) = reader.getActionTypeByCalldata(
            protector,
            MORPHO_MARKET_INDEX,
            abi.encodeWithSelector(IMorphoBase.liquidate.selector, usdcWethParams, OUTSIDER, 1, 0, "")
        );

        _assertNotAllowed(authType, authCallee, authReceiver);
        _assertNotAllowed(liquidateType, liquidateCallee, liquidateReceiver);
    }

    function test_CheckReaderData_AllowListedMarketWithAccountedTokensAccepted() external view {
        assertTrue(reader.checkReaderData(protector, MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET)));
        assertTrue(reader.checkReaderData(protector, MORPHO_MARKET_LAST_INDEX, abi.encode(USDC_WETH_MARKET)));
    }

    function test_CheckReaderData_MarketWithActiveAuxCollateralAccepted() external {
        assertFalse(reader.checkReaderData(protector, MORPHO_MARKET_INDEX, abi.encode(USDC_WSTETH_MARKET)));

        _setAuxActive(WSTETH_AUX_INDEX, true);

        assertTrue(reader.checkReaderData(protector, MORPHO_MARKET_INDEX, abi.encode(USDC_WSTETH_MARKET)));
    }

    function test_CheckReaderData_MarketWithUnaccountedLoanTokenRejected() external view {
        assertFalse(reader.checkReaderData(protector, MORPHO_MARKET_INDEX, abi.encode(USDT_WETH_MARKET)));
    }

    function test_CheckReaderData_PayloadOfWrongLengthRejected() external view {
        assertFalse(
            reader.checkReaderData(
                protector, MORPHO_MARKET_INDEX, abi.encodePacked(Id.unwrap(USDC_WETH_MARKET), uint8(0))
            )
        );
        assertFalse(
            reader.checkReaderData(
                protector, MORPHO_MARKET_INDEX, abi.encodePacked(bytes31(Id.unwrap(USDC_WETH_MARKET)))
            )
        );
    }

    function test_CheckReaderData_ZeroMarketIdRejected() external view {
        assertFalse(reader.checkReaderData(protector, MORPHO_MARKET_INDEX, abi.encode(bytes32(0))));
    }

    function test_CheckReaderData_MarketOutsideChainAllowListRejected() external {
        morpho.setMarket(ETHEREUM_MARKET, usdcWethParams, _marketState(0));

        assertFalse(reader.checkReaderData(protector, MORPHO_MARKET_INDEX, abi.encode(ETHEREUM_MARKET)));

        vm.chainId(56);
        assertFalse(reader.checkReaderData(protector, MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET)));
    }

    function test_CheckReaderData_MarketNotCreatedOnMorphoRejected() external {
        morpho.setMarket(
            USDC_WETH_MARKET, MarketParams(address(0), address(0), address(0), address(0), 0), _marketState(0)
        );
        assertFalse(reader.checkReaderData(protector, MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET)));

        Market memory notCreated;
        morpho.setMarket(USDC_WETH_MARKET, usdcWethParams, notCreated);
        assertFalse(reader.checkReaderData(protector, MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET)));
    }

    function test_CheckReaderData_MarketStoredInAnotherSlotOfRangeRejected() external {
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET));

        assertFalse(reader.checkReaderData(protector, MORPHO_MARKET_LAST_INDEX, abi.encode(USDC_WETH_MARKET)));
        assertTrue(reader.checkReaderData(protector, MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET)));
    }

    function test_GetAllowedMarkets_EverySupportedChainHasUniqueNonZeroIds() external pure {
        uint256[6] memory chains = [uint256(1), 8453, 137, 42161, 10, 4663];

        for (uint256 c; c < chains.length; c++) {
            bytes32[] memory markets = MorphoMarketLibrary.getAllowedMarkets(chains[c]);
            assertGt(markets.length, 0);
            for (uint256 i; i < markets.length; i++) {
                assertTrue(markets[i] != bytes32(0));
                for (uint256 j; j < i; j++) {
                    assertTrue(markets[i] != markets[j]);
                }
            }
        }
        assertEq(MorphoMarketLibrary.getAllowedMarkets(56).length, 0);
    }

    function test_GetTokenBalances_SlotWithoutMarketReportsNothing() external {
        _activate(MORPHO_MARKET_INDEX, hex"00");

        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, _readerFlags());

        assertEq(tokens.length, 0);
    }

    function test_GetTokenBalances_CorruptedSlotRevertsInsteadOfReportingNothing() external {
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET));
        bytes32 flags = _readerFlags();

        _mockReaderData(MORPHO_MARKET_INDEX, abi.encodePacked(bytes31(Id.unwrap(USDC_WETH_MARKET))));
        vm.expectRevert(bytes("MRPM: data"));
        reader.getTokenBalances(protector, flags);

        _mockReaderData(MORPHO_MARKET_INDEX, abi.encode(bytes32(0)));
        vm.expectRevert(bytes("MRPM: market"));
        reader.getTokenBalances(protector, flags);
    }

    function test_GetTokenBalances_EmptyPositionReportsNothing() external {
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET));

        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, _readerFlags());

        assertEq(tokens.length, 0);
    }

    function test_GetTokenBalances_CollateralReportedAsIs() external {
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET));
        morpho.setPosition(USDC_WETH_MARKET, address(protector), Position(0, 0, 1.5 ether));

        (uint256 collateral, uint256 collateralDebt) = _reported(WETH);
        (uint256 supplied, uint256 debt) = _reported(USDC);

        assertEq(collateral, 1.5 ether);
        assertEq(collateralDebt, 0);
        assertEq(supplied, 0);
        assertEq(debt, 0);
    }

    function test_GetTokenBalances_SupplyAndDebtConvertedAtMarketShareRate() external {
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET));
        morpho.setPosition(USDC_WETH_MARKET, address(protector), Position(500e6 * 1e6, 200e6 * 1e6, 1 ether));

        (uint256 supplied, uint256 debt) = _reported(USDC);
        (uint256 collateral,) = _reported(WETH);

        // A quarter of the supply shares and a fifth of the borrow shares, no time elapsed since the last update
        assertEq(supplied, 500e6);
        assertEq(debt, 200e6);
        assertEq(collateral, 1 ether);
    }

    function test_GetTokenBalances_DustSharesRoundSupplyDownAndDebtUp() external {
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET));
        morpho.setPosition(USDC_WETH_MARKET, address(protector), Position(1, 1, 1 ether));

        (uint256 supplied, uint256 debt) = _reported(USDC);

        // One share is worth 1e-6 of a unit on either side
        assertEq(supplied, 0);
        assertEq(debt, 1);
    }

    function test_GetTokenBalances_InterestAccruedWithThreeTermTaylorSinceLastUpdate() external {
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET));
        morpho.setMarket(USDC_WETH_MARKET, usdcWethParams, _marketState(0));
        morpho.setPosition(USDC_WETH_MARKET, address(protector), Position(500e6 * 1e6, 200e6 * 1e6, 1 ether));
        irm.setRateAtFullUtilization(USDC_WETH_MARKET, 2e14);
        vm.warp(block.timestamp + 1000);

        (uint256 supplied, uint256 debt) = _reported(USDC);

        // 50% utilization gives 1e14 per second, x = 0.1 over 1000 s: x + x^2/2 + x^3/6 = 0.105166666666666666
        uint256 interest = 105_166_666;
        assertEq(supplied, Math.mulDiv(500e6 * 1e6, TOTAL_SUPPLY_ASSETS + interest + 1, TOTAL_SUPPLY_SHARES + 1e6));
        assertEq(
            debt,
            Math.mulDiv(200e6 * 1e6, TOTAL_BORROW_ASSETS + interest + 1, TOTAL_BORROW_SHARES + 1e6, Math.Rounding.Ceil)
        );
        assertApproxEqAbs(supplied, 500e6 + interest / 4, 1);
        assertApproxEqAbs(debt, 200e6 + interest / 5, 1);
    }

    function test_GetTokenBalances_MarketFeeMintedToRecipientDilutesSupply() external {
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET));
        morpho.setMarket(USDC_WETH_MARKET, usdcWethParams, _marketState(0.1e18));
        morpho.setPosition(USDC_WETH_MARKET, address(protector), Position(500e6 * 1e6, 200e6 * 1e6, 1 ether));
        irm.setRateAtFullUtilization(USDC_WETH_MARKET, 2e14);
        vm.warp(block.timestamp + 1000);

        (uint256 supplied, uint256 debt) = _reported(USDC);

        uint256 interest = 105_166_666;
        uint256 feeAmount = 10_516_666;
        uint256 feeShares =
            Math.mulDiv(feeAmount, TOTAL_SUPPLY_SHARES + 1e6, TOTAL_SUPPLY_ASSETS + interest - feeAmount + 1);
        assertEq(
            supplied,
            Math.mulDiv(500e6 * 1e6, TOTAL_SUPPLY_ASSETS + interest + 1, TOTAL_SUPPLY_SHARES + feeShares + 1e6)
        );
        assertApproxEqAbs(supplied, 500e6 + (interest - feeAmount) / 4, 1);
        assertApproxEqAbs(debt, 200e6 + interest / 5, 1);
    }

    function test_GetTokenBalances_NoInterestWithoutIrmOrElapsedTime() external {
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET));
        MarketParams memory withoutIrm = usdcWethParams;
        withoutIrm.irm = address(0);
        morpho.setMarket(USDC_WETH_MARKET, withoutIrm, _marketState(0.1e18));
        morpho.setPosition(USDC_WETH_MARKET, address(protector), Position(500e6 * 1e6, 200e6 * 1e6, 1 ether));
        vm.warp(block.timestamp + 365 days);

        (uint256 suppliedWithoutIrm, uint256 debtWithoutIrm) = _reported(USDC);

        Market memory updatedNow = _marketState(0.1e18);
        updatedNow.lastUpdate = uint128(block.timestamp);
        morpho.setMarket(USDC_WETH_MARKET, usdcWethParams, updatedNow);
        irm.setRateAtFullUtilization(USDC_WETH_MARKET, 2e14);

        (uint256 suppliedUpdatedNow, uint256 debtUpdatedNow) = _reported(USDC);

        assertEq(suppliedWithoutIrm, 500e6);
        assertEq(debtWithoutIrm, 200e6);
        assertEq(suppliedUpdatedNow, 500e6);
        assertEq(debtUpdatedNow, 200e6);
    }

    function test_GetTokenBalances_LenderOnlyPositionInMarketWithUnaccountedCollateralReported() external {
        _setAuxActive(WSTETH_AUX_INDEX, true);
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WSTETH_MARKET));
        _setAuxActive(WSTETH_AUX_INDEX, false);
        morpho.setPosition(USDC_WSTETH_MARKET, address(protector), Position(500e6 * 1e6, 0, 0));

        (uint256 supplied,) = _reported(USDC);

        assertEq(supplied, 500e6);
        assertEq(protector.getMainTokenTotalBalance(), 500e6);
    }

    /// @dev R-LEND-12: Morpho supplyCollateral takes any onBehalf without authorization, so anyone can do this.
    function test_GetTokenBalances_OutsiderCollateralInUnaccountedTokenKeepsLenderSupplyInNav() external {
        _setAuxActive(WSTETH_AUX_INDEX, true);
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WSTETH_MARKET));
        _setAuxActive(WSTETH_AUX_INDEX, false);
        morpho.setPosition(USDC_WSTETH_MARKET, address(protector), Position(500e6 * 1e6, 0, 0));
        int256 navBefore = protector.getMainTokenTotalBalance();

        morpho.setPosition(USDC_WSTETH_MARKET, address(protector), Position(500e6 * 1e6, 0, 1));

        (uint256 supplied,) = _reported(USDC);
        assertEq(supplied, 500e6);
        assertEq(protector.getMainTokenTotalBalance(), navBefore);
    }

    /// @dev R-LEND-12, the loan-token leg: Morpho supply takes any onBehalf without authorization.
    function test_GetTokenBalances_OutsiderSupplyInUnaccountedLoanTokenKeepsCollateralInNav() external {
        _setAuxActive(USDT_AUX_INDEX, true);
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDT_WETH_MARKET));
        _setAuxActive(USDT_AUX_INDEX, false);
        morpho.setPosition(USDT_WETH_MARKET, address(protector), Position(0, 0, 1 ether));
        int256 navBefore = protector.getMainTokenTotalBalance();

        morpho.setPosition(USDT_WETH_MARKET, address(protector), Position(1e6, 0, 1 ether));

        (uint256 collateral,) = _reported(WETH);
        assertEq(collateral, 1 ether);
        assertEq(navBefore, 3000e6);
        assertEq(protector.getMainTokenTotalBalance(), navBefore);
    }

    /// @dev R-LEND-1: the collateral leg is unpriceable, the debt in a basket token must still lower NAV.
    function test_GetTokenBalances_DebtReportedWhenCollateralTokenUnaccounted() external {
        _setAuxActive(WSTETH_AUX_INDEX, true);
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WSTETH_MARKET));
        _setAuxActive(WSTETH_AUX_INDEX, false);
        usdc.mint(address(protector), 200e6);
        morpho.setPosition(USDC_WSTETH_MARKET, address(protector), Position(0, 200e6 * 1e6, 1 ether));

        (, uint256 debt) = _reported(USDC);

        assertEq(debt, 200e6);
        assertEq(protector.getMainTokenTotalBalance(), 0);
    }

    /// @dev V22-LEND-1 = R-LEND-7, accepted as Low (decisions 142, 164): a debt in an unaccounted loan token drops the
    ///      whole market from NAV, the accounted WETH collateral with it.
    function test_GetTokenBalances_DebtInUnaccountedLoanTokenDropsTheMarket() external {
        _setAuxActive(USDT_AUX_INDEX, true);
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDT_WETH_MARKET));
        _setAuxActive(USDT_AUX_INDEX, false);
        morpho.setPosition(USDT_WETH_MARKET, address(protector), Position(0, 500e6 * 1e6, 1 ether));

        (uint256 collateral, uint256 debt) = _reported(WETH);
        assertEq(collateral + debt, 0, "nothing of the market is reported");
        assertEq(protector.getMainTokenTotalBalance(), 0, "NAV holds neither the collateral nor the debt");
    }

    function test_GetTokenBalances_LenderAndBorrowerInOneMarketReportedAsAssetAndDebt() external {
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET));
        morpho.setPosition(USDC_WETH_MARKET, address(protector), Position(500e6 * 1e6, 200e6 * 1e6, 1 ether));
        usdc.mint(address(protector), 200e6);

        (uint256 supplied, uint256 debt) = _reported(USDC);
        (uint256 collateral,) = _reported(WETH);

        assertEq(supplied, 500e6);
        assertEq(debt, 200e6);
        assertEq(collateral, 1 ether);
        assertEq(protector.getMainTokenTotalBalance(), 500e6 + 3000e6);
    }

    function test_GetTokenBalances_UnaccountedCollateralKeepsSupplyAndDebt() external {
        _setAuxActive(WSTETH_AUX_INDEX, true);
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WSTETH_MARKET));
        _setAuxActive(WSTETH_AUX_INDEX, false);
        usdc.mint(address(protector), 200e6);
        morpho.setPosition(USDC_WSTETH_MARKET, address(protector), Position(500e6 * 1e6, 200e6 * 1e6, 1 ether));

        (uint256 supplied, uint256 debt) = _reported(USDC);
        (uint256 collateral, uint256 collateralDebt) = _reported(WSTETH);

        assertEq(supplied, 500e6);
        assertEq(debt, 200e6);
        assertEq(collateral + collateralDebt, 0);
        assertEq(protector.getMainTokenTotalBalance(), 200e6 + 500e6 - 200e6);
    }

    function test_GetTokenBalances_DustSupplyInUnaccountedLoanTokenKeepsCollateral() external {
        _setAuxActive(USDT_AUX_INDEX, true);
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDT_WETH_MARKET));
        _setAuxActive(USDT_AUX_INDEX, false);
        morpho.setPosition(USDT_WETH_MARKET, address(protector), Position(1, 0, 1 ether));

        (uint256 collateral,) = _reported(WETH);
        (uint256 supplied, uint256 debt) = _reported(USDT);

        // One supply share is worth 1e-6 of a USDT unit and rounds down to nothing
        assertEq(collateral, 1 ether);
        assertEq(supplied + debt, 0);
        assertEq(protector.getMainTokenTotalBalance(), 3000e6);
    }

    function test_GetTokenBalances_BothLegsAccountedWithoutDebtReportedAsIs() external {
        _setAuxActive(USDT_AUX_INDEX, true);
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDT_WETH_MARKET));
        morpho.setPosition(USDT_WETH_MARKET, address(protector), Position(500e6 * 1e6, 0, 1 ether));

        (uint256 supplied, uint256 debt) = _reported(USDT);
        (uint256 collateral,) = _reported(WETH);

        assertEq(supplied, 500e6);
        assertEq(debt, 0);
        assertEq(collateral, 1 ether);
        assertEq(protector.getMainTokenTotalBalance(), 500e6 + 3000e6);
    }

    function test_PerformMultipleActions_RemovingAuxSlotOfMorphoCollateralUnderDebtRefused() external {
        _setAuxActive(WSTETH_AUX_INDEX, true);
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WSTETH_MARKET));
        usdc.mint(address(protector), 200e6);
        morpho.setPosition(USDC_WSTETH_MARKET, address(protector), Position(0, 200e6 * 1e6, 1 ether));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(WSTETH_AUX_INDEX, "");
        actions[0].reader_index = auxReaderIndex;
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_55"));
        protector.performMultipleActions(actions, "");
    }

    /// @dev R-LEND-1: an emergency removal of the collateral's aux slot leaves the USDC debt in NAV.
    function test_GetMainTokenTotalBalance_DebtKeptAfterEmergencyRemovalOfCollateralAux() external {
        _setAuxActive(WSTETH_AUX_INDEX, true);
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WSTETH_MARKET));
        usdc.mint(address(protector), 200e6);
        morpho.setPosition(USDC_WSTETH_MARKET, address(protector), Position(0, 200e6 * 1e6, 1 ether));
        int256 navBefore = protector.getMainTokenTotalBalance();

        _setAuxActiveInEmergency(WSTETH_AUX_INDEX, false);

        (, uint256 debt) = _reported(USDC);
        assertEq(navBefore, 3600e6);
        assertEq(debt, 200e6);
        assertEq(protector.getMainTokenTotalBalance(), 0);
    }

    /// @dev V22-LEND-1, emergency path, accepted (decision 137, accepted-findings "An emergency action may leave the
    ///      NAV incomplete"): after an emergency removal of the loan token's aux slot the market report is emptied, the
    ///      accounted WETH collateral with it.
    function test_GetMainTokenTotalBalance_EmergencyRemovalOfLoanTokenDropsTheMarket() external {
        _setAuxActive(USDT_AUX_INDEX, true);
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDT_WETH_MARKET));
        MockToken(USDT).mint(address(protector), 500e6);
        morpho.setPosition(USDT_WETH_MARKET, address(protector), Position(0, 500e6 * 1e6, 1 ether));
        int256 navBefore = protector.getMainTokenTotalBalance();

        _setAuxActiveInEmergency(USDT_AUX_INDEX, false);

        assertEq(navBefore, 3000e6);
        assertEq(protector.getMainTokenTotalBalance(), 0, "collateral, debt and the USDT left the NAV");
    }

    /// @dev V22-LEND-1 = R-LEND-7, regular path, accepted as Low (decisions 142, 164): with both aux slots dropped
    ///      while the market is empty, collateral posted for the Protector from outside (Morpho supplyCollateral takes
    ///      any onBehalf) lets a regular batch borrow the unaccounted loan token, and the debt never reaches NAV.
    ///      The wstETH/USDT oracle reads 3 600 USDT, so 5 000 USDT against 3 wstETH passes the 1.05 check.
    function test_PerformMultipleActions_BorrowOfUnaccountedLoanTokenStaysOutOfNav() external {
        vm.etch(ORACLE_WSTETH_USDT, hex"00");
        vm.mockCall(ORACLE_WSTETH_USDT, abi.encodeWithSignature("price()"), abi.encode(3600e24));
        _setAuxActive(WSTETH_AUX_INDEX, true);
        _setAuxActive(USDT_AUX_INDEX, true);
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDT_WSTETH_MARKET));
        _setAuxActive(WSTETH_AUX_INDEX, false);
        _setAuxActive(USDT_AUX_INDEX, false);
        morpho.setPosition(USDT_WSTETH_MARKET, address(protector), Position(0, 0, 3 ether));
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _protocolAction(
            MORPHO_MARKET_INDEX,
            address(0),
            0,
            abi.encodeCall(IMorphoBase.borrow, (usdtWstethParams, 5_000e6, 0, address(protector), address(protector)))
        );
        int256 navBefore = protector.getMainTokenTotalBalance();

        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");

        assertEq(MockToken(USDT).balanceOf(address(protector)), 5_000e6, "the loan is paid out");
        assertEq(protector.getMainTokenTotalBalance(), navBefore, "neither the loan nor the debt reaches NAV");
    }

    function test_PerformMultipleActions_RemovingAuxSlotOfMorphoLoanTokenUnderDebtRefused() external {
        _setAuxActive(USDT_AUX_INDEX, true);
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDT_WETH_MARKET));
        MockToken(USDT).mint(address(protector), 500e6);
        morpho.setPosition(USDT_WETH_MARKET, address(protector), Position(0, 500e6 * 1e6, 1 ether));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(USDT_AUX_INDEX, "");
        actions[0].reader_index = auxReaderIndex;
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_55"));
        protector.performMultipleActions(actions, "");
    }

    function _setAuxActiveInEmergency(uint8 auxIndex, bool active) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(auxIndex, active ? bytes(hex"00") : bytes(""));
        actions[0].reader_index = auxReaderIndex;
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY,
            protector,
            keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions))
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);
    }

    function _marketState(uint128 fee) internal view returns (Market memory) {
        return Market({
            totalSupplyAssets: TOTAL_SUPPLY_ASSETS,
            totalSupplyShares: TOTAL_SUPPLY_SHARES,
            totalBorrowAssets: TOTAL_BORROW_ASSETS,
            totalBorrowShares: TOTAL_BORROW_SHARES,
            lastUpdate: uint128(block.timestamp),
            fee: fee
        });
    }

    /// @dev Calls in the order supply, withdraw, supplyCollateral, borrow, repay, withdrawCollateral.
    function _marketCalls(
        MarketParams memory marketParams,
        address onBehalf,
        address receiver,
        bytes memory morphoCallbackData
    ) internal pure returns (bytes[] memory calls) {
        calls = new bytes[](6);
        calls[0] =
            abi.encodeWithSelector(IMorphoBase.supply.selector, marketParams, 100e6, 0, onBehalf, morphoCallbackData);
        calls[1] = abi.encodeWithSelector(IMorphoBase.withdraw.selector, marketParams, 100e6, 0, onBehalf, receiver);
        calls[2] = abi.encodeWithSelector(
            IMorphoBase.supplyCollateral.selector, marketParams, 1 ether, onBehalf, morphoCallbackData
        );
        calls[3] = abi.encodeWithSelector(IMorphoBase.borrow.selector, marketParams, 100e6, 0, onBehalf, receiver);
        calls[4] =
            abi.encodeWithSelector(IMorphoBase.repay.selector, marketParams, 100e6, 0, onBehalf, morphoCallbackData);
        calls[5] =
            abi.encodeWithSelector(IMorphoBase.withdrawCollateral.selector, marketParams, 1 ether, onBehalf, receiver);
    }
}
