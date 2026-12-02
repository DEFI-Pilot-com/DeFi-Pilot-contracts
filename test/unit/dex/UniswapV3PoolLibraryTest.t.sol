// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {INonfungiblePositionManager} from "../../../src/interfaces/uniswap/INonfungiblePositionManager.sol";
import {IPeripheryPayments} from "../../../src/interfaces/uniswap/IPeripheryPayments.sol";
import {IUniswapV3Pool} from "../../../src/interfaces/uniswap/IUniswapV3Pool.sol";
import {IUniswapV3PoolState} from "../../../src/interfaces/uniswap/pool/IUniswapV3PoolState.sol";
import {TickMath as V4TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {DexForkTestBase} from "./DexForkTestBase.sol";

contract UniswapV3PoolSwapper {
    function swap(IUniswapV3Pool pool, bool zeroForOne, uint256 amountIn) external {
        pool.swap(
            address(this),
            zeroForOne,
            int256(amountIn),
            zeroForOne ? V4TickMath.MIN_SQRT_PRICE + 1 : V4TickMath.MAX_SQRT_PRICE - 1,
            new bytes(0)
        );
    }

    function uniswapV3SwapCallback(int256 amount0Delta, int256 amount1Delta, bytes calldata) external {
        if (amount0Delta > 0) {
            IERC20Extended(IUniswapV3Pool(msg.sender).token0()).transfer(msg.sender, uint256(amount0Delta));
        }
        if (amount1Delta > 0) {
            IERC20Extended(IUniswapV3Pool(msg.sender).token1()).transfer(msg.sender, uint256(amount1Delta));
        }
    }
}

/// @notice UniswapV3PoolLibrary through ProdReader1 on an Arbitrum fork: slot 77 is bound to a WETH/USDC 0.05%
///         position held by the protector, minted around the pool price.
contract UniswapV3PoolLibraryTest is DexForkTestBase {
    address internal constant WETH_USDC_500_POOL = 0xC6962004f452bE9203591991D15f6b388e09E8D0;
    address internal constant WETH_USDC_100_POOL = 0x6f38e884725a116C9C7fBF208e79FE8828a2595F;
    uint24 internal constant FEE = 500;
    int24 internal constant TICK_SPACING = 10;
    uint8 internal constant SECOND_V3_SLOT = UNISWAP_V3_SLOT + 1;
    uint8 internal constant THIRD_V3_SLOT = UNISWAP_V3_SLOT + 2;
    uint8 internal constant FOURTH_V3_SLOT = UNISWAP_V3_SLOT + 3;

    INonfungiblePositionManager internal npm;
    UniswapV3PoolSwapper internal swapper;
    uint256 internal tokenId;
    int24 internal tickLower;
    int24 internal tickUpper;

    function setUp() public override {
        super.setUp();
        npm = INonfungiblePositionManager(UNISWAP_V3_NFPM);
        swapper = new UniswapV3PoolSwapper();

        (, int24 currentTick,,,,,) = IUniswapV3Pool(WETH_USDC_500_POOL).slot0();
        tickLower = (currentTick / TICK_SPACING - 100) * TICK_SPACING;
        tickUpper = (currentTick / TICK_SPACING + 100) * TICK_SPACING;
        tokenId = _mintPosition(WETH, USDC, FEE, tickLower, tickUpper, 2 ether, 5_000e6);
        _runBatch(_activation(readerIndex, UNISWAP_V3_SLOT, abi.encode(tokenId)));
    }

    function test_GetActionTypeBySelector_PositionManagerCallsGoToCalldataCheck() external view {
        bytes4[5] memory selectors = [
            INonfungiblePositionManager.mint.selector,
            INonfungiblePositionManager.increaseLiquidity.selector,
            INonfungiblePositionManager.decreaseLiquidity.selector,
            INonfungiblePositionManager.collect.selector,
            INonfungiblePositionManager.burn.selector
        ];
        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeBySelector(protector, UNISWAP_V3_SLOT, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
            assertEq(callee, address(0));
            assertEq(receiver, address(0));
        }
    }

    function test_GetActionTypeBySelector_OtherPositionManagerCallsNotAllowed() external view {
        bytes4[5] memory selectors = [
            IPeripheryPayments.refundETH.selector,
            IPeripheryPayments.sweepToken.selector,
            bytes4(keccak256("safeTransferFrom(address,address,uint256)")),
            bytes4(keccak256("approve(address,uint256)")),
            bytes4(keccak256("multicall(bytes[])"))
        ];
        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeBySelector(protector, UNISWAP_V3_SLOT, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
            assertEq(callee, address(0));
            assertEq(receiver, address(0));
        }
    }

    function test_GetActionTypeByCalldata_MintToProtectorAllowed() external {
        _runBatch(_activation(readerIndex, SECOND_V3_SLOT, abi.encode(uint256(0))));

        (ActionType unboundType, address callee, address receiver) =
            reader.getActionTypeByCalldata(protector, SECOND_V3_SLOT, _mintCall(WETH, USDC, address(protector)));
        (ActionType boundType,,) =
            reader.getActionTypeByCalldata(protector, UNISWAP_V3_SLOT, _mintCall(WETH, USDC, address(protector)));

        assertEq(uint8(unboundType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(callee, UNISWAP_V3_NFPM);
        assertEq(receiver, UNISWAP_V3_NFPM);
        assertEq(uint8(boundType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    function test_GetActionTypeByCalldata_MintToOtherRecipientOrWithUnaccountedTokenNotAllowed() external view {
        _assertNotAllowed(UNISWAP_V3_SLOT, _mintCall(WETH, USDC, OUTSIDER));
        _assertNotAllowed(UNISWAP_V3_SLOT, _mintCall(ARB, USDC, address(protector)));
        _assertNotAllowed(UNISWAP_V3_SLOT, _mintCall(WETH, ARB, address(protector)));
        _assertNotAllowed(UNISWAP_V3_SLOT, _mintCall(address(0), USDC, address(protector)));
    }

    function test_GetActionTypeByCalldata_UnboundSlotAllowsOnlyMint() external {
        _runBatch(_activation(readerIndex, SECOND_V3_SLOT, abi.encode(uint256(0))));

        _assertNotAllowed(SECOND_V3_SLOT, _increaseCall(0));
        _assertNotAllowed(SECOND_V3_SLOT, _decreaseCall(0, 1));
        _assertNotAllowed(SECOND_V3_SLOT, _collectCall(0, address(protector)));
        _assertNotAllowed(SECOND_V3_SLOT, abi.encodeCall(INonfungiblePositionManager.burn, (0)));
    }

    function test_PerformMultipleActions_SlotActivatedWithoutDataRejectsMint() external {
        _runBatch(_activation(readerIndex, SECOND_V3_SLOT, hex"00"));
        _assertNotAllowed(SECOND_V3_SLOT, _mintCall(WETH, USDC, address(protector)));

        vm.expectRevert(bytes("E_41"));
        _runBatch(_slotAction(SECOND_V3_SLOT, _mintCall(WETH, USDC, address(protector))));
    }

    function test_GetActionTypeByCalldata_LiquidityChangesOfSlotPositionAllowed() external view {
        (ActionType increaseType, address callee, address receiver) =
            reader.getActionTypeByCalldata(protector, UNISWAP_V3_SLOT, _increaseCall(tokenId));
        (ActionType decreaseType,,) =
            reader.getActionTypeByCalldata(protector, UNISWAP_V3_SLOT, _decreaseCall(tokenId, 1));

        assertEq(uint8(increaseType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(callee, UNISWAP_V3_NFPM);
        assertEq(receiver, UNISWAP_V3_NFPM);
        assertEq(uint8(decreaseType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    function test_GetActionTypeByCalldata_CollectToProtectorAllowedWithRounding() external view {
        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeByCalldata(protector, UNISWAP_V3_SLOT, _collectCall(tokenId, address(protector)));

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        assertEq(callee, UNISWAP_V3_NFPM);
        assertEq(receiver, UNISWAP_V3_NFPM);
        _assertNotAllowed(UNISWAP_V3_SLOT, _collectCall(tokenId, OUTSIDER));
    }

    function test_GetActionTypeByCalldata_BurnOfSlotPositionAllowedWithoutDecrease() external view {
        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector, UNISWAP_V3_SLOT, abi.encodeCall(INonfungiblePositionManager.burn, (tokenId))
        );

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE));
        assertEq(callee, UNISWAP_V3_NFPM);
        assertEq(receiver, UNISWAP_V3_NFPM);
    }

    function test_GetActionTypeByCalldata_OtherTokenIdNotAllowed() external view {
        _assertNotAllowed(UNISWAP_V3_SLOT, _increaseCall(tokenId + 1));
        _assertNotAllowed(UNISWAP_V3_SLOT, _decreaseCall(tokenId + 1, 1));
        _assertNotAllowed(UNISWAP_V3_SLOT, _collectCall(tokenId + 1, address(protector)));
        _assertNotAllowed(UNISWAP_V3_SLOT, abi.encodeCall(INonfungiblePositionManager.burn, (tokenId + 1)));
    }

    function test_GetActionTypeByCalldata_OtherSelectorNotAllowed() external view {
        _assertNotAllowed(UNISWAP_V3_SLOT, abi.encodeCall(IPeripheryPayments.refundETH, ()));
    }

    function test_GetActionTypeByCalldata_IncreaseOfPositionWithUnaccountedTokenNotAllowed() external {
        uint256 wethArbId = _mintPosition(WETH, ARB, FEE, -887270, 887270, 0.01 ether, 10e18);
        uint256 arbUsdcId = _mintPosition(ARB, USDC, FEE, -887270, 887270, 10e18, 10e6);
        _runBatch(_activation(readerIndex, SECOND_V3_SLOT, abi.encode(wethArbId)));
        _runBatch(_activation(readerIndex, THIRD_V3_SLOT, abi.encode(arbUsdcId)));

        _assertNotAllowed(SECOND_V3_SLOT, _increaseCall(wethArbId));
        _assertNotAllowed(THIRD_V3_SLOT, _increaseCall(arbUsdcId));
        (ActionType decreaseType,,) =
            reader.getActionTypeByCalldata(protector, SECOND_V3_SLOT, _decreaseCall(wethArbId, 1));
        assertEq(uint8(decreaseType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    function test_GetActionTypeByCalldata_LiquidityChangesOfPositionNotHeldNotAllowed() external {
        // only maintenance tooling can move the NFT out; impersonated here
        vm.prank(address(protector));
        npm.transferFrom(address(protector), OUTSIDER, tokenId);

        _assertNotAllowed(UNISWAP_V3_SLOT, _increaseCall(tokenId));
        _assertNotAllowed(UNISWAP_V3_SLOT, _decreaseCall(tokenId, 1));
        assertFalse(reader.checkReaderData(protector, SECOND_V3_SLOT, abi.encode(tokenId)));
        assertEq(_reportedAmount(WETH), 0);
        assertEq(_reportedAmount(USDC), 0);
    }

    function test_PerformMultipleActions_CollectPaysReportedFees() external {
        _generateFees();
        (,,,,,,, uint128 liquidity,,,,) = npm.positions(tokenId);
        (uint256 principal0, uint256 principal1) = _expectedPrincipal(WETH, USDC, tickLower, tickUpper, liquidity);
        uint256 reportedWeth = _reportedAmount(WETH);
        uint256 reportedUsdc = _reportedAmount(USDC);
        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));

        _runBatch(_slotAction(UNISWAP_V3_SLOT, _collectCall(tokenId, address(protector))));

        uint256 collectedWeth = IERC20Extended(WETH).balanceOf(address(protector)) - wethBefore;
        uint256 collectedUsdc = IERC20Extended(USDC).balanceOf(address(protector)) - usdcBefore;
        assertGt(collectedWeth, 0);
        assertGt(collectedUsdc, 0);
        assertEq(reportedWeth, principal0 + collectedWeth);
        assertEq(reportedUsdc, principal1 + collectedUsdc);
        assertEq(_reportedAmount(WETH), principal0);
        assertEq(_reportedAmount(USDC), principal1);
    }

    function test_PerformMultipleActions_DecreaseWithCollectThenBurnExitsPosition() external {
        _generateFees();
        uint256 reportedValue = _usdValue(WETH, _reportedAmount(WETH)) + _usdValue(USDC, _reportedAmount(USDC));
        int256 balanceBefore = protector.getMainTokenTotalBalance();
        uint256 walletValueBefore = _usdValue(WETH, IERC20Extended(WETH).balanceOf(address(protector)))
            + _usdValue(USDC, IERC20Extended(USDC).balanceOf(address(protector)));
        (,,,,,,, uint128 liquidity,,,,) = npm.positions(tokenId);

        ProtocolAction[] memory exit = new ProtocolAction[](2);
        exit[0] = _slotAction(UNISWAP_V3_SLOT, _decreaseCall(tokenId, liquidity));
        exit[1] = _slotAction(UNISWAP_V3_SLOT, _collectCall(tokenId, address(protector)));
        vm.prank(PILOT);
        protector.performMultipleActions(exit, new bytes(0));
        _runBatch(_slotAction(UNISWAP_V3_SLOT, abi.encodeCall(INonfungiblePositionManager.burn, (tokenId))));

        uint256 walletValueAfter = _usdValue(WETH, IERC20Extended(WETH).balanceOf(address(protector)))
            + _usdValue(USDC, IERC20Extended(USDC).balanceOf(address(protector)));
        assertApproxEqRel(walletValueAfter - walletValueBefore, reportedValue, 0.005e18);
        assertApproxEqRel(protector.getMainTokenTotalBalance(), balanceBefore, 0.005e18);
        assertEq(_reportedAmount(WETH), 0);
        assertEq(_reportedAmount(USDC), 0);
        assertEq(protector.reader_data(reader, UNISWAP_V3_SLOT), abi.encode(tokenId));
    }

    function test_CheckReaderData_UnboundIdAccepted() external view {
        assertTrue(reader.checkReaderData(protector, SECOND_V3_SLOT, abi.encode(uint256(0))));
    }

    function test_CheckReaderData_PositionNotHeldRejected() external {
        uint256 foreignId = _mintPosition(WETH, USDC, FEE, tickLower, tickUpper, 0.01 ether, 30e6);
        vm.prank(address(protector));
        npm.transferFrom(address(protector), OUTSIDER, foreignId);

        assertFalse(reader.checkReaderData(protector, SECOND_V3_SLOT, abi.encode(foreignId)));
        assertFalse(reader.checkReaderData(protector, SECOND_V3_SLOT, abi.encode(type(uint128).max)));
        vm.expectRevert(bytes("E_43"));
        _runBatch(_activation(readerIndex, SECOND_V3_SLOT, abi.encode(foreignId)));
    }

    function test_CheckReaderData_MalformedPayloadRejected() external view {
        assertFalse(reader.checkReaderData(protector, SECOND_V3_SLOT, abi.encodePacked(bytes31(0))));
        assertFalse(reader.checkReaderData(protector, SECOND_V3_SLOT, abi.encode(tokenId, uint256(0))));
    }

    function test_CheckReaderData_SameIdInAnotherActiveSlotRejected() external {
        uint256 secondId = _mintPosition(WETH, USDC, FEE, tickLower, tickUpper, 0.01 ether, 30e6);
        _runBatch(_activation(readerIndex, THIRD_V3_SLOT, hex"00"));
        _runBatch(_activation(readerIndex, FOURTH_V3_SLOT + 1, abi.encode(secondId)));
        _runBatch(_activation(readerIndex, FOURTH_V3_SLOT + 1, abi.encode(secondId)));

        assertFalse(reader.checkReaderData(protector, SECOND_V3_SLOT, abi.encode(secondId)));
        assertFalse(reader.checkReaderData(protector, SECOND_V3_SLOT, abi.encode(tokenId)));
        vm.expectRevert(bytes("E_43"));
        _runBatch(_activation(readerIndex, SECOND_V3_SLOT, abi.encode(secondId)));
    }

    function test_GetTokenBalances_UnboundOrEmptySlotReportsNothing() external {
        _runBatch(_activation(readerIndex, SECOND_V3_SLOT, abi.encode(uint256(0))));
        _runBatch(_activation(readerIndex, THIRD_V3_SLOT, hex"00"));

        (IERC20Extended[] memory tokens,,) =
            reader.getTokenBalances(protector, bytes32((uint256(1) << SECOND_V3_SLOT) | (uint256(1) << THIRD_V3_SLOT)));

        assertEq(tokens.length, 0);
    }

    function test_GetTokenBalances_PrincipalAtOraclePrice() external view {
        (,,,,,,, uint128 liquidity,,,,) = npm.positions(tokenId);
        (uint256 principal0, uint256 principal1) = _expectedPrincipal(WETH, USDC, tickLower, tickUpper, liquidity);

        assertEq(_reportedAmount(WETH), principal0);
        assertEq(_reportedAmount(USDC), principal1);
    }

    function test_GetTokenBalances_PositionOutsideOraclePriceIsOneToken() external {
        (, int24 currentTick,,,,,) = IUniswapV3Pool(WETH_USDC_100_POOL).slot0();
        _mockPosition(tokenId, 100, -190_000, -189_000, 1e18, 0, 0, 0, 0);
        _mockPoolFeeState(WETH_USDC_100_POOL, -190_000, -189_000, currentTick, 0, 0, 0);
        (uint256 below0, uint256 below1) = _expectedPrincipal(WETH, USDC, -190_000, -189_000, 1e18);

        assertGt(below0, 0);
        assertEq(below1, 0);
        assertEq(_reportedAmount(WETH), below0);
        assertEq(_reportedAmount(USDC), 0);

        _mockPosition(tokenId, 100, -210_000, -205_000, 1e18, 0, 0, 0, 0);
        _mockPoolFeeState(WETH_USDC_100_POOL, -210_000, -205_000, currentTick, 0, 0, 0);
        (uint256 above0, uint256 above1) = _expectedPrincipal(WETH, USDC, -210_000, -205_000, 1e18);

        assertEq(above0, 0);
        assertGt(above1, 0);
        assertEq(_reportedAmount(WETH), 0);
        assertEq(_reportedAmount(USDC), above1);
    }

    function test_GetTokenBalances_ExtremeTicksMatchProtocolMath() external {
        (, int24 currentTick,,,,,) = IUniswapV3Pool(WETH_USDC_100_POOL).slot0();
        int24[2][4] memory ranges = [
            [int24(-524_287), int24(524_288)],
            [V4TickMath.MIN_TICK, V4TickMath.MAX_TICK],
            [int24(-198_900), int24(0)],
            [int24(-262_143), int24(-131_072)]
        ];
        for (uint256 i; i < ranges.length; i++) {
            _mockPosition(tokenId, 100, ranges[i][0], ranges[i][1], 1e15, 0, 0, 0, 0);
            _mockPoolFeeState(WETH_USDC_100_POOL, ranges[i][0], ranges[i][1], currentTick, 0, 0, 0);
            (uint256 expected0, uint256 expected1) = _expectedPrincipal(WETH, USDC, ranges[i][0], ranges[i][1], 1e15);

            assertEq(_reportedAmount(WETH), expected0);
            assertEq(_reportedAmount(USDC), expected1);
        }
    }

    function test_GetTokenBalances_FeeGrowthWrapsAroundInEveryTickRegime() external {
        uint128 liquidity = 1 << 64;
        uint256 delta0 = 3e15 << 64;
        uint256 delta1 = 4e9 << 64;
        int24[3] memory currentTicks = [tickLower - 10, tickLower + 10, tickUpper + 10];
        (uint256 principal0, uint256 principal1) = _expectedPrincipal(WETH, USDC, tickLower, tickUpper, liquidity);

        for (uint256 i; i < currentTicks.length; i++) {
            // outside values that make fee growth inside wrap below zero in each regime, and its last value too
            uint256 lowerOutside = i == 2 ? type(uint256).max - 5e30 : 1e30;
            uint256 upperOutside = i == 2 ? 1e30 : type(uint256).max - 5e30;
            uint256 global = 1e30;
            uint256 inside;
            unchecked {
                inside = i == 0
                    ? lowerOutside - upperOutside
                    : i == 1 ? global - lowerOutside - upperOutside : upperOutside - lowerOutside;
            }
            _mockPoolFeeState(
                WETH_USDC_500_POOL, tickLower, tickUpper, currentTicks[i], lowerOutside, upperOutside, global
            );
            unchecked {
                _mockPosition(tokenId, FEE, tickLower, tickUpper, liquidity, inside - delta0, inside - delta1, 7, 9);
            }

            assertEq(_reportedAmount(WETH), principal0 + 3e15 + 7);
            assertEq(_reportedAmount(USDC), principal1 + 4e9 + 9);
        }
    }

    function test_GetTokenBalances_OwedTokensAfterDecreaseAreReported() external {
        (,,,,,,, uint128 liquidity,,,,) = npm.positions(tokenId);
        int256 balanceBefore = protector.getMainTokenTotalBalance();

        _runBatch(_slotAction(UNISWAP_V3_SLOT, _decreaseCall(tokenId, liquidity)));

        (,,,,,,, uint128 liquidityAfter,,, uint128 owed0, uint128 owed1) = npm.positions(tokenId);
        assertEq(liquidityAfter, 0);
        assertEq(_reportedAmount(WETH), owed0);
        assertEq(_reportedAmount(USDC), owed1);
        assertApproxEqRel(protector.getMainTokenTotalBalance(), balanceBefore, 0.005e18);

        _runBatch(_slotAction(UNISWAP_V3_SLOT, _collectCall(tokenId, address(protector))));

        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, bytes32(uint256(1) << UNISWAP_V3_SLOT));
        assertEq(tokens.length, 0);
    }

    function test_GetTokenBalances_BurnedPositionReportsNothing() external {
        (,,,,,,, uint128 liquidity,,,,) = npm.positions(tokenId);
        ProtocolAction[] memory exit = new ProtocolAction[](3);
        exit[0] = _slotAction(UNISWAP_V3_SLOT, _decreaseCall(tokenId, liquidity));
        exit[1] = _slotAction(UNISWAP_V3_SLOT, _collectCall(tokenId, address(protector)));
        exit[2] = _slotAction(UNISWAP_V3_SLOT, abi.encodeCall(INonfungiblePositionManager.burn, (tokenId)));
        vm.prank(PILOT);
        protector.performMultipleActions(exit, new bytes(0));

        vm.expectRevert(bytes("ERC721: owner query for nonexistent token"));
        npm.ownerOf(tokenId);
        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, bytes32(uint256(1) << UNISWAP_V3_SLOT));
        assertEq(tokens.length, 0);
    }

    function test_GetTokenBalances_PositionWithUnaccountedTokenReportsNothing() external {
        uint256 wethArbId = _mintPosition(WETH, ARB, FEE, -887270, 887270, 0.01 ether, 10e18);
        uint256 arbUsdcId = _mintPosition(ARB, USDC, FEE, -887270, 887270, 10e18, 10e6);
        int256 balanceBefore = protector.getMainTokenTotalBalance();
        _runBatch(_activation(readerIndex, SECOND_V3_SLOT, abi.encode(wethArbId)));
        _runBatch(_activation(readerIndex, THIRD_V3_SLOT, abi.encode(arbUsdcId)));

        (IERC20Extended[] memory tokens,,) =
            reader.getTokenBalances(protector, bytes32((uint256(1) << SECOND_V3_SLOT) | (uint256(1) << THIRD_V3_SLOT)));

        assertEq(tokens.length, 0);
        assertEq(protector.getMainTokenTotalBalance(), balanceBefore);
    }

    /// @dev Position minted by an outsider straight to the protector.
    function _mintPosition(
        address token0,
        address token1,
        uint24 fee,
        int24 lower,
        int24 upper,
        uint256 amount0,
        uint256 amount1
    ) internal returns (uint256 id) {
        deal(token0, MINTER, amount0);
        deal(token1, MINTER, amount1);
        vm.startPrank(MINTER);
        IERC20Extended(token0).approve(UNISWAP_V3_NFPM, amount0);
        IERC20Extended(token1).approve(UNISWAP_V3_NFPM, amount1);
        (id,,,) = npm.mint(
            INonfungiblePositionManager.MintParams({
                token0: token0,
                token1: token1,
                fee: fee,
                tickLower: lower,
                tickUpper: upper,
                amount0Desired: amount0,
                amount1Desired: amount1,
                amount0Min: 0,
                amount1Min: 0,
                recipient: address(protector),
                deadline: block.timestamp
            })
        );
        vm.stopPrank();
    }

    function _generateFees() internal {
        deal(WETH, address(swapper), 30 ether);
        swapper.swap(IUniswapV3Pool(WETH_USDC_500_POOL), true, 30 ether);
        swapper.swap(IUniswapV3Pool(WETH_USDC_500_POOL), false, IERC20Extended(USDC).balanceOf(address(swapper)));
    }

    function _mockPosition(
        uint256 id,
        uint24 fee,
        int24 lower,
        int24 upper,
        uint128 liquidity,
        uint256 feeGrowthInside0Last,
        uint256 feeGrowthInside1Last,
        uint128 owed0,
        uint128 owed1
    ) internal {
        vm.mockCall(
            UNISWAP_V3_NFPM,
            abi.encodeCall(INonfungiblePositionManager.positions, (id)),
            abi.encode(
                uint96(0),
                address(0),
                WETH,
                USDC,
                fee,
                lower,
                upper,
                liquidity,
                feeGrowthInside0Last,
                feeGrowthInside1Last,
                owed0,
                owed1
            )
        );
    }

    /// @dev Fee state of a pool around the position ticks; the same outside values for both tokens.
    function _mockPoolFeeState(
        address pool,
        int24 lower,
        int24 upper,
        int24 currentTick,
        uint256 lowerOutside,
        uint256 upperOutside,
        uint256 global
    ) internal {
        vm.mockCall(
            pool,
            abi.encodeCall(IUniswapV3PoolState.slot0, ()),
            abi.encode(
                V4TickMath.getSqrtPriceAtTick(currentTick), currentTick, uint16(0), uint16(1), uint16(1), uint8(0), true
            )
        );
        vm.mockCall(
            pool,
            abi.encodeCall(IUniswapV3PoolState.ticks, (lower)),
            abi.encode(uint128(1), int128(1), lowerOutside, lowerOutside, int56(0), uint160(0), uint32(0), true)
        );
        vm.mockCall(
            pool,
            abi.encodeCall(IUniswapV3PoolState.ticks, (upper)),
            abi.encode(uint128(1), int128(-1), upperOutside, upperOutside, int56(0), uint160(0), uint32(0), true)
        );
        vm.mockCall(pool, abi.encodeCall(IUniswapV3PoolState.feeGrowthGlobal0X128, ()), abi.encode(global));
        vm.mockCall(pool, abi.encodeCall(IUniswapV3PoolState.feeGrowthGlobal1X128, ()), abi.encode(global));
    }

    function _mintCall(address token0, address token1, address recipient) internal view returns (bytes memory) {
        return abi.encodeCall(
            INonfungiblePositionManager.mint,
            (INonfungiblePositionManager.MintParams({
                    token0: token0,
                    token1: token1,
                    fee: FEE,
                    tickLower: tickLower,
                    tickUpper: tickUpper,
                    amount0Desired: 0.1 ether,
                    amount1Desired: 200e6,
                    amount0Min: 0,
                    amount1Min: 0,
                    recipient: recipient,
                    deadline: block.timestamp
                }))
        );
    }

    function _increaseCall(uint256 id) internal view returns (bytes memory) {
        return abi.encodeCall(
            INonfungiblePositionManager.increaseLiquidity,
            (INonfungiblePositionManager.IncreaseLiquidityParams({
                    tokenId: id,
                    amount0Desired: 0.1 ether,
                    amount1Desired: 200e6,
                    amount0Min: 0,
                    amount1Min: 0,
                    deadline: block.timestamp
                }))
        );
    }

    function _decreaseCall(uint256 id, uint128 liquidity) internal view returns (bytes memory) {
        return abi.encodeCall(
            INonfungiblePositionManager.decreaseLiquidity,
            (INonfungiblePositionManager.DecreaseLiquidityParams({
                    tokenId: id, liquidity: liquidity, amount0Min: 0, amount1Min: 0, deadline: block.timestamp
                }))
        );
    }

    function _collectCall(uint256 id, address recipient) internal pure returns (bytes memory) {
        return abi.encodeCall(
            INonfungiblePositionManager.collect,
            (INonfungiblePositionManager.CollectParams({
                    tokenId: id, recipient: recipient, amount0Max: type(uint128).max, amount1Max: type(uint128).max
                }))
        );
    }
}
