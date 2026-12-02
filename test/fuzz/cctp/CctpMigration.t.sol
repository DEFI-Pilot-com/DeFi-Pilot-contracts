// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, ProtectorExtension, Config, UserHighWaterMark} from "../../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {ICCTPTokenMessengerV2, ICCTPMessageTransmitterV2} from "../../../src/interfaces/circle/CCTPV2Interfaces.sol";
import {MockProtectorTestBase, MainTokenKind, ProtectorParams} from "../../helpers/MockProtectorTestBase.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {MockCctpMessageTransmitter} from "../utils/MockCctpMessageTransmitter.sol";
import {MockCctpTokenMessenger} from "../utils/MockCctpTokenMessenger.sol";

enum MigrationBreak {
    NONE,
    EXTRA_LP_SENT,
    HASH_NOT_RELAYED,
    DEADLINE_PASSED,
    HOLDER_LEFT_OUT,
    FORGED_SIGNATURE,
    LOW_FINALITY,
    VALUE_OUTSIDE_USDC,
    SOURCE_ACTIVE
}

contract CctpMigrationTest is MockProtectorTestBase {
    uint32 internal constant SOURCE_DOMAIN = 3;
    uint32 internal constant DESTINATION_DOMAIN = 6;
    uint32 internal constant FINALIZED_THRESHOLD = 2000;
    uint32 internal constant LOW_FINALITY_THRESHOLD = 1000;
    uint256 internal constant DISCOUNT_FACTOR_SCALE = 1e27;
    address internal constant PROTECTOR_ADDRESS = address(uint160(uint256(keccak256("protector on both chains"))));

    MockCctpMessageTransmitter internal sourceTransmitter;
    MockCctpMessageTransmitter internal destinationTransmitter;
    MockCctpTokenMessenger internal sourceMessenger;
    MockCctpTokenMessenger internal destinationMessenger;

    struct Holdings {
        address[] users;
        uint256[] lpBalances;
        UserHighWaterMark[] highWaterMarks;
        uint256 usdcBalance;
        uint256 lpSupply;
    }

    function setUp() public {
        _deployTokens(_getProtectorParams());
        sourceTransmitter = new MockCctpMessageTransmitter(SOURCE_DOMAIN);
        destinationTransmitter = new MockCctpMessageTransmitter(DESTINATION_DOMAIN);
        sourceMessenger = new MockCctpTokenMessenger(sourceTransmitter);
        destinationMessenger = new MockCctpTokenMessenger(destinationTransmitter);
    }

    function testFuzz_InitForCCTPTransfer_RejectsOmittedPreviousHolder(uint256 lpBalanceSeed) public {
        _deployProtectorAt(DESTINATION_DOMAIN, destinationTransmitter, destinationMessenger);
        ProtectorV2 destinationProtector = ProtectorV2(payable(PROTECTOR_ADDRESS));
        ProtectorExtension destinationExtension = ProtectorExtension(payable(PROTECTOR_ADDRESS));
        address firstUser = makeAddr("first CCTP holder");
        address secondUser = makeAddr("second CCTP holder");
        if (firstUser > secondUser) (firstUser, secondUser) = (secondUser, firstUser);
        address[] memory users = new address[](2);
        users[0] = firstUser;
        users[1] = secondUser;
        uint256[] memory lps = new uint256[](2);
        lps[0] = bound(lpBalanceSeed, 1, 1_000_000e6);
        lps[1] = lps[0];
        UserHighWaterMark[] memory hwms = new UserHighWaterMark[](2);
        bytes memory signature = ConfirmationSignatures.signConfirmation(
            PLATFORM_PRIVATE_KEY,
            keccak256(abi.encode(block.chainid, PROTECTOR_ADDRESS, destinationProtector.state(), SOURCE_DOMAIN, users, lps, hwms))
        );
        vm.prank(PILOT);
        destinationExtension.initForCCTPTransfer(SOURCE_DOMAIN, users, lps, hwms, signature);
        bytes memory previousMessage = destinationTransmitter.lastMessageBody();
        uint256 previousState = destinationProtector.state();
        uint256 previousBalance = lps[0];

        users = new address[](1);
        users[0] = firstUser;
        lps = new uint256[](1);
        lps[0] = previousBalance + 1;
        hwms = new UserHighWaterMark[](1);
        hwms[0] = UserHighWaterMark(previousBalance, uint40(block.timestamp));
        signature = ConfirmationSignatures.signConfirmation(
            PLATFORM_PRIVATE_KEY,
            keccak256(abi.encode(block.chainid, PROTECTOR_ADDRESS, previousState, SOURCE_DOMAIN, users, lps, hwms))
        );
        vm.expectRevert(bytes("E_83"));
        vm.prank(PILOT);
        destinationExtension.initForCCTPTransfer(SOURCE_DOMAIN, users, lps, hwms, signature);

        assertEq(destinationProtector.LP_TOKEN().balanceOf(firstUser), previousBalance);
        assertEq(destinationProtector.LP_TOKEN().balanceOf(secondUser), previousBalance);
        assertEq(destinationProtector.LP_TOKEN().totalSupply(), previousBalance * 2);
        assertEq(destinationProtector.state(), previousState);
        (uint256 highWaterMark, uint40 lastRegularUpdate) = destinationProtector.hwm_registry(firstUser);
        assertEq(highWaterMark, 0);
        assertEq(lastRegularUpdate, 0);
        assertEq(destinationTransmitter.lastMessageBody(), previousMessage);
    }

    function testFuzz_InitForCCTPTransfer_ClearsListedPreviousHolder(uint256 lpBalanceSeed) public {
        _deployProtectorAt(DESTINATION_DOMAIN, destinationTransmitter, destinationMessenger);
        ProtectorV2 destinationProtector = ProtectorV2(payable(PROTECTOR_ADDRESS));
        address firstUser = makeAddr("first CCTP holder");
        address secondUser = makeAddr("second CCTP holder");
        if (firstUser > secondUser) (firstUser, secondUser) = (secondUser, firstUser);
        uint256 previousBalance = bound(lpBalanceSeed, 1, 1_000_000e6);
        vm.startPrank(PROTECTOR_ADDRESS);
        destinationProtector.LP_TOKEN().mint(secondUser, previousBalance);
        vm.stopPrank();

        address[] memory users = new address[](2);
        users[0] = firstUser;
        users[1] = secondUser;
        uint256[] memory lps = new uint256[](2);
        lps[0] = previousBalance + 1;
        UserHighWaterMark[] memory hwms = new UserHighWaterMark[](2);
        bytes memory signature = ConfirmationSignatures.signConfirmation(
            PLATFORM_PRIVATE_KEY,
            keccak256(abi.encode(block.chainid, PROTECTOR_ADDRESS, destinationProtector.state(), SOURCE_DOMAIN, users, lps, hwms))
        );
        vm.prank(PILOT);
        ProtectorExtension(payable(PROTECTOR_ADDRESS)).initForCCTPTransfer(SOURCE_DOMAIN, users, lps, hwms, signature);

        assertEq(destinationProtector.LP_TOKEN().balanceOf(firstUser), lps[0]);
        assertEq(destinationProtector.LP_TOKEN().balanceOf(secondUser), 0);
        assertEq(destinationProtector.LP_TOKEN().totalSupply(), lps[0]);
        assertEq(destinationTransmitter.lastSender(), PROTECTOR_ADDRESS);
    }

    function testFuzz_TransferTVLViaCCTPv2AndClearData_MovesExactlyTheHoldings(
        uint256 seed,
        uint8 holderCountSeed,
        uint256 cctpFeeSeed,
        uint8 migrationBreakSeed
    ) public {
        MigrationBreak migrationBreak = MigrationBreak(migrationBreakSeed % 9);
        ProtectorV2 movedProtector = ProtectorV2(payable(PROTECTOR_ADDRESS));
        ProtectorExtension movedProtectorExtension = ProtectorExtension(payable(PROTECTOR_ADDRESS));
        uint256 emptyChainState = vm.snapshotState();

        _deployProtectorAt(SOURCE_DOMAIN, sourceTransmitter, sourceMessenger);
        vm.prank(PILOT);
        movedProtectorExtension.toggleActiveState("");
        Holdings memory holdings = _populateHolders(seed, 2 + holderCountSeed % 4);
        vm.prank(PILOT);
        movedProtectorExtension.toggleActiveState("");
        uint256 sourceChainState = vm.snapshotState();

        vm.revertToState(emptyChainState);
        _deployProtectorAt(DESTINATION_DOMAIN, destinationTransmitter, destinationMessenger);
        uint256[] memory sentLpBalances = holdings.lpBalances;
        if (migrationBreak == MigrationBreak.EXTRA_LP_SENT) {
            sentLpBalances = new uint256[](holdings.lpBalances.length);
            for (uint256 i = 0; i < holdings.lpBalances.length; i++) sentLpBalances[i] = holdings.lpBalances[i];
            sentLpBalances[0] += 1;
        }
        bytes32 initDigest = keccak256(
            abi.encode(
                block.chainid,
                PROTECTOR_ADDRESS,
                movedProtector.state(),
                SOURCE_DOMAIN,
                holdings.users,
                sentLpBalances,
                holdings.highWaterMarks
            )
        );
        bytes memory initSignature = ConfirmationSignatures.signConfirmation(PLATFORM_PRIVATE_KEY, initDigest);
        vm.prank(PILOT);
        movedProtectorExtension.initForCCTPTransfer(
            SOURCE_DOMAIN, holdings.users, sentLpBalances, holdings.highWaterMarks, initSignature
        );

        for (uint256 i = 0; i < holdings.users.length; i++) {
            assertEq(movedProtector.LP_TOKEN().balanceOf(holdings.users[i]), sentLpBalances[i], "LP on destination");
            (uint256 highWaterMark, uint40 lastRegularUpdate) = movedProtector.hwm_registry(holdings.users[i]);
            assertEq(highWaterMark, holdings.highWaterMarks[i].high_water_mark, "HWM on destination");
            assertEq(lastRegularUpdate, holdings.highWaterMarks[i].last_regular_update, "HWM timestamp on destination");
        }
        assertEq(destinationTransmitter.lastDestinationDomain(), SOURCE_DOMAIN, "hash sent to the wrong domain");
        assertEq(
            destinationTransmitter.lastRecipient(), bytes32(uint256(uint160(PROTECTOR_ADDRESS))), "hash sent to the wrong address"
        );
        bytes memory holdingsHashMessage = destinationTransmitter.lastMessageBody();
        uint256 destinationChainState = vm.snapshotState();

        vm.revertToState(sourceChainState);
        if (migrationBreak != MigrationBreak.HASH_NOT_RELAYED) {
            uint32 finalityThreshold =
                migrationBreak == MigrationBreak.LOW_FINALITY ? LOW_FINALITY_THRESHOLD : FINALIZED_THRESHOLD;
            sourceTransmitter.relayMessage(PROTECTOR_ADDRESS, DESTINATION_DOMAIN, finalityThreshold, holdingsHashMessage);
        }
        if (migrationBreak == MigrationBreak.VALUE_OUTSIDE_USDC) weth.mint(PROTECTOR_ADDRESS, 10e18);
        if (migrationBreak == MigrationBreak.SOURCE_ACTIVE) {
            bytes memory activationSignature = ConfirmationSignatures.signConfirmationWithNonce(
                PLATFORM_PRIVATE_KEY,
                movedProtector,
                keccak256(abi.encode(ProtectorExtension.toggleActiveState.selector))
            );
            vm.prank(PILOT);
            movedProtectorExtension.toggleActiveState(activationSignature);
        }
        uint256 maxFee = holdings.usdcBalance / 100;
        uint256 deadline = migrationBreak == MigrationBreak.DEADLINE_PASSED ? block.timestamp - 1 : block.timestamp + 1 hours;
        address[] memory listedUsers = holdings.users;
        if (migrationBreak == MigrationBreak.HOLDER_LEFT_OUT) {
            listedUsers = new address[](holdings.users.length - 1);
            for (uint256 i = 0; i < listedUsers.length; i++) listedUsers[i] = holdings.users[i];
        }
        bytes memory transferSignature = migrationBreak == MigrationBreak.FORGED_SIGNATURE
            ? abi.encodePacked(keccak256("x"), keccak256("y"), uint8(27))
            : ConfirmationSignatures.signConfirmation(
                PLATFORM_PRIVATE_KEY,
                keccak256(
                    abi.encode(
                        DESTINATION_DOMAIN,
                        PROTECTOR_ADDRESS,
                        ProtectorExtension.transferTVLViaCCTPv2AndClearData.selector,
                        maxFee,
                        deadline
                    )
                )
            );

        if (migrationBreak != MigrationBreak.NONE) {
            vm.expectRevert(bytes(_getExpectedTransferError(migrationBreak)));
            vm.prank(PILOT);
            movedProtectorExtension.transferTVLViaCCTPv2AndClearData(
                DESTINATION_DOMAIN, listedUsers, maxFee, deadline, transferSignature
            );
            return;
        }

        vm.prank(PILOT);
        movedProtectorExtension.transferTVLViaCCTPv2AndClearData(
            DESTINATION_DOMAIN, listedUsers, maxFee, deadline, transferSignature
        );

        assertEq(sourceMessenger.lastAmount(), holdings.usdcBalance, "burned amount");
        assertEq(sourceMessenger.lastDestinationDomain(), DESTINATION_DOMAIN, "destination domain");
        assertEq(sourceMessenger.lastMintRecipient(), bytes32(uint256(uint160(PROTECTOR_ADDRESS))), "mint recipient");
        assertEq(movedProtector.LP_TOKEN().totalSupply(), 0, "LP left on the source");
        assertEq(movedProtector.getMainTokenTotalBalance(), 0, "value left on the source");

        vm.revertToState(destinationChainState);
        uint256 cctpFee = bound(cctpFeeSeed, 0, maxFee);
        usdc.mint(PROTECTOR_ADDRESS, holdings.usdcBalance - cctpFee);
        bytes memory startSignature = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY, movedProtector, keccak256(abi.encode(ProtectorExtension.toggleActiveState.selector))
        );
        vm.prank(PILOT);
        movedProtectorExtension.toggleActiveState(startSignature);

        assertEq(movedProtector.LP_TOKEN().totalSupply(), holdings.lpSupply, "LP supply after the move");
        assertEq(uint256(movedProtector.getMainTokenTotalBalance()), holdings.usdcBalance - cctpFee, "NAV after the move");
        assertEq(
            movedProtector.getDiscountFactor(),
            (holdings.usdcBalance - cctpFee) * DISCOUNT_FACTOR_SCALE / holdings.lpSupply,
            "price of a share after the move"
        );
    }

    function _getProtectorParams() internal pure returns (ProtectorParams memory) {
        return ProtectorParams(MainTokenKind.USDC, 10, 10, 2000, 5000, 1 days, type(uint128).max);
    }

    function _getExpectedTransferError(MigrationBreak migrationBreak) internal pure returns (string memory) {
        if (
            migrationBreak == MigrationBreak.EXTRA_LP_SENT || migrationBreak == MigrationBreak.HASH_NOT_RELAYED
                || migrationBreak == MigrationBreak.LOW_FINALITY
        ) return "E_93";
        if (migrationBreak == MigrationBreak.DEADLINE_PASSED) return "E_95";
        if (migrationBreak == MigrationBreak.HOLDER_LEFT_OUT) return "E_92";
        if (migrationBreak == MigrationBreak.FORGED_SIGNATURE) return "E_94";
        if (migrationBreak == MigrationBreak.VALUE_OUTSIDE_USDC) return "E_91";
        return "E_02";
    }

    function _deployProtectorAt(
        uint32 cctpDomain,
        MockCctpMessageTransmitter messageTransmitter,
        MockCctpTokenMessenger tokenMessenger
    ) internal {
        Config memory config = _buildConfig(_getProtectorParams(), new IProtocolReaderV2[](0), new bytes32[](0));
        config.cctp_domain = cctpDomain;
        config.cctp_message_transmitter = ICCTPMessageTransmitterV2(address(messageTransmitter));
        config.cctp_token_messenger = ICCTPTokenMessengerV2(address(tokenMessenger));
        config.action_lock_seconds = 1;
        deployCodeTo("ProtectorV2.sol:ProtectorV2", abi.encode(config), PROTECTOR_ADDRESS);
    }

    function _populateHolders(uint256 seed, uint256 userCount) internal returns (Holdings memory holdings) {
        ProtectorV2 sourceProtector = ProtectorV2(payable(PROTECTOR_ADDRESS));
        address[] memory candidates = new address[](userCount + 2);
        for (uint256 i = 0; i < userCount; i++) {
            address user = makeAddr(string.concat("migrant", vm.toString(i)));
            candidates[i] = user;
            uint256 depositAmount = bound(uint256(keccak256(abi.encode(seed, i))), 1e6, 1_000_000e6);
            usdc.mint(user, depositAmount);
            vm.prank(user);
            usdc.approve(PROTECTOR_ADDRESS, depositAmount);
            uint256 lpAmount = depositAmount * DISCOUNT_FACTOR_SCALE / sourceProtector.getDiscountFactor();
            vm.prank(PLATFORM);
            sourceProtector.increaseUserLiquidity(lpAmount, user, "");
        }
        candidates[userCount] = PILOT;
        candidates[userCount + 1] = PLATFORM;

        usdc.mint(PROTECTOR_ADDRESS, bound(seed, 0, usdc.balanceOf(PROTECTOR_ADDRESS) / 5));
        vm.warp(block.timestamp + 2 days);
        address[] memory chargedUsers = new address[](1);
        chargedUsers[0] = candidates[0];
        vm.prank(PILOT);
        sourceProtector.chargeRegularHWMFees(chargedUsers);
        uint256 exitPoints = bound(seed >> 8, 1, 0.9e18);
        vm.prank(PILOT);
        sourceProtector.decreaseUserLiquidity(exitPoints, candidates[userCount - 1]);

        uint256 holderCount;
        for (uint256 i = 0; i < candidates.length; i++) {
            if (sourceProtector.LP_TOKEN().balanceOf(candidates[i]) > 0) candidates[holderCount++] = candidates[i];
        }
        for (uint256 i = 1; i < holderCount; i++) {
            for (uint256 j = i; j > 0 && candidates[j] < candidates[j - 1]; j--) {
                (candidates[j], candidates[j - 1]) = (candidates[j - 1], candidates[j]);
            }
        }
        holdings.users = new address[](holderCount);
        holdings.lpBalances = new uint256[](holderCount);
        holdings.highWaterMarks = new UserHighWaterMark[](holderCount);
        for (uint256 i = 0; i < holderCount; i++) {
            holdings.users[i] = candidates[i];
            holdings.lpBalances[i] = sourceProtector.LP_TOKEN().balanceOf(candidates[i]);
            (uint256 highWaterMark, uint40 lastRegularUpdate) = sourceProtector.hwm_registry(candidates[i]);
            holdings.highWaterMarks[i] = UserHighWaterMark(highWaterMark, lastRegularUpdate);
        }
        holdings.usdcBalance = usdc.balanceOf(PROTECTOR_ADDRESS);
        holdings.lpSupply = sourceProtector.LP_TOKEN().totalSupply();
    }
}
