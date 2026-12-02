// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, Config, ProtectorExtension, ProtectorV2, ProtocolAction} from "../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {
    IPActionSwapPTV3, LimitOrderData, SwapData, TokenOutput
} from "../../src/interfaces/pendle/IPActionSwapPTV3.sol";
import {IPendlePYLpOracle} from "../../src/interfaces/pendle/IPendlePYLpOracle.sol";
import {ISYToken} from "../../src/interfaces/pendle/ISYToken.sol";
import {ProdReader2} from "../../src/protocolReaders/ProdReader2.sol";
import {maintenanceReaderDev} from "../../src/protocolReaders/maintenanceReaderDev.sol";
import {maintenanceReaderProd} from "../../src/protocolReaders/maintenanceReaderProd.sol";
import {MockProtectorTestBase, MainTokenKind, ProtectorParams} from "../helpers/MockProtectorTestBase.sol";
import {MockToken} from "../helpers/MockToken.sol";
import {ConfirmationSignatures} from "../helpers/ConfirmationSignatures.sol";

contract PendleTwapOracle {
    uint256 public spot = 1e18;
    bool public failSpot;

    function setSpot(uint256 rate) external {
        spot = rate;
    }

    function setFailSpot(bool fail) external {
        failSpot = fail;
    }

    function getPtToAssetRate(address, uint32 duration) external view returns (uint256) {
        require(duration != 0 || !failSpot, "spot read");
        return duration == 0 ? spot : 1e18;
    }

    function getPtToSyRate(address, uint32 duration) external view returns (uint256) {
        require(duration != 0 || !failSpot, "spot read");
        return duration == 0 ? spot : 1e18;
    }
}

contract PendleTwapRouter {
    PendleTwapOracle immutable oracle;
    MockToken immutable pt;
    uint256 public navDuringAction;

    constructor(PendleTwapOracle oracle_, MockToken pt_) {
        oracle = oracle_;
        pt = pt_;
    }

    function swapExactPtForToken(
        address receiver,
        address,
        uint256 amount,
        TokenOutput calldata output,
        LimitOrderData calldata
    ) external returns (uint256, uint256, uint256) {
        pt.transferFrom(msg.sender, address(this), amount);
        uint256 received = amount * 995 / 1000;
        require(received >= output.minTokenOut, "minimum output");
        IERC20Extended(output.tokenOut).transfer(receiver, received);
        oracle.setSpot(0.9e18);
        return (received, 0, 0);
    }

    function reprice(uint256 spot) external {
        oracle.setSpot(spot);
    }

    function repriceAndReadNav(uint256 spot) external {
        oracle.setSpot(spot);
        navDuringAction = uint256(ProtectorV2(payable(msg.sender)).getMainTokenTotalBalance());
    }

    function flash(bytes calldata data) external {
        ProtectorV2(payable(msg.sender)).onMorphoFlashLoan(0, data);
    }
}

contract PendleTwapActionReader {
    address immutable router;

    constructor(address router_) {
        router = router_;
    }

    function getTokenBalances(ProtectorV2, bytes32)
        external
        pure
        returns (IERC20Extended[] memory, uint256[] memory, bool[] memory)
    {
        return (new IERC20Extended[](0), new uint256[](0), new bool[](0));
    }

    function getActionTypeBySelector(ProtectorV2, uint8, bytes4 selector)
        external
        view
        returns (ActionType, address, address)
    {
        ActionType kind = selector == PendleTwapRouter.flash.selector
            ? ActionType.ALLOWED_WITH_CALLBACK_AND_BALANCE_DELTA_LIMIT
            : ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE;
        return (kind, router, router);
    }
}

