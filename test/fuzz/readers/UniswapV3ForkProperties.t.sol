// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtectorExtension, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {INonfungiblePositionManager} from "../../../src/interfaces/uniswap/INonfungiblePositionManager.sol";
import {IPeripheryImmutableState} from "../../../src/interfaces/uniswap/IPeripheryImmutableState.sol";
import {IUniswapV3Factory} from "@uniswap/v3-core/contracts/interfaces/IUniswapV3Factory.sol";
import {IUniswapV3Pool} from "../../../src/interfaces/uniswap/IUniswapV3Pool.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

contract UniswapV3PoolSwapper {
    function swap(address pool, bool zeroForOne, int256 amount) external {
        IUniswapV3Pool(pool).swap(
            address(this),
            zeroForOne,
            amount,
            zeroForOne ? 4295128740 : 1461446703485210103287273052203988822378723970341,
            ""
        );
    }

    function uniswapV3SwapCallback(int256 amount0, int256 amount1, bytes calldata) external {
        if (amount0 > 0) IERC20Extended(IUniswapV3Pool(msg.sender).token0()).transfer(msg.sender, uint256(amount0));
        if (amount1 > 0) IERC20Extended(IUniswapV3Pool(msg.sender).token1()).transfer(msg.sender, uint256(amount1));
    }
}

