// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {ProdReader1} from "../../src/protocolReaders/ProdReader1.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IV4Router} from "@uniswap/v4-periphery/src/interfaces/IV4Router.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {ProtectorTestBase} from "../helpers/ProtectorTestBase.sol";

contract UniswapSwapTest is ProtectorTestBase {
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85;

    address internal constant UNIVERSAL_ROUTER = 0x851116D9223fabED8E56C0E6b8Ad0c31d98B3507;
    address internal constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;

    uint8 internal constant PERMIT2_INDEX = 0;
    uint8 internal constant UNIVERSAL_ROUTER_INDEX = 1;

    uint256 internal constant TEST_ACTION_BALANCE_DELTA_LIMIT = 5e17;
    uint256 internal constant TEST_ACCUMULATED_DECREASE_LIMIT = 8e17;

    ProdReader1 internal reader;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_OP_URL"));

        reader = new ProdReader1(
            address(0),
            address(0),
            UNIVERSAL_ROUTER,
            PERMIT2,
            WETH,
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

    function test_PerformMultipleActions_UniversalRouterV3Swap() external {
        uint256 amountIn = 0.1 ether;
        deal(WETH, address(protector), amountIn);

        ProtocolAction[] memory activateActions = new ProtocolAction[](2);
        activateActions[0] = _activateContract(PERMIT2_INDEX, hex"00");
        activateActions[1] = _activateContract(UNIVERSAL_ROUTER_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _permit2Approve(WETH, UNIVERSAL_ROUTER, amountIn);
        actions[1] = _universalRouterV3Swap(WETH, 500, USDC, amountIn);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore - amountIn);
        assertGt(IERC20Extended(USDC).balanceOf(address(protector)), usdcBefore);
        assertEq(IERC20Extended(WETH).allowance(address(protector), PERMIT2), 0);
    }

    function test_PerformMultipleActions_UniversalRouterV2Swap() external {
        uint256 amountIn = 0.1 ether;
        deal(WETH, address(protector), amountIn);

        ProtocolAction[] memory activateActions = new ProtocolAction[](2);
        activateActions[0] = _activateContract(PERMIT2_INDEX, hex"00");
        activateActions[1] = _activateContract(UNIVERSAL_ROUTER_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _permit2Approve(WETH, UNIVERSAL_ROUTER, amountIn);
        actions[1] = _universalRouterV2Swap(WETH, USDC, amountIn);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore - amountIn);
        assertGt(IERC20Extended(USDC).balanceOf(address(protector)), usdcBefore);
        assertEq(IERC20Extended(WETH).allowance(address(protector), PERMIT2), 0);
    }

    function test_PerformMultipleActions_UniversalRouterV4Swap() external {
        uint256 amountIn = 0.1 ether;
        deal(WETH, address(protector), amountIn);

        ProtocolAction[] memory activateActions = new ProtocolAction[](2);
        activateActions[0] = _activateContract(PERMIT2_INDEX, hex"00");
        activateActions[1] = _activateContract(UNIVERSAL_ROUTER_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _permit2Approve(WETH, UNIVERSAL_ROUTER, amountIn);
        actions[1] = _universalRouterV4Swap(WETH, USDC, 500, 10, amountIn);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore - amountIn);
        assertGt(IERC20Extended(USDC).balanceOf(address(protector)), usdcBefore);
        assertEq(IERC20Extended(WETH).allowance(address(protector), PERMIT2), 0);
    }

    function test_PerformMultipleActions_UniversalRouterV4SwapFromNative() external {
        uint256 amountIn = 0.01 ether;
        vm.deal(address(protector), amountIn);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(UNIVERSAL_ROUTER_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        uint256 ethBefore = address(protector).balance;
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _universalRouterV4SwapFromNative(USDC, 500, 10, amountIn);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(address(protector).balance, ethBefore - amountIn);
        assertGt(IERC20Extended(USDC).balanceOf(address(protector)), usdcBefore);
    }

    function test_PerformMultipleActions_UniversalRouterV4SwapToNative() external {
        uint256 amountIn = 100 * 1e6;
        deal(USDC, address(protector), amountIn);

        ProtocolAction[] memory activateActions = new ProtocolAction[](2);
        activateActions[0] = _activateContract(PERMIT2_INDEX, hex"00");
        activateActions[1] = _activateContract(UNIVERSAL_ROUTER_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        uint256 ethBefore = address(protector).balance;
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _permit2Approve(USDC, UNIVERSAL_ROUTER, amountIn);
        actions[1] = _universalRouterV4Swap(USDC, address(0), 500, 10, amountIn);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), usdcBefore - amountIn);
        assertGt(address(protector).balance, ethBefore);
        assertEq(IERC20Extended(USDC).allowance(address(protector), PERMIT2), 0);
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getOptimismMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.action_balance_delta_limit = TEST_ACTION_BALANCE_DELTA_LIMIT;
        config.accumulated_decrease_limit = TEST_ACCUMULATED_DECREASE_LIMIT;
    }

    // --- Permit2 actions ---

    function _permit2Approve(address token, address spender, uint256 amount) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: PERMIT2_INDEX,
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

    // --- Universal Router actions ---

    function _universalRouterV3Swap(address tokenIn, uint24 fee, address tokenOut, uint256 amountIn)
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
            contract_index: UNIVERSAL_ROUTER_INDEX,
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

    function _universalRouterV2Swap(address tokenIn, address tokenOut, uint256 amountIn)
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
            contract_index: UNIVERSAL_ROUTER_INDEX,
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

    function _universalRouterV4Swap(address tokenIn, address tokenOut, uint24 fee, int24 tickSpacing, uint256 amountIn)
        internal
        view
        returns (ProtocolAction memory)
    {
        address token0 = uint160(tokenIn) < uint160(tokenOut) ? tokenIn : tokenOut;
        address token1 = token0 == tokenIn ? tokenOut : tokenIn;

        bytes[] memory params = new bytes[](3);
        params[0] = abi.encode(
            IV4Router.ExactInputSingleParams({
                poolKey: PoolKey({
                    currency0: Currency.wrap(token0),
                    currency1: Currency.wrap(token1),
                    fee: fee,
                    tickSpacing: tickSpacing,
                    hooks: IHooks(address(0))
                }),
                zeroForOne: tokenIn == token0,
                amountIn: uint128(amountIn),
                amountOutMinimum: uint128(0),
                hookData: new bytes(0)
            })
        );
        params[1] = abi.encode(tokenIn, uint128(amountIn));
        params[2] = abi.encode(tokenOut, uint128(0));

        bytes[] memory inputs = new bytes[](1);
        inputs[0] = abi.encode(
            abi.encodePacked(uint8(Actions.SWAP_EXACT_IN_SINGLE), uint8(Actions.SETTLE_ALL), uint8(Actions.TAKE_ALL)),
            params
        );

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(tokenIn);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amountIn;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: UNIVERSAL_ROUTER_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "execute(bytes,bytes[],uint256)", hex"10", inputs, block.timestamp + 30 minutes
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _universalRouterV4SwapFromNative(address tokenOut, uint24 fee, int24 tickSpacing, uint256 amountIn)
        internal
        view
        returns (ProtocolAction memory)
    {
        bytes[] memory params = new bytes[](3);
        params[0] = abi.encode(
            IV4Router.ExactInputSingleParams({
                poolKey: PoolKey({
                    currency0: Currency.wrap(address(0)),
                    currency1: Currency.wrap(tokenOut),
                    fee: fee,
                    tickSpacing: tickSpacing,
                    hooks: IHooks(address(0))
                }),
                zeroForOne: true,
                amountIn: uint128(amountIn),
                amountOutMinimum: uint128(0),
                hookData: new bytes(0)
            })
        );
        params[1] = abi.encode(address(0), uint128(amountIn));
        params[2] = abi.encode(tokenOut, uint128(0));

        bytes[] memory inputs = new bytes[](1);
        inputs[0] = abi.encode(
            abi.encodePacked(uint8(Actions.SWAP_EXACT_IN_SINGLE), uint8(Actions.SETTLE_ALL), uint8(Actions.TAKE_ALL)),
            params
        );

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: UNIVERSAL_ROUTER_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: amountIn,
            data: abi.encodeWithSignature(
                "execute(bytes,bytes[],uint256)", hex"10", inputs, block.timestamp + 30 minutes
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
