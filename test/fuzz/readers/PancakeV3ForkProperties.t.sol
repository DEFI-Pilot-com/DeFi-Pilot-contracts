// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtectorExtension, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {INonfungiblePositionManager} from "../../../src/interfaces/pancake/interfaces/INonfungiblePositionManager.sol";
import {IPeripheryImmutableState} from "../../../src/interfaces/pancake/IPeripheryImmutableState.sol";
import {IMasterChefV3} from "../../../src/interfaces/pancake/IMasterChefV3.sol";
import {IUniswapV3Factory} from "@uniswap/v3-core/contracts/interfaces/IUniswapV3Factory.sol";
import {IPancakeV3Pool} from "../../../src/interfaces/pancake/v3-core/IPancakeV3Pool.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

contract PancakeV3PoolSwapper {
    function swap(address pool, bool zeroForOne, int256 amount) external {
        IPancakeV3Pool(pool).swap(
            address(this),
            zeroForOne,
            amount,
            zeroForOne ? 4295128740 : 1461446703485210103287273052203988822378723970341,
            ""
        );
    }

    function pancakeV3SwapCallback(int256 amount0, int256 amount1, bytes calldata) external {
        if (amount0 > 0) IERC20Extended(IPancakeV3Pool(msg.sender).token0()).transfer(msg.sender, uint256(amount0));
        if (amount1 > 0) IERC20Extended(IPancakeV3Pool(msg.sender).token1()).transfer(msg.sender, uint256(amount1));
    }
}

