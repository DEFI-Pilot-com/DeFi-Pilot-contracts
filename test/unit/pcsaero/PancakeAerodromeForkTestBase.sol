// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

/// @notice Fork stand of the Pancake and Aerodrome tests: a WETH-main Protector with one ProdReader1 (reader 0, all
///         slots permitted), no aux reader, three basket tokens whose feeds never go stale.
abstract contract PancakeAerodromeForkTestBase is ProtectorTestBase {
    address internal MINTER = makeAddr("minter");

    ProdReader1 internal reader;

    function _forkConfig(
        Config memory config,
        address weth,
        address usdc,
        address[3] memory tokens,
        address[3] memory feeds
    ) internal view returns (Config memory) {
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(weth);
        config.tokens = new TokenConfig[](3);
        for (uint256 i; i < 3; i++) {
            config.tokens[i] = TokenConfig({
                token: IERC20Extended(tokens[i]),
                token_decimals: IERC20Extended(tokens[i]).decimals(),
                price_feed: IChainlinkAggregator(feeds[i]),
                heartbeat_minutes: type(uint16).max,
                feed_decimals: IChainlinkAggregator(feeds[i]).decimals(),
                is_usd_denominated: true,
                is_synthetic: false
            });
        }
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.native_wrapper = IERC20Extended(weth);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(usdc);
        config.aux_reader_index = 0;
        config.action_lock_seconds = 1;
        return config;
    }

    function _slotCall(uint8 slot, bytes memory data) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slot,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: data,
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _perform(ProtocolAction memory action) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = action;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function _reported(address token) internal view returns (uint256 amount) {
        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, _getActiveContractFlags());
        for (uint256 i; i < tokens.length; i++) {
            assertFalse(isDebt[i], "position reported as debt");
            if (address(tokens[i]) == token) amount += amounts[i];
        }
    }
}
