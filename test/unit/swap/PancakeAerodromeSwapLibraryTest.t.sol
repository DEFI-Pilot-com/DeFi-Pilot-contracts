// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {PancakeUniversalSwapRouterLibrary} from "../../../src/protocolReaders/pancakeSwapLibrary.sol";
import {AerodromeUniversalSwapRouterLibrary} from "../../../src/protocolReaders/aerodromeSwapLibrary.sol";
import {SwapReadersTestBase} from "./SwapReadersTestBase.sol";

contract PancakeAerodromeSwapLibraryTest is SwapReadersTestBase {
    uint24 internal constant PANCAKE_FEE = 500;
    int24 internal constant CL_TICK_SPACING = 100;

    function test_Pancake_GetActionTypeBySelector_ExecuteNeedsCalldataVerification() external view {
        (ActionType withDeadline, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, PANCAKE_SWAP_INDEX, EXECUTE_WITH_DEADLINE);
        (ActionType withoutDeadline,,) = reader.getActionTypeBySelector(protector, PANCAKE_SWAP_INDEX, EXECUTE);
        (ActionType other,,) =
            reader.getActionTypeBySelector(protector, PANCAKE_SWAP_INDEX, bytes4(keccak256("collectRewards(bytes)")));

        assertEq(uint8(withDeadline), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(uint8(withoutDeadline), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(uint8(other), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, PANCAKE_ROUTER);
        assertEq(receiver, PANCAKE_PERMIT2, "the Pancake router pulls through its own Permit2 slot");
    }

    function test_Pancake_GetActionTypeBySelector_ChainWithoutRouterIsNotAllowed() external {
        ProdReader1 noPancake =
            _newReader(address(router), address(permit2), address(weth), address(merkl), address(0), address(0));

        (ActionType actionType, address callee, address receiver) =
            noPancake.getActionTypeBySelector(protector, PANCAKE_SWAP_INDEX, EXECUTE_WITH_DEADLINE);

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, address(0));
        assertEq(receiver, address(0));
    }

    function test_Pancake_GetActionTypeByCalldata_V3AndV2SwapsToProtectorAreAllowedWithDeltaLimit() external view {
        (ActionType v3Type, address callee, address receiver) = _classify(
            PANCAKE_SWAP_INDEX, _routerCall(0x00, _v3Input(address(protector), _pancakePath(usdc, weth), true))
        );
        (ActionType v2Type,,) =
            _classify(PANCAKE_SWAP_INDEX, _routerCall(0x08, _v2Input(address(protector), _pair(weth, usdc), true)));

        assertEq(uint8(v3Type), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(uint8(v2Type), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(callee, PANCAKE_ROUTER);
        assertEq(receiver, PANCAKE_PERMIT2);
    }

    function test_Pancake_GetActionTypeByCalldata_ExecuteWithoutDeadlineIsChecked() external view {
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = _v3Input(address(protector), _pancakePath(usdc, weth), true);

        (ActionType actionType,,) = _classify(PANCAKE_SWAP_INDEX, abi.encodeWithSelector(EXECUTE, hex"00", inputs));

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    function test_Pancake_GetActionTypeByCalldata_EnvelopeRules() external view {
        bytes memory input = _v3Input(address(protector), _pancakePath(usdc, weth), true);
        bytes[] memory twoInputs = new bytes[](2);
        twoInputs[0] = input;
        twoInputs[1] = abi.encode(address(usdc), OUTSIDER, uint256(0));

        (ActionType twoCommands,,) = _classify(
            PANCAKE_SWAP_INDEX, abi.encodeWithSelector(EXECUTE_WITH_DEADLINE, hex"0004", twoInputs, block.timestamp)
        );
        (ActionType oneCommandTwoInputs,,) = _classify(
            PANCAKE_SWAP_INDEX, abi.encodeWithSelector(EXECUTE_WITH_DEADLINE, hex"00", twoInputs, block.timestamp)
        );
        (ActionType allowRevert,,) = _classify(PANCAKE_SWAP_INDEX, _routerCall(0x80, input));
        (ActionType unknownSelector,,) = reader.getActionTypeByCalldata(
            protector, PANCAKE_SWAP_INDEX, abi.encodeWithSignature("sweep(address,address,uint256)", usdc, OUTSIDER, 0)
        );

        assertEq(uint8(twoCommands), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(oneCommandTwoInputs), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(allowRevert), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(unknownSelector), uint8(ActionType.NOT_ALLOWED));
    }

    function test_Pancake_GetActionTypeByCalldata_OnlyV3AndV2SwapCommandBytesPass() external view {
        bytes memory input = _v3Input(address(protector), _pancakePath(usdc, weth), true);
        for (uint256 command; command < 256; command++) {
            if (command == 0x00 || command == 0x08) continue;
            (ActionType actionType,,) = _classify(PANCAKE_SWAP_INDEX, _routerCall(bytes1(uint8(command)), input));
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), vm.toString(command));
        }
    }

    function test_Pancake_GetActionTypeByCalldata_V3RecipientPayerPathAndOutputAreChecked() external view {
        bytes memory shortPath = abi.encodePacked(address(usdc), uint16(500), address(weth));
        bytes memory trailingByte = abi.encodePacked(address(usdc), PANCAKE_FEE, address(weth), uint8(0));

        (ActionType toOutsider,,) =
            _classify(PANCAKE_SWAP_INDEX, _routerCall(0x00, _v3Input(OUTSIDER, _pancakePath(usdc, weth), true)));
        (ActionType fromRouter,,) = _classify(
            PANCAKE_SWAP_INDEX, _routerCall(0x00, _v3Input(address(protector), _pancakePath(usdc, weth), false))
        );
        (ActionType shortType,,) =
            _classify(PANCAKE_SWAP_INDEX, _routerCall(0x00, _v3Input(address(protector), shortPath, true)));
        (ActionType trailingType,,) =
            _classify(PANCAKE_SWAP_INDEX, _routerCall(0x00, _v3Input(address(protector), trailingByte, true)));
        (ActionType unaccountedOutput,,) = _classify(
            PANCAKE_SWAP_INDEX, _routerCall(0x00, _v3Input(address(protector), _pancakePath(usdc, unaccounted), true))
        );
        (ActionType syntheticOutput,,) = _classify(
            PANCAKE_SWAP_INDEX, _routerCall(0x00, _v3Input(address(protector), _pancakePath(usdc, synthetic), true))
        );
        (ActionType nativeOutput,,) = _classify(
            PANCAKE_SWAP_INDEX,
            _routerCall(
                0x00, _v3Input(address(protector), abi.encodePacked(address(usdc), PANCAKE_FEE, address(0)), true)
            )
        );

        assertEq(uint8(toOutsider), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(fromRouter), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(shortType), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(trailingType), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(unaccountedOutput), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(syntheticOutput), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(nativeOutput), uint8(ActionType.NOT_ALLOWED));
    }

    function test_Pancake_GetActionTypeByCalldata_V2RecipientPayerPathAndOutputAreChecked() external view {
        address[] memory single = new address[](1);
        single[0] = address(usdc);

        (ActionType toOutsider,,) =
            _classify(PANCAKE_SWAP_INDEX, _routerCall(0x08, _v2Input(OUTSIDER, _pair(weth, usdc), true)));
        (ActionType fromRouter,,) =
            _classify(PANCAKE_SWAP_INDEX, _routerCall(0x08, _v2Input(address(protector), _pair(weth, usdc), false)));
        (ActionType singleType,,) =
            _classify(PANCAKE_SWAP_INDEX, _routerCall(0x08, _v2Input(address(protector), single, true)));
        (ActionType unaccountedOutput,,) = _classify(
            PANCAKE_SWAP_INDEX, _routerCall(0x08, _v2Input(address(protector), _pair(weth, unaccounted), true))
        );

        assertEq(uint8(toOutsider), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(fromRouter), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(singleType), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(unaccountedOutput), uint8(ActionType.NOT_ALLOWED));
    }

    function test_Pancake_GetActionTypeByCalldata_LibraryRejectsCalldataShorterThanSelector() external view {
        (ActionType actionType,,) = PancakeUniversalSwapRouterLibrary.getActionTypeByCalldata(
            protector, hex"3593", PANCAKE_ROUTER, PANCAKE_PERMIT2
        );

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
    }

    function test_Aerodrome_GetActionTypeBySelector_ExecuteNeedsCalldataVerification() external view {
        (ActionType withDeadline, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, AERODROME_SWAP_INDEX, EXECUTE_WITH_DEADLINE);
        (ActionType withoutDeadline,,) = reader.getActionTypeBySelector(protector, AERODROME_SWAP_INDEX, EXECUTE);
        (ActionType other,,) =
            reader.getActionTypeBySelector(protector, AERODROME_SWAP_INDEX, bytes4(keccak256("collectRewards(bytes)")));

        assertEq(uint8(withDeadline), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(uint8(withoutDeadline), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(uint8(other), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, AERODROME_ROUTER);
        assertEq(receiver, AERODROME_PERMIT2, "the Aerodrome router uses its own Permit2, not the canonical one");
    }

    function test_Aerodrome_GetActionTypeBySelector_MissingRouterOrPermit2IsNotAllowed() external view {
        (ActionType noRouter, address noRouterCallee,) = AerodromeUniversalSwapRouterLibrary.getActionTypeBySelector(
            EXECUTE_WITH_DEADLINE, address(0), AERODROME_PERMIT2
        );
        (ActionType noPermit2, address noPermit2Callee,) = AerodromeUniversalSwapRouterLibrary.getActionTypeBySelector(
            EXECUTE_WITH_DEADLINE, AERODROME_ROUTER, address(0)
        );

        assertEq(uint8(noRouter), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(noPermit2), uint8(ActionType.NOT_ALLOWED));
        assertEq(noRouterCallee, address(0));
        assertEq(noPermit2Callee, address(0));
    }

    function test_Aerodrome_GetActionTypeByCalldata_ClAndAmmSwapsToProtectorAreAllowedWithDeltaLimit() external view {
        (ActionType clType, address callee, address receiver) = _classify(
            AERODROME_SWAP_INDEX, _routerCall(0x00, _aeroInput(address(protector), _clPath(usdc, weth), true, false))
        );
        (ActionType ammType,,) = _classify(
            AERODROME_SWAP_INDEX, _routerCall(0x08, _aeroInput(address(protector), _ammPath(weth, usdc), true, false))
        );

        assertEq(uint8(clType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(uint8(ammType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(callee, AERODROME_ROUTER);
        assertEq(receiver, AERODROME_PERMIT2);
    }

    function test_Aerodrome_GetActionTypeByCalldata_ExecuteWithoutDeadlineIsChecked() external view {
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = _aeroInput(address(protector), _ammPath(weth, usdc), true, false);

        (ActionType actionType,,) = _classify(AERODROME_SWAP_INDEX, abi.encodeWithSelector(EXECUTE, hex"08", inputs));

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    function test_Aerodrome_GetActionTypeByCalldata_EnvelopeRules() external view {
        bytes memory input = _aeroInput(address(protector), _ammPath(weth, usdc), true, false);
        bytes[] memory twoInputs = new bytes[](2);
        twoInputs[0] = input;
        twoInputs[1] = abi.encode(address(usdc), OUTSIDER, uint256(0));

        (ActionType twoCommands,,) = _classify(
            AERODROME_SWAP_INDEX, abi.encodeWithSelector(EXECUTE_WITH_DEADLINE, hex"0804", twoInputs, block.timestamp)
        );
        (ActionType oneCommandTwoInputs,,) = _classify(
            AERODROME_SWAP_INDEX, abi.encodeWithSelector(EXECUTE_WITH_DEADLINE, hex"08", twoInputs, block.timestamp)
        );
        (ActionType allowRevert,,) = _classify(AERODROME_SWAP_INDEX, _routerCall(0x88, input));
        (ActionType unknownSelector,,) = reader.getActionTypeByCalldata(
            protector,
            AERODROME_SWAP_INDEX,
            abi.encodeWithSignature("sweep(address,address,uint256)", usdc, OUTSIDER, 0)
        );

        assertEq(uint8(twoCommands), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(oneCommandTwoInputs), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(allowRevert), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(unknownSelector), uint8(ActionType.NOT_ALLOWED));
    }

    function test_Aerodrome_GetActionTypeByCalldata_BridgeAndOtherCommandsAreNotAllowed() external view {
        bytes memory input = _aeroInput(address(protector), _clPath(usdc, weth), true, false);
        for (uint256 command; command < 256; command++) {
            if (command == 0x00 || command == 0x08) continue;
            (ActionType actionType,,) = _classify(AERODROME_SWAP_INDEX, _routerCall(bytes1(uint8(command)), input));
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), vm.toString(command));
        }
    }

    function test_Aerodrome_GetActionTypeByCalldata_RecipientAndPayerAreChecked() external view {
        (ActionType toOutsider,,) =
            _classify(AERODROME_SWAP_INDEX, _routerCall(0x08, _aeroInput(OUTSIDER, _ammPath(weth, usdc), true, false)));
        bytes memory toRouterFlagInput = _aeroInput(address(2), _clPath(usdc, weth), true, false);
        (ActionType toRouterFlag,,) = _classify(AERODROME_SWAP_INDEX, _routerCall(0x00, toRouterFlagInput));
        (ActionType fromRouter,,) = _classify(
            AERODROME_SWAP_INDEX, _routerCall(0x08, _aeroInput(address(protector), _ammPath(weth, usdc), false, false))
        );

        assertEq(uint8(toOutsider), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(toRouterFlag), uint8(ActionType.NOT_ALLOWED), "ADDRESS_THIS keeps the output in the router");
        assertEq(uint8(fromRouter), uint8(ActionType.NOT_ALLOWED));
    }

    function test_Aerodrome_GetActionTypeByCalldata_PathLayoutFollowsTheCommand() external view {
        bytes memory clPath = _clPath(usdc, weth);
        bytes memory ammPath = _ammPath(weth, usdc);
        bytes memory ammTwoHops = abi.encodePacked(address(weth), true, address(unaccounted), false, address(usdc));

        (ActionType clPathInAmm,,) =
            _classify(AERODROME_SWAP_INDEX, _routerCall(0x08, _aeroInput(address(protector), clPath, true, false)));
        (ActionType ammPathInCl,,) =
            _classify(AERODROME_SWAP_INDEX, _routerCall(0x00, _aeroInput(address(protector), ammPath, true, false)));
        (ActionType oneToken,,) = _classify(
            AERODROME_SWAP_INDEX,
            _routerCall(0x08, _aeroInput(address(protector), abi.encodePacked(address(usdc)), true, false))
        );
        (ActionType twoHops,,) =
            _classify(AERODROME_SWAP_INDEX, _routerCall(0x08, _aeroInput(address(protector), ammTwoHops, true, false)));

        assertEq(uint8(clPathInAmm), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(ammPathInCl), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(oneToken), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(twoHops), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    function test_Aerodrome_GetActionTypeByCalldata_OutputMustBeAccounted() external view {
        (ActionType unaccountedCl,,) = _classify(
            AERODROME_SWAP_INDEX,
            _routerCall(0x00, _aeroInput(address(protector), _clPath(usdc, unaccounted), true, false))
        );
        (ActionType syntheticAmm,,) = _classify(
            AERODROME_SWAP_INDEX,
            _routerCall(0x08, _aeroInput(address(protector), _ammPath(usdc, synthetic), true, false))
        );
        (ActionType nativeAmm,,) = _classify(
            AERODROME_SWAP_INDEX,
            _routerCall(
                0x08, _aeroInput(address(protector), abi.encodePacked(address(usdc), false, address(0)), true, false)
            )
        );

        assertEq(uint8(unaccountedCl), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(syntheticAmm), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(nativeAmm), uint8(ActionType.NOT_ALLOWED));
    }

    function test_Aerodrome_GetActionTypeByCalldata_IsUniClSwapUsesTheSamePathLayout() external view {
        bytes memory uniV3Path = abi.encodePacked(address(usdc), uint24(500), address(weth));

        (ActionType actionType,,) =
            _classify(AERODROME_SWAP_INDEX, _routerCall(0x00, _aeroInput(address(protector), uniV3Path, true, true)));

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    function test_Aerodrome_GetActionTypeByCalldata_LibraryRejectsCalldataShorterThanSelector() external view {
        (ActionType actionType,,) = AerodromeUniversalSwapRouterLibrary.getActionTypeByCalldata(
            protector, hex"35", AERODROME_ROUTER, AERODROME_PERMIT2
        );

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
    }

    function _pancakePath(IERC20Extended tokenIn, IERC20Extended tokenOut) internal pure returns (bytes memory) {
        return abi.encodePacked(address(tokenIn), PANCAKE_FEE, address(tokenOut));
    }

    function _clPath(IERC20Extended tokenIn, IERC20Extended tokenOut) internal pure returns (bytes memory) {
        return abi.encodePacked(address(tokenIn), CL_TICK_SPACING, address(tokenOut));
    }

    function _ammPath(IERC20Extended tokenIn, IERC20Extended tokenOut) internal pure returns (bytes memory) {
        return abi.encodePacked(address(tokenIn), false, address(tokenOut));
    }

    function _aeroInput(address recipient, bytes memory path, bool payerIsUser, bool isUni)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encode(recipient, uint256(1_000e6), uint256(0), path, payerIsUser, isUni);
    }
}
