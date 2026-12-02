// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {MockProtectorTestBase, MainTokenKind, ProtectorParams} from "../../helpers/MockProtectorTestBase.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";
import {MockDex} from "../utils/MockDex.sol";
import {MockFlashLender} from "../utils/MockFlashLender.sol";
import {MockProtocolReader} from "../utils/MockProtocolReader.sol";
import {GuardHandler} from "./GuardHandler.sol";

abstract contract GuardInvariantsBase is MockProtectorTestBase {
    uint8 internal constant DEX_INDEX = 0;
    uint8 internal constant LENDER_INDEX = 1;

    GuardHandler internal handler;
    MockProtocolReader internal reader;

    function _getMainTokenKind() internal pure virtual returns (MainTokenKind);

    function setUp() public {
        ProtectorParams memory params = ProtectorParams(_getMainTokenKind(), 0, 0, 0, 0, 0, type(uint128).max);
        _deployTokens(params);
        bool isMainTokenListed = address(mainToken) == address(usdc) || address(mainToken) == address(weth);
        MockToken[] memory dexTokens = new MockToken[](isMainTokenListed ? 2 : 3);
        MockPriceFeed[] memory dexFeeds = new MockPriceFeed[](dexTokens.length);
        (dexTokens[0], dexFeeds[0]) = (weth, wethFeed);
        (dexTokens[1], dexFeeds[1]) = (usdc, usdcFeed);
        if (!isMainTokenListed) (dexTokens[2], dexFeeds[2]) = (mainToken, mainTokenFeed);
        MockDex dex = new MockDex(dexTokens, dexFeeds, makeAddr("accomplice"));
        reader = new MockProtocolReader(dex, new MockFlashLender());
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = reader;
        bytes32[] memory permissions = new bytes32[](1);
        permissions[0] = bytes32((uint256(1) << DEX_INDEX) | (uint256(1) << LENDER_INDEX));
        _deployProtector(params, readers, permissions);

        uint256 oneMillionUsd = 1_000_000 * 10 ** mainToken.decimals() * 1e8 / uint256(mainTokenFeed.answer());
        address[] memory holders = new address[](3);
        for (uint256 i = 0; i < 3; i++) {
            address holder = makeAddr(string.concat("holder", vm.toString(i)));
            holders[i] = holder;
            mainToken.mint(holder, oneMillionUsd);
            vm.prank(holder);
            mainToken.approve(address(protector), oneMillionUsd);
            vm.prank(PLATFORM);
            protector.increaseUserLiquidity(oneMillionUsd, holder, "");
        }
        weth.mint(address(protector), 100e18);
        usdc.mint(address(protector), 300_000e6);
        vm.deal(address(protector), 10 ether);
        vm.prank(address(protector));
        mainToken.approve(address(protector), type(uint256).max);

        ProtocolAction[] memory activations = new ProtocolAction[](2);
        activations[0] = _activateContract(DEX_INDEX, hex"01");
        activations[1] = _activateContract(LENDER_INDEX, hex"01");
        vm.prank(PILOT);
        protector.performMultipleActions(activations, "");

        uint8 tokenCount = protector.TOKEN_COUNT();
        MockToken[] memory protectorTokens = new MockToken[](tokenCount);
        MockPriceFeed[] memory protectorFeeds = new MockPriceFeed[](tokenCount);
        for (uint8 i = 0; i < tokenCount; i++) {
            protectorTokens[i] = MockToken(address(protector.getToken(i).token));
            protectorFeeds[i] = MockPriceFeed(address(protector.getToken(i).price_feed));
        }
        handler = new GuardHandler(protector, reader, PILOT, PLATFORM, holders, protectorTokens, protectorFeeds);
        targetContract(address(handler));
        bytes4[] memory selectors = new bytes4[](7);
        selectors[0] = GuardHandler.runBatch.selector;
        selectors[1] = GuardHandler.runFlashLoanBatch.selector;
        selectors[2] = GuardHandler.movePriceOfNonMainToken.selector;
        selectors[3] = GuardHandler.warpTime.selector;
        selectors[4] = GuardHandler.enterStrategy.selector;
        selectors[5] = GuardHandler.exitStrategy.selector;
        selectors[6] = GuardHandler.runLossySwaps.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    function test_Guard_LossStopsAtTheAccumulatedLimit() public {
        uint256 swapOperation = 0;
        uint256 deltaLimitTypeIndex = 4;
        uint256 mainTokenIndex = protector.MAIN_TOKEN_INDEX();
        uint256 otherTokenIndex = (mainTokenIndex + 1) % protector.TOKEN_COUNT();
        uint256[4] memory amountSeeds;
        uint256[4] memory lossBpsSeeds;
        lossBpsSeeds[0] = 90;
        for (uint256 i = 0; i < 16; i++) {
            (uint256 tokenOutIndex, uint256 tokenInIndex) =
                i % 2 == 0 ? (mainTokenIndex, otherTokenIndex) : (otherTokenIndex, mainTokenIndex);
            uint256[4] memory actionKinds;
            actionKinds[0] = swapOperation | (tokenOutIndex << 8) | (tokenInIndex << 16) | (deltaLimitTypeIndex << 24);
            uint256 heldAmount = protector.getToken(uint8(tokenOutIndex)).token.balanceOf(address(protector));
            amountSeeds[0] = heldAmount > 1 ? heldAmount - 1 : 1;
            handler.runBatch(actionKinds, amountSeeds, lossBpsSeeds, 1, false);
        }
        assertGt(handler.successfulBatchCount(), 3, "no successful losing batch");
        assertGt(handler.revertedBatchCount(), 0, "the accumulated decrease limit never stopped the pilot");
        assertEq(handler.violations(), 0, handler.firstViolation());
    }

    function invariant_PilotLossStaysWithinAccumulatedDecreaseLimit() public view {
        assertEq(handler.violations(), 0, handler.firstViolation());
    }

    function invariant_HolderLossStaysWithinAccumulatedDecreaseLimit() public view {
        assertEq(handler.holderLossViolations(), 0, handler.firstHolderLossViolation());
    }

    function invariant_StoredAccumulatedDecreaseStaysWithinLimit() public view {
        (uint256 accumulatedDecreasePoints,) = protector.accumulated_total_decrease();
        assertLe(
            accumulatedDecreasePoints,
            protector.ACCUMULATED_DECREASE_LIMIT(),
            "stored accumulated decrease above the limit"
        );
    }
}

/// forge-config: default.invariant.runs = 64
/// forge-config: default.invariant.depth = 80
contract GuardUsdc is GuardInvariantsBase {
    function _getMainTokenKind() internal pure override returns (MainTokenKind) {
        return MainTokenKind.USDC;
    }
}

/// forge-config: default.invariant.runs = 64
/// forge-config: default.invariant.depth = 80
contract GuardWbtc is GuardInvariantsBase {
    function _getMainTokenKind() internal pure override returns (MainTokenKind) {
        return MainTokenKind.WBTC;
    }
}

/// forge-config: default.invariant.runs = 64
/// forge-config: default.invariant.depth = 80
contract GuardWeth is GuardInvariantsBase {
    function _getMainTokenKind() internal pure override returns (MainTokenKind) {
        return MainTokenKind.WETH;
    }
}
