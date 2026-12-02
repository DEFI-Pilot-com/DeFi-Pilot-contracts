// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IGenericSwapFacetV3} from "../../../src/interfaces/lifi/IGenericSwapFacetV3.sol";
import {LiFiLibrary} from "../../../src/protocolReaders/lifiLibrary.sol";
import {SwapReadersTestBase} from "./SwapReadersTestBase.sol";

contract LiFiLibraryTest is SwapReadersTestBase {
    address internal DEX = makeAddr("dex");

    function test_GetActionTypeBySelector_ErcToErcSwapsNeedCalldataVerification() external view {
        (ActionType single, address callee, address receiver) = reader.getActionTypeBySelector(
            protector, LIFI_INDEX, IGenericSwapFacetV3.swapTokensSingleV3ERC20ToERC20.selector
        );
        (ActionType multiple,,) = reader.getActionTypeBySelector(
            protector, LIFI_INDEX, IGenericSwapFacetV3.swapTokensMultipleV3ERC20ToERC20.selector
        );

        assertEq(uint8(single), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(uint8(multiple), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(callee, LIFI_DIAMOND);
        assertEq(receiver, LIFI_DIAMOND, "the diamond pulls the input itself");
    }

    function test_GetActionTypeBySelector_NativeSwapsAndBridgesAreNotAllowed() external view {
        bytes4[5] memory selectors = [
            bytes4(
                keccak256(
                    "swapTokensSingleV3ERC20ToNative(bytes32,string,string,address,uint256,"
                    "(address,address,address,address,uint256,bytes,bool))"
                )
            ),
            bytes4(
                keccak256(
                    "swapTokensSingleV3NativeToERC20(bytes32,string,string,address,uint256,"
                    "(address,address,address,address,uint256,bytes,bool))"
                )
            ),
            bytes4(
                keccak256(
                    "swapTokensMultipleV3ERC20ToNative(bytes32,string,string,address,uint256,"
                    "(address,address,address,address,uint256,bytes,bool)[])"
                )
            ),
            bytes4(
                keccak256(
                    "swapTokensGeneric(bytes32,string,string,address,uint256,"
                    "(address,address,address,address,uint256,bytes,bool)[])"
                )
            ),
            bytes4(
                keccak256(
                    "startBridgeTokensViaAcrossV3((bytes32,string,string,address,address,address,"
                    "uint256,uint256,bool,bool),"
                    "(address,address,address,address,uint256,uint64,uint32,uint32,bytes))"
                )
            )
        ];
        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeBySelector(protector, LIFI_INDEX, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), vm.toString(i));
            assertEq(callee, address(0));
            assertEq(receiver, address(0));
        }
    }

    function test_GetActionTypeByCalldata_SingleSwapToProtectorIsAllowedWithDeltaLimit() external view {
        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeByCalldata(protector, LIFI_INDEX, _single(address(protector), _swap(usdc, weth)));

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(callee, LIFI_DIAMOND);
        assertEq(receiver, LIFI_DIAMOND);
    }

    function test_GetActionTypeByCalldata_SingleSwapChecksReceiverAndOutput() external view {
        (ActionType toOutsider,,) =
            reader.getActionTypeByCalldata(protector, LIFI_INDEX, _single(OUTSIDER, _swap(usdc, weth)));
        bytes memory toUnaccounted = _single(address(protector), _swap(usdc, unaccounted));
        (ActionType unaccountedOutput,,) = reader.getActionTypeByCalldata(protector, LIFI_INDEX, toUnaccounted);
        (ActionType syntheticOutput,,) =
            reader.getActionTypeByCalldata(protector, LIFI_INDEX, _single(address(protector), _swap(usdc, synthetic)));
        (ActionType nativeOutput,,) = reader.getActionTypeByCalldata(
            protector, LIFI_INDEX, _single(address(protector), _swap(usdc, IERC20Extended(address(0))))
        );

        assertEq(uint8(toOutsider), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(unaccountedOutput), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(syntheticOutput), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(nativeOutput), uint8(ActionType.NOT_ALLOWED));
    }

    function test_GetActionTypeByCalldata_MultipleSwapIsJudgedByTheLastStep() external view {
        IGenericSwapFacetV3.SwapData[] memory toWeth = new IGenericSwapFacetV3.SwapData[](2);
        toWeth[0] = _swap(usdc, unaccounted);
        toWeth[1] = _swap(unaccounted, weth);
        IGenericSwapFacetV3.SwapData[] memory toUnaccounted = new IGenericSwapFacetV3.SwapData[](2);
        toUnaccounted[0] = _swap(usdc, weth);
        toUnaccounted[1] = _swap(weth, unaccounted);

        (ActionType lastAccounted,,) =
            reader.getActionTypeByCalldata(protector, LIFI_INDEX, _multiple(address(protector), toWeth));
        (ActionType lastUnaccounted,,) =
            reader.getActionTypeByCalldata(protector, LIFI_INDEX, _multiple(address(protector), toUnaccounted));
        (ActionType toOutsider,,) = reader.getActionTypeByCalldata(protector, LIFI_INDEX, _multiple(OUTSIDER, toWeth));

        assertEq(uint8(lastAccounted), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(uint8(lastUnaccounted), uint8(ActionType.NOT_ALLOWED), "the facet pays out only the last asset");
        assertEq(uint8(toOutsider), uint8(ActionType.NOT_ALLOWED));
    }

    function test_GetActionTypeByCalldata_MultipleSwapWithoutStepsIsNotAllowed() external view {
        (ActionType actionType,,) = reader.getActionTypeByCalldata(
            protector, LIFI_INDEX, _multiple(address(protector), new IGenericSwapFacetV3.SwapData[](0))
        );

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
    }

    function test_GetActionTypeByCalldata_OtherSelectorIsNotAllowed() external view {
        (ActionType actionType, address callee,) = reader.getActionTypeByCalldata(
            protector, LIFI_INDEX, abi.encodeWithSignature("withdraw(address,address,uint256)", usdc, OUTSIDER, 1)
        );

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, address(0));
    }

    function test_GetActionTypeByCalldata_LibraryRejectsCalldataShorterThanSelector() external view {
        (ActionType actionType,,) = LiFiLibrary.getActionTypeByCalldata(protector, hex"4666", LIFI_DIAMOND);

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
    }

    function _swap(IERC20Extended tokenIn, IERC20Extended tokenOut)
        internal
        view
        returns (IGenericSwapFacetV3.SwapData memory)
    {
        return IGenericSwapFacetV3.SwapData({
            callTo: DEX,
            approveTo: DEX,
            sendingAssetId: address(tokenIn),
            receivingAssetId: address(tokenOut),
            fromAmount: 1_000e6,
            callData: abi.encodeWithSignature("swap()"),
            requiresDeposit: true
        });
    }

    function _single(address receiver, IGenericSwapFacetV3.SwapData memory swap) internal pure returns (bytes memory) {
        return abi.encodeCall(
            IGenericSwapFacetV3.swapTokensSingleV3ERC20ToERC20, (bytes32(0), "dfp", "", payable(receiver), 0, swap)
        );
    }

    function _multiple(address receiver, IGenericSwapFacetV3.SwapData[] memory swaps)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encodeCall(
            IGenericSwapFacetV3.swapTokensMultipleV3ERC20ToERC20, (bytes32(0), "dfp", "", payable(receiver), 0, swaps)
        );
    }
}
