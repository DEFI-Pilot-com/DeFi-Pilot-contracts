// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {ProtectorV2, ProtectorExtension, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {LpToken} from "../../../src/LpToken.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {MockToken} from "../../helpers/MockToken.sol";

enum SignedCallKind {
    ACTIVATION,
    WHITELIST,
    EMERGENCY
}

struct UsedSignature {
    SignedCallKind kind;
    bool byPilot;
    address user;
    bytes signature;
}

struct RegisteredReplacement {
    bool replacePilot;
    address newAddress;
    uint256 newPrivateKey;
    bytes32 salt;
}

contract LifecycleHandler is Test {
    uint256 internal constant ACTIVE_FLAG = 1 << 255;
    uint256 internal constant POINTS_SCALE = 1e18;
    uint256 internal constant ENTRY_LP_AMOUNT = 1000e6;

    ProtectorV2 public immutable protector;
    ProtectorExtension public immutable protectorExtension;
    LpToken public immutable lpToken;
    address[] public holders;
    address[] public whitelistCandidates;
    bool public immutable isWhitelistEnabled;
    mapping(address => bool) public expectedWhitelisted;

    address public pilot;
    uint256 public pilotPrivateKey;
    address public platform;
    uint256 public platformSignerPrivateKey;

    UsedSignature[] internal usedSignatures;
    RegisteredReplacement[] internal registeredReplacements;
    mapping(bytes32 => address) internal expectedReplacementHolder;

    uint256 public lastNonce;
    uint256 public violations;
    string public firstViolation;

    constructor(
        ProtectorV2 protectorUnderTest,
        address[] memory holderAddresses,
        address[] memory candidateAddresses,
        bool whitelistEnabled,
        address pilotAddress,
        uint256 pilotKey,
        address platformAddress,
        uint256 platformSignerKey
    ) {
        protector = protectorUnderTest;
        protectorExtension = ProtectorExtension(payable(address(protectorUnderTest)));
        lpToken = protectorUnderTest.LP_TOKEN();
        holders = holderAddresses;
        whitelistCandidates = candidateAddresses;
        isWhitelistEnabled = whitelistEnabled;
        for (uint256 i = 0; i < holderAddresses.length; i++) {
            expectedWhitelisted[holderAddresses[i]] = whitelistEnabled;
        }
        pilot = pilotAddress;
        pilotPrivateKey = pilotKey;
        platform = platformAddress;
        platformSignerPrivateKey = platformSignerKey;
        lastNonce = _getNonce();
    }

    function getHolderCount() external view returns (uint256) {
        return holders.length;
    }

    function toggleActiveState(bool byPilot, bool hasValidSignature) external {
        address caller = byPilot ? pilot : platform;
        bool wasActive = protector.state() >= ACTIVE_FLAG;
        bool needsSignature = !wasActive && lpToken.totalSupply() > 0;
        bytes memory signature = "";
        if (needsSignature) {
            signature = hasValidSignature
                ? _signWithNonceByCounterpart(
                    byPilot, keccak256(abi.encode(ProtectorExtension.toggleActiveState.selector))
                )
                : _getGarbageSignature(uint256(uint160(caller)));
        }
        uint256 nonceBefore = _getNonce();

        if (needsSignature && !hasValidSignature) {
            vm.expectRevert(bytes("E_05"));
            vm.prank(caller);
            protectorExtension.toggleActiveState(signature);
            _checkNonceNeverDecreases();
            return;
        }

        vm.prank(caller);
        protectorExtension.toggleActiveState(signature);

        bool isActive = protector.state() >= ACTIVE_FLAG;
        _check(isActive != wasActive, "toggle did not flip the active state");
        if (needsSignature) {
            _check(_getNonce() == nonceBefore + 1, "activation did not consume exactly one nonce");
            usedSignatures.push(UsedSignature(SignedCallKind.ACTIVATION, byPilot, address(0), signature));
        }
        _checkNonceNeverDecreases();
    }

    function toggleWhitelist(uint256 holderSeed, bool byPilot, bool hasValidSignature) external {
        address user = whitelistCandidates[holderSeed % whitelistCandidates.length];
        address caller = byPilot ? pilot : platform;
        bytes memory signature = hasValidSignature
            ? _signWithNonceByCounterpart(
                byPilot, keccak256(abi.encode(ProtectorExtension.toggleWhitelisted.selector, user))
            )
            : _getGarbageSignature(holderSeed);
        uint256 nonceBefore = _getNonce();

        if (!hasValidSignature) {
            vm.expectRevert(bytes("E_06"));
            vm.prank(caller);
            protectorExtension.toggleWhitelisted(user, signature);
            _checkNonceNeverDecreases();
            return;
        }

        vm.prank(caller);
        protectorExtension.toggleWhitelisted(user, signature);

        _check(_getNonce() == nonceBefore + 1, "whitelist change did not consume exactly one nonce");
        expectedWhitelisted[user] = !expectedWhitelisted[user];
        usedSignatures.push(UsedSignature(SignedCallKind.WHITELIST, byPilot, user, signature));
        _checkNonceNeverDecreases();
    }

    function rotateRole(bool replacePilot, uint256 newAddressSeed) external {
        uint256 newPrivateKey = uint256(keccak256(abi.encode("role", newAddressSeed))) % (type(uint128).max) + 1;
        address newAddress = vm.addr(newPrivateKey);
        if (newAddress == pilot || newAddress == platform) return;
        address caller = replacePilot ? platform : pilot;
        address replacedAddress = replacePilot ? pilot : platform;
        bytes32 salt = keccak256(abi.encode("salt", newAddressSeed));
        bytes32 replacementHash = keccak256(abi.encode(newAddress, salt));

        if (expectedReplacementHolder[replacementHash] != address(0)) {
            vm.expectRevert(bytes("E_73"));
            vm.prank(replacedAddress);
            protectorExtension.setReplacementHash(replacementHash);
            return;
        }

        uint256 nonceBefore = _getNonce();
        vm.prank(replacedAddress);
        protectorExtension.setReplacementHash(replacementHash);
        _check(_getNonce() == nonceBefore, "replacement hash registration changed the nonce");
        expectedReplacementHolder[replacementHash] = replacedAddress;

        uint256 lpSupplyBefore = lpToken.totalSupply();
        vm.prank(caller);
        protectorExtension.replaceCounterpart(newAddress, salt);

        address currentRoleHolder = replacePilot ? protector.pilot() : protector.platform();
        _check(currentRoleHolder == newAddress, "a registered replacement did not move the role");
        if (currentRoleHolder != newAddress) return;
        if (replacePilot) {
            pilot = newAddress;
            pilotPrivateKey = newPrivateKey;
        } else {
            platform = newAddress;
            platformSignerPrivateKey = newPrivateKey;
        }

        vm.expectRevert(bytes("E_03"));
        vm.prank(replacedAddress);
        protectorExtension.toggleWhitelisted(replacedAddress, "");
        _check(lpToken.totalSupply() == lpSupplyBefore, "rotation changed the LP supply");
        _checkNonceNeverDecreases();
    }

    function runEmergencyBatch(bool byPilot, bool hasValidSignature) external {
        if (protector.state() < ACTIVE_FLAG) return;
        vm.warp(block.timestamp + 1);
        address caller = byPilot ? pilot : platform;
        ProtocolAction[] memory actions = new ProtocolAction[](0);
        bytes memory signature = hasValidSignature
            ? _signWithNonceByCounterpart(
                byPilot, keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions))
            )
            : _getGarbageSignature(block.timestamp);
        (, uint40 lastDecreasedBefore) = protector.accumulated_total_decrease();
        uint256 nonceBefore = _getNonce();

        vm.prank(caller);
        protector.performMultipleActions(actions, signature);

        (, uint40 lastDecreasedAfter) = protector.accumulated_total_decrease();
        _check(_getNonce() == nonceBefore + 1, "a signed batch did not consume exactly one nonce");
        if (hasValidSignature) {
            _check(lastDecreasedAfter == lastDecreasedBefore, "a valid emergency batch ran as a regular one");
            usedSignatures.push(UsedSignature(SignedCallKind.EMERGENCY, byPilot, address(0), signature));
            vm.warp(block.timestamp + 1);
            vm.prank(caller);
            protector.performMultipleActions(actions, signature);
            (, uint40 lastDecreasedAfterReplay) = protector.accumulated_total_decrease();
            _check(lastDecreasedAfterReplay == uint40(block.timestamp), "a replayed emergency signature worked twice");
        } else {
            _check(lastDecreasedAfter == uint40(block.timestamp), "a forged signature made the batch an emergency one");
        }
        _checkNonceNeverDecreases();
    }

    function callMoneyFunctionsWhileFrozen(uint256 holderSeed) external {
        if (protector.state() >= ACTIVE_FLAG || lpToken.totalSupply() == 0) return;
        address user = holders[holderSeed % holders.length];
        address[] memory users = new address[](1);
        users[0] = user;
        ProtocolAction[] memory actions = new ProtocolAction[](0);
        bytes memory signature = _signWithNonceByCounterpart(
            true, keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions))
        );

        vm.expectRevert(bytes("E_01"));
        vm.prank(platform);
        protector.increaseUserLiquidity(1, user, "");

        vm.expectRevert(bytes("E_01"));
        vm.prank(pilot);
        protector.decreaseUserLiquidity(POINTS_SCALE, user);

        vm.expectRevert(bytes("E_01"));
        vm.prank(user);
        protector.requestUserLiquidityDecrease(POINTS_SCALE);

        vm.expectRevert(bytes("E_01"));
        vm.prank(pilot);
        protector.chargeRegularHWMFees(users);

        vm.expectRevert(bytes("E_50"));
        vm.prank(pilot);
        protector.performMultipleActions(actions, signature);
    }

    function callRoleFunctionAsOutsider(uint256 outsiderSeed, uint8 functionKind) external {
        address outsider = vm.addr(uint256(keccak256(abi.encode("outsider", outsiderSeed))) % type(uint128).max + 1);
        if (outsider == pilot || outsider == platform) return;
        bool isActive = protector.state() >= ACTIVE_FLAG;
        bytes memory garbageSignature = _getGarbageSignature(outsiderSeed);
        ProtocolAction[] memory actions = new ProtocolAction[](0);
        uint256 functionCase = functionKind % 6;

        if (functionCase == 0) {
            vm.expectRevert(bytes("E_03"));
            vm.prank(outsider);
            protectorExtension.toggleActiveState("");
        } else if (functionCase == 1) {
            vm.expectRevert(bytes("E_03"));
            vm.prank(outsider);
            protectorExtension.toggleWhitelisted(outsider, garbageSignature);
        } else if (functionCase == 2) {
            vm.expectRevert(bytes("E_03"));
            vm.prank(outsider);
            protectorExtension.replaceCounterpart(outsider, bytes32(0));
        } else if (functionCase == 3) {
            vm.expectRevert(bytes("E_03"));
            vm.prank(outsider);
            protectorExtension.setReplacementHash(bytes32(0));
        } else if (functionCase == 4) {
            vm.expectRevert(bytes("E_03"));
            vm.prank(outsider);
            protector.performMultipleActions(actions, "");
        } else {
            vm.expectRevert(bytes(isActive ? "E_03" : "E_01"));
            vm.prank(outsider);
            protector.increaseUserLiquidity(1, outsider, "");
        }
    }

    function registerReplacement(bool replacePilot, uint256 newAddressSeed) external {
        uint256 newPrivateKey = uint256(keccak256(abi.encode("registered", newAddressSeed))) % type(uint128).max + 1;
        address newAddress = vm.addr(newPrivateKey);
        address registrant = replacePilot ? pilot : platform;
        bytes32 salt = keccak256(abi.encode("registered salt", newAddressSeed));
        bytes32 replacementHash = keccak256(abi.encode(newAddress, salt));
        if (expectedReplacementHolder[replacementHash] != address(0)) {
            vm.expectRevert(bytes("E_73"));
            vm.prank(registrant);
            protectorExtension.setReplacementHash(replacementHash);
            return;
        }

        uint256 nonceBefore = _getNonce();
        vm.prank(registrant);
        protectorExtension.setReplacementHash(replacementHash);
        _check(_getNonce() == nonceBefore, "replacement hash registration changed the nonce");
        expectedReplacementHolder[replacementHash] = registrant;
        registeredReplacements.push(RegisteredReplacement(replacePilot, newAddress, newPrivateKey, salt));
        _checkNonceNeverDecreases();
    }

    function useRegisteredReplacement(uint256 indexSeed) external {
        if (registeredReplacements.length == 0) return;
        RegisteredReplacement memory replacement = registeredReplacements[indexSeed % registeredReplacements.length];
        address caller = replacement.replacePilot ? platform : pilot;
        address roleHolderBefore = replacement.replacePilot ? pilot : platform;

        if (replacement.newAddress == pilot || replacement.newAddress == platform) {
            vm.expectRevert(bytes("E_59"));
            vm.prank(caller);
            protectorExtension.replaceCounterpart(replacement.newAddress, replacement.salt);
            return;
        }

        if (expectedReplacementHolder[keccak256(abi.encode(replacement.newAddress, replacement.salt))] != roleHolderBefore) {
            vm.expectRevert(bytes("E_63"));
            vm.prank(caller);
            protectorExtension.replaceCounterpart(replacement.newAddress, replacement.salt);
            return;
        }

        uint256 lpSupplyBefore = lpToken.totalSupply();
        vm.prank(caller);
        protectorExtension.replaceCounterpart(replacement.newAddress, replacement.salt);

        address roleHolderAfter = replacement.replacePilot ? protector.pilot() : protector.platform();
        _check(roleHolderAfter == replacement.newAddress, "a registered replacement of the current role holder did not work");
        _check(lpToken.totalSupply() == lpSupplyBefore, "rotation changed the LP supply");
        if (roleHolderAfter != replacement.newAddress) return;
        if (replacement.replacePilot) {
            pilot = replacement.newAddress;
            pilotPrivateKey = replacement.newPrivateKey;
        } else {
            platform = replacement.newAddress;
            platformSignerPrivateKey = replacement.newPrivateKey;
        }
    }

    function replayUsedSignature(uint256 indexSeed) external {
        if (usedSignatures.length == 0) return;
        UsedSignature memory used = usedSignatures[indexSeed % usedSignatures.length];
        address caller = used.byPilot ? pilot : platform;
        bool isActive = protector.state() >= ACTIVE_FLAG;

        if (used.kind == SignedCallKind.WHITELIST) {
            vm.expectRevert(bytes("E_06"));
            vm.prank(caller);
            protectorExtension.toggleWhitelisted(used.user, used.signature);
        } else if (used.kind == SignedCallKind.ACTIVATION) {
            if (isActive || lpToken.totalSupply() == 0) return;
            vm.expectRevert(bytes("E_05"));
            vm.prank(caller);
            protectorExtension.toggleActiveState(used.signature);
        } else {
            if (!isActive) return;
            vm.warp(block.timestamp + 1);
            uint256 nonceBefore = _getNonce();
            vm.prank(caller);
            protector.performMultipleActions(new ProtocolAction[](0), used.signature);
            (, uint40 lastDecreased) = protector.accumulated_total_decrease();
            _check(_getNonce() == nonceBefore + 1, "a replayed emergency signature did not consume exactly one nonce");
            _check(lastDecreased == uint40(block.timestamp), "a replayed emergency signature worked again");
        }
        _checkNonceNeverDecreases();
    }

    function enterAsCandidate(uint256 candidateSeed, bool byPilot) external {
        if (protector.state() < ACTIVE_FLAG) return;
        vm.warp(block.timestamp + 1); // action lock of the previous batch
        address user = whitelistCandidates[candidateSeed % whitelistCandidates.length];
        address caller = byPilot ? pilot : platform;
        MockToken mainToken = MockToken(address(protector.MAIN_TOKEN()));
        mainToken.mint(user, ENTRY_LP_AMOUNT * 2);
        if (mainToken.allowance(user, address(protector)) == 0) {
            vm.prank(user);
            mainToken.approve(address(protector), type(uint256).max);
        }

        if (isWhitelistEnabled && !expectedWhitelisted[user]) {
            vm.expectRevert(bytes("E_21"));
            vm.prank(caller);
            protector.increaseUserLiquidity(ENTRY_LP_AMOUNT, user, "");
            return;
        }

        uint256 snapshotId = vm.snapshotState();
        uint256 lpBalanceBefore = lpToken.balanceOf(user);
        vm.prank(caller);
        protector.increaseUserLiquidity(ENTRY_LP_AMOUNT, user, "");
        bool hasEntered = lpToken.balanceOf(user) > lpBalanceBefore;
        vm.revertToStateAndDelete(snapshotId);
        _check(hasEntered, "an allowed user could not enter");
    }

    function warpTime(uint256 secondsSeed) external {
        vm.warp(block.timestamp + bound(secondsSeed, 1, 3 days));
    }

    function _getNonce() internal view returns (uint256) {
        return protector.state() & type(uint208).max;
    }

    function _checkNonceNeverDecreases() internal {
        uint256 nonce = _getNonce();
        _check(nonce >= lastNonce, "nonce went down");
        lastNonce = nonce;
    }

    function _signWithNonceByCounterpart(bool callerIsPilot, bytes32 callHash)
        internal
        view
        returns (bytes memory)
    {
        return ConfirmationSignatures.signConfirmationWithNonce(
            callerIsPilot ? platformSignerPrivateKey : pilotPrivateKey, protector, callHash
        );
    }

    function _getGarbageSignature(uint256 seed) internal pure returns (bytes memory) {
        return abi.encodePacked(keccak256(abi.encode(seed, 1)), keccak256(abi.encode(seed, 2)), uint8(28));
    }

    function _check(bool isFollowed, string memory rule) internal {
        if (isFollowed) return;
        if (violations == 0) firstViolation = rule;
        violations++;
    }
}
