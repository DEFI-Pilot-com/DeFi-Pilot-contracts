// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtectorV2, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {IComet} from "../../../src/interfaces/compound/IComet.sol";
import {AssetInfo} from "../../../src/interfaces/compound/IAssetList.sol";
import {ICompoundConfigurator} from "../../../src/interfaces/compound/ICompoundConfigurator.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {CometTotalsBasic, ICometFull} from "./ICometFull.sol";
import {LendingForkTestBase} from "./LendingForkTestBase.sol";

contract CompoundCometLibraryTest is LendingForkTestBase {
    address internal constant COMET_USDC = 0x9c4ec768c28520B50860ea7a15bd7213a9fF58bf;
    address internal constant COMET_USDT = 0xd98Be00b5D27fc98112BdE293e487f8D4cA57d07;
    address internal constant COMET_USDCE = 0xA5EDBDD9646f8dFF606d7448e414884C7d905dCA;
    address internal constant COMET_WETH = 0x6f7D514bbD4aFf3BcD1140B7344b32f063dEe486;

    uint8 internal constant COMET_INDEX = 13;
    uint8 internal constant SECOND_COMET_INDEX = 14;
    uint256 internal constant BASE_INDEX_SCALE = 1e15;
    uint256 internal constant FACTOR_SCALE = 1e18;

    bytes4 internal constant SUPPLY = IComet.supply.selector;
    bytes4 internal constant WITHDRAW = IComet.withdraw.selector;
    // Comet custom errors reach the caller as the raw selector inside the Protector's revert string
    bytes4 internal constant NOT_COLLATERALIZED = bytes4(keccak256("NotCollateralized()"));
    bytes4 internal constant PAUSED = bytes4(keccak256("Paused()"));

    function setUp() public override {
        super.setUp();
        _perform(_activate(readerIndex, COMET_INDEX, abi.encode(COMET_USDC)));
    }

    function test_GetActionTypeBySelector_SupplyAndWithdrawGoToCalldataCheck() external view {
        bytes4[2] memory selectors = [SUPPLY, WITHDRAW];
        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee, address payee) =
                reader.getActionTypeBySelector(protector, COMET_INDEX, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED), "selector type");
            assertEq(callee, COMET_USDC, "callee is the slot's Comet");
            assertEq(payee, COMET_USDC, "approval goes to the slot's Comet");
        }
    }

    function test_GetActionTypeBySelector_OtherCometFunctionsRefused() external view {
        bytes4[12] memory selectors = [
            bytes4(keccak256("supplyTo(address,address,uint256)")),
            bytes4(keccak256("supplyFrom(address,address,address,uint256)")),
            bytes4(keccak256("withdrawTo(address,address,uint256)")),
            bytes4(keccak256("withdrawFrom(address,address,address,uint256)")),
            bytes4(keccak256("transfer(address,uint256)")),
            bytes4(keccak256("transferFrom(address,address,uint256)")),
            bytes4(keccak256("transferAsset(address,address,uint256)")),
            bytes4(keccak256("transferAssetFrom(address,address,address,uint256)")),
            bytes4(keccak256("allow(address,bool)")),
            bytes4(keccak256("approve(address,uint256)")),
            bytes4(keccak256("absorb(address,address[])")),
            bytes4(keccak256("buyCollateral(address,uint256,uint256,address)"))
        ];
        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee, address payee) =
                reader.getActionTypeBySelector(protector, COMET_INDEX, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), "selector refused");
            assertEq(callee, address(0), "no callee");
            assertEq(payee, address(0), "no approval receiver");
        }
    }

    function test_GetActionTypeBySelector_SlotWithoutCometRefused() external {
        _perform(_activate(readerIndex, SECOND_COMET_INDEX, hex"00"));

        (ActionType actionType, address callee, address payee) =
            reader.getActionTypeBySelector(protector, SECOND_COMET_INDEX, SUPPLY);

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, address(0));
        assertEq(payee, address(0));
    }

    function test_GetActionTypeBySelector_ZeroCometInSlotRefused() external {
        _mockSlotData(COMET_INDEX, abi.encode(address(0)));

        (ActionType actionType, address callee,) = reader.getActionTypeBySelector(protector, COMET_INDEX, SUPPLY);

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, address(0));
    }

    function test_GetActionTypeByCalldata_AccountedAssetAllowed() external view {
        _assertAllowed(COMET_INDEX, abi.encodeWithSelector(SUPPLY, USDC, 1e6), COMET_USDC);
        _assertAllowed(COMET_INDEX, abi.encodeWithSelector(WITHDRAW, USDC, type(uint256).max), COMET_USDC);
        _assertAllowed(COMET_INDEX, abi.encodeWithSelector(SUPPLY, WETH, 1 ether), COMET_USDC);
        _assertAllowed(COMET_INDEX, abi.encodeWithSelector(WITHDRAW, WETH, 1 ether), COMET_USDC);
        _assertAllowed(COMET_INDEX, abi.encodeWithSelector(SUPPLY, WBTC, 1e8), COMET_USDC);
    }

    function test_GetActionTypeByCalldata_UnaccountedAssetRefused() external view {
        _assertRefused(COMET_INDEX, abi.encodeWithSelector(SUPPLY, ARB, 1e18));
        _assertRefused(COMET_INDEX, abi.encodeWithSelector(WITHDRAW, ARB, 1e18));
        _assertRefused(COMET_INDEX, abi.encodeWithSelector(SUPPLY, address(noMarketToken), 1e18));
        _assertRefused(COMET_INDEX, abi.encodeWithSelector(SUPPLY, address(0), 1e18));
    }

    function test_GetActionTypeByCalldata_NonCanonicalLengthRefused() external view {
        _assertRefused(COMET_INDEX, bytes.concat(abi.encodeWithSelector(SUPPLY, USDC, 1e6), bytes32(0)));
        _assertRefused(COMET_INDEX, abi.encodeWithSelector(WITHDRAW, USDC));
        _assertRefused(COMET_INDEX, abi.encodeWithSignature("supplyTo(address,address,uint256)", STRANGER, USDC, 1e6));
    }

    function test_GetActionTypeByCalldata_OtherSelectorOfSameLengthRefused() external view {
        _assertRefused(COMET_INDEX, abi.encodeWithSignature("transfer(address,uint256)", STRANGER, 1e6));
        _assertRefused(COMET_INDEX, abi.encodeWithSignature("allow(address,bool)", STRANGER, true));
    }

    function test_GetActionTypeByCalldata_SlotWithoutCometRefused() external {
        _perform(_activate(readerIndex, SECOND_COMET_INDEX, hex"00"));

        _assertRefused(SECOND_COMET_INDEX, abi.encodeWithSelector(SUPPLY, USDC, 1e6));
    }

    function test_GetActionTypeByCalldata_ZeroCometInSlotRefused() external {
        _mockSlotData(COMET_INDEX, abi.encode(address(0)));

        _assertRefused(COMET_INDEX, abi.encodeWithSelector(SUPPLY, USDC, 1e6));
    }

    function test_CheckReaderData_CometWithAccountedBaseAccepted() external view {
        assertTrue(reader.checkReaderData(protector, SECOND_COMET_INDEX, abi.encode(COMET_WETH)), "basket base");
        assertTrue(reader.checkReaderData(protector, SECOND_COMET_INDEX, abi.encode(COMET_USDT)), "aux base");
    }

    function test_CheckReaderData_CometWithUnaccountedBaseRefused() external view {
        assertFalse(reader.checkReaderData(protector, SECOND_COMET_INDEX, abi.encode(COMET_USDCE)));
    }

    function test_CheckReaderData_AddressUnknownToConfiguratorRefused() external view {
        assertFalse(reader.checkReaderData(protector, SECOND_COMET_INDEX, abi.encode(USDC)));
    }

    function test_CheckReaderData_ConfiguratorFailureRefused() external {
        vm.mockCallRevert(
            COMPOUND_CONFIGURATOR, abi.encodeWithSelector(ICompoundConfigurator.getConfiguration.selector), "down"
        );

        assertFalse(reader.checkReaderData(protector, SECOND_COMET_INDEX, abi.encode(COMET_WETH)));
    }

    function test_CheckReaderData_MalformedPayloadRefused() external view {
        assertFalse(reader.checkReaderData(protector, SECOND_COMET_INDEX, abi.encodePacked(bytes31(0))), "31 bytes");
        assertFalse(
            reader.checkReaderData(protector, SECOND_COMET_INDEX, abi.encode(COMET_WETH, COMET_WETH)), "64 bytes"
        );
        assertFalse(reader.checkReaderData(protector, SECOND_COMET_INDEX, abi.encode(address(0))), "zero Comet");
    }

    function test_CheckReaderData_CometAlreadyInAnotherSlotRefused() external view {
        assertFalse(reader.checkReaderData(protector, SECOND_COMET_INDEX, abi.encode(COMET_USDC)));
    }

    function test_CheckReaderData_RewritingOwnSlotAccepted() external view {
        assertTrue(reader.checkReaderData(protector, COMET_INDEX, abi.encode(COMET_USDC)));
    }

    function test_CheckReaderData_ChainWithoutCompoundNeverAccepts() external {
        ProdReader1 readerWithoutCompound = _deployReader(address(0), address(0), address(0));

        // the configurator lookup calls an address without code and reverts without data
        vm.expectRevert(bytes(""));
        readerWithoutCompound.checkReaderData(protector, SECOND_COMET_INDEX, abi.encode(COMET_WETH));
    }

    function test_GetTokenBalances_ReportsCollateralAndDebtAsComet() external {
        _perform(_action(COMET_INDEX, WETH, 2 ether, abi.encodeWithSelector(SUPPLY, WETH, 2 ether)));
        _perform(_action(COMET_INDEX, address(0), 0, abi.encodeWithSelector(WITHDRAW, USDC, 1_000e6)));

        uint256 collateral = IComet(COMET_USDC).collateralBalanceOf(address(protector), WETH);
        assertEq(_reported(WETH, false), collateral, "collateral");
        assertEq(_reported(USDC, true), IComet(COMET_USDC).borrowBalanceOf(address(protector)), "base debt");
        assertEq(_reported(USDC, false), 0, "no base supply next to a borrow");
        assertEq(protector.getMainTokenTotalBalance(), _navFromComet());
    }

    function test_GetTokenBalances_BaseSupplyIsPrincipalTimesAccruedIndex() external {
        _perform(_action(COMET_INDEX, USDC, 10_000e6, abi.encodeWithSelector(SUPPLY, USDC, 10_000e6)));
        vm.warp(block.timestamp + 30 days);

        uint256 reported = _reported(USDC, false);
        ICometFull(COMET_USDC).accrueAccount(address(protector));
        (int104 principal,,,,) = ICometFull(COMET_USDC).userBasic(address(protector));
        uint256 expected =
            uint256(uint104(principal)) * ICometFull(COMET_USDC).totalsBasic().baseSupplyIndex / BASE_INDEX_SCALE;

        assertEq(reported, expected, "present value of the supply principal");
        assertGt(reported, 10_000e6, "supply earned interest without any interaction");
    }

    function test_GetTokenBalances_BaseDebtIsPrincipalTimesAccruedIndex() external {
        _perform(_action(COMET_INDEX, WETH, 2 ether, abi.encodeWithSelector(SUPPLY, WETH, 2 ether)));
        _perform(_action(COMET_INDEX, address(0), 0, abi.encodeWithSelector(WITHDRAW, USDC, 1_000e6)));
        vm.warp(block.timestamp + 30 days);

        uint256 reported = _reported(USDC, true);
        ICometFull(COMET_USDC).accrueAccount(address(protector));
        (int104 principal,,,,) = ICometFull(COMET_USDC).userBasic(address(protector));
        uint256 expected =
            uint256(uint104(-principal)) * ICometFull(COMET_USDC).totalsBasic().baseBorrowIndex / BASE_INDEX_SCALE;

        assertEq(reported, expected, "present value of the borrow principal");
        assertGt(reported, 1_000e6, "debt accrued interest without any interaction");
    }

    function test_PerformMultipleActions_BaseSupplyRepaysDebtFirst() external {
        _perform(_action(COMET_INDEX, WETH, 2 ether, abi.encodeWithSelector(SUPPLY, WETH, 2 ether)));
        _perform(_action(COMET_INDEX, address(0), 0, abi.encodeWithSelector(WITHDRAW, USDC, 1_000e6)));

        _perform(_action(COMET_INDEX, USDC, 3_000e6, abi.encodeWithSelector(SUPPLY, USDC, 3_000e6)));

        assertEq(_reported(USDC, true), 0, "debt repaid");
        assertEq(_reported(USDC, false), IComet(COMET_USDC).balanceOf(address(protector)), "rest supplied");
        assertApproxEqAbs(_reported(USDC, false), 2_000e6, 1);
        assertEq(protector.getMainTokenTotalBalance(), _navFromComet());
    }

    function test_PerformMultipleActions_SupplyMaxRepaysWholeDebt() external {
        _perform(_action(COMET_INDEX, WETH, 2 ether, abi.encodeWithSelector(SUPPLY, WETH, 2 ether)));
        _perform(_action(COMET_INDEX, address(0), 0, abi.encodeWithSelector(WITHDRAW, USDC, 1_000e6)));
        vm.warp(block.timestamp + 1 days);

        bytes memory supplyMax = abi.encodeWithSelector(SUPPLY, USDC, type(uint256).max);
        _perform(_action(COMET_INDEX, USDC, type(uint256).max, supplyMax));

        assertEq(_reported(USDC, true), 0, "no debt left");
        assertEq(_reported(USDC, false), 0, "nothing over-supplied");
        assertEq(IERC20Extended(USDC).allowance(address(protector), COMET_USDC), 0, "allowance reset");
    }

    function test_GetTokenBalances_SlotWithoutCometReportsNothing() external {
        int256 navBefore = protector.getMainTokenTotalBalance();

        _perform(_activate(readerIndex, SECOND_COMET_INDEX, hex"00"));

        assertEq(protector.getMainTokenTotalBalance(), navBefore);
    }

    function test_GetMainTokenTotalBalance_MalformedSlotDataReverts() external {
        _mockSlotData(COMET_INDEX, abi.encodePacked(bytes31(uint248(uint160(COMET_USDC)))));

        vm.expectRevert(bytes("CMT: data"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetMainTokenTotalBalance_ZeroCometInSlotReverts() external {
        _mockSlotData(COMET_INDEX, abi.encode(address(0)));

        vm.expectRevert(bytes("CMT: comet"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetMainTokenTotalBalance_StrangerUnaccountedCollateralIgnored() external {
        int256 navBefore = protector.getMainTokenTotalBalance();
        deal(ARB, STRANGER, 100e18);
        vm.startPrank(STRANGER);
        IERC20Extended(ARB).approve(COMET_USDC, 100e18);
        ICometFull(COMET_USDC).supplyTo(address(protector), ARB, 100e18);
        vm.stopPrank();

        assertEq(IComet(COMET_USDC).collateralBalanceOf(address(protector), ARB), 100e18, "gift landed");
        assertEq(protector.getMainTokenTotalBalance(), navBefore, "NAV ignores it and still reads");
    }

    function test_GetMainTokenTotalBalance_StrangerBaseSupplyCounted() external {
        int256 navBefore = protector.getMainTokenTotalBalance();
        deal(USDC, STRANGER, 100e6);
        vm.startPrank(STRANGER);
        IERC20Extended(USDC).approve(COMET_USDC, 100e6);
        ICometFull(COMET_USDC).supplyTo(address(protector), USDC, 100e6);
        vm.stopPrank();

        assertEq(protector.getMainTokenTotalBalance(), _navFromComet());
        uint256 gain = uint256(protector.getMainTokenTotalBalance() - navBefore);
        // 100 USDC at the feed prices, give or take one USDC unit lost to the protocol's share rounding
        uint256 giftValue = protector.getMainTokenValue(protector.USDC_INDEX(), 100e6);
        assertApproxEqAbs(gain, giftValue, protector.getMainTokenValue(protector.USDC_INDEX(), 1) + 1, "gift value");
    }

    function test_GetMainTokenTotalBalance_BrokenCometReadReverts() external {
        _perform(_action(COMET_INDEX, WETH, 2 ether, abi.encodeWithSelector(SUPPLY, WETH, 2 ether)));
        _perform(_action(COMET_INDEX, address(0), 0, abi.encodeWithSelector(WITHDRAW, USDC, 1_000e6)));

        vm.mockCallRevert(COMET_USDC, abi.encodeWithSelector(IComet.borrowBalanceOf.selector), "comet down");
        vm.expectRevert(bytes("comet down"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetMainTokenTotalBalance_BrokenAssetListReverts() external {
        _perform(_action(COMET_INDEX, WETH, 2 ether, abi.encodeWithSelector(SUPPLY, WETH, 2 ether)));

        vm.mockCallRevert(COMET_USDC, abi.encodeWithSelector(IComet.assetList.selector), "asset list down");
        vm.expectRevert(bytes("asset list down"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetMainTokenTotalBalance_RemovedAuxCollateralSkippedDebtKept() external {
        deal(WBTC, address(protector), 0.1e8);
        _perform(_action(COMET_INDEX, WBTC, 0.1e8, abi.encodeWithSelector(SUPPLY, WBTC, 0.1e8)));
        _perform(_action(COMET_INDEX, address(0), 0, abi.encodeWithSelector(WITHDRAW, USDC, 1_000e6)));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activate(auxReaderIndex, WBTC_AUX_INDEX, "");
        _performEmergency(actions);

        assertEq(
            _reported(USDC, true), IComet(COMET_USDC).borrowBalanceOf(address(protector)), "base debt still reported"
        );
        assertEq(protector.getMainTokenTotalBalance(), _navFromComet(), "only the WBTC leg left NAV");
    }

    function test_PerformMultipleActions_RemovingAuxSlotOfCometBaseDebtRefused() external {
        _openUsdtCometBorrow();

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activate(auxReaderIndex, USDT_AUX_INDEX, "");
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_55"));
        protector.performMultipleActions(actions, new bytes(0));
    }

    /// NAV-OUT-3, accepted (decision 137, accepted-findings "An emergency action may leave the NAV incomplete"): an
    /// emergency removal of the base token's aux slot drops the Comet base debt from NAV together with the borrowed
    /// USDT held in the wallet, so NAV stays where it was.
    function test_GetMainTokenTotalBalance_CometDebtLeavesNavAfterEmergencyAuxRemoval() external {
        _openUsdtCometBorrow();
        int256 navBefore = protector.getMainTokenTotalBalance();

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activate(auxReaderIndex, USDT_AUX_INDEX, "");
        _performEmergency(actions);

        assertEq(_reported(USDT, true), 0, "the USDT debt is no longer reported");
        assertApproxEqRel(
            protector.getMainTokenTotalBalance(), navBefore, 1e14, "debt and borrowed USDT leave together"
        );
    }

    function test_GetMainTokenTotalBalance_PausedCometStillReadsBalances() external {
        _perform(_action(COMET_INDEX, USDC, 10_000e6, abi.encodeWithSelector(SUPPLY, USDC, 10_000e6)));
        vm.prank(ICometFull(COMET_USDC).pauseGuardian());
        ICometFull(COMET_USDC).pause(true, true, true, true, true);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _action(COMET_INDEX, address(0), 0, abi.encodeWithSelector(WITHDRAW, USDC, 1_000e6));
        vm.prank(PILOT);
        vm.expectRevert(abi.encodePacked(PAUSED));
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(protector.getMainTokenTotalBalance(), _navFromComet());
    }

    function test_GetMainTokenTotalBalance_FollowsThirdPartyAbsorb() external {
        _perform(_action(COMET_INDEX, WETH, 2 ether, abi.encodeWithSelector(SUPPLY, WETH, 2 ether)));
        bytes memory borrowNearMax = abi.encodeWithSelector(WITHDRAW, USDC, _maxBorrow(2 ether) - 1e6);
        _perform(_action(COMET_INDEX, address(0), 0, borrowNearMax));

        address wethFeed = ICometFull(COMET_USDC).getAssetInfoByAddress(WETH).priceFeed;
        (, int256 price,,,) = IChainlinkAggregator(wethFeed).latestRoundData();
        vm.mockCall(
            wethFeed,
            abi.encodeWithSelector(IChainlinkAggregator.latestRoundData.selector),
            abi.encode(uint80(1), price * 90 / 100, block.timestamp, block.timestamp, uint80(1))
        );
        assertTrue(ICometFull(COMET_USDC).isLiquidatable(address(protector)), "position became liquidatable");

        address[] memory accounts = new address[](1);
        accounts[0] = address(protector);
        vm.prank(STRANGER);
        ICometFull(COMET_USDC).absorb(STRANGER, accounts);

        assertEq(IComet(COMET_USDC).collateralBalanceOf(address(protector), WETH), 0, "collateral seized");
        assertEq(_reported(WETH, false), 0, "no collateral reported");
        assertEq(_reported(USDC, true), 0, "debt absorbed");
        assertEq(_reported(USDC, false), IComet(COMET_USDC).balanceOf(address(protector)), "excess credited as supply");
        assertEq(protector.getMainTokenTotalBalance(), _navFromComet(), "NAV follows the absorbed position");
    }

    /// R-LEND-13: Comet checks the borrow factor both for borrowing and for withdrawing collateral. At 97 % of the
    /// borrow-factor limit HF is 0.88 / (0.97 x 0.83) = 1.093: taking 3.5 % of the collateral or borrowing 3.5 % more
    /// keeps HF above 1.05 for the reader and crosses Comet's borrow factor; 5 % more crosses 1.05 first (E_41).
    function test_PerformMultipleActions_CometKeepsBorrowFactorBuffer() external {
        _perform(_action(COMET_INDEX, WETH, 2 ether, abi.encodeWithSelector(SUPPLY, WETH, 2 ether)));
        uint256 borrowAmount = _maxBorrow(2 ether) * 97 / 100;
        _perform(_action(COMET_INDEX, address(0), 0, abi.encodeWithSelector(WITHDRAW, USDC, borrowAmount)));

        ProtocolAction[] memory withdrawCollateral = new ProtocolAction[](1);
        withdrawCollateral[0] = _action(COMET_INDEX, address(0), 0, abi.encodeWithSelector(WITHDRAW, WETH, 0.07 ether));
        vm.prank(PILOT);
        vm.expectRevert(abi.encodePacked(NOT_COLLATERALIZED));
        protector.performMultipleActions(withdrawCollateral, new bytes(0));

        ProtocolAction[] memory borrowMore = new ProtocolAction[](1);
        borrowMore[0] =
            _action(COMET_INDEX, address(0), 0, abi.encodeWithSelector(WITHDRAW, USDC, borrowAmount * 35 / 1000));
        vm.prank(PILOT);
        vm.expectRevert(abi.encodePacked(NOT_COLLATERALIZED));
        protector.performMultipleActions(borrowMore, new bytes(0));

        borrowMore[0].data = abi.encodeWithSelector(WITHDRAW, USDC, borrowAmount * 5 / 100);
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_41"));
        protector.performMultipleActions(borrowMore, new bytes(0));

        assertTrue(ICometFull(COMET_USDC).isBorrowCollateralized(address(protector)), "within the borrow factor");
        assertFalse(ICometFull(COMET_USDC).isLiquidatable(address(protector)), "not liquidatable");
    }

    function _mockSlotData(uint8 contractIndex, bytes memory data) internal {
        vm.mockCall(
            address(protector),
            abi.encodeCall(protector.reader_data, (IProtocolReaderV2(address(reader)), contractIndex)),
            abi.encode(data)
        );
    }

    function _openUsdtCometBorrow() internal {
        ProtocolAction[] memory actions = new ProtocolAction[](3);
        actions[0] = _activate(readerIndex, SECOND_COMET_INDEX, abi.encode(COMET_USDT));
        actions[1] = _action(SECOND_COMET_INDEX, WETH, 2 ether, abi.encodeWithSelector(SUPPLY, WETH, 2 ether));
        actions[2] = _action(SECOND_COMET_INDEX, address(0), 0, abi.encodeWithSelector(WITHDRAW, USDT, 1_000e6));
        _perform(actions);
        assertApproxEqAbs(IComet(COMET_USDT).borrowBalanceOf(address(protector)), 1_000e6, 1);
    }

    /// @dev Largest USDC borrow against WETH collateral by Comet's own prices and borrow collateral factor.
    function _maxBorrow(uint256 collateral) internal view returns (uint256) {
        AssetInfo memory info = ICometFull(COMET_USDC).getAssetInfoByAddress(WETH);
        uint256 wethPrice = ICometFull(COMET_USDC).getPrice(info.priceFeed);
        uint256 usdcPrice = ICometFull(COMET_USDC).getPrice(ICometFull(COMET_USDC).baseTokenPriceFeed());
        uint256 collateralValue = collateral * wethPrice / info.scale;
        return collateralValue * info.borrowCollateralFactor / FACTOR_SCALE * 1e6 / usdcPrice;
    }

    /// @dev NAV of the basket from wallet balances and the protector's account in the USDC Comet.
    function _navFromComet() internal view returns (int256 nav) {
        for (uint8 i; i < protector.TOKEN_COUNT(); i++) {
            address token = address(protector.getToken(i).token);
            int256 net = int256(IERC20Extended(token).balanceOf(address(protector)));
            if (token == WETH) {
                net += int256(address(protector).balance);
                net += int256(IComet(COMET_USDC).collateralBalanceOf(address(protector), WETH));
            } else {
                net += int256(IComet(COMET_USDC).balanceOf(address(protector)));
                net -= int256(IComet(COMET_USDC).borrowBalanceOf(address(protector)));
            }
            uint256 value = protector.getMainTokenValue(i, uint256(net >= 0 ? net : -net));
            nav += net >= 0 ? int256(value) : -int256(value);
        }
    }
}
