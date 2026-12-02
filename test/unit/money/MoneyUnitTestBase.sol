// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, ProtectorExtension, Config, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {LpToken} from "../../../src/LpToken.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {MockProtectorTestBase, ProtectorParams} from "../../helpers/MockProtectorTestBase.sol";

abstract contract MoneyUnitTestBase is MockProtectorTestBase {
    uint256 internal constant DISCOUNT_FACTOR_SCALE = 1e27;
    uint256 internal constant POINTS_SCALE = 1e18;

    address internal USER = makeAddr("user");
    address internal OTHER_USER = makeAddr("otherUser");
    address internal OUTSIDER = makeAddr("outsider");

    LpToken internal lpToken;

    function _deploy(ProtectorParams memory params) internal {
        _deployTokens(params);
        _deployConfig(_buildConfig(params, new IProtocolReaderV2[](0), new bytes32[](0)));
    }

    function _deployWithReader(ProtectorParams memory params, IProtocolReaderV2 reader) internal {
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = reader;
        bytes32[] memory permissions = new bytes32[](1);
        permissions[0] = bytes32(type(uint256).max);
        _deployConfig(_buildConfig(params, readers, permissions));
        _runBatch(_readerSlotAction(0, 0, hex"00"));
        vm.warp(block.timestamp + 1);
    }

    function _deployConfig(Config memory config) internal {
        // the lock cannot be off (master 705b0111); the shortest one
        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);
        lpToken = protector.LP_TOKEN();
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");
    }

    function _enter(address user, uint256 lpAmount, uint256 mainTokenBudget) internal {
        mainToken.mint(user, mainTokenBudget);
        vm.prank(user);
        mainToken.approve(address(protector), mainTokenBudget);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(lpAmount, user, "");
    }

    function _readerSlotAction(uint8 readerIndex, uint8 contractIndex, bytes memory readerData)
        internal
        pure
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: readerIndex,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(contractIndex), readerData),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _runBatch(ProtocolAction memory action) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = action;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
    }

    function _sortTokens(TokenConfig[] memory tokens) internal pure returns (TokenConfig[] memory) {
        for (uint256 i = 1; i < tokens.length; i++) {
            for (uint256 j = i; j > 0 && address(tokens[j].token) < address(tokens[j - 1].token); j--) {
                (tokens[j], tokens[j - 1]) = (tokens[j - 1], tokens[j]);
            }
        }
        return tokens;
    }

    function _sortReaders(IProtocolReaderV2[] memory readers) internal pure {
        for (uint256 i = 1; i < readers.length; i++) {
            for (uint256 j = i; j > 0 && address(readers[j]) < address(readers[j - 1]); j--) {
                (readers[j], readers[j - 1]) = (readers[j - 1], readers[j]);
            }
        }
    }

    function _indexOf(IERC20Extended token) internal view returns (uint8 i) {
        while (protector.getToken(i).token != token) i++;
    }
}
