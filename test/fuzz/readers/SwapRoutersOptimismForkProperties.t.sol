// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtectorExtension, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IV4Router} from "@uniswap/v4-periphery/src/interfaces/IV4Router.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {IAllowanceTransfer} from "@uniswap/v4-periphery/lib/permit2/src/interfaces/IAllowanceTransfer.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

/// forge-config: default.fuzz.runs = 10
contract SwapRoutersOptimismForkProperties is ProtectorTestBase {
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85;

    address internal constant UNIVERSAL_ROUTER = 0x851116D9223fabED8E56C0E6b8Ad0c31d98B3507;
    address internal constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;

    uint8 internal constant USDC_INDEX = 0;
    uint8 internal constant WETH_INDEX = 1;
    uint8 internal constant PERMIT2_INDEX = 0;
    uint8 internal constant UNIVERSAL_ROUTER_INDEX = 1;
    uint8 internal constant NATIVE_UNWRAP_INDEX = 3;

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
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState(new bytes(0));

        address holder = makeAddr("holder");
        deal(WETH, holder, 20 ether);
        vm.prank(holder);
        IERC20Extended(WETH).approve(address(protector), 20 ether);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(20 ether, holder, new bytes(0));
        deal(USDC, address(protector), 50_000e6);

        ProtocolAction[] memory activateActions = new ProtocolAction[](3);
        activateActions[0] = _activateContract(PERMIT2_INDEX, hex"00");
        activateActions[1] = _activateContract(UNIVERSAL_ROUTER_INDEX, hex"00");
        activateActions[2] = _activateContract(NATIVE_UNWRAP_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));
    }

    function testFuzz_PerformMultipleActions_UniversalRouterSwapToProtectorStaysWithinDeltaLimit(
        uint256 amount,
        uint8 route
    ) external {
        uint8 kind = route % 4;
        bool sellEth = kind % 2 == 0;
        address tokenIn = sellEth ? WETH : USDC;
        uint256 amountIn = sellEth ? bound(amount, 1e15, 0.2 ether) : bound(amount, 1e6, 500e6);
        if (kind == 2) vm.deal(address(protector), amountIn);

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _permit2Approve(tokenIn, UNIVERSAL_ROUTER, amountIn, uint48(block.timestamp + 1 days));
        if (kind == 0) actions[1] = _universalRouterV3Swap(WETH, 500, USDC, amountIn, address(protector));
        else if (kind == 1) actions[1] = _universalRouterV3Swap(USDC, 500, WETH, amountIn, address(protector));
        else if (kind == 2) actions[1] = _universalRouterV4SwapFromNative(USDC, 500, 10, amountIn);
        else actions[1] = _universalRouterV4Swap(USDC, address(0), 500, 10, amountIn);

        int256 navBefore = protector.getMainTokenTotalBalance();
        uint256 swapValue = protector.getMainTokenValue(sellEth ? WETH_INDEX : USDC_INDEX, amountIn);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        int256 navAfter = protector.getMainTokenTotalBalance();

        assertLe(
            navBefore - navAfter,
            int256(swapValue * protector.ACTION_BALANCE_DELTA_LIMIT() / 1e18),
            "swap lost more than the action delta limit"
        );
        assertEq(IERC20Extended(tokenIn).allowance(address(protector), PERMIT2), 0, "allowance left to Permit2");
        assertEq(
            IERC20Extended(tokenIn).allowance(address(protector), UNIVERSAL_ROUTER), 0, "allowance left to the router"
        );
    }

    function testFuzz_PerformMultipleActions_UniversalRouterSwapToOutsiderReverts(
        uint256 amount,
        address recipient,
        bool viaV2
    ) external {
        vm.assume(recipient != address(protector));
        uint256 amountIn = bound(amount, 1e15, 0.2 ether);

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _permit2Approve(WETH, UNIVERSAL_ROUTER, amountIn, uint48(block.timestamp + 1 days));
        actions[1] = viaV2
            ? _universalRouterV2Swap(WETH, USDC, amountIn, recipient)
            : _universalRouterV3Swap(WETH, 500, USDC, amountIn, recipient);

        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_41"));
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore, "WETH left the Protector");
    }

    function testFuzz_PerformMultipleActions_Permit2AllowanceIsUselessOutsideActions(
        address spender,
        uint256 amount,
        uint256 expiration,
        bool approveUsdc
    ) external {
        assumeNotForgeAddress(spender);
        vm.assume(spender != address(0) && spender != address(protector));
        address token = approveUsdc ? USDC : WETH;
        uint160 permitAmount = uint160(bound(amount, 1, type(uint160).max));
        uint48 permitExpiration = uint48(bound(expiration, block.timestamp + 1, type(uint48).max));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _permit2Approve(token, spender, permitAmount, permitExpiration);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        (uint160 storedAmount, uint48 storedExpiration,) =
            IAllowanceTransfer(PERMIT2).allowance(address(protector), token, spender);
        assertEq(storedAmount, permitAmount, "Permit2 allowance was not recorded");
        assertEq(storedExpiration, permitExpiration, "Permit2 expiration was not recorded");
        assertEq(IERC20Extended(token).allowance(address(protector), PERMIT2), 0, "ERC20 allowance left to Permit2");

        uint256 balanceBefore = IERC20Extended(token).balanceOf(address(protector));
        uint160 pullAmount = uint160(bound(amount >> 8, 1, permitAmount < balanceBefore ? permitAmount : balanceBefore));
        vm.prank(spender);
        vm.expectRevert();
        IAllowanceTransfer(PERMIT2).transferFrom(address(protector), spender, pullAmount, token);

        assertEq(
            IERC20Extended(token).balanceOf(address(protector)), balanceBefore, "spender pulled tokens via Permit2"
        );
    }

    function testFuzz_PerformMultipleActions_WrapAndUnwrapKeepNav(uint256 unwrapAmount, uint256 wrapAmount) external {
        unwrapAmount = bound(unwrapAmount, 1, IERC20Extended(WETH).balanceOf(address(protector)));
        int256 navBefore = protector.getMainTokenTotalBalance();

        ProtocolAction[] memory unwrapActions = new ProtocolAction[](1);
        unwrapActions[0] = _nativeUnwrap(unwrapAmount);
        vm.prank(PILOT);
        protector.performMultipleActions(unwrapActions, new bytes(0));

        assertEq(address(protector).balance, unwrapAmount, "unwrap did not deliver native ETH");
        assertEq(protector.getMainTokenTotalBalance(), navBefore, "unwrap changed NAV");

        wrapAmount = bound(wrapAmount, 1, unwrapAmount);
        ProtocolAction[] memory wrapActions = new ProtocolAction[](1);
        wrapActions[0] = _nativeWrap(wrapAmount);
        vm.prank(PILOT);
        protector.performMultipleActions(wrapActions, new bytes(0));

        assertEq(address(protector).balance, unwrapAmount - wrapAmount, "wrap did not take native ETH");
        assertEq(protector.getMainTokenTotalBalance(), navBefore, "wrap changed NAV");
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getOptimismMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.aux_reader_index = 0;
    }

    // --- Permit2 actions ---

    function _permit2Approve(address token, address spender, uint256 amount, uint48 expiration)
        internal
        pure
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: PERMIT2_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "approve(address,address,uint160,uint48)", token, spender, uint160(amount), expiration
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    // --- Universal Router actions ---

    function _universalRouterV3Swap(address tokenIn, uint24 fee, address tokenOut, uint256 amountIn, address recipient)
        internal
        view
        returns (ProtocolAction memory)
    {
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = abi.encode(recipient, amountIn, uint256(0), abi.encodePacked(tokenIn, fee, tokenOut), true);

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
            data: abi.encodeWithSignature("execute(bytes,bytes[],uint256)", hex"00", inputs, block.timestamp + 30 minutes),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _universalRouterV2Swap(address tokenIn, address tokenOut, uint256 amountIn, address recipient)
        internal
        view
        returns (ProtocolAction memory)
    {
        address[] memory path = new address[](2);
        path[0] = tokenIn;
        path[1] = tokenOut;
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = abi.encode(recipient, amountIn, uint256(0), path, true);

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
            data: abi.encodeWithSignature("execute(bytes,bytes[],uint256)", hex"08", inputs, block.timestamp + 30 minutes),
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
            data: abi.encodeWithSignature("execute(bytes,bytes[],uint256)", hex"10", inputs, block.timestamp + 30 minutes),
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
            data: abi.encodeWithSignature("execute(bytes,bytes[],uint256)", hex"10", inputs, block.timestamp + 30 minutes),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    // --- Native wrap actions ---

    function _nativeWrap(uint256 amount) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: NATIVE_UNWRAP_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: amount,
            data: abi.encodeWithSignature("deposit()"),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _nativeUnwrap(uint256 amount) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: NATIVE_UNWRAP_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature("withdraw(uint256)", amount),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
