// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ActionType} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IMorphoVault} from "../../../src/interfaces/morpho/IMorphoVault.sol";
import {MorphoEarnLibrary} from "../../../src/protocolReaders/morphoEarnLibrary.sol";
import {MorphoTestBase} from "./MorphoTestBase.sol";
import {MockVaultV2, MockVaultV2Factory, MockAdapterRegistry} from "./MorphoMocks.sol";

contract MorphoEarnLibraryTest is MorphoTestBase {
    // Allow-listed Arbitrum Vault V2 vaults
    address internal constant USDC_VAULT = 0x610D151aE40662AE148cdBaaE1Ea5904b6AFAE78;
    address internal constant SECOND_VAULT = 0x5837e4189819637853a357aF36650902347F5e73;

    bytes4 internal constant SET_ADAPTER_REGISTRY = bytes4(keccak256("setAdapterRegistry(address)"));
    bytes4 internal constant MINT = bytes4(keccak256("mint(uint256,address)"));

    address internal ADAPTER = makeAddr("adapter");

    MockVaultV2Factory internal factory;
    MockAdapterRegistry internal registry;
    MockVaultV2 internal vault;

    function setUp() external {
        factory = new MockVaultV2Factory();
        registry = new MockAdapterRegistry();
        registry.setInRegistry(ADAPTER, true);
        vault = _etchVault(USDC_VAULT, USDC);
        _etchVault(SECOND_VAULT, USDC);
        _deployMockStand(address(0), address(factory));
    }

    function test_GetActionTypeBySelector_DepositWithdrawAndRedeemNeedCalldataVerification() external {
        _activate(MORPHO_EARN_INDEX, abi.encode(USDC_VAULT));
        bytes4[3] memory selectors =
            [IMorphoVault.deposit.selector, IMorphoVault.withdraw.selector, IMorphoVault.redeem.selector];

        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeBySelector(protector, MORPHO_EARN_INDEX, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
            assertEq(callee, USDC_VAULT);
            assertEq(receiver, USDC_VAULT);
        }
    }

    function test_GetActionTypeBySelector_MintTransferAndApproveNotAllowed() external {
        _activate(MORPHO_EARN_INDEX, abi.encode(USDC_VAULT));
        bytes4[3] memory selectors = [MINT, IERC20.transfer.selector, IERC20.approve.selector];

        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeBySelector(protector, MORPHO_EARN_INDEX, selectors[i]);
            _assertNotAllowed(actionType, callee, receiver);
        }
    }

    function test_GetActionTypeBySelector_EmptyOrZeroVaultSlotNotAllowed() external {
        _activate(MORPHO_EARN_INDEX, hex"00");
        _mockReaderData(MORPHO_EARN_INDEX + 1, abi.encode(address(0)));

        (ActionType emptyType, address emptyCallee, address emptyReceiver) =
            reader.getActionTypeBySelector(protector, MORPHO_EARN_INDEX, IMorphoVault.deposit.selector);
        (ActionType zeroType, address zeroCallee, address zeroReceiver) =
            reader.getActionTypeBySelector(protector, MORPHO_EARN_INDEX + 1, IMorphoVault.deposit.selector);

        _assertNotAllowed(emptyType, emptyCallee, emptyReceiver);
        _assertNotAllowed(zeroType, zeroCallee, zeroReceiver);
    }

    function test_GetActionTypeByCalldata_DepositToProtectorAllowedWithRounding() external {
        _activate(MORPHO_EARN_INDEX, abi.encode(USDC_VAULT));

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector, MORPHO_EARN_INDEX, abi.encodeCall(IMorphoVault.deposit, (1_000e6, address(protector)))
        );

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        assertEq(callee, USDC_VAULT);
        assertEq(receiver, USDC_VAULT);
    }

    function test_GetActionTypeByCalldata_WithdrawAndRedeemOfProtectorSharesToProtectorAllowedWithRounding() external {
        _activate(MORPHO_EARN_INDEX, abi.encode(USDC_VAULT));
        bytes[2] memory calls = [
            abi.encodeCall(IMorphoVault.withdraw, (1_000e6, address(protector), address(protector))),
            abi.encodeCall(IMorphoVault.redeem, (1_000e18, address(protector), address(protector)))
        ];

        for (uint256 i; i < calls.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeByCalldata(protector, MORPHO_EARN_INDEX, calls[i]);
            assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
            assertEq(callee, USDC_VAULT);
            assertEq(receiver, USDC_VAULT);
        }
    }

    function test_GetActionTypeByCalldata_DepositForOtherReceiverNotAllowed() external {
        _activate(MORPHO_EARN_INDEX, abi.encode(USDC_VAULT));

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector, MORPHO_EARN_INDEX, abi.encodeCall(IMorphoVault.deposit, (1_000e6, OUTSIDER))
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_WithdrawAndRedeemToOtherReceiverOrOfOtherOwnerNotAllowed() external {
        _activate(MORPHO_EARN_INDEX, abi.encode(USDC_VAULT));
        bytes[4] memory calls = [
            abi.encodeCall(IMorphoVault.withdraw, (1_000e6, OUTSIDER, address(protector))),
            abi.encodeCall(IMorphoVault.withdraw, (1_000e6, address(protector), OUTSIDER)),
            abi.encodeCall(IMorphoVault.redeem, (1_000e18, OUTSIDER, address(protector))),
            abi.encodeCall(IMorphoVault.redeem, (1_000e18, address(protector), OUTSIDER))
        ];

        for (uint256 i; i < calls.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeByCalldata(protector, MORPHO_EARN_INDEX, calls[i]);
            _assertNotAllowed(actionType, callee, receiver);
        }
    }

    function test_GetActionTypeByCalldata_CalldataOfWrongLengthNotAllowed() external {
        _activate(MORPHO_EARN_INDEX, abi.encode(USDC_VAULT));
        bytes[3] memory calls = [
            bytes.concat(abi.encodeCall(IMorphoVault.deposit, (1_000e6, address(protector))), bytes1(0)),
            bytes.concat(
                abi.encodeCall(IMorphoVault.withdraw, (1_000e6, address(protector), address(protector))), bytes1(0)
            ),
            abi.encodeWithSelector(IMorphoVault.redeem.selector, 1_000e18, address(protector))
        ];

        for (uint256 i; i < calls.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeByCalldata(protector, MORPHO_EARN_INDEX, calls[i]);
            _assertNotAllowed(actionType, callee, receiver);
        }
    }

    function test_GetActionTypeByCalldata_OtherVaultCallNotAllowed() external {
        _activate(MORPHO_EARN_INDEX, abi.encode(USDC_VAULT));

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector, MORPHO_EARN_INDEX, abi.encodeWithSelector(MINT, 1_000e18, address(protector))
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_VaultWithUnaccountedAssetNotAllowed() external {
        _setAuxActive(USDT_AUX_INDEX, true);
        MockVaultV2(SECOND_VAULT).setAsset(USDT);
        _activate(MORPHO_EARN_INDEX, abi.encode(SECOND_VAULT));
        bytes memory depositCall = abi.encodeCall(IMorphoVault.deposit, (1_000e6, address(protector)));
        (ActionType activeAuxType,,) = reader.getActionTypeByCalldata(protector, MORPHO_EARN_INDEX, depositCall);

        _setAuxActive(USDT_AUX_INDEX, false);

        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeByCalldata(protector, MORPHO_EARN_INDEX, depositCall);
        assertEq(uint8(activeAuxType), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_VaultWithoutAssetNotAllowed() external {
        _activate(MORPHO_EARN_INDEX, abi.encode(USDC_VAULT));
        vault.setAsset(address(0));

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector, MORPHO_EARN_INDEX, abi.encodeCall(IMorphoVault.deposit, (1_000e6, address(protector)))
        );

        _assertNotAllowed(actionType, callee, receiver);
    }

    function test_GetActionTypeByCalldata_EmptyOrZeroVaultSlotNotAllowed() external {
        bytes memory depositCall = abi.encodeCall(IMorphoVault.deposit, (1_000e6, address(protector)));
        _activate(MORPHO_EARN_INDEX, hex"00");
        _mockReaderData(MORPHO_EARN_INDEX + 1, abi.encode(address(0)));

        (ActionType emptyType, address emptyCallee, address emptyReceiver) =
            reader.getActionTypeByCalldata(protector, MORPHO_EARN_INDEX, depositCall);
        (ActionType zeroType, address zeroCallee, address zeroReceiver) =
            reader.getActionTypeByCalldata(protector, MORPHO_EARN_INDEX + 1, depositCall);

        _assertNotAllowed(emptyType, emptyCallee, emptyReceiver);
        _assertNotAllowed(zeroType, zeroCallee, zeroReceiver);
    }

    function test_CheckReaderData_AllowListedFactoryVaultWithAbdicatedRegistryAccepted() external view {
        assertTrue(reader.checkReaderData(protector, MORPHO_EARN_INDEX, abi.encode(USDC_VAULT)));
        assertTrue(reader.checkReaderData(protector, MORPHO_EARN_LAST_INDEX, abi.encode(USDC_VAULT)));
    }

    function test_CheckReaderData_VaultWithoutAdaptersAccepted() external {
        vault.setAdapters(new address[](0));

        assertTrue(reader.checkReaderData(protector, MORPHO_EARN_INDEX, abi.encode(USDC_VAULT)));
    }

    function test_CheckReaderData_VaultWithUnaccountedAssetAccepted() external {
        MockVaultV2(SECOND_VAULT).setAsset(USDT);

        assertTrue(reader.checkReaderData(protector, MORPHO_EARN_INDEX, abi.encode(SECOND_VAULT)));
    }

    function test_CheckReaderData_PayloadOfWrongLengthOrZeroVaultRejected() external view {
        assertFalse(reader.checkReaderData(protector, MORPHO_EARN_INDEX, abi.encodePacked(USDC_VAULT)));
        assertFalse(reader.checkReaderData(protector, MORPHO_EARN_INDEX, abi.encode(USDC_VAULT, 0)));
        assertFalse(reader.checkReaderData(protector, MORPHO_EARN_INDEX, abi.encode(address(0))));
    }

    function test_CheckReaderData_VaultOutsideChainAllowListRejected() external {
        MockVaultV2 notListed = new MockVaultV2();
        factory.setVaultV2(address(notListed), true);

        assertFalse(reader.checkReaderData(protector, MORPHO_EARN_INDEX, abi.encode(address(notListed))));

        vm.chainId(10);
        assertFalse(reader.checkReaderData(protector, MORPHO_EARN_INDEX, abi.encode(USDC_VAULT)));
    }

    function test_CheckReaderData_VaultNotCreatedByFactoryRejected() external {
        factory.setVaultV2(USDC_VAULT, false);

        assertFalse(reader.checkReaderData(protector, MORPHO_EARN_INDEX, abi.encode(USDC_VAULT)));
    }

    function test_CheckReaderData_VaultWithoutRegistryOrWithSwitchableRegistryRejected() external {
        MockVaultV2(SECOND_VAULT).setAdapterRegistry(address(0));
        vault.setAbdicated(SET_ADAPTER_REGISTRY, false);

        assertFalse(reader.checkReaderData(protector, MORPHO_EARN_INDEX, abi.encode(SECOND_VAULT)));
        assertFalse(reader.checkReaderData(protector, MORPHO_EARN_INDEX, abi.encode(USDC_VAULT)));
    }

    function test_CheckReaderData_VaultWithAdapterOutsideRegistryRejected() external {
        address[] memory adapters = new address[](2);
        adapters[0] = ADAPTER;
        adapters[1] = makeAddr("unlisted adapter");
        vault.setAdapters(adapters);

        assertFalse(reader.checkReaderData(protector, MORPHO_EARN_INDEX, abi.encode(USDC_VAULT)));
    }

    function test_CheckReaderData_VaultWithoutAssetRejected() external {
        vault.setAsset(address(0));

        assertFalse(reader.checkReaderData(protector, MORPHO_EARN_INDEX, abi.encode(USDC_VAULT)));
    }

    function test_CheckReaderData_VaultStoredInAnotherSlotOfRangeRejected() external {
        _activate(MORPHO_EARN_INDEX, abi.encode(USDC_VAULT));

        assertFalse(reader.checkReaderData(protector, MORPHO_EARN_LAST_INDEX, abi.encode(USDC_VAULT)));
        assertTrue(reader.checkReaderData(protector, MORPHO_EARN_INDEX, abi.encode(USDC_VAULT)));
        assertTrue(reader.checkReaderData(protector, MORPHO_EARN_LAST_INDEX, abi.encode(SECOND_VAULT)));
    }

    function test_GetAllowedVaults_EverySupportedChainHasUniqueNonZeroVaults() external pure {
        uint256[4] memory chains = [uint256(1), 8453, 42161, 4663];

        for (uint256 c; c < chains.length; c++) {
            address[] memory vaults = MorphoEarnLibrary.getAllowedVaults(chains[c]);
            assertGt(vaults.length, 0);
            for (uint256 i; i < vaults.length; i++) {
                assertTrue(vaults[i] != address(0));
                for (uint256 j; j < i; j++) {
                    assertTrue(vaults[i] != vaults[j]);
                }
            }
        }
        assertEq(MorphoEarnLibrary.getAllowedVaults(10).length, 0);
    }

    function test_GetTokenBalances_SharesReportedInVaultAssetAtVaultRate() external {
        _activate(MORPHO_EARN_INDEX, abi.encode(USDC_VAULT));
        vault.setAssetsPerShare(1.25e6);
        vault.setBalance(address(protector), 100e18);

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, _readerFlags());

        assertEq(tokens.length, 1);
        assertEq(address(tokens[0]), USDC);
        assertEq(amounts[0], 125e6);
        assertFalse(isDebt[0]);
        assertEq(protector.getMainTokenTotalBalance(), 125e6);
    }

    function test_GetTokenBalances_NoSharesOrEmptySlotReportsNothing() external {
        _activate(MORPHO_EARN_INDEX, abi.encode(USDC_VAULT));
        _activate(MORPHO_EARN_INDEX + 1, hex"00");
        vault.setAssetsPerShare(1.25e6);

        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, _readerFlags());

        assertEq(tokens.length, 0);
    }

    function test_GetTokenBalances_SharesOfUnaccountedAssetSkippedWithoutStoppingNav() external {
        _setAuxActive(USDT_AUX_INDEX, true);
        MockVaultV2(SECOND_VAULT).setAsset(USDT);
        MockVaultV2(SECOND_VAULT).setAssetsPerShare(1e6);
        _activate(MORPHO_EARN_INDEX, abi.encode(SECOND_VAULT));
        _setAuxActive(USDT_AUX_INDEX, false);
        usdc.mint(address(protector), 50e6);

        // Vault V2 deposit mints shares to any onBehalf, so an outsider can put them on the Protector
        MockVaultV2(SECOND_VAULT).setBalance(address(protector), 10e18);

        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, _readerFlags());
        assertEq(tokens.length, 0);
        assertEq(protector.getMainTokenTotalBalance(), 50e6);
    }

    function test_GetTokenBalances_CorruptedSlotRevertsInsteadOfReportingNothing() external {
        _activate(MORPHO_EARN_INDEX, abi.encode(USDC_VAULT));
        bytes32 flags = _readerFlags();

        _mockReaderData(MORPHO_EARN_INDEX, abi.encodePacked(USDC_VAULT));
        vm.expectRevert(bytes("MRPH: data"));
        reader.getTokenBalances(protector, flags);

        _mockReaderData(MORPHO_EARN_INDEX, abi.encode(address(0)));
        vm.expectRevert(bytes("MRPH: vault"));
        reader.getTokenBalances(protector, flags);
    }

    function test_GetTokenBalances_FailingVaultStopsNav() external {
        _activate(MORPHO_EARN_INDEX, abi.encode(USDC_VAULT));
        vault.setBalance(address(protector), 100e18);
        vm.mockCallRevert(USDC_VAULT, abi.encodeCall(IMorphoVault.convertToAssets, (100e18)), "adapter down");

        vm.expectRevert(bytes("adapter down"));
        protector.getMainTokenTotalBalance();
    }

    function _etchVault(address at, address asset) internal returns (MockVaultV2 etched) {
        vm.etch(at, address(new MockVaultV2()).code);
        etched = MockVaultV2(at);
        etched.setAsset(asset);
        etched.setAdapterRegistry(address(registry));
        address[] memory adapters = new address[](1);
        adapters[0] = ADAPTER;
        etched.setAdapters(adapters);
        etched.setAbdicated(SET_ADAPTER_REGISTRY, true);
        factory.setVaultV2(at, true);
    }
}
