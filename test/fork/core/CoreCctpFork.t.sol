// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Vm} from "forge-std/Vm.sol";
import {Config, ProtectorV2, ProtectorExtension, UserHighWaterMark} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {CoreForkBase, ICircleMessageTransmitterV2} from "./CoreForkBase.sol";

/// @notice CCTP V2 transfers between Protectors at one address on Arbitrum, Base and OP, through Circle's live
///         TokenMessengerV2 and MessageTransmitterV2. Circle's attestation service is replaced by two test attesters
///         that each chain's attester manager enables; they fill the nonce and the executed finality as Iris does.
contract CoreCctpForkTest is CoreForkBase {
    // blocks pinned by the brief of 27.10.2026 (Alchemy RPC from .env)
    uint256 internal constant ARB_BLOCK = 518850000;
    uint256 internal constant BASE_BLOCK = 53173000;
    uint256 internal constant OP_BLOCK = 158768000;
    // developers.circle.com/cctp/concepts/supported-chains-and-domains (= the DeploymentConfigV2 templates)
    uint32 internal constant ARB_DOMAIN = 3;
    uint32 internal constant BASE_DOMAIN = 6;
    uint32 internal constant OP_DOMAIN = 2;
    // github.com/circlefin/evm-cctp-contracts src/v2/FinalityThresholds.sol
    uint32 internal constant FINALIZED = 2000;
    uint32 internal constant CONFIRMED = 1000;
    // the Protector's deployer belongs to the platform (owner answer 26.10 No. 16): one address on every chain
    address internal constant PROTECTOR_ADDRESS = address(uint160(uint256(keccak256("CORE CCTP Protector"))));

    uint256 internal arbFork;
    uint256 internal baseFork;
    uint256 internal opFork;
    mapping(uint256 fork => bool) internal attestersEnabled;
    uint256 internal messageNonce;
    address internal attesterA;
    uint256 internal attesterAKey;
    address internal attesterB;
    uint256 internal attesterBKey;
    address internal relayer = makeAddr("relayer");
    address internal outsider = makeAddr("outsider");

    function setUp() external {
        (attesterA, attesterAKey) = makeAddrAndKey("cctp attester a");
        (attesterB, attesterBKey) = makeAddrAndKey("cctp attester b");
    }

    /// @dev Forks are created per test: with several forks open, Foundry replaces the revert reason of a call that
    ///      probed an EOA for ERC-1271 (every refused signature does) by a cross-fork diagnostic, so the tests that
    ///      check refused signatures open one chain only.
    function _openForks(bool arb, bool base, bool op) internal {
        if (arb) arbFork = vm.createFork(vm.envString("ALCHEMY_ARBITRUM_URL"), ARB_BLOCK);
        if (base) baseFork = vm.createFork(vm.envString("ALCHEMY_BASE_URL"), BASE_BLOCK);
        if (op) opFork = vm.createFork(vm.envString("ALCHEMY_OP_URL"), OP_BLOCK);
    }

    /// @dev Confirmation hash of a migration as BREAKING_CHANGES 2026-07-31 documents it: keccak256(destination
    ///      domain, Protector, transfer selector), then every holder folded in ascending order with LP and HWM.
    function _confirmationHash(
        uint32 destination,
        address[] memory users,
        uint256[] memory lps,
        UserHighWaterMark[] memory hwms
    ) internal pure returns (bytes32 hash) {
        hash = keccak256(
            abi.encode(destination, PROTECTOR_ADDRESS, ProtectorExtension.transferTVLViaCCTPv2AndClearData.selector)
        );
        for (uint256 i; i < users.length; i++) {
            hash = keccak256(abi.encode(hash, users[i], lps[i], hwms[i]));
        }
    }

    /// @dev The message the destination Protector sends to the source (sender and recipient are the Protector).
    function _hashMessage(address[] memory users, uint256[] memory lps, UserHighWaterMark[] memory hwms)
        internal
        pure
        returns (bytes memory)
    {
        return _message(
            BASE_DOMAIN,
            ARB_DOMAIN,
            PROTECTOR_ADDRESS,
            PROTECTOR_ADDRESS,
            abi.encodePacked(_confirmationHash(BASE_DOMAIN, users, lps, hwms))
        );
    }

    // --- stand ---

    /// @dev Selects the fork and points the valuation at the template tokens of its chain.
    function _useFork(uint256 fork) internal returns (Config memory config) {
        vm.selectFork(fork);
        config = DeploymentConfigV2.getConfigByChainId(block.chainid);
        delete coins;
        for (uint256 i; i < config.tokens.length; i++) {
            coins.push(
                Coin(
                    address(config.tokens[i].token),
                    address(config.tokens[i].price_feed),
                    config.tokens[i].is_usd_denominated
                )
            );
            if (config.tokens[i].token == config.usdc) mainFeed = address(config.tokens[i].price_feed);
        }
        mainToken = address(config.usdc);
        wrappedNative = address(config.native_wrapper);
        protector = ProtectorV2(payable(PROTECTOR_ADDRESS));
    }

    /// @dev The chain's DeploymentConfigV2 template (CCTP contracts, domain, tokens, feeds) with USDC as main token,
    ///         the test roles and, because the source warps past the HWM cooldown, 40-day heartbeats.
    function _deployAt(uint256 fork) internal {
        Config memory config = _useFork(fork);
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = config.usdc;
        // the template leaves the lock at zero, which master 705b0111 refuses (see Create2DeployTest)
        config.action_lock_seconds = 1;
        for (uint256 i; i < config.tokens.length; i++) {
            config.tokens[i].heartbeat_minutes = HEARTBEAT_MINUTES;
        }
        deployCodeTo("ProtectorV2.sol:ProtectorV2", abi.encode(config), PROTECTOR_ADDRESS);
        assertEq(protector.getMainTokenTotalBalance(), 0, "fresh Protector holds nothing");
    }

    function _extension() internal pure returns (ProtectorExtension) {
        return ProtectorExtension(payable(PROTECTOR_ADDRESS));
    }

    function _usdc() internal view returns (IERC20Extended) {
        return IERC20Extended(mainToken);
    }

    /// @dev Source on Arbitrum: two holders, a donation, a regular HWM charge and a partial exit, so LP and HWM
    ///      differ per holder; pilot and platform hold fee LP. Returns every LP holder in ascending order.
    function _sourceWithHolders()
        internal
        returns (address[] memory users, uint256[] memory lps, UserHighWaterMark[] memory hwms)
    {
        _deployAt(arbFork);
        vm.prank(PILOT);
        _extension().toggleActiveState(new bytes(0));
        _enterExact(holder, 1_000_000e6);
        _enterExact(second, 500_000e6);
        deal(address(_usdc()), outsider, 30_000e6);
        vm.prank(outsider);
        _usdc().transfer(PROTECTOR_ADDRESS, 30_000e6);
        vm.warp(vm.getBlockTimestamp() + HWM_COOLDOWN + 1);
        address[] memory charged = new address[](1);
        charged[0] = holder;
        vm.prank(PILOT);
        protector.chargeRegularHWMFees(charged);
        _exitExact(second, 0.3e18);

        address[4] memory candidates = [holder, second, PILOT, PLATFORM];
        uint256 count;
        for (uint256 i; i < candidates.length; i++) {
            if (_lp().balanceOf(candidates[i]) > 0) count++;
        }
        users = new address[](count);
        count = 0;
        for (uint256 i; i < candidates.length; i++) {
            if (_lp().balanceOf(candidates[i]) > 0) users[count++] = candidates[i];
        }
        for (uint256 i = 1; i < users.length; i++) {
            for (uint256 j = i; j > 0 && users[j] < users[j - 1]; j--) {
                (users[j], users[j - 1]) = (users[j - 1], users[j]);
            }
        }
        lps = new uint256[](users.length);
        hwms = new UserHighWaterMark[](users.length);
        for (uint256 i; i < users.length; i++) {
            lps[i] = _lp().balanceOf(users[i]);
            (uint256 hwm, uint40 lastCharge) = protector.hwm_registry(users[i]);
            hwms[i] = UserHighWaterMark(hwm, lastCharge);
        }
    }

    /// @dev Destination on Base: the prepared LP and HWM records, confirmed by the platform, and the confirmation hash
    ///      that the Protector sends back to the source through Circle.
    function _initOnBase(address[] memory users, uint256[] memory lps, UserHighWaterMark[] memory hwms)
        internal
        returns (bytes memory hashMessage)
    {
        _deployAt(baseFork);
        bytes32 digest =
            keccak256(abi.encode(block.chainid, PROTECTOR_ADDRESS, protector.state(), ARB_DOMAIN, users, lps, hwms));
        bytes memory signature = ConfirmationSignatures.signConfirmation(platformKey, digest);
        vm.recordLogs();
        vm.prank(PILOT);
        _extension().initForCCTPTransfer(ARB_DOMAIN, users, lps, hwms, signature);
        hashMessage = _sentMessage();
    }

    function _transferSignature(uint32 destination, uint256 maxFee, uint256 deadline)
        internal
        view
        returns (bytes memory)
    {
        bytes32 digest = keccak256(
            abi.encode(
                destination,
                PROTECTOR_ADDRESS,
                ProtectorExtension.transferTVLViaCCTPv2AndClearData.selector,
                maxFee,
                deadline
            )
        );
        return ConfirmationSignatures.signConfirmation(platformKey, digest);
    }

    function _sentMessage() internal view returns (bytes memory message) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter == CCTP_MESSAGE_TRANSMITTER_V2 && logs[i].topics[0] == keccak256("MessageSent(bytes)"))
            {
                message = abi.decode(logs[i].data, (bytes));
            }
        }
        assertGt(message.length, 148, "Circle emitted the message");
    }

    /// @dev MessageV2 layout (circlefin evm-cctp-contracts src/messages/v2/MessageV2.sol), nonce and executed
    ///      finality left empty as the transmitter emits them.
    function _message(uint32 source, uint32 destination, address sender, address recipient, bytes memory body)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encodePacked(
            uint32(1),
            source,
            destination,
            bytes32(0),
            bytes32(uint256(uint160(sender))),
            bytes32(uint256(uint160(recipient))),
            bytes32(0),
            FINALIZED,
            uint32(0),
            body
        );
    }

    /// @dev Does what Circle's attestation service does: fills the nonce (bytes 12..44) and the executed finality
    ///      (bytes 144..148), then signs keccak256(message) by the attesters in ascending address order.
    function _attest(uint256 fork, bytes memory message, uint32 finality)
        internal
        returns (bytes memory attested, bytes memory attestation)
    {
        vm.selectFork(fork);
        ICircleMessageTransmitterV2 transmitter = ICircleMessageTransmitterV2(CCTP_MESSAGE_TRANSMITTER_V2);
        assertEq(transmitter.signatureThreshold(), 2, "two attestations on the pinned blocks");
        if (!attestersEnabled[fork]) {
            vm.startPrank(transmitter.attesterManager());
            transmitter.enableAttester(attesterA);
            transmitter.enableAttester(attesterB);
            vm.stopPrank();
            attestersEnabled[fork] = true;
        }
        attested = bytes.concat(message);
        bytes32 nonce = keccak256(abi.encode("CORE CCTP nonce", ++messageNonce));
        for (uint256 i; i < 32; i++) {
            attested[12 + i] = nonce[i];
        }
        for (uint256 i; i < 4; i++) {
            attested[144 + i] = bytes1(uint8(finality >> (8 * (3 - i))));
        }
        (uint8 va, bytes32 ra, bytes32 sa) = vm.sign(attesterAKey, keccak256(attested));
        (uint8 vb, bytes32 rb, bytes32 sb) = vm.sign(attesterBKey, keccak256(attested));
        attestation =
            attesterA < attesterB ? abi.encodePacked(ra, sa, va, rb, sb, vb) : abi.encodePacked(rb, sb, vb, ra, sa, va);
    }

    function _relay(uint256 fork, bytes memory message) internal {
        (bytes memory attested, bytes memory attestation) = _attest(fork, message, FINALIZED);
        vm.prank(relayer);
        assertTrue(
            ICircleMessageTransmitterV2(CCTP_MESSAGE_TRANSMITTER_V2).receiveMessage(attested, attestation), "received"
        );
    }

    /// @dev Source frozen first, then the hash delivered (the stored hash is keyed by the frozen state).
    function _freezeAndReceiveHash(bytes memory hashMessage) internal {
        _useFork(arbFork);
        _pause();
        _relay(arbFork, hashMessage);
    }

    function _transfer(uint32 destination, address[] memory users, uint256 deadline, bytes memory signature) internal {
        vm.prank(PILOT);
        _extension().transferTVLViaCCTPv2AndClearData(destination, users, 0, deadline, signature);
    }

    // --- tests ---

    function test_Cctp_MigrationArbitrumToBaseKeepsSharesAndHwm() external {
        _openForks(true, true, false);
        (address[] memory users, uint256[] memory lps, UserHighWaterMark[] memory hwms) = _sourceWithHolders();
        uint256 amount = _usdc().balanceOf(PROTECTOR_ADDRESS);
        uint256 supply = _lp().totalSupply();
        uint256 sourcePrice = protector.getDiscountFactor();
        assertGt(sourcePrice, DISCOUNT_FACTOR_SCALE, "the donation raised the share price");
        vm.deal(PROTECTOR_ADDRESS, 0.1 ether);
        int256 residualValue = protector.getMainTokenTotalBalance() - int256(amount);
        assertGt(residualValue, 0, "source NAV includes the native ETH");

        bytes memory hashMessage = _initOnBase(users, lps, hwms);
        assertEq(
            keccak256(hashMessage), keccak256(_hashMessage(users, lps, hwms)), "the documented hash, to the source"
        );
        for (uint256 i; i < users.length; i++) {
            assertEq(_lp().balanceOf(users[i]), lps[i], "LP prepared on the destination");
            (uint256 hwm, uint40 lastCharge) = protector.hwm_registry(users[i]);
            assertEq(hwm, hwms[i].high_water_mark, "HWM prepared on the destination");
            assertEq(lastCharge, hwms[i].last_regular_update, "cooldown prepared on the destination");
        }
        assertEq(_lp().totalSupply(), supply, "destination supply = source supply");
        assertLt(protector.state(), 1 << 255, "destination stays inactive until the funds arrive");

        _freezeAndReceiveHash(hashMessage);
        uint256 deadline = vm.getBlockTimestamp() + 1 hours;
        uint256 usdcSupply = _usdc().totalSupply();
        vm.recordLogs();
        _transfer(BASE_DOMAIN, users, deadline, _transferSignature(BASE_DOMAIN, 0, deadline));
        bytes memory burnMessage = _sentMessage();
        assertEq(_usdc().balanceOf(PROTECTOR_ADDRESS), 0, "the whole USDC balance left the source");
        assertEq(_usdc().totalSupply(), usdcSupply - amount, "Circle burned the USDC");
        assertEq(_lp().totalSupply(), 0, "every holder's LP burned on the source");
        assertEq(protector.getMainTokenTotalBalance(), residualValue, "the native ETH stays on the source");

        _useFork(baseFork);
        uint256 baseUsdcSupply = _usdc().totalSupply();
        _relay(baseFork, burnMessage);
        assertEq(_usdc().balanceOf(PROTECTOR_ADDRESS), amount, "a Standard Transfer is free: everything arrives");
        assertEq(_usdc().totalSupply(), baseUsdcSupply + amount, "Circle minted the USDC");
        _reactivate();
        assertEq(
            protector.getDiscountFactor(), amount * DISCOUNT_FACTOR_SCALE / supply, "share price from transferred USDC"
        );

        for (uint256 i; i < users.length; i++) {
            if (users[i] != PLATFORM) _exitExact(users[i], POINTS_SCALE);
        }
        _exitExact(PLATFORM, POINTS_SCALE);
        assertEq(_lp().totalSupply(), 0, "every holder exited on the destination");
    }

    /// @notice Owner answers J-3 and J-4: a satellite without LP sends its rewards, already in USDC, to the main
    ///         Protector, and the CCTP fee (zero for a Standard Transfer) is shared by all holders through the price.
    function test_Cctp_RewardPullWithoutLpFromOptimism() external {
        _openForks(true, false, true);
        _deployAt(arbFork);
        vm.prank(PILOT);
        _extension().toggleActiveState(new bytes(0));
        _enterExact(holder, 100_000e6);
        uint256 priceBefore = protector.getDiscountFactor();

        _deployAt(opFork);
        deal(address(_usdc()), PROTECTOR_ADDRESS, 5_000e6);
        uint256 deadline = vm.getBlockTimestamp() + 1 hours;
        vm.recordLogs();
        _transfer(ARB_DOMAIN, new address[](0), deadline, _transferSignature(ARB_DOMAIN, 0, deadline));
        bytes memory burnMessage = _sentMessage();
        assertEq(_usdc().balanceOf(PROTECTOR_ADDRESS), 0, "the satellite sent everything");

        _useFork(arbFork);
        _relay(arbFork, burnMessage);
        assertEq(protector.getMainTokenTotalBalance(), 105_000e6, "rewards arrived in the main Protector");
        assertEq(
            protector.getDiscountFactor(), 105_000e6 * DISCOUNT_FACTOR_SCALE / _lp().totalSupply(), "price of a share"
        );
        assertGt(protector.getDiscountFactor(), priceBefore, "the rewards go to every holder");
    }

    function test_Cctp_TransferRefusedWithoutRelayedHash() external {
        _openForks(true, false, false);
        (address[] memory users,,) = _sourceWithHolders();
        _pause();
        uint256 deadline = vm.getBlockTimestamp() + 1 hours;
        bytes memory signature = _transferSignature(BASE_DOMAIN, 0, deadline);
        vm.expectRevert(bytes("E_93"));
        _transfer(BASE_DOMAIN, users, deadline, signature);
    }

    /// @notice accepted-findings "CCTP confirmation data is bound to current state": a hash delivered before the
    ///         source is frozen is stored under the active state and is lost once the freeze changes the state.
    function test_Cctp_HashRelayedBeforePauseIsLost() external {
        _openForks(true, false, false);
        (address[] memory users, uint256[] memory lps, UserHighWaterMark[] memory hwms) = _sourceWithHolders();
        _relay(arbFork, _hashMessage(users, lps, hwms));
        _pause();
        uint256 deadline = vm.getBlockTimestamp() + 1 hours;
        bytes memory signature = _transferSignature(BASE_DOMAIN, 0, deadline);
        vm.expectRevert(bytes("E_93"));
        _transfer(BASE_DOMAIN, users, deadline, signature);
    }

    function test_Cctp_TransferRefusals() external {
        _openForks(true, false, false);
        (address[] memory users, uint256[] memory lps, UserHighWaterMark[] memory hwms) = _sourceWithHolders();
        bytes memory hashMessage = _hashMessage(users, lps, hwms);
        uint256 deadline = vm.getBlockTimestamp() + 1 hours;
        bytes memory signature = _transferSignature(BASE_DOMAIN, 0, deadline);
        vm.expectRevert(bytes("E_02"));
        _transfer(BASE_DOMAIN, users, deadline, signature);

        _freezeAndReceiveHash(hashMessage);
        address[] memory unsorted = new address[](users.length);
        for (uint256 i; i < users.length; i++) {
            unsorted[i] = users[users.length - 1 - i];
        }
        vm.expectRevert(bytes("E_90"));
        _transfer(BASE_DOMAIN, unsorted, deadline, signature);

        address[] memory missing = new address[](users.length - 1);
        for (uint256 i; i < missing.length; i++) {
            missing[i] = users[i];
        }
        vm.expectRevert(bytes("E_92"));
        _transfer(BASE_DOMAIN, missing, deadline, signature);

        deal(address(coins[0].token == mainToken ? coins[1].token : coins[0].token), PROTECTOR_ADDRESS, 1 ether);
        vm.expectRevert(bytes("E_91"));
        _transfer(BASE_DOMAIN, users, deadline, signature);
        deal(address(coins[0].token == mainToken ? coins[1].token : coins[0].token), PROTECTOR_ADDRESS, 0);

        uint256 pastDeadline = vm.getBlockTimestamp() - 1;
        bytes memory pastSignature = _transferSignature(BASE_DOMAIN, 0, pastDeadline);
        vm.expectRevert(bytes("E_95"));
        _transfer(BASE_DOMAIN, users, pastDeadline, pastSignature);

        bytes memory pilotSigned = ConfirmationSignatures.signConfirmation(
            pilotKey,
            keccak256(
                abi.encode(
                    BASE_DOMAIN,
                    PROTECTOR_ADDRESS,
                    ProtectorExtension.transferTVLViaCCTPv2AndClearData.selector,
                    uint256(0),
                    deadline
                )
            )
        );
        vm.expectRevert(bytes("E_94"));
        _transfer(BASE_DOMAIN, users, deadline, pilotSigned);

        _transfer(BASE_DOMAIN, users, deadline, signature);
        assertEq(_lp().totalSupply(), 0, "the valid transfer still goes through");
    }

    function test_Cctp_ReceiveAcceptsOnlyFinalizedMessageFromItsOwnAddress() external {
        _openForks(true, false, false);
        _deployAt(arbFork);
        bytes memory body = abi.encode(keccak256("confirmation hash"));
        assertFalse(
            _extension()
                .handleReceiveFinalizedMessage(BASE_DOMAIN, bytes32(uint256(uint160(PROTECTOR_ADDRESS))), 2000, body),
            "a direct call is ignored"
        );

        ICircleMessageTransmitterV2 transmitter = ICircleMessageTransmitterV2(CCTP_MESSAGE_TRANSMITTER_V2);
        (bytes memory foreign, bytes memory foreignAttestation) =
            _attest(arbFork, _message(BASE_DOMAIN, ARB_DOMAIN, outsider, PROTECTOR_ADDRESS, body), FINALIZED);
        vm.expectRevert(bytes("handleReceiveFinalizedMessage() failed"));
        transmitter.receiveMessage(foreign, foreignAttestation);

        bytes memory own = _message(BASE_DOMAIN, ARB_DOMAIN, PROTECTOR_ADDRESS, PROTECTOR_ADDRESS, body);
        (bytes memory fast, bytes memory fastAttestation) = _attest(arbFork, own, CONFIRMED);
        // below finality 2000 the transmitter calls handleReceiveUnfinalizedMessage, which the Protector does not
        // have: the call reverts without data (a refused attestation would revert with Circle's reason instead)
        vm.expectRevert(bytes(""));
        transmitter.receiveMessage(fast, fastAttestation);

        (bytes memory finalized, bytes memory finalizedAttestation) = _attest(arbFork, own, FINALIZED);
        assertTrue(transmitter.receiveMessage(finalized, finalizedAttestation), "own finalized message accepted");
    }

    function test_Cctp_InitRefusals() external {
        _openForks(false, true, false);
        _deployAt(baseFork);
        address[] memory users = new address[](2);
        users[0] = holder < second ? holder : second;
        users[1] = holder < second ? second : holder;
        uint256[] memory lps = new uint256[](2);
        lps[0] = 1_000e6;
        lps[1] = 2_000e6;
        UserHighWaterMark[] memory hwms = new UserHighWaterMark[](2);
        hwms[0] = UserHighWaterMark(1_000e6, uint40(vm.getBlockTimestamp()));
        hwms[1] = UserHighWaterMark(2_000e6, uint40(vm.getBlockTimestamp()));
        bytes32 digest =
            keccak256(abi.encode(block.chainid, PROTECTOR_ADDRESS, protector.state(), ARB_DOMAIN, users, lps, hwms));

        bytes memory pilotSigned = ConfirmationSignatures.signConfirmation(pilotKey, digest);
        vm.expectRevert(bytes("E_82"));
        vm.prank(PILOT);
        _extension().initForCCTPTransfer(ARB_DOMAIN, users, lps, hwms, pilotSigned);

        (users[0], users[1]) = (users[1], users[0]);
        bytes32 unsortedDigest =
            keccak256(abi.encode(block.chainid, PROTECTOR_ADDRESS, protector.state(), ARB_DOMAIN, users, lps, hwms));
        bytes memory unsortedSigned = ConfirmationSignatures.signConfirmation(platformKey, unsortedDigest);
        vm.expectRevert(bytes("E_81"));
        vm.prank(PILOT);
        _extension().initForCCTPTransfer(ARB_DOMAIN, users, lps, hwms, unsortedSigned);

        vm.prank(PILOT);
        _extension().toggleActiveState(new bytes(0));
        vm.expectRevert(bytes("E_02"));
        vm.prank(PILOT);
        _extension().initForCCTPTransfer(ARB_DOMAIN, users, lps, hwms, unsortedSigned);
    }
}
