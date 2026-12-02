// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IEVC} from "../../src/interfaces/euler/IEVC.sol";
import {IEVault} from "../../src/interfaces/euler/IEVault.sol";
import {ProdReader2} from "../../src/protocolReaders/ProdReader2.sol";
import {ProtectorTestBase} from "../helpers/ProtectorTestBase.sol";

contract EulerLendTest is ProtectorTestBase {
    address internal constant WSTETH = 0x5979D7b546E38E414F7E9822514be443A4800529;
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant USDT = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;

    address internal constant WSTETH_USD_FEED = 0xb523AE262D20A936BC152e6023996e46FDC2A95D;
    address internal constant WETH_USD_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant USDC_USD_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant USDT_USD_FEED = 0x3f3f5dF88dC9F13eac63DF89EC16ef6e7E25DdE7;

    address internal constant EVAULT_USDT = 0xEE074ceB44adA094391B9C71A7Fb8ba6962D492c;
    address internal constant EVAULT_USDC = 0x44C10DA836d2aBe881b77bbB0b3DCE5f85C0C1Cc;

    address internal EULER_EVC = ProtocolAddressesConfig.getArbitrumMainnetConfig().eulerEVC;
    address internal EULER_EVAULT_FACTORY = ProtocolAddressesConfig.getArbitrumMainnetConfig().eulerEVaultFactory;
    address internal EULER_EARN_FACTORY = ProtocolAddressesConfig.getArbitrumMainnetConfig().eulerEarnFactory;

    uint8 internal constant USDC_INDEX = 2;
    uint8 internal constant USDT_INDEX = 3;
    uint8 internal constant EULER_USDT_VAULT_INDEX = 209;
    uint8 internal constant EULER_USDC_VAULT_INDEX = 210;

    ProdReader2 internal reader;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"));

        reader = new ProdReader2(
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            EULER_EVC,
            EULER_EVAULT_FACTORY,
            EULER_EARN_FACTORY,
            address(0),
            address(0),
            address(0),
            address(0)
        );

        protector = new ProtectorV2(_buildConfigWithReader());
    }

    function test_PerformMultipleActions_EulerSupply() external {
        uint256 supplyAmount = 100 * 1e6;
        deal(USDT, address(protector), supplyAmount);

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(EULER_USDT_VAULT_INDEX, abi.encode(EVAULT_USDT));
        actions[1] = _eulerDeposit(EULER_USDT_VAULT_INDEX, EVAULT_USDT, supplyAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 usdtBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDT_INDEX);

        assertApproxEqAbs(uint256(usdtBalance), supplyAmount, 5);
        assertEq(IERC20Extended(USDT).balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(USDT).allowance(address(protector), EVAULT_USDT), 0);
        assertGt(IERC20Extended(EVAULT_USDT).balanceOf(address(protector)), 0);
    }

    function test_PerformMultipleActions_EulerWithdraw() external {
        uint256 depositAmount = 100 * 1e6;
        uint256 withdrawAmount = 50 * 1e6;
        deal(USDT, address(protector), depositAmount);

        ProtocolAction[] memory depositActions = new ProtocolAction[](2);
        depositActions[0] = _activateContract(EULER_USDT_VAULT_INDEX, abi.encode(EVAULT_USDT));
        depositActions[1] = _eulerDeposit(EULER_USDT_VAULT_INDEX, EVAULT_USDT, depositAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(depositActions, new bytes(0));

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _eulerWithdraw(EULER_USDT_VAULT_INDEX, EVAULT_USDT, withdrawAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 usdtBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDT_INDEX);

        assertEq(IERC20Extended(USDT).balanceOf(address(protector)), withdrawAmount);
        assertApproxEqAbs(uint256(usdtBalance), depositAmount - withdrawAmount, 5);
        assertGt(IERC20Extended(EVAULT_USDT).balanceOf(address(protector)), 0);
    }

    function test_PerformMultipleActions_EulerWithdrawMax() external {
        uint256 depositAmount = 100 * 1e6;
        deal(USDT, address(protector), depositAmount);

        ProtocolAction[] memory depositActions = new ProtocolAction[](2);
        depositActions[0] = _activateContract(EULER_USDT_VAULT_INDEX, abi.encode(EVAULT_USDT));
        depositActions[1] = _eulerDeposit(EULER_USDT_VAULT_INDEX, EVAULT_USDT, depositAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(depositActions, new bytes(0));

        uint256 shares = IERC20Extended(EVAULT_USDT).balanceOf(address(protector));

        ProtocolAction[] memory redeemActions = new ProtocolAction[](1);
        redeemActions[0] = _eulerRedeem(EULER_USDT_VAULT_INDEX, EVAULT_USDT, shares);

        vm.prank(PILOT);
        protector.performMultipleActions(redeemActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 usdtBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDT_INDEX);

        assertEq(IERC20Extended(EVAULT_USDT).balanceOf(address(protector)), 0);
        assertEq(usdtBalance, 0);
        assertApproxEqAbs(IERC20Extended(USDT).balanceOf(address(protector)), depositAmount, 5);
    }

    function test_PerformMultipleActions_EulerEnableCollateral() external {
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(EULER_USDT_VAULT_INDEX, abi.encode(EVAULT_USDT));
        actions[1] = _eulerEnableCollateral(EULER_USDT_VAULT_INDEX, EVAULT_USDT);

        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertTrue(IEVC(EULER_EVC).isCollateralEnabled(address(protector), EVAULT_USDT));
    }

    function test_PerformMultipleActions_EulerEnableController() external {
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(EULER_USDC_VAULT_INDEX, abi.encode(EVAULT_USDC));
        actions[1] = _eulerEnableController(EULER_USDC_VAULT_INDEX, EVAULT_USDC);

        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertTrue(IEVC(EULER_EVC).isControllerEnabled(address(protector), EVAULT_USDC));
    }

    function test_PerformMultipleActions_EulerDisableController() external {
        ProtocolAction[] memory enableActions = new ProtocolAction[](2);
        enableActions[0] = _activateContract(EULER_USDC_VAULT_INDEX, abi.encode(EVAULT_USDC));
        enableActions[1] = _eulerEnableController(EULER_USDC_VAULT_INDEX, EVAULT_USDC);

        vm.prank(PILOT);
        protector.performMultipleActions(enableActions, new bytes(0));

        ProtocolAction[] memory disableActions = new ProtocolAction[](1);
        disableActions[0] = _eulerDisableController(EULER_USDC_VAULT_INDEX, EVAULT_USDC);

        vm.prank(PILOT);
        protector.performMultipleActions(disableActions, new bytes(0));

        assertFalse(IEVC(EULER_EVC).isControllerEnabled(address(protector), EVAULT_USDC));
    }

    function test_PerformMultipleActions_EulerBorrow() external {
        uint256 supplyAmount = 100 * 1e6;
        uint256 borrowAmount = 50 * 1e6;
        deal(USDT, address(protector), supplyAmount);

        ProtocolAction[] memory supplyActions = new ProtocolAction[](5);
        supplyActions[0] = _activateContract(EULER_USDT_VAULT_INDEX, abi.encode(EVAULT_USDT));
        supplyActions[1] = _activateContract(EULER_USDC_VAULT_INDEX, abi.encode(EVAULT_USDC));
        supplyActions[2] = _eulerEnableCollateral(EULER_USDT_VAULT_INDEX, EVAULT_USDT);
        supplyActions[3] = _eulerDeposit(EULER_USDT_VAULT_INDEX, EVAULT_USDT, supplyAmount);
        supplyActions[4] = _eulerEnableController(EULER_USDC_VAULT_INDEX, EVAULT_USDC);

        vm.prank(PILOT);
        protector.performMultipleActions(supplyActions, new bytes(0));

        ProtocolAction[] memory borrowActions = new ProtocolAction[](1);
        borrowActions[0] = _eulerBorrow(EULER_USDC_VAULT_INDEX, EVAULT_USDC, borrowAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(borrowActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 usdtBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDT_INDEX);
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertApproxEqAbs(uint256(usdtBalance), supplyAmount, 5);
        assertLt(usdcBalance, 0);
        assertApproxEqAbs(uint256(-usdcBalance), borrowAmount, 5);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), borrowAmount);
    }

    function test_PerformMultipleActions_EulerRepay() external {
        uint256 supplyAmount = 100 * 1e6;
        uint256 borrowAmount = 50 * 1e6;
        uint256 repayAmount = borrowAmount / 2;
        deal(USDT, address(protector), supplyAmount);

        ProtocolAction[] memory borrowActions = new ProtocolAction[](6);
        borrowActions[0] = _activateContract(EULER_USDT_VAULT_INDEX, abi.encode(EVAULT_USDT));
        borrowActions[1] = _activateContract(EULER_USDC_VAULT_INDEX, abi.encode(EVAULT_USDC));
        borrowActions[2] = _eulerEnableCollateral(EULER_USDT_VAULT_INDEX, EVAULT_USDT);
        borrowActions[3] = _eulerDeposit(EULER_USDT_VAULT_INDEX, EVAULT_USDT, supplyAmount);
        borrowActions[4] = _eulerEnableController(EULER_USDC_VAULT_INDEX, EVAULT_USDC);
        borrowActions[5] = _eulerBorrow(EULER_USDC_VAULT_INDEX, EVAULT_USDC, borrowAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(borrowActions, new bytes(0));

        ProtocolAction[] memory repayActions = new ProtocolAction[](1);
        repayActions[0] = _eulerRepay(EULER_USDC_VAULT_INDEX, EVAULT_USDC, repayAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(repayActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 usdtBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDT_INDEX);
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertApproxEqAbs(uint256(usdtBalance), supplyAmount, 5);
        assertLt(usdcBalance, 0);
        assertApproxEqAbs(uint256(-usdcBalance), borrowAmount - repayAmount, 5);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), borrowAmount - repayAmount);
        assertEq(IERC20Extended(USDC).allowance(address(protector), EVAULT_USDC), 0);
    }

    function test_PerformMultipleActions_EulerRepayMax() external {
        uint256 supplyAmount = 100 * 1e6;
        uint256 borrowAmount = 50 * 1e6;
        deal(USDT, address(protector), supplyAmount);
        deal(USDC, address(protector), borrowAmount);

        ProtocolAction[] memory borrowActions = new ProtocolAction[](6);
        borrowActions[0] = _activateContract(EULER_USDT_VAULT_INDEX, abi.encode(EVAULT_USDT));
        borrowActions[1] = _activateContract(EULER_USDC_VAULT_INDEX, abi.encode(EVAULT_USDC));
        borrowActions[2] = _eulerEnableCollateral(EULER_USDT_VAULT_INDEX, EVAULT_USDT);
        borrowActions[3] = _eulerDeposit(EULER_USDT_VAULT_INDEX, EVAULT_USDT, supplyAmount);
        borrowActions[4] = _eulerEnableController(EULER_USDC_VAULT_INDEX, EVAULT_USDC);
        borrowActions[5] = _eulerBorrow(EULER_USDC_VAULT_INDEX, EVAULT_USDC, borrowAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(borrowActions, new bytes(0));

        ProtocolAction[] memory repayActions = new ProtocolAction[](2);
        repayActions[0] = _eulerRepay(EULER_USDC_VAULT_INDEX, EVAULT_USDC, type(uint256).max);
        repayActions[1] = _eulerDisableController(EULER_USDC_VAULT_INDEX, EVAULT_USDC);

        vm.prank(PILOT);
        protector.performMultipleActions(repayActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 usdtBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDT_INDEX);
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertApproxEqAbs(uint256(usdtBalance), supplyAmount, 5);
        assertEq(usdcBalance, 0);
        assertApproxEqAbs(IERC20Extended(USDC).balanceOf(address(protector)), borrowAmount, 5);
        assertEq(IERC20Extended(USDC).allowance(address(protector), EVAULT_USDC), 0);
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.action_lock_seconds = 1;
        config.pilot = PILOT;
        config.platform = PLATFORM;

        config.tokens = new TokenConfig[](4);
        config.tokens[0] = TokenConfig({
            token: IERC20Extended(WSTETH),
            token_decimals: IERC20Extended(WSTETH).decimals(),
            price_feed: IChainlinkAggregator(WSTETH_USD_FEED),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(WSTETH_USD_FEED).decimals(),
            is_usd_denominated: true,
            is_synthetic: false
        });
        config.tokens[1] = TokenConfig({
            token: IERC20Extended(WETH),
            token_decimals: IERC20Extended(WETH).decimals(),
            price_feed: IChainlinkAggregator(WETH_USD_FEED),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(WETH_USD_FEED).decimals(),
            is_usd_denominated: true,
            is_synthetic: false
        });
        config.tokens[2] = TokenConfig({
            token: IERC20Extended(USDC),
            token_decimals: IERC20Extended(USDC).decimals(),
            price_feed: IChainlinkAggregator(USDC_USD_FEED),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(USDC_USD_FEED).decimals(),
            is_usd_denominated: true,
            is_synthetic: false
        });
        config.tokens[3] = TokenConfig({
            token: IERC20Extended(USDT),
            token_decimals: IERC20Extended(USDT).decimals(),
            price_feed: IChainlinkAggregator(USDT_USD_FEED),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(USDT_USD_FEED).decimals(),
            is_usd_denominated: true,
            is_synthetic: false
        });

        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
    }

    // --- Euler actions ---

    function _eulerEnableCollateral(uint8 slotIndex, address vault) internal view returns (ProtocolAction memory) {
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](1);
        items[0] = IEVC.BatchItem({
            targetContract: EULER_EVC,
            onBehalfOfAccount: address(0),
            value: 0,
            data: abi.encodeWithSelector(IEVC.enableCollateral.selector, address(protector), vault)
        });

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IEVC.batch.selector, items),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _eulerEnableController(uint8 slotIndex, address vault) internal view returns (ProtocolAction memory) {
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](1);
        items[0] = IEVC.BatchItem({
            targetContract: EULER_EVC,
            onBehalfOfAccount: address(0),
            value: 0,
            data: abi.encodeWithSelector(IEVC.enableController.selector, address(protector), vault)
        });

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IEVC.batch.selector, items),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _eulerDisableController(uint8 slotIndex, address vault) internal view returns (ProtocolAction memory) {
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](1);
        items[0] = IEVC.BatchItem({
            targetContract: vault,
            onBehalfOfAccount: address(protector),
            value: 0,
            data: abi.encodeWithSelector(IEVault.disableController.selector)
        });

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IEVC.batch.selector, items),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _eulerDeposit(uint8 slotIndex, address vault, uint256 assets) internal view returns (ProtocolAction memory) {
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](1);
        items[0] = IEVC.BatchItem({
            targetContract: vault,
            onBehalfOfAccount: address(protector),
            value: 0,
            data: abi.encodeWithSelector(IEVault.deposit.selector, assets, address(protector))
        });

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(IEVault(vault).asset());
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = assets;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IEVC.batch.selector, items),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _eulerWithdraw(uint8 slotIndex, address vault, uint256 assets) internal view returns (ProtocolAction memory) {
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](1);
        items[0] = IEVC.BatchItem({
            targetContract: vault,
            onBehalfOfAccount: address(protector),
            value: 0,
            data: abi.encodeWithSelector(IEVault.withdraw.selector, assets, address(protector), address(protector))
        });

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IEVC.batch.selector, items),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _eulerRedeem(uint8 slotIndex, address vault, uint256 shares) internal view returns (ProtocolAction memory) {
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](1);
        items[0] = IEVC.BatchItem({
            targetContract: vault,
            onBehalfOfAccount: address(protector),
            value: 0,
            data: abi.encodeWithSelector(IEVault.redeem.selector, shares, address(protector), address(protector))
        });

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IEVC.batch.selector, items),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _eulerBorrow(uint8 slotIndex, address vault, uint256 assets) internal view returns (ProtocolAction memory) {
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](1);
        items[0] = IEVC.BatchItem({
            targetContract: vault,
            onBehalfOfAccount: address(protector),
            value: 0,
            data: abi.encodeWithSelector(IEVault.borrow.selector, assets, address(protector))
        });

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IEVC.batch.selector, items),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _eulerRepay(uint8 slotIndex, address vault, uint256 assets) internal view returns (ProtocolAction memory) {
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](1);
        items[0] = IEVC.BatchItem({
            targetContract: vault,
            onBehalfOfAccount: address(protector),
            value: 0,
            data: abi.encodeWithSelector(IEVault.repay.selector, assets, address(protector))
        });

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(IEVault(vault).asset());
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = assets;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IEVC.batch.selector, items),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