/// forge-config: default.fuzz.runs = 10
contract PancakeV3ForkProperties is ProtectorTestBase {
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant CAKE = 0x1b896893dfc86bb67Cf57767298b9073D2c1bA2c;

    address internal PANCAKE_NONFUNGIBLE_POSITION_MANAGER =
        ProtocolAddressesConfig.getArbitrumMainnetConfig().pancakeNonfungiblePositionManager;
    address internal PANCAKE_MASTER_CHEF_V3 = ProtocolAddressesConfig.getArbitrumMainnetConfig().pancakeMasterChefV3;

    address internal constant WETH_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant USDC_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant CAKE_FEED = 0x256654437f1ADA8057684b18d742eFD14034C400;

    uint8 internal constant CAKE_INDEX = 0;
    uint8 internal constant WETH_INDEX = 1;
    uint8 internal constant USDC_INDEX = 2;
    uint8 internal constant PANCAKE_POOL_INDEX = 141;
    uint24 internal constant PANCAKE_FEE = 100;

    ProdReader1 internal reader;
    PancakeV3PoolSwapper internal swapper;
    address internal pancakePool;
    int24 internal tickLower;
    int24 internal tickUpper;
    uint256 internal tokenId;

    function setUp() external {
        // Pinned: MasterChefV3 on Arbitrum stopped CAKE emission (period ended 15.11.2026, totalAllocPoint = 0).
        // Block 524229369 (14.11.2026 18:13 UTC) is inside period 1184 (ends 1794724685, ~10 h margin over the
        // tests' warp of up to 2 h), pool pid 42 allocPoint 49, CAKE/WETH/USDC feeds updated within 4 min.
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"), 524229369);

        reader = new ProdReader1(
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
            PANCAKE_NONFUNGIBLE_POSITION_MANAGER,
            PANCAKE_MASTER_CHEF_V3,
            CAKE,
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

        pancakePool = IUniswapV3Factory(IPeripheryImmutableState(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).factory())
            .getPool(WETH, USDC, PANCAKE_FEE);
        (, int24 currentTick,,,,,) = IPancakeV3Pool(pancakePool).slot0();
        int24 tickSpacing = IPancakeV3Pool(pancakePool).tickSpacing();
        tickLower = (currentTick / tickSpacing - 200) * tickSpacing;
        tickUpper = (currentTick / tickSpacing + 200) * tickSpacing;
        swapper = new PancakeV3PoolSwapper();

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(PANCAKE_POOL_INDEX, abi.encode(uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _pancakeMint(PANCAKE_POOL_INDEX, WETH, USDC, PANCAKE_FEE, tickLower, tickUpper, 1e10, 10);
        uint256 donation = _measurePancakeMintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        tokenId =
            INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).tokenOfOwnerByIndex(address(protector), 0);

        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(PANCAKE_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        ProtocolAction[] memory increaseActions = new ProtocolAction[](1);
        increaseActions[0] = _pancakeIncreaseLiquidity(PANCAKE_POOL_INDEX, tokenId, 3 ether, 10_000e6);
        vm.prank(PILOT);
        protector.performMultipleActions(increaseActions, new bytes(0));
    }

    function testFuzz_PerformMultipleActions_PancakeCollectBringsExactlyOwedFees(uint256 seed) external {
        deal(WETH, address(swapper), 500 ether);
        deal(USDC, address(swapper), 1_000_000e6);
        swapper.swap(pancakePool, true, int256(bound(seed, 1e15, 1 ether)));
        swapper.swap(pancakePool, false, int256(bound(seed >> 64, 1e6, 3_000e6)));
        vm.roll(block.number + 1);

        (uint256 collectableWeth, uint256 collectableUsdc) = _getCollectableFees();
        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));

        ProtocolAction[] memory collectActions = new ProtocolAction[](1);
        collectActions[0] = _pancakeCollect(PANCAKE_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(collectActions, new bytes(0));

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
        assertEq(
            IERC20Extended(WETH).allowance(address(protector), PANCAKE_NONFUNGIBLE_POSITION_MANAGER),
            0,
            "WETH allowance left to the NFPM"
        );
        assertEq(
            IERC20Extended(USDC).allowance(address(protector), PANCAKE_NONFUNGIBLE_POSITION_MANAGER),
            0,
            "USDC allowance left to the NFPM"
        );
    }

    function testFuzz_GetMainTokenTotalBalance_ClosedPancakePositionLeavesNoValue(uint256 seed) external {
        deal(WETH, address(swapper), 500 ether);
        deal(USDC, address(swapper), 1_000_000e6);
        swapper.swap(pancakePool, true, int256(bound(seed, 1e15, 1 ether)));
        swapper.swap(pancakePool, false, int256(bound(seed >> 64, 1e6, 3_000e6)));

        (,,,,,,, uint128 liquidity,,,,) =
            INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).positions(tokenId);

        ProtocolAction[] memory decreaseActions = new ProtocolAction[](1);
        decreaseActions[0] = _pancakeDecreaseLiquidity(PANCAKE_POOL_INDEX, tokenId, liquidity);
        vm.prank(PILOT);
        protector.performMultipleActions(decreaseActions, new bytes(0));

        ProtocolAction[] memory collectActions = new ProtocolAction[](1);
        collectActions[0] = _pancakeCollect(PANCAKE_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(collectActions, new bytes(0));

        ProtocolAction[] memory burnActions = new ProtocolAction[](1);
        burnActions[0] = _pancakeBurn(PANCAKE_POOL_INDEX, tokenId);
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

    function test_PerformMultipleActions_BindForeignPancakePositionReverts() external {
        address stranger = makeAddr("stranger");
        deal(WETH, stranger, 1 ether);
        deal(USDC, stranger, 1_000e6);
        vm.startPrank(stranger);
        IERC20Extended(WETH).approve(PANCAKE_NONFUNGIBLE_POSITION_MANAGER, 1 ether);
        IERC20Extended(USDC).approve(PANCAKE_NONFUNGIBLE_POSITION_MANAGER, 1_000e6);
        (uint256 foreignTokenId,,,) = INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).mint(
            INonfungiblePositionManager.MintParams({
                token0: WETH,
                token1: USDC,
                fee: PANCAKE_FEE,
                tickLower: tickLower,
                tickUpper: tickUpper,
                amount0Desired: 1 ether,
                amount1Desired: 1_000e6,
                amount0Min: 0,
                amount1Min: 0,
                recipient: stranger,
                deadline: block.timestamp + 1 hours
            })
        );
        vm.stopPrank();

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(PANCAKE_POOL_INDEX + 1, abi.encode(foreignTokenId));
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_43"));
        protector.performMultipleActions(actions, new bytes(0));
    }

    function testFuzz_PerformMultipleActions_PancakeStakeChangesNavOnlyByPendingCake(uint256 seed) external {
        int256 navBefore = protector.getMainTokenTotalBalance();

        ProtocolAction[] memory stakeActions = new ProtocolAction[](1);
        stakeActions[0] = _pancakeStake(PANCAKE_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(stakeActions, new bytes(0));

        assertEq(protector.getMainTokenTotalBalance(), navBefore, "staking changed NAV");

        vm.warp(block.timestamp + bound(seed, 1, 2 hours));
        vm.roll(block.number + 1);

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, _getActiveContractFlags());
        uint256 reportedCake = uint256(_getNetProtocolBalance(tokens, amounts, isDebt, CAKE_INDEX));
        assertGt(reportedCake, 0, "the farm accrued no CAKE, nothing to compare");
        int256 navStaked = protector.getMainTokenTotalBalance();

        ProtocolAction[] memory unstakeActions = new ProtocolAction[](1);
        unstakeActions[0] = _pancakeUnstake(PANCAKE_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(unstakeActions, new bytes(0));

        uint256 paidCake = IERC20Extended(CAKE).balanceOf(address(protector));
        assertLe(reportedCake, paidCake, "reported CAKE above what unstake paid");
        assertApproxEqAbs(reportedCake, paidCake, 1, "reported CAKE differs from what unstake paid");
        assertEq(
            INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).ownerOf(tokenId),
            address(protector),
            "position did not return to the Protector"
        );
        assertApproxEqAbs(
            protector.getMainTokenTotalBalance(), navStaked, 1, "unstaking changed NAV beyond moving pending CAKE"
        );
        assertGe(protector.getMainTokenTotalBalance(), navStaked, "unstaking lowered NAV");
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(WETH);
        config.tokens = new TokenConfig[](3);
        config.tokens[CAKE_INDEX] = _buildTokenConfig(CAKE, CAKE_FEED, true);
        config.tokens[WETH_INDEX] = _buildTokenConfig(WETH, WETH_FEED, true);
        config.tokens[USDC_INDEX] = _buildTokenConfig(USDC, USDC_FEED, true);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.native_wrapper = IERC20Extended(WETH);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(USDC);
        config.aux_reader_index = 0;
    }

    function _buildTokenConfig(address token, address priceFeed, bool isUsdDenominated)
        internal
        view
        returns (TokenConfig memory)
    {
        return TokenConfig({
            token: IERC20Extended(token),
            token_decimals: IERC20Extended(token).decimals(),
            price_feed: IChainlinkAggregator(priceFeed),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(priceFeed).decimals(),
            is_usd_denominated: isUsdDenominated,
            is_synthetic: false
        });
    }

    function _measurePancakeMintDonation(ProtocolAction memory action) internal returns (uint256 donation) {
        uint256 snapshot = vm.snapshotState();

        int256 navBefore = protector.getMainTokenTotalBalance();
        vm.startPrank(address(protector));
        for (uint256 i; i < action.approved_tokens.length; i++) {
            action.approved_tokens[i].approve(PANCAKE_NONFUNGIBLE_POSITION_MANAGER, action.approved_amounts[i]);
        }
        (bool success,) = PANCAKE_NONFUNGIBLE_POSITION_MANAGER.call(action.data);
        vm.stopPrank();
        require(success, "pancake donation probe failed");
        int256 navAfter = protector.getMainTokenTotalBalance();

        vm.revertToState(snapshot);
        donation = uint256(navBefore - navAfter);
    }

    function _getCollectableFees() internal returns (uint256 collectableWeth, uint256 collectableUsdc) {
        uint256 snapshot = vm.snapshotState();
        vm.startPrank(address(protector));
        (collectableWeth, collectableUsdc) = INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).collect(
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

    // --- Pancake actions ---

    function _pancakeMint(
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

    function _pancakeIncreaseLiquidity(uint8 slotIndex, uint256 positionTokenId, uint256 amount0, uint256 amount1)
        internal
        view
        returns (ProtocolAction memory)
    {
        (,, address token0, address token1,,,,,,,,) =
            INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).positions(positionTokenId);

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

    function _pancakeDecreaseLiquidity(uint8 slotIndex, uint256 positionTokenId, uint128 liquidity)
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

    function _pancakeCollect(uint8 slotIndex, uint256 positionTokenId) internal view returns (ProtocolAction memory) {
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

    function _pancakeBurn(uint8 slotIndex, uint256 positionTokenId) internal pure returns (ProtocolAction memory) {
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

    function _pancakeStake(uint8 slotIndex, uint256 positionTokenId) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                INonfungiblePositionManager.safeTransferFrom.selector,
                address(protector),
                PANCAKE_MASTER_CHEF_V3,
                positionTokenId
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _pancakeUnstake(uint8 slotIndex, uint256 positionTokenId) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IMasterChefV3.withdraw.selector, positionTokenId, address(protector)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
