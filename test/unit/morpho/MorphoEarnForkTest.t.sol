// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IMorphoVault} from "../../../src/interfaces/morpho/IMorphoVault.sol";
import {MorphoEarnLibrary} from "../../../src/protocolReaders/morphoEarnLibrary.sol";
import {MorphoTestBase} from "./MorphoTestBase.sol";

interface IVaultV2Preview {
    function previewRedeem(uint256 shares) external view returns (uint256);
    function previewDeposit(uint256 assets) external view returns (uint256);
}

contract MorphoEarnForkTest is MorphoTestBase {
    // Allow-listed Vault V2 with a liquidity adapter: deposits go on to Morpho markets
    address internal constant USDC_VAULT = 0x610D151aE40662AE148cdBaaE1Ea5904b6AFAE78;

    function setUp() external {
        _deployForkStand();
        deal(USDC, address(protector), 10_000e6);
    }

    function test_CheckReaderData_EveryAllowListedVaultOfChainAccepted() external view {
        address[] memory vaults = MorphoEarnLibrary.getAllowedVaults(block.chainid);

        for (uint256 i; i < vaults.length; i++) {
            assertTrue(reader.checkReaderData(protector, MORPHO_EARN_INDEX, abi.encode(vaults[i])));
        }
    }

    function test_GetTokenBalances_DepositReportedAtVaultRedeemValue() external {
        uint256 expectedShares = IVaultV2Preview(USDC_VAULT).previewDeposit(10_000e6);

        _activateAndDeposit(10_000e6);

        uint256 shares = IMorphoVault(USDC_VAULT).balanceOf(address(protector));
        (uint256 reported,) = _reported(USDC);
        assertEq(shares, expectedShares);
        assertEq(reported, IVaultV2Preview(USDC_VAULT).previewRedeem(shares));
        assertLe(reported, 10_000e6);
        assertApproxEqAbs(reported, 10_000e6, 1);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(USDC).allowance(address(protector), USDC_VAULT), 0);
    }

    /// @dev Vault V2 freezes totalAssets for the rest of a transaction after its first accrual, so the read must be a
    ///      separate transaction from the deposit, as it is on chain.
    /// forge-config: default.isolate = true
    function test_GetTokenBalances_FollowsVaultInterestOverTime() external {
        _activateAndDeposit(10_000e6);
        (uint256 reportedBefore,) = _reported(USDC);

        vm.warp(block.timestamp + 30 days);

        (uint256 reported,) = _reported(USDC);
        assertEq(
            reported, IVaultV2Preview(USDC_VAULT).previewRedeem(IMorphoVault(USDC_VAULT).balanceOf(address(protector)))
        );
        assertGt(reported, reportedBefore);
    }

    function test_PerformMultipleActions_WithdrawAndRedeemReturnAssetsToProtector() external {
        _activateAndDeposit(10_000e6);

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _protocolAction(
            MORPHO_EARN_INDEX,
            address(0),
            0,
            abi.encodeCall(IMorphoVault.withdraw, (4_000e6, address(protector), address(protector)))
        );
        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, "");
        (uint256 reportedAfterWithdraw,) = _reported(USDC);

        uint256 shares = IMorphoVault(USDC_VAULT).balanceOf(address(protector));
        ProtocolAction[] memory redeemActions = new ProtocolAction[](1);
        redeemActions[0] = _protocolAction(
            MORPHO_EARN_INDEX,
            address(0),
            0,
            abi.encodeCall(IMorphoVault.redeem, (shares, address(protector), address(protector)))
        );
        vm.prank(PILOT);
        protector.performMultipleActions(redeemActions, "");

        assertApproxEqAbs(reportedAfterWithdraw, 6_000e6, 2);
        assertEq(IMorphoVault(USDC_VAULT).balanceOf(address(protector)), 0);
        (uint256 reportedAfterRedeem,) = _reported(USDC);
        assertEq(reportedAfterRedeem, 0);
        assertApproxEqAbs(IERC20Extended(USDC).balanceOf(address(protector)), 10_000e6, 2);
        assertLe(IERC20Extended(USDC).balanceOf(address(protector)), 10_000e6);
    }

    function _activateAndDeposit(uint256 assets) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(MORPHO_EARN_INDEX, abi.encode(USDC_VAULT));
        actions[1] = _protocolAction(
            MORPHO_EARN_INDEX, USDC, assets, abi.encodeCall(IMorphoVault.deposit, (assets, address(protector)))
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
    }
}
