// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ActionType, ProtectorV2} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {INonfungiblePositionManager} from "../../../src/interfaces/pancake/interfaces/INonfungiblePositionManager.sol";
import {IMasterChefV3} from "../../../src/interfaces/pancake/IMasterChefV3.sol";
import {IPancakeV3LmPool} from "../../../src/interfaces/pancake/IPancakeV3LmPool.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PancakeAerodromeTestBase} from "./PancakeAerodromeTestBase.sol";
import {
    MockMasterChefV3,
    MockPancakeLmPool,
    MockPancakeNpm,
    MockPancakePool,
    PANCAKE_POOL_INIT_CODE_HASH,
    Q128
} from "./PancakeAerodromeMocks.sol";

contract PancakeLibraryTest is PancakeAerodromeTestBase {
    uint8 internal constant SLOT = 141;
    uint8 internal constant RANGE_END = 173;
    uint24 internal constant FEE = 500;
    uint256 internal constant PID = 1;
    // 0.01 CAKE per second, scaled by the farm's 1e12 precision
    uint256 internal constant CAKE_PER_SECOND = 0.01e18 * 1e12;
    uint128 internal constant LM_LIQUIDITY = 1e18;
    uint128 internal constant BOOST_LIQUIDITY = 0.5e18;

    address internal POOL_DEPLOYER = makeAddr("pancakePoolDeployer");

    MockPancakeNpm internal npm;
    MockMasterChefV3 internal masterChef;
    MockPancakePool internal pool;
    MockPancakeLmPool internal lmPool;

    function _deployProtocol() internal override {
        npm = new MockPancakeNpm(POOL_DEPLOYER);
        masterChef = new MockMasterChefV3(IERC20(address(reward)));
        pool = _etchPool(token0, token1, FEE);
        pool.setTick(fairTick, 0);
        lmPool = new MockPancakeLmPool(pool, masterChef);
        pool.setLmPool(address(lmPool));
        masterChef.setFarm(PID, address(pool), 1, 1);
        masterChef.setPeriod(CAKE_PER_SECOND, block.timestamp + 30 days);
        reward.mint(address(masterChef), 1_000_000e18);
    }

    function _newReader() internal override returns (ProdReader1) {
        return _pancakeReader(address(npm), address(masterChef), address(reward));
    }

    function _pancakeReader(address positionManager, address farm, address cake) internal returns (ProdReader1) {
        return new ProdReader1(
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
            positionManager,
            farm,
            cake,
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
    }

    function _etchPool(address poolToken0, address poolToken1, uint24 fee) internal returns (MockPancakePool) {
        address poolAddress = address(
            uint160(
                uint256(
                    keccak256(
                        abi.encodePacked(
                            hex"ff",
                            POOL_DEPLOYER,
                            keccak256(abi.encode(poolToken0, poolToken1, fee)),
                            PANCAKE_POOL_INIT_CODE_HASH
                        )
                    )
                )
            )
        );
        vm.etch(poolAddress, address(new MockPancakePool()).code);
        return MockPancakePool(poolAddress);
    }

    function _position(
        address positionToken0,
        address positionToken1,
        int24 tickLower,
        int24 tickUpper,
        uint128 liquidity
    ) internal pure returns (MockPancakeNpm.Position memory p) {
        p.token0 = positionToken0;
        p.token1 = positionToken1;
        p.fee = FEE;
        p.tickLower = tickLower;
        p.tickUpper = tickUpper;
        p.liquidity = liquidity;
    }

    function _heldPosition(uint256 tokenId, int24 tickLower, int24 tickUpper) internal {
        npm.setPosition(tokenId, _position(token0, token1, tickLower, tickUpper, LIQUIDITY), address(protector));
    }

    function _bindHeld(int24 tickLower, int24 tickUpper) internal {
        _heldPosition(TOKEN_ID, tickLower, tickUpper);
        _bind(SLOT, abi.encode(TOKEN_ID));
    }

    function _stake(uint256 tokenId, address user, uint256 storedGrowth, uint256 storedReward) internal {
        (,,,,, int24 tickLower, int24 tickUpper,,,,,) = npm.positions(tokenId);
        npm.setOwner(tokenId, address(masterChef));
        masterChef.setUserPosition(
            tokenId,
            MockMasterChefV3.UserPositionInfo({
                liquidity: LIQUIDITY,
                boostLiquidity: BOOST_LIQUIDITY,
                tickLower: tickLower,
                tickUpper: tickUpper,
                rewardGrowthInside: storedGrowth,
                reward: storedReward,
                user: user,
                pid: PID,
                boostMultiplier: 1e12
            })
        );
    }

    function _bindStaked(uint256 storedGrowth, uint256 storedReward) internal {
        _heldPosition(TOKEN_ID, fairTick - 6000, fairTick + 6000);
        _bind(SLOT, abi.encode(TOKEN_ID));
        _stake(TOKEN_ID, address(protector), storedGrowth, storedReward);
    }

    function _harvestPayout() internal returns (uint256 paid) {
        uint256 snapshot = vm.snapshotState();
        uint256 before = reward.balanceOf(address(protector));
        vm.prank(address(protector));
        masterChef.harvest(TOKEN_ID, address(protector));
        paid = reward.balanceOf(address(protector)) - before;
        vm.revertToState(snapshot);
    }

    function _mintCall(address mintToken0, address mintToken1, address recipient) internal view returns (bytes memory) {
        return abi.encodeWithSelector(
            INonfungiblePositionManager.mint.selector,
            INonfungiblePositionManager.MintParams({
                token0: mintToken0,
                token1: mintToken1,
                fee: FEE,
                tickLower: fairTick - 6000,
                tickUpper: fairTick + 6000,
                amount0Desired: 1e18,
                amount1Desired: 3000e6,
                amount0Min: 0,
                amount1Min: 0,
                recipient: recipient,
                deadline: block.timestamp
            })
        );
    }

    function _stakeCall(address from, address to, uint256 tokenId) internal pure returns (bytes memory) {
        return abi.encodeWithSelector(INonfungiblePositionManager.safeTransferFrom.selector, from, to, tokenId);
    }

    function test_GetActionTypeBySelector_PositionManagerAndFarmSelectorsNeedCalldataCheck() external view {
        bytes4[8] memory selectors = [
            INonfungiblePositionManager.mint.selector,
            INonfungiblePositionManager.increaseLiquidity.selector,
            INonfungiblePositionManager.decreaseLiquidity.selector,
            INonfungiblePositionManager.collect.selector,
            INonfungiblePositionManager.burn.selector,
            INonfungiblePositionManager.safeTransferFrom.selector,
            IMasterChefV3.withdraw.selector,
            IMasterChefV3.harvest.selector
        ];
        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee, address approvalReceiver) =
                reader.getActionTypeBySelector(protector, SLOT + 31, selectors[i]);
            assertEq(
                uint8(actionType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED), "selector not sent to calldata check"
            );
            assertEq(callee, address(0), "callee resolved before calldata check");
            assertEq(approvalReceiver, address(0), "approval receiver resolved before calldata check");
        }
    }

    function test_GetActionTypeBySelector_TransferApprovalAndFarmHelpersNotAllowed() external view {
        bytes4[6] memory selectors = [
            bytes4(keccak256("transferFrom(address,address,uint256)")),
            bytes4(keccak256("safeTransferFrom(address,address,uint256,bytes)")),
            bytes4(keccak256("approve(address,uint256)")),
            bytes4(keccak256("setApprovalForAll(address,bool)")),
            bytes4(keccak256("sweepToken(address,uint256,address)")),
            bytes4(keccak256("multicall(bytes[])"))
        ];
        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType,,) = reader.getActionTypeBySelector(protector, SLOT, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), "transfer or helper selector allowed");
        }
    }

    function test_GetActionTypeByCalldata_MintAccountedPairToProtectorAllowedOnPositionManager() external view {
        _assertAllowed(
            SLOT,
            _mintCall(token0, token1, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT,
            address(npm)
        );
    }

    function test_GetActionTypeByCalldata_MintPairWithActiveAuxTokenAllowed() external view {
        (address auxPair0, address auxPair1) = _sorted(address(weth), address(auxToken));
        _assertAllowed(
            SLOT,
            _mintCall(auxPair0, auxPair1, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT,
            address(npm)
        );
    }

    function test_GetActionTypeByCalldata_MintToOtherRecipientNotAllowed() external view {
        _assertNotAllowed(SLOT, _mintCall(token0, token1, OUTSIDER));
    }

    function test_GetActionTypeByCalldata_MintUnaccountedOrZeroTokenNotAllowed() external view {
        _assertNotAllowed(SLOT, _mintCall(JUNK_LOW, address(weth), address(protector)));
        _assertNotAllowed(SLOT, _mintCall(address(weth), JUNK_HIGH, address(protector)));
        _assertNotAllowed(SLOT, _mintCall(address(0), address(weth), address(protector)));
    }

    function test_GetActionTypeByCalldata_MintAuxTokenRemovedFromAccountingNotAllowed() external {
        _performEmergency(_auxSlotAction(""));

        (address auxPair0, address auxPair1) = _sorted(address(weth), address(auxToken));
        _assertNotAllowed(SLOT, _mintCall(auxPair0, auxPair1, address(protector)));
    }

    function test_GetActionTypeByCalldata_SlotNeverWrittenNotAllowed() external view {
        _assertNotAllowed(SLOT, _collectCall(TOKEN_ID, address(protector)));
    }

    function test_GetActionTypeByCalldata_UnboundSlotAllowsOnlyMint() external {
        _bind(SLOT, abi.encode(uint256(0)));

        _assertNotAllowed(SLOT, _collectCall(0, address(protector)));
        _assertNotAllowed(SLOT, _decreaseCall(0));
        _assertAllowed(
            SLOT,
            _mintCall(token0, token1, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT,
            address(npm)
        );
    }

    function test_GetActionTypeByCalldata_PositionGoneFromProtectorNotAllowed() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);
        npm.setOwner(TOKEN_ID, OUTSIDER);

        _assertNotAllowed(SLOT, _collectCall(TOKEN_ID, address(protector)));
        _assertNotAllowed(SLOT, _decreaseCall(TOKEN_ID));
    }

    function test_GetActionTypeByCalldata_IncreaseLiquidityHeldAccountedPositionAllowed() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);

        _assertAllowed(
            SLOT, _increaseCall(TOKEN_ID), ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, address(npm)
        );
    }

    function test_GetActionTypeByCalldata_IncreaseLiquidityOtherTokenIdNotAllowed() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);
        _heldPosition(OTHER_TOKEN_ID, fairTick - 6000, fairTick + 6000);

        _assertNotAllowed(SLOT, _increaseCall(OTHER_TOKEN_ID));
    }

    function test_GetActionTypeByCalldata_IncreaseLiquidityPositionWithUnaccountedLegNotAllowed() external {
        npm.setPosition(TOKEN_ID, _position(JUNK_LOW, address(weth), -100, 100, LIQUIDITY), address(protector));
        _bind(SLOT, abi.encode(TOKEN_ID));
        npm.setPosition(OTHER_TOKEN_ID, _position(address(weth), JUNK_HIGH, -100, 100, LIQUIDITY), address(protector));
        _bind(SLOT + 1, abi.encode(OTHER_TOKEN_ID));

        _assertNotAllowed(SLOT, _increaseCall(TOKEN_ID));
        _assertNotAllowed(SLOT + 1, _increaseCall(OTHER_TOKEN_ID));
    }

    function test_GetActionTypeByCalldata_DecreaseLiquidityHeldPositionAllowedOnlyForSlotTokenId() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);
        _heldPosition(OTHER_TOKEN_ID, fairTick - 6000, fairTick + 6000);

        _assertAllowed(
            SLOT, _decreaseCall(TOKEN_ID), ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, address(npm)
        );
        _assertNotAllowed(SLOT, _decreaseCall(OTHER_TOKEN_ID));
    }

    function test_GetActionTypeByCalldata_CollectHeldPositionAllowedOnlyToProtectorForSlotTokenId() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);
        _heldPosition(OTHER_TOKEN_ID, fairTick - 6000, fairTick + 6000);

        _assertAllowed(
            SLOT, _collectCall(TOKEN_ID, address(protector)), ActionType.ALLOWED_WITH_BALANCE_ROUNDING, address(npm)
        );
        _assertNotAllowed(SLOT, _collectCall(TOKEN_ID, OUTSIDER));
        _assertNotAllowed(SLOT, _collectCall(TOKEN_ID, address(0)));
        _assertNotAllowed(SLOT, _collectCall(OTHER_TOKEN_ID, address(protector)));
    }

    function test_GetActionTypeByCalldata_BurnHeldPositionAllowedOnlyForSlotTokenId() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);

        _assertAllowed(
            SLOT,
            abi.encodeWithSelector(INonfungiblePositionManager.burn.selector, TOKEN_ID),
            ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE,
            address(npm)
        );
        _assertNotAllowed(SLOT, abi.encodeWithSelector(INonfungiblePositionManager.burn.selector, OTHER_TOKEN_ID));
    }

    function test_GetActionTypeByCalldata_SafeTransferFromHeldPositionToMasterChefAllowedAsStake() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);

        _assertAllowed(
            SLOT,
            _stakeCall(address(protector), address(masterChef), TOKEN_ID),
            ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE,
            address(npm)
        );
    }

    function test_GetActionTypeByCalldata_SafeTransferFromAnyOtherTransferNotAllowed() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);

        _assertNotAllowed(SLOT, _stakeCall(address(protector), OUTSIDER, TOKEN_ID));
        _assertNotAllowed(SLOT, _stakeCall(OUTSIDER, address(masterChef), TOKEN_ID));
        _assertNotAllowed(SLOT, _stakeCall(address(protector), address(masterChef), OTHER_TOKEN_ID));
    }

    function test_GetActionTypeByCalldata_FarmSelectorsHeldPositionNotAllowed() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);

        _assertNotAllowed(SLOT, abi.encodeCall(IMasterChefV3.withdraw, (TOKEN_ID, address(protector))));
        _assertNotAllowed(SLOT, abi.encodeCall(IMasterChefV3.harvest, (TOKEN_ID, address(protector))));
    }

    function test_GetActionTypeByCalldata_WithdrawStakedPositionAllowedOnlyToProtectorOnMasterChef() external {
        _bindStaked(0, 0);

        _assertAllowed(
            SLOT,
            abi.encodeCall(IMasterChefV3.withdraw, (TOKEN_ID, address(protector))),
            ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT,
            address(masterChef)
        );
        _assertNotAllowed(SLOT, abi.encodeCall(IMasterChefV3.withdraw, (TOKEN_ID, OUTSIDER)));
        _assertNotAllowed(SLOT, abi.encodeCall(IMasterChefV3.withdraw, (OTHER_TOKEN_ID, address(protector))));
    }

    function test_GetActionTypeByCalldata_HarvestStakedPositionAllowedOnlyToProtectorOnMasterChef() external {
        _bindStaked(0, 0);

        _assertAllowed(
            SLOT,
            abi.encodeCall(IMasterChefV3.harvest, (TOKEN_ID, address(protector))),
            ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT,
            address(masterChef)
        );
        _assertNotAllowed(SLOT, abi.encodeCall(IMasterChefV3.harvest, (TOKEN_ID, OUTSIDER)));
        _assertNotAllowed(SLOT, abi.encodeCall(IMasterChefV3.harvest, (OTHER_TOKEN_ID, address(protector))));
    }

    function test_GetActionTypeByCalldata_CollectStakedPositionGoesThroughMasterChefToProtector() external {
        _bindStaked(0, 0);

        _assertAllowed(
            SLOT,
            _collectCall(TOKEN_ID, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            address(masterChef)
        );
        _assertNotAllowed(SLOT, _collectCall(TOKEN_ID, OUTSIDER));
        _assertNotAllowed(SLOT, _collectCall(TOKEN_ID, address(0)));
        _assertNotAllowed(SLOT, _collectCall(OTHER_TOKEN_ID, address(protector)));
    }

    function test_GetActionTypeByCalldata_PositionManagerSelectorsStakedPositionNotAllowed() external {
        _bindStaked(0, 0);

        _assertNotAllowed(SLOT, _decreaseCall(TOKEN_ID));
        _assertNotAllowed(SLOT, _increaseCall(TOKEN_ID));
        _assertNotAllowed(SLOT, abi.encodeWithSelector(INonfungiblePositionManager.burn.selector, TOKEN_ID));
        _assertNotAllowed(SLOT, _stakeCall(address(protector), address(masterChef), TOKEN_ID));
    }

    function test_CheckReaderData_NoPositionManagerRejectsEveryPayload() external {
        ProdReader1 noPancake = _pancakeReader(address(0), address(masterChef), address(reward));
        _heldPosition(TOKEN_ID, -100, 100);

        assertFalse(noPancake.checkReaderData(protector, SLOT, abi.encode(uint256(0))), "unbound slot accepted");
        assertFalse(noPancake.checkReaderData(protector, SLOT, abi.encode(TOKEN_ID)), "position accepted");
    }

    function test_CheckReaderData_PayloadNotOneWordRejected() external {
        _heldPosition(TOKEN_ID, -100, 100);

        assertFalse(reader.checkReaderData(protector, SLOT, abi.encodePacked(uint248(TOKEN_ID))), "31 bytes accepted");
        assertFalse(reader.checkReaderData(protector, SLOT, abi.encode(TOKEN_ID, uint256(0))), "64 bytes accepted");
        vm.expectRevert(bytes("E_43"));
        _bind(SLOT, abi.encode(uint8(0), TOKEN_ID));
    }

    function test_CheckReaderData_UnboundSlotAccepted() external {
        _bind(SLOT, abi.encode(uint256(0)));

        assertEq(protector.reader_data(IProtocolReaderV2(address(reader)), SLOT), abi.encode(uint256(0)));
        assertEq(_reportedCount(SLOT), 0, "unbound slot reports a position");
    }

    function test_CheckReaderData_PositionOfOthersRejected() external {
        npm.setPosition(TOKEN_ID, _position(token0, token1, -100, 100, LIQUIDITY), OUTSIDER);
        npm.setPosition(OTHER_TOKEN_ID, _position(token0, token1, -100, 100, LIQUIDITY), OUTSIDER);
        _stake(OTHER_TOKEN_ID, OUTSIDER, 0, 0);

        vm.expectRevert(bytes("E_43"));
        _bind(SLOT, abi.encode(TOKEN_ID));
        vm.expectRevert(bytes("E_43"));
        _bind(SLOT, abi.encode(OTHER_TOKEN_ID));
        vm.expectRevert(bytes("E_43"));
        _bind(SLOT, abi.encode(uint256(99)));
    }

    function test_CheckReaderData_PositionStakedByProtectorAccepted() external {
        _heldPosition(TOKEN_ID, -100, 100);
        _stake(TOKEN_ID, address(protector), 0, 0);

        _bind(SLOT, abi.encode(TOKEN_ID));

        assertEq(protector.reader_data(IProtocolReaderV2(address(reader)), SLOT), abi.encode(TOKEN_ID));
    }

    function test_CheckReaderData_TokenIdInAnotherActiveSlotRejected() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);

        vm.expectRevert(bytes("E_43"));
        _bind(SLOT + 5, abi.encode(TOKEN_ID));
    }

    function test_CheckReaderData_RebindingSameSlotAndOtherSlotsAccepted() external {
        _heldPosition(TOKEN_ID, -100, 100);
        _heldPosition(OTHER_TOKEN_ID, -100, 100);
        _bind(SLOT + 2, hex"00");
        _bind(SLOT + 4, abi.encode(OTHER_TOKEN_ID));
        _bind(RANGE_END, hex"00");
        _bind(SLOT, abi.encode(TOKEN_ID));

        _bind(SLOT, abi.encode(TOKEN_ID));

        assertEq(protector.reader_data(IProtocolReaderV2(address(reader)), SLOT), abi.encode(TOKEN_ID));
        assertFalse(reader.checkReaderData(protector, SLOT + 1, abi.encode(TOKEN_ID + 100)), "absent id accepted");
    }

    function test_CheckReaderData_FarmLookupFailureRevertsInsteadOfRejecting() external {
        _heldPosition(TOKEN_ID, -100, 100);
        vm.mockCallRevert(
            address(masterChef), abi.encodeWithSelector(IMasterChefV3.userPositionInfos.selector), bytes("farm down")
        );

        vm.expectRevert(bytes("farm down"));
        reader.checkReaderData(protector, SLOT, abi.encode(TOKEN_ID));
    }

    function test_GetActionTypeByCalldata_WithoutMasterChefHeldPositionValuedAndStakingRefused() external {
        ProdReader1 noFarm = _pancakeReader(address(npm), address(0), address(0));
        protector = _newProtector(noFarm);
        reader = noFarm;
        _heldPosition(TOKEN_ID, fairTick - 6000, fairTick + 6000);

        _bind(SLOT, abi.encode(TOKEN_ID));

        assertGt(_reported(SLOT, address(weth)), 0, "held position not valued without a farm");
        _assertNotAllowed(SLOT, _stakeCall(address(protector), address(masterChef), TOKEN_ID));
        _assertNotAllowed(SLOT, abi.encodeCall(IMasterChefV3.withdraw, (TOKEN_ID, address(protector))));
        _stake(TOKEN_ID, address(protector), 0, 0);
        assertEq(_reportedCount(SLOT), 0, "position in an unknown farm reported");
    }

    function test_AddTokenBalance_SlotActivatedWithoutDataReportsNothing() external {
        _bind(SLOT, hex"00");

        assertEq(_reportedCount(SLOT), 0);
    }

    function test_AddTokenBalance_FullRangeAtOraclePriceHoldsLiquiditySquaredAndEqualValues() external {
        npm.setPosition(TOKEN_ID, _position(token0, token1, MIN_TICK, MAX_TICK, LIQUIDITY), address(protector));
        _bind(SLOT, abi.encode(TOKEN_ID));

        uint256 wethAmount = _reported(SLOT, address(weth));
        uint256 usdcAmount = _reported(SLOT, address(usdc));

        // x * y = L^2 for a full-range position, and its two legs are worth the same at its price
        assertApproxEqRel(wethAmount * usdcAmount, uint256(LIQUIDITY) * LIQUIDITY, 1e9);
        assertApproxEqRel(_usdValue(weth, wethFeed, wethAmount), _usdValue(usdc, usdcFeed, usdcAmount), 1e9);
        assertApproxEqRel(_usdValue(usdc, usdcFeed, usdcAmount), 54_772.25e18, 1e14);
    }

    function test_AddTokenBalance_RangeAboveOraclePriceAllInToken0() external {
        npm.setPosition(
            TOKEN_ID, _position(token0, token1, fairTick + 1000, fairTick + 2000, LIQUIDITY), address(protector)
        );
        _bind(SLOT, abi.encode(TOKEN_ID));

        assertGt(_reported(SLOT, token0), 0, "range above the price holds no token0");
        assertEq(_reported(SLOT, token1), 0, "range above the price holds token1");
    }

    function test_AddTokenBalance_RangeBelowOraclePriceAllInToken1() external {
        npm.setPosition(
            TOKEN_ID, _position(token0, token1, fairTick - 2000, fairTick - 1000, LIQUIDITY), address(protector)
        );
        _bind(SLOT, abi.encode(TOKEN_ID));

        assertEq(_reported(SLOT, token0), 0, "range below the price holds token0");
        assertGt(_reported(SLOT, token1), 0, "range below the price holds no token1");
    }

    function test_AddTokenBalance_RangeEndingAtTickZeroMatchesSqrtRatioConstants() external {
        // a range on the far side of the price holds L * (sqrt(b) - sqrt(a)) of token1, or L * (1/sqrt(a) - 1/sqrt(b))
        // of token0, at the published sqrt ratios of MIN_TICK, tick 0 (2^96) and MAX_TICK
        bool token0IsWeth = token0 == address(weth);
        npm.setPosition(
            TOKEN_ID,
            _position(
                token0, token1, token0IsWeth ? int24(0) : MIN_TICK, token0IsWeth ? MAX_TICK : int24(0), LIQUIDITY
            ),
            address(protector)
        );
        _bind(SLOT, abi.encode(TOKEN_ID));

        if (token0IsWeth) {
            uint256 expected =
                Math.mulDiv(uint256(LIQUIDITY) << 96, MAX_SQRT_RATIO - (1 << 96), MAX_SQRT_RATIO) / (1 << 96);
            assertEq(_reported(SLOT, token0), expected, "token0 of [0, MAX_TICK]");
            assertEq(_reported(SLOT, token1), 0);
        } else {
            uint256 expected = uint256(LIQUIDITY) * ((1 << 96) - MIN_SQRT_RATIO) / (1 << 96);
            assertEq(_reported(SLOT, token1), expected, "token1 of [MIN_TICK, 0]");
            assertEq(_reported(SLOT, token0), 0);
        }
    }

    function test_AddTokenBalance_AdjacentRangesSumToTheirUnion() external {
        // ranges [a, b] and [b, c] on the far side of the price hold together what [a, c] holds
        bool token0IsWeth = token0 == address(weth);
        int24 a = token0IsWeth ? int24(0) : MIN_TICK;
        int24 b = token0IsWeth ? int24(524287) : int24(-524287);
        int24 c = token0IsWeth ? MAX_TICK : int24(0);
        address farToken = token0IsWeth ? token0 : token1;
        npm.setPosition(TOKEN_ID, _position(token0, token1, a, b, LIQUIDITY), address(protector));
        npm.setPosition(OTHER_TOKEN_ID, _position(token0, token1, b, c, LIQUIDITY), address(protector));
        npm.setPosition(TOKEN_ID + 2, _position(token0, token1, a, c, LIQUIDITY), address(protector));
        _bind(SLOT, abi.encode(TOKEN_ID));
        _bind(SLOT + 1, abi.encode(OTHER_TOKEN_ID));
        _bind(SLOT + 2, abi.encode(TOKEN_ID + 2));

        uint256 parts = _reported(SLOT, farToken) + _reported(SLOT + 1, farToken);

        assertApproxEqAbs(parts, _reported(SLOT + 2, farToken), 2, "adjacent ranges do not add up");
    }

    function test_AddTokenBalance_ReversedTickBoundsSameAsSorted() external {
        npm.setPosition(
            TOKEN_ID, _position(token0, token1, fairTick + 6000, fairTick - 6000, LIQUIDITY), address(protector)
        );
        npm.setPosition(
            OTHER_TOKEN_ID, _position(token0, token1, fairTick - 6000, fairTick + 6000, LIQUIDITY), address(protector)
        );
        _bind(SLOT, abi.encode(TOKEN_ID));
        _bind(SLOT + 1, abi.encode(OTHER_TOKEN_ID));

        assertEq(_reported(SLOT, token0), _reported(SLOT + 1, token0));
        assertEq(_reported(SLOT, token1), _reported(SLOT + 1, token1));
    }

    function test_AddTokenBalance_TickOutsideProtocolRangeReverts() external {
        npm.setPosition(TOKEN_ID, _position(token0, token1, MIN_TICK, MAX_TICK, LIQUIDITY), address(protector));
        _bind(SLOT, abi.encode(TOKEN_ID));
        npm.setPosition(TOKEN_ID, _position(token0, token1, MIN_TICK, MAX_TICK + 1, LIQUIDITY), address(protector));

        vm.expectRevert(bytes("T"));
        reader.getTokenBalances(protector, bytes32(uint256(1) << SLOT));
    }

    function test_AddTokenBalance_UnsortedPairFromPositionManagerReverts() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);
        npm.setPosition(
            TOKEN_ID, _position(token1, token0, fairTick - 6000, fairTick + 6000, LIQUIDITY), address(protector)
        );

        // PoolAddress.computeAddress: require(key.token0 < key.token1) without a message
        vm.expectRevert(new bytes(0));
        reader.getTokenBalances(protector, bytes32(uint256(1) << SLOT));
    }

    function test_AddTokenBalance_PoolPriceMovedPrincipalStaysAtOraclePrice() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);
        uint256 wethBefore = _reported(SLOT, address(weth));
        uint256 usdcBefore = _reported(SLOT, address(usdc));

        pool.setTick(fairTick + 5000, 0);

        assertEq(_reported(SLOT, address(weth)), wethBefore, "pool price moved the WETH principal");
        assertEq(_reported(SLOT, address(usdc)), usdcBefore, "pool price moved the USDC principal");
    }

    function test_AddTokenBalance_OraclePriceMovedPrincipalShiftsBetweenLegs() external {
        // bound by an emergency batch: a regular batch keeps its prices in transient storage for the rest of the test
        _heldPosition(TOKEN_ID, fairTick - 6000, fairTick + 6000);
        _performEmergency(_slotAction(SLOT, abi.encode(TOKEN_ID)));
        uint256 wethBefore = _reported(SLOT, address(weth));

        wethFeed.setAnswer(3300e8);

        // WETH worth more: the in-range position holds less WETH and more USDC
        assertLt(_reported(SLOT, address(weth)), wethBefore, "WETH leg did not shrink when WETH rose");
    }

    function test_AddTokenBalance_DecreasedNotCollectedOwedAmountsStillReported() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);
        bool token0IsWeth = token0 == address(weth);
        npm.setLiquidityAndOwed(TOKEN_ID, 0, token0IsWeth ? 2e18 : 6000e6, token0IsWeth ? 6000e6 : 2e18);

        assertEq(_reported(SLOT, address(weth)), 2e18, "owed WETH not reported");
        assertEq(_reported(SLOT, address(usdc)), 6000e6, "owed USDC not reported");
    }

    function test_AddTokenBalance_EmptyPositionReportsNothing() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);
        npm.setLiquidityAndOwed(TOKEN_ID, 0, 0, 0);

        assertEq(_reportedCount(SLOT), 0);
    }

    function test_AddTokenBalance_PositionBurnedOrTransferredReportsNothing() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);
        _heldPosition(OTHER_TOKEN_ID, fairTick - 6000, fairTick + 6000);
        _bind(SLOT + 1, abi.encode(OTHER_TOKEN_ID));

        npm.burn(TOKEN_ID);
        npm.setOwner(OTHER_TOKEN_ID, OUTSIDER);

        assertEq(_reportedCount(SLOT), 0, "burned position reported");
        assertEq(_reportedCount(SLOT + 1), 0, "transferred position reported");
    }

    function test_AddTokenBalance_PositionManagerRevertsNavReverts() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);
        vm.mockCallRevert(
            address(npm), abi.encodeWithSelector(INonfungiblePositionManager.positions.selector), bytes("npm down")
        );

        vm.expectRevert(bytes("npm down"));
        protector.getMainTokenTotalBalance();
    }

    function test_AddTokenBalance_CorruptedSlotPayloadReverts() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);
        vm.mockCall(
            address(protector),
            abi.encodeWithSelector(protector.reader_data.selector, address(reader), SLOT),
            abi.encode(abi.encodePacked(TOKEN_ID, uint8(0)))
        );

        vm.expectRevert(bytes("PCS: data"));
        reader.getTokenBalances(protector, bytes32(uint256(1) << SLOT));
    }

    function test_GetMainTokenTotalBalance_PositionWithAuxLegValuedThroughAuxRate() external {
        (address auxPair0, address auxPair1) = _sorted(address(weth), address(auxToken));
        _etchPool(auxPair0, auxPair1, FEE);
        npm.setPosition(TOKEN_ID, _position(auxPair0, auxPair1, MIN_TICK, MAX_TICK, LIQUIDITY), address(protector));
        int256 navBefore = protector.getMainTokenTotalBalance();

        _bind(SLOT, abi.encode(TOKEN_ID));

        uint256 auxAmount = _reported(SLOT, address(auxToken));
        uint256 wethAmount = _reported(SLOT, address(weth));
        uint256 expectedUsdc = (_usdValue(auxToken, auxFeed, auxAmount) + _usdValue(weth, wethFeed, wethAmount)) / 1e12;
        assertApproxEqRel(auxAmount * wethAmount, uint256(LIQUIDITY) * LIQUIDITY, 1e9, "full range holds L^2");
        assertApproxEqRel(_usdValue(auxToken, auxFeed, auxAmount), _usdValue(weth, wethFeed, wethAmount), 1e9);
        assertApproxEqAbs(uint256(protector.getMainTokenTotalBalance() - navBefore), expectedUsdc, 2);
    }

    function test_AddTokenBalance_FeesInRangeGlobalMinusOutsideGrowth() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);
        uint256 principal0 = _reported(SLOT, token0);
        uint256 principal1 = _reported(SLOT, token1);
        pool.setTick(fairTick, 0);
        pool.setFeeGrowthGlobal(10 * Q128, 20 * Q128);
        pool.setFeeGrowthOutside(fairTick - 6000, 3 * Q128, 4 * Q128);
        pool.setFeeGrowthOutside(fairTick + 6000, 2 * Q128, 5 * Q128);

        // in range: inside = global - below - above = 5 and 11 per unit of liquidity
        assertEq(_reported(SLOT, token0) - principal0, 5 * uint256(LIQUIDITY));
        assertEq(_reported(SLOT, token1) - principal1, 11 * uint256(LIQUIDITY));
    }

    function test_AddTokenBalance_FeesPriceBelowRangeLowerMinusUpperOutside() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);
        uint256 principal0 = _reported(SLOT, token0);
        pool.setTick(fairTick - 7000, 0);
        pool.setFeeGrowthGlobal(50 * Q128, 50 * Q128);
        pool.setFeeGrowthOutside(fairTick - 6000, 7 * Q128, 7 * Q128);
        pool.setFeeGrowthOutside(fairTick + 6000, 2 * Q128, 2 * Q128);

        assertEq(_reported(SLOT, token0) - principal0, 5 * uint256(LIQUIDITY));
    }

    function test_AddTokenBalance_FeesPriceAboveRangeUpperMinusLowerOutside() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);
        uint256 principal1 = _reported(SLOT, token1);
        pool.setTick(fairTick + 6000, 0);
        pool.setFeeGrowthGlobal(50 * Q128, 50 * Q128);
        pool.setFeeGrowthOutside(fairTick - 6000, 4 * Q128, 4 * Q128);
        pool.setFeeGrowthOutside(fairTick + 6000, 9 * Q128, 9 * Q128);

        assertEq(_reported(SLOT, token1) - principal1, 5 * uint256(LIQUIDITY));
    }

    function test_AddTokenBalance_FeesAcrossGrowthWrapCountedModulo() external {
        MockPancakeNpm.Position memory p = _position(token0, token1, fairTick - 6000, fairTick + 6000, LIQUIDITY);
        p.feeGrowthInside0LastX128 = type(uint256).max - Q128 + 1;
        p.tokensOwed0 = 7;
        npm.setPosition(TOKEN_ID, p, address(protector));
        _heldPosition(OTHER_TOKEN_ID, fairTick - 6000, fairTick + 6000);
        _bind(SLOT, abi.encode(TOKEN_ID));
        _bind(SLOT + 1, abi.encode(OTHER_TOKEN_ID));
        uint256 principal0 = _reported(SLOT + 1, token0);

        pool.setFeeGrowthGlobal(2 * Q128, 0);

        // growth from 2^256 - Q128 to 2 * Q128 is 3 per unit of liquidity, counted modulo 2^256 as the pool does
        assertEq(_reported(SLOT, token0), principal0 + 3 * uint256(LIQUIDITY) + 7);
    }

    function test_AddTokenBalance_LargeFeeGrowthExactWithoutOverflow() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);
        uint256 principal0 = _reported(SLOT, token0);
        pool.setFeeGrowthGlobal(1 << 255, 0);

        // growth times liquidity exceeds 256 bits; the fee is still exact
        assertEq(_reported(SLOT, token0) - principal0, (1 << 127) * uint256(LIQUIDITY));
    }

    function test_GetMainTokenTotalBalance_StaleFeedOfPositionTokenReverts() external {
        // bound by an emergency batch: a regular batch keeps its prices in transient storage for the rest of the test
        _heldPosition(TOKEN_ID, fairTick - 6000, fairTick + 6000);
        _performEmergency(_slotAction(SLOT, abi.encode(TOKEN_ID)));

        _staleFeed(wethFeed);

        vm.expectRevert(bytes("E_61"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetMainTokenTotalBalance_ForeignNftSentToProtectorChangesNothing() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);
        int256 navBefore = protector.getMainTokenTotalBalance();

        npm.setPosition(OTHER_TOKEN_ID, _position(token0, token1, MIN_TICK, MAX_TICK, 1), address(protector));

        assertEq(protector.getMainTokenTotalBalance(), navBefore, "unbound dust position changed NAV");
    }

    function test_AddTokenBalance_StakingLeavesPrincipalAndFeesUnchanged() external {
        _bindHeld(fairTick - 6000, fairTick + 6000);
        pool.setFeeGrowthGlobal(10 * Q128, 0);
        uint256 heldToken0 = _reported(SLOT, token0);
        uint256 heldToken1 = _reported(SLOT, token1);

        _stake(TOKEN_ID, address(protector), 0, 0);

        assertEq(_reported(SLOT, token0), heldToken0, "staking changed token0 value");
        assertEq(_reported(SLOT, token1), heldToken1, "staking changed token1 value");
        assertEq(_reported(SLOT, address(reward)), 0, "fresh stake reports CAKE");
    }

    function test_AddTokenBalance_PendingCakeNoSwapForAnHourReportsWhatHarvestPays() external {
        lmPool.setState(0, LM_LIQUIDITY, uint32(block.timestamp));
        _bindStaked(0, 0);
        vm.warp(block.timestamp + 1 hours);

        // half of the LM liquidity earns half of 0.01 CAKE per second
        assertEq(masterChef.pendingCake(TOKEN_ID), 0, "farm view already moved");
        assertEq(_reported(SLOT, address(reward)), 18e18, "accrued CAKE not reported");
        assertEq(_reported(SLOT, address(reward)), _harvestPayout(), "report differs from harvest");
    }

    function test_AddTokenBalance_PendingCakeStoredAndPendingRewardsReportedAtMostOneWeiBelowPayout() external {
        lmPool.setState(7 * Q128 + Q128 / 3, LM_LIQUIDITY, uint32(block.timestamp));
        _bindStaked(Q128 / 7, 3e18 + 1);
        masterChef.setUserPosition(TOKEN_ID, _userInfo(Q128 / 7, 3e18 + 1, 333_333_333_333_333_333));
        vm.warp(block.timestamp + 1001);

        uint256 reported = _reported(SLOT, address(reward));
        uint256 paid = _harvestPayout();

        assertLe(reported, paid, "report above the harvest payout");
        assertLe(paid - reported, 1, "report more than one wei below the payout");
    }

    function test_AddTokenBalance_PendingCakePeriodEndedSinceLastUpdateCountsUpToPeriodEnd() external {
        lmPool.setState(0, LM_LIQUIDITY, uint32(block.timestamp));
        masterChef.setPeriod(CAKE_PER_SECOND, block.timestamp + 600);
        _bindStaked(0, 0);
        vm.warp(block.timestamp + 1 hours);

        assertEq(_reported(SLOT, address(reward)), 3e18, "CAKE after the period end counted");
        assertEq(_reported(SLOT, address(reward)), _harvestPayout());
    }

    function test_AddTokenBalance_PendingCakePeriodEndedBeforeLastUpdateNoAccrual() external {
        masterChef.setPeriod(CAKE_PER_SECOND, block.timestamp - 1);
        lmPool.setState(0, LM_LIQUIDITY, uint32(block.timestamp));
        _bindStaked(0, 2e18);
        vm.warp(block.timestamp + 1 hours);

        assertEq(_reported(SLOT, address(reward)), 2e18);
        assertEq(_reported(SLOT, address(reward)), _harvestPayout());
    }

    function test_AddTokenBalance_PendingCakePriceOutOfRangeNoAccrual() external {
        lmPool.setState(0, LM_LIQUIDITY, uint32(block.timestamp));
        _bindStaked(0, 1e18);
        vm.warp(block.timestamp + 1 hours);

        pool.setTick(fairTick - 6001, 0);
        assertEq(_reported(SLOT, address(reward)), 1e18, "price below the range accrued CAKE");
        assertEq(_reported(SLOT, address(reward)), _harvestPayout());

        pool.setTick(fairTick + 6000, 0);
        assertEq(_reported(SLOT, address(reward)), 1e18, "price at the upper tick accrued CAKE");
        assertEq(_reported(SLOT, address(reward)), _harvestPayout());
    }

    function test_AddTokenBalance_PendingCakeNoLmLiquidityNoAccrual() external {
        lmPool.setState(0, 0, uint32(block.timestamp));
        _bindStaked(0, 1e18);
        vm.warp(block.timestamp + 1 hours);

        assertEq(_reported(SLOT, address(reward)), 1e18);
        assertEq(_reported(SLOT, address(reward)), _harvestPayout());
    }

    function test_AddTokenBalance_PendingCakeLmPoolUpdatedThisBlockNoAccrual() external {
        lmPool.setState(4 * Q128, LM_LIQUIDITY, uint32(block.timestamp));
        _bindStaked(0, 0);

        assertEq(_reported(SLOT, address(reward)), 4 * uint256(BOOST_LIQUIDITY));
        assertEq(_reported(SLOT, address(reward)), _harvestPayout());
    }

    function test_AddTokenBalance_PendingCakePoolWithoutLmPoolOnlyStoredReward() external {
        _bindStaked(0, 5e18);
        pool.setLmPool(address(0));
        vm.warp(block.timestamp + 1 hours);

        assertEq(_reported(SLOT, address(reward)), 5e18);
        assertEq(_reported(SLOT, address(reward)), _harvestPayout());
    }

    function test_AddTokenBalance_PendingCakeEmergencyOnlyStoredRewardAsTheFarmPays() external {
        lmPool.setState(0, LM_LIQUIDITY, uint32(block.timestamp));
        _bindStaked(0, 2e18);
        lmPool.setState(10 * Q128, LM_LIQUIDITY, uint32(block.timestamp));
        vm.warp(block.timestamp + 1 hours);

        masterChef.setEmergency(true);

        assertGt(masterChef.pendingCake(TOKEN_ID), 2e18, "farm view shows no growth, nothing to compare");
        assertEq(_reported(SLOT, address(reward)), 2e18, "emergency report includes growth the farm will not pay");
        assertEq(_reported(SLOT, address(reward)), _harvestPayout());
    }

    function test_AddTokenBalance_PendingCakeFarmShortOfCakeCappedAtFarmBalance() external {
        lmPool.setState(0, LM_LIQUIDITY, uint32(block.timestamp));
        _bindStaked(0, 0);
        vm.warp(block.timestamp + 1 hours);
        reward.burn(address(masterChef), reward.balanceOf(address(masterChef)) - 4e18);

        assertEq(_reported(SLOT, address(reward)), 4e18);
        assertEq(_reported(SLOT, address(reward)), _harvestPayout());
    }

    function test_AddTokenBalance_PendingCakeReaderWithoutCakeNoCakeEntry() external {
        ProdReader1 noCake = _pancakeReader(address(npm), address(masterChef), address(0));
        protector = _newProtector(noCake);
        reader = noCake;
        lmPool.setState(0, LM_LIQUIDITY, uint32(block.timestamp));
        _bindStaked(0, 3e18);
        vm.warp(block.timestamp + 1 hours);

        assertEq(_reported(SLOT, address(reward)), 0, "CAKE reported by a reader without CAKE");
        assertGt(_reported(SLOT, address(weth)), 0, "principal of the staked position not reported");
    }

    function test_AddTokenBalance_PendingCakeFarmOrLmPoolRevertsNavReverts() external {
        lmPool.setState(0, LM_LIQUIDITY, uint32(block.timestamp));
        _bindStaked(0, 0);
        vm.warp(block.timestamp + 1 hours);

        vm.mockCallRevert(address(masterChef), abi.encodeWithSelector(IMasterChefV3.emergency.selector), bytes("e"));
        vm.expectRevert(bytes("e"));
        protector.getMainTokenTotalBalance();
        vm.clearMockedCalls();

        vm.mockCallRevert(address(masterChef), abi.encodeWithSelector(IMasterChefV3.pendingCake.selector), bytes("p"));
        vm.expectRevert(bytes("p"));
        protector.getMainTokenTotalBalance();
        vm.clearMockedCalls();

        vm.mockCallRevert(
            address(lmPool), abi.encodeWithSelector(IPancakeV3LmPool.getRewardGrowthInside.selector), bytes("g")
        );
        vm.expectRevert(bytes("g"));
        protector.getMainTokenTotalBalance();
    }

    function _userInfo(uint256 storedGrowth, uint256 storedReward, uint128 boost)
        internal
        view
        returns (MockMasterChefV3.UserPositionInfo memory)
    {
        return MockMasterChefV3.UserPositionInfo({
            liquidity: LIQUIDITY,
            boostLiquidity: boost,
            tickLower: fairTick - 6000,
            tickUpper: fairTick + 6000,
            rewardGrowthInside: storedGrowth,
            reward: storedReward,
            user: address(protector),
            pid: PID,
            boostMultiplier: 1e12
        });
    }
}
