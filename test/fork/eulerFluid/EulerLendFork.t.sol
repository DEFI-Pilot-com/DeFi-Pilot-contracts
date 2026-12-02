// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IEVC} from "../../../src/interfaces/euler/IEVC.sol";
import {IEVault} from "../../../src/interfaces/euler/IEVault.sol";
import {EulerFluidForkBase} from "./EulerFluidForkBase.sol";

interface IEVaultDebt {
    function debtOf(address account) external view returns (uint256);
}

/// @notice Euler v2 EVK vaults through ProtectorV2 and ProdReader2 on every chain where the deploy config enables
///         Euler: supply lifecycle on a borrowable vault, and collateral plus borrow lifecycle on an allow-listed pair.
contract EulerLendForkTest is EulerFluidForkBase {
    // Vaults: euler-labels <chainId>/products.json, all of them in the eulerLendLibrary allow-lists; LTVs read on the
    // pinned blocks with LTVBorrow(collateral).
    address internal constant ETH_EUSDC_70 = 0x9bD52F2805c6aF014132874124686e7b248c2Cbb; // "k3-rlusd" eUSDC-70
    address internal constant ETH_EUSDC_2 = 0x797DD80692c3b2dAdabCe8e30C07fDE5307D48a9; // "k3-prime" eUSDC-2
    address internal constant ETH_EWETH_2 = 0xD8b27CF359b7D15710a5BE299AF6e7Bf904984C2; // "k3-prime" eWETH-2, 85 %
    // "cozy-usdc": ecbBTC-13 is collateral-only (borrow cap 0), eUSDC-98 has a liquidation hook; 84 %
    address internal constant ETH_ECBBTC_13 = 0x0f3CC0aF08538A9ec551aF53e4F0a19fD7273ed9;
    address internal constant ETH_EUSDC_98 = 0x63bA834bFf27Dd1d80533a56cA27Aa058AAA1130;
    address internal constant ARB_EUSDT0_5 = 0xEE074ceB44adA094391B9C71A7Fb8ba6962D492c; // "k3-theo" eUSD₮0-5
    address internal constant ARB_EUSDC_6 = 0x44C10DA836d2aBe881b77bbB0b3DCE5f85C0C1Cc; // "k3-theo" eUSDC-6, 94 %
    address internal constant BASE_EWETH_36 = 0xDc4eFB20ce286B421F6361734a2A006a1f24Af8D; // "clearstar-fusion"
    address internal constant BASE_EUSDC_1 = 0x0A1a3b5f2041F33522C4efc754a7D096f880eE16; // "alphagrowth-base-market"
    address internal constant BASE_EWETH_1 = 0x859160DB5841E5cfB8D3f144C6b3381A85A4b410; // same cluster, 84 %
    // "clearstar-fusion": ecbETH-5 is collateral-only (borrow cap 0) for eWETH-36; 95 %
    address internal constant BASE_ECBETH_5 = 0x60C61a47804283a514bFCDF163138b7528720D0F;

    // first two slots of the Euler lend range of ProdReader2 (EULER_LEND_RANGE_START)
    uint8 internal constant LEND_SLOT = 209;
    uint8 internal constant BORROW_SLOT = 210;

    function test_EulerLend_SupplyLifecycle_Ethereum() external {
        _setUpEthereum();
        _supplyLifecycle(ETH_EUSDC_70, 10_000e6);
    }

    function test_EulerLend_SupplyLifecycle_Arbitrum() external {
        _setUpArbitrum();
        _supplyLifecycle(ARB_EUSDT0_5, 300e6);
    }

    function test_EulerLend_SupplyLifecycle_Base() external {
        _setUpBase();
        _supplyLifecycle(BASE_EWETH_36, 5 ether);
    }

    function test_EulerLend_BorrowLifecycle_Ethereum() external {
        _setUpEthereum();
        _borrowLifecycle(ETH_EUSDC_2, ETH_EWETH_2, 10_000e6, 2 ether);
    }

    function test_EulerLend_BorrowLifecycle_CollateralOnlyVault_Ethereum() external {
        _setUpEthereum();
        _borrowLifecycle(ETH_ECBBTC_13, ETH_EUSDC_98, 0.1e8, 2_000e6);
    }

    function test_EulerLend_BorrowLifecycle_CollateralOnlyVault_Base() external {
        _setUpBase();
        _borrowLifecycle(BASE_ECBETH_5, BASE_EWETH_36, 2 ether, 1 ether);
    }

    function test_EulerLend_BorrowLifecycle_Arbitrum() external {
        _setUpArbitrum();
        _borrowLifecycle(ARB_EUSDT0_5, ARB_EUSDC_6, 300e6, 100e6);
    }

    function test_EulerLend_BorrowLifecycle_Base() external {
        _setUpBase();
        _borrowLifecycle(BASE_EUSDC_1, BASE_EWETH_1, 10_000e6, 1 ether);
    }

    /// @dev Activate, deposit, top up with deposit(max), withdraw part, accrue interest, redeem(max), remove the slot.
    ///      Exit estimate: redeem pays convertToAssets rounded down, the same number the reader reports, and the
    ///      Protector sums it per token before pricing, so NAV and exit match exactly.
    function _supplyLifecycle(address vault, uint256 amount) internal {
        address asset = IEVault(vault).asset();
        deal(asset, address(protector), amount);

        _run(_activateContract(LEND_SLOT, abi.encode(vault)));
        _run(
            _batch(
                LEND_SLOT,
                _vaultItem(vault, abi.encodeCall(IEVault.deposit, (amount / 2, address(protector)))),
                asset,
                amount / 2
            )
        );
        assertEq(_navAfterExit(vault, address(0)), _nav(), "deposit: NAV != exit");

        _run(
            _batch(
                LEND_SLOT,
                _vaultItem(vault, abi.encodeCall(IEVault.deposit, (type(uint256).max, address(protector)))),
                asset,
                amount - amount / 2
            )
        );
        assertEq(IERC20Extended(asset).balanceOf(address(protector)), 0, "top-up left asset");
        assertEq(_navAfterExit(vault, address(0)), _nav(), "top-up: NAV != exit");

        _run(
            _batch(
                LEND_SLOT,
                _vaultItem(
                    vault, abi.encodeCall(IEVault.withdraw, (amount / 4, address(protector), address(protector)))
                ),
                address(0),
                0
            )
        );
        assertEq(IERC20Extended(asset).balanceOf(address(protector)), amount / 4, "partial withdraw amount");
        assertEq(_navAfterExit(vault, address(0)), _nav(), "partial withdraw: NAV != exit");

        vm.warp(block.timestamp + 10 minutes);
        vm.roll(block.number + 50);
        assertEq(_navAfterExit(vault, address(0)), _nav(), "accrued interest: NAV != exit");

        _run(
            _batch(
                LEND_SLOT,
                _vaultItem(
                    vault, abi.encodeCall(IEVault.redeem, (type(uint256).max, address(protector), address(protector)))
                ),
                address(0),
                0
            )
        );
        assertEq(IEVault(vault).balanceOf(address(protector)), 0, "shares left after redeem(max)");

        _run(_activateContract(LEND_SLOT, ""));
        assertEq(_getActiveContractFlags(), bytes32(0), "slot not removed");
        assertGe(IERC20Extended(asset).balanceOf(address(protector)) + 2, amount, "asset not back");
    }

    /// @dev Collateral slot: enableCollateral + deposit; borrow slot: enableController + borrow, accrue interest,
    ///      partial repay, repay(max) + disableController; then redeem(max) the collateral and remove both slots.
    ///      Exit estimate: repay(max) pulls debtOf rounded up, the same number dToken.balanceOf reports, so NAV and
    ///      exit match exactly.
    function _borrowLifecycle(address collateralVault, address debtVault, uint256 collateral, uint256 debt) internal {
        address collateralAsset = IEVault(collateralVault).asset();
        address debtAsset = IEVault(debtVault).asset();
        address evc = reader.EULER_EVC();
        deal(collateralAsset, address(protector), collateral);
        deal(debtAsset, address(protector), debt / 100);

        ProtocolAction[] memory activate = new ProtocolAction[](2);
        activate[0] = _activateContract(LEND_SLOT, abi.encode(collateralVault));
        activate[1] = _activateContract(BORROW_SLOT, abi.encode(debtVault));
        _run(activate);

        _run(
            _batch(
                LEND_SLOT,
                _evcItem(evc, abi.encodeCall(IEVC.enableCollateral, (address(protector), collateralVault))),
                _vaultItem(collateralVault, abi.encodeCall(IEVault.deposit, (collateral, address(protector)))),
                collateralAsset,
                collateral
            )
        );
        assertTrue(IEVC(evc).isCollateralEnabled(address(protector), collateralVault), "collateral not enabled");
        assertEq(_navAfterExit(collateralVault, debtVault), _nav(), "collateral: NAV != exit");

        _run(
            _batch(
                BORROW_SLOT,
                _evcItem(evc, abi.encodeCall(IEVC.enableController, (address(protector), debtVault))),
                _vaultItem(debtVault, abi.encodeCall(IEVault.borrow, (debt, address(protector)))),
                address(0),
                0
            )
        );
        assertEq(IEVaultDebt(debtVault).debtOf(address(protector)), debt, "debt after borrow");
        assertEq(IERC20Extended(debtAsset).balanceOf(address(protector)), debt + debt / 100, "borrowed amount");
        assertEq(_navAfterExit(collateralVault, debtVault), _nav(), "borrow: NAV != exit");

        vm.warp(block.timestamp + 10 minutes);
        vm.roll(block.number + 50);
        assertGt(IEVaultDebt(debtVault).debtOf(address(protector)), debt, "no interest accrued");
        assertEq(_navAfterExit(collateralVault, debtVault), _nav(), "accrued interest: NAV != exit");

        _run(
            _batch(
                BORROW_SLOT,
                _vaultItem(debtVault, abi.encodeCall(IEVault.repay, (debt / 2, address(protector)))),
                debtAsset,
                debt / 2
            )
        );
        assertEq(_navAfterExit(collateralVault, debtVault), _nav(), "partial repay: NAV != exit");

        _run(
            _batch(
                BORROW_SLOT,
                _vaultItem(debtVault, abi.encodeCall(IEVault.repay, (type(uint256).max, address(protector)))),
                _vaultItem(debtVault, abi.encodeCall(IEVault.disableController, ())),
                debtAsset,
                IERC20Extended(debtAsset).balanceOf(address(protector))
            )
        );
        assertEq(IEVaultDebt(debtVault).debtOf(address(protector)), 0, "debt left after repay(max)");
        assertFalse(IEVC(evc).isControllerEnabled(address(protector), debtVault), "controller still enabled");
        assertEq(_navAfterExit(collateralVault, debtVault), _nav(), "full repay: NAV != exit");

        _run(
            _batch(
                LEND_SLOT,
                _vaultItem(
                    collateralVault,
                    abi.encodeCall(IEVault.redeem, (type(uint256).max, address(protector), address(protector)))
                ),
                address(0),
                0
            )
        );
        assertEq(IEVault(collateralVault).balanceOf(address(protector)), 0, "collateral shares left");

        activate[0] = _activateContract(LEND_SLOT, "");
        activate[1] = _activateContract(BORROW_SLOT, "");
        _run(activate);
        assertEq(_getActiveContractFlags(), bytes32(0), "slots not removed");
        assertGe(IERC20Extended(collateralAsset).balanceOf(address(protector)) + 2, collateral, "collateral not back");
    }

    /// @dev Exit through the protocol by the Protector itself: repay(max) the debt, then redeem(max) the deposit.
    function _navAfterExit(address depositVault, address debtVault) internal returns (int256) {
        Call[] memory calls = new Call[](3);
        uint256 n;
        if (debtVault != address(0) && IEVaultDebt(debtVault).debtOf(address(protector)) > 0) {
            calls[n++] = _approveCall(IEVault(debtVault).asset(), debtVault);
            calls[n++] = Call(debtVault, 0, abi.encodeCall(IEVault.repay, (type(uint256).max, address(protector))));
        }
        if (IEVault(depositVault).balanceOf(address(protector)) > 0) {
            calls[n++] = Call(
                depositVault,
                0,
                abi.encodeCall(IEVault.redeem, (type(uint256).max, address(protector), address(protector)))
            );
        }
        assembly ("memory-safe") {
            mstore(calls, n)
        }
        return _navAfterCalls(calls);
    }

    function _vaultItem(address vault, bytes memory data) internal view returns (IEVC.BatchItem memory) {
        return IEVC.BatchItem({targetContract: vault, onBehalfOfAccount: address(protector), value: 0, data: data});
    }

    function _evcItem(address evc, bytes memory data) internal pure returns (IEVC.BatchItem memory) {
        return IEVC.BatchItem({targetContract: evc, onBehalfOfAccount: address(0), value: 0, data: data});
    }

    function _batch(uint8 slot, IEVC.BatchItem memory item, address approvedToken, uint256 approvedAmount)
        internal
        pure
        returns (ProtocolAction memory)
    {
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](1);
        items[0] = item;
        return _action(slot, abi.encodeCall(IEVC.batch, (items)), approvedToken, approvedAmount, 0);
    }

    function _batch(
        uint8 slot,
        IEVC.BatchItem memory first,
        IEVC.BatchItem memory second,
        address approvedToken,
        uint256 approvedAmount
    ) internal pure returns (ProtocolAction memory) {
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](2);
        items[0] = first;
        items[1] = second;
        return _action(slot, abi.encodeCall(IEVC.batch, (items)), approvedToken, approvedAmount, 0);
    }
}
