// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtectorExtension, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {INonfungiblePositionManager} from "../../../src/interfaces/aerodrome/INonfungiblePositionManager.sol";
import {ICLGauge} from "../../../src/interfaces/aerodrome/ICLGuage.sol";
import {ICLPool} from "../../../src/interfaces/aerodrome/ICLPool.sol";
import {ICLFactory} from "../../../src/interfaces/aerodrome/core/interfaces/ICLFactory.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

contract AerodromeClPoolSwapper {
    function swap(address pool, bool zeroForOne, int256 amount) external {
        ICLPool(pool).swap(
            address(this),
            zeroForOne,
            amount,
            zeroForOne ? 4295128740 : 1461446703485210103287273052203988822378723970341,
            ""
        );
    }

    function uniswapV3SwapCallback(int256 amount0, int256 amount1, bytes calldata) external {
        if (amount0 > 0) IERC20Extended(ICLPool(msg.sender).token0()).transfer(msg.sender, uint256(amount0));
        if (amount1 > 0) IERC20Extended(ICLPool(msg.sender).token1()).transfer(msg.sender, uint256(amount1));
    }
}

/// forge-config: default.fuzz.runs = 10
contract AerodromeForkProperties is ProtectorTestBase {
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address internal constant AERO = 0x940181a94A35A4569E4529A3CDfB74e38FD98631;

    address internal AERODROME_NFPM = ProtocolAddressesConfig.getBaseMainnetConfig().aerodromeNonfungiblePositionManager;
    address internal AERODROME_CL_FACTORY = ProtocolAddressesConfig.getBaseMainnetConfig().aerodromeClFactory;

    address internal constant WETH_FEED = 0x71041dddad3595F9CEd3DcCFBe3D1F4b0a16Bb70;
    address internal constant USDC_FEED = 0x7e860098F58bBFC8648a4311b374B1D669a2bc6B;
    address internal constant AERO_FEED = 0x4EC5970fC728C5f65ba413992CD5fF6FD70fcfF0;

    uint8 internal constant WETH_INDEX = 0;
    uint8 internal constant USDC_INDEX = 1;
    uint8 internal constant AERO_INDEX = 2;
    uint8 internal constant AERODROME_POOL_INDEX = 173;
    uint8 internal constant AERODROME_GENERATION_I = 0;
    int24 internal constant AERODROME_TICK_SPACING = 100;

    ProdReader1 internal reader;
    AerodromeClPoolSwapper internal swapper;
    address internal aerodromePool;
    address internal aerodromeGauge;
    int24 internal tickLower;
    int24 internal tickUpper;
    uint256 internal tokenId;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_BASE_URL"));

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
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            AERODROME_NFPM,
            AERODROME_CL_FACTORY,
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

        aerodromePool = ICLFactory(AERODROME_CL_FACTORY).getPool(WETH, USDC, AERODROME_TICK_SPACING);
        aerodromeGauge = ICLPool(aerodromePool).gauge();
        (, int24 currentTick,,,,) = ICLPool(aerodromePool).slot0();
        tickLower = (currentTick / AERODROME_TICK_SPACING - 20) * AERODROME_TICK_SPACING;
        tickUpper = (currentTick / AERODROME_TICK_SPACING + 20) * AERODROME_TICK_SPACING;
        swapper = new AerodromeClPoolSwapper();

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_I, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] =
            _aerodromeMint(AERODROME_POOL_INDEX, WETH, USDC, AERODROME_TICK_SPACING, tickLower, tickUpper, 1e10, 10);
        uint256 donation = _measureAerodromeMintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        tokenId = INonfungiblePositionManager(AERODROME_NFPM).tokenOfOwnerByIndex(address(protector), 0);

        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_I, tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        ProtocolAction[] memory increaseActions = new ProtocolAction[](1);
        increaseActions[0] = _aerodromeIncreaseLiquidity(AERODROME_POOL_INDEX, tokenId, 3 ether, 10_000e6);
        vm.prank(PILOT);
        protector.performMultipleActions(increaseActions, new bytes(0));
    }

    function testFuzz_PerformMultipleActions_AerodromeCollectBringsExactlyOwedFees(uint256 seed) external {
        deal(WETH, address(swapper), 500 ether);
        deal(USDC, address(swapper), 1_000_000e6);
        swapper.swap(aerodromePool, true, int256(bound(seed, 1e15, 3 ether)));
        swapper.swap(aerodromePool, false, int256(bound(seed >> 64, 1e6, 10_000e6)));
        vm.roll(block.number + 1);

        (uint256 collectableWeth, uint256 collectableUsdc) = _getCollectableFees();
        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));

        ProtocolAction[] memory collectActions = new ProtocolAction[](1);
        collectActions[0] = _aerodromeCollect(AERODROME_POOL_INDEX, tokenId);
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
            IERC20Extended(WETH).allowance(address(protector), AERODROME_NFPM), 0, "WETH allowance left to the NFPM"
        );
        assertEq(
            IERC20Extended(USDC).allowance(address(protector), AERODROME_NFPM), 0, "USDC allowance left to the NFPM"
        );
    }

    function testFuzz_GetMainTokenTotalBalance_ClosedAerodromePositionLeavesNoValue(uint256 seed) external {
        deal(WETH, address(swapper), 500 ether);
        deal(USDC, address(swapper), 1_000_000e6);
        swapper.swap(aerodromePool, true, int256(bound(seed, 1e15, 3 ether)));
        swapper.swap(aerodromePool, false, int256(bound(seed >> 64, 1e6, 10_000e6)));

        (,,,,,,, uint128 liquidity,,,,) = INonfungiblePositionManager(AERODROME_NFPM).positions(tokenId);

        ProtocolAction[] memory decreaseActions = new ProtocolAction[](1);
        decreaseActions[0] = _aerodromeDecreaseLiquidity(AERODROME_POOL_INDEX, tokenId, liquidity);
        vm.prank(PILOT);
        protector.performMultipleActions(decreaseActions, new bytes(0));

        ProtocolAction[] memory collectActions = new ProtocolAction[](1);
        collectActions[0] = _aerodromeCollect(AERODROME_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(collectActions, new bytes(0));

        ProtocolAction[] memory burnActions = new ProtocolAction[](1);
        burnActions[0] = _aerodromeBurn(AERODROME_POOL_INDEX, tokenId);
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

    function test_PerformMultipleActions_BindForeignAerodromePositionReverts() external {
        address stranger = makeAddr("stranger");
        deal(WETH, stranger, 1 ether);
        deal(USDC, stranger, 1_000e6);
        vm.startPrank(stranger);
        IERC20Extended(WETH).approve(AERODROME_NFPM, 1 ether);
        IERC20Extended(USDC).approve(AERODROME_NFPM, 1_000e6);
        (uint256 foreignTokenId,,,) = INonfungiblePositionManager(AERODROME_NFPM).mint(
            INonfungiblePositionManager.MintParams({
                token0: WETH,
                token1: USDC,
                tickSpacing: AERODROME_TICK_SPACING,
                tickLower: tickLower,
                tickUpper: tickUpper,
                amount0Desired: 1 ether,
                amount1Desired: 1_000e6,
                amount0Min: 0,
                amount1Min: 0,
                recipient: stranger,
                deadline: block.timestamp + 1 hours,
                sqrtPriceX96: 0
            })
        );
        vm.stopPrank();

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(AERODROME_POOL_INDEX + 1, abi.encode(AERODROME_GENERATION_I, foreignTokenId));
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_43"));
        protector.performMultipleActions(actions, new bytes(0));
    }

    function testFuzz_PerformMultipleActions_AerodromeGaugeStakeKeepsPositionValue(uint256 seed) external {
        if (!ICLGauge(aerodromeGauge).voter().isAlive(aerodromeGauge)) vm.skip(true);

        deal(WETH, address(swapper), 500 ether);
        deal(USDC, address(swapper), 1_000_000e6);
        swapper.swap(aerodromePool, true, int256(bound(seed, 1e15, 3 ether)));
        swapper.swap(aerodromePool, false, int256(bound(seed >> 64, 1e6, 10_000e6)));
        vm.roll(block.number + 1);

        (,,,,,,, uint128 liquidityBefore,,,,) = INonfungiblePositionManager(AERODROME_NFPM).positions(tokenId);
        int256 navBefore = protector.getMainTokenTotalBalance();

        ProtocolAction[] memory stakeActions = new ProtocolAction[](2);
        stakeActions[0] = _aerodromeApprove(AERODROME_POOL_INDEX, aerodromeGauge, tokenId);
        stakeActions[1] = _aerodromeStakeDeposit(AERODROME_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(stakeActions, new bytes(0));

        assertTrue(ICLGauge(aerodromeGauge).stakedContains(address(protector), tokenId), "position is not staked");
        assertEq(protector.getMainTokenTotalBalance(), navBefore, "staking changed NAV");

        vm.warp(block.timestamp + bound(seed >> 128, 1, 2 hours));
        vm.roll(block.number + 1);

        uint256 earnedAero = ICLGauge(aerodromeGauge).earned(address(protector), tokenId);
        assertGt(earnedAero, 0, "the gauge paid no AERO, nothing to compare");
        assertEq(
            protector.getMainTokenTotalBalance(),
            navBefore + int256(protector.getMainTokenValue(AERO_INDEX, earnedAero)),
            "staked NAV differs from the NAV before staking plus earned AERO"
        );

        uint256 aeroBefore = IERC20Extended(AERO).balanceOf(address(protector));
        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _aerodromeStakeWithdraw(AERODROME_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));

        uint256 receivedAero = IERC20Extended(AERO).balanceOf(address(protector)) - aeroBefore;
        (,,,,,,, uint128 liquidityAfter,,,,) = INonfungiblePositionManager(AERODROME_NFPM).positions(tokenId);
        assertEq(liquidityAfter, liquidityBefore, "stake round trip changed position liquidity");
        assertEq(
            INonfungiblePositionManager(AERODROME_NFPM).ownerOf(tokenId),
            address(protector),
            "position did not return to the Protector"
        );
        assertEq(receivedAero, earnedAero, "withdraw paid a different AERO amount than earned");
        assertEq(
            protector.getMainTokenTotalBalance(),
            navBefore + int256(protector.getMainTokenValue(AERO_INDEX, receivedAero)),
            "unstaked NAV differs from the NAV before staking plus received AERO"
        );
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getBaseMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(WETH);
        config.tokens = new TokenConfig[](3);
        config.tokens[WETH_INDEX] = _buildTokenConfig(WETH, WETH_FEED, true);
        config.tokens[USDC_INDEX] = _buildTokenConfig(USDC, USDC_FEED, true);
        config.tokens[AERO_INDEX] = _buildTokenConfig(AERO, AERO_FEED, true);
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

    function _measureAerodromeMintDonation(ProtocolAction memory action) internal returns (uint256 donation) {
        uint256 snapshot = vm.snapshotState();

        int256 navBefore = protector.getMainTokenTotalBalance();
        vm.startPrank(address(protector));
        for (uint256 i; i < action.approved_tokens.length; i++) {
            action.approved_tokens[i].approve(AERODROME_NFPM, action.approved_amounts[i]);
        }
        (bool success,) = AERODROME_NFPM.call(action.data);
        vm.stopPrank();
        require(success, "aerodrome donation probe failed");
        int256 navAfter = protector.getMainTokenTotalBalance();

        vm.revertToState(snapshot);
        donation = uint256(navBefore - navAfter);
    }

    function _getCollectableFees() internal returns (uint256 collectableWeth, uint256 collectableUsdc) {
        uint256 snapshot = vm.snapshotState();
        vm.startPrank(address(protector));
        (collectableWeth, collectableUsdc) = INonfungiblePositionManager(AERODROME_NFPM).collect(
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

    // --- Aerodrome actions ---

    function _aerodromeMint(
        uint8 slotIndex,
        address token0,
        address token1,
        int24 tickSpacing,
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
                    tickSpacing: tickSpacing,
                    tickLower: tickLowerBound,
                    tickUpper: tickUpperBound,
                    amount0Desired: amount0,
                    amount1Desired: amount1,
                    amount0Min: 0,
                    amount1Min: 0,
                    recipient: address(protector),
                    deadline: block.timestamp + 30 minutes,
                    sqrtPriceX96: 0
                })
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _aerodromeIncreaseLiquidity(uint8 slotIndex, uint256 positionTokenId, uint256 amount0, uint256 amount1)
        internal
        view
        returns (ProtocolAction memory)
    {
        (,, address token0, address token1,,,,,,,,) =
            INonfungiblePositionManager(AERODROME_NFPM).positions(positionTokenId);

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

    function _aerodromeDecreaseLiquidity(uint8 slotIndex, uint256 positionTokenId, uint128 liquidity)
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

    function _aerodromeCollect(uint8 slotIndex, uint256 positionTokenId)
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

    function _aerodromeBurn(uint8 slotIndex, uint256 positionTokenId) internal pure returns (ProtocolAction memory) {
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

    function _aerodromeApprove(uint8 slotIndex, address spender, uint256 positionTokenId)
        internal
        pure
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(INonfungiblePositionManager.approve.selector, spender, positionTokenId),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _aerodromeStakeDeposit(uint8 slotIndex, uint256 positionTokenId)
        internal
        pure
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(ICLGauge.deposit.selector, positionTokenId),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _aerodromeStakeWithdraw(uint8 slotIndex, uint256 positionTokenId)
        internal
        pure
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(ICLGauge.withdraw.selector, positionTokenId),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
