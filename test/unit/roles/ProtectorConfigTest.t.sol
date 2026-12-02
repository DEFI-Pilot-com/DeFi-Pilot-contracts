// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, Config, TokenConfig, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ProtectorRolesTestBase} from "./ProtectorRolesTestBase.sol";

contract ProtectorConfigTest is ProtectorRolesTestBase {
    function test_Constructor_KeepsSixteenTokensAndSixteenReadersWithExtremeFields() public {
        Config memory config = _getPlainConfig();
        TokenConfig[] memory tokens = new TokenConfig[](16);
        tokens[0] = config.tokens[0];
        tokens[1] = config.tokens[1];
        for (uint256 i = 2; i < 16; i++) {
            tokens[i] = TokenConfig({
                token: IERC20Extended(address(uint160(uint256(keccak256(abi.encode("token", i)))))),
                token_decimals: uint8(i % 2 == 0 ? 127 : 0),
                price_feed: IChainlinkAggregator(address(uint160(uint256(keccak256(abi.encode("feed", i)))))),
                heartbeat_minutes: i % 2 == 0 ? type(uint16).max : 1,
                feed_decimals: uint8(i % 2 == 0 ? 0 : 127),
                is_usd_denominated: i % 2 == 0,
                is_synthetic: i % 3 == 0
            });
        }
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](16);
        config.contract_permissions = new bytes32[](16);
        for (uint256 i = 0; i < 16; i++) {
            readers[i] = IProtocolReaderV2(address(uint160(uint256(keccak256(abi.encode("reader", i))))));
            config.contract_permissions[i] = keccak256(abi.encode("permissions", i));
        }
        _sortTokens(tokens);
        _sortReaders(readers);
        config.tokens = tokens;
        config.protocol_readers = readers;
        config.aux_reader_index = 16;

        ProtectorV2 configuredProtector = new ProtectorV2(config);

        assertEq(configuredProtector.TOKEN_COUNT(), 16, "token count");
        assertEq(configuredProtector.READER_COUNT(), 16, "reader count");
        for (uint8 i = 0; i < 16; i++) {
            TokenConfig memory stored = configuredProtector.getToken(i);
            assertEq(address(stored.token), address(tokens[i].token), "token");
            assertEq(stored.token_decimals, tokens[i].token_decimals, "token decimals");
            assertEq(address(stored.price_feed), address(tokens[i].price_feed), "price feed");
            assertEq(stored.heartbeat_minutes, tokens[i].heartbeat_minutes, "heartbeat");
            assertEq(stored.feed_decimals, tokens[i].feed_decimals, "feed decimals");
            assertEq(stored.is_usd_denominated, tokens[i].is_usd_denominated, "USD denomination");
            assertEq(stored.is_synthetic, tokens[i].is_synthetic, "synthetic flag");
            assertEq(address(configuredProtector.getProtocolReader(i)), address(readers[i]), "reader");
            assertEq(configuredProtector.contract_permissions(i), config.contract_permissions[i], "permissions");
        }
        assertEq(configuredProtector.AUX_READER(), address(readers[15]), "aux reader");
        assertEq(
            address(configuredProtector.getToken(configuredProtector.MAIN_TOKEN_INDEX()).token), address(usdc), "main"
        );
        assertEq(address(configuredProtector.getToken(configuredProtector.WETH_INDEX()).token), address(weth), "WETH");
        assertEq(address(configuredProtector.getToken(configuredProtector.USDC_INDEX()).token), address(usdc), "USDC");
        vm.expectRevert(bytes("E_08"));
        configuredProtector.getToken(16);
        vm.expectRevert(bytes("E_09"));
        configuredProtector.getProtocolReader(16);
    }

    function test_AuxPricing_IsOffWithoutAnAuxReader() public {
        ProtectorV2 plainProtector = _deployPlainProtector(PILOT, PLATFORM, false);

        assertEq(plainProtector.getAuxTokensInfo(false).length, 0, "aux tokens");
        assertEq(plainProtector.getAuxRate(0), 0, "aux rate");
        vm.prank(PILOT);
        plainProtector.performMultipleActions(new ProtocolAction[](0), "");
    }
}
