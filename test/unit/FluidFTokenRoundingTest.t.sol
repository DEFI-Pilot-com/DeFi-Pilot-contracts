// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, Config, ProtectorV2, ProtocolAction} from "../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {FluidFTokenLibrary} from "../../src/protocolReaders/fluidFTokenLibrary.sol";
import {BalanceReport} from "../../src/protocolReaders/libraries/BalanceAccumulator.sol";
import {MockProtectorTestBase, MainTokenKind, ProtectorParams} from "../helpers/MockProtectorTestBase.sol";
import {MockToken} from "../helpers/MockToken.sol";

contract FluidRoundingFToken is MockToken {
    MockToken public immutable asset;
    uint256 public lossBasisPoints = 50;

    constructor(MockToken token) MockToken("Fluid shares", "fToken", 18, false) {
        asset = token;
    }

    function setLoss(uint256 loss) external {
        lossBasisPoints = loss;
    }

    function convertToAssets(uint256 shares) external pure returns (uint256) {
        return shares;
    }

    function deposit(uint256 assets, address receiver, uint256 minShares) external returns (uint256 shares) {
        asset.transferFrom(msg.sender, address(this), assets);
        shares = assets * (10_000 - lossBasisPoints) / 10_000;
        require(shares >= minShares, "min shares");
        _mint(receiver, shares);
    }
}

contract FluidRoundingReader {
    bool immutable legacyDelta;

    constructor(bool legacy) {
        legacyDelta = legacy;
    }

    function checkReaderData(ProtectorV2, uint8, bytes calldata data) external pure returns (bool) {
        return data.length == 32;
    }

    function getTokenBalances(ProtectorV2 protector, bytes32)
        external
        view
        returns (IERC20Extended[] memory, uint256[] memory, bool[] memory)
    {
        BalanceReport memory report = FluidFTokenLibrary.addTokenBalances(protector, 169);
        return (report.tokens, report.amounts, report.is_debt);
    }

    function getActionTypeBySelector(ProtectorV2 protector, uint8 index, bytes4 selector)
        external
        view
        returns (ActionType, address, address)
    {
        return FluidFTokenLibrary.getActionTypeBySelector(protector, selector, index);
    }

    function getActionTypeByCalldata(ProtectorV2 protector, uint8 index, bytes calldata data)
        external
        view
        returns (ActionType kind, address callee, address receiver)
    {
        (kind, callee, receiver) = FluidFTokenLibrary.getActionTypeByCalldata(protector, data, index);
        if (legacyDelta && kind == ActionType.ALLOWED_WITH_BALANCE_ROUNDING) {
            kind = ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT;
        }
    }
}

contract FluidFTokenRoundingTest is MockProtectorTestBase {
    FluidRoundingFToken internal fToken;
    FluidRoundingReader internal reader;

    function setUp() external {
        ProtectorParams memory params;
        params.main_token_kind = MainTokenKind.WETH;
        _deployTokens(params);
        fToken = new FluidRoundingFToken(weth);
        reader = new FluidRoundingReader(false);
        protector = _buildProtector(reader);
        weth.mint(address(protector), 100 ether);
    }

    function test_DepositLossAboveRoundingRevertsE56() external {
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(169, abi.encode(address(fToken)));
        actions[1] = _fluidDeposit();
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_56"));
        protector.performMultipleActions(actions, "");
        assertEq(weth.balanceOf(address(protector)), 100 ether);
        assertEq(weth.balanceOf(address(fToken)), 0);
        assertEq(fToken.balanceOf(address(protector)), 0);
        assertEq(weth.allowance(address(protector), address(fToken)), 0);
        assertEq(_getActiveContractFlags(), bytes32(0));
    }

    function test_SameLossFitsLegacyDeltaLimit() external {
        reader = new FluidRoundingReader(true);
        protector = _buildProtector(reader);
        weth.mint(address(protector), 100 ether);
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(169, abi.encode(address(fToken)));
        actions[1] = _fluidDeposit();
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
        assertEq(weth.balanceOf(address(protector)), 0);
        assertEq(fToken.balanceOf(address(protector)), 99.5 ether);
        assertEq(protector.getMainTokenTotalBalance(), int256(99.5 ether));
        assertEq(weth.allowance(address(protector), address(fToken)), 0);
    }

    function test_LossWithinRoundingLimitPasses() external {
        fToken.setLoss(5);
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(169, abi.encode(address(fToken)));
        actions[1] = _fluidDeposit();
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
        assertEq(fToken.balanceOf(address(protector)), 99.95 ether);
        assertEq(protector.getMainTokenTotalBalance(), int256(99.95 ether));
        assertEq(weth.allowance(address(protector), address(fToken)), 0);
    }

    function test_AllFourSelectorsReturnRounding() external {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(169, abi.encode(address(fToken)));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");

        (ActionType kind, address callee, address receiver) = reader.getActionTypeByCalldata(
            protector,
            169,
            abi.encodeWithSignature("deposit(uint256,address,uint256)", uint256(1), address(protector), uint256(0))
        );
        assertEq(uint8(kind), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        assertEq(callee, address(fToken));
        assertEq(receiver, address(fToken));
        (kind,,) = reader.getActionTypeByCalldata(
            protector, 169, abi.encodeWithSignature("depositNative(address,uint256)", address(protector), uint256(0))
        );
        assertEq(uint8(kind), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        (kind,,) = reader.getActionTypeByCalldata(
            protector,
            169,
            abi.encodeWithSignature(
                "withdraw(uint256,address,address,uint256)",
                uint256(1),
                address(protector),
                address(protector),
                uint256(1)
            )
        );
        assertEq(uint8(kind), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        (kind,,) = reader.getActionTypeByCalldata(
            protector,
            169,
            abi.encodeWithSignature(
                "withdrawNative(uint256,address,address,uint256)",
                uint256(1),
                address(protector),
                address(protector),
                uint256(1)
            )
        );
        assertEq(uint8(kind), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
    }

    function _buildProtector(FluidRoundingReader protocolReader) internal returns (ProtectorV2) {
        ProtectorParams memory params;
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(protocolReader));
        bytes32[] memory permissions = new bytes32[](1);
        permissions[0] = bytes32(type(uint256).max);
        Config memory config = _buildConfig(params, readers, permissions);
        config.action_lock_seconds = 1;
        return new ProtectorV2(config);
    }

    // --- Fluid fToken actions ---

    function _fluidDeposit() internal view returns (ProtocolAction memory action) {
        action.contract_index = 169;
        action.approved_tokens = new IERC20Extended[](1);
        action.approved_tokens[0] = IERC20Extended(address(weth));
        action.approved_amounts = new uint256[](1);
        action.approved_amounts[0] = 100 ether;
        action.data = abi.encodeWithSignature(
            "deposit(uint256,address,uint256)", uint256(100 ether), address(protector), uint256(0)
        );
    }
}