contract PendleTwapValuationTest is MockProtectorTestBase {
    uint8 constant PENDLE_SLOT = 137;
    address constant MARKET = address(0x1001);
    address constant SY = address(0x1002);
    ProdReader2 internal reader;
    PendleTwapOracle internal oracle;
    PendleTwapRouter internal router;
    MockToken internal pt;
    uint8 internal pendleReaderIndex;
    uint8 internal actionReaderIndex;

    function setUp() external {
        ProtectorParams memory params;
        params.main_token_kind = MainTokenKind.WETH;
        params.max_mt_total_tvl = 1_000_000 ether;
        _deployTokens(params);
        pt = new MockToken("Principal token", "PT", 18, false);
        oracle = new PendleTwapOracle();
        router = new PendleTwapRouter(oracle, pt);
        reader = new ProdReader2(
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(router),
            address(oracle),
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
        IProtocolReaderV2 actionReader = IProtocolReaderV2(address(new PendleTwapActionReader(address(router))));
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](3);
        readers[0] = IProtocolReaderV2(address(reader));
        readers[1] = actionReader;
        readers[2] = IProtocolReaderV2(address(new maintenanceReaderProd(address(this))));
        for (uint256 i = 1; i < readers.length; i++) {
            for (uint256 j = i; j > 0 && readers[j] < readers[j - 1]; j--) {
                (readers[j], readers[j - 1]) = (readers[j - 1], readers[j]);
            }
        }
        bytes32[] memory permissions = new bytes32[](3);
        for (uint8 i; i < readers.length; i++) {
            permissions[i] = bytes32(type(uint256).max);
            if (readers[i] == IProtocolReaderV2(address(reader))) pendleReaderIndex = i;
            if (readers[i] == actionReader) actionReaderIndex = i;
        }
        Config memory config = _buildConfig(params, readers, permissions);
        config.platform = vm.addr(PLATFORM_PRIVATE_KEY);
        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);
        vm.mockCall(MARKET, abi.encodeWithSignature("readTokens()"), abi.encode(SY, address(pt), address(0x1003)));
        vm.mockCall(
            SY, abi.encodeWithSignature("assetInfo()"), abi.encode(ISYToken.AssetType.TOKEN, address(weth), uint8(18))
        );
        vm.mockCall(
            address(reader),
            abi.encodeCall(IProtocolReaderV2.checkReaderData, (protector, PENDLE_SLOT, abi.encode(MARKET))),
            abi.encode(true)
        );
        ProtocolAction[] memory activate = new ProtocolAction[](2);
        activate[0].reader_index = pendleReaderIndex;
        activate[0].contract_index = 255;
        activate[0].data = bytes.concat(bytes1(PENDLE_SLOT), abi.encode(MARKET));
        activate[1].reader_index = actionReaderIndex;
        activate[1].contract_index = 255;
        activate[1].data = hex"0000";
        vm.prank(PILOT);
        protector.performMultipleActions(activate, "");
        pt.mint(address(protector), 409.67 ether);
        weth.mint(address(router), 1000 ether);
    }

    function test_NavBelowTwapUsesTwap() external {
        oracle.setSpot(0.9e18);
        assertEq(protector.getMainTokenTotalBalance(), int256(409.67 ether));
    }

    function test_NavAboveTwapUsesTwap() external {
        oracle.setSpot(1.1e18);
        assertEq(protector.getMainTokenTotalBalance(), int256(409.67 ether));
    }

    function test_PilotCanExitAtLaggingTwap() external {
        pt.burn(address(protector), 409.67 ether);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");
        vm.warp(block.timestamp + 1);
        address passenger = makeAddr("passenger");
        weth.mint(PILOT, 100 ether);
        weth.mint(passenger, 100 ether);
        vm.prank(PILOT);
        weth.approve(address(protector), 100 ether);
        vm.prank(passenger);
        weth.approve(address(protector), 100 ether);
        vm.prank(PILOT);
        protector.increaseUserLiquidity(100 ether, PILOT, "");
        vm.prank(PILOT);
        protector.increaseUserLiquidity(100 ether, passenger, "");

        weth.burn(address(protector), 100 ether);
        pt.mint(address(protector), 100 ether);
        oracle.setSpot(0.5e18);
        assertEq(protector.getMainTokenTotalBalance(), int256(200 ether));
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(1e18, PILOT);

        assertEq(weth.balanceOf(PILOT), 100 ether);
        assertEq(weth.balanceOf(address(protector)), 0);
        assertEq(protector.LP_TOKEN().balanceOf(PILOT), 0);
        assertEq(protector.LP_TOKEN().balanceOf(passenger), 100 ether);
        assertEq(pt.balanceOf(address(protector)), 100 ether);
        assertEq(protector.getMainTokenTotalBalance(), int256(100 ether));
    }

    function test_NavAndBatchSkipAssetSpotOracle() external {
        oracle.setFailSpot(true);
        ProtocolAction[] memory actions = new ProtocolAction[](0);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
        assertEq(protector.getMainTokenTotalBalance(), int256(409.67 ether));
    }

    function test_YieldTokenUsesTwapEverywhere() external {
        vm.mockCall(
            SY, abi.encodeWithSignature("assetInfo()"), abi.encode(ISYToken.AssetType.TOKEN, address(0x9999), uint8(18))
        );
        vm.mockCall(SY, abi.encodeWithSignature("yieldToken()"), abi.encode(address(weth)));
        vm.mockCall(
            SY,
            abi.encodeWithSignature("previewRedeem(address,uint256)", address(weth), uint256(409.67 ether)),
            abi.encode(uint256(409.67 ether))
        );
        oracle.setSpot(0.9e18);
        assertEq(protector.getMainTokenTotalBalance(), int256(409.67 ether));
        oracle.setSpot(1.1e18);
        assertEq(protector.getMainTokenTotalBalance(), int256(409.67 ether));
        oracle.setFailSpot(true);
        ProtocolAction[] memory actions = new ProtocolAction[](0);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
        assertEq(protector.getMainTokenTotalBalance(), int256(409.67 ether));
    }

    function test_SellTenPercentRetainsTwapValueOfRemainingPt() external {
        uint256 amount = 40.967 ether;
        vm.mockCall(
            SY, abi.encodeWithSignature("previewRedeem(address,uint256)", address(weth), amount), abi.encode(amount)
        );
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _pendleSellPt(amount);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
        assertEq(pt.balanceOf(address(protector)), 368.703 ether);
        assertEq(weth.balanceOf(address(protector)), 40.762165 ether);
        assertEq(pt.allowance(address(protector), address(router)), 0);
        assertEq(protector.getMainTokenTotalBalance(), int256(409.465165 ether));
        (uint256 lossPoints,) = protector.accumulated_total_decrease();
        assertEq(lossPoints, uint256(0.204835 ether) * 1e18 / 409.465165 ether);
    }

    function test_SellOnePtRetainsTwapValueOfRemainingPt() external {
        uint256 amount = 1 ether;
        vm.mockCall(
            SY, abi.encodeWithSignature("previewRedeem(address,uint256)", address(weth), amount), abi.encode(amount)
        );
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _pendleSellPt(amount);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
        assertEq(pt.balanceOf(address(protector)), 408.67 ether);
        assertEq(weth.balanceOf(address(protector)), 0.995 ether);
        assertEq(pt.allowance(address(protector), address(router)), 0);
    }

    function test_CrashSaleMinimumStillRevertsE41() external {
        uint256 amount = 1 ether;
        vm.mockCall(
            SY, abi.encodeWithSignature("previewRedeem(address,uint256)", address(weth), amount), abi.encode(amount)
        );
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _pendleSellPt(amount);
        SwapData memory swap;
        LimitOrderData memory limit;
        actions[0].data = abi.encodeWithSelector(
            IPActionSwapPTV3.swapExactPtForToken.selector,
            address(protector),
            MARKET,
            amount,
            TokenOutput(address(weth), 0.9 ether, address(weth), address(0), swap),
            limit
        );
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_41"));
        protector.performMultipleActions(actions, "");
        assertEq(pt.balanceOf(address(protector)), 409.67 ether);
    }

    function test_NestedNavUsesSameTwapAsBatch() external {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _reprice(0.9e18);
        actions[0].data = abi.encodeCall(PendleTwapRouter.repriceAndReadNav, (uint256(0.9e18)));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
        assertEq(router.navDuringAction(), 409.67 ether);
        assertEq(protector.getMainTokenTotalBalance(), int256(409.67 ether));
        assertEq(
            protector.reader_data(IProtocolReaderV2(address(reader)), 255),
            abi.encode(bytes32(uint256(1) << PENDLE_SLOT))
        );
    }

    function test_FlashCallbackUsesTwapForNestedAction() external {
        oracle.setFailSpot(true);
        ProtocolAction[] memory nested = new ProtocolAction[](1);
        nested[0] = _reprice(0.9e18);
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _reprice(0.9e18);
        actions[0].data =
            abi.encodeCall(PendleTwapRouter.flash, (abi.encodeCall(ProtectorV2.performCallbackActions, (nested))));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
        assertEq(oracle.spot(), 0.9e18);
        assertEq(pt.balanceOf(address(protector)), 409.67 ether);
    }

    function test_EmergencyFlashCallbackSkipsSnapshots() external {
        vm.mockCallRevert(
            address(oracle),
            abi.encodeCall(IPendlePYLpOracle.getPtToAssetRate, (MARKET, uint32(900))),
            "oracle disabled"
        );
        ProtocolAction[] memory nested = new ProtocolAction[](1);
        nested[0] = _reprice(0.9e18);
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _reprice(0.9e18);
        actions[0].data =
            abi.encodeCall(PendleTwapRouter.flash, (abi.encodeCall(ProtectorV2.performCallbackActions, (nested))));
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY,
            protector,
            keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions))
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);
        assertEq(oracle.spot(), 0.9e18);
        assertEq(pt.balanceOf(address(protector)), 409.67 ether);
    }

    function test_InactiveMaintenanceReaderIsSkippedInBatch() external {
        ProtocolAction[] memory actions = new ProtocolAction[](0);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
        assertEq(protector.getMainTokenTotalBalance(), int256(409.67 ether));
    }

    function test_WrappedReaderUsesTwap() external {
        maintenanceReaderDev wrapper = new maintenanceReaderDev(address(this), true);
        wrapper.changeReaderImplementation(IProtocolReaderV2(address(reader)));
        vm.mockCall(
            address(protector),
            abi.encodeWithSignature("reader_data(address,uint8)", address(wrapper), PENDLE_SLOT),
            abi.encode(abi.encode(MARKET))
        );
        oracle.setSpot(0.9e18);
        oracle.setFailSpot(true);
        (, uint256[] memory amounts,) = wrapper.getTokenBalances(protector, bytes32(uint256(1) << PENDLE_SLOT));
        assertEq(amounts.length, 1);
        assertEq(amounts[0], 409.67 ether);
    }

    // --- Pendle actions ---

    function _pendleSellPt(uint256 amount) internal view returns (ProtocolAction memory action) {
        SwapData memory swap;
        LimitOrderData memory limit;
        action.reader_index = pendleReaderIndex;
        action.contract_index = PENDLE_SLOT;
        action.approved_tokens = new IERC20Extended[](1);
        action.approved_tokens[0] = IERC20Extended(address(pt));
        action.approved_amounts = new uint256[](1);
        action.approved_amounts[0] = amount;
        action.data = abi.encodeWithSelector(
            IPActionSwapPTV3.swapExactPtForToken.selector,
            address(protector),
            MARKET,
            amount,
            TokenOutput(address(weth), amount * 99 / 100, address(weth), address(0), swap),
            limit
        );
    }

    function _reprice(uint256 spot) internal view returns (ProtocolAction memory action) {
        action.reader_index = actionReaderIndex;
        action.contract_index = 0;
        action.data = abi.encodeCall(PendleTwapRouter.reprice, (spot));
    }
}
