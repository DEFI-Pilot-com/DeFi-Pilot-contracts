// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, ProtectorExtension, Config, AddressChanged, StateChanged} from "../../../src/ProtectorV2.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {MockContractWallet} from "../../invariant/utils/MockContractWallet.sol";
import {ProtectorRolesTestBase} from "./ProtectorRolesTestBase.sol";
import {MockMultiOwnerWallet, RequireHarness} from "./RolesMocks.sol";

contract ProtectorRolesTest is ProtectorRolesTestBase {
    uint256 internal constant OWNER_1_PRIVATE_KEY = uint256(keccak256("wallet owner 1"));
    uint256 internal constant OWNER_2_PRIVATE_KEY = uint256(keccak256("wallet owner 2"));
    uint256 internal constant OWNER_3_PRIVATE_KEY = uint256(keccak256("wallet owner 3"));

    address internal RESERVE = makeAddr("reserve");
    address internal SECOND_RESERVE = makeAddr("second reserve");
    bytes32 internal constant SALT = keccak256("replacement salt");
    bytes32 internal constant SECOND_SALT = keccak256("second replacement salt");

    function test_ToggleActiveState_PilotPausesWithoutASignature() public {
        uint256 nonceBefore = _getNonce();
        vm.warp(block.timestamp + 7 days);

        vm.expectEmit(address(protector));
        emit StateChanged(false);
        vm.prank(PILOT);
        extension.toggleActiveState("");

        assertLt(protector.state(), ACTIVE_FLAG, "still active");
        assertEq((protector.state() >> 208) & type(uint40).max, block.timestamp, "state change timestamp");
        assertEq(_getNonce(), nonceBefore, "pausing consumed a nonce");
    }

    function test_ToggleActiveState_PlatformPausesWithoutASignature() public {
        vm.prank(PLATFORM);
        extension.toggleActiveState("");

        assertLt(protector.state(), ACTIVE_FLAG, "still active");
    }

    function test_ToggleActiveState_ActivatesWithoutASignatureWhileThereIsNoLp() public {
        ProtectorV2 plainProtector = _deployPlainProtector(PILOT, PLATFORM, false);
        vm.prank(PLATFORM);
        ProtectorExtension(payable(address(plainProtector))).toggleActiveState("");

        vm.prank(PLATFORM);
        ProtectorExtension(payable(address(plainProtector))).toggleActiveState("");

        assertGe(plainProtector.state(), ACTIVE_FLAG, "not active");
        assertEq(plainProtector.state() & type(uint208).max, 0, "activation without LP consumed a nonce");
    }

    function test_ToggleActiveState_ActivationWithLpTakesTheCounterpartSignatureAndOneNonce() public {
        vm.prank(PILOT);
        extension.toggleActiveState("");
        uint256 nonceBefore = _getNonce();
        vm.warp(block.timestamp + 1 hours);
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY, protector, keccak256(abi.encode(ProtectorExtension.toggleActiveState.selector))
        );

        vm.expectEmit(address(protector));
        emit StateChanged(true);
        vm.prank(PILOT);
        extension.toggleActiveState(signature);

        assertGe(protector.state(), ACTIVE_FLAG, "not active");
        assertEq((protector.state() >> 208) & type(uint40).max, block.timestamp, "state change timestamp");
        assertEq(_getNonce(), nonceBefore + 1, "nonce");
    }

    function test_ToggleActiveState_PlatformActivatesWithThePilotSignature() public {
        vm.prank(PLATFORM);
        extension.toggleActiveState("");
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PILOT_PRIVATE_KEY, protector, keccak256(abi.encode(ProtectorExtension.toggleActiveState.selector))
        );

        vm.prank(PLATFORM);
        extension.toggleActiveState(signature);

        assertGe(protector.state(), ACTIVE_FLAG, "not active");
    }

    function test_ToggleActiveState_RevertsWithTheCallerOwnSignature() public {
        vm.prank(PILOT);
        extension.toggleActiveState("");
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PILOT_PRIVATE_KEY, protector, keccak256(abi.encode(ProtectorExtension.toggleActiveState.selector))
        );

        vm.expectRevert(bytes("E_05"));
        vm.prank(PILOT);
        extension.toggleActiveState(signature);
    }

    function test_ToggleActiveState_RevertsWhenAUsedSignatureIsReplayed() public {
        vm.prank(PILOT);
        extension.toggleActiveState("");
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY, protector, keccak256(abi.encode(ProtectorExtension.toggleActiveState.selector))
        );
        vm.prank(PILOT);
        extension.toggleActiveState(signature);
        vm.prank(PILOT);
        extension.toggleActiveState("");

        vm.expectRevert(bytes("E_05"));
        vm.prank(PILOT);
        extension.toggleActiveState(signature);
    }

    function test_ToggleActiveState_RevertsWithASignatureMadeForAnotherChain() public {
        vm.prank(PILOT);
        extension.toggleActiveState("");
        bytes32 callHash = keccak256(abi.encode(ProtectorExtension.toggleActiveState.selector));
        bytes32 digest = keccak256(abi.encode(block.chainid + 1, address(protector), protector.state(), callHash));
        bytes memory signature = ConfirmationSignatures.signConfirmation(PLATFORM_PRIVATE_KEY, digest);

        vm.expectRevert(bytes("E_05"));
        vm.prank(PILOT);
        extension.toggleActiveState(signature);
    }

    function test_ToggleActiveState_RevertsWithASignatureMadeForAnotherProtector() public {
        ProtectorV2 otherProtector = _deployPlainProtector(PILOT, PLATFORM, false);
        vm.prank(PILOT);
        extension.toggleActiveState("");
        bytes32 callHash = keccak256(abi.encode(ProtectorExtension.toggleActiveState.selector));
        // same chain, state and call as the valid signature below; only the Protector address differs
        bytes memory otherSignature = ConfirmationSignatures.signConfirmation(
            PLATFORM_PRIVATE_KEY,
            keccak256(abi.encode(block.chainid, address(otherProtector), protector.state(), callHash))
        );
        bytes memory ownSignature = ConfirmationSignatures.signConfirmation(
            PLATFORM_PRIVATE_KEY, keccak256(abi.encode(block.chainid, address(protector), protector.state(), callHash))
        );

        vm.expectRevert(bytes("E_05"));
        vm.prank(PILOT);
        extension.toggleActiveState(otherSignature);

        vm.prank(PILOT);
        extension.toggleActiveState(ownSignature);
        assertGe(protector.state(), ACTIVE_FLAG, "not active");
    }

    function test_ToggleActiveState_RevertsWithAMalformedSignature() public {
        vm.prank(PILOT);
        extension.toggleActiveState("");

        vm.expectRevert(bytes("E_05"));
        vm.prank(PILOT);
        extension.toggleActiveState(hex"0102030405");
    }

    function test_ToggleActiveState_RevertsForAStranger() public {
        vm.expectRevert(bytes("E_03"));
        vm.prank(STRANGER);
        extension.toggleActiveState("");
    }

    function test_ToggleActiveState_SafePlatformConfirmsWithTheSignaturesOfAllItsOwners() public {
        address[] memory owners = new address[](2);
        (owners[0], owners[1]) = (vm.addr(OWNER_1_PRIVATE_KEY), vm.addr(OWNER_2_PRIVATE_KEY));
        MockMultiOwnerWallet platformWallet = new MockMultiOwnerWallet(owners);
        ProtectorV2 plainProtector = _deployPlainProtector(PILOT, address(platformWallet), false);
        _enter(plainProtector, HOLDER, 1000e6);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(plainProtector))).toggleActiveState("");
        bytes32 digest = ConfirmationSignatures.getNonceDigest(
            plainProtector, keccak256(abi.encode(ProtectorExtension.toggleActiveState.selector))
        );
        bytes memory signature = bytes.concat(
            ConfirmationSignatures.signConfirmation(OWNER_1_PRIVATE_KEY, digest),
            ConfirmationSignatures.signConfirmation(OWNER_2_PRIVATE_KEY, digest)
        );

        vm.prank(PILOT);
        ProtectorExtension(payable(address(plainProtector))).toggleActiveState(signature);

        assertGe(plainProtector.state(), ACTIVE_FLAG, "not active");
    }

    function test_ToggleActiveState_SafeSignatureOfReplacedOwnersIsRejected() public {
        address[] memory owners = new address[](2);
        (owners[0], owners[1]) = (vm.addr(OWNER_1_PRIVATE_KEY), vm.addr(OWNER_2_PRIVATE_KEY));
        MockMultiOwnerWallet platformWallet = new MockMultiOwnerWallet(owners);
        ProtectorV2 plainProtector = _deployPlainProtector(PILOT, address(platformWallet), false);
        _enter(plainProtector, HOLDER, 1000e6);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(plainProtector))).toggleActiveState("");
        bytes32 digest = ConfirmationSignatures.getNonceDigest(
            plainProtector, keccak256(abi.encode(ProtectorExtension.toggleActiveState.selector))
        );
        bytes memory signature = bytes.concat(
            ConfirmationSignatures.signConfirmation(OWNER_1_PRIVATE_KEY, digest),
            ConfirmationSignatures.signConfirmation(OWNER_2_PRIVATE_KEY, digest)
        );
        owners[1] = vm.addr(OWNER_3_PRIVATE_KEY);
        vm.prank(owners[0]);
        platformWallet.execute(address(platformWallet), abi.encodeCall(MockMultiOwnerWallet.changeOwners, (owners)));

        vm.expectRevert(bytes("E_05"));
        vm.prank(PILOT);
        ProtectorExtension(payable(address(plainProtector))).toggleActiveState(signature);
    }

    function test_ToggleActiveState_KeySignatureCountsForAnAddressWithCode() public {
        // an EIP-7702 delegated wallet has code whose ERC-1271 answer is not its key's
        vm.etch(PLATFORM, address(new MockContractWallet(STRANGER)).code);
        vm.prank(PILOT);
        extension.toggleActiveState("");
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY, protector, keccak256(abi.encode(ProtectorExtension.toggleActiveState.selector))
        );

        vm.prank(PILOT);
        extension.toggleActiveState(signature);

        assertGe(protector.state(), ACTIVE_FLAG, "not active");
    }

    function test_ToggleWhitelisted_AddsAndRemovesAUserWithOneNonceEach() public {
        ProtectorV2 plainProtector = _deployPlainProtector(PILOT, PLATFORM, true);
        ProtectorExtension plainExtension = ProtectorExtension(payable(address(plainProtector)));
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PILOT_PRIVATE_KEY,
            plainProtector,
            keccak256(abi.encode(ProtectorExtension.toggleWhitelisted.selector, HOLDER))
        );
        vm.prank(PLATFORM);
        plainExtension.toggleWhitelisted(HOLDER, signature);
        assertEq(plainProtector.state() & type(uint208).max, 1, "nonce after adding");

        _enter(plainProtector, HOLDER, 1000e6);
        assertEq(plainProtector.LP_TOKEN().balanceOf(HOLDER), 1000e6, "whitelisted user did not enter");

        signature = ConfirmationSignatures.signConfirmationWithNonce(
            PILOT_PRIVATE_KEY,
            plainProtector,
            keccak256(abi.encode(ProtectorExtension.toggleWhitelisted.selector, HOLDER))
        );
        vm.prank(PLATFORM);
        plainExtension.toggleWhitelisted(HOLDER, signature);
        assertEq(plainProtector.state() & type(uint208).max, 2, "nonce after removing");

        usdc.mint(HOLDER, 1000e6);
        vm.prank(HOLDER);
        usdc.approve(address(plainProtector), 1000e6);
        vm.expectRevert(bytes("E_21"));
        vm.prank(PLATFORM);
        plainProtector.increaseUserLiquidity(1000e6, HOLDER, "");
    }

    function test_ToggleWhitelisted_RevertsWithoutTheCounterpartSignature() public {
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY,
            protector,
            keccak256(abi.encode(ProtectorExtension.toggleWhitelisted.selector, HOLDER))
        );

        vm.expectRevert(bytes("E_06"));
        vm.prank(PLATFORM);
        extension.toggleWhitelisted(HOLDER, signature);
    }

    function test_ToggleWhitelisted_RevertsWithASignatureForAnotherUser() public {
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PILOT_PRIVATE_KEY,
            protector,
            keccak256(abi.encode(ProtectorExtension.toggleWhitelisted.selector, STRANGER))
        );

        vm.expectRevert(bytes("E_06"));
        vm.prank(PLATFORM);
        extension.toggleWhitelisted(HOLDER, signature);
    }

    function test_ToggleWhitelisted_RevertsForAStranger() public {
        vm.expectRevert(bytes("E_03"));
        vm.prank(STRANGER);
        extension.toggleWhitelisted(HOLDER, "");
    }

    function test_IncreaseUserLiquidity_RevertsForAUserOutsideAnEnabledWhitelist() public {
        ProtectorV2 plainProtector = _deployPlainProtector(PILOT, PLATFORM, true);
        usdc.mint(HOLDER, 1000e6);
        vm.prank(HOLDER);
        usdc.approve(address(plainProtector), 1000e6);

        vm.expectRevert(bytes("E_21"));
        vm.prank(PLATFORM);
        plainProtector.increaseUserLiquidity(1000e6, HOLDER, "");
    }

    function test_IncreaseUserLiquidity_NeedsTheCounterpartSignatureWhileValueSitsWithoutLp() public {
        ProtectorV2 plainProtector = _deployPlainProtector(PILOT, PLATFORM, false);
        usdc.mint(address(plainProtector), 50e6);
        usdc.mint(HOLDER, 1000e6);
        vm.prank(HOLDER);
        usdc.approve(address(plainProtector), 1000e6);
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PILOT_PRIVATE_KEY,
            plainProtector,
            keccak256(abi.encode(ProtectorV2.increaseUserLiquidity.selector, 1000e6, HOLDER))
        );

        vm.prank(PLATFORM);
        plainProtector.increaseUserLiquidity(1000e6, HOLDER, signature);

        assertEq(plainProtector.LP_TOKEN().balanceOf(HOLDER), 1000e6, "LP of the first holder");
        assertEq(plainProtector.state() & type(uint208).max, 1, "nonce");
    }

    function test_IncreaseUserLiquidity_RevertsWithoutTheCounterpartSignatureWhileValueSitsWithoutLp() public {
        ProtectorV2 plainProtector = _deployPlainProtector(PILOT, PLATFORM, false);
        usdc.mint(address(plainProtector), 50e6);
        usdc.mint(HOLDER, 1000e6);
        vm.prank(HOLDER);
        usdc.approve(address(plainProtector), 1000e6);
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY,
            plainProtector,
            keccak256(abi.encode(ProtectorV2.increaseUserLiquidity.selector, 1000e6, HOLDER))
        );

        vm.expectRevert(bytes("E_23"));
        vm.prank(PLATFORM);
        plainProtector.increaseUserLiquidity(1000e6, HOLDER, signature);
    }

    /// @dev Master eb81ddb8: the confirmation signs keccak256(abi.encode(selector, lp_amount, user)), so it is bound to
    ///      the amount and the user, not to a slice of the calldata.
    function test_IncreaseUserLiquidity_CounterpartSignatureIsBoundToTheAmountAndTheUser() public {
        ProtectorV2 plainProtector = _deployPlainProtector(PILOT, PLATFORM, false);
        usdc.mint(address(plainProtector), 50e6);
        usdc.mint(HOLDER, 2000e6);
        vm.prank(HOLDER);
        usdc.approve(address(plainProtector), 2000e6);
        usdc.mint(STRANGER, 1000e6);
        vm.prank(STRANGER);
        usdc.approve(address(plainProtector), 1000e6);
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PILOT_PRIVATE_KEY,
            plainProtector,
            keccak256(abi.encode(ProtectorV2.increaseUserLiquidity.selector, 1000e6, HOLDER))
        );

        vm.expectRevert(bytes("E_23"));
        vm.prank(PLATFORM);
        plainProtector.increaseUserLiquidity(2000e6, HOLDER, signature);
        vm.expectRevert(bytes("E_23"));
        vm.prank(PLATFORM);
        plainProtector.increaseUserLiquidity(1000e6, STRANGER, signature);

        vm.prank(PLATFORM);
        plainProtector.increaseUserLiquidity(1000e6, HOLDER, signature);
        assertEq(plainProtector.LP_TOKEN().balanceOf(HOLDER), 1000e6, "LP of the confirmed entry");
    }

    function test_IncreaseUserLiquidity_RevertsForTheProtectorAsTheUser() public {
        vm.expectRevert(bytes("E_21"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1000e6, address(protector), "");
    }

    /// P-MONEY-1, decisions 59 and 61: the Protector is refused as the user even when it is whitelisted.
    function test_IncreaseUserLiquidity_RevertsForTheProtectorAsTheUserEvenWhenWhitelisted() public {
        ProtectorV2 plainProtector = _deployPlainProtector(PILOT, PLATFORM, true);
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PILOT_PRIVATE_KEY,
            plainProtector,
            keccak256(abi.encode(ProtectorExtension.toggleWhitelisted.selector, address(plainProtector)))
        );
        vm.prank(PLATFORM);
        ProtectorExtension(payable(address(plainProtector))).toggleWhitelisted(address(plainProtector), signature);
        usdc.mint(address(plainProtector), 1000e6);

        vm.expectRevert(bytes("E_21"));
        vm.prank(PILOT);
        plainProtector.increaseUserLiquidity(500e6, address(plainProtector), "");

        assertEq(plainProtector.LP_TOKEN().totalSupply(), 0, "LP supply");
    }

    function test_ReplaceCounterpart_PlatformReplacesThePilotWithTheCandidateThePilotRegistered() public {
        vm.prank(PILOT);
        extension.setReplacementHash(keccak256(abi.encode(RESERVE, SALT)));

        vm.expectEmit(address(protector));
        emit AddressChanged(true, PILOT, RESERVE);
        vm.prank(PLATFORM);
        extension.replaceCounterpart(RESERVE, SALT);

        assertEq(protector.pilot(), RESERVE, "pilot");
        assertEq(protector.platform(), PLATFORM, "platform");
        vm.expectRevert(bytes("E_03"));
        vm.prank(PILOT);
        extension.toggleActiveState("");
    }

    function test_ReplaceCounterpart_PilotReplacesThePlatformWithTheCandidateThePlatformRegistered() public {
        vm.prank(PLATFORM);
        extension.setReplacementHash(keccak256(abi.encode(RESERVE, SALT)));

        vm.expectEmit(address(protector));
        emit AddressChanged(false, PLATFORM, RESERVE);
        vm.prank(PILOT);
        extension.replaceCounterpart(RESERVE, SALT);

        assertEq(protector.platform(), RESERVE, "platform");
        assertEq(protector.pilot(), PILOT, "pilot");
        vm.expectRevert(bytes("E_03"));
        vm.prank(PLATFORM);
        extension.toggleActiveState("");
    }

    /// Decision 52: the replacement of each role is prepared at deployment.
    function test_ReplaceCounterpart_CandidatesFromTheConfigAreReadyAtDeployment() public {
        Config memory config = _getPlainConfig();
        config.pilot_replacement_hash = keccak256(abi.encode(RESERVE, SALT));
        config.platform_replacement_hash = keccak256(abi.encode(SECOND_RESERVE, SALT));
        ProtectorExtension plainExtension = ProtectorExtension(payable(address(new ProtectorV2(config))));

        vm.prank(PLATFORM);
        plainExtension.replaceCounterpart(RESERVE, SALT);
        vm.prank(RESERVE);
        plainExtension.replaceCounterpart(SECOND_RESERVE, SALT);

        assertEq(ProtectorV2(payable(address(plainExtension))).pilot(), RESERVE, "pilot");
        assertEq(ProtectorV2(payable(address(plainExtension))).platform(), SECOND_RESERVE, "platform");
    }

    function test_Constructor_RevertsForTheSameCandidateOfBothRoles() public {
        Config memory config = _getPlainConfig();
        config.pilot_replacement_hash = keccak256(abi.encode(RESERVE, SALT));
        config.platform_replacement_hash = config.pilot_replacement_hash;

        vm.expectRevert(bytes("E_73"));
        new ProtectorV2(config);
    }

    function test_Constructor_CandidateOfOneRoleIsNotACandidateOfTheOther() public {
        Config memory config = _getPlainConfig();
        config.platform_replacement_hash = keccak256(abi.encode(RESERVE, SALT));
        ProtectorExtension plainExtension = ProtectorExtension(payable(address(new ProtectorV2(config))));

        vm.expectRevert(bytes("E_63"));
        vm.prank(PLATFORM);
        plainExtension.replaceCounterpart(RESERVE, SALT);
    }

    function test_ReplaceCounterpart_RevertsWhileThePilotHasNoCandidate() public {
        vm.expectRevert(bytes("E_63"));
        vm.prank(PLATFORM);
        extension.replaceCounterpart(RESERVE, SALT);
    }

    function test_ReplaceCounterpart_RevertsForTheCallerOwnCandidate() public {
        vm.prank(PLATFORM);
        extension.setReplacementHash(keccak256(abi.encode(RESERVE, SALT)));

        vm.expectRevert(bytes("E_63"));
        vm.prank(PLATFORM);
        extension.replaceCounterpart(RESERVE, SALT);
    }

    function test_ReplaceCounterpart_RevertsForAnotherAddressOrSaltThanTheRegisteredOne() public {
        vm.prank(PILOT);
        extension.setReplacementHash(keccak256(abi.encode(RESERVE, SALT)));

        vm.expectRevert(bytes("E_63"));
        vm.prank(PLATFORM);
        extension.replaceCounterpart(SECOND_RESERVE, SALT);
        vm.expectRevert(bytes("E_63"));
        vm.prank(PLATFORM);
        extension.replaceCounterpart(RESERVE, SECOND_SALT);

        assertEq(protector.pilot(), PILOT, "pilot");
    }

    function test_ReplaceCounterpart_RevertsForTheCurrentPilotAsTheNewAddress() public {
        vm.prank(PILOT);
        extension.setReplacementHash(keccak256(abi.encode(PILOT, SALT)));

        vm.expectRevert(bytes("E_59"));
        vm.prank(PLATFORM);
        extension.replaceCounterpart(PILOT, SALT);
    }

    function test_ReplaceCounterpart_RevertsForTheCurrentPlatformAsTheNewAddress() public {
        vm.prank(PILOT);
        extension.setReplacementHash(keccak256(abi.encode(PLATFORM, SALT)));

        vm.expectRevert(bytes("E_59"));
        vm.prank(PLATFORM);
        extension.replaceCounterpart(PLATFORM, SALT);
        vm.expectRevert(bytes("E_59"));
        vm.prank(PILOT);
        extension.replaceCounterpart(PLATFORM, SALT);
    }

    function test_ReplaceCounterpart_RevertsForTheZeroAddress() public {
        vm.prank(PILOT);
        extension.setReplacementHash(keccak256(abi.encode(address(0), SALT)));

        vm.expectRevert(bytes("E_59"));
        vm.prank(PLATFORM);
        extension.replaceCounterpart(address(0), SALT);
    }

    function test_ReplaceCounterpart_RevertsForAStranger() public {
        vm.prank(PILOT);
        extension.setReplacementHash(keccak256(abi.encode(STRANGER, SALT)));

        vm.expectRevert(bytes("E_03"));
        vm.prank(STRANGER);
        extension.replaceCounterpart(STRANGER, SALT);
    }

    function test_SetReplacementHash_RevertsForAStranger() public {
        vm.expectRevert(bytes("E_03"));
        vm.prank(STRANGER);
        extension.setReplacementHash(keccak256(abi.encode(STRANGER, SALT)));
    }

    function test_SetReplacementHash_ACandidateIsWrittenOnceByEitherRole() public {
        bytes32 candidate = keccak256(abi.encode(RESERVE, SALT));
        vm.prank(PILOT);
        extension.setReplacementHash(candidate);

        vm.expectRevert(bytes("E_73"));
        vm.prank(PILOT);
        extension.setReplacementHash(candidate);
        vm.expectRevert(bytes("E_73"));
        vm.prank(PLATFORM);
        extension.setReplacementHash(candidate);

        vm.prank(PLATFORM);
        extension.replaceCounterpart(RESERVE, SALT);
        assertEq(protector.pilot(), RESERVE, "the first registration stands");
    }

    /// BREAKING_CHANGES 2026-10-27: a hash squatted by the other side only lets the squatter be replaced.
    function test_SetReplacementHash_SquattedCandidateReplacesOnlyTheSquatter() public {
        bytes32 candidate = keccak256(abi.encode(RESERVE, SALT));
        vm.prank(PLATFORM);
        extension.setReplacementHash(candidate);
        vm.expectRevert(bytes("E_73"));
        vm.prank(PILOT);
        extension.setReplacementHash(candidate);

        vm.expectRevert(bytes("E_63"));
        vm.prank(PLATFORM);
        extension.replaceCounterpart(RESERVE, SALT);
        vm.prank(PILOT);
        extension.replaceCounterpart(RESERVE, SALT);

        assertEq(protector.pilot(), PILOT, "pilot");
        assertEq(protector.platform(), RESERVE, "platform");
    }

    function test_SetReplacementHash_UsedCandidateCannotBeRegisteredAgainButANewSaltCan() public {
        vm.prank(PILOT);
        extension.setReplacementHash(keccak256(abi.encode(RESERVE, SALT)));
        vm.prank(PLATFORM);
        extension.replaceCounterpart(RESERVE, SALT);

        vm.expectRevert(bytes("E_73"));
        vm.prank(RESERVE);
        extension.setReplacementHash(keccak256(abi.encode(RESERVE, SALT)));
        vm.prank(RESERVE);
        extension.setReplacementHash(keccak256(abi.encode(SECOND_RESERVE, SECOND_SALT)));
        vm.prank(PLATFORM);
        extension.replaceCounterpart(SECOND_RESERVE, SECOND_SALT);

        assertEq(protector.pilot(), SECOND_RESERVE, "pilot");
    }

    function test_ReplaceCounterpart_CandidatesOfAReplacedPilotDoNotReplaceItsSuccessor() public {
        vm.startPrank(PILOT);
        extension.setReplacementHash(keccak256(abi.encode(RESERVE, SALT)));
        extension.setReplacementHash(keccak256(abi.encode(SECOND_RESERVE, SALT)));
        vm.stopPrank();
        vm.prank(PLATFORM);
        extension.replaceCounterpart(RESERVE, SALT);

        vm.expectRevert(bytes("E_63"));
        vm.prank(PLATFORM);
        extension.replaceCounterpart(SECOND_RESERVE, SALT);

        assertEq(protector.pilot(), RESERVE, "pilot");
    }

    /// BREAKING_CHANGES 2026-10-27: candidates are kept per holder address and work again against it in either role.
    function test_ReplaceCounterpart_CandidatesFollowTheirHolderBackIntoARole() public {
        vm.startPrank(PILOT);
        extension.setReplacementHash(keccak256(abi.encode(RESERVE, SALT)));
        extension.setReplacementHash(keccak256(abi.encode(SECOND_RESERVE, SALT)));
        vm.stopPrank();
        vm.prank(PLATFORM);
        extension.replaceCounterpart(RESERVE, SALT);
        // the old pilot becomes the platform: the platform registers it as its own candidate
        vm.prank(PLATFORM);
        extension.setReplacementHash(keccak256(abi.encode(PILOT, SECOND_SALT)));
        vm.prank(RESERVE);
        extension.replaceCounterpart(PILOT, SECOND_SALT);
        assertEq(protector.platform(), PILOT, "the old pilot holds the platform role");

        vm.prank(RESERVE);
        extension.replaceCounterpart(SECOND_RESERVE, SALT);

        assertEq(protector.platform(), SECOND_RESERVE, "a candidate of the old pilot replaced it as the platform");
        assertEq(protector.pilot(), RESERVE, "pilot");
    }

    function test_ReplaceCounterpart_CandidateOutlivesNoncePauseAndTime() public {
        vm.prank(PILOT);
        extension.setReplacementHash(keccak256(abi.encode(RESERVE, SALT)));
        bytes memory whitelistSignature = ConfirmationSignatures.signConfirmationWithNonce(
            PILOT_PRIVATE_KEY, protector, keccak256(abi.encode(ProtectorExtension.toggleWhitelisted.selector, HOLDER))
        );
        vm.prank(PLATFORM);
        extension.toggleWhitelisted(HOLDER, whitelistSignature);
        vm.prank(PILOT);
        extension.toggleActiveState("");
        vm.warp(block.timestamp + 365 days);

        vm.prank(PLATFORM);
        extension.replaceCounterpart(RESERVE, SALT);

        assertEq(protector.pilot(), RESERVE, "pilot");
    }

    /// BREAKING_CHANGES 2026-10-27: a candidate lives on its own Protector only.
    function test_ReplaceCounterpart_CandidateWorksOnlyOnTheProtectorWhereItWasRegistered() public {
        ProtectorV2 otherProtector = _deployPlainProtector(PILOT, PLATFORM, false);
        vm.prank(PILOT);
        extension.setReplacementHash(keccak256(abi.encode(RESERVE, SALT)));

        vm.expectRevert(bytes("E_63"));
        vm.prank(PLATFORM);
        ProtectorExtension(payable(address(otherProtector))).replaceCounterpart(RESERVE, SALT);
        vm.prank(PLATFORM);
        extension.replaceCounterpart(RESERVE, SALT);

        assertEq(protector.pilot(), RESERVE, "pilot of the first Protector");
        assertEq(otherProtector.pilot(), PILOT, "pilot of the second Protector");
    }

    function test_ReplaceCounterpart_PlatformRecoversAPausedStrategyFromAKeyPilot() public {
        vm.prank(PILOT);
        extension.setReplacementHash(keccak256(abi.encode(RESERVE, SALT)));
        vm.prank(PILOT);
        extension.toggleActiveState("");

        vm.prank(PLATFORM);
        extension.replaceCounterpart(RESERVE, SALT);
        bytes memory activation = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY, protector, keccak256(abi.encode(ProtectorExtension.toggleActiveState.selector))
        );
        vm.prank(RESERVE);
        extension.toggleActiveState(activation);

        assertEq(protector.pilot(), RESERVE, "pilot");
        assertGe(protector.state(), ACTIVE_FLAG, "the reserve pilot did not resume the strategy");
    }

    function test_ReplaceCounterpart_PilotRecoversAPausedStrategyFromAKeyPlatform() public {
        vm.prank(PLATFORM);
        extension.setReplacementHash(keccak256(abi.encode(RESERVE, SALT)));
        vm.prank(PLATFORM);
        extension.toggleActiveState("");

        vm.prank(PILOT);
        extension.replaceCounterpart(RESERVE, SALT);
        bytes memory activation = ConfirmationSignatures.signConfirmationWithNonce(
            PILOT_PRIVATE_KEY, protector, keccak256(abi.encode(ProtectorExtension.toggleActiveState.selector))
        );
        vm.prank(RESERVE);
        extension.toggleActiveState(activation);

        assertEq(protector.platform(), RESERVE, "platform");
        assertGe(protector.state(), ACTIVE_FLAG, "the reserve platform did not resume the strategy");
    }

    /// P-ROLES-1 / CHK-SIG-1, closed by 3752728f: the replacement the pilot prepared must keep working after the
    /// pilot contract changes its owners and pauses the strategy (decisions 51, 52, 62).
    function test_ReplaceCounterpart_CandidateOfAContractPilotSurvivesItsOwnerChange() public {
        address[] memory owners = new address[](1);
        owners[0] = vm.addr(OWNER_1_PRIVATE_KEY);
        MockMultiOwnerWallet pilotWallet = new MockMultiOwnerWallet(owners);
        ProtectorV2 plainProtector = _deployPlainProtector(address(pilotWallet), PLATFORM, false);
        ProtectorExtension plainExtension = ProtectorExtension(payable(address(plainProtector)));
        vm.prank(owners[0]);
        pilotWallet.execute(
            address(plainProtector),
            abi.encodeCall(ProtectorExtension.setReplacementHash, (keccak256(abi.encode(RESERVE, SALT))))
        );
        _enter(plainProtector, HOLDER, 1000e6);

        owners[0] = vm.addr(OWNER_2_PRIVATE_KEY);
        vm.prank(vm.addr(OWNER_1_PRIVATE_KEY));
        pilotWallet.execute(address(pilotWallet), abi.encodeCall(MockMultiOwnerWallet.changeOwners, (owners)));
        vm.prank(owners[0]);
        pilotWallet.execute(address(plainProtector), abi.encodeCall(ProtectorExtension.toggleActiveState, ("")));

        vm.prank(PLATFORM);
        plainExtension.replaceCounterpart(RESERVE, SALT);

        assertEq(plainProtector.pilot(), RESERVE, "the pilot contract retired its prepared replacement");
        bytes memory activation = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY, plainProtector, keccak256(abi.encode(ProtectorExtension.toggleActiveState.selector))
        );
        vm.prank(RESERVE);
        plainExtension.toggleActiveState(activation);
        assertGe(plainProtector.state(), ACTIVE_FLAG, "the strategy stays paused");
    }

    /// bfdcde83: every check reverts with "E_" and the two digits of its code.
    function test_Require_RevertsWithTheTwoDigitsOfEveryCode() public {
        RequireHarness harness = new RequireHarness();
        bytes memory digits = "0123456789";
        for (uint8 code = 0; code < 100; code++) {
            harness.check(true, code);
            bytes memory reason = abi.encodePacked("E_", digits[code / 10], digits[code % 10]);
            vm.expectRevert(reason);
            harness.check(false, code);
        }
    }

    function test_Fallback_RevertsWithoutDataForAnUnknownSelector() public {
        (bool success, bytes memory result) = address(protector).call(abi.encodeWithSignature("unknownFunction()"));

        assertFalse(success, "unknown selector succeeded");
        assertEq(result.length, 0, "revert data");
    }

    function test_Fallback_ExtensionCalledDirectlyHasNoRoles() public {
        address extensionAddress = vm.computeCreateAddress(address(protector), 2);

        vm.expectRevert(bytes("E_03"));
        vm.prank(PILOT);
        ProtectorExtension(extensionAddress).toggleActiveState("");
    }

    function test_Receive_AcceptsNativeToken() public {
        vm.deal(STRANGER, 1 ether);

        vm.prank(STRANGER);
        (bool success,) = address(protector).call{value: 1 ether}("");

        assertTrue(success, "native transfer failed");
        assertEq(address(protector).balance, 1 ether, "native balance");
    }

    function test_OnERC721Received_AcceptsAnyNft() public view {
        assertEq(
            protector.onERC721Received(STRANGER, STRANGER, 1, ""),
            IERC721Receiver.onERC721Received.selector,
            "ERC-721 receiver selector"
        );
    }
}
