// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ActionType, ProtectorV2} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {INonfungiblePositionManager} from "../../../src/interfaces/aerodrome/INonfungiblePositionManager.sol";
import {ICLGauge} from "../../../src/interfaces/aerodrome/ICLGuage.sol";
import {ICLFactory} from "../../../src/interfaces/aerodrome/core/interfaces/ICLFactory.sol";
import {PancakeAerodromeTestBase} from "./PancakeAerodromeTestBase.sol";
import {MockAerodromeNpm, MockClFactory, MockClGauge, MockClPool, Q128} from "./PancakeAerodromeMocks.sol";

contract AerodromeLibraryTest is PancakeAerodromeTestBase {
    uint8 internal constant SLOT = 173;
    uint8 internal constant GEN_I = 0;
    uint8 internal constant GEN_II = 1;
    uint8 internal constant GEN_III = 2;
    int24 internal constant TICK_SPACING = 100;

    MockClFactory internal factory1;
    MockClFactory internal factory2;
    MockClFactory internal factory3;
    MockAerodromeNpm internal npm1;
    MockAerodromeNpm internal npm2;
    MockAerodromeNpm internal npm3;
    MockClPool internal pool;
    MockClGauge internal gauge;

    function _deployProtocol() internal override {
        factory1 = new MockClFactory();
        factory2 = new MockClFactory();
        factory3 = new MockClFactory();
        npm1 = new MockAerodromeNpm(address(factory1));
        npm2 = new MockAerodromeNpm(address(factory2));
        npm3 = new MockAerodromeNpm(address(factory3));
        (pool, gauge) = _poolWithGauge(factory1, token0, token1);
    }

    function _newReader() internal override returns (ProdReader1) {
        return _aerodromeReader(address(npm1), address(factory1), address(npm2), address(factory2));
    }

    function _aerodromeReader(address nfpmGen1, address factoryGen1, address nfpmGen2, address factoryGen2)
        internal
        returns (ProdReader1)
    {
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
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            nfpmGen1,
            factoryGen1,
            nfpmGen2,
            factoryGen2,
            address(npm3),
            address(factory3),
            address(0),
            address(0),
            address(0)
        );
    }

    function _poolWithGauge(MockClFactory factory, address poolToken0, address poolToken1)
        internal
        returns (MockClPool newPool, MockClGauge newGauge)
    {
        newPool = factory.createPool(poolToken0, poolToken1, TICK_SPACING);
        newPool.setTick(fairTick, 0);
        newGauge = new MockClGauge(address(reward));
        newPool.setGauge(address(newGauge));
    }

    function _position(
        address positionToken0,
        address positionToken1,
        int24 tickLower,
        int24 tickUpper,
        uint128 liquidity
    ) internal pure returns (MockAerodromeNpm.Position memory p) {
        p.token0 = positionToken0;
        p.token1 = positionToken1;
        p.tickSpacing = TICK_SPACING;
        p.tickLower = tickLower;
        p.tickUpper = tickUpper;
        p.liquidity = liquidity;
    }

    function _payload(uint8 generation, uint256 tokenId) internal pure returns (bytes memory) {
        return abi.encode(generation, tokenId);
    }

    function _heldPosition(uint256 tokenId, int24 tickLower, int24 tickUpper) internal {
        npm1.setPosition(tokenId, _position(token0, token1, tickLower, tickUpper, LIQUIDITY), address(protector));
    }

    function _bindHeld() internal {
        _heldPosition(TOKEN_ID, fairTick - 6000, fairTick + 6000);
        _bind(SLOT, _payload(GEN_I, TOKEN_ID));
    }

    function _stake(uint256 tokenId, address depositor) internal {
        npm1.setOwner(tokenId, address(gauge));
        gauge.setStake(depositor, tokenId, true);
    }

    function _bindStaked(uint256 earned) internal {
        _bindHeld();
        _stake(TOKEN_ID, address(protector));
        gauge.setEarned(TOKEN_ID, earned);
    }

    function _mockSlot(ProdReader1 slotReader, bytes memory payload) internal {
        vm.mockCall(
            address(protector),
            abi.encodeWithSelector(protector.reader_data.selector, address(slotReader), SLOT),
            abi.encode(payload)
        );
    }

    function _mintCall(address mintToken0, address mintToken1, address recipient) internal view returns (bytes memory) {
        return abi.encodeWithSelector(
            INonfungiblePositionManager.mint.selector,
            INonfungiblePositionManager.MintParams({
                token0: mintToken0,
                token1: mintToken1,
                tickSpacing: TICK_SPACING,
                tickLower: fairTick - 6000,
                tickUpper: fairTick + 6000,
                amount0Desired: 1e18,
                amount1Desired: 3000e6,
                amount0Min: 0,
                amount1Min: 0,
                recipient: recipient,
                deadline: block.timestamp,
                sqrtPriceX96: 0
            })
        );
    }

    function test_GetActionTypeBySelector_PositionManagerAndGaugeSelectorsNeedCalldataCheck() external view {
        bytes4[9] memory selectors = [
            INonfungiblePositionManager.mint.selector,
            INonfungiblePositionManager.increaseLiquidity.selector,
            INonfungiblePositionManager.decreaseLiquidity.selector,
            INonfungiblePositionManager.collect.selector,
            INonfungiblePositionManager.burn.selector,
            INonfungiblePositionManager.approve.selector,
            ICLGauge.deposit.selector,
            ICLGauge.withdraw.selector,
            ICLGauge.getReward.selector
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

    function test_GetActionTypeBySelector_TransfersAndBatchClaimsNotAllowed() external view {
        bytes4[6] memory selectors = [
            bytes4(keccak256("transferFrom(address,address,uint256)")),
            bytes4(keccak256("safeTransferFrom(address,address,uint256)")),
            bytes4(keccak256("safeTransferFrom(address,address,uint256,bytes)")),
            bytes4(keccak256("setApprovalForAll(address,bool)")),
            bytes4(keccak256("getReward(address)")),
            bytes4(keccak256("multicall(bytes[])"))
        ];
        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType,,) = reader.getActionTypeBySelector(protector, SLOT, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), "transfer or batch selector allowed");
        }
    }

    function test_GetActionTypeByCalldata_SlotNeverWrittenNothingAllowed() external view {
        _assertNotAllowed(SLOT, _mintCall(token0, token1, address(protector)));
        _assertNotAllowed(SLOT, _collectCall(TOKEN_ID, address(protector)));
    }

    function test_GetActionTypeByCalldata_UnboundSlotAllowsOnlyMintOnItsGeneration() external {
        _bind(SLOT, _payload(GEN_II, 0));

        _assertAllowed(
            SLOT,
            _mintCall(token0, token1, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT,
            address(npm2)
        );
        _assertNotAllowed(SLOT, _collectCall(0, address(protector)));
        _assertNotAllowed(SLOT, abi.encodeCall(ICLGauge.deposit, (0)));
    }

    function test_GetActionTypeByCalldata_MintToOtherRecipientOrWithUnaccountedTokenNotAllowed() external {
        _bind(SLOT, _payload(GEN_I, 0));

        _assertNotAllowed(SLOT, _mintCall(token0, token1, OUTSIDER));
        _assertNotAllowed(SLOT, _mintCall(JUNK_LOW, address(weth), address(protector)));
        _assertNotAllowed(SLOT, _mintCall(address(weth), JUNK_HIGH, address(protector)));
        _assertNotAllowed(SLOT, _mintCall(address(0), address(weth), address(protector)));
    }

    function test_GetActionTypeByCalldata_MintBoundSlotStillAllowedOnItsPositionManager() external {
        _bindHeld();

        _assertAllowed(
            SLOT,
            _mintCall(token0, token1, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT,
            address(npm1)
        );
    }

    function test_GetActionTypeByCalldata_IncreaseLiquidityHeldAccountedPositionAllowedOnlyForSlotTokenId() external {
        _bindHeld();
        _heldPosition(OTHER_TOKEN_ID, fairTick - 6000, fairTick + 6000);

        _assertAllowed(
            SLOT, _increaseCall(TOKEN_ID), ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, address(npm1)
        );
        _assertNotAllowed(SLOT, _increaseCall(OTHER_TOKEN_ID));
    }

    function test_GetActionTypeByCalldata_IncreaseLiquidityPositionWithUnaccountedLegNotAllowed() external {
        npm1.setPosition(TOKEN_ID, _position(JUNK_LOW, address(weth), -100, 100, LIQUIDITY), address(protector));
        _bind(SLOT, _payload(GEN_I, TOKEN_ID));
        npm1.setPosition(OTHER_TOKEN_ID, _position(address(weth), JUNK_HIGH, -100, 100, LIQUIDITY), address(protector));
        _bind(SLOT + 1, _payload(GEN_I, OTHER_TOKEN_ID));

        _assertNotAllowed(SLOT, _increaseCall(TOKEN_ID));
        _assertNotAllowed(SLOT + 1, _increaseCall(OTHER_TOKEN_ID));
    }

    function test_GetActionTypeByCalldata_DecreaseLiquidityHeldPositionAllowedOnlyForSlotTokenId() external {
        _bindHeld();

        _assertAllowed(
            SLOT, _decreaseCall(TOKEN_ID), ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, address(npm1)
        );
        _assertNotAllowed(SLOT, _decreaseCall(OTHER_TOKEN_ID));
    }

    function test_GetActionTypeByCalldata_LiquidityActionsStakedPositionNotAllowed() external {
        _bindStaked(0);

        _assertNotAllowed(SLOT, _decreaseCall(TOKEN_ID));
        _assertNotAllowed(SLOT, _increaseCall(TOKEN_ID));
    }

    function test_GetActionTypeByCalldata_CollectAllowedOnlyToProtectorForSlotTokenId() external {
        _bindHeld();

        _assertAllowed(
            SLOT, _collectCall(TOKEN_ID, address(protector)), ActionType.ALLOWED_WITH_BALANCE_ROUNDING, address(npm1)
        );
        _assertNotAllowed(SLOT, _collectCall(TOKEN_ID, OUTSIDER));
        _assertNotAllowed(SLOT, _collectCall(TOKEN_ID, address(0)));
        _assertNotAllowed(SLOT, _collectCall(OTHER_TOKEN_ID, address(protector)));
    }

    function test_GetActionTypeByCalldata_BurnAllowedOnlyForSlotTokenId() external {
        _bindHeld();

        _assertAllowed(
            SLOT,
            abi.encodeWithSelector(INonfungiblePositionManager.burn.selector, TOKEN_ID),
            ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE,
            address(npm1)
        );
        _assertNotAllowed(SLOT, abi.encodeWithSelector(INonfungiblePositionManager.burn.selector, OTHER_TOKEN_ID));
    }

    function test_GetActionTypeByCalldata_ApproveHeldPositionToItsPoolGaugeAllowedWithoutBalanceChange() external {
        _bindHeld();

        _assertAllowed(
            SLOT,
            abi.encodeCall(INonfungiblePositionManager.approve, (address(gauge), TOKEN_ID)),
            ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE,
            address(npm1)
        );
    }

    function test_GetActionTypeByCalldata_ApproveAnyOtherSpenderOrTokenNotAllowed() external {
        _bindHeld();
        (, MockClGauge otherGauge) = _poolWithGauge(factory2, token0, token1);

        _assertNotAllowed(SLOT, abi.encodeCall(INonfungiblePositionManager.approve, (OUTSIDER, TOKEN_ID)));
        _assertNotAllowed(SLOT, abi.encodeCall(INonfungiblePositionManager.approve, (address(otherGauge), TOKEN_ID)));
        _assertNotAllowed(SLOT, abi.encodeCall(INonfungiblePositionManager.approve, (address(gauge), OTHER_TOKEN_ID)));
    }

    function test_GetActionTypeByCalldata_ApproveStakedPositionOrPoolWithoutGaugeNotAllowed() external {
        _bindStaked(0);
        factory1.createPool(token0, token1, 1);
        MockAerodromeNpm.Position memory noGauge = _position(token0, token1, -100, 100, LIQUIDITY);
        noGauge.tickSpacing = 1;
        npm1.setPosition(OTHER_TOKEN_ID, noGauge, address(protector));
        _bind(SLOT + 1, _payload(GEN_I, OTHER_TOKEN_ID));

        _assertNotAllowed(SLOT, abi.encodeCall(INonfungiblePositionManager.approve, (address(gauge), TOKEN_ID)));
        _assertNotAllowed(SLOT + 1, abi.encodeCall(INonfungiblePositionManager.approve, (address(0), OTHER_TOKEN_ID)));
    }

    function test_GetActionTypeByCalldata_DepositHeldPositionWithAccountedRewardAllowedOnGauge() external {
        _bindHeld();

        _assertAllowed(
            SLOT,
            abi.encodeCall(ICLGauge.deposit, (TOKEN_ID)),
            ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT,
            address(gauge)
        );
    }

    function test_GetActionTypeByCalldata_DepositUnaccountedRewardTokenOrOtherTokenIdNotAllowed() external {
        _bindHeld();

        _assertNotAllowed(SLOT, abi.encodeCall(ICLGauge.deposit, (OTHER_TOKEN_ID)));
        gauge.setRewardToken(JUNK_HIGH);
        _assertNotAllowed(SLOT, abi.encodeCall(ICLGauge.deposit, (TOKEN_ID)));
    }

    function test_GetActionTypeByCalldata_GaugeActionsAlreadyStakedDepositOrPoolWithoutGaugeNotAllowed() external {
        _bindStaked(0);
        _assertNotAllowed(SLOT, abi.encodeCall(ICLGauge.deposit, (TOKEN_ID)));

        pool.setGauge(address(0));
        _assertNotAllowed(SLOT, abi.encodeCall(ICLGauge.withdraw, (TOKEN_ID)));
    }

    function test_GetActionTypeByCalldata_WithdrawAndGetRewardStakedPositionAllowedOnGauge() external {
        _bindStaked(0);

        _assertAllowed(
            SLOT,
            abi.encodeCall(ICLGauge.withdraw, (TOKEN_ID)),
            ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT,
            address(gauge)
        );
        _assertAllowed(
            SLOT,
            abi.encodeCall(ICLGauge.getReward, (TOKEN_ID)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            address(gauge)
        );
    }

    function test_GetActionTypeByCalldata_WithdrawAndGetRewardAllowedAfterRewardTokenLeftAccounting() external {
        _bindStaked(0);
        gauge.setRewardToken(JUNK_HIGH);

        _assertAllowed(
            SLOT,
            abi.encodeCall(ICLGauge.withdraw, (TOKEN_ID)),
            ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT,
            address(gauge)
        );
        _assertAllowed(
            SLOT,
            abi.encodeCall(ICLGauge.getReward, (TOKEN_ID)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            address(gauge)
        );
    }

    function test_GetActionTypeByCalldata_WithdrawAndGetRewardNotStakedOrOtherTokenIdNotAllowed() external {
        _bindHeld();

        _assertNotAllowed(SLOT, abi.encodeCall(ICLGauge.withdraw, (TOKEN_ID)));
        _assertNotAllowed(SLOT, abi.encodeCall(ICLGauge.getReward, (TOKEN_ID)));
        _stake(TOKEN_ID, address(protector));
        _assertNotAllowed(SLOT, abi.encodeCall(ICLGauge.withdraw, (OTHER_TOKEN_ID)));
        _assertNotAllowed(SLOT, abi.encodeCall(ICLGauge.getReward, (OTHER_TOKEN_ID)));
    }

    function test_GetActionTypeByCalldata_UnsupportedSelectorNotAllowed() external {
        _bindHeld();

        (ActionType actionType,,) = reader.getActionTypeByCalldata(
            protector,
            SLOT,
            abi.encodeWithSignature("transferFrom(address,address,uint256)", address(protector), OUTSIDER, TOKEN_ID)
        );

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
    }

    function test_GetActionTypeByCalldata_GenerationWithoutFactoryGaugeActionsNotAllowed() external {
        ProdReader1 noFactory = _aerodromeReader(address(npm1), address(0), address(0), address(0));
        _heldPosition(TOKEN_ID, -100, 100);
        _mockSlot(noFactory, _payload(GEN_I, TOKEN_ID));

        (ActionType approveType,,) = noFactory.getActionTypeByCalldata(
            protector, SLOT, abi.encodeCall(INonfungiblePositionManager.approve, (address(gauge), TOKEN_ID))
        );
        (ActionType depositType,,) =
            noFactory.getActionTypeByCalldata(protector, SLOT, abi.encodeCall(ICLGauge.deposit, (TOKEN_ID)));

        assertEq(uint8(approveType), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(depositType), uint8(ActionType.NOT_ALLOWED));
    }

    function test_CheckReaderData_MalformedPayloadOrUnknownGenerationRejected() external {
        _heldPosition(TOKEN_ID, -100, 100);

        assertFalse(reader.checkReaderData(protector, SLOT, abi.encode(TOKEN_ID)), "one-word payload accepted");
        assertFalse(reader.checkReaderData(protector, SLOT, abi.encode(uint8(3), TOKEN_ID)), "generation 3 accepted");
        vm.expectRevert(bytes("E_43"));
        _bind(SLOT, abi.encode(GEN_I, TOKEN_ID, uint256(0)));
    }

    function test_CheckReaderData_GenerationNotConfiguredRejected() external {
        ProdReader1 halfConfigured = _aerodromeReader(address(npm1), address(0), address(0), address(factory2));
        _heldPosition(TOKEN_ID, -100, 100);

        assertFalse(
            halfConfigured.checkReaderData(protector, SLOT, _payload(GEN_I, 0)), "generation without factory accepted"
        );
        assertFalse(
            halfConfigured.checkReaderData(protector, SLOT, _payload(GEN_II, 0)), "generation without NPM accepted"
        );
    }

    function test_CheckReaderData_UnboundSlotAccepted() external {
        _bind(SLOT, _payload(GEN_III, 0));

        assertEq(protector.reader_data(IProtocolReaderV2(address(reader)), SLOT), _payload(GEN_III, 0));
        assertEq(_reportedCount(SLOT), 0);
    }

    function test_CheckReaderData_HeldOrStakedByProtectorAccepted() external {
        _heldPosition(TOKEN_ID, -100, 100);
        _heldPosition(OTHER_TOKEN_ID, -100, 100);
        _stake(OTHER_TOKEN_ID, address(protector));

        _bind(SLOT, _payload(GEN_I, TOKEN_ID));
        _bind(SLOT + 1, _payload(GEN_I, OTHER_TOKEN_ID));

        assertEq(protector.reader_data(IProtocolReaderV2(address(reader)), SLOT + 1), _payload(GEN_I, OTHER_TOKEN_ID));
    }

    function test_CheckReaderData_PositionOfOthersRejected() external {
        npm1.setPosition(TOKEN_ID, _position(token0, token1, -100, 100, LIQUIDITY), OUTSIDER);
        npm1.setPosition(OTHER_TOKEN_ID, _position(token0, token1, -100, 100, LIQUIDITY), OUTSIDER);
        _stake(OTHER_TOKEN_ID, OUTSIDER);
        MockAerodromeNpm.Position memory noPool = _position(token0, token1, -100, 100, LIQUIDITY);
        noPool.tickSpacing = 3000;
        npm1.setPosition(OTHER_TOKEN_ID + 1, noPool, OUTSIDER);

        vm.expectRevert(bytes("E_43"));
        _bind(SLOT, _payload(GEN_I, TOKEN_ID));
        vm.expectRevert(bytes("E_43"));
        _bind(SLOT, _payload(GEN_I, OTHER_TOKEN_ID));
        vm.expectRevert(bytes("E_43"));
        _bind(SLOT, _payload(GEN_I, OTHER_TOKEN_ID + 1));
        vm.expectRevert(bytes("E_43"));
        _bind(SLOT, _payload(GEN_I, 99));
    }

    function test_CheckReaderData_GenerationPicksPositionManager() external {
        _poolWithGauge(factory3, token0, token1);
        npm1.setPosition(TOKEN_ID, _position(token0, token1, -100, 100, LIQUIDITY), OUTSIDER);
        npm3.setPosition(TOKEN_ID, _position(token0, token1, -100, 100, LIQUIDITY), address(protector));

        vm.expectRevert(bytes("E_43"));
        _bind(SLOT, _payload(GEN_I, TOKEN_ID));
        _bind(SLOT, _payload(GEN_III, TOKEN_ID));

        assertEq(protector.reader_data(IProtocolReaderV2(address(reader)), SLOT), _payload(GEN_III, TOKEN_ID));
    }

    function test_CheckReaderData_SamePayloadInAnotherActiveSlotRejected() external {
        _bindHeld();

        vm.expectRevert(bytes("E_43"));
        _bind(SLOT + 7, _payload(GEN_I, TOKEN_ID));
    }

    function test_CheckReaderData_SameIdOtherGenerationRebindAndSparseSlotsAccepted() external {
        _poolWithGauge(factory2, token0, token1);
        _heldPosition(TOKEN_ID, -100, 100);
        npm2.setPosition(TOKEN_ID, _position(token0, token1, -100, 100, LIQUIDITY), address(protector));
        _bind(SLOT + 3, hex"00");
        _bind(SLOT + 5, _payload(GEN_II, TOKEN_ID));
        _bind(SLOT + 40, hex"00");
        _bind(SLOT, _payload(GEN_I, TOKEN_ID));

        _bind(SLOT, _payload(GEN_I, TOKEN_ID));

        assertEq(protector.reader_data(IProtocolReaderV2(address(reader)), SLOT), _payload(GEN_I, TOKEN_ID));
        assertEq(protector.reader_data(IProtocolReaderV2(address(reader)), SLOT + 5), _payload(GEN_II, TOKEN_ID));
    }

    function test_AddTokenBalance_SlotActivatedWithoutDataOrUnboundReportsNothing() external {
        _bind(SLOT, hex"00");
        _bind(SLOT + 1, _payload(GEN_I, 0));

        assertEq(_reportedCount(SLOT), 0);
        assertEq(_reportedCount(SLOT + 1), 0);
    }

    function test_AddTokenBalance_CorruptedSlotPayloadReverts() external {
        _bindHeld();
        _mockSlot(reader, abi.encode(uint8(5), TOKEN_ID));

        vm.expectRevert(bytes("AERO: data"));
        reader.getTokenBalances(protector, bytes32(uint256(1) << SLOT));
    }

    function test_AddTokenBalance_FullRangeAtOraclePriceHoldsLiquiditySquaredAndEqualValues() external {
        npm1.setPosition(TOKEN_ID, _position(token0, token1, MIN_TICK, MAX_TICK, LIQUIDITY), address(protector));
        _bind(SLOT, _payload(GEN_I, TOKEN_ID));

        uint256 wethAmount = _reported(SLOT, address(weth));
        uint256 usdcAmount = _reported(SLOT, address(usdc));

        // x * y = L^2 for a full-range position, and its two legs are worth the same at its price
        assertApproxEqRel(wethAmount * usdcAmount, uint256(LIQUIDITY) * LIQUIDITY, 1e9);
        assertApproxEqRel(_usdValue(weth, wethFeed, wethAmount), _usdValue(usdc, usdcFeed, usdcAmount), 1e9);
    }

    function test_AddTokenBalance_RangeEndingAtTickZeroMatchesSqrtRatioConstants() external {
        bool token0IsWeth = token0 == address(weth);
        npm1.setPosition(
            TOKEN_ID,
            _position(
                token0, token1, token0IsWeth ? int24(0) : MIN_TICK, token0IsWeth ? MAX_TICK : int24(0), LIQUIDITY
            ),
            address(protector)
        );
        _bind(SLOT, _payload(GEN_I, TOKEN_ID));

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
        bool token0IsWeth = token0 == address(weth);
        int24 a = token0IsWeth ? int24(0) : MIN_TICK;
        int24 b = token0IsWeth ? int24(524287) : int24(-524287);
        int24 c = token0IsWeth ? MAX_TICK : int24(0);
        address farToken = token0IsWeth ? token0 : token1;
        npm1.setPosition(TOKEN_ID, _position(token0, token1, a, b, LIQUIDITY), address(protector));
        npm1.setPosition(OTHER_TOKEN_ID, _position(token0, token1, b, c, LIQUIDITY), address(protector));
        npm1.setPosition(TOKEN_ID + 2, _position(token0, token1, a, c, LIQUIDITY), address(protector));
        _bind(SLOT, _payload(GEN_I, TOKEN_ID));
        _bind(SLOT + 1, _payload(GEN_I, OTHER_TOKEN_ID));
        _bind(SLOT + 2, _payload(GEN_I, TOKEN_ID + 2));

        uint256 parts = _reported(SLOT, farToken) + _reported(SLOT + 1, farToken);

        assertApproxEqAbs(parts, _reported(SLOT + 2, farToken), 2, "adjacent ranges do not add up");
    }

    function test_AddTokenBalance_ReversedTickBoundsSameAsSorted() external {
        npm1.setPosition(
            TOKEN_ID, _position(token0, token1, fairTick + 6000, fairTick - 6000, LIQUIDITY), address(protector)
        );
        _heldPosition(OTHER_TOKEN_ID, fairTick - 6000, fairTick + 6000);
        _bind(SLOT, _payload(GEN_I, TOKEN_ID));
        _bind(SLOT + 1, _payload(GEN_I, OTHER_TOKEN_ID));

        assertEq(_reported(SLOT, token0), _reported(SLOT + 1, token0));
        assertEq(_reported(SLOT, token1), _reported(SLOT + 1, token1));
    }

    function test_AddTokenBalance_TickOutsideProtocolRangeReverts() external {
        npm1.setPosition(TOKEN_ID, _position(token0, token1, MIN_TICK, MAX_TICK, LIQUIDITY), address(protector));
        _bind(SLOT, _payload(GEN_I, TOKEN_ID));
        npm1.setPosition(TOKEN_ID, _position(token0, token1, MIN_TICK - 1, MAX_TICK, LIQUIDITY), address(protector));

        vm.expectRevert(bytes("T"));
        reader.getTokenBalances(protector, bytes32(uint256(1) << SLOT));
    }

    function test_AddTokenBalance_UnsortedPairFromPositionManagerReverts() external {
        _bindHeld();
        npm1.setPosition(
            TOKEN_ID, _position(token1, token0, fairTick - 6000, fairTick + 6000, LIQUIDITY), address(protector)
        );

        // PoolAddress.computeAddress: require(key.token0 < key.token1) without a message
        vm.expectRevert(new bytes(0));
        reader.getTokenBalances(protector, bytes32(uint256(1) << SLOT));
    }

    function test_AddTokenBalance_PoolPriceMovedPrincipalStaysAtOraclePrice() external {
        _bindHeld();
        uint256 wethBefore = _reported(SLOT, address(weth));
        uint256 usdcBefore = _reported(SLOT, address(usdc));

        pool.setTick(fairTick - 5000, 0);

        assertEq(_reported(SLOT, address(weth)), wethBefore, "pool price moved the WETH principal");
        assertEq(_reported(SLOT, address(usdc)), usdcBefore, "pool price moved the USDC principal");
    }

    function test_AddTokenBalance_HeldFeesFromThePoolAtTheFactoryCloneAddress() external {
        _bindHeld();
        uint256 principal0 = _reported(SLOT, token0);
        uint256 principal1 = _reported(SLOT, token1);
        pool.setFeeGrowthGlobal(10 * Q128, 20 * Q128);
        pool.setFeeGrowthOutside(fairTick - 6000, 3 * Q128, 4 * Q128);
        pool.setFeeGrowthOutside(fairTick + 6000, 2 * Q128, 5 * Q128);

        assertEq(_reported(SLOT, token0) - principal0, 5 * uint256(LIQUIDITY));
        assertEq(_reported(SLOT, token1) - principal1, 11 * uint256(LIQUIDITY));
    }

    function test_AddTokenBalance_HeldFeesOutsideRangeFromOutsideGrowth() external {
        _bindHeld();
        uint256 principal0 = _reported(SLOT, token0);
        uint256 principal1 = _reported(SLOT, token1);
        pool.setFeeGrowthGlobal(50 * Q128, 50 * Q128);
        pool.setFeeGrowthOutside(fairTick - 6000, 7 * Q128, 4 * Q128);
        pool.setFeeGrowthOutside(fairTick + 6000, 2 * Q128, 9 * Q128);

        pool.setTick(fairTick - 6001, 0);
        assertEq(_reported(SLOT, token0) - principal0, 5 * uint256(LIQUIDITY), "fees below the range");
        pool.setTick(fairTick + 6000, 0);
        assertEq(_reported(SLOT, token1) - principal1, 5 * uint256(LIQUIDITY), "fees above the range");
    }

    function test_AddTokenBalance_HeldFeesAcrossGrowthWrapAndLargeGrowthExact() external {
        MockAerodromeNpm.Position memory p = _position(token0, token1, fairTick - 6000, fairTick + 6000, LIQUIDITY);
        p.feeGrowthInside0LastX128 = type(uint256).max - Q128 + 1;
        npm1.setPosition(TOKEN_ID, p, address(protector));
        _heldPosition(OTHER_TOKEN_ID, fairTick - 6000, fairTick + 6000);
        _bind(SLOT, _payload(GEN_I, TOKEN_ID));
        _bind(SLOT + 1, _payload(GEN_I, OTHER_TOKEN_ID));
        uint256 principal0 = _reported(SLOT + 1, token0);

        pool.setFeeGrowthGlobal(2 * Q128, 1 << 255);

        assertEq(_reported(SLOT, token0), principal0 + 3 * uint256(LIQUIDITY), "fees across the wrap");
        assertEq(_reported(SLOT + 1, token1), _reported(SLOT, token1), "large growth differs between twin positions");
        assertGe(_reported(SLOT + 1, token1), (1 << 127) * uint256(LIQUIDITY), "large fee growth lost");
    }

    function test_AddTokenBalance_DecreasedNotCollectedOwedAmountsStillReported() external {
        _bindHeld();
        bool token0IsWeth = token0 == address(weth);
        npm1.setLiquidityAndOwed(TOKEN_ID, 0, token0IsWeth ? 2e18 : 6000e6, token0IsWeth ? 6000e6 : 2e18);

        assertEq(_reported(SLOT, address(weth)), 2e18, "owed WETH not reported");
        assertEq(_reported(SLOT, address(usdc)), 6000e6, "owed USDC not reported");
    }

    function test_AddTokenBalance_EmptyBurnedOrTransferredReportsNothing() external {
        _bindHeld();
        _heldPosition(OTHER_TOKEN_ID, -100, 100);
        _bind(SLOT + 1, _payload(GEN_I, OTHER_TOKEN_ID));
        _heldPosition(TOKEN_ID + 2, -100, 100);
        _bind(SLOT + 2, _payload(GEN_I, TOKEN_ID + 2));

        npm1.setLiquidityAndOwed(TOKEN_ID, 0, 0, 0);
        npm1.burn(OTHER_TOKEN_ID);
        npm1.setOwner(TOKEN_ID + 2, OUTSIDER);

        assertEq(_reportedCount(SLOT), 0, "empty position reported");
        assertEq(_reportedCount(SLOT + 1), 0, "burned position reported");
        assertEq(_reportedCount(SLOT + 2), 0, "transferred position reported");
    }

    function test_AddTokenBalance_PositionManagerRevertsNavReverts() external {
        _bindHeld();
        vm.mockCallRevert(
            address(npm1), abi.encodeWithSelector(INonfungiblePositionManager.positions.selector), bytes("npm down")
        );

        vm.expectRevert(bytes("npm down"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetMainTokenTotalBalance_StaleFeedOfPositionTokenReverts() external {
        // bound by an emergency batch: a regular batch keeps its prices in transient storage for the rest of the test
        _heldPosition(TOKEN_ID, fairTick - 6000, fairTick + 6000);
        _performEmergency(_slotAction(SLOT, _payload(GEN_I, TOKEN_ID)));

        _staleFeed(usdcFeed);

        vm.expectRevert(bytes("E_61"));
        protector.getMainTokenTotalBalance();
    }

    function test_AddTokenBalance_StakedPrincipalWithoutFeesPlusEarnedReward() external {
        _bindHeld();
        uint256 principal0 = _reported(SLOT, token0);
        uint256 principal1 = _reported(SLOT, token1);
        _stake(TOKEN_ID, address(protector));
        gauge.setEarned(TOKEN_ID, 4e18);

        // Slipstream pays the swap fees of staked liquidity to the gauge, the owner earns only emissions
        pool.setFeeGrowthGlobal(10 * Q128, 10 * Q128);

        assertEq(_reported(SLOT, token0), principal0, "staked position reports swap fees or lost principal");
        assertEq(_reported(SLOT, token1), principal1, "staked position reports swap fees or lost principal");
        assertEq(_reported(SLOT, address(reward)), 4e18, "earned reward not reported");
    }

    function test_AddTokenBalance_StakedWithoutLiquidityOnlyReward() external {
        _bindStaked(1e18);
        npm1.setLiquidityAndOwed(TOKEN_ID, 0, 0, 0);

        assertEq(_reported(SLOT, token0), 0);
        assertEq(_reported(SLOT, token1), 0);
        assertEq(_reported(SLOT, address(reward)), 1e18);
    }

    function test_AddTokenBalance_StakedGaugeWithoutRewardTokenOnlyPrincipal() external {
        _bindStaked(1e18);
        gauge.setRewardToken(address(0));

        assertEq(_reported(SLOT, address(reward)), 0);
        assertGt(_reported(SLOT, address(weth)), 0);
    }

    function test_AddTokenBalance_StakedRewardTokenUnaccountedRewardDroppedPrincipalKept() external {
        _bindStaked(1e18);
        gauge.setRewardToken(JUNK_HIGH);

        assertEq(_reportedCount(SLOT), 2, "unaccounted reward kept or principal lost");
        assertGt(_reported(SLOT, address(weth)), 0);
    }

    function test_AddTokenBalance_StakedFullRangeSameMathAsHeld() external {
        npm1.setPosition(TOKEN_ID, _position(token0, token1, MIN_TICK, MAX_TICK, LIQUIDITY), address(protector));
        _bind(SLOT, _payload(GEN_I, TOKEN_ID));
        uint256 heldWeth = _reported(SLOT, address(weth));
        _stake(TOKEN_ID, address(protector));

        assertEq(_reported(SLOT, address(weth)), heldWeth);
    }

    function test_AddTokenBalance_StakedByOthersOrGaugeGoneReportsNothing() external {
        _bindStaked(1e18);
        gauge.setStake(address(protector), TOKEN_ID, false);
        gauge.setStake(OUTSIDER, TOKEN_ID, true);
        assertEq(_reportedCount(SLOT), 0, "position staked by someone else reported");

        gauge.setStake(address(protector), TOKEN_ID, true);
        pool.setGauge(address(0));
        assertEq(_reportedCount(SLOT), 0, "position of a pool without gauge reported");
    }

    function test_AddTokenBalance_GenerationWithoutFactoryStakedPositionNotFound() external {
        ProdReader1 noFactory = _aerodromeReader(address(npm1), address(0), address(0), address(0));
        _heldPosition(TOKEN_ID, -100, 100);
        _stake(TOKEN_ID, address(protector));
        _mockSlot(noFactory, _payload(GEN_I, TOKEN_ID));

        (IERC20Extended[] memory tokens,,) = noFactory.getTokenBalances(protector, bytes32(uint256(1) << SLOT));

        assertEq(tokens.length, 0);
    }

    function test_AddTokenBalance_GaugeOrFactoryRevertsNavReverts() external {
        _bindStaked(1e18);

        vm.mockCallRevert(address(gauge), abi.encodeWithSelector(ICLGauge.earned.selector), bytes("gauge down"));
        vm.expectRevert(bytes("gauge down"));
        protector.getMainTokenTotalBalance();
        vm.clearMockedCalls();

        bytes memory getPool = abi.encodeWithSelector(ICLFactory.getPool.selector);
        vm.mockCallRevert(address(factory1), getPool, bytes("factory down"));
        vm.expectRevert(bytes("factory down"));
        protector.getMainTokenTotalBalance();
    }

    function test_AddTokenBalance_GenerationIIIValuedFromItsOwnManagerAndGauge() external {
        (MockClPool pool3, MockClGauge gauge3) = _poolWithGauge(factory3, token0, token1);
        npm1.setPosition(TOKEN_ID, _position(token0, token1, MIN_TICK, MAX_TICK, 1), OUTSIDER);
        npm3.setPosition(TOKEN_ID, _position(token0, token1, MIN_TICK, MAX_TICK, LIQUIDITY), address(protector));
        _bind(SLOT, _payload(GEN_III, TOKEN_ID));
        uint256 heldToken1 = _reported(SLOT, token1);
        uint256 principalWeth = _reported(SLOT, address(weth));

        pool3.setFeeGrowthGlobal(0, 2 * Q128);

        assertEq(_reported(SLOT, token1), heldToken1 + 2 * uint256(LIQUIDITY), "gen III fees not read from its pool");

        npm3.setOwner(TOKEN_ID, address(gauge3));
        gauge3.setStake(address(protector), TOKEN_ID, true);
        gauge3.setEarned(TOKEN_ID, 9e18);

        assertEq(_reported(SLOT, address(reward)), 9e18, "gen III reward not read from the gen III gauge");
        assertEq(_reported(SLOT, address(weth)), principalWeth, "gen III staked principal not read from its manager");
    }
}
