// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtectorV2, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IEVC} from "../../../src/interfaces/euler/IEVC.sol";
import {IEVault} from "../../../src/interfaces/euler/IEVault.sol";
import {IEulerFactory} from "../../../src/interfaces/euler/IEulerFactory.sol";
import {EulerLendLibrary} from "../../../src/protocolReaders/eulerLendLibrary.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {EulerFluidForkTestBase, IEVaultRisk} from "./EulerFluidForkTestBase.sol";

/// @notice EulerLendLibrary through ProdReader2 on Arbitrum: eUSDT0 (supply allow-list only, slot 209, asset USDT0 is
///         aux 1) and eUSDC (borrow allow-list only, slot 210, asset USDC is a basket token).
contract EulerLendLibraryTest is EulerFluidForkTestBase {
    address internal constant EVAULT_USDT0 = 0xEE074ceB44adA094391B9C71A7Fb8ba6962D492c;
    address internal constant EVAULT_USDC = 0x44C10DA836d2aBe881b77bbB0b3DCE5f85C0C1Cc;
    /// @dev An EVault of the Arbitrum factory that is in neither allow-list (getProxyListSlice(0, 1)).
    address internal constant EVAULT_UNLISTED = 0xC2e9402E4bB2306e8e2015DE8f0A7356f455D86c;

    uint8 internal constant SUPPLY_SLOT = 209;
    uint8 internal constant BORROW_SLOT = 210;
    uint8 internal constant FREE_SLOT = 211;

    uint32 internal constant OP_DEPOSIT = 1 << 0;

    address internal EVC;

    function setUp() public override {
        super.setUp();
        EVC = addresses.eulerEVC;
        _writeSlot(SUPPLY_SLOT, abi.encode(EVAULT_USDT0));
        _writeSlot(BORROW_SLOT, abi.encode(EVAULT_USDC));
    }

    function test_CheckReaderData_AllowListedFactoryVaultAccepted() external view {
        assertTrue(reader.checkReaderData(protector, SUPPLY_SLOT, abi.encode(EVAULT_USDT0)), "supply allow-list");
        assertTrue(reader.checkReaderData(protector, BORROW_SLOT, abi.encode(EVAULT_USDC)), "borrow allow-list");
        assertEq(protector.reader_data(reader, SUPPLY_SLOT), abi.encode(EVAULT_USDT0));
        assertEq(protector.reader_data(reader, BORROW_SLOT), abi.encode(EVAULT_USDC));
    }

    function test_CheckReaderData_VaultOutsideAllowListsRefused() external view {
        assertTrue(IEulerFactory(addresses.eulerEVaultFactory).isProxy(EVAULT_UNLISTED), "a genuine EVault");
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(EVAULT_UNLISTED)));
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(STRANGER)));
    }

    function test_CheckReaderData_MalformedPayloadRefused() external view {
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, new bytes(31)));
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(EVAULT_USDT0, uint256(0))));
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(address(0))));
    }

    function test_CheckReaderData_VaultStoredInAnotherSlotRefused() external {
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(EVAULT_USDT0)));

        vm.prank(PILOT);
        vm.expectRevert(bytes("E_43"));
        protector.performMultipleActions(
            _single(_activate(readerIndex, FREE_SLOT, abi.encode(EVAULT_USDC))), new bytes(0)
        );
    }

    function test_CheckReaderData_ChainWithoutEvcOrFactoryRefused() external {
        ProdReader2 readerWithoutEvc =
            _deployReader(address(0), address(0), address(0), addresses.eulerEVaultFactory, address(0));
        ProdReader2 readerWithoutFactory = _deployReader(address(0), address(0), EVC, address(0), address(0));

        assertFalse(readerWithoutEvc.checkReaderData(protector, SUPPLY_SLOT, abi.encode(EVAULT_USDT0)));
        assertFalse(readerWithoutFactory.checkReaderData(protector, SUPPLY_SLOT, abi.encode(EVAULT_USDT0)));
    }

    function test_CheckReaderData_VaultNotDeployedByFactoryRefused() external {
        vm.mockCall(
            addresses.eulerEVaultFactory, abi.encodeCall(IEulerFactory.isProxy, (EVAULT_USDT0)), abi.encode(false)
        );
        assertFalse(reader.checkReaderData(protector, SUPPLY_SLOT, abi.encode(EVAULT_USDT0)));

        vm.mockCallRevert(addresses.eulerEVaultFactory, abi.encodeCall(IEulerFactory.isProxy, (EVAULT_USDT0)), "");
        assertFalse(reader.checkReaderData(protector, SUPPLY_SLOT, abi.encode(EVAULT_USDT0)));
    }

    function test_CheckReaderData_VaultWithoutAssetOrDebtTokenRefused() external {
        vm.mockCallRevert(EVAULT_USDT0, abi.encodeCall(IEVault.asset, ()), "");
        assertFalse(reader.checkReaderData(protector, SUPPLY_SLOT, abi.encode(EVAULT_USDT0)), "asset reverts");

        vm.mockCall(EVAULT_USDT0, abi.encodeCall(IEVault.asset, ()), abi.encode(address(0)));
        assertFalse(reader.checkReaderData(protector, SUPPLY_SLOT, abi.encode(EVAULT_USDT0)), "no asset");

        vm.clearMockedCalls();
        vm.mockCallRevert(EVAULT_USDT0, abi.encodeCall(IEVault.dToken, ()), "");
        assertFalse(reader.checkReaderData(protector, SUPPLY_SLOT, abi.encode(EVAULT_USDT0)), "dToken reverts");

        vm.mockCall(EVAULT_USDT0, abi.encodeCall(IEVault.dToken, ()), abi.encode(address(0)));
        assertFalse(reader.checkReaderData(protector, SUPPLY_SLOT, abi.encode(EVAULT_USDT0)), "no debt token");
    }

    function test_GetAllowedVaults_ArbitrumListsAreGenuineVaultsOfTheConfiguredEvc() external view {
        _assertGenuineVaults(EulerLendLibrary.getAllowedSupplyVaults(block.chainid), addresses.eulerEVaultFactory, EVC);
        _assertGenuineVaults(EulerLendLibrary.getAllowedBorrowVaults(block.chainid), addresses.eulerEVaultFactory, EVC);
    }

    function test_GetAllowedVaults_ChainsWithoutEulerHaveEmptyLists() external pure {
        uint256[4] memory chainIds = [uint256(10), 56, 137, 4663];
        for (uint256 i; i < chainIds.length; i++) {
            assertEq(EulerLendLibrary.getAllowedSupplyVaults(chainIds[i]).length, 0);
            assertEq(EulerLendLibrary.getAllowedBorrowVaults(chainIds[i]).length, 0);
        }
    }

    function test_GetActionTypeBySelector_EvcBatchGoesToCalldataCheck() external view {
        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, SUPPLY_SLOT, IEVC.batch.selector);

        assertEq(uint8(actionType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(callee, EVC, "every action is a call to the EVC");
        assertEq(receiver, EVAULT_USDT0, "the vault pulls the asset");
    }

    function test_GetActionTypeBySelector_DirectVaultAndOtherEvcCallsRefused() external view {
        bytes4[5] memory selectors = [
            IEVault.deposit.selector,
            IEVC.call.selector,
            IEVC.batchRevert.selector,
            IEVC.controlCollateral.selector,
            IEVC.permit.selector
        ];
        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee,) =
                reader.getActionTypeBySelector(protector, SUPPLY_SLOT, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
            assertEq(callee, address(0));
        }
    }

    function test_GetActionTypeBySelector_SlotWithoutVaultRefused() external {
        _writeSlot(FREE_SLOT, hex"00");
        (ActionType actionType,,) = reader.getActionTypeBySelector(protector, FREE_SLOT, IEVC.batch.selector);
        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), "activated without data");

        _mockSlot(FREE_SLOT, abi.encode(address(0)));
        (actionType,,) = reader.getActionTypeBySelector(protector, FREE_SLOT, IEVC.batch.selector);
        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), "zero vault");

        _mockSlot(FREE_SLOT, abi.encode(EVAULT_USDT0, uint256(1)));
        (actionType,,) = reader.getActionTypeBySelector(protector, FREE_SLOT, IEVC.batch.selector);
        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), "wrong length");
    }

    function test_GetActionTypeBySelector_ChainWithoutEvcRefused() external {
        ProdReader2 readerWithoutEvc = _deployReader(address(0), address(0), address(0), address(0), address(0));
        vm.mockCall(
            address(protector),
            abi.encodeWithSelector(
                protector.reader_data.selector, IProtocolReaderV2(address(readerWithoutEvc)), SUPPLY_SLOT
            ),
            abi.encode(abi.encode(EVAULT_USDT0))
        );

        (ActionType bySelector,,) =
            readerWithoutEvc.getActionTypeBySelector(protector, SUPPLY_SLOT, IEVC.batch.selector);
        (ActionType byCalldata,,) = readerWithoutEvc.getActionTypeByCalldata(
            protector,
            SUPPLY_SLOT,
            _batch(_vaultItem(EVAULT_USDT0, abi.encodeCall(IEVault.deposit, (1e6, address(protector)))))
        );

        assertEq(uint8(bySelector), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(byCalldata), uint8(ActionType.NOT_ALLOWED));
    }

    /// @dev Withdrawing needs shares to withdraw since the HF check (3fed4d0e) simulates the batch.
    function test_GetActionTypeByCalldata_SupplySideOnProtectorAccountAllowed() external {
        _deposit(100e6);
        _assertAllowed(
            SUPPLY_SLOT,
            EVAULT_USDT0,
            _batch(_vaultItem(EVAULT_USDT0, abi.encodeCall(IEVault.deposit, (1e6, address(protector)))))
        );
        _assertAllowed(
            SUPPLY_SLOT,
            EVAULT_USDT0,
            _batch(
                _vaultItem(
                    EVAULT_USDT0, abi.encodeCall(IEVault.withdraw, (1e6, address(protector), address(protector)))
                )
            )
        );
        _assertAllowed(
            SUPPLY_SLOT,
            EVAULT_USDT0,
            _batch(
                _vaultItem(
                    EVAULT_USDT0,
                    abi.encodeCall(IEVault.redeem, (type(uint256).max, address(protector), address(protector)))
                )
            )
        );
        _assertAllowed(
            SUPPLY_SLOT,
            EVAULT_USDT0,
            _batch(_evcItem(abi.encodeCall(IEVC.enableCollateral, (address(protector), EVAULT_USDT0))))
        );
    }

    /// @dev The borrow is backed by 100 USDT0 of collateral: since 3fed4d0e a borrow without one is refused.
    function test_GetActionTypeByCalldata_BorrowSideOnProtectorAccountAllowed() external {
        _deposit(100e6);
        _assertAllowed(
            BORROW_SLOT,
            EVAULT_USDC,
            _batch(_vaultItem(EVAULT_USDC, abi.encodeCall(IEVault.borrow, (1e6, address(protector)))))
        );
        _assertAllowed(
            BORROW_SLOT,
            EVAULT_USDC,
            _batch(_vaultItem(EVAULT_USDC, abi.encodeCall(IEVault.repay, (type(uint256).max, address(protector)))))
        );
        _assertAllowed(
            BORROW_SLOT, EVAULT_USDC, _batch(_vaultItem(EVAULT_USDC, abi.encodeCall(IEVault.disableController, ())))
        );
        _assertAllowed(
            BORROW_SLOT,
            EVAULT_USDC,
            _batch(_evcItem(abi.encodeCall(IEVC.enableController, (address(protector), EVAULT_USDC))))
        );
    }

    function test_GetActionTypeByCalldata_EvcSetupMayNameAnyAllowListedVault() external view {
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](3);
        items[0] = _evcItem(abi.encodeCall(IEVC.enableCollateral, (address(protector), EVAULT_USDT0)));
        items[1] = _vaultItem(EVAULT_USDT0, abi.encodeCall(IEVault.deposit, (1e6, address(protector))));
        items[2] = _evcItem(abi.encodeCall(IEVC.enableController, (address(protector), EVAULT_USDC)));

        _assertAllowed(SUPPLY_SLOT, EVAULT_USDT0, abi.encodeCall(IEVC.batch, (items)));
    }

    function test_GetActionTypeByCalldata_ItemWithValueRefused() external view {
        IEVC.BatchItem memory item =
            _vaultItem(EVAULT_USDT0, abi.encodeCall(IEVault.deposit, (1e6, address(protector))));
        item.value = 1;
        _assertRefused(SUPPLY_SLOT, _batch(item));

        item = _evcItem(abi.encodeCall(IEVC.enableCollateral, (address(protector), EVAULT_USDT0)));
        item.value = type(uint256).max;
        _assertRefused(SUPPLY_SLOT, _batch(item));
    }

    function test_GetActionTypeByCalldata_OtherAccountRefused() external view {
        address subAccount = address(uint160(address(protector)) ^ 1);

        IEVC.BatchItem memory item =
            _vaultItem(EVAULT_USDT0, abi.encodeCall(IEVault.deposit, (1e6, address(protector))));
        item.onBehalfOfAccount = subAccount;
        _assertRefused(SUPPLY_SLOT, _batch(item));

        item = _evcItem(abi.encodeCall(IEVC.enableCollateral, (address(protector), EVAULT_USDT0)));
        item.onBehalfOfAccount = address(protector);
        _assertRefused(SUPPLY_SLOT, _batch(item));

        item = _evcItem(abi.encodeCall(IEVC.enableCollateral, (subAccount, EVAULT_USDT0)));
        _assertRefused(SUPPLY_SLOT, _batch(item));
        item = _evcItem(abi.encodeCall(IEVC.enableController, (STRANGER, EVAULT_USDC)));
        _assertRefused(BORROW_SLOT, _batch(item));
    }

    function test_GetActionTypeByCalldata_ThirdPartyReceiverOrOwnerRefused() external view {
        _assertRefused(SUPPLY_SLOT, _batch(_vaultItem(EVAULT_USDT0, abi.encodeCall(IEVault.deposit, (1e6, STRANGER)))));
        _assertRefused(
            SUPPLY_SLOT,
            _batch(_vaultItem(EVAULT_USDT0, abi.encodeCall(IEVault.withdraw, (1e6, STRANGER, address(protector)))))
        );
        _assertRefused(
            SUPPLY_SLOT,
            _batch(_vaultItem(EVAULT_USDT0, abi.encodeCall(IEVault.withdraw, (1e6, address(protector), STRANGER))))
        );
        _assertRefused(
            SUPPLY_SLOT,
            _batch(_vaultItem(EVAULT_USDT0, abi.encodeCall(IEVault.redeem, (1e6, STRANGER, address(protector)))))
        );
        _assertRefused(BORROW_SLOT, _batch(_vaultItem(EVAULT_USDC, abi.encodeCall(IEVault.borrow, (1e6, STRANGER)))));
        _assertRefused(BORROW_SLOT, _batch(_vaultItem(EVAULT_USDC, abi.encodeCall(IEVault.repay, (1e6, STRANGER)))));
    }

    /// @dev The USDT0 vault stays supply-only. The USDC vault is on both lists on Arbitrum since 9d308b56, so its
    ///      supply-side calls and its use as collateral are allowed now.
    function test_GetActionTypeByCalldata_CallsOfTheOtherSideRefused() external {
        deal(USDC, address(protector), 1e6);
        _assertAllowed(
            BORROW_SLOT,
            EVAULT_USDC,
            _batch(_vaultItem(EVAULT_USDC, abi.encodeCall(IEVault.deposit, (1e6, address(protector)))))
        );
        _assertAllowed(
            BORROW_SLOT,
            EVAULT_USDC,
            _batch(_evcItem(abi.encodeCall(IEVC.enableCollateral, (address(protector), EVAULT_USDC))))
        );
        _assertRefused(
            SUPPLY_SLOT, _batch(_vaultItem(EVAULT_USDT0, abi.encodeCall(IEVault.borrow, (1e6, address(protector)))))
        );
        _assertRefused(
            SUPPLY_SLOT, _batch(_vaultItem(EVAULT_USDT0, abi.encodeCall(IEVault.repay, (1e6, address(protector)))))
        );
        _assertRefused(SUPPLY_SLOT, _batch(_vaultItem(EVAULT_USDT0, abi.encodeCall(IEVault.disableController, ()))));
        _assertRefused(
            SUPPLY_SLOT, _batch(_evcItem(abi.encodeCall(IEVC.enableController, (address(protector), EVAULT_USDT0))))
        );
    }

    function test_GetActionTypeByCalldata_ItemForAnotherContractRefused() external view {
        _assertRefused(
            SUPPLY_SLOT, _batch(_vaultItem(EVAULT_USDC, abi.encodeCall(IEVault.repay, (1e6, address(protector)))))
        );
        _assertRefused(
            SUPPLY_SLOT, _batch(_vaultItem(USDT0, abi.encodeWithSignature("transfer(address,uint256)", STRANGER, 1e6)))
        );
        _assertRefused(
            SUPPLY_SLOT, _batch(_vaultItem(EVAULT_UNLISTED, abi.encodeCall(IEVault.deposit, (1e6, address(protector)))))
        );
    }

    function test_GetActionTypeByCalldata_UnlistedVaultAndEvcFunctionsRefused() external view {
        bytes[8] memory vaultCalls = [
            abi.encodeWithSignature("transfer(address,uint256)", STRANGER, 1e6),
            abi.encodeWithSignature("transferFromMax(address,address)", address(protector), STRANGER),
            abi.encodeWithSignature("approve(address,uint256)", STRANGER, type(uint256).max),
            abi.encodeWithSignature("mint(uint256,address)", 1e6, address(protector)),
            abi.encodeWithSignature("skim(uint256,address)", 1e6, address(protector)),
            abi.encodeWithSignature("pullDebt(uint256,address)", 1e6, STRANGER),
            abi.encodeWithSignature("flashLoan(uint256,bytes)", 1e6, ""),
            abi.encodeWithSignature("repayWithShares(uint256,address)", 1e6, address(protector))
        ];
        for (uint256 i; i < vaultCalls.length; i++) {
            _assertRefused(SUPPLY_SLOT, _batch(_vaultItem(EVAULT_USDT0, vaultCalls[i])));
            _assertRefused(BORROW_SLOT, _batch(_vaultItem(EVAULT_USDC, vaultCalls[i])));
        }

        bytes[5] memory evcCalls = [
            abi.encodeCall(IEVC.disableCollateral, (address(protector), EVAULT_USDT0)),
            abi.encodeCall(IEVC.setAccountOperator, (address(protector), STRANGER, true)),
            abi.encodeCall(IEVC.call, (EVAULT_USDT0, address(protector), 0, "")),
            abi.encodeCall(IEVC.batch, (new IEVC.BatchItem[](0))),
            abi.encodeCall(IEVC.disableController, (address(protector)))
        ];
        for (uint256 i; i < evcCalls.length; i++) {
            _assertRefused(SUPPLY_SLOT, _batch(_evcItem(evcCalls[i])));
        }
    }

    function test_GetActionTypeByCalldata_NonCanonicalItemDataRefused() external view {
        bytes memory deposit = abi.encodeCall(IEVault.deposit, (1e6, address(protector)));
        bytes memory withdraw = abi.encodeCall(IEVault.withdraw, (1e6, address(protector), address(protector)));
        bytes memory borrow = abi.encodeCall(IEVault.borrow, (1e6, address(protector)));

        _assertRefused(SUPPLY_SLOT, _batch(_vaultItem(EVAULT_USDT0, bytes.concat(deposit, bytes1(0)))));
        _assertRefused(SUPPLY_SLOT, _batch(_vaultItem(EVAULT_USDT0, bytes.concat(withdraw, bytes32(0)))));
        _assertRefused(BORROW_SLOT, _batch(_vaultItem(EVAULT_USDC, bytes.concat(borrow, bytes32(0)))));
        _assertRefused(
            BORROW_SLOT,
            _batch(_vaultItem(EVAULT_USDC, bytes.concat(abi.encodeCall(IEVault.disableController, ()), bytes1(0))))
        );
        _assertRefused(
            SUPPLY_SLOT,
            _batch(
                _evcItem(
                    bytes.concat(abi.encodeCall(IEVC.enableCollateral, (address(protector), EVAULT_USDT0)), bytes32(0))
                )
            )
        );
        _assertRefused(SUPPLY_SLOT, _batch(_vaultItem(EVAULT_USDT0, hex"6e553f")));
        _assertRefused(SUPPLY_SLOT, _batch(_evcItem(hex"")));
    }

    function test_GetActionTypeByCalldata_EmptyBatchOrOtherCallRefused() external view {
        _assertRefused(SUPPLY_SLOT, abi.encodeCall(IEVC.batch, (new IEVC.BatchItem[](0))));
        _assertRefused(SUPPLY_SLOT, abi.encodeCall(IEVC.call, (EVAULT_USDT0, address(protector), 0, "")));
        _assertRefused(SUPPLY_SLOT, abi.encodeCall(IEVault.deposit, (1e6, address(protector))));
    }

    function test_GetActionTypeByCalldata_SlotWithoutVaultRefused() external {
        _writeSlot(FREE_SLOT, hex"00");
        _assertRefused(
            FREE_SLOT, _batch(_evcItem(abi.encodeCall(IEVC.enableCollateral, (address(protector), EVAULT_USDT0))))
        );

        _mockSlot(FREE_SLOT, abi.encode(address(0)));
        _assertRefused(
            FREE_SLOT, _batch(_evcItem(abi.encodeCall(IEVC.enableCollateral, (address(protector), EVAULT_USDT0))))
        );
    }

    function test_GetActionTypeByCalldata_VaultCallsWithUnaccountedAssetRefused() external {
        _perform(_activate(auxReaderIndex, USDT0_AUX_INDEX, new bytes(0)));

        _assertRefused(
            SUPPLY_SLOT, _batch(_vaultItem(EVAULT_USDT0, abi.encodeCall(IEVault.deposit, (1e6, address(protector)))))
        );
        _assertAllowed(
            SUPPLY_SLOT,
            EVAULT_USDT0,
            _batch(_evcItem(abi.encodeCall(IEVC.enableCollateral, (address(protector), EVAULT_USDT0))))
        );
    }

    function test_GetActionTypeByCalldata_VaultWithoutAssetRefused() external {
        vm.mockCall(EVAULT_USDT0, abi.encodeCall(IEVault.asset, ()), abi.encode(address(0)));

        _assertRefused(
            SUPPLY_SLOT, _batch(_vaultItem(EVAULT_USDT0, abi.encodeCall(IEVault.deposit, (1e6, address(protector)))))
        );
    }

    function test_PerformMultipleActions_RefusedBatchStopsTheAction() external {
        deal(USDT0, address(protector), 100e6);
        ProtocolAction memory action = _action(
            SUPPLY_SLOT,
            _batch(_vaultItem(EVAULT_USDT0, abi.encodeCall(IEVault.deposit, (100e6, STRANGER)))),
            USDT0,
            100e6
        );

        vm.prank(PILOT);
        vm.expectRevert(bytes("E_41"));
        protector.performMultipleActions(_single(action), new bytes(0));
    }

    function test_GetTokenBalances_DepositReportedAsTheAssetsARedeemPays() external {
        _deposit(400e6);
        uint256 reported = _reported(USDT0, false);
        assertApproxEqAbs(reported, 400e6, 1, "deposit value");
        assertLe(reported, 400e6, "rounding never favours the depositor");

        uint256 before = IERC20Extended(USDT0).balanceOf(address(protector));
        _perform(
            _action(
                SUPPLY_SLOT,
                _batch(
                    _vaultItem(
                        EVAULT_USDT0,
                        abi.encodeCall(IEVault.redeem, (type(uint256).max, address(protector), address(protector)))
                    )
                ),
                address(0),
                0
            )
        );

        assertEq(
            IERC20Extended(USDT0).balanceOf(address(protector)) - before, reported, "redeem pays the reported assets"
        );
        assertEq(_reported(USDT0, false), 0);
    }

    function test_GetTokenBalances_DebtReportedAsTheAssetsAFullRepayTakes() external {
        _deposit(100e6);
        _borrow(50e6);
        assertEq(_reported(USDC, true), 50e6, "debt right after the borrow");

        vm.warp(block.timestamp + 30 days);
        uint256 reported = _reported(USDC, true);
        assertGt(reported, 50e6, "interest accrues on the debt");
        assertEq(reported, IEVaultRisk(EVAULT_USDC).debtOf(address(protector)), "the debt Euler holds");

        deal(USDC, address(protector), 51e6);
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](2);
        items[0] = _vaultItem(EVAULT_USDC, abi.encodeCall(IEVault.repay, (type(uint256).max, address(protector))));
        items[1] = _vaultItem(EVAULT_USDC, abi.encodeCall(IEVault.disableController, ()));
        _perform(_action(BORROW_SLOT, abi.encodeCall(IEVC.batch, (items)), USDC, type(uint256).max));

        assertEq(
            51e6 - IERC20Extended(USDC).balanceOf(address(protector)), reported, "full repay takes the reported debt"
        );
        assertEq(_reported(USDC, true), 0);
    }

    /// @dev The USDC vault lends against USDT0 at a borrow LTV of 94 % and a liquidation LTV of 95 %. Since 3fed4d0e
    ///      the reader refuses a borrow past HF 1.05, at 95 / 1.05 = 90.48 % of the collateral, before Euler's own
    ///      borrow LTV: 92 % is refused with E_41 although Euler would lend it.
    function test_GetTokenBalances_BorrowAboveHealthFactor105RefusedBeforeEulerLtv() external {
        (uint16 borrowLtv, uint16 liquidationLtv,,,) = IEVaultRisk(EVAULT_USDC).LTVFull(EVAULT_USDT0);
        _deposit(100e6);
        uint256 limit = 100e6 * uint256(borrowLtv) / 1e4;
        uint256 healthLimit = 100e6 * uint256(liquidationLtv) * 100 / 105 / 1e4;

        ProtocolAction memory above = _action(
            BORROW_SLOT,
            _batch(_vaultItem(EVAULT_USDC, abi.encodeCall(IEVault.borrow, (limit * 102 / 100, address(protector))))),
            address(0),
            0
        );
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_41"));
        protector.performMultipleActions(_single(above), new bytes(0));

        above.data = _batch(_vaultItem(EVAULT_USDC, abi.encodeCall(IEVault.borrow, (92e6, address(protector)))));
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_41"));
        protector.performMultipleActions(_single(above), new bytes(0));

        _borrow(healthLimit * 99 / 100);
        assertEq(_reported(USDC, true), healthLimit * 99 / 100);
    }

    function test_GetTokenBalances_DepositsDisabledByGovernorKeepNavAndWithdrawals() external {
        _deposit(100e6);
        uint256 reported = _reported(USDT0, false);
        vm.prank(IEVaultRisk(EVAULT_USDT0).governorAdmin());
        IEVaultRisk(EVAULT_USDT0).setHookConfig(address(0), OP_DEPOSIT);

        deal(USDT0, address(protector), 10e6);
        ProtocolAction memory deposit = _action(
            SUPPLY_SLOT,
            _batch(_vaultItem(EVAULT_USDT0, abi.encodeCall(IEVault.deposit, (10e6, address(protector))))),
            USDT0,
            10e6
        );
        vm.prank(PILOT);
        vm.expectRevert(
            abi.encodeWithSignature("Error(string)", string(abi.encodeWithSignature("E_OperationDisabled()")))
        );
        protector.performMultipleActions(_single(deposit), new bytes(0));

        assertEq(_reported(USDT0, false), reported, "the position is still read");
        _perform(
            _action(
                SUPPLY_SLOT,
                _batch(
                    _vaultItem(
                        EVAULT_USDT0,
                        abi.encodeCall(IEVault.redeem, (type(uint256).max, address(protector), address(protector)))
                    )
                ),
                address(0),
                0
            )
        );
        assertEq(IERC20Extended(USDT0).balanceOf(address(protector)), 10e6 + reported, "withdrawals stay open");
    }

    function test_GetTokenBalances_EmptySlotsReportNothing() external {
        _writeSlot(FREE_SLOT, hex"00");
        assertEq(_reportedCount(), 0, "no position in any slot");

        _deposit(10e6);
        assertEq(_reportedCount(), 1, "only the deposit");
    }

    function test_GetTokenBalances_MalformedSlotReverts() external {
        _writeSlot(FREE_SLOT, hex"00");
        bytes32 flags = bytes32(uint256(1) << FREE_SLOT);

        _mockSlot(FREE_SLOT, abi.encode(EVAULT_USDT0, uint256(0)));
        vm.expectRevert(bytes("EULL: data"));
        reader.getTokenBalances(protector, flags);

        _mockSlot(FREE_SLOT, abi.encode(address(0)));
        vm.expectRevert(bytes("EULL: vault"));
        reader.getTokenBalances(protector, flags);
    }

    function test_GetTokenBalances_VaultReadFailureRevertsNav() external {
        _deposit(10e6);
        vm.mockCallRevert(EVAULT_USDT0, abi.encodeWithSelector(IEVault.convertToAssets.selector), "paused");

        vm.expectRevert(bytes("paused"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetTokenBalances_VaultWithoutDebtTokenReportsDepositOnly() external {
        _deposit(10e6);
        uint256 deposit = _reported(USDT0, false);
        vm.mockCall(EVAULT_USDT0, abi.encodeCall(IEVault.dToken, ()), abi.encode(address(0)));

        assertEq(_reported(USDT0, false), deposit);
        assertEq(_reportedCount(), 1);
    }

    function test_GetTokenBalances_DepositInUnaccountedAssetSkipped() external {
        _deposit(10e6);
        _performEmergency(_activate(auxReaderIndex, USDT0_AUX_INDEX, new bytes(0)));

        assertEq(_reportedCount(), 0);
        protector.getMainTokenTotalBalance();
    }

    function test_GetMainTokenTotalBalance_OutsiderDepositForProtectorOnlyRaisesNav() external {
        _deposit(10e6);
        int256 navBefore = protector.getMainTokenTotalBalance();
        uint256 reportedBefore = _reported(USDT0, false);

        deal(USDT0, STRANGER, 1e6);
        vm.startPrank(STRANGER);
        IERC20Extended(USDT0).approve(EVAULT_USDT0, 1e6);
        IEVault(EVAULT_USDT0).deposit(1e6, address(protector));
        vm.stopPrank();

        assertApproxEqAbs(_reported(USDT0, false), reportedBefore + 1e6, 1);
        assertGt(protector.getMainTokenTotalBalance(), navBefore);
    }

    /// @dev R-EULFL-4 (R-EULFL-5 of 13.11), accepted (decision 145, accepted-findings "Native value left in the callee
    ///      can be taken by anyone"): native value sent with an EVC batch stays on the EVC, and an outsider takes it.
    function test_PerformMultipleActions_NativeValueOfEulerBatchLeftForOutsider() external {
        _deposit(2_000e6);
        deal(address(protector), 1e13);
        ProtocolAction memory borrow = _action(
            BORROW_SLOT,
            _batch(_vaultItem(EVAULT_USDC, abi.encodeCall(IEVault.borrow, (1_000e6, address(protector))))),
            address(0),
            0
        );
        borrow.native_value = 1e13;

        vm.prank(PILOT);
        bytes memory batchCall = abi.encodeCall(ProtectorV2.performMultipleActions, (_single(borrow), new bytes(0)));
        (bool performed,) = address(protector).call(batchCall);
        vm.prank(STRANGER);
        IEVC(EVC).call(STRANGER, STRANGER, type(uint256).max, "");

        assertTrue(performed, "the batch passes");
        assertEq(STRANGER.balance, 1e13, "its native value is swept by the outsider");
    }

    function _deposit(uint256 amount) internal {
        deal(USDT0, address(protector), IERC20Extended(USDT0).balanceOf(address(protector)) + amount);
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](3);
        items[0] = _evcItem(abi.encodeCall(IEVC.enableCollateral, (address(protector), EVAULT_USDT0)));
        items[1] = _vaultItem(EVAULT_USDT0, abi.encodeCall(IEVault.deposit, (amount, address(protector))));
        items[2] = _evcItem(abi.encodeCall(IEVC.enableController, (address(protector), EVAULT_USDC)));
        _perform(_action(SUPPLY_SLOT, abi.encodeCall(IEVC.batch, (items)), USDT0, amount));
    }

    function _borrow(uint256 amount) internal {
        _perform(
            _action(
                BORROW_SLOT,
                _batch(_vaultItem(EVAULT_USDC, abi.encodeCall(IEVault.borrow, (amount, address(protector))))),
                address(0),
                0
            )
        );
    }

    function _vaultItem(address vault, bytes memory data) internal view returns (IEVC.BatchItem memory) {
        return IEVC.BatchItem({targetContract: vault, onBehalfOfAccount: address(protector), value: 0, data: data});
    }

    function _evcItem(bytes memory data) internal view returns (IEVC.BatchItem memory) {
        return IEVC.BatchItem({targetContract: EVC, onBehalfOfAccount: address(0), value: 0, data: data});
    }

    function _assertAllowed(uint8 slot, address vault, bytes memory data) internal view {
        _assertType(slot, data, ActionType.ALLOWED_WITH_BALANCE_ROUNDING, EVC, vault);
    }
}

/// @notice EulerLendLibrary on a Base fork, where a borrow vault of an aux token exists: WETH collateral in eWETH-1
///         (slot 209) and a cbBTC debt in ecbBTC-1 (slot 210), cbBTC being aux 0.
contract EulerLendBaseChainTest is EulerFluidForkTestBase {
    uint256 internal constant BASE_FORK_BLOCK = 53_126_000;

    address internal constant BASE_WETH = 0x4200000000000000000000000000000000000006;
    address internal constant CBBTC = 0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf;
    address internal constant CBBTC_USD_FEED = 0x07DA0E54543a844a80ABE69c8A12F22B3aA59f9D;
    address internal constant EVAULT_WETH = 0x859160DB5841E5cfB8D3f144C6b3381A85A4b410;
    address internal constant EVAULT_CBBTC = 0x882018411Bc4A020A879CEE183441fC9fa5D7f8B;

    uint8 internal constant CBBTC_AUX_INDEX = 0;
    uint8 internal constant SUPPLY_SLOT = 209;
    uint8 internal constant BORROW_SLOT = 210;

    function setUp() public override {
        vm.createSelectFork(vm.envString("ALCHEMY_BASE_URL"), BASE_FORK_BLOCK);
        addresses = ProtocolAddressesConfig.getBaseMainnetConfig();

        AuxListing[] memory listings = new AuxListing[](1);
        listings[CBBTC_AUX_INDEX] = AuxListing(CBBTC, CBBTC_USD_FEED, true, 10_000e18, 1_000_000e18);
        _deployStand(DeploymentConfigV2.getBaseMainnetConfig(), listings);

        _writeSlot(SUPPLY_SLOT, abi.encode(EVAULT_WETH));
        _writeSlot(BORROW_SLOT, abi.encode(EVAULT_CBBTC));
    }

    function test_GetAllowedVaults_BaseListsAreGenuineVaultsOfTheConfiguredEvc() external view {
        _assertGenuineVaults(
            EulerLendLibrary.getAllowedSupplyVaults(block.chainid), addresses.eulerEVaultFactory, addresses.eulerEVC
        );
        _assertGenuineVaults(
            EulerLendLibrary.getAllowedBorrowVaults(block.chainid), addresses.eulerEVaultFactory, addresses.eulerEVC
        );
    }

    /// @dev NAV-OUT-3, accepted (decision 137, accepted-findings "An emergency action may leave the NAV incomplete"):
    ///      the cbBTC debt leaves NAV once its aux slot is dropped in an emergency, together with the borrowed cbBTC
    ///      held in the wallet.
    function test_GetMainTokenTotalBalance_DebtLeavesNavAfterEmergencyAuxRemoval() external {
        IEVC.BatchItem[] memory supplyItems = new IEVC.BatchItem[](3);
        supplyItems[0] = IEVC.BatchItem(
            addresses.eulerEVC, address(0), 0, abi.encodeCall(IEVC.enableCollateral, (address(protector), EVAULT_WETH))
        );
        supplyItems[1] = IEVC.BatchItem(
            EVAULT_WETH, address(protector), 0, abi.encodeCall(IEVault.deposit, (5 ether, address(protector)))
        );
        supplyItems[2] = IEVC.BatchItem(
            addresses.eulerEVC, address(0), 0, abi.encodeCall(IEVC.enableController, (address(protector), EVAULT_CBBTC))
        );
        _perform(_action(SUPPLY_SLOT, abi.encodeCall(IEVC.batch, (supplyItems)), BASE_WETH, 5 ether));

        IEVC.BatchItem[] memory borrowItems = new IEVC.BatchItem[](1);
        borrowItems[0] = IEVC.BatchItem(
            EVAULT_CBBTC, address(protector), 0, abi.encodeCall(IEVault.borrow, (0.01e8, address(protector)))
        );
        _perform(_action(BORROW_SLOT, abi.encodeCall(IEVC.batch, (borrowItems)), address(0), 0));
        assertEq(_reported(CBBTC, true), 0.01e8, "the cbBTC debt is reported while cbBTC is accounted");

        int256 navBefore = protector.getMainTokenTotalBalance();
        _performEmergency(_activate(auxReaderIndex, CBBTC_AUX_INDEX, new bytes(0)));

        assertEq(IEVaultRisk(EVAULT_CBBTC).debtOf(address(protector)), 0.01e8, "the debt is still owed");
        assertEq(_reported(CBBTC, true), 0, "the cbBTC debt is no longer reported");
        assertApproxEqRel(
            protector.getMainTokenTotalBalance(), navBefore, 1e14, "debt and borrowed cbBTC leave together"
        );
    }
}

/// @notice Ethereum allow-lists against the EVault factory and EVC of ProtocolAddressesConfig.
contract EulerLendEthereumAllowListTest is EulerFluidForkTestBase {
    uint256 internal constant ETHEREUM_FORK_BLOCK = 26_278_000;

    function setUp() public override {
        vm.createSelectFork(vm.envString("ALCHEMY_ETHEREUM_URL"), ETHEREUM_FORK_BLOCK);
        addresses = ProtocolAddressesConfig.getEthereumMainnetConfig();
    }

    function test_GetAllowedVaults_EthereumListsAreGenuineVaultsOfTheConfiguredEvc() external view {
        _assertGenuineVaults(
            EulerLendLibrary.getAllowedSupplyVaults(block.chainid), addresses.eulerEVaultFactory, addresses.eulerEVC
        );
        _assertGenuineVaults(
            EulerLendLibrary.getAllowedBorrowVaults(block.chainid), addresses.eulerEVaultFactory, addresses.eulerEVC
        );
    }
}
