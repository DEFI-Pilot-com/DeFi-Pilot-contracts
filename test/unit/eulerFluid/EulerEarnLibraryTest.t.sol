// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtectorV2} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IEVC} from "../../../src/interfaces/euler/IEVC.sol";
import {IEVault} from "../../../src/interfaces/euler/IEVault.sol";
import {IEulerEarnFactory} from "../../../src/interfaces/euler/IEulerEarnFactory.sol";
import {EulerEarnLibrary} from "../../../src/protocolReaders/eulerEarnLibrary.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {EulerFluidForkTestBase} from "./EulerFluidForkTestBase.sol";

/// @notice EulerEarnLibrary through ProdReader2 on Arbitrum. The allow-list is empty on every chain, so no slot of the
///         Euler Earn range can be written; slot 193 is activated without data and the reader is shown the payload
///         of a slot written for the Euler Earn USDC vault, as a future allow-list would let it be stored.
contract EulerEarnLibraryTest is EulerFluidForkTestBase {
    address internal constant EARN_USDC = 0xe4783824593a50Bfe9dc873204CEc171ebC62dE0;
    address internal constant EARN_CRVUSD = 0x0396784d22a631C608708AFB63dd4E40b56bFe78;
    address internal constant CRVUSD = 0x498Bf2B1e120FeD3ad3D42EA2165E9b73f99C1e5;
    address internal constant EVAULT_USDC = 0x44C10DA836d2aBe881b77bbB0b3DCE5f85C0C1Cc;

    uint8 internal constant EARN_SLOT = 193;
    uint8 internal constant FREE_SLOT = 194;

    address internal EVC;

    function setUp() public override {
        super.setUp();
        EVC = addresses.eulerEVC;
        _writeSlot(EARN_SLOT, hex"00");
        _mockSlot(EARN_SLOT, abi.encode(EARN_USDC));
    }

    function test_CheckReaderData_EveryVaultRefusedWhileAllowListIsEmpty() external {
        assertTrue(IEulerEarnFactory(addresses.eulerEarnFactory).isVault(EARN_USDC), "a genuine Euler Earn vault");
        assertEq(EulerEarnLibrary.getAllowedVaults(block.chainid).length, 0);
        assertEq(EulerEarnLibrary.getAllowedVaults(1).length, 0);
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(EARN_CRVUSD)));

        vm.prank(PILOT);
        vm.expectRevert(bytes("E_43"));
        protector.performMultipleActions(
            _single(_activate(readerIndex, FREE_SLOT, abi.encode(EARN_CRVUSD))), new bytes(0)
        );
    }

    function test_CheckReaderData_MalformedOrDuplicatePayloadRefused() external view {
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, new bytes(31)));
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(address(0))));
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(EARN_USDC)), "stored in another slot");
        assertFalse(reader.checkReaderData(protector, EARN_SLOT, abi.encode(EARN_USDC)), "not in the allow-list");
    }

    function test_CheckReaderData_ChainWithoutEvcOrFactoryRefused() external {
        ProdReader2 readerWithoutEvc =
            _deployReader(address(0), address(0), address(0), address(0), addresses.eulerEarnFactory);
        ProdReader2 readerWithoutFactory = _deployReader(address(0), address(0), EVC, address(0), address(0));

        assertFalse(readerWithoutEvc.checkReaderData(protector, FREE_SLOT, abi.encode(EARN_CRVUSD)));
        assertFalse(readerWithoutFactory.checkReaderData(protector, FREE_SLOT, abi.encode(EARN_CRVUSD)));
    }

    function test_GetActionTypeBySelector_EvcBatchGoesToCalldataCheck() external view {
        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, EARN_SLOT, IEVC.batch.selector);

        assertEq(uint8(actionType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(callee, EVC);
        assertEq(receiver, EARN_USDC);
    }

    function test_GetActionTypeBySelector_DirectVaultCallsAndEmptySlotRefused() external {
        (ActionType direct,,) = reader.getActionTypeBySelector(protector, EARN_SLOT, IEVault.deposit.selector);
        assertEq(uint8(direct), uint8(ActionType.NOT_ALLOWED), "direct deposit");

        _writeSlot(FREE_SLOT, hex"00");
        (ActionType emptySlot,,) = reader.getActionTypeBySelector(protector, FREE_SLOT, IEVC.batch.selector);
        assertEq(uint8(emptySlot), uint8(ActionType.NOT_ALLOWED), "activated without data");

        _mockSlot(FREE_SLOT, abi.encode(address(0)));
        (ActionType zeroVault,,) = reader.getActionTypeBySelector(protector, FREE_SLOT, IEVC.batch.selector);
        assertEq(uint8(zeroVault), uint8(ActionType.NOT_ALLOWED), "zero vault");
    }

    function test_GetActionTypeBySelector_ChainWithoutEvcRefused() external {
        ProdReader2 readerWithoutEvc = _deployReader(address(0), address(0), address(0), address(0), address(0));
        vm.mockCall(
            address(protector),
            abi.encodeWithSelector(
                protector.reader_data.selector, IProtocolReaderV2(address(readerWithoutEvc)), EARN_SLOT
            ),
            abi.encode(abi.encode(EARN_USDC))
        );

        (ActionType bySelector,,) = readerWithoutEvc.getActionTypeBySelector(protector, EARN_SLOT, IEVC.batch.selector);
        (ActionType byCalldata,,) =
            readerWithoutEvc.getActionTypeByCalldata(protector, EARN_SLOT, _depositBatch(1e6, address(protector)));

        assertEq(uint8(bySelector), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(byCalldata), uint8(ActionType.NOT_ALLOWED));
    }

    function test_GetActionTypeByCalldata_ProtectorDepositAndWithdrawalAllowed() external view {
        _assertAllowed(_depositBatch(1e6, address(protector)));
        _assertAllowed(_batch(_item(abi.encodeCall(IEVault.withdraw, (1e6, address(protector), address(protector))))));
        _assertAllowed(_batch(_item(abi.encodeCall(IEVault.redeem, (1e6, address(protector), address(protector))))));
    }

    function test_GetActionTypeByCalldata_ThirdPartyReceiverOrOwnerRefused() external view {
        _assertRefused(EARN_SLOT, _depositBatch(1e6, STRANGER));
        _assertRefused(EARN_SLOT, _batch(_item(abi.encodeCall(IEVault.withdraw, (1e6, STRANGER, address(protector))))));
        _assertRefused(EARN_SLOT, _batch(_item(abi.encodeCall(IEVault.withdraw, (1e6, address(protector), STRANGER)))));
        _assertRefused(EARN_SLOT, _batch(_item(abi.encodeCall(IEVault.redeem, (1e6, STRANGER, address(protector))))));
    }

    function test_GetActionTypeByCalldata_ItemNotOnProtectorAccountOrSlotVaultRefused() external view {
        IEVC.BatchItem memory item = _item(abi.encodeCall(IEVault.deposit, (1e6, address(protector))));
        item.value = 1;
        _assertRefused(EARN_SLOT, _batch(item));

        item.value = 0;
        item.onBehalfOfAccount = address(uint160(address(protector)) ^ 1);
        _assertRefused(EARN_SLOT, _batch(item));

        item.onBehalfOfAccount = address(protector);
        item.targetContract = EVAULT_USDC;
        _assertRefused(EARN_SLOT, _batch(item));

        item.targetContract = EVC;
        item.onBehalfOfAccount = address(0);
        item.data = abi.encodeCall(IEVC.enableCollateral, (address(protector), EARN_USDC));
        _assertRefused(EARN_SLOT, _batch(item));
    }

    function test_GetActionTypeByCalldata_OtherOrNonCanonicalCallsRefused() external view {
        _assertRefused(
            EARN_SLOT, _batch(_item(abi.encodeWithSignature("mint(uint256,address)", 1e6, address(protector))))
        );
        _assertRefused(EARN_SLOT, _batch(_item(abi.encodeWithSignature("transfer(address,uint256)", STRANGER, 1e6))));
        _assertRefused(EARN_SLOT, _batch(_item(abi.encodeWithSignature("approve(address,uint256)", STRANGER, 1e6))));
        _assertRefused(
            EARN_SLOT,
            _batch(_item(bytes.concat(abi.encodeCall(IEVault.deposit, (1e6, address(protector))), bytes1(0))))
        );
        _assertRefused(
            EARN_SLOT,
            _batch(
                _item(
                    bytes.concat(
                        abi.encodeCall(IEVault.redeem, (1e6, address(protector), address(protector))), bytes32(0)
                    )
                )
            )
        );
        _assertRefused(EARN_SLOT, _batch(_item(hex"6e553f")));
        _assertRefused(EARN_SLOT, abi.encodeCall(IEVC.batch, (new IEVC.BatchItem[](0))));
        _assertRefused(EARN_SLOT, abi.encodeCall(IEVC.call, (EARN_USDC, address(protector), 0, "")));
    }

    function test_GetActionTypeByCalldata_VaultWithUnaccountedAssetOrEmptySlotRefused() external {
        _writeSlot(FREE_SLOT, hex"00");
        _assertRefused(FREE_SLOT, _depositBatch(1e6, address(protector)));

        _mockSlot(FREE_SLOT, abi.encode(address(0)));
        _assertRefused(FREE_SLOT, _depositBatch(1e6, address(protector)));

        _mockSlot(FREE_SLOT, abi.encode(EARN_CRVUSD));
        IEVC.BatchItem memory item = _item(abi.encodeCall(IEVault.deposit, (1e18, address(protector))));
        item.targetContract = EARN_CRVUSD;
        _assertRefused(FREE_SLOT, _batch(item));
    }

    function test_GetActionTypeByCalldata_VaultWithoutAssetRefused() external {
        vm.mockCall(EARN_USDC, abi.encodeCall(IEVault.asset, ()), abi.encode(address(0)));

        _assertRefused(EARN_SLOT, _depositBatch(1e6, address(protector)));
    }

    function test_GetTokenBalances_SharesReportedAsTheAssetsARedeemPays() external {
        deal(USDC, address(protector), 100e6);
        _perform(_action(EARN_SLOT, _depositBatch(100e6, address(protector)), USDC, 100e6));
        uint256 reported = _reported(USDC, false);
        assertApproxEqAbs(reported, 100e6, 1, "deposit value");
        assertLe(reported, 100e6, "rounding never favours the depositor");

        uint256 shares = IERC20Extended(EARN_USDC).balanceOf(address(protector));
        _perform(
            _action(
                EARN_SLOT,
                _batch(_item(abi.encodeCall(IEVault.redeem, (shares, address(protector), address(protector))))),
                address(0),
                0
            )
        );

        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), reported, "redeem pays the reported assets");
        assertEq(_reportedCount(), 0, "no shares, nothing reported");
    }

    function test_GetTokenBalances_MalformedSlotReverts() external {
        _writeSlot(FREE_SLOT, hex"00");
        bytes32 flags = bytes32(uint256(1) << FREE_SLOT);
        assertEq(_reportedCount(), 0, "slots without data");

        _mockSlot(FREE_SLOT, abi.encode(EARN_USDC, uint256(0)));
        vm.expectRevert(bytes("EULE: data"));
        reader.getTokenBalances(protector, flags);

        _mockSlot(FREE_SLOT, abi.encode(address(0)));
        vm.expectRevert(bytes("EULE: vault"));
        reader.getTokenBalances(protector, flags);
    }

    function test_GetMainTokenTotalBalance_OutsiderSharesOfUnaccountedVaultDoNotStopNav() external {
        _writeSlot(FREE_SLOT, hex"00");
        _mockSlot(FREE_SLOT, abi.encode(EARN_CRVUSD));
        int256 navBefore = protector.getMainTokenTotalBalance();

        deal(CRVUSD, STRANGER, 1e18);
        vm.startPrank(STRANGER);
        IERC20Extended(CRVUSD).approve(EARN_CRVUSD, 1e18);
        uint256 shares = IEVault(EARN_CRVUSD).deposit(1e18, address(protector));
        vm.stopPrank();

        assertEq(IERC20Extended(EARN_CRVUSD).balanceOf(address(protector)), shares, "the Protector holds the shares");
        assertEq(protector.getMainTokenTotalBalance(), navBefore, "unaccounted shares are skipped");
    }

    function _item(bytes memory data) internal view returns (IEVC.BatchItem memory) {
        return IEVC.BatchItem({targetContract: EARN_USDC, onBehalfOfAccount: address(protector), value: 0, data: data});
    }

    function _depositBatch(uint256 amount, address receiver) internal view returns (bytes memory) {
        return _batch(_item(abi.encodeCall(IEVault.deposit, (amount, receiver))));
    }

    function _assertAllowed(bytes memory data) internal view {
        _assertType(EARN_SLOT, data, ActionType.ALLOWED_WITH_BALANCE_ROUNDING, EVC, EARN_USDC);
    }
}
