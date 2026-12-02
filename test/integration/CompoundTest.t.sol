// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IComet} from "../../src/interfaces/compound/IComet.sol";
import {ICometRewards} from "../../src/interfaces/compound/ICometRewards.sol";
import {ProdReader1} from "../../src/protocolReaders/ProdReader1.sol";
import {ProtectorTestBase} from "../helpers/ProtectorTestBase.sol";

contract CompoundTest is ProtectorTestBase {
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal PERMIT2 = ProtocolAddressesConfig.getArbitrumMainnetConfig().permit2;
    address internal UNISWAP_V4_POSITION_MANAGER = ProtocolAddressesConfig.getArbitrumMainnetConfig().uniswapV4PositionManager;
    address internal UNISWAP_V4_POOL_MANAGER = ProtocolAddressesConfig.getArbitrumMainnetConfig().uniswapV4PoolManager;
    address internal constant COMPOUND_COMET = 0x9c4ec768c28520B50860ea7a15bd7213a9fF58bf;
    address internal COMPOUND_CONFIGURATOR = ProtocolAddressesConfig.getArbitrumMainnetConfig().compoundConfigurator;
    address internal COMPOUND_REWARDS = ProtocolAddressesConfig.getArbitrumMainnetConfig().compoundRewards;

    uint8 internal constant WETH_INDEX = 0;
    uint8 internal constant USDC_INDEX = 1;
    uint8 internal constant COMPOUND_COMET_INDEX = 21;
    uint8 internal constant COMPOUND_REWARDS_INDEX = 4;

    ProdReader1 internal reader;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"));

        reader = new ProdReader1(
            address(0),
            address(0),
            address(0),
            PERMIT2,
            address(0),
            COMPOUND_CONFIGURATOR,
            COMPOUND_REWARDS,
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            UNISWAP_V4_POSITION_MANAGER,
            UNISWAP_V4_POOL_MANAGER,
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

    function test_PerformMultipleActions_CompoundSupply() external {
        uint256 supplyAmount = 0.2 ether;
        deal(WETH, address(protector), supplyAmount);

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(COMPOUND_COMET_INDEX, abi.encode(COMPOUND_COMET));
        actions[1] = _cometSupply(COMPOUND_COMET_INDEX, WETH, supplyAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 wethBalance = _getNetProtocolBalance(tokens, amounts, isDebt, WETH_INDEX);
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertEq(wethBalance, int256(supplyAmount));
        assertEq(usdcBalance, 0);
        assertEq(IERC20Extended(WETH).allowance(address(protector), COMPOUND_COMET), 0);
    }

    function test_PerformMultipleActions_CompoundBorrow() external {
        uint256 collateralAmount = 0.2 ether;
        uint256 borrowAmount = 50 * 1e6;
        deal(WETH, address(protector), collateralAmount);

        ProtocolAction[] memory supplyActions = new ProtocolAction[](2);
        supplyActions[0] = _activateContract(COMPOUND_COMET_INDEX, abi.encode(COMPOUND_COMET));
        supplyActions[1] = _cometSupply(COMPOUND_COMET_INDEX, WETH, collateralAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(supplyActions, new bytes(0));

        ProtocolAction[] memory borrowActions = new ProtocolAction[](1);
        borrowActions[0] = _cometWithdraw(COMPOUND_COMET_INDEX, USDC, borrowAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(borrowActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertApproxEqAbs(usdcBalance, -int256(borrowAmount), 2);
        assertApproxEqAbs(IComet(COMPOUND_COMET).borrowBalanceOf(address(protector)), borrowAmount, 2);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), borrowAmount);
    }

    function test_PerformMultipleActions_CompoundRepay() external {
        uint256 collateralAmount = 0.2 ether;
        uint256 borrowAmount = 50 * 1e6;
        uint256 repayAmount = borrowAmount / 2;
        deal(WETH, address(protector), collateralAmount);

        ProtocolAction[] memory borrowActions = new ProtocolAction[](3);
        borrowActions[0] = _activateContract(COMPOUND_COMET_INDEX, abi.encode(COMPOUND_COMET));
        borrowActions[1] = _cometSupply(COMPOUND_COMET_INDEX, WETH, collateralAmount);
        borrowActions[2] = _cometWithdraw(COMPOUND_COMET_INDEX, USDC, borrowAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(borrowActions, new bytes(0));

        ProtocolAction[] memory repayActions = new ProtocolAction[](1);
        repayActions[0] = _cometSupply(COMPOUND_COMET_INDEX, USDC, repayAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(repayActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertApproxEqAbs(usdcBalance, -int256(borrowAmount - repayAmount), 2);
        assertApproxEqAbs(IComet(COMPOUND_COMET).borrowBalanceOf(address(protector)), borrowAmount - repayAmount, 2);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), borrowAmount - repayAmount);
        assertEq(IERC20Extended(USDC).allowance(address(protector), COMPOUND_COMET), 0);
    }

    function test_PerformMultipleActions_CompoundWithdraw() external {
        uint256 supplyAmount = 0.1 ether;
        uint256 withdrawAmount = supplyAmount / 2;
        deal(WETH, address(protector), supplyAmount);

        ProtocolAction[] memory supplyActions = new ProtocolAction[](2);
        supplyActions[0] = _activateContract(COMPOUND_COMET_INDEX, abi.encode(COMPOUND_COMET));
        supplyActions[1] = _cometSupply(COMPOUND_COMET_INDEX, WETH, supplyAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(supplyActions, new bytes(0));

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _cometWithdraw(COMPOUND_COMET_INDEX, WETH, withdrawAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 wethBalance = _getNetProtocolBalance(tokens, amounts, isDebt, WETH_INDEX);

        assertEq(wethBalance, int256(supplyAmount - withdrawAmount));
        assertEq(IComet(COMPOUND_COMET).collateralBalanceOf(address(protector), WETH), supplyAmount - withdrawAmount);
        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), withdrawAmount);
    }

    function test_PerformMultipleActions_CompoundWithdrawMax() external {
        uint256 supplyAmount = 0.1 ether;
        deal(WETH, address(protector), supplyAmount);

        ProtocolAction[] memory supplyActions = new ProtocolAction[](2);
        supplyActions[0] = _activateContract(COMPOUND_COMET_INDEX, abi.encode(COMPOUND_COMET));
        supplyActions[1] = _cometSupply(COMPOUND_COMET_INDEX, WETH, supplyAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(supplyActions, new bytes(0));

        uint256 collateral = IComet(COMPOUND_COMET).collateralBalanceOf(address(protector), WETH);

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _cometWithdraw(COMPOUND_COMET_INDEX, WETH, collateral);

        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 wethBalance = _getNetProtocolBalance(tokens, amounts, isDebt, WETH_INDEX);

        assertEq(wethBalance, 0);
        assertEq(IComet(COMPOUND_COMET).collateralBalanceOf(address(protector), WETH), 0);
        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), supplyAmount);
    }

    function test_PerformMultipleActions_CompoundRepayMax() external {
        uint256 collateralAmount = 0.2 ether;
        uint256 borrowAmount = 50 * 1e6;
        uint256 usdcBuffer = 1e6;
        deal(WETH, address(protector), collateralAmount);
        deal(USDC, address(protector), usdcBuffer);

        ProtocolAction[] memory borrowActions = new ProtocolAction[](3);
        borrowActions[0] = _activateContract(COMPOUND_COMET_INDEX, abi.encode(COMPOUND_COMET));
        borrowActions[1] = _cometSupply(COMPOUND_COMET_INDEX, WETH, collateralAmount);
        borrowActions[2] = _cometWithdraw(COMPOUND_COMET_INDEX, USDC, borrowAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(borrowActions, new bytes(0));

        ProtocolAction[] memory repayActions = new ProtocolAction[](1);
        repayActions[0] = _cometSupply(COMPOUND_COMET_INDEX, USDC, type(uint256).max);

        vm.prank(PILOT);
        protector.performMultipleActions(repayActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertEq(usdcBalance, 0);
        assertEq(IComet(COMPOUND_COMET).borrowBalanceOf(address(protector)), 0);
        assertApproxEqAbs(IERC20Extended(USDC).balanceOf(address(protector)), usdcBuffer, 2);
        assertEq(IERC20Extended(USDC).allowance(address(protector), COMPOUND_COMET), 0);
    }

    function test_PerformMultipleActions_CompoundRewardsClaim() external {
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(COMPOUND_REWARDS_INDEX, hex"00");
        actions[1] = _cometRewardsClaim(COMPOUND_COMET);

        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        assertEq(tokens.length, 0);
        assertEq(amounts.length, 0);
        assertEq(isDebt.length, 0);
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.action_lock_seconds = 1;
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
    }

    // --- Compound actions ---

    function _cometSupply(uint8 cometIndex, address token, uint256 amount)
        internal
        pure
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(token);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: cometIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IComet.supply.selector, token, amount),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _cometWithdraw(uint8 cometIndex, address token, uint256 amount)
        internal
        pure
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: cometIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IComet.withdraw.selector, token, amount),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _cometRewardsClaim(address comet) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: COMPOUND_REWARDS_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(ICometRewards.claim.selector, comet, address(protector), true),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
