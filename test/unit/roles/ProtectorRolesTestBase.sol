// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {
    ProtectorV2,
    ProtectorExtension,
    Config,
    ProtocolAction,
    ActionType,
    TokenConfig
} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {MockProtectorTestBase, MainTokenKind, ProtectorParams} from "../../helpers/MockProtectorTestBase.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";
import {MockDex} from "../../invariant/utils/MockDex.sol";
import {MockFlashLender} from "../../invariant/utils/MockFlashLender.sol";
import {MockProtocolReader} from "../../invariant/utils/MockProtocolReader.sol";
import {MockScriptedReader} from "./RolesMocks.sol";

/// Stand: USDC main token, WETH and USDC in the basket, three readers (MockDex reader with the dex on slot 0 and the
/// flash lender on slot 1, a scripted position reader with slots 0 and 2 permitted, and a scripted aux reader with one
/// aux token), a sequencer feed that is up. HOLDER owns all LP: 1 000 000 USDC entered; the Protector also holds
/// 100 WETH (300 000 USDC), so NAV is 1 300 000 USDC. Slots dex 0, lender 1 and position 0 are active, opened by a
/// pilot batch, which starts the action lock of actionLockSeconds (off by default).
abstract contract ProtectorRolesTestBase is MockProtectorTestBase {
    uint8 internal constant DEX_INDEX = 0;
    uint8 internal constant LENDER_INDEX = 1;
    uint8 internal constant POSITION_INDEX = 0;
    uint8 internal constant UNPERMITTED_INDEX = 1;
    uint8 internal constant SECOND_POSITION_INDEX = 2;
    uint8 internal constant AUX_INDEX = 0;
    uint8 internal constant ACTIVATION_INDEX = type(uint8).max;
    uint256 internal constant POINTS_SCALE = 1e18;
    uint256 internal constant ACTIVE_FLAG = 1 << 255;
    uint256 internal constant HOLDER_DEPOSIT = 1_000_000e6;
    uint256 internal constant PROTECTOR_WETH = 100e18;
    uint256 internal constant INITIAL_NAV = 1_300_000e6;
    // 1 unit of USDC, plus 2 units and the zero value of 1 wei for WETH, whose price is loaded
    uint256 internal constant DUST_FLOOR = 3;

    address internal HOLDER = makeAddr("holder");
    address internal STRANGER = makeAddr("stranger");
    address internal ACCOMPLICE = makeAddr("accomplice");

    ProtectorExtension internal extension;
    MockToken internal auxToken;
    MockPriceFeed internal sequencerFeed;
    MockDex internal dex;
    MockFlashLender internal lender;
    MockProtocolReader internal dexReader;
    MockScriptedReader internal positionReader;
    MockScriptedReader internal auxReader;
    uint8 internal dexReaderIndex;
    uint8 internal positionReaderIndex;
    uint8 internal auxReaderIndex;
    // the lock cannot be off (master 705b0111): one second unless a test contract sets it before setUp; with one
    // second setUp waits it out, so the stand starts unlocked
    uint40 internal actionLockSeconds = 1;

    function setUp() public virtual {
        ProtectorParams memory params = ProtectorParams(MainTokenKind.USDC, 0, 0, 0, 0, 0, type(uint128).max);
        _deployTokens(params);
        auxToken = new MockToken("Aux Token", "AUX", 18, false);
        sequencerFeed = new MockPriceFeed(0, 0);

        MockToken[] memory dexTokens = new MockToken[](2);
        MockPriceFeed[] memory dexFeeds = new MockPriceFeed[](2);
        (dexTokens[0], dexFeeds[0]) = (weth, wethFeed);
        (dexTokens[1], dexFeeds[1]) = (usdc, usdcFeed);
        dex = new MockDex(dexTokens, dexFeeds, ACCOMPLICE);
        lender = new MockFlashLender();
        dexReader = new MockProtocolReader(dex, lender);
        IERC20Extended[] memory legTokens = new IERC20Extended[](2);
        (legTokens[0], legTokens[1]) = (weth, usdc);
        positionReader = new MockScriptedReader(legTokens);
        auxReader = new MockScriptedReader(new IERC20Extended[](0));
        // 1 AUX (18 decimals) = 2 USDC: rate = 2e6 / 1e18 * 1e45
        auxReader.addAuxToken(auxToken, 2e33);

        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](3);
        (readers[0], readers[1], readers[2]) = (dexReader, positionReader, auxReader);
        _sortReaders(readers);
        bytes32[] memory permissions = new bytes32[](3);
        for (uint8 i = 0; i < 3; i++) {
            if (readers[i] == dexReader) {
                dexReaderIndex = i;
                permissions[i] = bytes32((uint256(1) << DEX_INDEX) | (uint256(1) << LENDER_INDEX));
            } else if (readers[i] == positionReader) {
                positionReaderIndex = i;
                permissions[i] = bytes32((uint256(1) << POSITION_INDEX) | (uint256(1) << SECOND_POSITION_INDEX));
            } else {
                auxReaderIndex = i;
            }
        }
        Config memory config = _buildConfig(params, readers, permissions);
        config.aux_reader_index = auxReaderIndex + 1;
        config.sequencer_feed_address = IChainlinkAggregator(address(sequencerFeed));
        config.action_lock_seconds = actionLockSeconds;
        protector = new ProtectorV2(config);
        extension = ProtectorExtension(payable(address(protector)));
        vm.prank(PILOT);
        extension.toggleActiveState("");

        usdc.mint(HOLDER, HOLDER_DEPOSIT);
        vm.prank(HOLDER);
        usdc.approve(address(protector), HOLDER_DEPOSIT);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(HOLDER_DEPOSIT, HOLDER, "");
        weth.mint(address(protector), PROTECTOR_WETH);

        ProtocolAction[] memory activations = new ProtocolAction[](3);
        activations[0] = _activate(dexReaderIndex, DEX_INDEX, hex"01");
        activations[1] = _activate(dexReaderIndex, LENDER_INDEX, hex"01");
        activations[2] = _activate(positionReaderIndex, POSITION_INDEX, hex"01");
        vm.prank(PILOT);
        protector.performMultipleActions(activations, "");
        if (actionLockSeconds == 1) vm.warp(block.timestamp + 1);
    }

    /// Active Protector without readers, priced like the stand, with the given roles.
    function _deployPlainProtector(address pilotAddress, address platformAddress, bool isWhitelistEnabled)
        internal
        returns (ProtectorV2 plainProtector)
    {
        Config memory config = _getPlainConfig();
        config.pilot = pilotAddress;
        config.platform = platformAddress;
        config.whitelist_enabled = isWhitelistEnabled;
        plainProtector = new ProtectorV2(config);
        vm.prank(pilotAddress);
        ProtectorExtension(payable(address(plainProtector))).toggleActiveState("");
    }

    function _getPlainConfig() internal view returns (Config memory config) {
        config = _buildConfig(
            ProtectorParams(MainTokenKind.USDC, 0, 0, 0, 0, 0, type(uint128).max),
            new IProtocolReaderV2[](0),
            new bytes32[](0)
        );
        config.action_lock_seconds = 1;
    }

    function _sortTokens(TokenConfig[] memory tokens) internal pure {
        for (uint256 i = 1; i < tokens.length; i++) {
            for (uint256 j = i; j > 0 && address(tokens[j].token) < address(tokens[j - 1].token); j--) {
                (tokens[j], tokens[j - 1]) = (tokens[j - 1], tokens[j]);
            }
        }
    }

    function _sortReaders(IProtocolReaderV2[] memory readers) internal pure {
        for (uint256 i = 1; i < readers.length; i++) {
            for (uint256 j = i; j > 0 && address(readers[j]) < address(readers[j - 1]); j--) {
                (readers[j], readers[j - 1]) = (readers[j - 1], readers[j]);
            }
        }
    }

    function _enter(ProtectorV2 targetProtector, address user, uint256 amount) internal {
        usdc.mint(user, amount);
        vm.prank(user);
        usdc.approve(address(targetProtector), amount);
        vm.prank(targetProtector.platform());
        targetProtector.increaseUserLiquidity(amount, user, "");
    }

    function _activate(uint8 readerIndex, uint8 contractIndex, bytes memory readerData)
        internal
        pure
        returns (ProtocolAction memory)
    {
        return _action(readerIndex, ACTIVATION_INDEX, bytes.concat(bytes1(contractIndex), readerData));
    }

    function _action(uint8 readerIndex, uint8 contractIndex, bytes memory data)
        internal
        pure
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: readerIndex,
            contract_index: contractIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: data,
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _approving(ProtocolAction memory action, IERC20Extended token, uint256 amount)
        internal
        pure
        returns (ProtocolAction memory)
    {
        action.approved_tokens = new IERC20Extended[](1);
        action.approved_tokens[0] = token;
        action.approved_amounts = new uint256[](1);
        action.approved_amounts[0] = amount;
        return action;
    }

    /// Position reader action on slot 0: sets its reported position and debt of token, mints and burns the
    /// Protector's wallet balance of token.
    function _positionMove(
        MockToken token,
        uint256 newPosition,
        uint256 newDebt,
        uint256 mintAmount,
        uint256 burnAmount
    ) internal view returns (ProtocolAction memory) {
        return _action(
            positionReaderIndex,
            POSITION_INDEX,
            abi.encodeCall(MockScriptedReader.execute, (token, newPosition, newDebt, mintAmount, burnAmount))
        );
    }

    /// MockDex swap on dex slot 0 with the type the MockDex reader returns for it.
    function _dexSwap(MockToken tokenOut, uint256 amountOut, MockToken tokenIn, uint256 amountIn, ActionType actionType)
        internal
        view
        returns (ProtocolAction memory)
    {
        return _approving(
            _action(
                dexReaderIndex,
                DEX_INDEX,
                abi.encodeCall(MockDex.swap, (address(tokenOut), amountOut, address(tokenIn), amountIn, actionType))
            ),
            tokenOut,
            amountOut
        );
    }

    function _flashLoan(MockToken token, uint256 amount, ProtocolAction[] memory nestedActions)
        internal
        view
        returns (ProtocolAction memory)
    {
        return _approving(
            _action(
                dexReaderIndex,
                LENDER_INDEX,
                abi.encodeCall(
                    MockFlashLender.flashLoan,
                    (address(token), amount, abi.encodeCall(ProtectorV2.performCallbackActions, (nestedActions)))
                )
            ),
            token,
            amount
        );
    }

    function _single(ProtocolAction memory action) internal pure returns (ProtocolAction[] memory actions) {
        actions = new ProtocolAction[](1);
        actions[0] = action;
    }

    function _runBatch(ProtocolAction[] memory actions) internal {
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
    }

    /// Platform signature that turns the pilot's batch into the emergency mode at the current nonce.
    function _signEmergency(ProtocolAction[] memory actions) internal view returns (bytes memory) {
        return ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY,
            protector,
            keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions))
        );
    }

    function _getNonce() internal view returns (uint256) {
        return protector.state() & type(uint208).max;
    }

    function _getAccumulatedDecreasePoints() internal view returns (uint256 accumulatedDecreasePoints) {
        (accumulatedDecreasePoints,) = protector.accumulated_total_decrease();
    }

    /// Revert data of a call failure re-raised by the Protector as revert(string(result)).
    function _reraised(bytes memory innerRevertData) internal pure returns (bytes memory) {
        return abi.encodeWithSignature("Error(string)", string(innerRevertData));
    }

    function _errorString(string memory reason) internal pure returns (bytes memory) {
        return abi.encodeWithSignature("Error(string)", reason);
    }
}
