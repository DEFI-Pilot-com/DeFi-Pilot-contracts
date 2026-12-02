// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {ICurveMetaRegistry} from "../../../src/interfaces/curve/ICurveMetaRegistry.sol";
import {IAccountant} from "../../../src/interfaces/stakeDAO/IAccountant.sol";
import {IProtocolController} from "../../../src/interfaces/stakeDAO/IProtocolController.sol";
import {IRewardVault} from "../../../src/interfaces/stakeDAO/IRewardVault.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {CurveReaderTestBase} from "./CurveReaderTestBase.sol";
import {MockCurvePool, MockStakeDaoRewardVault, MockStakeDaoProtocolController} from "./CurveProtocolMocks.sol";

/// @notice Stake DAO v2 reward vaults and the accountant claim. Vault shares are the accountant balance and convert 1:1
///         to the LP; the claimable main reward is
///         pendingRewards + (vault integral - account integral) * balance / 1e27, exactly what Accountant._claim pays.
contract StakeDAOLibraryTest is CurveReaderTestBase {
    address internal GAUGE = makeAddr("curve gauge");

    MockCurvePool internal pool;
    MockStakeDaoRewardVault internal vault;

    function setUp() public override {
        super.setUp();
        pool = _deployStablePool();
        vault = new MockStakeDaoRewardVault(address(pool), GAUGE, accountant);
        controller.setGauge(GAUGE, address(vault), address(pool), CURVE_PROTOCOL_ID, false);
    }

    function test_GetActionTypeBySelector_DepositAndWithdrawGoToCalldataCheck() external {
        _activate(STAKEDAO_VAULT_INDEX, abi.encode(address(vault)));

        (ActionType depositType, address depositCallee, address depositReceiver) =
            reader.getActionTypeBySelector(protector, STAKEDAO_VAULT_INDEX, IRewardVault.deposit.selector);
        (ActionType withdrawType, address withdrawCallee,) =
            reader.getActionTypeBySelector(protector, STAKEDAO_VAULT_INDEX, IRewardVault.withdraw.selector);

        assertEq(uint8(depositType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(depositCallee, address(vault));
        assertEq(depositReceiver, address(vault));
        assertEq(uint8(withdrawType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(withdrawCallee, address(vault));
    }

    function test_GetActionTypeBySelector_OtherVaultFunctionsRefused() external {
        _activate(STAKEDAO_VAULT_INDEX, abi.encode(address(vault)));
        bytes4[5] memory refused = [
            bytes4(keccak256("deposit(uint256,address,address)")),
            bytes4(keccak256("mint(uint256,address)")),
            bytes4(keccak256("redeem(uint256,address,address)")),
            bytes4(keccak256("claim(address,address[],address)")),
            bytes4(keccak256("transfer(address,uint256)"))
        ];

        for (uint256 i; i < refused.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeBySelector(protector, STAKEDAO_VAULT_INDEX, refused[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
            assertEq(callee, address(0));
            assertEq(receiver, address(0));
        }
    }

    function test_GetActionTypeBySelector_SlotWithoutVaultRefused() external {
        _activate(STAKEDAO_VAULT_INDEX, hex"00");
        (ActionType emptySlot,,) =
            reader.getActionTypeBySelector(protector, STAKEDAO_VAULT_INDEX, IRewardVault.deposit.selector);

        _mockReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(0)));
        (ActionType zeroVault,,) =
            reader.getActionTypeBySelector(protector, STAKEDAO_VAULT_INDEX, IRewardVault.deposit.selector);

        assertEq(uint8(emptySlot), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(zeroVault), uint8(ActionType.NOT_ALLOWED));
    }

    function test_GetActionTypeByCalldata_DepositAndWithdrawForTheProtectorAllowedWithRounding() external {
        _activate(STAKEDAO_VAULT_INDEX, abi.encode(address(vault)));

        (ActionType depositType, address depositCallee, address depositReceiver) = reader.getActionTypeByCalldata(
            protector, STAKEDAO_VAULT_INDEX, abi.encodeCall(IRewardVault.deposit, (100e18, address(protector)))
        );
        (ActionType withdrawType, address withdrawCallee,) = reader.getActionTypeByCalldata(
            protector,
            STAKEDAO_VAULT_INDEX,
            abi.encodeCall(IRewardVault.withdraw, (100e18, address(protector), address(protector)))
        );

        assertEq(uint8(depositType), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        assertEq(depositCallee, address(vault));
        assertEq(depositReceiver, address(vault));
        assertEq(uint8(withdrawType), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        assertEq(withdrawCallee, address(vault));
    }

    function test_GetActionTypeByCalldata_SharesOrAssetsForSomeoneElseRefused() external {
        _activate(STAKEDAO_VAULT_INDEX, abi.encode(address(vault)));
        bytes[7] memory refused = [
            abi.encodeCall(IRewardVault.deposit, (100e18, OUTSIDER)),
            abi.encodeCall(IRewardVault.deposit, (100e18, address(0))),
            bytes.concat(abi.encodeCall(IRewardVault.deposit, (100e18, address(protector))), hex"00"),
            abi.encodeCall(IRewardVault.withdraw, (100e18, OUTSIDER, address(protector))),
            abi.encodeCall(IRewardVault.withdraw, (100e18, address(protector), OUTSIDER)),
            abi.encodeWithSelector(IRewardVault.withdraw.selector, 100e18, address(protector)),
            abi.encodeWithSignature("redeem(uint256,address,address)", 100e18, address(protector), address(protector))
        ];

        for (uint256 i; i < refused.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeByCalldata(protector, STAKEDAO_VAULT_INDEX, refused[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), vm.toString(i));
            assertEq(callee, address(0));
            assertEq(receiver, address(0));
        }
    }

    /// @dev Master 1d6a3f86: the extra reward claim of the vault is allowed only with the Protector as receiver.
    function test_GetActionTypeBySelector_ExtraRewardClaimGoesToCalldataCheck() external {
        _activate(STAKEDAO_VAULT_INDEX, abi.encode(address(vault)));

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeBySelector(
            protector, STAKEDAO_VAULT_INDEX, bytes4(keccak256("claim(address[],address)"))
        );

        assertEq(uint8(actionType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(callee, address(vault));
        assertEq(receiver, address(vault));
    }

    function test_GetActionTypeByCalldata_ExtraRewardClaimToTheProtectorAllowedWithoutDecrease() external {
        _activate(STAKEDAO_VAULT_INDEX, abi.encode(address(vault)));
        address[] memory tokens = new address[](1);
        tokens[0] = address(dai);

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            STAKEDAO_VAULT_INDEX,
            abi.encodeWithSignature("claim(address[],address)", tokens, address(protector))
        );

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE));
        assertEq(callee, address(vault));
        assertEq(receiver, address(vault));
    }

    function test_GetActionTypeByCalldata_ExtraRewardClaimToSomeoneElseOrShortRefused() external {
        _activate(STAKEDAO_VAULT_INDEX, abi.encode(address(vault)));
        address[] memory tokens = new address[](1);
        tokens[0] = address(dai);
        bytes4 claimSelector = bytes4(keccak256("claim(address[],address)"));
        bytes[3] memory refused = [
            abi.encodeWithSelector(claimSelector, tokens, OUTSIDER),
            abi.encodeWithSelector(claimSelector, tokens, address(0)),
            bytes.concat(claimSelector, bytes32(uint256(64)), bytes32(uint256(uint160(address(protector)))))
        ];

        for (uint256 i; i < refused.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeByCalldata(protector, STAKEDAO_VAULT_INDEX, refused[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), vm.toString(i));
            assertEq(callee, address(0));
            assertEq(receiver, address(0));
        }
    }

    /// @dev Master 1d6a3f86: every extra reward token of the vault is reported with RewardVault.earned, with or
    ///      without shares; a token outside the basket and aux registry is left out by the accumulator.
    function test_GetTokenBalances_ExtraRewardsReportedThroughEarned() external {
        _activate(STAKEDAO_VAULT_INDEX, abi.encode(address(vault)));
        vault.addExtraReward(address(usdc), address(protector), 3e6);
        vault.addExtraReward(makeAddr("unlisted reward"), address(protector), 5e18);

        (IERC20Extended[] memory tokens, uint256[] memory amounts,) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << STAKEDAO_VAULT_INDEX));

        assertEq(tokens.length, 1, "only the accounted extra reward");
        assertEq(address(tokens[0]), address(usdc));
        assertEq(amounts[0], 3e6);
    }

    function test_CheckReaderData_RegisteredVaultOfValuableCurvePoolAccepted() external view {
        assertTrue(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(vault))));
    }

    function test_CheckReaderData_VaultTheControllerDoesNotMapBackRefused() external {
        MockStakeDaoRewardVault impostor = new MockStakeDaoRewardVault(address(pool), GAUGE, accountant);
        assertFalse(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(impostor))), "impostor");

        controller.setGauge(GAUGE, address(vault), address(pool), CURVE_PROTOCOL_ID, true);
        assertFalse(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(vault))), "shut down");

        controller.setGauge(GAUGE, address(vault), address(pool), bytes4(0x12345678), false);
        assertFalse(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(vault))), "other protocol");
    }

    function test_CheckReaderData_RegistrationLookupsThatFailRefuse() external {
        MockStakeDaoRewardVault noGauge = new MockStakeDaoRewardVault(address(pool), address(0), accountant);
        assertFalse(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(noGauge))), "zero gauge");

        vm.mockCallRevert(address(vault), abi.encodeCall(IRewardVault.gauge, ()), "");
        assertFalse(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(vault))), "gauge reverts");
        vm.clearMockedCalls();

        vm.mockCallRevert(address(controller), abi.encodeCall(IProtocolController.gauge, (GAUGE)), "");
        assertFalse(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(vault))), "controller reverts");
        vm.clearMockedCalls();

        vm.mockCallRevert(address(accountant), abi.encodeCall(IAccountant.PROTOCOL_CONTROLLER, ()), "");
        assertFalse(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(vault))), "accountant reverts");
        vm.clearMockedCalls();

        accountant.setProtocolController(address(0));
        assertFalse(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(vault))), "no controller");
    }

    function test_CheckReaderData_FailingProtocolIdOfAccountantReverts() external {
        vm.mockCallRevert(address(accountant), abi.encodeCall(IAccountant.PROTOCOL_ID, ()), "no id");

        vm.expectRevert("no id");
        reader.checkReaderData(protector, STAKEDAO_VAULT_INDEX, abi.encode(address(vault)));
    }

    function test_CheckReaderData_AccountantWithoutRewardTokenOrScaleRefused() external {
        accountant.setRewardToken(address(0));
        assertFalse(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(vault))), "zero reward token");
        accountant.setRewardToken(address(crv));

        vm.mockCallRevert(address(accountant), abi.encodeCall(IAccountant.REWARD_TOKEN, ()), "");
        assertFalse(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(vault))), "reward token reverts");
        vm.clearMockedCalls();

        accountant.setScalingFactor(0);
        assertFalse(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(vault))), "zero scale");
        accountant.setScalingFactor(1e27);

        vm.mockCallRevert(address(accountant), abi.encodeCall(IAccountant.SCALING_FACTOR, ()), "");
        assertFalse(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(vault))), "scale reverts");
    }

    function test_CheckReaderData_VaultWithoutAssetRefused() external {
        vm.mockCall(address(vault), abi.encodeCall(IRewardVault.asset, ()), abi.encode(address(0)));
        assertFalse(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(vault))), "zero asset");

        vm.mockCallRevert(address(vault), abi.encodeCall(IRewardVault.asset, ()), "");
        assertFalse(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(vault))), "asset reverts");
    }

    function test_CheckReaderData_NonCurveAssetMustBeAccounted() external {
        MockStakeDaoRewardVault usdcVault = _registerVault(address(usdc), makeAddr("usdc gauge"));
        MockStakeDaoRewardVault fraxVault =
            _registerVault(address(new MockToken("Frax", "FRAX", 18, false)), makeAddr("frax gauge"));

        assertTrue(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(usdcVault))));
        assertFalse(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(fraxVault))));
    }

    function test_CheckReaderData_NgPoolAssetResolvedAsItsOwnPool() external {
        MockCurvePool ngPool = _newPool(1.2e18, false);
        ngPool.mint(LP_HOLDER, 2_500_000e18);
        registry.setPool(address(ngPool), address(0), _stableCoins(), _stableBalances());
        MockStakeDaoRewardVault ngVault = _registerVault(address(ngPool), makeAddr("ng gauge"));

        assertTrue(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(ngVault))), "registry has no LP entry");

        vm.mockCallRevert(
            address(registry), abi.encodeCall(ICurveMetaRegistry.get_pool_from_lp_token, (address(ngPool))), ""
        );
        assertTrue(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(ngVault))), "LP lookup reverts");
    }

    function test_CheckReaderData_AssetTheRegistryCanNotDescribeMustBeAccounted() external {
        MockCurvePool ngPool = _newPool(1.2e18, false);
        ngPool.mint(LP_HOLDER, 2_500_000e18);
        registry.setPool(address(ngPool), address(0), _stableCoins(), _stableBalances());
        MockStakeDaoRewardVault ngVault = _registerVault(address(ngPool), makeAddr("ng gauge"));

        vm.mockCallRevert(address(registry), abi.encodeCall(ICurveMetaRegistry.get_balances, (address(ngPool))), "");
        assertFalse(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(ngVault))), "balances revert");
        vm.clearMockedCalls();

        registry.setPool(address(ngPool), address(0), new address[](0), new uint256[](0));
        assertFalse(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(ngVault))), "no coins");
    }

    function test_CheckReaderData_CurveAssetOfUnvaluablePoolRefused() external {
        address[] memory coins = _stableCoins();
        coins[2] = address(new MockToken("Frax", "FRAX", 18, false));
        registry.setPool(address(pool), address(pool), coins, _stableBalances());

        assertFalse(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(vault))));
    }

    function test_CheckReaderData_MalformedDuplicateOrZeroPayloadRefused() external {
        _activate(STAKEDAO_VAULT_INDEX, abi.encode(address(vault)));
        _activate(STAKEDAO_VAULT_INDEX + 1, abi.encode(address(_registerVault(address(usdc), makeAddr("usdc gauge")))));

        assertFalse(_checkReaderData(STAKEDAO_VAULT_LAST_INDEX, abi.encode(address(vault))));
        assertFalse(_checkReaderData(STAKEDAO_VAULT_LAST_INDEX, abi.encodePacked(address(vault))));
        assertFalse(_checkReaderData(STAKEDAO_VAULT_LAST_INDEX, abi.encode(address(0))));
        assertTrue(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(vault))));
    }

    function test_CheckReaderData_ChainWithoutStakeDaoRefuses() external {
        ProdReader2 withoutAccountant =
            _deployReader(address(registry), address(ngFactory), address(booster), address(0));
        ProdReader2 withoutRegistry =
            _deployReader(address(0), address(ngFactory), address(booster), address(accountant));

        assertFalse(withoutAccountant.checkReaderData(protector, STAKEDAO_VAULT_INDEX, abi.encode(address(vault))));
        assertFalse(withoutRegistry.checkReaderData(protector, STAKEDAO_VAULT_INDEX, abi.encode(address(vault))));
    }

    function test_GetTokenBalances_SharesReportedAsPoolCoinsPlusClaimableReward() external {
        _activate(STAKEDAO_VAULT_INDEX, abi.encode(address(vault)));
        accountant.setVaultIntegral(address(vault), 7e23);
        accountant.setAccount(address(vault), address(protector), 25_000e18, 5e23, 1e18);

        (uint256 daiAmount,) = _reported(STAKEDAO_VAULT_INDEX, address(dai));
        (uint256 usdcAmount,) = _reported(STAKEDAO_VAULT_INDEX, address(usdc));
        (uint256 crvAmount,) = _reported(STAKEDAO_VAULT_INDEX, address(crv));

        assertEq(daiAmount, 10_000e18);
        assertEq(usdcAmount, 10_000e6);
        // Accountant._claim: 1 pending + (7e23 - 5e23) * 25000 / 1e27
        assertEq(crvAmount, 1e18 + 5e18);
    }

    function test_GetTokenBalances_ClaimableRewardReportedWithoutShares() external {
        _activate(STAKEDAO_VAULT_INDEX, abi.encode(address(vault)));
        accountant.setAccount(address(vault), address(protector), 0, 0, 2e18);

        (IERC20Extended[] memory tokens, uint256[] memory amounts,) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << STAKEDAO_VAULT_INDEX));

        assertEq(tokens.length, 1);
        assertEq(address(tokens[0]), address(crv));
        assertEq(amounts[0], 2e18);
    }

    function test_GetTokenBalances_NonCurveAssetReportedAsItself() external {
        MockStakeDaoRewardVault usdcVault = _registerVault(address(usdc), makeAddr("usdc gauge"));
        _activate(STAKEDAO_VAULT_INDEX, abi.encode(address(usdcVault)));
        accountant.setAccount(address(usdcVault), address(protector), 1_000e6, 0, 0);

        (uint256 usdcAmount,) = _reported(STAKEDAO_VAULT_INDEX, address(usdc));

        assertEq(usdcAmount, 1_000e6);
    }

    function test_GetTokenBalances_AssetThatStoppedBeingAccountedReverts() external {
        MockStakeDaoRewardVault eurcVault = _registerVault(address(eurc), makeAddr("eurc gauge"));
        _activate(STAKEDAO_VAULT_INDEX, abi.encode(address(eurcVault)));
        accountant.setAccount(address(eurcVault), address(protector), 1_000e6, 0, 0);
        (uint256 eurcAmount,) = _reported(STAKEDAO_VAULT_INDEX, address(eurc));
        assertEq(eurcAmount, 1_000e6);

        accountant.setAccount(address(eurcVault), address(protector), 0, 0, 0);
        _setAuxActive(EURC_AUX_INDEX, false);
        accountant.setAccount(address(eurcVault), address(protector), 1_000e6, 0, 0);
        vm.expectRevert("SDAO: pool");
        reader.getTokenBalances(protector, bytes32(uint256(1) << STAKEDAO_VAULT_INDEX));

        vm.mockCall(address(eurcVault), abi.encodeCall(IRewardVault.asset, ()), abi.encode(address(0)));
        vm.expectRevert("SDAO: pool");
        reader.getTokenBalances(protector, bytes32(uint256(1) << STAKEDAO_VAULT_INDEX));
    }

    function test_GetTokenBalances_FailedPoolLookupOfCurveLpReverts() external {
        MockToken lpToken = new MockToken("Curve 3pool", "3CRV", 18, false);
        lpToken.mint(LP_HOLDER, 2_500_000e18);
        MockCurvePool oldPool = _newPool(1.2e18, false);
        registry.setPool(address(oldPool), address(lpToken), _stableCoins(), _stableBalances());
        MockStakeDaoRewardVault lpVault = _registerVault(address(lpToken), makeAddr("3pool gauge"));
        _activate(STAKEDAO_VAULT_INDEX, abi.encode(address(lpVault)));
        accountant.setAccount(address(lpVault), address(protector), 25_000e18, 0, 0);
        (uint256 usdcAmount,) = _reported(STAKEDAO_VAULT_INDEX, address(usdc));
        assertEq(usdcAmount, 10_000e6);

        vm.mockCallRevert(
            address(registry), abi.encodeCall(ICurveMetaRegistry.get_pool_from_lp_token, (address(lpToken))), ""
        );
        vm.expectRevert("SDAO: pool");
        reader.getTokenBalances(protector, bytes32(uint256(1) << STAKEDAO_VAULT_INDEX));
    }

    function test_GetTokenBalances_MasterSlotAndVaultCountLpOnce() external {
        _activate(CURVE_INDEX, abi.encode(address(pool)));
        _activate(STAKEDAO_VAULT_INDEX, abi.encode(address(vault)));
        _moveLp(pool, address(protector), 10_000e18);
        accountant.setAccount(address(vault), address(protector), 15_000e18, 0, 0);

        assertEq(protector.getMainTokenTotalBalance(), 30_000e6);
    }

    function test_GetTokenBalances_SlotWithoutVaultOrMalformedPayload() external {
        _activate(STAKEDAO_VAULT_INDEX, hex"00");
        (IERC20Extended[] memory tokens,,) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << STAKEDAO_VAULT_INDEX));
        assertEq(tokens.length, 0);

        _mockReaderData(STAKEDAO_VAULT_INDEX, abi.encodePacked(address(vault)));
        vm.expectRevert("SDAO: data");
        reader.getTokenBalances(protector, bytes32(uint256(1) << STAKEDAO_VAULT_INDEX));

        _mockReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(0)));
        vm.expectRevert("SDAO: vault");
        reader.getTokenBalances(protector, bytes32(uint256(1) << STAKEDAO_VAULT_INDEX));
    }

    function test_GetActionTypeBySelector_ClaimOnRegisteredAccountantAllowedWithoutDecrease() external view {
        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, STAKEDAO_REWARDS_INDEX, IAccountant.claim.selector);

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE));
        assertEq(callee, address(accountant));
        assertEq(receiver, address(accountant));
    }

    function test_GetActionTypeBySelector_ClaimToReceiverOrOnBehalfRefused() external view {
        bytes4[2] memory refused = [
            bytes4(keccak256("claim(address[],bytes[],address)")),
            bytes4(keccak256("claim(address[],address,bytes[],address)"))
        ];

        for (uint256 i; i < refused.length; i++) {
            (ActionType actionType, address callee,) =
                reader.getActionTypeBySelector(protector, STAKEDAO_REWARDS_INDEX, refused[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
            assertEq(callee, address(0));
        }
    }

    function test_GetActionTypeBySelector_ClaimOnUnregisteredAccountantRefused() external {
        MockStakeDaoProtocolController otherController = new MockStakeDaoProtocolController();
        accountant.setProtocolController(address(otherController));
        assertEq(_claimType(), uint8(ActionType.NOT_ALLOWED), "controller lists another accountant");

        accountant.setProtocolController(address(0));
        assertEq(_claimType(), uint8(ActionType.NOT_ALLOWED), "no controller");
        accountant.setProtocolController(address(controller));

        accountant.setProtocolId(bytes4(0));
        assertEq(_claimType(), uint8(ActionType.NOT_ALLOWED), "no protocol id");
        accountant.setProtocolId(CURVE_PROTOCOL_ID);

        vm.mockCallRevert(address(accountant), abi.encodeCall(IAccountant.PROTOCOL_CONTROLLER, ()), "");
        assertEq(_claimType(), uint8(ActionType.NOT_ALLOWED), "controller lookup reverts");
        vm.clearMockedCalls();

        vm.mockCallRevert(address(accountant), abi.encodeCall(IAccountant.PROTOCOL_ID, ()), "");
        assertEq(_claimType(), uint8(ActionType.NOT_ALLOWED), "protocol id reverts");
        vm.clearMockedCalls();

        vm.mockCallRevert(address(controller), abi.encodeCall(IProtocolController.accountant, (CURVE_PROTOCOL_ID)), "");
        assertEq(_claimType(), uint8(ActionType.NOT_ALLOWED), "accountant lookup reverts");
    }

    function test_GetActionTypeBySelector_ChainWithoutStakeDaoRefusesClaim() external {
        ProdReader2 withoutAccountant =
            _deployReader(address(registry), address(ngFactory), address(booster), address(0));

        (ActionType actionType,,) =
            withoutAccountant.getActionTypeBySelector(protector, STAKEDAO_REWARDS_INDEX, IAccountant.claim.selector);

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
    }

    function _claimType() internal view returns (uint8) {
        (ActionType actionType,,) =
            reader.getActionTypeBySelector(protector, STAKEDAO_REWARDS_INDEX, IAccountant.claim.selector);
        return uint8(actionType);
    }

    function _registerVault(address asset, address gauge) internal returns (MockStakeDaoRewardVault registered) {
        registered = new MockStakeDaoRewardVault(asset, gauge, accountant);
        controller.setGauge(gauge, address(registered), asset, CURVE_PROTOCOL_ID, false);
    }
}
