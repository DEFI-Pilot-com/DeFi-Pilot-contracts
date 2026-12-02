// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test, stdError} from "forge-std/Test.sol";
import {
    ActionType, Config, ProtectorV2, TokenConfig, AUX_RATE_SCALE
} from "../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IAuxRateReader} from "../../src/interfaces/IAuxRateReader.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ICCTPTokenMessengerV2, ICCTPMessageTransmitterV2} from "../../src/interfaces/circle/CCTPV2Interfaces.sol";
import {MockERC20ExtendedTest, MockChainlinkAggregatorTest} from "./ProtectorV2Test.t.sol";

contract BigAuxReader is IProtocolReaderV2, IAuxRateReader {
    IERC20Extended[] internal tokens_;

    constructor(uint256 count) {
        for (uint256 i = 0; i < count; i++) tokens_.push(IERC20Extended(address(uint160(0xA00000 + i))));
    }

    function getAuxTokens(bytes32, bool) external view returns (IERC20Extended[] memory) { return tokens_; }

    function getAuxRate(ProtectorV2, uint8) external pure returns (uint256) { return AUX_RATE_SCALE; }

    function getAuxRates(ProtectorV2, bytes32) external pure
        returns (uint8[] memory indexes, uint256[] memory rates)
    {
        indexes = new uint8[](0);
        rates = new uint256[](0);
    }

    function getTokenBalances(ProtectorV2, bytes32) external pure
        returns (IERC20Extended[] memory t, uint256[] memory a, bool[] memory d)
    {
        t = new IERC20Extended[](0);
        a = new uint256[](0);
        d = new bool[](0);
    }

    function getLibraryInfo() external pure returns (string[] memory info) {
        info = new string[](1);
        info[0] = "big aux";
    }

    function checkReaderData(ProtectorV2, uint8, bytes calldata) external pure returns (bool) { return false; }

    function getActionTypeBySelector(ProtectorV2, uint8, bytes4) external pure
        returns (ActionType, address, address) { return (ActionType.NOT_ALLOWED, address(0), address(0)); }

    function getActionTypeByCalldata(ProtectorV2, uint8, bytes calldata) external pure
        returns (ActionType, address, address) { return (ActionType.NOT_ALLOWED, address(0), address(0)); }
}

contract AuxRegistryCeilingTest is Test {
    address internal PILOT = makeAddr("pilot");
    address internal PLATFORM = makeAddr("platform");

    function _deploy(uint256 auxCount) internal returns (ProtectorV2) {
        MockERC20ExtendedTest main = new MockERC20ExtendedTest("Main", "MAIN", 18);
        MockERC20ExtendedTest other = new MockERC20ExtendedTest("Other", "OTHER", 18);
        MockChainlinkAggregatorTest feed = new MockChainlinkAggregatorTest(1e8, 8);
        BigAuxReader reader = new BigAuxReader(auxCount);

        TokenConfig[] memory tokens = new TokenConfig[](2);
        (IERC20Extended a, IERC20Extended b) = address(main) < address(other)
            ? (IERC20Extended(address(main)), IERC20Extended(address(other)))
            : (IERC20Extended(address(other)), IERC20Extended(address(main)));
        tokens[0] = _tokenConfig(a, IChainlinkAggregator(address(feed)));
        tokens[1] = _tokenConfig(b, IChainlinkAggregator(address(feed)));

        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(reader));
        bytes32[] memory permissions = new bytes32[](1);
        permissions[0] = bytes32(type(uint256).max);

        Config memory config = Config({
            pilot: PILOT, platform: PLATFORM,
            pilot_replacement_hash: bytes32(0), platform_replacement_hash: bytes32(0),
            main_token: IERC20Extended(address(main)),
            whitelist_enabled: false,
            accumulated_decrease_expiry_seconds: 1 days,
            accumulated_decrease_limit: 5e16,
            action_balance_delta_limit: 1e16,
            action_balance_rounding_limit: 1e15,
            max_mt_total_tvl: type(uint256).max,
            hwm_fee: 0, hwm_fee_proportion: 5_000, exit_fee: 0, entry_fee: 0,
            regular_hwm_fee_cooldown_seconds: 30 days,
            action_lock_seconds: 1,
            tokens: tokens, protocol_readers: readers,
            aux_reader_index: 1,
            contract_permissions: permissions,
            sequencer_feed_address: IChainlinkAggregator(address(0)),
            native_wrapper: IERC20Extended(address(other)),
            weth: IERC20Extended(address(other)),
            usdc: IERC20Extended(address(main)),
            cctp_token_messenger: ICCTPTokenMessengerV2(address(0)),
            cctp_message_transmitter: ICCTPMessageTransmitterV2(address(0)),
            cctp_domain: 0
        });
        return new ProtectorV2(config);
    }

    function _tokenConfig(IERC20Extended token, IChainlinkAggregator f)
        internal view returns (TokenConfig memory)
    {
        return TokenConfig({
            token: token, token_decimals: token.decimals(), price_feed: f,
            heartbeat_minutes: 1 days / 60, feed_decimals: f.decimals(),
            is_usd_denominated: true, is_synthetic: false
        });
    }

    function test_SmallRegistryWorks() external {
        ProtectorV2 p = _deploy(17);
        p.getMainTokenTotalBalance();
    }

    function test_FullRegistryOf255() external {
        ProtectorV2 p = _deploy(255);
        p.getMainTokenTotalBalance();
    }
}
