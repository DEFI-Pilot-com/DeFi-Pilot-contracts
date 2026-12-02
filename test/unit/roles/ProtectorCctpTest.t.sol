// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {
    ProtectorV2,
    ProtectorExtension,
    Config,
    UserHighWaterMark,
    ProtocolAction,
    CCTPTransferred
} from "../../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {ICCTPTokenMessengerV2, ICCTPMessageTransmitterV2} from "../../../src/interfaces/circle/CCTPV2Interfaces.sol";
import {MainTokenKind, ProtectorParams} from "../../helpers/MockProtectorTestBase.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {MockCctpMessageTransmitter} from "../../fuzz/utils/MockCctpMessageTransmitter.sol";
import {MockCctpTokenMessenger} from "../../fuzz/utils/MockCctpTokenMessenger.sol";
import {ProtectorRolesTestBase} from "./ProtectorRolesTestBase.sol";

contract ProtectorCctpTest is ProtectorRolesTestBase {
    uint32 internal constant LOCAL_DOMAIN = 3;
    uint32 internal constant REMOTE_DOMAIN = 6;
    uint32 internal constant FINALIZED_THRESHOLD = 2000;
    // the ten-minute window after a pilot action of decision 95; no batch runs on the CCTP Protector unless a test
    // sends one
    uint40 internal constant ACTION_LOCK = 10 minutes;

    MockCctpMessageTransmitter internal transmitter;
    MockCctpTokenMessenger internal messenger;
    ProtectorV2 internal cctpProtector;
    ProtectorExtension internal cctpExtension;
    address[] internal users;

    function setUp() public override {
        super.setUp();
        transmitter = new MockCctpMessageTransmitter(LOCAL_DOMAIN);
        messenger = new MockCctpTokenMessenger(transmitter);
        Config memory config = _buildConfig(
            ProtectorParams(MainTokenKind.USDC, 0, 0, 0, 0, 0, type(uint128).max),
            new IProtocolReaderV2[](0),
            new bytes32[](0)
        );
        config.cctp_domain = LOCAL_DOMAIN;
        config.cctp_message_transmitter = ICCTPMessageTransmitterV2(address(transmitter));
        config.cctp_token_messenger = ICCTPTokenMessengerV2(address(messenger));
        config.action_lock_seconds = ACTION_LOCK;
        cctpProtector = new ProtectorV2(config);
        cctpExtension = ProtectorExtension(payable(address(cctpProtector)));
        vm.prank(PILOT);
        cctpExtension.toggleActiveState("");

        users.push(makeAddr("first user"));
        users.push(makeAddr("second user"));
        users.push(makeAddr("third user"));
        for (uint256 i = 1; i < users.length; i++) {
            for (uint256 j = i; j > 0 && users[j] < users[j - 1]; j--) {
                (users[j], users[j - 1]) = (users[j - 1], users[j]);
            }
        }
    }

    function test_InitForCCTPTransfer_SetsLpAndHwmOfEveryUserAndSendsTheirHash() public {
        _enter(cctpProtector, users[0], 500e6);
        _enter(cctpProtector, users[2], 100e6);
        _pause(cctpProtector);
        uint256[] memory lps = new uint256[](3);
        (lps[0], lps[1], lps[2]) = (300e6, 700e6, 100e6);
        UserHighWaterMark[] memory hwms = _getHighWaterMarks();
        uint256 nonceBefore = cctpProtector.state() & type(uint208).max;
        bytes memory signature = _signInit(REMOTE_DOMAIN, lps, hwms);

        vm.prank(PILOT);
        cctpExtension.initForCCTPTransfer(REMOTE_DOMAIN, users, lps, hwms, signature);

        for (uint256 i = 0; i < 3; i++) {
            assertEq(cctpProtector.LP_TOKEN().balanceOf(users[i]), lps[i], "LP of a user");
            (uint256 highWaterMark, uint40 lastRegularUpdate) = cctpProtector.hwm_registry(users[i]);
            assertEq(highWaterMark, hwms[i].high_water_mark, "HWM of a user");
            assertEq(lastRegularUpdate, hwms[i].last_regular_update, "HWM timestamp of a user");
        }
        assertEq(transmitter.lastDestinationDomain(), REMOTE_DOMAIN, "message domain");
        assertEq(transmitter.lastRecipient(), bytes32(uint256(uint160(address(cctpProtector)))), "message recipient");
        assertEq(transmitter.lastSender(), address(cctpProtector), "message sender");
        bytes32 holdingsHash = _getHoldingsHash(LOCAL_DOMAIN, lps, hwms);
        assertEq(transmitter.lastMessageBody(), bytes.concat(holdingsHash), "message body");
        assertEq(cctpProtector.state() & type(uint208).max, nonceBefore + 1, "nonce");
    }

    function test_InitForCCTPTransfer_RevertsWhileActive() public {
        (uint256[] memory lps, UserHighWaterMark[] memory hwms) = (new uint256[](3), _getHighWaterMarks());
        bytes memory signature = _signInit(REMOTE_DOMAIN, lps, hwms);

        vm.expectRevert(bytes("E_02"));
        vm.prank(PILOT);
        cctpExtension.initForCCTPTransfer(REMOTE_DOMAIN, users, lps, hwms, signature);
    }

    function test_InitForCCTPTransfer_RevertsForAStranger() public {
        _pause(cctpProtector);

        vm.expectRevert(bytes("E_03"));
        vm.prank(STRANGER);
        cctpExtension.initForCCTPTransfer(REMOTE_DOMAIN, users, new uint256[](3), _getHighWaterMarks(), "");
    }

    function test_InitForCCTPTransfer_RevertsWithASignatureOverOtherBalances() public {
        _pause(cctpProtector);
        (uint256[] memory lps, UserHighWaterMark[] memory hwms) = (new uint256[](3), _getHighWaterMarks());
        bytes memory signature = _signInit(REMOTE_DOMAIN, lps, hwms);
        lps[1] = 1;

        vm.expectRevert(bytes("E_82"));
        vm.prank(PILOT);
        cctpExtension.initForCCTPTransfer(REMOTE_DOMAIN, users, lps, hwms, signature);
    }

    function test_InitForCCTPTransfer_RevertsForUnsortedUsers() public {
        _pause(cctpProtector);
        (users[0], users[1]) = (users[1], users[0]);
        (uint256[] memory lps, UserHighWaterMark[] memory hwms) = (new uint256[](3), _getHighWaterMarks());
        bytes memory signature = _signInit(REMOTE_DOMAIN, lps, hwms);

        vm.expectRevert(bytes("E_81"));
        vm.prank(PILOT);
        cctpExtension.initForCCTPTransfer(REMOTE_DOMAIN, users, lps, hwms, signature);
    }

    function test_InitForCCTPTransfer_RevertsForARepeatedUser() public {
        _pause(cctpProtector);
        users[1] = users[0];
        (uint256[] memory lps, UserHighWaterMark[] memory hwms) = (new uint256[](3), _getHighWaterMarks());
        bytes memory signature = _signInit(REMOTE_DOMAIN, lps, hwms);

        vm.expectRevert(bytes("E_81"));
        vm.prank(PILOT);
        cctpExtension.initForCCTPTransfer(REMOTE_DOMAIN, users, lps, hwms, signature);
    }

    /// @dev P-ROLES-3, fixed in master dded70a9: LP outside the list on the receiving Protector would share the money
    ///      of the moved holders, so the listed balances must make up the whole LP supply.
    function test_InitForCCTPTransfer_RevertsWhileAHolderOutsideTheListKeepsLp() public {
        _enter(cctpProtector, STRANGER, 1e6);
        _pause(cctpProtector);
        uint256[] memory lps = new uint256[](3);
        (lps[0], lps[1], lps[2]) = (300e6, 700e6, 100e6);
        UserHighWaterMark[] memory hwms = _getHighWaterMarks();
        bytes memory signature = _signInit(REMOTE_DOMAIN, lps, hwms);

        vm.expectRevert(bytes("E_83"));
        vm.prank(PILOT);
        cctpExtension.initForCCTPTransfer(REMOTE_DOMAIN, users, lps, hwms, signature);
    }

    function test_InitForCCTPTransfer_BurnsTheLpOfAListedHolderSetToZero() public {
        _enter(cctpProtector, users[1], 50e6);
        _pause(cctpProtector);
        uint256[] memory lps = new uint256[](3);
        (lps[0], lps[1], lps[2]) = (300e6, 0, 100e6);
        UserHighWaterMark[] memory hwms = _getHighWaterMarks();
        bytes memory signature = _signInit(REMOTE_DOMAIN, lps, hwms);

        vm.prank(PILOT);
        cctpExtension.initForCCTPTransfer(REMOTE_DOMAIN, users, lps, hwms, signature);

        assertEq(cctpProtector.LP_TOKEN().balanceOf(users[1]), 0, "LP of the holder set to zero");
        assertEq(cctpProtector.LP_TOKEN().totalSupply(), 400e6, "LP supply is the listed sum");
    }

    function test_HandleReceiveFinalizedMessage_StoresAFinalizedHashFromTheSameAddress() public {
        vm.prank(address(transmitter));
        bool isStored = cctpExtension.handleReceiveFinalizedMessage(
            REMOTE_DOMAIN,
            bytes32(uint256(uint160(address(cctpProtector)))),
            FINALIZED_THRESHOLD,
            bytes.concat(bytes32(0))
        );

        assertTrue(isStored, "finalized message refused");
    }

    function test_HandleReceiveFinalizedMessage_RefusesACallerThatIsNotTheTransmitter() public {
        vm.prank(STRANGER);
        bool isStored = cctpExtension.handleReceiveFinalizedMessage(
            REMOTE_DOMAIN,
            bytes32(uint256(uint160(address(cctpProtector)))),
            FINALIZED_THRESHOLD,
            bytes.concat(bytes32(0))
        );

        assertFalse(isStored, "message from a stranger stored");
    }

    function test_HandleReceiveFinalizedMessage_RefusesAnotherSender() public {
        vm.prank(address(transmitter));
        bool isStored = cctpExtension.handleReceiveFinalizedMessage(
            REMOTE_DOMAIN, bytes32(uint256(uint160(STRANGER))), FINALIZED_THRESHOLD, bytes.concat(bytes32(0))
        );

        assertFalse(isStored, "message of another sender stored");
    }

    function test_HandleReceiveFinalizedMessage_RefusesAMessageBelowTheFinalizedThreshold() public {
        vm.prank(address(transmitter));
        bool isStored = cctpExtension.handleReceiveFinalizedMessage(
            REMOTE_DOMAIN,
            bytes32(uint256(uint160(address(cctpProtector)))),
            FINALIZED_THRESHOLD - 1,
            bytes.concat(bytes32(0))
        );

        assertFalse(isStored, "unfinalized message stored");
    }

    function test_TransferTVLViaCCTPv2AndClearData_BurnsEveryLpAndSendsTheWholeUsdc() public {
        _populateSource();
        _relayHoldingsHash(_getSourceHoldingsHash());
        uint256 usdcBalance = usdc.balanceOf(address(cctpProtector));
        uint256 deadline = block.timestamp;

        vm.expectEmit(address(cctpProtector));
        emit CCTPTransferred(REMOTE_DOMAIN);
        vm.prank(PILOT);
        cctpExtension.transferTVLViaCCTPv2AndClearData(
            REMOTE_DOMAIN, users, 5e6, deadline, _signTransfer(REMOTE_DOMAIN, 5e6, deadline)
        );

        assertEq(messenger.lastAmount(), usdcBalance, "burned amount");
        assertEq(messenger.lastDestinationDomain(), REMOTE_DOMAIN, "destination");
        assertEq(messenger.lastMintRecipient(), bytes32(uint256(uint160(address(cctpProtector)))), "mint recipient");
        assertEq(messenger.lastBurnToken(), address(usdc), "burn token");
        assertEq(messenger.lastMaxFee(), 5e6, "max fee");
        assertEq(cctpProtector.LP_TOKEN().totalSupply(), 0, "LP left");
        assertEq(usdc.balanceOf(address(cctpProtector)), 0, "USDC left");
    }

    function test_TransferTVLViaCCTPv2AndClearData_SendsIncentivesOfAProtectorWithoutLp() public {
        usdc.mint(address(cctpProtector), 777e6);
        _pause(cctpProtector);

        vm.prank(PILOT);
        cctpExtension.transferTVLViaCCTPv2AndClearData(
            REMOTE_DOMAIN, new address[](0), 0, block.timestamp, _signTransfer(REMOTE_DOMAIN, 0, block.timestamp)
        );

        assertEq(messenger.lastAmount(), 777e6, "burned amount");
    }

    function test_TransferTVLViaCCTPv2AndClearData_RevertsWithoutTheHashFromTheDestination() public {
        _populateSource();

        vm.expectRevert(bytes("E_93"));
        vm.prank(PILOT);
        cctpExtension.transferTVLViaCCTPv2AndClearData(
            REMOTE_DOMAIN, users, 0, block.timestamp, _signTransfer(REMOTE_DOMAIN, 0, block.timestamp)
        );
    }

    function test_TransferTVLViaCCTPv2AndClearData_RevertsWhenANonceChangeDroppedTheHash() public {
        _populateSource();
        _relayHoldingsHash(_getSourceHoldingsHash());
        bytes memory whitelistSignature = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY,
            cctpProtector,
            keccak256(abi.encode(ProtectorExtension.toggleWhitelisted.selector, STRANGER))
        );
        vm.prank(PILOT);
        cctpExtension.toggleWhitelisted(STRANGER, whitelistSignature);

        vm.expectRevert(bytes("E_93"));
        vm.prank(PILOT);
        cctpExtension.transferTVLViaCCTPv2AndClearData(
            REMOTE_DOMAIN, users, 0, block.timestamp, _signTransfer(REMOTE_DOMAIN, 0, block.timestamp)
        );
    }

    function test_TransferTVLViaCCTPv2AndClearData_RevertsWhenAHolderIsLeftOut() public {
        _populateSource();
        address[] memory listedUsers = new address[](2);
        (listedUsers[0], listedUsers[1]) = (users[0], users[1]);

        vm.expectRevert(bytes("E_92"));
        vm.prank(PILOT);
        cctpExtension.transferTVLViaCCTPv2AndClearData(
            REMOTE_DOMAIN, listedUsers, 0, block.timestamp, _signTransfer(REMOTE_DOMAIN, 0, block.timestamp)
        );
    }

    function test_TransferTVLViaCCTPv2AndClearData_RevertsForUnsortedUsers() public {
        _populateSource();
        (users[0], users[1]) = (users[1], users[0]);

        vm.expectRevert(bytes("E_90"));
        vm.prank(PILOT);
        cctpExtension.transferTVLViaCCTPv2AndClearData(
            REMOTE_DOMAIN, users, 0, block.timestamp, _signTransfer(REMOTE_DOMAIN, 0, block.timestamp)
        );
    }

    function test_TransferTVLViaCCTPv2AndClearData_RevertsWhileValueIsOutsideUsdc() public {
        _populateSource();
        _relayHoldingsHash(_getSourceHoldingsHash());
        weth.mint(address(cctpProtector), 1e18);

        vm.expectRevert(bytes("E_91"));
        vm.prank(PILOT);
        cctpExtension.transferTVLViaCCTPv2AndClearData(
            REMOTE_DOMAIN, users, 0, block.timestamp, _signTransfer(REMOTE_DOMAIN, 0, block.timestamp)
        );
    }

    function test_TransferTVLViaCCTPv2AndClearData_RevertsAfterTheDeadline() public {
        _populateSource();
        _relayHoldingsHash(_getSourceHoldingsHash());
        uint256 deadline = block.timestamp - 1;

        vm.expectRevert(bytes("E_95"));
        vm.prank(PILOT);
        cctpExtension.transferTVLViaCCTPv2AndClearData(
            REMOTE_DOMAIN, users, 0, deadline, _signTransfer(REMOTE_DOMAIN, 0, deadline)
        );
    }

    function test_TransferTVLViaCCTPv2AndClearData_RevertsWithASignatureOverAnotherFee() public {
        _populateSource();
        _relayHoldingsHash(_getSourceHoldingsHash());

        vm.expectRevert(bytes("E_94"));
        vm.prank(PILOT);
        cctpExtension.transferTVLViaCCTPv2AndClearData(
            REMOTE_DOMAIN, users, 5e6, block.timestamp, _signTransfer(REMOTE_DOMAIN, 0, block.timestamp)
        );
    }

    function test_TransferTVLViaCCTPv2AndClearData_RevertsWhileActive() public {
        vm.expectRevert(bytes("E_02"));
        vm.prank(PILOT);
        cctpExtension.transferTVLViaCCTPv2AndClearData(REMOTE_DOMAIN, users, 0, block.timestamp, "");
    }

    function test_TransferTVLViaCCTPv2AndClearData_RevertsForAStranger() public {
        _pause(cctpProtector);

        vm.expectRevert(bytes("E_03"));
        vm.prank(STRANGER);
        cctpExtension.transferTVLViaCCTPv2AndClearData(REMOTE_DOMAIN, users, 0, block.timestamp, "");
    }

    /// accepted-findings "Entry, exit and HWM charges are locked after every action batch": the CCTP functions are not
    /// locked, because they run only while the Protector is frozen.
    function test_InitForCCTPTransfer_IsNotStoppedByTheActionLock() public {
        vm.prank(PILOT);
        cctpProtector.performMultipleActions(new ProtocolAction[](0), "");
        usdc.mint(users[0], 1000e6);
        vm.prank(users[0]);
        usdc.approve(address(cctpProtector), 1000e6);
        vm.expectRevert(bytes("E_26"));
        vm.prank(PLATFORM);
        cctpProtector.increaseUserLiquidity(1000e6, users[0], "");
        _pause(cctpProtector);
        uint256[] memory lps = new uint256[](3);
        (lps[0], lps[1], lps[2]) = (300e6, 700e6, 100e6);
        UserHighWaterMark[] memory hwms = _getHighWaterMarks();
        bytes memory signature = _signInit(REMOTE_DOMAIN, lps, hwms);

        vm.prank(PILOT);
        cctpExtension.initForCCTPTransfer(REMOTE_DOMAIN, users, lps, hwms, signature);

        assertEq(cctpProtector.LP_TOKEN().totalSupply(), 1100e6, "LP set during the lock");
        assertEq(transmitter.lastMessageBody(), bytes.concat(_getHoldingsHash(LOCAL_DOMAIN, lps, hwms)), "message");
    }

    /// The same section: the transfer of the TVL is not locked either.
    function test_TransferTVLViaCCTPv2AndClearData_IsNotStoppedByTheActionLock() public {
        _enter(cctpProtector, users[0], 300e6);
        _enter(cctpProtector, users[1], 200e6);
        vm.prank(PILOT);
        cctpProtector.performMultipleActions(new ProtocolAction[](0), "");
        vm.expectRevert(bytes("E_26"));
        vm.prank(PILOT);
        cctpProtector.decreaseUserLiquidity(POINTS_SCALE, users[0]);
        _pause(cctpProtector);
        _relayHoldingsHash(_getSourceHoldingsHash());

        vm.prank(PILOT);
        cctpExtension.transferTVLViaCCTPv2AndClearData(
            REMOTE_DOMAIN, users, 0, block.timestamp, _signTransfer(REMOTE_DOMAIN, 0, block.timestamp)
        );

        assertEq(messenger.lastAmount(), 500e6, "burned amount");
        assertEq(cctpProtector.LP_TOKEN().totalSupply(), 0, "LP left");
    }

    function _pause(ProtectorV2 targetProtector) internal {
        vm.prank(PILOT);
        ProtectorExtension(payable(address(targetProtector))).toggleActiveState("");
    }

    function _populateSource() internal {
        _enter(cctpProtector, users[0], 300e6);
        _enter(cctpProtector, users[1], 200e6);
        _enter(cctpProtector, users[2], 100e6);
        usdc.mint(address(cctpProtector), 60e6);
        _pause(cctpProtector);
    }

    function _getHighWaterMarks() internal view returns (UserHighWaterMark[] memory hwms) {
        hwms = new UserHighWaterMark[](3);
        hwms[0] = UserHighWaterMark(330e6, uint40(block.timestamp - 1));
        hwms[1] = UserHighWaterMark(0, 0);
        hwms[2] = UserHighWaterMark(1, type(uint40).max);
    }

    function _getHoldingsHash(uint32 destination, uint256[] memory lps, UserHighWaterMark[] memory hwms)
        internal
        view
        returns (bytes32 holdingsHash)
    {
        holdingsHash = keccak256(
            abi.encode(
                destination, address(cctpProtector), ProtectorExtension.transferTVLViaCCTPv2AndClearData.selector
            )
        );
        for (uint256 i = 0; i < users.length; i++) {
            holdingsHash = keccak256(abi.encode(holdingsHash, users[i], lps[i], hwms[i]));
        }
    }

    function _getSourceHoldingsHash() internal view returns (bytes32) {
        uint256[] memory lps = new uint256[](3);
        UserHighWaterMark[] memory hwms = new UserHighWaterMark[](3);
        for (uint256 i = 0; i < 3; i++) {
            lps[i] = cctpProtector.LP_TOKEN().balanceOf(users[i]);
            (uint256 highWaterMark, uint40 lastRegularUpdate) = cctpProtector.hwm_registry(users[i]);
            hwms[i] = UserHighWaterMark(highWaterMark, lastRegularUpdate);
        }
        return _getHoldingsHash(REMOTE_DOMAIN, lps, hwms);
    }

    function _relayHoldingsHash(bytes32 holdingsHash) internal {
        bytes memory messageBody = bytes.concat(holdingsHash);
        transmitter.relayMessage(address(cctpProtector), REMOTE_DOMAIN, FINALIZED_THRESHOLD, messageBody);
    }

    function _signInit(uint32 source, uint256[] memory lps, UserHighWaterMark[] memory hwms)
        internal
        view
        returns (bytes memory)
    {
        bytes32 digest = keccak256(
            abi.encode(block.chainid, address(cctpProtector), cctpProtector.state(), source, users, lps, hwms)
        );
        return ConfirmationSignatures.signConfirmation(PLATFORM_PRIVATE_KEY, digest);
    }

    function _signTransfer(uint32 destination, uint256 maxFee, uint256 deadline) internal view returns (bytes memory) {
        bytes32 digest = keccak256(
            abi.encode(
                destination,
                address(cctpProtector),
                ProtectorExtension.transferTVLViaCCTPv2AndClearData.selector,
                maxFee,
                deadline
            )
        );
        return ConfirmationSignatures.signConfirmation(PLATFORM_PRIVATE_KEY, digest);
    }
}
