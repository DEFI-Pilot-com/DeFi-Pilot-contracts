// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {ProdReader1} from "../../src/protocolReaders/ProdReader1.sol";
import {IAaveDataProvider} from "../../src/interfaces/aave/IAaveDataProvider.sol";
import {ProtectorTestBase} from "../helpers/ProtectorTestBase.sol";

contract AaveTest is ProtectorTestBase {
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85;

    address internal constant AAVE_POOL = 0x794a61358D6845594F94dc1DB02A252b5b4814aD;
    address internal constant AAVE_DATA_PROVIDER = 0x243Aa95cAC2a25651eda86e80bEe66114413c43b;

    uint8 internal constant USDC_INDEX = 0;
    uint8 internal constant WETH_INDEX = 1;
    uint8 internal constant AAVE_POOL_INDEX = 2;

    uint256 internal constant TEST_ACTION_BALANCE_DELTA_LIMIT = 5e17;
    uint256 internal constant TEST_ACCUMULATED_DECREASE_LIMIT = 8e17;

    ProdReader1 internal reader;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_OP_URL"));

        reader = new ProdReader1(
            AAVE_DATA_PROVIDER,
            AAVE_POOL,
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
            address(0)
        );

        protector = new ProtectorV2(_buildConfigWithReader());
    }

    function test_PerformMultipleActions_AaveSupply() external {
        uint256 supplyAmount = 0.2 ether;
        deal(WETH, address(protector), supplyAmount);

        (address aWeth,,) = IAaveDataProvider(AAVE_DATA_PROVIDER).getReserveTokensAddresses(WETH);

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(AAVE_POOL_INDEX, hex"00");
        actions[1] = _aaveSupply(WETH, supplyAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 wethBalance = _getNetProtocolBalance(tokens, amounts, isDebt, WETH_INDEX);
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertApproxEqAbs(wethBalance, int256(supplyAmount), 2);
        assertEq(usdcBalance, 0);
        assertApproxEqAbs(IERC20Extended(aWeth).balanceOf(address(protector)), supplyAmount, 2);
        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(WETH).allowance(address(protector), AAVE_POOL), 0);
    }

    function test_PerformMultipleActions_AaveBorrow() external {
        uint256 collateralAmount = 0.2 ether;
        uint256 borrowAmount = 100 * 1e6;
        deal(WETH, address(protector), collateralAmount);

        (, , address variableDebtUsdc) = IAaveDataProvider(AAVE_DATA_PROVIDER).getReserveTokensAddresses(USDC);

        ProtocolAction[] memory supplyActions = new ProtocolAction[](2);
        supplyActions[0] = _activateContract(AAVE_POOL_INDEX, hex"00");
        supplyActions[1] = _aaveSupply(WETH, collateralAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(supplyActions, new bytes(0));

        ProtocolAction[] memory borrowActions = new ProtocolAction[](1);
        borrowActions[0] = _aaveBorrow(USDC, borrowAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(borrowActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertApproxEqAbs(usdcBalance, -int256(borrowAmount), 2);
        assertApproxEqAbs(IERC20Extended(variableDebtUsdc).balanceOf(address(protector)), borrowAmount, 2);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), borrowAmount);
    }

    function test_PerformMultipleActions_AaveRepay() external {
        uint256 collateralAmount = 0.2 ether;
        uint256 borrowAmount = 100 * 1e6;
        uint256 repayAmount = borrowAmount / 2;
        deal(WETH, address(protector), collateralAmount);

        (, , address variableDebtUsdc) = IAaveDataProvider(AAVE_DATA_PROVIDER).getReserveTokensAddresses(USDC);

        ProtocolAction[] memory borrowActions = new ProtocolAction[](3);
        borrowActions[0] = _activateContract(AAVE_POOL_INDEX, hex"00");
        borrowActions[1] = _aaveSupply(WETH, collateralAmount);
        borrowActions[2] = _aaveBorrow(USDC, borrowAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(borrowActions, new bytes(0));

        ProtocolAction[] memory repayActions = new ProtocolAction[](1);
        repayActions[0] = _aaveRepay(USDC, repayAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(repayActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertApproxEqAbs(usdcBalance, -int256(borrowAmount - repayAmount), 2);
        assertApproxEqAbs(IERC20Extended(variableDebtUsdc).balanceOf(address(protector)), borrowAmount - repayAmount, 2);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), borrowAmount - repayAmount);
        assertEq(IERC20Extended(USDC).allowance(address(protector), AAVE_POOL), 0);
    }

    function test_PerformMultipleActions_AaveWithdraw() external {
        uint256 supplyAmount = 0.2 ether;
        uint256 withdrawAmount = supplyAmount / 2;
        deal(WETH, address(protector), supplyAmount);

        (address aWeth,,) = IAaveDataProvider(AAVE_DATA_PROVIDER).getReserveTokensAddresses(WETH);

        ProtocolAction[] memory supplyActions = new ProtocolAction[](2);
        supplyActions[0] = _activateContract(AAVE_POOL_INDEX, hex"00");
        supplyActions[1] = _aaveSupply(WETH, supplyAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(supplyActions, new bytes(0));

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _aaveWithdraw(WETH, withdrawAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 wethBalance = _getNetProtocolBalance(tokens, amounts, isDebt, WETH_INDEX);

        assertApproxEqAbs(wethBalance, int256(supplyAmount - withdrawAmount), 2);
        assertApproxEqAbs(IERC20Extended(aWeth).balanceOf(address(protector)), supplyAmount - withdrawAmount, 2);
        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), withdrawAmount);
    }

    function test_PerformMultipleActions_AaveWithdrawMax() external {
        uint256 supplyAmount = 0.2 ether;
        deal(WETH, address(protector), supplyAmount);

        (address aWeth,,) = IAaveDataProvider(AAVE_DATA_PROVIDER).getReserveTokensAddresses(WETH);

        ProtocolAction[] memory supplyActions = new ProtocolAction[](2);
        supplyActions[0] = _activateContract(AAVE_POOL_INDEX, hex"00");
        supplyActions[1] = _aaveSupply(WETH, supplyAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(supplyActions, new bytes(0));

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _aaveWithdraw(WETH, type(uint256).max);

        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 wethBalance = _getNetProtocolBalance(tokens, amounts, isDebt, WETH_INDEX);

        assertEq(wethBalance, 0);
        assertEq(IERC20Extended(aWeth).balanceOf(address(protector)), 0);
        assertApproxEqAbs(IERC20Extended(WETH).balanceOf(address(protector)), supplyAmount, 2);
    }

    function test_PerformMultipleActions_AaveRepayMax() external {
        uint256 collateralAmount = 0.2 ether;
        uint256 borrowAmount = 100 * 1e6;
        uint256 usdcBuffer = 1e6;
        deal(WETH, address(protector), collateralAmount);
        deal(USDC, address(protector), usdcBuffer);

        (, , address variableDebtUsdc) = IAaveDataProvider(AAVE_DATA_PROVIDER).getReserveTokensAddresses(USDC);

        ProtocolAction[] memory borrowActions = new ProtocolAction[](3);
        borrowActions[0] = _activateContract(AAVE_POOL_INDEX, hex"00");
        borrowActions[1] = _aaveSupply(WETH, collateralAmount);
        borrowActions[2] = _aaveBorrow(USDC, borrowAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(borrowActions, new bytes(0));

        ProtocolAction[] memory repayActions = new ProtocolAction[](1);
        repayActions[0] = _aaveRepay(USDC, type(uint256).max);

        vm.prank(PILOT);
        protector.performMultipleActions(repayActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertEq(usdcBalance, 0);
        assertEq(IERC20Extended(variableDebtUsdc).balanceOf(address(protector)), 0);
        assertApproxEqAbs(IERC20Extended(USDC).balanceOf(address(protector)), usdcBuffer, 2);
        assertEq(IERC20Extended(USDC).allowance(address(protector), AAVE_POOL), 0);
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getOptimismMainnetConfig();
        config.action_lock_seconds = 1;
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.action_balance_delta_limit = TEST_ACTION_BALANCE_DELTA_LIMIT;
        config.accumulated_decrease_limit = TEST_ACCUMULATED_DECREASE_LIMIT;
    }

    // --- Aave actions ---

    function _aaveSupply(address token, uint256 amount) internal view returns (ProtocolAction memory) {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(token);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: AAVE_POOL_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "supply(address,uint256,address,uint16)", token, amount, address(protector), uint16(0)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _aaveBorrow(address token, uint256 amount) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: AAVE_POOL_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "borrow(address,uint256,uint256,uint16,address)",
                token,
                amount,
                uint256(2),
                uint16(0),
                address(protector)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _aaveRepay(address token, uint256 amount) internal view returns (ProtocolAction memory) {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(token);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: AAVE_POOL_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "repay(address,uint256,uint256,address)", token, amount, uint256(2), address(protector)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _aaveWithdraw(address token, uint256 amount) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: AAVE_POOL_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature("withdraw(address,uint256,address)", token, amount, address(protector)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
