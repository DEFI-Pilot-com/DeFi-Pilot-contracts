// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Config, ProtectorV2, ProtectorExtension, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {IAllowanceTransfer} from "@uniswap/v4-periphery/lib/permit2/src/interfaces/IAllowanceTransfer.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

contract UniswapV4PoolSwapper {
    IPoolManager internal immutable poolManager;

    constructor(IPoolManager manager) {
        poolManager = manager;
    }

    function swap(PoolKey memory key, bool zeroForOne, int256 amountIn) external {
        poolManager.unlock(abi.encode(key, zeroForOne, amountIn));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        (PoolKey memory key, bool zeroForOne, int256 amountIn) = abi.decode(data, (PoolKey, bool, int256));
        BalanceDelta delta = poolManager.swap(
            key,
            IPoolManager.SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -amountIn,
                sqrtPriceLimitX96: zeroForOne ? 4295128740 : 1461446703485210103287273052203988822378723970341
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

/// forge-config: default.fuzz.runs = 10
contract UniswapV4ForkProperties is ProtectorTestBase {
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;

    address internal PERMIT2 = ProtocolAddressesConfig.getArbitrumMainnetConfig().permit2;
    address internal UNISWAP_V4_POSITION_MANAGER =
        ProtocolAddressesConfig.getArbitrumMainnetConfig().uniswapV4PositionManager;
    address internal UNISWAP_V4_POOL_MANAGER = ProtocolAddressesConfig.getArbitrumMainnetConfig().uniswapV4PoolManager;

    uint8 internal constant PERMIT2_INDEX = 0;
    uint8 internal constant UNISWAP_V4_POOL_INDEX = 109;
    uint24 internal constant UNISWAP_V4_FEE = 3000;
    int24 internal constant UNISWAP_V4_TICK_SPACING = 60;

    ProdReader1 internal reader;
    UniswapV4PoolSwapper internal swapper;
    PoolKey internal poolKey;
    PoolId internal poolId;
    int24 internal tickLower;
    int24 internal tickUpper;
    uint256 internal tokenId;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"));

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
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState(new bytes(0));

        address holder = makeAddr("holder");
        deal(WETH, holder, 20 ether);
        vm.prank(holder);
        IERC20Extended(WETH).approve(address(protector), 20 ether);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(20 ether, holder, new bytes(0));
        deal(USDC, address(protector), 50_000e6);

        poolKey = PoolKey({
            currency0: Currency.wrap(WETH),
            currency1: Currency.wrap(USDC),
            fee: UNISWAP_V4_FEE,
            tickSpacing: UNISWAP_V4_TICK_SPACING,
            hooks: IHooks(address(0))
        });
        poolId = PoolId.wrap(keccak256(abi.encode(poolKey)));
        (uint160 sqrtPriceX96, int24 currentTick,,) =
            StateLibrary.getSlot0(IPoolManager(UNISWAP_V4_POOL_MANAGER), poolId);
        tickLower = (currentTick / UNISWAP_V4_TICK_SPACING - 20) * UNISWAP_V4_TICK_SPACING;
        tickUpper = (currentTick / UNISWAP_V4_TICK_SPACING + 20) * UNISWAP_V4_TICK_SPACING;
        swapper = new UniswapV4PoolSwapper(IPoolManager(UNISWAP_V4_POOL_MANAGER));

        ProtocolAction[] memory prepareActions = new ProtocolAction[](4);
        prepareActions[0] = _activateContract(PERMIT2_INDEX, hex"00");
        prepareActions[1] = _activateContract(UNISWAP_V4_POOL_INDEX, abi.encode(uint256(0)));
        prepareActions[2] = _permit2Approve(WETH, UNISWAP_V4_POSITION_MANAGER, 20 ether);
        prepareActions[3] = _permit2Approve(USDC, UNISWAP_V4_POSITION_MANAGER, 50_000e6);
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        tokenId = IPositionManager(UNISWAP_V4_POSITION_MANAGER).nextTokenId();

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _uniswapV4Mint(UNISWAP_V4_POOL_INDEX, tickLower, tickUpper, 1e9, 1e15, 1e6);
        uint256 donation = _measureV4MintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(UNISWAP_V4_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        uint128 addLiquidity = LiquidityAmounts.getLiquidityForAmounts(
            sqrtPriceX96,
            TickMath.getSqrtPriceAtTick(tickLower),
            TickMath.getSqrtPriceAtTick(tickUpper),
            3 ether,
            10_000e6
        );
        ProtocolAction[] memory increaseActions = new ProtocolAction[](1);
        increaseActions[0] =
            _uniswapV4IncreaseLiquidity(UNISWAP_V4_POOL_INDEX, tokenId, addLiquidity, 3.5 ether, 12_000e6);
        vm.prank(PILOT);
        protector.performMultipleActions(increaseActions, new bytes(0));
    }

    function testFuzz_PerformMultipleActions_UniswapV4CollectBringsExactlyOwedFees(uint256 seed) external {
        deal(WETH, address(swapper), 500 ether);
        deal(USDC, address(swapper), 1_000_000e6);
        swapper.swap(poolKey, true, int256(bound(seed, 1e15, 3 ether)));
        swapper.swap(poolKey, false, int256(bound(seed >> 64, 1e6, 10_000e6)));
        vm.roll(block.number + 1);

        (uint256 collectableWeth, uint256 collectableUsdc) = _getCollectableFees();
        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));

        ProtocolAction[] memory collectActions = new ProtocolAction[](1);
        collectActions[0] = _uniswapV4DecreaseLiquidity(UNISWAP_V4_POOL_INDEX, tokenId, 0);
        vm.prank(PILOT);
        protector.performMultipleActions(collectActions, new bytes(0));

        assertGt(collectableWeth + collectableUsdc, 0, "swaps left no fees to collect");
        assertEq(
            IERC20Extended(WETH).balanceOf(address(protector)) - wethBefore,
            collectableWeth,
            "collected WETH fees differ from the owed fees"
        );
        assertEq(
            IERC20Extended(USDC).balanceOf(address(protector)) - usdcBefore,
            collectableUsdc,
            "collected USDC fees differ from the owed fees"
        );
        assertEq(IERC20Extended(WETH).allowance(address(protector), PERMIT2), 0, "WETH allowance left to Permit2");
        assertEq(IERC20Extended(USDC).allowance(address(protector), PERMIT2), 0, "USDC allowance left to Permit2");
    }

    function testFuzz_GetMainTokenTotalBalance_ClosedUniswapV4PositionLeavesNoValue(uint256 seed) external {
        deal(WETH, address(swapper), 500 ether);
        deal(USDC, address(swapper), 1_000_000e6);
        swapper.swap(poolKey, true, int256(bound(seed, 1e15, 3 ether)));
        swapper.swap(poolKey, false, int256(bound(seed >> 64, 1e6, 10_000e6)));

        uint128 liquidity = IPositionManager(UNISWAP_V4_POSITION_MANAGER).getPositionLiquidity(tokenId);

        ProtocolAction[] memory decreaseActions = new ProtocolAction[](1);
        decreaseActions[0] = _uniswapV4DecreaseLiquidity(UNISWAP_V4_POOL_INDEX, tokenId, liquidity);
        vm.prank(PILOT);
        protector.performMultipleActions(decreaseActions, new bytes(0));

        ProtocolAction[] memory burnActions = new ProtocolAction[](1);
        burnActions[0] = _uniswapV4Burn(UNISWAP_V4_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(burnActions, new bytes(0));

        uint256 walletValue =
            protector.getMainTokenValue(protector.WETH_INDEX(), IERC20Extended(WETH).balanceOf(address(protector)));
        for (uint8 i = 0; i < protector.TOKEN_COUNT(); i++) {
            address token = address(protector.getToken(i).token);
            if (token != WETH) {
                walletValue += protector.getMainTokenValue(i, IERC20Extended(token).balanceOf(address(protector)));
            }
        }
        assertEq(uint256(protector.getMainTokenTotalBalance()), walletValue, "closed position still counted in NAV");
    }

    function test_PerformMultipleActions_BindForeignUniswapV4PositionReverts() external {
        address stranger = makeAddr("stranger");
        deal(WETH, stranger, 1 ether);
        deal(USDC, stranger, 3_000e6);
        uint256 foreignTokenId = IPositionManager(UNISWAP_V4_POSITION_MANAGER).nextTokenId();
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(
            poolKey, tickLower, tickUpper, uint256(1e9), uint128(1 ether), uint128(3_000e6), stranger, new bytes(0)
        );
        params[1] = abi.encode(poolKey.currency0, poolKey.currency1);
        vm.startPrank(stranger);
        IERC20Extended(WETH).approve(PERMIT2, 1 ether);
        IERC20Extended(USDC).approve(PERMIT2, 3_000e6);
        IAllowanceTransfer(PERMIT2).approve(
            WETH, UNISWAP_V4_POSITION_MANAGER, 1 ether, uint48(block.timestamp + 1 days)
        );
        IAllowanceTransfer(PERMIT2).approve(
            USDC, UNISWAP_V4_POSITION_MANAGER, 3_000e6, uint48(block.timestamp + 1 days)
        );
        IPositionManager(UNISWAP_V4_POSITION_MANAGER).modifyLiquidities(
            abi.encode(abi.encodePacked(uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR)), params),
            block.timestamp + 1 hours
        );
        vm.stopPrank();

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(UNISWAP_V4_POOL_INDEX + 1, abi.encode(foreignTokenId));
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_43"));
        protector.performMultipleActions(actions, new bytes(0));
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.aux_reader_index = 0;
    }

    function _measureV4MintDonation(ProtocolAction memory action) internal returns (uint256 donation) {
        uint256 snapshot = vm.snapshotState();

        int256 navBefore = protector.getMainTokenTotalBalance();
        vm.startPrank(address(protector));
        for (uint256 i; i < action.approved_tokens.length; i++) {
            action.approved_tokens[i].approve(PERMIT2, action.approved_amounts[i]);
        }
        (bool success,) = UNISWAP_V4_POSITION_MANAGER.call{value: action.native_value}(action.data);
        vm.stopPrank();
        require(success, "uniswap v4 donation probe failed");
        int256 navAfter = protector.getMainTokenTotalBalance();

        vm.revertToState(snapshot);
        donation = uint256(navBefore - navAfter);
    }

    function _getCollectableFees() internal view returns (uint256 collectableWeth, uint256 collectableUsdc) {
        (uint256 feeGrowthInside0X128, uint256 feeGrowthInside1X128) =
            StateLibrary.getFeeGrowthInside(IPoolManager(UNISWAP_V4_POOL_MANAGER), poolId, tickLower, tickUpper);
        (uint128 liquidity, uint256 feeGrowthInside0LastX128, uint256 feeGrowthInside1LastX128) = StateLibrary
            .getPositionInfo(
            IPoolManager(UNISWAP_V4_POOL_MANAGER),
            poolId,
            UNISWAP_V4_POSITION_MANAGER,
            tickLower,
            tickUpper,
            bytes32(tokenId)
        );
        unchecked {
            collectableWeth = Math.mulDiv(feeGrowthInside0X128 - feeGrowthInside0LastX128, liquidity, 1 << 128);
            collectableUsdc = Math.mulDiv(feeGrowthInside1X128 - feeGrowthInside1LastX128, liquidity, 1 << 128);
        }
    }

    // --- Permit2 actions ---

    function _permit2Approve(address token, address spender, uint256 amount)
        internal
        view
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
                "approve(address,address,uint160,uint48)", token, spender, uint160(amount), uint48(block.timestamp + 1 days)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    // --- Uniswap V4 actions ---

    function _uniswapV4Mint(
        uint8 slotIndex,
        int24 tickLowerBound,
        int24 tickUpperBound,
        uint256 liquidity,
        uint256 amount0,
        uint256 amount1
    ) internal view returns (ProtocolAction memory) {
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(
            poolKey, tickLowerBound, tickUpperBound, liquidity, amount0, amount1, address(protector), new bytes(0)
        );
        params[1] = abi.encode(poolKey.currency0, poolKey.currency1);

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](2);
        approvedTokens[0] = IERC20Extended(Currency.unwrap(poolKey.currency0));
        approvedTokens[1] = IERC20Extended(Currency.unwrap(poolKey.currency1));
        uint256[] memory approvedAmounts = new uint256[](2);
        approvedAmounts[0] = amount0;
        approvedAmounts[1] = amount1;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                IPositionManager.modifyLiquidities.selector,
                abi.encode(abi.encodePacked(uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR)), params),
                block.timestamp + 1 days
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _uniswapV4IncreaseLiquidity(
        uint8 slotIndex,
        uint256 positionTokenId,
        uint256 liquidity,
        uint256 amount0,
        uint256 amount1
    ) internal view returns (ProtocolAction memory) {
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(positionTokenId, liquidity, amount0, amount1, new bytes(0));
        params[1] = abi.encode(poolKey.currency0, poolKey.currency1);

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](2);
        approvedTokens[0] = IERC20Extended(Currency.unwrap(poolKey.currency0));
        approvedTokens[1] = IERC20Extended(Currency.unwrap(poolKey.currency1));
        uint256[] memory approvedAmounts = new uint256[](2);
        approvedAmounts[0] = amount0;
        approvedAmounts[1] = amount1;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                IPositionManager.modifyLiquidities.selector,
                abi.encode(abi.encodePacked(uint8(Actions.INCREASE_LIQUIDITY), uint8(Actions.SETTLE_PAIR)), params),
                block.timestamp + 1 days
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _uniswapV4DecreaseLiquidity(uint8 slotIndex, uint256 positionTokenId, uint256 liquidity)
        internal
        view
        returns (ProtocolAction memory)
    {
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(positionTokenId, liquidity, uint128(0), uint128(0), new bytes(0));
        params[1] = abi.encode(poolKey.currency0, poolKey.currency1, address(protector));

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                IPositionManager.modifyLiquidities.selector,
                abi.encode(abi.encodePacked(uint8(Actions.DECREASE_LIQUIDITY), uint8(Actions.TAKE_PAIR)), params),
                block.timestamp + 1 days
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _uniswapV4Burn(uint8 slotIndex, uint256 positionTokenId) internal view returns (ProtocolAction memory) {
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(positionTokenId, uint128(0), uint128(0), new bytes(0));
        params[1] = abi.encode(poolKey.currency0, poolKey.currency1, address(protector));

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                IPositionManager.modifyLiquidities.selector,
                abi.encode(abi.encodePacked(uint8(Actions.BURN_POSITION), uint8(Actions.TAKE_PAIR)), params),
                block.timestamp + 1 days
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
