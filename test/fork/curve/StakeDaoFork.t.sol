// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IAccountant} from "../../../src/interfaces/stakeDAO/IAccountant.sol";
import {IRewardVault} from "../../../src/interfaces/stakeDAO/IRewardVault.sol";
import {CurveForkBase} from "./CurveForkBase.sol";

interface IAccountantHarvest {
    function harvest(address[] calldata gauges, bytes[] calldata harvestData, address receiver) external;
}

/// @notice Stake DAO v2 Curve strategies through StakeDAOVaultLibrary and StakeDAORewardsLibrary: the Ethereum vault
///         under the CHECKPOINT policy with an OnlyBoost Convex sidecar, the Arbitrum vault under the HARVEST policy,
///         the accountant's main reward claim and the vault's extra reward claim. A lifecycle enters Curve, deposits
///         half the LP and then the rest, withdraws a third and then everything, exits Curve and removes the slots;
///         after every step NAV is checked against the withdrawal plus the Curve exit.
contract StakeDaoFork is CurveForkBase {
    // vaults: api.stakedao.org/api/strategies/v2/curve/{1,42161}.json; accountant (the stakeDaoAccountant of
    // ProtocolAddressesConfig): stake-dao offchain-registry data/address-book/address-book.json; the vault's LP
    // (asset()), gauge (gauge()) and CVX distributor (getRewardsDistributor(CVX)) read at the pinned blocks
    address internal constant ETH_ACCOUNTANT = 0x93b4B9bd266fFA8AF68e39EDFa8cFe2A62011Ce0;
    address internal constant ETH_VAULT = 0xD4467fBCBd3511112D2FD1af667E745D4987C8eb; // USDC/crvUSD, CHECKPOINT, $3.9M
    /// @dev Curve GaugeController: controller() of the Stake DAO strategy's MINTER() on Ethereum, read on chain 19.11.
    address internal constant ETH_GAUGE_CONTROLLER = 0x2F50D538606Fa9EDD2B11E2446BEb18C9D5846bB;
    address internal constant ETH_VAULT_POOL = 0x4DEcE678ceceb27446b35C672dC7d61F30bAD69E; // crvUSD factory USDC/crvUSD
    address internal constant ETH_VAULT_GAUGE = 0x95f00391cB5EebCd190EB58728B4CE23DbFa6ac1;
    address internal constant ETH_VAULT_REWARD_RECEIVER = 0x98f38dDDEa5C07bB934e8C9211b93Effc17B57Bf;
    address internal constant ARB_ACCOUNTANT = 0x93b4B9bd266fFA8AF68e39EDFa8cFe2A62011Ce0;
    address internal constant ARB_VAULT = 0x5E162b4AC251599a218B0C37b4854E33a54fFCa7; // USDC/USDT0, HARVEST, $0.26M
    address internal constant ARB_VAULT_POOL = 0x49b720F1Aab26260BEAec93A7BeB5BF2925b2A8F; // NG USDC/USDT0
    address internal constant ARB_VAULT_GAUGE = 0x2F8bcdF1824B91D420F8951A972eE988Ebd8544d;

    uint8 internal constant REWARDS_SLOT = 0;
    uint8 internal constant CURVE_SLOT = 1;
    uint8 internal constant VAULT_SLOT = 97;

    function test_StakeDao_CheckpointVaultEthereum_Lifecycle() external {
        _stand(true, _list(ETH_USDC, ETH_CRVUSD, ETH_CRV), false);
        _give(ETH_USDC, 3000e6);
        _give(ETH_CRVUSD, 3000e18);
        Pool memory p = _pool(ETH_VAULT_POOL, ETH_VAULT_POOL, _list(ETH_USDC, ETH_CRVUSD), false);
        _activate(CURVE_SLOT, abi.encode(p.pool));
        _run(_addAction(CURVE_SLOT, p, _arr(2000e6, 2000e18)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP");
        _activate(VAULT_SLOT, abi.encode(ETH_VAULT));

        _run(_deposit(ETH_VAULT, p.lp, lp / 2));
        assertEq(IRewardVault(ETH_VAULT).balanceOf(address(protector)), lp / 2, "shares are not 1:1 to LP");
        _assertNav("after the first deposit", _vaultExitUsd(p, ETH_VAULT));

        _run(_deposit(ETH_VAULT, p.lp, _lpOf(p)));
        assertEq(_lpOf(p), 0, "free LP left");
        assertEq(IERC20Extended(p.lp).allowance(address(protector), ETH_VAULT), 0, "allowance left to the vault");
        _assertNav("after the top-up deposit", _vaultExitUsd(p, ETH_VAULT));

        uint256 shares = IRewardVault(ETH_VAULT).balanceOf(address(protector));
        _run(_withdraw(shares / 3));
        assertEq(_lpOf(p), shares / 3, "partial withdrawal returned another LP amount");
        _assertNav("after the partial withdrawal", _vaultExitUsd(p, ETH_VAULT));

        _run(_withdraw(IRewardVault(ETH_VAULT).balanceOf(address(protector))));
        assertEq(IRewardVault(ETH_VAULT).balanceOf(address(protector)), 0, "shares left");
        _assertNav("after the full withdrawal", _vaultExitUsd(p, ETH_VAULT));

        _run(_removeAction(CURVE_SLOT, p, _lpOf(p)));
        _assertNav("after the Curve exit", 0);
        _activate(VAULT_SLOT, new bytes(0));
        _activate(CURVE_SLOT, new bytes(0));
        assertEq(uint256(_flags()) & ((1 << CURVE_SLOT) | (1 << VAULT_SLOT)), 0, "slots still active");
    }

    /// @notice DECISIONS 107, as for Convex: with all LP in the vault and the Curve slot closed, a withdrawal is
    ///         refused with E_56 until the Curve slot of the same listed pool is opened again.
    function test_StakeDao_WithdrawalNeedsTheCurveSlotOpenedAgain() external {
        _stand(true, _list(ETH_USDC, ETH_CRVUSD, ETH_CRV), false);
        _give(ETH_USDC, 2000e6);
        _give(ETH_CRVUSD, 2000e18);
        Pool memory p = _pool(ETH_VAULT_POOL, ETH_VAULT_POOL, _list(ETH_USDC, ETH_CRVUSD), false);
        _activate(CURVE_SLOT, abi.encode(p.pool));
        _run(_addAction(CURVE_SLOT, p, _arr(2000e6, 2000e18)));
        _activate(VAULT_SLOT, abi.encode(ETH_VAULT));
        _run(_deposit(ETH_VAULT, p.lp, _lpOf(p)));
        _activate(CURVE_SLOT, new bytes(0));
        assertEq(uint256(_flags()) & (1 << CURVE_SLOT), 0, "Curve slot still active");
        uint256 shares = IRewardVault(ETH_VAULT).balanceOf(address(protector));

        vm.expectRevert(bytes("E_56"));
        _run(_withdraw(shares / 2));

        _activate(CURVE_SLOT, abi.encode(p.pool));
        _run(_withdraw(shares / 2));
        assertEq(_lpOf(p), shares / 2, "withdrawal returned another LP amount");
        _assertNav("after the withdrawal with the Curve slot open", _vaultExitUsd(p, ETH_VAULT));
    }

    function test_StakeDao_HarvestVaultArbitrum_Lifecycle() external {
        _stand(false, _list(ARB_USDC, ARB_USDT, ARB_CRV), false);
        _give(ARB_USDC, 3000e6);
        _give(ARB_USDT, 3000e6);
        Pool memory p = _pool(ARB_VAULT_POOL, ARB_VAULT_POOL, _list(ARB_USDC, ARB_USDT), true);
        _activate(CURVE_SLOT, abi.encode(p.pool));
        _run(_addAction(CURVE_SLOT, p, _arr(2000e6, 2000e6)));
        uint256 lp = _lpOf(p);
        assertGt(lp, 0, "no LP");
        _activate(VAULT_SLOT, abi.encode(ARB_VAULT));

        _run(_deposit(ARB_VAULT, p.lp, lp / 2));
        assertEq(IRewardVault(ARB_VAULT).balanceOf(address(protector)), lp / 2, "shares are not 1:1 to LP");
        _assertNav("after the first deposit", _vaultExitUsd(p, ARB_VAULT));

        _run(_deposit(ARB_VAULT, p.lp, _lpOf(p)));
        assertEq(_lpOf(p), 0, "free LP left");
        assertEq(IERC20Extended(p.lp).allowance(address(protector), ARB_VAULT), 0, "allowance left to the vault");
        _assertNav("after the top-up deposit", _vaultExitUsd(p, ARB_VAULT));

        uint256 shares = IRewardVault(ARB_VAULT).balanceOf(address(protector));
        _run(_withdraw(shares / 3));
        assertEq(_lpOf(p), shares / 3, "partial withdrawal returned another LP amount");
        _assertNav("after the partial withdrawal", _vaultExitUsd(p, ARB_VAULT));

        _run(_withdraw(IRewardVault(ARB_VAULT).balanceOf(address(protector))));
        assertEq(IRewardVault(ARB_VAULT).balanceOf(address(protector)), 0, "shares left");
        _assertNav("after the full withdrawal", _vaultExitUsd(p, ARB_VAULT));

        _run(_removeAction(CURVE_SLOT, p, _lpOf(p)));
        _assertNav("after the Curve exit", 0);
        _activate(VAULT_SLOT, new bytes(0));
        _activate(CURVE_SLOT, new bytes(0));
        assertEq(uint256(_flags()) & ((1 << CURVE_SLOT) | (1 << VAULT_SLOT)), 0, "slots still active");
    }

    /// @notice The accountant's main reward claim with harvest data harvests the gauge and pays CRV to the Protector.
    function test_StakeDao_ClaimMainRewardEthereum() external {
        _stand(true, _list(ETH_USDC, ETH_CRVUSD, ETH_CRV, ETH_CVX), false);
        _give(ETH_USDC, 50_000e6);
        _give(ETH_CRVUSD, 50_000e18);
        Pool memory p = _pool(ETH_VAULT_POOL, ETH_VAULT_POOL, _list(ETH_USDC, ETH_CRVUSD), false);
        _activate(CURVE_SLOT, abi.encode(p.pool));
        _run(_addAction(CURVE_SLOT, p, _arr(50_000e6, 50_000e18)));
        _activate(VAULT_SLOT, abi.encode(ETH_VAULT));
        _run(_deposit(ETH_VAULT, p.lp, _lpOf(p)));
        _activate(REWARDS_SLOT, hex"00");
        vm.warp(block.timestamp + 7 days);
        vm.roll(block.number + 1);

        uint256 before = IERC20Extended(ETH_CRV).balanceOf(address(protector));
        _run(_claim(ETH_VAULT_GAUGE));
        assertGt(IERC20Extended(ETH_CRV).balanceOf(address(protector)), before, "no CRV paid");
    }

    function test_StakeDao_ClaimMainRewardArbitrum() external {
        _stand(false, _list(ARB_USDC, ARB_USDT, ARB_CRV, ARB_CVX), false);
        _give(ARB_USDC, 50_000e6);
        _give(ARB_USDT, 50_000e6);
        Pool memory p = _pool(ARB_VAULT_POOL, ARB_VAULT_POOL, _list(ARB_USDC, ARB_USDT), true);
        _activate(CURVE_SLOT, abi.encode(p.pool));
        _run(_addAction(CURVE_SLOT, p, _arr(50_000e6, 50_000e6)));
        _activate(VAULT_SLOT, abi.encode(ARB_VAULT));
        _run(_deposit(ARB_VAULT, p.lp, _lpOf(p)));
        _activate(REWARDS_SLOT, hex"00");
        vm.warp(block.timestamp + 7 days);
        vm.roll(block.number + 1);

        uint256 before = IERC20Extended(ARB_CRV).balanceOf(address(protector));
        _run(_claim(ARB_VAULT_GAUGE));
        assertGt(IERC20Extended(ARB_CRV).balanceOf(address(protector)), before, "no CRV paid");
    }

    /// @notice CRV is a basket token, so the main reward the Protector can claim must already be reported (owner rule:
    ///         an accounted reward token is in NAV). The claimable amount is the accountant's own formula after an
    ///         outsider's harvest; the reader reports it before the harvest. C-22, Stake DAO part.
    function test_StakeDao_PendingMainRewardIsReportedEthereum() external {
        _stand(true, _list(ETH_USDC, ETH_CRVUSD, ETH_CRV, ETH_CVX), false);
        _give(ETH_USDC, 50_000e6);
        _give(ETH_CRVUSD, 50_000e18);
        Pool memory p = _pool(ETH_VAULT_POOL, ETH_VAULT_POOL, _list(ETH_USDC, ETH_CRVUSD), false);
        _activate(CURVE_SLOT, abi.encode(p.pool));
        _run(_addAction(CURVE_SLOT, p, _arr(50_000e6, 50_000e18)));
        _activate(VAULT_SLOT, abi.encode(ETH_VAULT));
        _run(_deposit(ETH_VAULT, p.lp, _lpOf(p)));
        _activate(REWARDS_SLOT, hex"00");
        vm.warp(block.timestamp + 7 days);
        vm.roll(block.number + 1);

        IGaugeControllerCheckpoint(ETH_GAUGE_CONTROLLER).checkpoint_gauge(ETH_VAULT_GAUGE);
        uint256 claimable = _claimableAfterHarvest(ETH_ACCOUNTANT, ETH_VAULT, ETH_VAULT_GAUGE);
        assertGt(claimable, 0, "nothing to claim");
        assertApproxEqRel(_reportedCrv(ETH_CRV), claimable, ROUNDING_LIMIT, "pending CRV is not reported");
    }

    function test_StakeDao_PendingMainRewardIsReportedArbitrum() external {
        _stand(false, _list(ARB_USDC, ARB_USDT, ARB_CRV, ARB_CVX), false);
        _give(ARB_USDC, 50_000e6);
        _give(ARB_USDT, 50_000e6);
        Pool memory p = _pool(ARB_VAULT_POOL, ARB_VAULT_POOL, _list(ARB_USDC, ARB_USDT), true);
        _activate(CURVE_SLOT, abi.encode(p.pool));
        _run(_addAction(CURVE_SLOT, p, _arr(50_000e6, 50_000e6)));
        _activate(VAULT_SLOT, abi.encode(ARB_VAULT));
        _run(_deposit(ARB_VAULT, p.lp, _lpOf(p)));
        _activate(REWARDS_SLOT, hex"00");
        vm.warp(block.timestamp + 7 days);
        vm.roll(block.number + 1);

        uint256 claimable = _claimableAfterHarvest(ARB_ACCOUNTANT, ARB_VAULT, ARB_VAULT_GAUGE);
        assertGt(claimable, 0, "nothing to claim");
        assertApproxEqRel(_reportedCrv(ARB_CRV), claimable, ROUNDING_LIMIT, "pending CRV is not reported");
    }

    /// @notice An extra reward streamed by the vault (CVX from the Convex sidecar, deposited by the gauge's reward
    ///         receiver) is claimed by the Protector itself through RewardVault.claim(tokens, receiver). R-CURVE-5.
    function test_StakeDao_ClaimExtraRewardEthereum() external {
        _stand(true, _list(ETH_USDC, ETH_CRVUSD, ETH_CRV, ETH_CVX), false);
        _give(ETH_USDC, 50_000e6);
        _give(ETH_CRVUSD, 50_000e18);
        Pool memory p = _pool(ETH_VAULT_POOL, ETH_VAULT_POOL, _list(ETH_USDC, ETH_CRVUSD), false);
        _activate(CURVE_SLOT, abi.encode(p.pool));
        _run(_addAction(CURVE_SLOT, p, _arr(50_000e6, 50_000e18)));
        _activate(VAULT_SLOT, abi.encode(ETH_VAULT));
        _run(_deposit(ETH_VAULT, p.lp, _lpOf(p)));
        _activate(REWARDS_SLOT, hex"00");
        vm.warp(block.timestamp + 7 days);
        vm.roll(block.number + 1);
        deal(ETH_CVX, ETH_VAULT_REWARD_RECEIVER, 700e18);
        vm.startPrank(ETH_VAULT_REWARD_RECEIVER);
        IERC20Extended(ETH_CVX).approve(ETH_VAULT, 700e18);
        IRewardVault(ETH_VAULT).depositRewards(ETH_CVX, 700e18);
        vm.stopPrank();
        vm.warp(block.timestamp + 2 days);
        IGaugeControllerCheckpoint(ETH_GAUGE_CONTROLLER).checkpoint_gauge(IRewardVault(ETH_VAULT).gauge());
        uint256 earned = IRewardVault(ETH_VAULT).earned(address(protector), ETH_CVX);
        assertGt(earned, 0, "no extra reward earned");

        address[] memory tokens = new address[](1);
        tokens[0] = ETH_CVX;
        uint256 before = IERC20Extended(ETH_CVX).balanceOf(address(protector));
        _run(_plain(VAULT_SLOT, abi.encodeWithSignature("claim(address[],address)", tokens, address(protector))));
        assertEq(IERC20Extended(ETH_CVX).balanceOf(address(protector)) - before, earned, "extra reward not paid");
    }

    // --- Stake DAO calls and the independent value of a vault position ---

    function _deposit(address vault, address lp, uint256 amount) internal view returns (ProtocolAction memory) {
        address[] memory tokens = new address[](1);
        tokens[0] = lp;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = amount;
        return _action(
            VAULT_SLOT,
            abi.encodeWithSignature("deposit(uint256,address)", amount, address(protector)),
            tokens,
            amounts,
            0
        );
    }

    function _withdraw(uint256 amount) internal view returns (ProtocolAction memory) {
        return _plain(
            VAULT_SLOT,
            abi.encodeWithSignature("withdraw(uint256,address,address)", amount, address(protector), address(protector))
        );
    }

    /// @notice Accountant.claim of the gauge's main reward with (empty) harvest data, which harvests first.
    function _claim(address gauge) internal view returns (ProtocolAction memory) {
        address[] memory gauges = new address[](1);
        gauges[0] = gauge;
        return _plain(REWARDS_SLOT, abi.encodeCall(IAccountant.claim, (gauges, new bytes[](1))));
    }

    /// @notice What withdrawing all shares from the vault and exiting all free LP pays the Protector, on a snapshot
    ///         that is reverted afterwards.
    function _vaultExitUsd(Pool memory p, address vault) internal returns (uint256 paid) {
        uint256 snap = vm.snapshotState();
        uint256 before = _heldUsd();
        uint256 shares = IRewardVault(vault).balanceOf(address(protector));
        if (shares != 0) {
            vm.prank(address(protector));
            IRewardVault(vault).withdraw(shares, address(protector), address(protector));
        }
        if (_lpOf(p) != 0) _callAsProtector(p.pool, _removeData(p, _lpOf(p)));
        paid = _heldUsd() - before;
        vm.revertToState(snap);
    }

    /// @notice CRV the reader reports for the vault slot alone.
    function _reportedCrv(address crv) internal view returns (uint256 amount) {
        (IERC20Extended[] memory tokens, uint256[] memory amounts,) =
            reader2.getTokenBalances(protector, bytes32(uint256(1) << VAULT_SLOT));
        for (uint256 i; i < tokens.length; i++) {
            if (address(tokens[i]) == crv) amount += amounts[i];
        }
    }

    /// @notice What the Protector can claim once an outsider harvests the gauge: the accountant's claim formula
    ///         pendingRewards + (vault integral - account integral) * balance / SCALING_FACTOR, on a reverted snapshot.
    function _claimableAfterHarvest(address accountant, address vault, address gauge)
        internal
        returns (uint256 amount)
    {
        uint256 snap = vm.snapshotState();
        address[] memory gauges = new address[](1);
        gauges[0] = gauge;
        address outsider = makeAddr("harvester");
        vm.prank(outsider);
        IAccountantHarvest(accountant).harvest(gauges, new bytes[](1), outsider);
        (uint128 balance, uint256 accountIntegral, uint256 pending) =
            IAccountant(accountant).accounts(vault, address(protector));
        (uint256 vaultIntegral,,,,,,) = IAccountant(accountant).vaults(vault);
        amount =
            pending + (vaultIntegral - accountIntegral) * uint256(balance) / IAccountant(accountant).SCALING_FACTOR();
        vm.revertToState(snap);
    }
}

interface IGaugeControllerCheckpoint {
    function checkpoint_gauge(address gauge) external;
}
