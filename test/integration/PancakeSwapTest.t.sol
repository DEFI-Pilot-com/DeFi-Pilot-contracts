// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {ProdReader1} from "../../src/protocolReaders/ProdReader1.sol";
import {ProtectorTestBase} from "../helpers/ProtectorTestBase.sol";

contract PancakeSwapTest is ProtectorTestBase {
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;

    address internal PERMIT2 = ProtocolAddressesConfig.getBaseMainnetConfig().permit2;
    address internal PANCAKE_UNIVERSAL_ROUTER = ProtocolAddressesConfig.getBaseMainnetConfig().pancakeUniversalRouter;
    address internal PANCAKE_PERMIT2 = ProtocolAddressesConfig.getBaseMainnetConfig().pancakePermit2;

    uint8 internal constant PANCAKE_SWAP_INDEX = 7;
    uint8 internal constant PANCAKE_PERMIT_INDEX = 8;

    uint24 internal constant PANCAKE_V3_FEE = 500;

    uint256 internal constant TEST_ACTION_BALANCE_DELTA_LIMIT = 1e17;
    uint256 internal constant TEST_ACCUMULATED_DECREASE_LIMIT = 1e17;

    ProdReader1 internal reader;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_BASE_URL"));

        reader = new ProdReader1(
            address(0),
            address(0),
            address(0),
            PERMIT2,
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
            PANCAKE_UNIVERSAL_ROUTER,
            PANCAKE_PERMIT2,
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

    function test_PerformMultipleActions_PancakeUniversalRouterV3Swap() external {
        uint256 amountIn = 0.01 ether;
        deal(WETH, address(protector), amountIn);

        ProtocolAction[] memory activateActions = new ProtocolAction[](2);
        activateActions[0] = _activateContract(PANCAKE_PERMIT_INDEX, hex"00");
        activateActions[1] = _activateContract(PANCAKE_SWAP_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _pancakePermit2Approve(WETH, PANCAKE_UNIVERSAL_ROUTER, amountIn);
        actions[1] = _pancakeV3Swap(WETH, PANCAKE_V3_FEE, USDC, amountIn);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore - amountIn);
        assertGt(IERC20Extended(USDC).balanceOf(address(protector)), usdcBefore);
        assertEq(IERC20Extended(WETH).allowance(address(protector), PANCAKE_PERMIT2), 0);
    }

    function test_PerformMultipleActions_PancakeUniversalRouterV2Swap() external {
        uint256 amountIn = 0.01 ether;
        deal(WETH, address(protector), amountIn);

        ProtocolAction[] memory activateActions = new ProtocolAction[](2);
        activateActions[0] = _activateContract(PANCAKE_PERMIT_INDEX, hex"00");
        activateActions[1] = _activateContract(PANCAKE_SWAP_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _pancakePermit2Approve(WETH, PANCAKE_UNIVERSAL_ROUTER, amountIn);
        actions[1] = _pancakeV2Swap(WETH, USDC, amountIn);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore - amountIn);
        assertGt(IERC20Extended(USDC).balanceOf(address(protector)), usdcBefore);
        assertEq(IERC20Extended(WETH).allowance(address(protector), PANCAKE_PERMIT2), 0);
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getBaseMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.action_balance_delta_limit = TEST_ACTION_BALANCE_DELTA_LIMIT;
        config.accumulated_decrease_limit = TEST_ACCUMULATED_DECREASE_LIMIT;
    }

    // --- Pancake actions ---

    function _pancakePermit2Approve(address token, address spender, uint256 amount)
        internal
        view
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: PANCAKE_PERMIT_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "approve(address,address,uint160,uint48)",
                token,
                spender,
                uint160(amount),
                uint48(block.timestamp + 1 days)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _pancakeV3Swap(address tokenIn, uint24 fee, address tokenOut, uint256 amountIn)
        internal
        view
        returns (ProtocolAction memory)
    {
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = abi.encode(
            address(protector), amountIn, uint256(0), abi.encodePacked(tokenIn, fee, tokenOut), true
        );

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(tokenIn);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amountIn;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: PANCAKE_SWAP_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "execute(bytes,bytes[],uint256)", hex"00", inputs, block.timestamp + 30 minutes
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _pancakeV2Swap(address tokenIn, address tokenOut, uint256 amountIn)
        internal
        view
        returns (ProtocolAction memory)
    {
        address[] memory path = new address[](2);
        path[0] = tokenIn;
        path[1] = tokenOut;
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = abi.encode(address(protector), amountIn, uint256(0), path, true);

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(tokenIn);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amountIn;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: PANCAKE_SWAP_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "execute(bytes,bytes[],uint256)", hex"08", inputs, block.timestamp + 30 minutes
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
