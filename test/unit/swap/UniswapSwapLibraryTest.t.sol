// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {UniswapUniversalSwapRouterLibrary} from "../../../src/protocolReaders/uniswapSwapLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IV4Router} from "@uniswap/v4-periphery/src/interfaces/IV4Router.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";
import {SwapReadersTestBase} from "./SwapReadersTestBase.sol";

contract UniswapSwapLibraryTest is SwapReadersTestBase {
    uint24 internal constant FEE = 500;
    uint256 internal constant ROBINHOOD_CHAIN_ID = 4663;

    function test_GetActionTypeBySelector_BothExecuteOverloadsNeedCalldataVerification() external view {
        (ActionType withDeadline, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, UNIVERSAL_ROUTER_INDEX, EXECUTE_WITH_DEADLINE);
        (ActionType withoutDeadline,,) = reader.getActionTypeBySelector(protector, UNIVERSAL_ROUTER_INDEX, EXECUTE);

        assertEq(uint8(withDeadline), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(uint8(withoutDeadline), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(callee, address(router));
        assertEq(receiver, address(permit2), "router pulls the input through Permit2, so Permit2 gets the approval");
    }

    function test_GetActionTypeBySelector_OtherRouterFunctionsAreNotAllowed() external view {
        bytes4[3] memory selectors =
            [bytes4(keccak256("collectRewards(bytes)")), bytes4(keccak256("supportsInterface(bytes4)")), bytes4(0)];
        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeBySelector(protector, UNIVERSAL_ROUTER_INDEX, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
            assertEq(callee, address(0));
            assertEq(receiver, address(0));
        }
    }

    function test_GetActionTypeByCalldata_V3SwapToProtectorIsAllowedWithDeltaLimit() external view {
        (ActionType actionType, address callee, address receiver) =
            _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x00, _v3Input(address(protector), _path(usdc, weth), true)));

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(callee, address(router));
        assertEq(receiver, address(permit2));
    }

    function test_GetActionTypeByCalldata_ExecuteWithoutDeadlineIsCheckedTheSameWay() external view {
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = _v3Input(address(protector), _path(usdc, weth), true);
        bytes memory allowed = abi.encodeWithSelector(EXECUTE, hex"00", inputs);
        inputs[0] = _v3Input(OUTSIDER, _path(usdc, weth), true);
        bytes memory toOutsider = abi.encodeWithSelector(EXECUTE, hex"00", inputs);

        (ActionType allowedType,,) = _classify(UNIVERSAL_ROUTER_INDEX, allowed);
        (ActionType outsiderType,,) = _classify(UNIVERSAL_ROUTER_INDEX, toOutsider);

        assertEq(uint8(allowedType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(uint8(outsiderType), uint8(ActionType.NOT_ALLOWED));
    }

    function test_GetActionTypeByCalldata_UnknownSelectorIsNotAllowed() external view {
        (ActionType actionType, address callee,) = reader.getActionTypeByCalldata(
            protector,
            UNIVERSAL_ROUTER_INDEX,
            abi.encodeWithSignature("sweep(address,address,uint256)", usdc, OUTSIDER, 0)
        );

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, address(0));
    }

    function test_GetActionTypeByCalldata_CalldataShorterThanSelectorIsNotAllowed() external view {
        (ActionType actionType,,) = UniswapUniversalSwapRouterLibrary.getActionTypeByCalldata(
            protector, hex"359356", address(router), address(permit2)
        );

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
    }

    function test_PerformMultipleActions_ExecuteWithoutArgumentsIsRejected() external {
        bytes memory selectorOnly = abi.encodePacked(EXECUTE_WITH_DEADLINE);
        ProtocolAction memory action = _action(UNIVERSAL_ROUTER_INDEX, selectorOnly, usdc, 0);

        vm.expectRevert(bytes(""));
        _perform(action);
    }

    function test_GetActionTypeByCalldata_SecondCommandIsNotAllowed() external view {
        bytes[] memory inputs = new bytes[](2);
        inputs[0] = _v3Input(address(protector), _path(usdc, weth), true);
        inputs[1] = abi.encode(address(usdc), OUTSIDER, uint256(0));
        bytes memory swapThenSweep = abi.encodeWithSelector(EXECUTE_WITH_DEADLINE, hex"0004", inputs, block.timestamp);

        (ActionType actionType,,) = _classify(UNIVERSAL_ROUTER_INDEX, swapThenSweep);

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), "a sweep must not ride along with a swap");
    }

    function test_GetActionTypeByCalldata_CommandAndInputCountsMustBothBeOne() external view {
        bytes[] memory twoInputs = new bytes[](2);
        twoInputs[0] = _v3Input(address(protector), _path(usdc, weth), true);
        twoInputs[1] = twoInputs[0];
        bytes[] memory oneInput = new bytes[](1);
        oneInput[0] = twoInputs[0];

        (ActionType oneCommandTwoInputs,,) = _classify(
            UNIVERSAL_ROUTER_INDEX, abi.encodeWithSelector(EXECUTE_WITH_DEADLINE, hex"00", twoInputs, block.timestamp)
        );
        (ActionType noCommand,,) = _classify(
            UNIVERSAL_ROUTER_INDEX, abi.encodeWithSelector(EXECUTE_WITH_DEADLINE, hex"", oneInput, block.timestamp)
        );

        assertEq(uint8(oneCommandTwoInputs), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(noCommand), uint8(ActionType.NOT_ALLOWED));
    }

    function test_GetActionTypeByCalldata_AllowRevertFlagIsNotAllowed() external view {
        (ActionType actionType,,) =
            _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x80, _v3Input(address(protector), _path(usdc, weth), true)));

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), "a failed swap must revert, not be skipped");
    }

    function test_GetActionTypeByCalldata_OnlyTheThreeSwapCommandBytesPass() external view {
        bytes memory input = _v3Input(address(protector), _path(usdc, weth), true);
        for (uint256 command; command < 256; command++) {
            if (command == 0x00 || command == 0x08 || command == 0x10) continue;
            (ActionType actionType,,) = _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(bytes1(uint8(command)), input));
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), vm.toString(command));
        }
    }

    function test_GetActionTypeByCalldata_V3RecipientMustBeTheProtector() external view {
        address[3] memory recipients = [OUTSIDER, address(router), address(1)];
        for (uint256 i; i < recipients.length; i++) {
            (ActionType actionType,,) =
                _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x00, _v3Input(recipients[i], _path(usdc, weth), true)));
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), vm.toString(recipients[i]));
        }
    }

    function test_GetActionTypeByCalldata_V3PaidFromRouterBalanceIsNotAllowed() external view {
        bytes memory routerPaid = _v3Input(address(protector), _path(usdc, weth), false);
        (ActionType actionType,,) = _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x00, routerPaid));

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
    }

    function test_GetActionTypeByCalldata_V3MultiHopThroughUnaccountedTokenEndsInAccountedToken() external view {
        bytes memory path = abi.encodePacked(address(usdc), FEE, address(unaccounted), FEE, address(weth));

        (ActionType actionType,,) =
            _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x00, _v3Input(address(protector), path, true)));

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    function test_GetActionTypeByCalldata_V3PathMustBeWholeHops() external view {
        bytes memory oneToken = abi.encodePacked(address(weth));
        bytes memory shortHop = abi.encodePacked(address(usdc), uint16(500), address(weth));
        bytes memory trailingByte = abi.encodePacked(address(usdc), FEE, address(weth), uint8(0));
        bytes[3] memory paths = [oneToken, shortHop, trailingByte];
        for (uint256 i; i < paths.length; i++) {
            (ActionType actionType,,) =
                _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x00, _v3Input(address(protector), paths[i], true)));
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), vm.toString(paths[i].length));
        }
    }

    function test_GetActionTypeByCalldata_V3OutputMustBeAccounted() external view {
        IERC20Extended[3] memory outputs =
            [IERC20Extended(address(unaccounted)), IERC20Extended(address(synthetic)), IERC20Extended(address(0))];
        for (uint256 i; i < outputs.length; i++) {
            bytes memory path = abi.encodePacked(address(usdc), FEE, address(outputs[i]));
            (ActionType actionType,,) =
                _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x00, _v3Input(address(protector), path, true)));
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), vm.toString(address(outputs[i])));
        }
    }

    function test_GetActionTypeByCalldata_V2SwapToProtectorIsAllowedWithDeltaLimit() external view {
        (ActionType actionType, address callee, address receiver) =
            _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x08, _v2Input(address(protector), _pair(weth, usdc), true)));

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(callee, address(router));
        assertEq(receiver, address(permit2));
    }

    function test_GetActionTypeByCalldata_V2RecipientAndPayerAreChecked() external view {
        (ActionType toOutsider,,) =
            _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x08, _v2Input(OUTSIDER, _pair(weth, usdc), true)));
        bytes memory routerPaid = _v2Input(address(protector), _pair(weth, usdc), false);
        (ActionType fromRouter,,) = _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x08, routerPaid));

        assertEq(uint8(toOutsider), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(fromRouter), uint8(ActionType.NOT_ALLOWED));
    }

    function test_GetActionTypeByCalldata_V2PathNeedsTwoTokensEndingInAccountedToken() external view {
        address[] memory single = new address[](1);
        single[0] = address(usdc);
        address[] memory toUnaccounted = _pair(usdc, unaccounted);
        address[] memory throughUnaccounted = new address[](3);
        throughUnaccounted[0] = address(weth);
        throughUnaccounted[1] = address(unaccounted);
        throughUnaccounted[2] = address(usdc);

        (ActionType singleType,,) =
            _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x08, _v2Input(address(protector), single, true)));
        (ActionType unaccountedType,,) =
            _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x08, _v2Input(address(protector), toUnaccounted, true)));
        bytes memory throughInput = _v2Input(address(protector), throughUnaccounted, true);
        (ActionType throughType,,) = _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x08, throughInput));

        assertEq(uint8(singleType), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(unaccountedType), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(throughType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    function test_GetActionTypeByCalldata_V4SingleSwapToProtectorIsAllowedWithDeltaLimit() external view {
        PoolKey memory key = _poolKey(address(usdc), address(weth), address(0));
        bool zeroForOne = Currency.unwrap(key.currency0) == address(usdc);

        (ActionType actionType, address callee, address receiver) =
            _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x10, _v4Input(key, zeroForOne, "")));

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(callee, address(router));
        assertEq(receiver, address(permit2));
    }

    function test_GetActionTypeByCalldata_V4NativeOutputIsAccountedAsWeth() external view {
        PoolKey memory key = _poolKey(address(0), address(usdc), address(0));

        (ActionType actionType,,) = _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x10, _v4Input(key, false, "")));

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    /// @dev M11, fixed in master: a native V4 output is accounted as the chain's wrapped native (Config.native_wrapper),
    ///      not as the WETH entry that bridges ETH feeds. In a Polygon basket WPOL is the native wrapper and WETH is
    ///      kept as a synthetic price-only entry, so the native output is allowed only if it is read as WPOL.
    function test_GetActionTypeByCalldata_V4NativeOutputIsAccountedAsNativeWrapperNotWeth() external {
        MockToken wpol = new MockToken("Wrapped POL", "WPOL", 18, false);
        TokenConfig[] memory tokens = new TokenConfig[](3);
        tokens[0] = _buildTokenConfig(usdc, usdcFeed);
        tokens[1] = _buildTokenConfig(weth, wethFeed);
        tokens[1].is_synthetic = true;
        tokens[2] = _buildTokenConfig(wpol, new MockPriceFeed(0.2e8, 8));
        for (uint256 i = 1; i < tokens.length; i++) {
            for (uint256 j = i; j > 0 && address(tokens[j].token) < address(tokens[j - 1].token); j--) {
                (tokens[j], tokens[j - 1]) = (tokens[j - 1], tokens[j]);
            }
        }
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(reader));
        bytes32[] memory permissions = new bytes32[](1);
        permissions[0] = bytes32(type(uint256).max);
        Config memory config = _buildConfig(_params(), readers, permissions);
        config.tokens = tokens;
        config.native_wrapper = IERC20Extended(address(wpol));
        config.weth = IERC20Extended(address(weth));
        config.action_lock_seconds = 1;
        ProtectorV2 polygonProtector = new ProtectorV2(config);
        PoolKey memory nativeKey = _poolKey(address(0), address(usdc), address(0));
        PoolKey memory wethKey = _poolKey(address(usdc), address(weth), address(0));
        bool usdcIsCurrency0 = Currency.unwrap(wethKey.currency0) == address(usdc);

        (ActionType nativeOut,,) = reader.getActionTypeByCalldata(
            polygonProtector, UNIVERSAL_ROUTER_INDEX, _routerCall(0x10, _v4Input(nativeKey, false, ""))
        );
        (ActionType wethOut,,) = reader.getActionTypeByCalldata(
            polygonProtector, UNIVERSAL_ROUTER_INDEX, _routerCall(0x10, _v4Input(wethKey, usdcIsCurrency0, ""))
        );

        assertEq(uint8(nativeOut), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT), "POL read as WPOL");
        assertEq(uint8(wethOut), uint8(ActionType.NOT_ALLOWED), "the synthetic WETH entry is not accounted");
    }

    function test_GetActionTypeByCalldata_V4NativeInputIsAllowed() external view {
        PoolKey memory key = _poolKey(address(0), address(usdc), address(0));

        (ActionType actionType,,) = _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x10, _v4Input(key, true, "")));

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    function test_GetActionTypeByCalldata_V4UnaccountedOutputIsNotAllowed() external view {
        PoolKey memory key = _poolKey(address(usdc), address(unaccounted), address(0));
        bool zeroForOne = Currency.unwrap(key.currency0) == address(usdc);

        (ActionType actionType,,) = _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x10, _v4Input(key, zeroForOne, "")));

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
    }

    function test_GetActionTypeByCalldata_V4PoolWithHooksIsNotAllowed() external {
        PoolKey memory key = _poolKey(address(usdc), address(weth), makeAddr("hooks"));
        bool zeroForOne = Currency.unwrap(key.currency0) == address(usdc);

        (ActionType actionType,,) = _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x10, _v4Input(key, zeroForOne, "")));

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), "hooks run arbitrary code on every swap");
    }

    function test_GetActionTypeByCalldata_V4HookDataIsNotAllowed() external view {
        PoolKey memory key = _poolKey(address(usdc), address(weth), address(0));
        bool zeroForOne = Currency.unwrap(key.currency0) == address(usdc);

        (ActionType actionType,,) =
            _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x10, _v4Input(key, zeroForOne, hex"01")));

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
    }

    function test_GetActionTypeByCalldata_V4OnlySwapSettleAllTakeAllSequence() external view {
        PoolKey memory key = _poolKey(address(usdc), address(weth), address(0));
        bool zeroForOne = Currency.unwrap(key.currency0) == address(usdc);
        (address input, address output) = zeroForOne
            ? (Currency.unwrap(key.currency0), Currency.unwrap(key.currency1))
            : (Currency.unwrap(key.currency1), Currency.unwrap(key.currency0));
        bytes memory swapParams = abi.encode(_exactInputSingle(key, zeroForOne, ""));

        bytes[] memory params = new bytes[](3);
        params[0] = swapParams;
        params[1] = abi.encode(input, uint256(type(uint128).max));
        params[2] = abi.encode(output, uint256(0));
        bytes[4] memory wrongActions = [
            abi.encodePacked(uint8(Actions.SWAP_EXACT_IN), uint8(Actions.SETTLE_ALL), uint8(Actions.TAKE_ALL)),
            abi.encodePacked(uint8(Actions.SWAP_EXACT_IN_SINGLE), uint8(Actions.SETTLE), uint8(Actions.TAKE_ALL)),
            abi.encodePacked(uint8(Actions.SWAP_EXACT_IN_SINGLE), uint8(Actions.SETTLE_ALL), uint8(Actions.TAKE)),
            abi.encodePacked(uint8(Actions.SWAP_EXACT_IN_SINGLE), uint8(Actions.SETTLE_ALL), uint8(Actions.SWEEP))
        ];
        for (uint256 i; i < wrongActions.length; i++) {
            (ActionType actionType,,) =
                _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x10, abi.encode(wrongActions[i], params)));
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), vm.toString(i));
        }
    }

    function test_GetActionTypeByCalldata_V4ExtraActionOrParamIsNotAllowed() external view {
        PoolKey memory key = _poolKey(address(usdc), address(weth), address(0));
        bool zeroForOne = Currency.unwrap(key.currency0) == address(usdc);
        (address input, address output) = zeroForOne
            ? (Currency.unwrap(key.currency0), Currency.unwrap(key.currency1))
            : (Currency.unwrap(key.currency1), Currency.unwrap(key.currency0));
        bytes memory canonical =
            abi.encodePacked(uint8(Actions.SWAP_EXACT_IN_SINGLE), uint8(Actions.SETTLE_ALL), uint8(Actions.TAKE_ALL));

        bytes[] memory fourParams = new bytes[](4);
        fourParams[0] = abi.encode(_exactInputSingle(key, zeroForOne, ""));
        fourParams[1] = abi.encode(input, uint256(type(uint128).max));
        fourParams[2] = abi.encode(output, uint256(0));
        fourParams[3] = abi.encode(address(usdc), OUTSIDER, uint256(0));
        bytes[] memory threeParams = new bytes[](3);
        for (uint256 i; i < 3; i++) {
            threeParams[i] = fourParams[i];
        }

        (ActionType extraAction,,) = _classify(
            UNIVERSAL_ROUTER_INDEX,
            _routerCall(0x10, abi.encode(bytes.concat(canonical, bytes1(uint8(Actions.SWEEP))), fourParams))
        );
        (ActionType extraParam,,) =
            _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x10, abi.encode(canonical, fourParams)));
        (ActionType canonicalType,,) =
            _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x10, abi.encode(canonical, threeParams)));

        assertEq(uint8(extraAction), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(extraParam), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(canonicalType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    function test_GetActionTypeByCalldata_V4SettleAndTakeArePinnedToSwapDirection() external view {
        PoolKey memory key = _poolKey(address(usdc), address(weth), address(0));
        bool zeroForOne = Currency.unwrap(key.currency0) == address(usdc);
        (address input, address output) = zeroForOne
            ? (Currency.unwrap(key.currency0), Currency.unwrap(key.currency1))
            : (Currency.unwrap(key.currency1), Currency.unwrap(key.currency0));
        bytes memory actions =
            abi.encodePacked(uint8(Actions.SWAP_EXACT_IN_SINGLE), uint8(Actions.SETTLE_ALL), uint8(Actions.TAKE_ALL));

        bytes[] memory params = new bytes[](3);
        params[0] = abi.encode(_exactInputSingle(key, zeroForOne, ""));
        params[1] = abi.encode(output, uint256(type(uint128).max));
        params[2] = abi.encode(output, uint256(0));
        (ActionType settleOutput,,) = _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x10, abi.encode(actions, params)));

        params[1] = abi.encode(input, uint256(type(uint128).max));
        params[2] = abi.encode(input, uint256(0));
        (ActionType takeInput,,) = _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x10, abi.encode(actions, params)));

        assertEq(uint8(settleOutput), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(takeInput), uint8(ActionType.NOT_ALLOWED));
    }

    function test_GetActionTypeByCalldata_RobinhoodV4LayoutIsDecodedWithMinHopPrice() external {
        vm.chainId(ROBINHOOD_CHAIN_ID);
        PoolKey memory key = _poolKey(address(usdc), address(weth), address(0));
        bool zeroForOne = Currency.unwrap(key.currency0) == address(usdc);

        (ActionType allowed,,) =
            _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x10, _robinhoodV4Input(key, zeroForOne, "")));
        (ActionType withHookData,,) =
            _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x10, _robinhoodV4Input(key, zeroForOne, hex"01")));
        key.hooks = IHooks(makeAddr("hooks"));
        (ActionType withHooks,,) =
            _classify(UNIVERSAL_ROUTER_INDEX, _routerCall(0x10, _robinhoodV4Input(key, zeroForOne, "")));

        assertEq(uint8(allowed), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(uint8(withHookData), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(withHooks), uint8(ActionType.NOT_ALLOWED));
    }

    function test_PerformMultipleActions_SwapWithinOnePercentIsAcceptedAndApprovalsAreReset() external {
        uint256 amountIn = 1_000e6;
        router.setAmountOut(amountIn * 995 / 1000 * 1e12 / 3000);
        int256 navBefore = protector.getMainTokenTotalBalance();

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _action(
            PERMIT2_INDEX, _permit2Approve(usdc, address(router), amountIn, uint48(block.timestamp + 1 hours)), usdc, 0
        );
        actions[1] = _action(
            UNIVERSAL_ROUTER_INDEX,
            _routerCall(0x00, _v3Input(address(protector), _path(usdc, weth), true, amountIn)),
            usdc,
            amountIn
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(usdc.balanceOf(address(protector)), USDC_BALANCE - amountIn);
        assertEq(weth.balanceOf(address(protector)), WETH_BALANCE + router.amountOut());
        assertApproxEqAbs(protector.getMainTokenTotalBalance(), navBefore - 5e6, 1, "MEV of 0.5% is accepted");
        assertEq(usdc.allowance(address(protector), address(permit2)), 0, "ERC20 allowance left to Permit2");
        assertEq(usdc.allowance(address(protector), address(router)), 0, "ERC20 allowance left to the router");
    }

    function test_PerformMultipleActions_SwapLosingMoreThanOnePercentReverts() external {
        uint256 amountIn = 1_000e6;
        router.setAmountOut(amountIn * 980 / 1000 * 1e12 / 3000);

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _action(
            PERMIT2_INDEX, _permit2Approve(usdc, address(router), amountIn, uint48(block.timestamp + 1 hours)), usdc, 0
        );
        actions[1] = _action(
            UNIVERSAL_ROUTER_INDEX,
            _routerCall(0x00, _v3Input(address(protector), _path(usdc, weth), true, amountIn)),
            usdc,
            amountIn
        );
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_56"));
        protector.performMultipleActions(actions, new bytes(0));
    }

    function test_PerformMultipleActions_SwapReturningNothingReverts() external {
        uint256 amountIn = 1_000e6;

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _action(
            PERMIT2_INDEX, _permit2Approve(usdc, address(router), amountIn, uint48(block.timestamp + 1 hours)), usdc, 0
        );
        actions[1] = _action(
            UNIVERSAL_ROUTER_INDEX,
            _routerCall(0x00, _v3Input(address(protector), _path(usdc, weth), true, amountIn)),
            usdc,
            amountIn
        );
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_56"));
        protector.performMultipleActions(actions, new bytes(0));
    }

    function test_PerformMultipleActions_RelativeAmountIsSubstitutedBeforeVerification() external {
        uint256 points = 0.01e18;
        uint256 expectedAmountIn = USDC_BALANCE * points / 1e18;
        router.setAmountOut(expectedAmountIn * 1e12 / 3000);
        uint256 relativeAmount = (uint256(protector.TOKEN_COUNT() + protector.USDC_INDEX()) << 64) | points;

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _action(
            PERMIT2_INDEX,
            _permit2Approve(usdc, address(router), USDC_BALANCE, uint48(block.timestamp + 1 hours)),
            usdc,
            0
        );
        actions[1] = _action(
            UNIVERSAL_ROUTER_INDEX,
            _routerCall(0x00, _v3Input(address(protector), _path(usdc, weth), true, relativeAmount)),
            usdc,
            USDC_BALANCE
        );
        actions[1].relative_amount_slot_indexes = hex"09";
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(router.lastAmountIn(), expectedAmountIn);
        assertEq(usdc.balanceOf(address(protector)), USDC_BALANCE - expectedAmountIn);
    }

    function _path(IERC20Extended tokenIn, IERC20Extended tokenOut) internal pure returns (bytes memory) {
        return abi.encodePacked(address(tokenIn), FEE, address(tokenOut));
    }

    function _poolKey(address tokenA, address tokenB, address hooks) internal pure returns (PoolKey memory) {
        (address currency0, address currency1) = tokenA < tokenB ? (tokenA, tokenB) : (tokenB, tokenA);
        return PoolKey({
            currency0: Currency.wrap(currency0),
            currency1: Currency.wrap(currency1),
            fee: FEE,
            tickSpacing: 10,
            hooks: IHooks(hooks)
        });
    }

    function _exactInputSingle(PoolKey memory key, bool zeroForOne, bytes memory hookData)
        internal
        pure
        returns (IV4Router.ExactInputSingleParams memory)
    {
        return IV4Router.ExactInputSingleParams({
            poolKey: key, zeroForOne: zeroForOne, amountIn: 1e6, amountOutMinimum: 0, hookData: hookData
        });
    }

    function _v4Input(PoolKey memory key, bool zeroForOne, bytes memory hookData) internal pure returns (bytes memory) {
        return _v4Input(abi.encode(_exactInputSingle(key, zeroForOne, hookData)), key, zeroForOne);
    }

    function _robinhoodV4Input(PoolKey memory key, bool zeroForOne, bytes memory hookData)
        internal
        pure
        returns (bytes memory)
    {
        UniswapUniversalSwapRouterLibrary.RobinhoodExactInputSingleParams memory swap =
            UniswapUniversalSwapRouterLibrary.RobinhoodExactInputSingleParams({
                poolKey: key,
                zeroForOne: zeroForOne,
                amountIn: 1e6,
                amountOutMinimum: 0,
                minHopPriceX36: 0,
                hookData: hookData
            });
        return _v4Input(abi.encode(swap), key, zeroForOne);
    }

    function _v4Input(bytes memory swapParams, PoolKey memory key, bool zeroForOne)
        internal
        pure
        returns (bytes memory)
    {
        (Currency input, Currency output) = (key.currency0, key.currency1);
        if (!zeroForOne) (input, output) = (output, input);
        bytes[] memory params = new bytes[](3);
        params[0] = swapParams;
        params[1] = abi.encode(input, uint256(type(uint128).max));
        params[2] = abi.encode(output, uint256(0));
        return abi.encode(
            abi.encodePacked(uint8(Actions.SWAP_EXACT_IN_SINGLE), uint8(Actions.SETTLE_ALL), uint8(Actions.TAKE_ALL)),
            params
        );
    }
}
