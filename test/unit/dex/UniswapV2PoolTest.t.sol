// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ActionType, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IUniswapV2Factory} from "../../../src/interfaces/uniswap/v2/IUniswapV2Factory.sol";
import {IUniswapV2Pair} from "../../../src/interfaces/uniswap/v2/IUniswapV2Pair.sol";
import {DexForkTestBase} from "./DexForkTestBase.sol";

interface IUniswapV2FactoryAdmin {
    function createPair(address tokenA, address tokenB) external returns (address pair);
    function feeTo() external view returns (address);
}

interface IUniswapV2PairState {
    function kLast() external view returns (uint256);
    function sync() external;
}

/// @notice UniswapV2Pool through ProdReader1 on an Arbitrum fork: slot 61 holds the WETH/USDC pair.
contract UniswapV2PoolTest is DexForkTestBase {
    bytes4 internal constant ADD_LIQUIDITY =
        bytes4(keccak256("addLiquidity(address,address,uint256,uint256,uint256,uint256,address,uint256)"));
    bytes4 internal constant REMOVE_LIQUIDITY =
        bytes4(keccak256("removeLiquidity(address,address,uint256,uint256,uint256,address,uint256)"));

    // SushiSwap V2 factory, docs.sushi.com/contracts/cpamm
    address internal constant SUSHISWAP_V2_FACTORY = 0xc35DADB65012eC5796536bD9864eD8773aBc74C4;
    uint8 internal constant SECOND_V2_SLOT = UNISWAP_V2_SLOT + 1;

    address internal wethUsdcPair;
    address internal wbtcWethPair;

    function setUp() public override {
        super.setUp();
        wethUsdcPair = IUniswapV2Factory(UNISWAP_V2_FACTORY).getPair(WETH, USDC);
        wbtcWethPair = IUniswapV2Factory(UNISWAP_V2_FACTORY).getPair(WBTC, WETH);
        _runBatch(_activation(readerIndex, UNISWAP_V2_SLOT, abi.encode(wethUsdcPair)));
    }

    function test_GetActionTypeBySelector_AddAndRemoveLiquidityGoToCalldataCheck() external view {
        (ActionType addType, address addCallee, address addReceiver) =
            reader.getActionTypeBySelector(protector, UNISWAP_V2_SLOT, ADD_LIQUIDITY);
        (ActionType removeType, address removeCallee, address removeReceiver) =
            reader.getActionTypeBySelector(protector, UNISWAP_V2_SLOT, REMOVE_LIQUIDITY);

        assertEq(uint8(addType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(addCallee, UNISWAP_V2_ROUTER02);
        assertEq(addReceiver, UNISWAP_V2_ROUTER02);
        assertEq(uint8(removeType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(removeCallee, UNISWAP_V2_ROUTER02);
        assertEq(removeReceiver, UNISWAP_V2_ROUTER02);
    }

    function test_GetActionTypeBySelector_OtherRouterFunctionsNotAllowed() external view {
        bytes4[4] memory selectors = [
            bytes4(keccak256("addLiquidityETH(address,uint256,uint256,uint256,address,uint256)")),
            bytes4(keccak256("removeLiquidityETH(address,uint256,uint256,uint256,address,uint256)")),
            bytes4(keccak256("swapExactTokensForTokens(uint256,uint256,address[],address,uint256)")),
            bytes4(
                keccak256(
                    bytes(
                        string.concat(
                            "removeLiquidityWithPermit(address,address,uint256,uint256,uint256,address,uint256,",
                            "bool,uint8,bytes32,bytes32)"
                        )
                    )
                )
            )
        ];
        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeBySelector(protector, UNISWAP_V2_SLOT, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
            assertEq(callee, address(0));
            assertEq(receiver, address(0));
        }
    }

    function test_PerformMultipleActions_SlotActivatedWithoutPairRejectsLiquidityActions() external {
        _runBatch(_activation(readerIndex, SECOND_V2_SLOT, hex"00"));
        ProtocolAction memory action = _addLiquidityAction(SECOND_V2_SLOT, WETH, USDC, 0.1 ether, 200e6);

        (ActionType actionType,,) = reader.getActionTypeBySelector(protector, SECOND_V2_SLOT, ADD_LIQUIDITY);
        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
        vm.expectRevert(bytes("E_41"));
        _runBatch(action);
    }

    function test_GetActionTypeByCalldata_AddLiquidityToProtectorAllowedWithDeltaLimit() external view {
        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector, UNISWAP_V2_SLOT, _addLiquidityCall(WETH, USDC, 1 ether, 2_000e6, address(protector))
        );
        (ActionType reversedType,,) = reader.getActionTypeByCalldata(
            protector, UNISWAP_V2_SLOT, _addLiquidityCall(USDC, WETH, 2_000e6, 1 ether, address(protector))
        );

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT));
        assertEq(callee, UNISWAP_V2_ROUTER02);
        assertEq(receiver, UNISWAP_V2_ROUTER02);
        assertEq(uint8(reversedType), uint8(ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT));
    }

    function test_GetActionTypeByCalldata_RemoveLiquidityToProtectorAllowedWithDeltaLimit() external view {
        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector, UNISWAP_V2_SLOT, _removeLiquidityCall(WETH, USDC, 1e12, address(protector))
        );

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT));
        assertEq(callee, UNISWAP_V2_ROUTER02);
        assertEq(receiver, UNISWAP_V2_ROUTER02);
    }

    function test_GetActionTypeByCalldata_RecipientOtherThanProtectorNotAllowed() external view {
        _assertNotAllowed(UNISWAP_V2_SLOT, _addLiquidityCall(WETH, USDC, 1 ether, 2_000e6, OUTSIDER));
        _assertNotAllowed(UNISWAP_V2_SLOT, _removeLiquidityCall(WETH, USDC, 1e12, OUTSIDER));
    }

    function test_GetActionTypeByCalldata_UnaccountedTokenNotAllowed() external view {
        _assertNotAllowed(UNISWAP_V2_SLOT, _addLiquidityCall(ARB, USDC, 1 ether, 1e6, address(protector)));
        _assertNotAllowed(UNISWAP_V2_SLOT, _addLiquidityCall(WETH, ARB, 1 ether, 1 ether, address(protector)));
        _assertNotAllowed(UNISWAP_V2_SLOT, _removeLiquidityCall(address(0), USDC, 1e12, address(protector)));
    }

    function test_GetActionTypeByCalldata_TokensOfAnotherPairNotAllowed() external view {
        _assertNotAllowed(UNISWAP_V2_SLOT, _addLiquidityCall(WBTC, WETH, 1e6, 1 ether, address(protector)));
        _assertNotAllowed(UNISWAP_V2_SLOT, _removeLiquidityCall(WBTC, WETH, 1e12, address(protector)));
    }

    function test_GetActionTypeByCalldata_WrongCalldataLengthNotAllowed() external view {
        bytes memory add = _addLiquidityCall(WETH, USDC, 1 ether, 2_000e6, address(protector));
        bytes memory remove = _removeLiquidityCall(WETH, USDC, 1e12, address(protector));

        _assertNotAllowed(UNISWAP_V2_SLOT, bytes.concat(add, hex"00"));
        _assertNotAllowed(UNISWAP_V2_SLOT, bytes.concat(remove, hex"00"));
        _assertNotAllowed(UNISWAP_V2_SLOT, abi.encodePacked(ADD_LIQUIDITY, abi.encode(WETH, USDC, 1 ether)));
        _assertNotAllowed(UNISWAP_V2_SLOT, hex"e8e337");
    }

    function test_GetActionTypeByCalldata_OtherSelectorOrUnboundSlotNotAllowed() external view {
        _assertNotAllowed(UNISWAP_V2_SLOT, abi.encodeWithSignature("skim(address)", address(protector)));
        _assertNotAllowed(SECOND_V2_SLOT, _addLiquidityCall(WETH, USDC, 1 ether, 2_000e6, address(protector)));
    }

    function test_GetActionTypeByCalldata_FactoryRevertNotAllowed() external {
        vm.mockCallRevert(UNISWAP_V2_FACTORY, abi.encodeWithSelector(IUniswapV2Factory.getPair.selector), "");

        _assertNotAllowed(UNISWAP_V2_SLOT, _addLiquidityCall(WETH, USDC, 1 ether, 2_000e6, address(protector)));
    }

    function test_GetActionTypeByCalldata_ChainWithoutUniswapV2NotAllowed() external view {
        (ActionType byCalldata, address callee, address receiver) = bareReader.getActionTypeByCalldata(
            protector, UNISWAP_V2_SLOT, _addLiquidityCall(WETH, USDC, 1 ether, 2_000e6, address(protector))
        );
        (ActionType bySelector,,) = bareReader.getActionTypeBySelector(protector, UNISWAP_V2_SLOT, ADD_LIQUIDITY);

        assertEq(uint8(byCalldata), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, address(0));
        assertEq(receiver, address(0));
        assertEq(uint8(bySelector), uint8(ActionType.NOT_ALLOWED));
        assertFalse(bareReader.checkReaderData(protector, UNISWAP_V2_SLOT, abi.encode(wethUsdcPair)));
    }

    function test_PerformMultipleActions_AddThenRemoveLiquidityThroughRouter() external {
        int256 balanceBefore = protector.getMainTokenTotalBalance();

        _runBatch(_addLiquidityAction(UNISWAP_V2_SLOT, WETH, USDC, 1 ether, 2_400e6));

        uint256 liquidity = IERC20Extended(wethUsdcPair).balanceOf(address(protector));
        assertGt(liquidity, 0);
        assertGt(_reportedAmount(WETH), 0);
        assertGt(_reportedAmount(USDC), 0);
        assertApproxEqRel(protector.getMainTokenTotalBalance(), balanceBefore, 0.01e18);
        assertEq(IERC20Extended(WETH).allowance(address(protector), UNISWAP_V2_ROUTER02), 0);
        assertEq(IERC20Extended(USDC).allowance(address(protector), UNISWAP_V2_ROUTER02), 0);

        _runBatch(_removeLiquidityAction(UNISWAP_V2_SLOT, WETH, USDC, wethUsdcPair, liquidity));

        assertEq(IERC20Extended(wethUsdcPair).balanceOf(address(protector)), 0);
        assertEq(_reportedAmount(WETH), 0);
        assertEq(IERC20Extended(wethUsdcPair).allowance(address(protector), UNISWAP_V2_ROUTER02), 0);
        assertApproxEqRel(protector.getMainTokenTotalBalance(), balanceBefore, 0.01e18);
    }

    function test_CheckReaderData_CanonicalPairAccepted() external {
        _runBatch(_activation(readerIndex, SECOND_V2_SLOT, abi.encode(wbtcWethPair)));

        assertEq(protector.reader_data(IProtocolReaderV2(address(reader)), SECOND_V2_SLOT), abi.encode(wbtcWethPair));
    }

    function test_CheckReaderData_PairAlreadyInAnotherSlotRejected() external {
        _runBatch(_activation(readerIndex, UNISWAP_V2_SLOT, abi.encode(wethUsdcPair)));

        vm.expectRevert(bytes("E_43"));
        _runBatch(_activation(readerIndex, SECOND_V2_SLOT, abi.encode(wethUsdcPair)));
    }

    function test_CheckReaderData_MalformedPayloadRejected() external {
        assertFalse(reader.checkReaderData(protector, SECOND_V2_SLOT, abi.encodePacked(bytes31(0))));
        assertFalse(reader.checkReaderData(protector, SECOND_V2_SLOT, abi.encode(wbtcWethPair, uint256(0))));
        assertFalse(reader.checkReaderData(protector, SECOND_V2_SLOT, abi.encode(address(0))));

        vm.expectRevert(bytes("E_43"));
        _runBatch(_activation(readerIndex, SECOND_V2_SLOT, abi.encode(address(0))));
    }

    function test_CheckReaderData_PairOfAnotherFactoryRejected() external {
        address sushiPair = IUniswapV2Factory(SUSHISWAP_V2_FACTORY).getPair(WETH, USDC);
        assertTrue(sushiPair != address(0));

        vm.expectRevert(bytes("E_43"));
        _runBatch(_activation(readerIndex, SECOND_V2_SLOT, abi.encode(sushiPair)));
    }

    function test_CheckReaderData_ContractWithoutPairInterfaceRejected() external {
        vm.expectRevert(bytes("E_43"));
        _runBatch(_activation(readerIndex, SECOND_V2_SLOT, abi.encode(USDC)));
    }

    function test_CheckReaderData_AddressWithoutCodeRejected() external {
        // token0() of an address without code returns no data; the decode failure is not caught, so the bind reverts
        // without E_43
        vm.expectRevert(new bytes(0));
        _runBatch(_activation(readerIndex, SECOND_V2_SLOT, abi.encode(OUTSIDER)));
    }

    function test_CheckReaderData_PairWithFailingTokenGetterRejected() external {
        vm.mockCallRevert(wbtcWethPair, abi.encodeWithSelector(IUniswapV2Pair.token1.selector), "");
        assertFalse(reader.checkReaderData(protector, SECOND_V2_SLOT, abi.encode(wbtcWethPair)));
        vm.clearMockedCalls();

        vm.mockCall(wbtcWethPair, abi.encodeWithSelector(IUniswapV2Pair.token0.selector), abi.encode(address(0)));
        assertFalse(reader.checkReaderData(protector, SECOND_V2_SLOT, abi.encode(wbtcWethPair)));
    }

    function test_CheckReaderData_FactoryRevertRejected() external {
        vm.mockCallRevert(UNISWAP_V2_FACTORY, abi.encodeWithSelector(IUniswapV2Factory.getPair.selector), "");

        vm.expectRevert(bytes("E_43"));
        _runBatch(_activation(readerIndex, SECOND_V2_SLOT, abi.encode(wbtcWethPair)));
    }

    function test_GetTokenBalances_NoLpReportsNothing() external view {
        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, bytes32(uint256(1) << UNISWAP_V2_SLOT));

        assertEq(tokens.length, 0);
    }

    function test_GetTokenBalances_SlotActivatedWithoutPairReportsNothing() external {
        _runBatch(_activation(readerIndex, SECOND_V2_SLOT, hex"00"));

        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, bytes32(uint256(1) << SECOND_V2_SLOT));

        assertEq(tokens.length, 0);
    }

    /// @dev LP of a Uniswap V2 pair is minted against its supply, so a held balance with a zero supply is not a pair
    ///      state; the read stops NAV ("UNI2: lp supply") instead of dividing by zero.
    function test_GetTokenBalances_HeldLpWithZeroPairSupplyReverts() external {
        (uint112 reserve0, uint112 reserve1,) = IUniswapV2Pair(wethUsdcPair).getReserves();
        _mintLp(wethUsdcPair, address(protector), reserve0 / 100, reserve1 / 100);
        vm.mockCall(wethUsdcPair, abi.encodeWithSignature("totalSupply()"), abi.encode(uint256(0)));
        bytes32 flags = bytes32(uint256(1) << UNISWAP_V2_SLOT);

        vm.expectRevert(bytes("UNI2: lp supply"));
        reader.getTokenBalances(protector, flags);
    }

    function test_GetTokenBalances_ReportsShareOfFairReserves() external {
        (uint112 reserve0, uint112 reserve1,) = IUniswapV2Pair(wethUsdcPair).getReserves();
        uint256 liquidity = _mintLp(wethUsdcPair, address(protector), reserve0 / 100, reserve1 / 100);

        uint256 wethValue = _usdValue(WETH, _reportedAmount(WETH));
        uint256 usdcValue = _usdValue(USDC, _reportedAmount(USDC));

        uint256 totalSupply = IERC20Extended(wethUsdcPair).totalSupply();
        assertApproxEqRel(wethValue + usdcValue, _fairPoolValue(wethUsdcPair) * liquidity / totalSupply, 1e12);
        assertApproxEqRel(wethValue, usdcValue, 1e12);
        (reserve0, reserve1,) = IUniswapV2Pair(wethUsdcPair).getReserves();
        assertLe(
            wethValue + usdcValue,
            _usdValue(WETH, reserve0 * liquidity / totalSupply) + _usdValue(USDC, reserve1 * liquidity / totalSupply)
        );
    }

    function test_GetTokenBalances_PairWithToken0OfSmallerScale() external {
        _runBatch(_activation(readerIndex, SECOND_V2_SLOT, abi.encode(wbtcWethPair)));
        (uint112 reserve0, uint112 reserve1,) = IUniswapV2Pair(wbtcWethPair).getReserves();
        uint256 liquidity = _mintLp(wbtcWethPair, address(protector), reserve0 / 10, reserve1 / 10);

        uint256 wbtcValue = _usdValue(WBTC, _reportedAmount(WBTC));
        uint256 wethValue = _usdValue(WETH, _reportedAmount(WETH));

        uint256 totalSupply = IERC20Extended(wbtcWethPair).totalSupply();
        assertApproxEqRel(wbtcValue + wethValue, _fairPoolValue(wbtcWethPair) * liquidity / totalSupply, 1e14);
        assertApproxEqRel(wbtcValue, wethValue, 1e14);
    }

    function test_GetTokenBalances_PoolPriceMoveDoesNotChangeValue() external {
        (uint112 reserve0, uint112 reserve1,) = IUniswapV2Pair(wethUsdcPair).getReserves();
        uint256 liquidity = _mintLp(wethUsdcPair, address(protector), reserve0 / 100, reserve1 / 100);
        uint256 valueBefore = _usdValue(WETH, _reportedAmount(WETH)) + _usdValue(USDC, _reportedAmount(USDC));
        uint256 rawWethBefore = uint256(reserve0) * liquidity / IERC20Extended(wethUsdcPair).totalSupply();

        _swap(wethUsdcPair, WETH, 5 ether);

        (reserve0,,) = IUniswapV2Pair(wethUsdcPair).getReserves();
        uint256 rawWethAfter = uint256(reserve0) * liquidity / IERC20Extended(wethUsdcPair).totalSupply();
        uint256 valueAfter = _usdValue(WETH, _reportedAmount(WETH)) + _usdValue(USDC, _reportedAmount(USDC));
        assertGt(rawWethAfter, rawWethBefore * 13 / 10);
        assertApproxEqRel(valueAfter, valueBefore, 0.002e18);
        assertGe(valueAfter + 2, valueBefore);
    }

    function test_GetTokenBalances_PairWithUnaccountedTokenReportsNothing() external {
        address wethArbPair = IUniswapV2Factory(UNISWAP_V2_FACTORY).getPair(WETH, ARB);
        _runBatch(_activation(readerIndex, SECOND_V2_SLOT, abi.encode(wethArbPair)));
        int256 balanceBefore = protector.getMainTokenTotalBalance();
        (uint112 reserve0, uint112 reserve1,) = IUniswapV2Pair(wethArbPair).getReserves();

        _mintLp(wethArbPair, address(protector), reserve0 / 100, reserve1 / 100);

        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, bytes32(uint256(1) << SECOND_V2_SLOT));
        assertEq(tokens.length, 0);
        assertEq(protector.getMainTokenTotalBalance(), balanceBefore);
    }

    function test_GetTokenBalances_WipedReserveRevertsLoudly() external {
        address pair = IUniswapV2FactoryAdmin(UNISWAP_V2_FACTORY).createPair(WETH, address(auxToken));
        _mintLp(pair, address(protector), 1 ether, 1_000e18);
        _runBatch(_activation(readerIndex, SECOND_V2_SLOT, abi.encode(pair)));

        auxToken.burn(pair, auxToken.balanceOf(pair));
        IUniswapV2PairState(pair).sync();

        vm.expectRevert(bytes("UNI2: reserves"));
        protector.getMainTokenTotalBalance();
    }

    // R-DEX-04 accepted, DECISIONS 96 (30.10): 1 wei of LP sent by an outsider to a drained pair with a bound slot
    // stops NAV; the slot is removed by an emergency batch
    function test_GetMainTokenTotalBalance_DustLpOnDrainedPairStopsNavUntilEmergencySlotRemoval() external {
        address pair = IUniswapV2FactoryAdmin(UNISWAP_V2_FACTORY).createPair(address(auxToken), USDC);
        _mintLp(pair, address(protector), 2_000e6, 1_000e18);
        _runBatch(_activation(readerIndex, SECOND_V2_SLOT, abi.encode(pair)));
        uint256 liquidity = IERC20Extended(pair).balanceOf(address(protector));
        _runBatch(_removeLiquidityAction(SECOND_V2_SLOT, USDC, address(auxToken), pair, liquidity));
        int256 balanceBefore = protector.getMainTokenTotalBalance();

        (uint112 reserve0, uint112 reserve1,) = IUniswapV2Pair(pair).getReserves();
        uint256 totalSupply = IERC20Extended(pair).totalSupply();
        _mintLp(pair, address(protector), reserve0 / totalSupply + 1, reserve1 / totalSupply + 1);
        assertEq(IERC20Extended(pair).balanceOf(address(protector)), 1);

        vm.expectRevert(bytes("UNI2: fair reserves"));
        protector.getMainTokenTotalBalance();

        _runEmergencyBatch(_activation(readerIndex, SECOND_V2_SLOT, ""));
        assertEq(protector.getMainTokenTotalBalance(), balanceBefore);
    }

    function test_GetMainTokenTotalBalance_DustLpOnLivePairIsCounted() external {
        (uint112 reserve0, uint112 reserve1,) = IUniswapV2Pair(wethUsdcPair).getReserves();
        _mintLp(wethUsdcPair, OUTSIDER, reserve0 / 1000, reserve1 / 1000);
        int256 balanceBefore = protector.getMainTokenTotalBalance();

        vm.prank(OUTSIDER);
        IERC20Extended(wethUsdcPair).transfer(address(protector), 1);

        assertGt(_reportedAmount(WETH), 0);
        assertGe(protector.getMainTokenTotalBalance(), balanceBefore);
    }

    function test_GetMainTokenTotalBalance_StaleFeedOfUnheldTokenWithoutPositionIsIgnored() external {
        int256 balanceBefore = protector.getMainTokenTotalBalance();

        vm.warp(block.timestamp + uint256(WBTC_HEARTBEAT_MINUTES) * 60);

        assertEq(protector.getMainTokenTotalBalance(), balanceBefore);
    }

    /// @dev Mints LP to `to` the way any LP does: transfer both tokens to the pair, then mint.
    function _mintLp(address pair, address to, uint256 amount0, uint256 amount1) internal returns (uint256 liquidity) {
        address token0 = IUniswapV2Pair(pair).token0();
        address token1 = IUniswapV2Pair(pair).token1();
        deal(token0, MINTER, amount0);
        deal(token1, MINTER, amount1);
        vm.startPrank(MINTER);
        IERC20Extended(token0).transfer(pair, amount0);
        IERC20Extended(token1).transfer(pair, amount1);
        liquidity = IUniswapV2Pair(pair).mint(to);
        vm.stopPrank();
    }

    /// @dev Swap of an outsider with the pair's own output formula (0.3% fee).
    function _swap(address pair, address tokenIn, uint256 amountIn) internal {
        (uint112 reserve0, uint112 reserve1,) = IUniswapV2Pair(pair).getReserves();
        bool zeroForOne = tokenIn == IUniswapV2Pair(pair).token0();
        (uint256 reserveIn, uint256 reserveOut) =
            zeroForOne ? (uint256(reserve0), uint256(reserve1)) : (uint256(reserve1), uint256(reserve0));
        uint256 amountOut = amountIn * 997 * reserveOut / (reserveIn * 1000 + amountIn * 997);
        deal(tokenIn, OUTSIDER, amountIn);
        vm.startPrank(OUTSIDER);
        IERC20Extended(tokenIn).transfer(pair, amountIn);
        IUniswapV2Pair(pair).swap(zeroForOne ? 0 : amountOut, zeroForOne ? amountOut : 0, OUTSIDER, new bytes(0));
        vm.stopPrank();
    }

    /// @dev Fair value of the whole pool at oracle prices, 2 * sqrt(k * p0 * p1), 1e8 = 1 USD.
    function _fairPoolValue(address pair) internal view returns (uint256) {
        (uint112 reserve0, uint112 reserve1,) = IUniswapV2Pair(pair).getReserves();
        (uint256 price0, uint8 decimals0) = _oraclePrice(IUniswapV2Pair(pair).token0());
        (uint256 price1, uint8 decimals1) = _oraclePrice(IUniswapV2Pair(pair).token1());
        return 2 * Math.sqrt(uint256(reserve0) * reserve1 * price0 * price1 / 10 ** (decimals0 + decimals1));
    }

    function _addLiquidityCall(address tokenA, address tokenB, uint256 amountA, uint256 amountB, address to)
        internal
        view
        returns (bytes memory)
    {
        return abi.encodeWithSelector(
            ADD_LIQUIDITY, tokenA, tokenB, amountA, amountB, uint256(0), uint256(0), to, block.timestamp + 1 hours
        );
    }

    function _removeLiquidityCall(address tokenA, address tokenB, uint256 liquidity, address to)
        internal
        view
        returns (bytes memory)
    {
        return abi.encodeWithSelector(
            REMOVE_LIQUIDITY, tokenA, tokenB, liquidity, uint256(0), uint256(0), to, block.timestamp + 1 hours
        );
    }

    function _addLiquidityAction(uint8 slot, address tokenA, address tokenB, uint256 amountA, uint256 amountB)
        internal
        view
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](2);
        approvedTokens[0] = IERC20Extended(tokenA);
        approvedTokens[1] = IERC20Extended(tokenB);
        uint256[] memory approvedAmounts = new uint256[](2);
        approvedAmounts[0] = amountA;
        approvedAmounts[1] = amountB;
        return ProtocolAction({
            reader_index: readerIndex,
            contract_index: slot,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: _addLiquidityCall(tokenA, tokenB, amountA, amountB, address(protector)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _removeLiquidityAction(uint8 slot, address tokenA, address tokenB, address pair, uint256 liquidity)
        internal
        view
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(pair);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = liquidity;
        return ProtocolAction({
            reader_index: readerIndex,
            contract_index: slot,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: _removeLiquidityCall(tokenA, tokenB, liquidity, address(protector)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
