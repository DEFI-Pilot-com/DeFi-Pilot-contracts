// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtectorV2, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IFToken} from "../../../src/interfaces/fluid/IFToken.sol";
import {IFluidLendingResolver} from "../../../src/interfaces/fluid/IFluidLendingResolver.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {EulerFluidForkTestBase} from "./EulerFluidForkTestBase.sol";

/// @notice FluidFTokenLibrary through ProdReader2 on Arbitrum: fUSDC (slot 161, basket asset), fWETH (slot 162,
///         native underlying, basket asset) and fARB (asset not accounted).
contract FluidFTokenLibraryTest is EulerFluidForkTestBase {
    address internal constant FUSDC = 0x1A996cb54bb95462040408C06122D45D6Cdb6096;
    address internal constant FWETH = 0x45Df0656F8aDf017590009d2f1898eeca4F0a205;
    address internal constant FARB = 0xbE3860FD4c3facDf8ad57Aa8c1A36D6dc4390a49;
    address internal constant EVAULT_USDT0 = 0xEE074ceB44adA094391B9C71A7Fb8ba6962D492c;

    uint8 internal constant FUSDC_SLOT = 161;
    uint8 internal constant FWETH_SLOT = 162;
    uint8 internal constant FREE_SLOT = 163;

    bytes4 internal constant DEPOSIT = bytes4(keccak256("deposit(uint256,address,uint256)"));
    bytes4 internal constant WITHDRAW = bytes4(keccak256("withdraw(uint256,address,address,uint256)"));
    bytes4 internal constant DEPOSIT_NATIVE = bytes4(keccak256("depositNative(address,uint256)"));
    bytes4 internal constant WITHDRAW_NATIVE = bytes4(keccak256("withdrawNative(uint256,address,address,uint256)"));

    function setUp() public override {
        super.setUp();
        _writeSlot(FUSDC_SLOT, abi.encode(FUSDC));
        _writeSlot(FWETH_SLOT, abi.encode(FWETH));
    }

    function test_CheckReaderData_FTokenListedByLendingResolverAccepted() external view {
        assertEq(protector.reader_data(reader, FUSDC_SLOT), abi.encode(FUSDC));
        assertTrue(reader.checkReaderData(protector, FUSDC_SLOT, abi.encode(FUSDC)), "rewriting the slot");
        assertTrue(
            reader.checkReaderData(protector, FREE_SLOT, abi.encode(FARB)), "the asset is checked at action time"
        );
    }

    function test_CheckReaderData_TokenNotListedByLendingResolverRefused() external view {
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(EVAULT_USDT0)), "another ERC-4626 vault");
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(USDC)));
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(STRANGER)));
    }

    function test_CheckReaderData_MalformedPayloadRefused() external view {
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, new bytes(31)));
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(FARB, uint256(0))));
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(address(0))));
    }

    function test_CheckReaderData_FTokenStoredInAnotherSlotRefused() external {
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(FUSDC)));

        vm.prank(PILOT);
        vm.expectRevert(bytes("E_43"));
        protector.performMultipleActions(_single(_activate(readerIndex, FREE_SLOT, abi.encode(FWETH))), new bytes(0));
    }

    function test_CheckReaderData_ResolverMissingOrFailingRefused() external {
        ProdReader2 readerWithoutFluid = _deployReader(address(0), address(0), address(0), address(0), address(0));
        assertFalse(readerWithoutFluid.checkReaderData(protector, FREE_SLOT, abi.encode(FARB)), "no resolver");

        vm.mockCallRevert(addresses.fluidLendingResolver, abi.encodeCall(IFluidLendingResolver.getAllFTokens, ()), "");
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(FARB)), "resolver reverts");
    }

    function test_CheckReaderData_FTokenWithoutAssetRefused() external {
        vm.mockCallRevert(FARB, abi.encodeCall(IFToken.asset, ()), "");
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(FARB)), "asset reverts");

        vm.mockCall(FARB, abi.encodeCall(IFToken.asset, ()), abi.encode(address(0)));
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(FARB)), "no asset");
    }

    function test_GetActionTypeBySelector_FTokenDepositsAndWithdrawalsGoToCalldataCheck() external view {
        bytes4[4] memory selectors = [DEPOSIT, WITHDRAW, DEPOSIT_NATIVE, WITHDRAW_NATIVE];
        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeBySelector(protector, FUSDC_SLOT, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
            assertEq(callee, FUSDC);
            assertEq(receiver, FUSDC);
        }
    }

    function test_GetActionTypeBySelector_OtherFTokenFunctionsRefused() external view {
        bytes4[7] memory selectors = [
            bytes4(keccak256("deposit(uint256,address)")),
            bytes4(keccak256("withdraw(uint256,address,address)")),
            bytes4(keccak256("redeem(uint256,address,address,uint256)")),
            bytes4(keccak256("mint(uint256,address,uint256)")),
            bytes4(keccak256("transfer(address,uint256)")),
            bytes4(keccak256("approve(address,uint256)")),
            bytes4(keccak256("rebalance()"))
        ];
        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee,) =
                reader.getActionTypeBySelector(protector, FUSDC_SLOT, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
            assertEq(callee, address(0));
        }
    }

    function test_GetActionTypeBySelector_SlotWithoutFTokenRefused() external {
        _writeSlot(FREE_SLOT, hex"00");
        (ActionType actionType,,) = reader.getActionTypeBySelector(protector, FREE_SLOT, DEPOSIT);
        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), "activated without data");

        _mockSlot(FREE_SLOT, abi.encode(address(0)));
        (actionType,,) = reader.getActionTypeBySelector(protector, FREE_SLOT, DEPOSIT);
        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), "zero fToken");
    }

    function test_GetActionTypeByCalldata_ProtectorDepositsAndWithdrawalsAllowed() external view {
        _assertAllowed(FUSDC_SLOT, FUSDC, abi.encodeWithSelector(DEPOSIT, 1e6, address(protector), 0));
        _assertAllowed(
            FUSDC_SLOT,
            FUSDC,
            abi.encodeWithSelector(
                WITHDRAW, type(uint256).max, address(protector), address(protector), type(uint256).max
            )
        );
        _assertAllowed(FWETH_SLOT, FWETH, abi.encodeWithSelector(DEPOSIT_NATIVE, address(protector), 0));
        _assertAllowed(
            FWETH_SLOT,
            FWETH,
            abi.encodeWithSelector(WITHDRAW_NATIVE, 1 ether, address(protector), address(protector), type(uint256).max)
        );
    }

    function test_GetActionTypeByCalldata_ThirdPartyReceiverOrOwnerRefused() external view {
        _assertRefused(FUSDC_SLOT, abi.encodeWithSelector(DEPOSIT, 1e6, STRANGER, 0));
        _assertRefused(FWETH_SLOT, abi.encodeWithSelector(DEPOSIT_NATIVE, STRANGER, 0));
        _assertRefused(
            FUSDC_SLOT, abi.encodeWithSelector(WITHDRAW, 1e6, STRANGER, address(protector), type(uint256).max)
        );
        _assertRefused(
            FUSDC_SLOT, abi.encodeWithSelector(WITHDRAW, 1e6, address(protector), STRANGER, type(uint256).max)
        );
        _assertRefused(
            FWETH_SLOT, abi.encodeWithSelector(WITHDRAW_NATIVE, 1e6, STRANGER, address(protector), type(uint256).max)
        );
        _assertRefused(
            FWETH_SLOT, abi.encodeWithSelector(WITHDRAW_NATIVE, 1e6, address(protector), STRANGER, type(uint256).max)
        );
    }

    function test_GetActionTypeByCalldata_FTokenWithUnaccountedAssetRefused() external {
        _writeSlot(FREE_SLOT, abi.encode(FARB));

        _assertRefused(FREE_SLOT, abi.encodeWithSelector(DEPOSIT, 1e18, address(protector), 0));
        _assertRefused(
            FREE_SLOT, abi.encodeWithSelector(WITHDRAW, 1e18, address(protector), address(protector), type(uint256).max)
        );
    }

    function test_GetActionTypeByCalldata_OtherFunctionsAndEmptySlotRefused() external {
        _assertRefused(
            FUSDC_SLOT,
            abi.encodeWithSignature(
                "redeem(uint256,address,address,uint256)", 1e6, address(protector), address(protector), 0
            )
        );
        _assertRefused(FUSDC_SLOT, abi.encodeWithSignature("transfer(address,uint256)", STRANGER, 1e6));

        _writeSlot(FREE_SLOT, hex"00");
        _assertRefused(FREE_SLOT, abi.encodeWithSelector(DEPOSIT, 1e6, address(protector), 0));

        _mockSlot(FREE_SLOT, abi.encode(address(0)));
        _assertRefused(FREE_SLOT, abi.encodeWithSelector(DEPOSIT, 1e6, address(protector), 0));
    }

    function test_GetActionTypeByCalldata_FTokenWithoutAssetRefused() external {
        vm.mockCall(FUSDC, abi.encodeCall(IFToken.asset, ()), abi.encode(address(0)));

        _assertRefused(FUSDC_SLOT, abi.encodeWithSelector(DEPOSIT, 1e6, address(protector), 0));
    }

    function test_PerformMultipleActions_DepositForAnotherReceiverStopsTheAction() external {
        deal(USDC, address(protector), 100e6);

        vm.prank(PILOT);
        vm.expectRevert(bytes("E_41"));
        protector.performMultipleActions(
            _single(_action(FUSDC_SLOT, abi.encodeWithSelector(DEPOSIT, 100e6, STRANGER, 0), USDC, 100e6)), new bytes(0)
        );
    }

    function test_GetTokenBalances_SharesReportedAsTheAssetsAFullWithdrawalPays() external {
        deal(USDC, address(protector), 1_000e6);
        _perform(_action(FUSDC_SLOT, abi.encodeWithSelector(DEPOSIT, 1_000e6, address(protector), 0), USDC, 1_000e6));
        uint256 reported = _reported(USDC, false);
        assertApproxEqAbs(reported, 1_000e6, 1, "deposit value");
        assertLe(reported, 1_000e6, "rounding never favours the depositor");

        _perform(
            _action(
                FUSDC_SLOT,
                abi.encodeWithSelector(
                    WITHDRAW, type(uint256).max, address(protector), address(protector), type(uint256).max
                ),
                address(0),
                0
            )
        );

        assertEq(
            IERC20Extended(USDC).balanceOf(address(protector)), reported, "the withdrawal pays the reported assets"
        );
        assertEq(_reported(USDC, false), 0);
    }

    function test_GetTokenBalances_ReportGrowsWithTheExchangePrice() external {
        deal(USDC, address(protector), 1_000e6);
        _perform(_action(FUSDC_SLOT, abi.encodeWithSelector(DEPOSIT, 1_000e6, address(protector), 0), USDC, 1_000e6));
        uint256 reportedAtDeposit = _reported(USDC, false);

        vm.warp(block.timestamp + 30 days);
        uint256 reported = _reported(USDC, false);
        assertGt(reported, reportedAtDeposit, "supply interest accrues");

        _perform(
            _action(
                FUSDC_SLOT,
                abi.encodeWithSelector(
                    WITHDRAW, type(uint256).max, address(protector), address(protector), type(uint256).max
                ),
                address(0),
                0
            )
        );
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), reported, "the accrued value is withdrawable");
    }

    function test_GetTokenBalances_NativeDepositReportedAsWeth() external {
        deal(address(protector), 1 ether);
        int256 navBefore = protector.getMainTokenTotalBalance();
        ProtocolAction memory deposit =
            _action(FWETH_SLOT, abi.encodeWithSelector(DEPOSIT_NATIVE, address(protector), 0), address(0), 0);
        deposit.native_value = 1 ether;
        _perform(deposit);

        uint256 reported = _reported(WETH, false);
        assertApproxEqAbs(reported, 1 ether, 1, "native ETH accounted as WETH");
        assertApproxEqAbs(protector.getMainTokenTotalBalance(), navBefore, 1, "NAV unchanged by the deposit");

        _perform(
            _action(
                FWETH_SLOT,
                abi.encodeWithSelector(
                    WITHDRAW_NATIVE, type(uint256).max, address(protector), address(protector), type(uint256).max
                ),
                address(0),
                0
            )
        );
        assertEq(address(protector).balance, reported, "withdrawNative pays the reported value in ETH");
    }

    function test_GetTokenBalances_EmptySlotsReportNothing() external {
        _writeSlot(FREE_SLOT, hex"00");
        assertEq(_reportedCount(), 0);
    }

    function test_GetTokenBalances_MalformedSlotReverts() external {
        _writeSlot(FREE_SLOT, hex"00");
        bytes32 flags = bytes32(uint256(1) << FREE_SLOT);

        _mockSlot(FREE_SLOT, abi.encode(FUSDC, uint256(0)));
        vm.expectRevert(bytes("FTKN: data"));
        reader.getTokenBalances(protector, flags);

        _mockSlot(FREE_SLOT, abi.encode(address(0)));
        vm.expectRevert(bytes("FTKN: ftoken"));
        reader.getTokenBalances(protector, flags);
    }

    function test_GetTokenBalances_FTokenReadFailureRevertsNav() external {
        deal(USDC, address(protector), 10e6);
        _perform(_action(FUSDC_SLOT, abi.encodeWithSelector(DEPOSIT, 10e6, address(protector), 0), USDC, 10e6));
        vm.mockCallRevert(FUSDC, abi.encodeWithSelector(IFToken.convertToAssets.selector), "fluid down");

        vm.expectRevert(bytes("fluid down"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetMainTokenTotalBalance_OutsiderSharesOnlyRaiseNav() external {
        _writeSlot(FREE_SLOT, abi.encode(FARB));
        int256 navBefore = protector.getMainTokenTotalBalance();

        deal(USDC, STRANGER, 10e6);
        deal(ARB, STRANGER, 10e18);
        vm.startPrank(STRANGER);
        IERC20Extended(USDC).approve(FUSDC, 10e6);
        IERC20Extended(ARB).approve(FARB, 10e18);
        (bool usdcOk,) = FUSDC.call(abi.encodeWithSelector(DEPOSIT, 10e6, address(protector), 0));
        (bool arbOk,) = FARB.call(abi.encodeWithSelector(DEPOSIT, 10e18, address(protector), 0));
        vm.stopPrank();
        require(usdcOk && arbOk, "outsider deposits");

        assertApproxEqAbs(_reported(USDC, false), 10e6, 1, "gift in an accounted asset");
        assertGt(
            protector.getMainTokenTotalBalance(), navBefore, "NAV only rises, an unaccounted gift does not stop it"
        );
    }

    function _assertAllowed(uint8 slot, address fToken, bytes memory data) internal view {
        _assertType(slot, data, ActionType.ALLOWED_WITH_BALANCE_ROUNDING, fToken, fToken);
    }
}
