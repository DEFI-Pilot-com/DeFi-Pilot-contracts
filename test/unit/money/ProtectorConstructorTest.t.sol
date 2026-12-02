// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {ProtectorV2, Config, TokenConfig} from "../../../src/ProtectorV2.sol";
import {LpToken} from "../../../src/LpToken.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ICCTPTokenMessengerV2, ICCTPMessageTransmitterV2} from "../../../src/interfaces/circle/CCTPV2Interfaces.sol";
import {MainTokenKind, ProtectorParams} from "../../helpers/MockProtectorTestBase.sol";
import {MoneyUnitTestBase} from "./MoneyUnitTestBase.sol";

contract ProtectorConstructorTest is MoneyUnitTestBase {
    ProtectorParams internal params = ProtectorParams(MainTokenKind.WBTC, 100, 50, 2000, 5000, 30 days, 1_000_000e8);

    IProtocolReaderV2 internal readerA = IProtocolReaderV2(address(0x1000));
    IProtocolReaderV2 internal readerB = IProtocolReaderV2(address(0x2000));

    function setUp() public {
        _deployTokens(params);
    }

    function test_Constructor_StoresConfigurationInGetters() public {
        vm.warp(1_700_000_000);
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](2);
        readers[0] = readerA;
        readers[1] = readerB;
        bytes32[] memory permissions = new bytes32[](2);
        permissions[0] = bytes32(uint256(0x0f));
        permissions[1] = bytes32(uint256(1 << 200));
        Config memory config = _buildConfig(params, readers, permissions);
        config.action_lock_seconds = 1;
        config.accumulated_decrease_expiry_seconds = 2 days;
        config.accumulated_decrease_limit = 0.07e18;
        config.action_balance_delta_limit = 0.02e18;
        config.action_balance_rounding_limit = 0.002e18;
        config.sequencer_feed_address = IChainlinkAggregator(address(0x5E9));
        config.aux_reader_index = 2;
        config.cctp_token_messenger = ICCTPTokenMessengerV2(address(0x7001));
        config.cctp_message_transmitter = ICCTPMessageTransmitterV2(address(0x7002));
        config.cctp_domain = 6;

        protector = new ProtectorV2(config);
        LpToken lp = protector.LP_TOKEN();

        assertEq(protector.state(), 0);
        assertEq(protector.pilot(), PILOT);
        assertEq(protector.platform(), PLATFORM);
        assertEq(address(protector.MAIN_TOKEN()), address(mainToken));
        assertEq(protector.TOKEN_COUNT(), 3);
        assertEq(protector.READER_COUNT(), 2);
        assertEq(address(protector.getToken(protector.MAIN_TOKEN_INDEX()).token), address(mainToken));
        assertEq(address(protector.getToken(protector.NATIVE_INDEX()).token), address(weth));
        assertEq(address(protector.getToken(protector.WETH_INDEX()).token), address(weth));
        assertEq(address(protector.getToken(protector.USDC_INDEX()).token), address(usdc));
        assertEq(address(protector.getProtocolReader(0)), address(readerA));
        assertEq(address(protector.getProtocolReader(1)), address(readerB));
        assertEq(protector.contract_permissions(0), bytes32(uint256(0x0f)));
        assertEq(protector.contract_permissions(1), bytes32(uint256(1 << 200)));
        assertEq(protector.AUX_READER(), address(readerB));
        assertEq(protector.ACCUMULATED_DECREASE_EXPIRY_SECONDS(), 2 days);
        assertEq(protector.ACCUMULATED_DECREASE_LIMIT(), 0.07e18);
        assertEq(protector.ACTION_BALANCE_DELTA_LIMIT(), 0.02e18);
        assertEq(protector.ACTION_BALANCE_ROUNDING_LIMIT(), 0.002e18);
        assertEq(protector.MAX_MT_TOTAL_TVL(), 1_000_000e8);
        assertEq(address(protector.SEQUENCER_FEED_ADDRESS()), address(0x5E9));
        assertEq(protector.ENTRY_FEE(), 100);
        assertEq(protector.EXIT_FEE(), 50);
        assertEq(protector.HWM_FEE(), 2000);
        assertEq(protector.HWM_FEE_PROPORTION(), 5000);
        assertEq(protector.REGULAR_HWM_FEE_COOLDOWN(), 30 days);
        assertEq(address(protector.CCTP_TOKEN_MESSENGER()), address(0x7001));
        assertEq(address(protector.CCTP_MESSAGE_TRANSMITTER()), address(0x7002));
        assertEq(protector.CCTP_DOMAIN(), 6);
        assertEq(lp.name(), "DeFi Pilot Token WBTC-1700000000");
        assertEq(lp.symbol(), "dfpWBTC-1700000000");
        assertEq(lp.decimals(), 8);
        assertEq(lp.owner(), address(protector));
        assertEq(lp.totalSupply(), 0);
    }

    function test_Constructor_RejectsMoreThanSixteenTokens() public {
        Config memory config = _buildConfig(params, new IProtocolReaderV2[](0), new bytes32[](0));
        config.action_lock_seconds = 1;

        config.tokens = new TokenConfig[](17);
        vm.expectRevert(bytes("E_10"));
        new ProtectorV2(config);

        // the uint8 count of 256 tokens wraps to 0 and passes the size check; the listing check refuses it
        config.tokens = new TokenConfig[](256);
        vm.expectRevert(bytes("E_19"));
        new ProtectorV2(config);
    }

    function test_Constructor_RejectsMoreThanSixteenReaders() public {
        Config memory config = _buildConfig(params, new IProtocolReaderV2[](17), new bytes32[](17));
        config.action_lock_seconds = 1;

        vm.expectRevert(bytes("E_11"));
        new ProtectorV2(config);
    }

    function test_Constructor_RejectsUnsortedOrDuplicateTokens() public {
        Config memory config = _buildConfig(params, new IProtocolReaderV2[](0), new bytes32[](0));
        config.action_lock_seconds = 1;
        (config.tokens[0], config.tokens[1]) = (config.tokens[1], config.tokens[0]);
        vm.expectRevert(bytes("E_12"));
        new ProtectorV2(config);

        config = _buildConfig(params, new IProtocolReaderV2[](0), new bytes32[](0));
        config.action_lock_seconds = 1;
        config.tokens[1] = config.tokens[0];
        vm.expectRevert(bytes("E_12"));
        new ProtectorV2(config);
    }

    function test_Constructor_RejectsMainWethOrUsdcMissingFromTokens() public {
        Config memory config = _buildConfig(params, new IProtocolReaderV2[](0), new bytes32[](0));
        config.action_lock_seconds = 1;
        config.main_token = IERC20Extended(makeAddr("unlistedMainToken"));
        vm.expectRevert(bytes("E_19"));
        new ProtectorV2(config);

        config = _buildConfig(params, new IProtocolReaderV2[](0), new bytes32[](0));
        config.action_lock_seconds = 1;
        config.native_wrapper = IERC20Extended(makeAddr("unlistedNativeWrapper"));
        vm.expectRevert(bytes("E_19"));
        new ProtectorV2(config);

        config = _buildConfig(params, new IProtocolReaderV2[](0), new bytes32[](0));
        config.action_lock_seconds = 1;
        config.weth = IERC20Extended(makeAddr("unlistedWeth"));
        vm.expectRevert(bytes("E_19"));
        new ProtectorV2(config);

        config = _buildConfig(params, new IProtocolReaderV2[](0), new bytes32[](0));
        config.action_lock_seconds = 1;
        config.usdc = IERC20Extended(makeAddr("unlistedUsdc"));
        vm.expectRevert(bytes("E_19"));
        new ProtectorV2(config);

        config = _buildConfig(params, new IProtocolReaderV2[](0), new bytes32[](0));
        config.action_lock_seconds = 1;
        config.tokens = new TokenConfig[](0);
        vm.expectRevert(bytes("E_19"));
        new ProtectorV2(config);
    }

    function test_Constructor_RejectsUnsortedOrDuplicateReaders() public {
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](2);
        readers[0] = readerB;
        readers[1] = readerA;
        Config memory config = _buildConfig(params, readers, new bytes32[](2));
        config.action_lock_seconds = 1;
        vm.expectRevert(bytes("E_13"));
        new ProtectorV2(config);

        readers[0] = readerA;
        vm.expectRevert(bytes("E_13"));
        new ProtectorV2(config);
    }

    function test_Constructor_RejectsAuxReaderIndexBeyondReaders() public {
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](2);
        readers[0] = readerA;
        readers[1] = readerB;
        Config memory config = _buildConfig(params, readers, new bytes32[](2));
        config.action_lock_seconds = 1;

        config.aux_reader_index = 3;
        vm.expectRevert(bytes("E_18"));
        new ProtectorV2(config);

        config.aux_reader_index = 1;
        assertEq(new ProtectorV2(config).AUX_READER(), address(readerA));
        config.aux_reader_index = 0;
        assertEq(new ProtectorV2(config).AUX_READER(), address(0));
    }

    function test_Constructor_RejectsSamePilotAndPlatform() public {
        Config memory config = _buildConfig(params, new IProtocolReaderV2[](0), new bytes32[](0));
        config.action_lock_seconds = 1;
        config.platform = PILOT;

        vm.expectRevert(bytes("E_14"));
        new ProtectorV2(config);
    }

    function test_Constructor_RejectsSyntheticMainWethOrUsdc() public {
        Config memory config = _buildConfig(params, new IProtocolReaderV2[](0), new bytes32[](0));
        config.action_lock_seconds = 1;
        uint256 mainIndex = _indexIn(config.tokens, address(mainToken));
        uint256 wethIndex = _indexIn(config.tokens, address(weth));
        uint256 usdcIndex = _indexIn(config.tokens, address(usdc));

        config.tokens[mainIndex].is_synthetic = true;
        vm.expectRevert(bytes("E_15"));
        new ProtectorV2(config);

        config.tokens[mainIndex].is_synthetic = false;
        config.tokens[wethIndex].is_synthetic = true;
        vm.expectRevert(bytes("E_16"));
        new ProtectorV2(config);

        config.tokens[wethIndex].is_synthetic = false;
        config.tokens[usdcIndex].is_synthetic = true;
        vm.expectRevert(bytes("E_17"));
        new ProtectorV2(config);
    }

    function test_Constructor_AcceptsAnyFeeParametersAndZeroPilot() public {
        params.entry_fee = 20000;
        params.exit_fee = 20000;
        params.hwm_fee = 20000;
        params.hwm_fee_proportion = 20000;
        Config memory config = _buildConfig(params, new IProtocolReaderV2[](0), new bytes32[](0));
        config.action_lock_seconds = 1;
        config.pilot = address(0);

        protector = new ProtectorV2(config);

        assertEq(protector.pilot(), address(0));
        assertEq(protector.ENTRY_FEE(), 20000);
        assertEq(protector.EXIT_FEE(), 20000);
        assertEq(protector.HWM_FEE(), 20000);
        assertEq(protector.HWM_FEE_PROPORTION(), 20000);
    }

    function test_OnERC721Received_AcceptsAnyToken() public {
        Config memory config = _buildConfig(params, new IProtocolReaderV2[](0), new bytes32[](0));
        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);

        assertEq(protector.onERC721Received(OUTSIDER, OUTSIDER, 1, ""), IERC721Receiver.onERC721Received.selector);
    }

    function _indexIn(TokenConfig[] memory tokens, address token) internal pure returns (uint256 i) {
        while (address(tokens[i].token) != token) i++;
    }
}
