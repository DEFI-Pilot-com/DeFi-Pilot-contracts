// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, Config, ProtectorExtension, ProtectorV2, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath as V4TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {IAllowanceTransfer} from "@uniswap/v4-periphery/lib/permit2/src/interfaces/IAllowanceTransfer.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {DexForkTestBase} from "./DexForkTestBase.sol";

contract UniswapV4PoolSwapper {
    IPoolManager internal immutable poolManager;

    constructor(IPoolManager manager) {
        poolManager = manager;
    }

    function swap(PoolKey memory key, bool zeroForOne, uint256 amountIn) external {
        poolManager.unlock(abi.encode(key, zeroForOne, amountIn));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        (PoolKey memory key, bool zeroForOne, uint256 amountIn) = abi.decode(data, (PoolKey, bool, uint256));
        BalanceDelta delta = poolManager.swap(
            key,
            IPoolManager.SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(amountIn),
                sqrtPriceLimitX96: zeroForOne ? V4TickMath.MIN_SQRT_PRICE + 1 : V4TickMath.MAX_SQRT_PRICE - 1
            }),
            ""
        );
        Currency paid = zeroForOne ? key.currency0 : key.currency1;
        Currency received = zeroForOne ? key.currency1 : key.currency0;
        int128 paidDelta = zeroForOne ? delta.amount0() : delta.amount1();
        int128 receivedDelta = zeroForOne ? delta.amount1() : delta.amount0();
        poolManager.sync(paid);
        IERC20Extended(Currency.unwrap(paid)).transfer(address(poolManager), uint128(-paidDelta));
        poolManager.settle();
        poolManager.take(received, address(this), uint128(receivedDelta));
        return "";
    }
}