/// forge-config: default.fuzz.runs = 10
contract UniswapV3ForkProperties is ProtectorTestBase {
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85;

    address internal constant UNISWAP_V3_NFPM = 0xC36442b4a4522E871399CD717aBDD847Ab11FE88;

    uint8 internal constant UNISWAP_V3_POOL_INDEX = 77;
    uint24 internal constant UNISWAP_V3_FEE = 500;

    ProdReader1 internal reader;
    UniswapV3PoolSwapper internal swapper;
    address internal uniswapV3Pool;
    int24 internal tickLower;
    int24 internal tickUpper;
    uint256 internal tokenId;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_OP_URL"));

        reader = new ProdReader1(
            address(0),
            address(0),
            address(0),
            address(0),
            WETH,
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            UNISWAP_V3_NFPM,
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

        uniswapV3Pool =
            IUniswapV3Factory(IPeripheryImmutableState(UNISWAP_V3_NFPM).factory()).getPool(USDC, WETH, UNISWAP_V3_FEE);
        (, int24 currentTick,,,,,) = IUniswapV3Pool(uniswapV3Pool).slot0();
        int24 tickSpacing = IUniswapV3Pool(uniswapV3Pool).tickSpacing();
        tickLower = (currentTick / tickSpacing - 200) * tickSpacing;
        tickUpper = (currentTick / tickSpacing + 200) * tickSpacing;
        swapper = new UniswapV3PoolSwapper();

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(UNISWAP_V3_POOL_INDEX, abi.encode(uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] =
            _uniswapV3Mint(UNISWAP_V3_POOL_INDEX, USDC, WETH, UNISWAP_V3_FEE, tickLower, tickUpper, 10, 1e10);
        uint256 donation = _measureUniswapV3MintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        tokenId = INonfungiblePositionManager(UNISWAP_V3_NFPM).tokenOfOwnerByIndex(address(protector), 0);

        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(UNISWAP_V3_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        ProtocolAction[] memory increaseActions = new ProtocolAction[](1);
        increaseActions[0] = _uniswapV3IncreaseLiquidity(UNISWAP_V3_POOL_INDEX, tokenId, 10_000e6, 3 ether);
        vm.prank(PILOT);
        protector.performMultipleActions(increaseActions, new bytes(0));
    }

    function testFuzz_PerformMultipleActions_UniswapV3CollectBringsExactlyOwedFees(uint256 seed) external {
        deal(USDC, address(swapper), 1_000_000e6);
        deal(WETH, address(swapper), 500 ether);
        swapper.swap(uniswapV3Pool, true, int256(bound(seed, 1e6, 100_000e6)));
        swapper.swap(uniswapV3Pool, false, int256(bound(seed >> 64, 1e15, 30 ether)));
        vm.roll(block.number + 1);

        (uint256 collectableUsdc, uint256 collectableWeth) = _getCollectableFees();
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));
        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));

        ProtocolAction[] memory collectActions = new ProtocolAction[](1);
        collectActions[0] = _uniswapV3Collect(UNISWAP_V3_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(collectActions, new bytes(0));

        assertEq(
            IERC20Extended(USDC).balanceOf(address(protector)) - usdcBefore,
            collectableUsdc,
            "collected USDC fees differ from the owed fees"
        );
        assertEq(
            IERC20Extended(WETH).balanceOf(address(protector)) - wethBefore,
            collectableWeth,
            "collected WETH fees differ from the owed fees"
        );
        assertEq(
            IERC20Extended(USDC).allowance(address(protector), UNISWAP_V3_NFPM), 0, "USDC allowance left to the NFPM"
        );
        assertEq(
            IERC20Extended(WETH).allowance(address(protector), UNISWAP_V3_NFPM), 0, "WETH allowance left to the NFPM"
        );
    }

    function testFuzz_GetMainTokenTotalBalance_ClosedUniswapV3PositionLeavesNoValue(uint256 seed) external {
        deal(USDC, address(swapper), 1_000_000e6);
        deal(WETH, address(swapper), 500 ether);
        swapper.swap(uniswapV3Pool, true, int256(bound(seed, 1e6, 100_000e6)));
        swapper.swap(uniswapV3Pool, false, int256(bound(seed >> 64, 1e15, 30 ether)));

        (,,,,,,, uint128 liquidity,,,,) = INonfungiblePositionManager(UNISWAP_V3_NFPM).positions(tokenId);

        ProtocolAction[] memory decreaseActions = new ProtocolAction[](1);
        decreaseActions[0] = _uniswapV3DecreaseLiquidity(UNISWAP_V3_POOL_INDEX, tokenId, liquidity);
        vm.prank(PILOT);
        protector.performMultipleActions(decreaseActions, new bytes(0));

        ProtocolAction[] memory collectActions = new ProtocolAction[](1);
        collectActions[0] = _uniswapV3Collect(UNISWAP_V3_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(collectActions, new bytes(0));

        ProtocolAction[] memory burnActions = new ProtocolAction[](1);
        burnActions[0] = _uniswapV3Burn(UNISWAP_V3_POOL_INDEX, tokenId);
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

    function test_PerformMultipleActions_BindForeignUniswapV3PositionReverts() external {
        address stranger = makeAddr("stranger");
        deal(USDC, stranger, 1_000e6);
        deal(WETH, stranger, 1 ether);
        vm.startPrank(stranger);
        IERC20Extended(USDC).approve(UNISWAP_V3_NFPM, 1_000e6);
        IERC20Extended(WETH).approve(UNISWAP_V3_NFPM, 1 ether);
        (uint256 foreignTokenId,,,) = INonfungiblePositionManager(UNISWAP_V3_NFPM).mint(
            INonfungiblePositionManager.MintParams({
                token0: USDC,
                token1: WETH,
                fee: UNISWAP_V3_FEE,
                tickLower: tickLower,
                tickUpper: tickUpper,
                amount0Desired: 1_000e6,
                amount1Desired: 1 ether,
                amount0Min: 0,
                amount1Min: 0,
                recipient: stranger,
                deadline: block.timestamp + 1 hours
            })
        );
        vm.stopPrank();

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(UNISWAP_V3_POOL_INDEX + 1, abi.encode(foreignTokenId));
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_43"));
        protector.performMultipleActions(actions, new bytes(0));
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

    function _measureUniswapV3MintDonation(ProtocolAction memory action) internal returns (uint256 donation) {
        uint256 snapshot = vm.snapshotState();

        int256 navBefore = protector.getMainTokenTotalBalance();
        vm.startPrank(address(protector));
        for (uint256 i; i < action.approved_tokens.length; i++) {
            action.approved_tokens[i].approve(UNISWAP_V3_NFPM, action.approved_amounts[i]);
        }
        (bool success,) = UNISWAP_V3_NFPM.call(action.data);
        vm.stopPrank();
        require(success, "uniswap v3 donation probe failed");
        int256 navAfter = protector.getMainTokenTotalBalance();

        vm.revertToState(snapshot);
        donation = uint256(navBefore - navAfter);
    }

    function _getCollectableFees() internal returns (uint256 collectableUsdc, uint256 collectableWeth) {
        uint256 snapshot = vm.snapshotState();
        vm.startPrank(address(protector));
        (collectableUsdc, collectableWeth) = INonfungiblePositionManager(UNISWAP_V3_NFPM).collect(
            INonfungiblePositionManager.CollectParams({
                tokenId: tokenId,
                recipient: address(protector),
                amount0Max: type(uint128).max,
                amount1Max: type(uint128).max
            })
        );
        vm.stopPrank();
        vm.revertToState(snapshot);
    }

    // --- Uniswap V3 actions ---

    function _uniswapV3Mint(
        uint8 slotIndex,
        address token0,
        address token1,
        uint24 fee,
        int24 tickLowerBound,
        int24 tickUpperBound,
        uint256 amount0,
        uint256 amount1
    ) internal view returns (ProtocolAction memory) {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](2);
        approvedTokens[0] = IERC20Extended(token0);
        approvedTokens[1] = IERC20Extended(token1);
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
                INonfungiblePositionManager.mint.selector,
                INonfungiblePositionManager.MintParams({
                    token0: token0,
                    token1: token1,
                    fee: fee,
                    tickLower: tickLowerBound,
                    tickUpper: tickUpperBound,
                    amount0Desired: amount0,
                    amount1Desired: amount1,
                    amount0Min: 0,
                    amount1Min: 0,
                    recipient: address(protector),
                    deadline: block.timestamp + 30 minutes
                })
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _uniswapV3IncreaseLiquidity(uint8 slotIndex, uint256 positionTokenId, uint256 amount0, uint256 amount1)
        internal
        view
        returns (ProtocolAction memory)
    {
        (,, address token0, address token1,,,,,,,,) =
            INonfungiblePositionManager(UNISWAP_V3_NFPM).positions(positionTokenId);

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](2);
        approvedTokens[0] = IERC20Extended(token0);
        approvedTokens[1] = IERC20Extended(token1);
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
                INonfungiblePositionManager.increaseLiquidity.selector,
                INonfungiblePositionManager.IncreaseLiquidityParams({
                    tokenId: positionTokenId,
                    amount0Desired: amount0,
                    amount1Desired: amount1,
                    amount0Min: 0,
                    amount1Min: 0,
                    deadline: block.timestamp + 30 minutes
                })
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _uniswapV3DecreaseLiquidity(uint8 slotIndex, uint256 positionTokenId, uint128 liquidity)
        internal
        view
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                INonfungiblePositionManager.decreaseLiquidity.selector,
                INonfungiblePositionManager.DecreaseLiquidityParams({
                    tokenId: positionTokenId,
                    liquidity: liquidity,
                    amount0Min: 0,
                    amount1Min: 0,
                    deadline: block.timestamp + 30 minutes
                })
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _uniswapV3Collect(uint8 slotIndex, uint256 positionTokenId)
        internal
        view
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                INonfungiblePositionManager.collect.selector,
                INonfungiblePositionManager.CollectParams({
                    tokenId: positionTokenId,
                    recipient: address(protector),
                    amount0Max: type(uint128).max,
                    amount1Max: type(uint128).max
                })
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _uniswapV3Burn(uint8 slotIndex, uint256 positionTokenId) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(INonfungiblePositionManager.burn.selector, positionTokenId),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