/// @notice UniswapV4PoolLibrary through ProdReader1 on an Arbitrum fork: slot 109 is bound to a WETH/USDC 0.3% position
///         held by the protector, minted around the pool price.
contract UniswapV4PoolLibraryTest is DexForkTestBase {
    using StateLibrary for IPoolManager;

    uint24 internal constant FEE = 3000;
    int24 internal constant TICK_SPACING = 60;
    uint8 internal constant SECOND_V4_SLOT = UNISWAP_V4_SLOT + 1;
    uint8 internal constant THIRD_V4_SLOT = UNISWAP_V4_SLOT + 2;
    uint8 internal constant FOURTH_V4_SLOT = UNISWAP_V4_SLOT + 3;
    address internal constant FLAGLESS_HOOK = address(uint160(1) << 159);

    IPositionManager internal positionManager;
    IPoolManager internal poolManager;
    UniswapV4PoolSwapper internal swapper;
    PoolKey internal wethUsdcKey;
    PoolKey internal ethUsdcKey;
    uint256 internal tokenId;
    int24 internal tickLower;
    int24 internal tickUpper;

    function setUp() public override {
        super.setUp();
        positionManager = IPositionManager(UNISWAP_V4_POSITION_MANAGER);
        poolManager = IPoolManager(UNISWAP_V4_POOL_MANAGER);
        swapper = new UniswapV4PoolSwapper(poolManager);
        wethUsdcKey = PoolKey(Currency.wrap(WETH), Currency.wrap(USDC), FEE, TICK_SPACING, IHooks(address(0)));
        ethUsdcKey = PoolKey(Currency.wrap(address(0)), Currency.wrap(USDC), FEE, TICK_SPACING, IHooks(address(0)));

        (, int24 currentTick,,) = poolManager.getSlot0(_poolId(wethUsdcKey));
        tickLower = (currentTick / TICK_SPACING - 10) * TICK_SPACING;
        tickUpper = (currentTick / TICK_SPACING + 10) * TICK_SPACING;
        tokenId = _mintPosition(wethUsdcKey, tickLower, tickUpper, 2 ether, 5_000e6);
        _runBatch(_activation(readerIndex, UNISWAP_V4_SLOT, abi.encode(tokenId)));
    }

    function test_GetActionTypeBySelector_ModifyLiquiditiesGoesToCalldataCheck() external view {
        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, UNISWAP_V4_SLOT, IPositionManager.modifyLiquidities.selector);

        assertEq(uint8(actionType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(callee, address(0));
        assertEq(receiver, address(0));
    }

    function test_GetActionTypeBySelector_OtherPositionManagerCallsNotAllowed() external view {
        bytes4[4] memory selectors = [
            IPositionManager.modifyLiquiditiesWithoutUnlock.selector,
            bytes4(keccak256("multicall(bytes[])")),
            IERC721.transferFrom.selector,
            IERC721.approve.selector
        ];
        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeBySelector(protector, UNISWAP_V4_SLOT, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
            assertEq(callee, address(0));
            assertEq(receiver, address(0));
        }
    }

    function test_GetActionTypeByCalldata_OtherSelectorOrSlotWithoutDataNotAllowed() external {
        _runBatch(_activation(readerIndex, SECOND_V4_SLOT, hex"00"));
        bytes memory mint = _modifyLiquidities(Actions.MINT_POSITION, _mintParams(wethUsdcKey, address(protector)));

        _assertNotAllowed(SECOND_V4_SLOT, mint);
        _assertNotAllowed(
            UNISWAP_V4_SLOT, abi.encodeCall(IPositionManager.modifyLiquiditiesWithoutUnlock, (hex"02", new bytes[](1)))
        );
        vm.expectRevert(bytes("E_41"));
        _runBatch(_slotAction(SECOND_V4_SLOT, mint));
    }

    function test_GetActionTypeByCalldata_ActionsAndParamsOfDifferentLengthNotAllowed() external view {
        bytes[] memory params = new bytes[](1);
        params[0] = abi.encode(wethUsdcKey.currency0, wethUsdcKey.currency1);

        _assertNotAllowed(
            UNISWAP_V4_SLOT,
            abi.encodeCall(
                IPositionManager.modifyLiquidities,
                (abi.encode(abi.encodePacked(uint8(Actions.SETTLE_PAIR), uint8(Actions.SETTLE_PAIR)), params), 0)
            )
        );
    }

    function test_GetActionTypeByCalldata_MintToProtectorAllowed() external {
        _runBatch(_activation(readerIndex, SECOND_V4_SLOT, abi.encode(uint256(0))));
        bytes[] memory params = new bytes[](3);
        params[0] = _mintParams(ethUsdcKey, address(protector));
        params[1] = abi.encode(ethUsdcKey.currency0, ethUsdcKey.currency1);
        params[2] = abi.encode(ethUsdcKey.currency0, address(protector));
        bytes memory nativeMint = abi.encodeCall(
            IPositionManager.modifyLiquidities,
            (
                abi.encode(
                    abi.encodePacked(uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR), uint8(Actions.SWEEP)),
                    params
                ),
                block.timestamp
            )
        );

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            SECOND_V4_SLOT,
            _modifyLiquidities(Actions.MINT_POSITION, _mintParams(wethUsdcKey, address(protector)))
        );
        (ActionType nativeType,,) = reader.getActionTypeByCalldata(protector, SECOND_V4_SLOT, nativeMint);

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(callee, UNISWAP_V4_POSITION_MANAGER);
        assertEq(receiver, PERMIT2);
        assertEq(uint8(nativeType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    /// @dev M11, fixed in master: a native currency of a V4 pool is accounted as the chain's wrapped native
    ///      (Config.native_wrapper), not as the WETH entry that bridges ETH feeds. A Polygon-like basket: a WPOL native
    ///      wrapper, USDC, and WETH kept as a synthetic price-only entry; a native/USDC mint is allowed only if the
    ///      native leg is read as WPOL.
    function test_GetActionTypeByCalldata_NativeMintAccountedAsNativeWrapperNotWeth() external {
        MockToken wpol = new MockToken("Wrapped POL", "WPOL", 18, false);
        Config memory config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        TokenConfig[] memory tokens = new TokenConfig[](3);
        tokens[0] = config.tokens[0];
        tokens[1] = config.tokens[1];
        tokens[0].heartbeat_minutes = type(uint16).max;
        tokens[1].heartbeat_minutes = type(uint16).max;
        if (address(tokens[0].token) == WETH) tokens[0].is_synthetic = true;
        if (address(tokens[1].token) == WETH) tokens[1].is_synthetic = true;
        tokens[2] = TokenConfig({
            token: IERC20Extended(address(wpol)),
            token_decimals: 18,
            price_feed: IChainlinkAggregator(address(new MockPriceFeed(0.2e8, 8))),
            heartbeat_minutes: type(uint16).max,
            feed_decimals: 8,
            is_usd_denominated: true,
            is_synthetic: false
        });
        for (uint256 i = 1; i < tokens.length; i++) {
            for (uint256 j = i; j > 0 && address(tokens[j].token) < address(tokens[j - 1].token); j--) {
                (tokens[j], tokens[j - 1]) = (tokens[j - 1], tokens[j]);
            }
        }
        config.tokens = tokens;
        config.main_token = IERC20Extended(USDC);
        config.native_wrapper = IERC20Extended(address(wpol));
        config.weth = IERC20Extended(WETH);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.aux_reader_index = 0;
        config.action_lock_seconds = 1;
        ProtectorV2 polygonProtector = new ProtectorV2(config);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(polygonProtector))).toggleActiveState("");
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activation(0, SECOND_V4_SLOT, abi.encode(uint256(0)));
        vm.prank(PILOT);
        polygonProtector.performMultipleActions(actions, "");

        bytes[] memory params = new bytes[](3);
        params[0] = _mintParams(ethUsdcKey, address(polygonProtector));
        params[1] = abi.encode(ethUsdcKey.currency0, ethUsdcKey.currency1);
        params[2] = abi.encode(ethUsdcKey.currency0, address(polygonProtector));
        bytes memory nativeMint = abi.encodeCall(
            IPositionManager.modifyLiquidities,
            (
                abi.encode(
                    abi.encodePacked(uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR), uint8(Actions.SWEEP)),
                    params
                ),
                block.timestamp
            )
        );

        (ActionType nativeType,,) = reader.getActionTypeByCalldata(polygonProtector, SECOND_V4_SLOT, nativeMint);
        (ActionType wethType,,) = reader.getActionTypeByCalldata(
            polygonProtector,
            SECOND_V4_SLOT,
            _modifyLiquidities(Actions.MINT_POSITION, _mintParams(wethUsdcKey, address(polygonProtector)))
        );

        assertEq(uint8(nativeType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT), "POL read as WPOL");
        assertEq(uint8(wethType), uint8(ActionType.NOT_ALLOWED), "the synthetic WETH entry is not accounted");
    }

    function test_GetActionTypeByCalldata_MintOutsideTheRulesNotAllowed() external view {
        PoolKey memory hooked =
            PoolKey(wethUsdcKey.currency0, wethUsdcKey.currency1, FEE, TICK_SPACING, IHooks(FLAGLESS_HOOK));
        PoolKey memory unaccounted0 =
            PoolKey(Currency.wrap(ARB), Currency.wrap(USDC), FEE, TICK_SPACING, IHooks(address(0)));
        PoolKey memory unaccounted1 =
            PoolKey(Currency.wrap(WETH), Currency.wrap(ARB), FEE, TICK_SPACING, IHooks(address(0)));
        PoolKey memory unsorted =
            PoolKey(Currency.wrap(USDC), Currency.wrap(WETH), FEE, TICK_SPACING, IHooks(address(0)));

        _assertNotAllowed(UNISWAP_V4_SLOT, _modifyLiquidities(Actions.MINT_POSITION, abi.encode(uint256(1))));
        _assertNotAllowed(
            UNISWAP_V4_SLOT, _modifyLiquidities(Actions.MINT_POSITION, _mintParams(hooked, address(protector)))
        );
        _assertNotAllowed(
            UNISWAP_V4_SLOT, _modifyLiquidities(Actions.MINT_POSITION, _mintParams(wethUsdcKey, OUTSIDER))
        );
        _assertNotAllowed(
            UNISWAP_V4_SLOT, _modifyLiquidities(Actions.MINT_POSITION, _mintParams(wethUsdcKey, address(1)))
        );
        _assertNotAllowed(
            UNISWAP_V4_SLOT, _modifyLiquidities(Actions.MINT_POSITION, _mintParams(unaccounted0, address(protector)))
        );
        _assertNotAllowed(
            UNISWAP_V4_SLOT, _modifyLiquidities(Actions.MINT_POSITION, _mintParams(unaccounted1, address(protector)))
        );
        _assertNotAllowed(
            UNISWAP_V4_SLOT, _modifyLiquidities(Actions.MINT_POSITION, _mintParams(unsorted, address(protector)))
        );
    }

    function test_GetActionTypeByCalldata_LiquidityActionsOfSlotPositionAllowed() external view {
        uint8[3] memory liquidityActions =
            [uint8(Actions.INCREASE_LIQUIDITY), uint8(Actions.DECREASE_LIQUIDITY), uint8(Actions.BURN_POSITION)];
        for (uint256 i; i < liquidityActions.length; i++) {
            (ActionType actionType, address callee, address receiver) = reader.getActionTypeByCalldata(
                protector, UNISWAP_V4_SLOT, _modifyLiquidities(liquidityActions[i], _liquidityParams(tokenId, 1))
            );
            assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
            assertEq(callee, UNISWAP_V4_POSITION_MANAGER);
            assertEq(receiver, PERMIT2);
        }
    }

    function test_GetActionTypeByCalldata_LiquidityActionsOfOtherOrNoTokenIdNotAllowed() external {
        _runBatch(_activation(readerIndex, SECOND_V4_SLOT, abi.encode(uint256(0))));
        uint8[3] memory liquidityActions =
            [uint8(Actions.INCREASE_LIQUIDITY), uint8(Actions.DECREASE_LIQUIDITY), uint8(Actions.BURN_POSITION)];
        for (uint256 i; i < liquidityActions.length; i++) {
            _assertNotAllowed(
                UNISWAP_V4_SLOT, _modifyLiquidities(liquidityActions[i], _liquidityParams(tokenId + 1, 1))
            );
            _assertNotAllowed(SECOND_V4_SLOT, _modifyLiquidities(liquidityActions[i], _liquidityParams(0, 1)));
            _assertNotAllowed(UNISWAP_V4_SLOT, _modifyLiquidities(liquidityActions[i], hex"01"));
        }
    }

    function test_GetActionTypeByCalldata_PoolNoLongerAccountedAllowsOnlyExit() external {
        uint256 auxId = _mintAuxPosition();
        _runBatch(_activation(readerIndex, SECOND_V4_SLOT, abi.encode(auxId)));

        _runEmergencyBatch(_activation(auxReaderIndex, AUX_INDEX, ""));

        _assertNotAllowed(SECOND_V4_SLOT, _modifyLiquidities(Actions.INCREASE_LIQUIDITY, _liquidityParams(auxId, 1)));
        (ActionType decreaseType,,) = reader.getActionTypeByCalldata(
            protector, SECOND_V4_SLOT, _modifyLiquidities(Actions.DECREASE_LIQUIDITY, _liquidityParams(auxId, 1))
        );
        assertEq(uint8(decreaseType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    function test_GetActionTypeByCalldata_FailingPoolLookupLeavesExitOpen() external {
        vm.mockCallRevert(
            UNISWAP_V4_POSITION_MANAGER, abi.encodeWithSelector(IPositionManager.getPoolAndPositionInfo.selector), ""
        );

        (ActionType decreaseType,,) = reader.getActionTypeByCalldata(
            protector, UNISWAP_V4_SLOT, _modifyLiquidities(Actions.DECREASE_LIQUIDITY, _liquidityParams(tokenId, 1))
        );
        (ActionType burnType,,) = reader.getActionTypeByCalldata(
            protector, UNISWAP_V4_SLOT, _modifyLiquidities(Actions.BURN_POSITION, _liquidityParams(tokenId, 0))
        );

        assertEq(uint8(decreaseType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(uint8(burnType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    function test_GetActionTypeByCalldata_FailingPoolLookupRefusesIncrease() external {
        vm.mockCallRevert(
            UNISWAP_V4_POSITION_MANAGER, abi.encodeWithSelector(IPositionManager.getPoolAndPositionInfo.selector), ""
        );

        bytes memory increase = _modifyLiquidities(Actions.INCREASE_LIQUIDITY, _liquidityParams(tokenId, 1));
        _assertNotAllowed(UNISWAP_V4_SLOT, increase);
    }

    function test_GetActionTypeByCalldata_TakePairAndSweepOnlyToProtector() external view {
        bytes memory takeToProtector = abi.encode(wethUsdcKey.currency0, wethUsdcKey.currency1, address(protector));
        bytes memory sweepToProtector = abi.encode(wethUsdcKey.currency0, address(protector));
        (ActionType takeType,,) = reader.getActionTypeByCalldata(
            protector, UNISWAP_V4_SLOT, _modifyLiquidities(Actions.TAKE_PAIR, takeToProtector)
        );
        (ActionType sweepType,,) = reader.getActionTypeByCalldata(
            protector, UNISWAP_V4_SLOT, _modifyLiquidities(Actions.SWEEP, sweepToProtector)
        );

        assertEq(uint8(takeType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(uint8(sweepType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        _assertNotAllowed(
            UNISWAP_V4_SLOT,
            _modifyLiquidities(Actions.TAKE_PAIR, abi.encode(wethUsdcKey.currency0, wethUsdcKey.currency1, OUTSIDER))
        );
        _assertNotAllowed(
            UNISWAP_V4_SLOT,
            _modifyLiquidities(Actions.TAKE_PAIR, abi.encode(wethUsdcKey.currency0, wethUsdcKey.currency1, address(2)))
        );
        _assertNotAllowed(
            UNISWAP_V4_SLOT,
            _modifyLiquidities(Actions.TAKE_PAIR, abi.encode(wethUsdcKey.currency0, wethUsdcKey.currency1))
        );
        _assertNotAllowed(
            UNISWAP_V4_SLOT, _modifyLiquidities(Actions.SWEEP, abi.encode(wethUsdcKey.currency0, OUTSIDER))
        );
        _assertNotAllowed(UNISWAP_V4_SLOT, _modifyLiquidities(Actions.SWEEP, abi.encode(wethUsdcKey.currency0)));
    }

    function test_GetActionTypeByCalldata_OtherPositionManagerActionsNotAllowed() external view {
        uint8[9] memory otherActions = [
            uint8(Actions.INCREASE_LIQUIDITY_FROM_DELTAS),
            uint8(Actions.MINT_POSITION_FROM_DELTAS),
            uint8(Actions.SETTLE),
            uint8(Actions.TAKE),
            uint8(Actions.CLOSE_CURRENCY),
            uint8(Actions.CLEAR_OR_TAKE),
            uint8(Actions.WRAP),
            uint8(Actions.UNWRAP),
            uint8(Actions.SWAP_EXACT_IN_SINGLE)
        ];
        bytes memory takeToProtector = abi.encode(wethUsdcKey.currency0, address(protector), uint256(0));
        for (uint256 i; i < otherActions.length; i++) {
            _assertNotAllowed(UNISWAP_V4_SLOT, _modifyLiquidities(otherActions[i], takeToProtector));
        }
    }

    function test_PerformMultipleActions_DecreaseByZeroPaysReportedFees() external {
        _generateFees();
        uint128 liquidity = positionManager.getPositionLiquidity(tokenId);
        (uint256 principal0, uint256 principal1) = _expectedPrincipal(WETH, USDC, tickLower, tickUpper, liquidity);
        uint256 reportedWeth = _reportedAmount(WETH);
        uint256 reportedUsdc = _reportedAmount(USDC);
        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));

        _runBatch(_slotAction(UNISWAP_V4_SLOT, _decreaseAndTakeCall(wethUsdcKey, tokenId, 0)));

        uint256 collectedWeth = IERC20Extended(WETH).balanceOf(address(protector)) - wethBefore;
        uint256 collectedUsdc = IERC20Extended(USDC).balanceOf(address(protector)) - usdcBefore;
        assertGt(collectedWeth, 0);
        assertGt(collectedUsdc, 0);
        assertEq(reportedWeth, principal0 + collectedWeth);
        assertEq(reportedUsdc, principal1 + collectedUsdc);
        assertEq(_reportedAmount(WETH), principal0);
        assertEq(_reportedAmount(USDC), principal1);
    }

    function test_PerformMultipleActions_FullDecreaseWithTakePaysReportedValue() external {
        _generateFees();
        uint256 reportedValue = _usdValue(WETH, _reportedAmount(WETH)) + _usdValue(USDC, _reportedAmount(USDC));
        uint256 walletValueBefore = _walletValue();
        int256 balanceBefore = protector.getMainTokenTotalBalance();
        uint128 liquidity = positionManager.getPositionLiquidity(tokenId);

        _runBatch(_slotAction(UNISWAP_V4_SLOT, _decreaseAndTakeCall(wethUsdcKey, tokenId, liquidity)));

        assertEq(positionManager.getPositionLiquidity(tokenId), 0);
        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, bytes32(uint256(1) << UNISWAP_V4_SLOT));
        assertEq(tokens.length, 0);
        assertApproxEqRel(_walletValue() - walletValueBefore, reportedValue, 0.005e18);
        assertApproxEqRel(protector.getMainTokenTotalBalance(), balanceBefore, 0.005e18);
    }

    function test_PerformMultipleActions_BurnOfEmptiedPositionClosesIt() external {
        uint128 liquidity = positionManager.getPositionLiquidity(tokenId);
        _runBatch(_slotAction(UNISWAP_V4_SLOT, _decreaseAndTakeCall(wethUsdcKey, tokenId, liquidity)));
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(tokenId, uint128(0), uint128(0), new bytes(0));
        params[1] = abi.encode(wethUsdcKey.currency0, wethUsdcKey.currency1, address(protector));
        bytes memory burnAndTake = abi.encodeCall(
            IPositionManager.modifyLiquidities,
            (
                abi.encode(abi.encodePacked(uint8(Actions.BURN_POSITION), uint8(Actions.TAKE_PAIR)), params),
                block.timestamp
            )
        );

        _runBatch(_slotAction(UNISWAP_V4_SLOT, burnAndTake));

        vm.expectRevert(bytes("NOT_MINTED"));
        IERC721(UNISWAP_V4_POSITION_MANAGER).ownerOf(tokenId);
        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, bytes32(uint256(1) << UNISWAP_V4_SLOT));
        assertEq(tokens.length, 0);
        bytes memory increase = _modifyLiquidities(Actions.INCREASE_LIQUIDITY, _liquidityParams(tokenId, 1));
        _assertNotAllowed(UNISWAP_V4_SLOT, increase);
    }

    function test_PerformMultipleActions_NativeLegReturnsAsEtherCountedAsWeth() external {
        (, int24 currentTick,,) = poolManager.getSlot0(_poolId(ethUsdcKey));
        int24 lower = (currentTick / TICK_SPACING - 10) * TICK_SPACING;
        int24 upper = (currentTick / TICK_SPACING + 10) * TICK_SPACING;
        uint256 nativeId = _mintPosition(ethUsdcKey, lower, upper, 1 ether, 2_500e6);
        _runBatch(_activation(readerIndex, SECOND_V4_SLOT, abi.encode(nativeId)));
        uint128 liquidity = positionManager.getPositionLiquidity(nativeId);
        (uint256 expectedWeth, uint256 expectedUsdc) = _expectedPrincipal(WETH, USDC, lower, upper, liquidity);
        uint256 positionWeth = _reportedAmountOfSlot(SECOND_V4_SLOT, WETH);
        int256 balanceBefore = protector.getMainTokenTotalBalance();
        (uint160 poolSqrtPrice,,,) = poolManager.getSlot0(_poolId(ethUsdcKey));
        uint256 exitEth =
            SqrtPriceMath.getAmount0Delta(poolSqrtPrice, V4TickMath.getSqrtPriceAtTick(upper), liquidity, false);
        uint256 ethBefore = address(protector).balance;

        assertEq(positionWeth, expectedWeth);
        assertEq(_reportedAmountOfSlot(SECOND_V4_SLOT, USDC), expectedUsdc);

        _runBatch(_slotAction(SECOND_V4_SLOT, _decreaseAndTakeCall(ethUsdcKey, nativeId, liquidity)));

        assertEq(address(protector).balance - ethBefore, exitEth, "ETH paid by the decrease");
        assertApproxEqRel(protector.getMainTokenTotalBalance(), balanceBefore, 0.005e18);
    }

    function test_CheckReaderData_UnboundIdAccepted() external view {
        assertTrue(reader.checkReaderData(protector, SECOND_V4_SLOT, abi.encode(uint256(0))));
    }

    function test_CheckReaderData_PositionNotHeldRejected() external {
        vm.prank(address(protector));
        IERC721(UNISWAP_V4_POSITION_MANAGER).transferFrom(address(protector), OUTSIDER, tokenId);

        assertFalse(reader.checkReaderData(protector, SECOND_V4_SLOT, abi.encode(tokenId)));
        assertFalse(reader.checkReaderData(protector, SECOND_V4_SLOT, abi.encode(type(uint128).max)));
        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, bytes32(uint256(1) << UNISWAP_V4_SLOT));
        assertEq(tokens.length, 0);
    }

    function test_CheckReaderData_FailingPoolLookupRejected() external {
        uint256 secondId = _mintPosition(wethUsdcKey, tickLower, tickUpper, 0.1 ether, 250e6);
        vm.mockCallRevert(
            UNISWAP_V4_POSITION_MANAGER, abi.encodeWithSelector(IPositionManager.getPoolAndPositionInfo.selector), ""
        );

        assertFalse(reader.checkReaderData(protector, SECOND_V4_SLOT, abi.encode(secondId)));
    }

    function test_CheckReaderData_PositionInHookedPoolRejected() external {
        PoolKey memory hooked = PoolKey(
            wethUsdcKey.currency0,
            wethUsdcKey.currency1,
            LPFeeLibrary.DYNAMIC_FEE_FLAG,
            TICK_SPACING,
            IHooks(FLAGLESS_HOOK)
        );
        (uint160 sqrtPriceX96,,,) = poolManager.getSlot0(_poolId(wethUsdcKey));
        poolManager.initialize(hooked, sqrtPriceX96);
        uint256 hookedId = _mintPosition(hooked, tickLower, tickUpper, 0.1 ether, 250e6);

        vm.expectRevert(bytes("E_43"));
        _runBatch(_activation(readerIndex, SECOND_V4_SLOT, abi.encode(hookedId)));
    }

    function test_CheckReaderData_PositionWithUnaccountedCurrencyRejected() external {
        PoolKey memory wethArb = PoolKey(Currency.wrap(WETH), Currency.wrap(ARB), 4242, 42, IHooks(address(0)));
        poolManager.initialize(wethArb, V4TickMath.getSqrtPriceAtTick(0));
        uint256 arbId = _mintPosition(wethArb, -4200, 4200, 0.1 ether, 0.1 ether);

        assertFalse(reader.checkReaderData(protector, SECOND_V4_SLOT, abi.encode(arbId)));
    }

    function test_CheckReaderData_SameIdInAnotherActiveSlotRejected() external {
        uint256 secondId = _mintPosition(wethUsdcKey, tickLower, tickUpper, 0.1 ether, 250e6);
        _runBatch(_activation(readerIndex, THIRD_V4_SLOT, hex"00"));
        _runBatch(_activation(readerIndex, FOURTH_V4_SLOT + 1, abi.encode(secondId)));
        _runBatch(_activation(readerIndex, FOURTH_V4_SLOT + 1, abi.encode(secondId)));

        assertFalse(reader.checkReaderData(protector, SECOND_V4_SLOT, abi.encode(secondId)));
        assertFalse(reader.checkReaderData(protector, SECOND_V4_SLOT, abi.encode(tokenId)));
        vm.expectRevert(bytes("E_43"));
        _runBatch(_activation(readerIndex, SECOND_V4_SLOT, abi.encode(secondId)));
    }

    function test_CheckReaderData_MalformedPayloadOrChainWithoutUniswapV4Rejected() external view {
        assertFalse(reader.checkReaderData(protector, SECOND_V4_SLOT, abi.encodePacked(bytes31(0))));
        assertFalse(reader.checkReaderData(protector, SECOND_V4_SLOT, abi.encode(tokenId, uint256(0))));
        assertFalse(bareReader.checkReaderData(protector, SECOND_V4_SLOT, abi.encode(uint256(0))));
    }

    function test_GetTokenBalances_UnboundOrEmptySlotReportsNothing() external {
        _runBatch(_activation(readerIndex, SECOND_V4_SLOT, abi.encode(uint256(0))));
        _runBatch(_activation(readerIndex, THIRD_V4_SLOT, hex"00"));

        (IERC20Extended[] memory tokens,,) =
            reader.getTokenBalances(protector, bytes32((uint256(1) << SECOND_V4_SLOT) | (uint256(1) << THIRD_V4_SLOT)));

        assertEq(tokens.length, 0);
    }

    function test_GetTokenBalances_PrincipalAtOraclePrice() external view {
        uint128 liquidity = positionManager.getPositionLiquidity(tokenId);
        (uint256 principal0, uint256 principal1) = _expectedPrincipal(WETH, USDC, tickLower, tickUpper, liquidity);

        assertEq(_reportedAmount(WETH), principal0);
        assertEq(_reportedAmount(USDC), principal1);
    }

    function _poolId(PoolKey memory key) internal pure returns (PoolId) {
        return PoolId.wrap(keccak256(abi.encode(key)));
    }

    function _reportedAmountOfSlot(uint8 slot, address token) internal view returns (uint256 amount) {
        (IERC20Extended[] memory tokens, uint256[] memory amounts,) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << slot));
        for (uint256 i; i < tokens.length; i++) {
            if (address(tokens[i]) == token) amount += amounts[i];
        }
    }

    function _walletValue() internal view returns (uint256) {
        return _usdValue(WETH, IERC20Extended(WETH).balanceOf(address(protector)) + address(protector).balance)
            + _usdValue(USDC, IERC20Extended(USDC).balanceOf(address(protector)));
    }

    /// @dev Position minted by an outsider straight to the protector; liquidity from the periphery's own math.
    function _mintPosition(PoolKey memory key, int24 lower, int24 upper, uint256 amount0, uint256 amount1)
        internal
        returns (uint256 id)
    {
        id = positionManager.nextTokenId();
        (uint160 sqrtPriceX96,,,) = poolManager.getSlot0(_poolId(key));
        uint128 liquidity = LiquidityAmounts.getLiquidityForAmounts(
            sqrtPriceX96, V4TickMath.getSqrtPriceAtTick(lower), V4TickMath.getSqrtPriceAtTick(upper), amount0, amount1
        );
        bool native = Currency.unwrap(key.currency0) == address(0);
        if (native) vm.deal(MINTER, amount0 * 2);
        else deal(Currency.unwrap(key.currency0), MINTER, amount0 * 2);
        deal(Currency.unwrap(key.currency1), MINTER, amount1 * 2);

        vm.startPrank(MINTER);
        address[2] memory tokens = [Currency.unwrap(key.currency0), Currency.unwrap(key.currency1)];
        for (uint256 i = native ? 1 : 0; i < 2; i++) {
            IERC20Extended(tokens[i]).approve(PERMIT2, type(uint256).max);
            IAllowanceTransfer(PERMIT2)
                .approve(tokens[i], UNISWAP_V4_POSITION_MANAGER, type(uint160).max, type(uint48).max);
        }
        bytes[] memory params = new bytes[](3);
        params[0] = abi.encode(
            key,
            lower,
            upper,
            uint256(liquidity),
            type(uint128).max,
            type(uint128).max,
            address(protector),
            new bytes(0)
        );
        params[1] = abi.encode(key.currency0, key.currency1);
        params[2] = abi.encode(key.currency0, MINTER);
        positionManager.modifyLiquidities{value: native ? amount0 * 2 : 0}(
            abi.encode(
                abi.encodePacked(uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR), uint8(Actions.SWEEP)), params
            ),
            block.timestamp
        );
        vm.stopPrank();
    }

    /// @dev WETH/AUX position at the oracle price in a fresh pool, about 1 WETH and 1 160 AUX.
    function _mintAuxPosition() internal returns (uint256) {
        PoolKey memory key =
            PoolKey(Currency.wrap(WETH), Currency.wrap(address(auxToken)), FEE, TICK_SPACING, IHooks(address(0)));
        uint160 sqrtPriceX96 = _oracleSqrtPriceX96(WETH, address(auxToken));
        poolManager.initialize(key, sqrtPriceX96);
        int24 tick = V4TickMath.getTickAtSqrtPrice(sqrtPriceX96) / TICK_SPACING * TICK_SPACING;
        return _mintPosition(key, tick - 600, tick + 600, 1 ether, 1_160e18);
    }

    function _generateFees() internal {
        deal(WETH, address(swapper), 5 ether);
        swapper.swap(wethUsdcKey, true, 5 ether);
        swapper.swap(wethUsdcKey, false, IERC20Extended(USDC).balanceOf(address(swapper)));
    }

    function _mintParams(PoolKey memory key, address owner) internal view returns (bytes memory) {
        return
            abi.encode(
                key, tickLower, tickUpper, uint256(1e12), uint128(1 ether), uint128(5_000e6), owner, new bytes(0)
            );
    }

    function _liquidityParams(uint256 id, uint256 liquidity) internal pure returns (bytes memory) {
        return abi.encode(id, liquidity, uint128(0), uint128(0), new bytes(0));
    }

    function _modifyLiquidities(uint256 action, bytes memory param) internal view returns (bytes memory) {
        bytes[] memory params = new bytes[](1);
        params[0] = param;
        return abi.encodeCall(
            IPositionManager.modifyLiquidities, (abi.encode(abi.encodePacked(uint8(action)), params), block.timestamp)
        );
    }

    function _decreaseAndTakeCall(PoolKey memory key, uint256 id, uint256 liquidity)
        internal
        view
        returns (bytes memory)
    {
        bytes[] memory params = new bytes[](2);
        params[0] = _liquidityParams(id, liquidity);
        params[1] = abi.encode(key.currency0, key.currency1, address(protector));
        return abi.encodeCall(
            IPositionManager.modifyLiquidities,
            (
                abi.encode(abi.encodePacked(uint8(Actions.DECREASE_LIQUIDITY), uint8(Actions.TAKE_PAIR)), params),
                block.timestamp
            )
        );
    }
}
