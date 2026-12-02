// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, ProtectorExtension, Config} from "../../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {MockProtectorTestBase, MainTokenKind, ProtectorParams} from "../../helpers/MockProtectorTestBase.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {MockContractWallet} from "../utils/MockContractWallet.sol";
import {LifecycleHandler} from "./LifecycleHandler.sol";

abstract contract LifecycleInvariantsBase is MockProtectorTestBase {
    LifecycleHandler internal handler;
    address[] internal holders;
    uint256 internal totalBalanceAtStart;
    uint256 internal lpSupplyAtStart;
    mapping(address => uint256) internal lpBalanceAtStart;
    mapping(address => uint256) internal highWaterMarkAtStart;

    function _isPlatformContract() internal pure virtual returns (bool);

    function _isWhitelistEnabled() internal pure virtual returns (bool);

    function setUp() public {
        if (_isPlatformContract()) PLATFORM = address(new MockContractWallet(vm.addr(PLATFORM_PRIVATE_KEY)));
        ProtectorParams memory params =
            ProtectorParams(MainTokenKind.USDC, 10, 10, 2000, 5000, 30 days, type(uint128).max);
        _deployTokens(params);
        Config memory config = _buildConfig(params, new IProtocolReaderV2[](0), new bytes32[](0));
        config.whitelist_enabled = _isWhitelistEnabled();
        protector = new ProtectorV2(config);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");

        for (uint256 i = 0; i < 3; i++) {
            address holder = makeAddr(string.concat("holder", vm.toString(i)));
            holders.push(holder);
            if (_isWhitelistEnabled()) {
                bytes memory whitelistSignature = ConfirmationSignatures.signConfirmationWithNonce(
                    PILOT_PRIVATE_KEY,
                    protector,
                    keccak256(abi.encode(ProtectorExtension.toggleWhitelisted.selector, holder))
                );
                vm.prank(PLATFORM);
                ProtectorExtension(payable(address(protector))).toggleWhitelisted(holder, whitelistSignature);
            }
            uint256 depositAmount = (i + 1) * 1000e6;
            mainToken.mint(holder, depositAmount);
            vm.prank(holder);
            mainToken.approve(address(protector), depositAmount);
            vm.prank(PLATFORM);
            protector.increaseUserLiquidity(depositAmount, holder, "");
        }
        totalBalanceAtStart = uint256(protector.getMainTokenTotalBalance());
        lpSupplyAtStart = protector.LP_TOKEN().totalSupply();
        for (uint256 i = 0; i < holders.length; i++) {
            lpBalanceAtStart[holders[i]] = protector.LP_TOKEN().balanceOf(holders[i]);
            (highWaterMarkAtStart[holders[i]],) = protector.hwm_registry(holders[i]);
        }

        address[] memory whitelistCandidates = new address[](holders.length + 2);
        for (uint256 i = 0; i < holders.length; i++) {
            whitelistCandidates[i] = holders[i];
        }
        whitelistCandidates[holders.length] = makeAddr("newcomer0");
        whitelistCandidates[holders.length + 1] = makeAddr("newcomer1");

        handler = new LifecycleHandler(
            protector,
            holders,
            whitelistCandidates,
            _isWhitelistEnabled(),
            PILOT,
            PILOT_PRIVATE_KEY,
            PLATFORM,
            PLATFORM_PRIVATE_KEY
        );
        targetContract(address(handler));
        bytes4[] memory selectors = new bytes4[](11);
        selectors[0] = LifecycleHandler.toggleActiveState.selector;
        selectors[1] = LifecycleHandler.toggleWhitelist.selector;
        selectors[2] = LifecycleHandler.rotateRole.selector;
        selectors[3] = LifecycleHandler.runEmergencyBatch.selector;
        selectors[4] = LifecycleHandler.callMoneyFunctionsWhileFrozen.selector;
        selectors[5] = LifecycleHandler.callRoleFunctionAsOutsider.selector;
        selectors[6] = LifecycleHandler.warpTime.selector;
        selectors[7] = LifecycleHandler.registerReplacement.selector;
        selectors[8] = LifecycleHandler.useRegisteredReplacement.selector;
        selectors[9] = LifecycleHandler.replayUsedSignature.selector;
        selectors[10] = LifecycleHandler.enterAsCandidate.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    function test_Lifecycle_ValidTransitionsHappen() public {
        address pilotBefore = protector.pilot();
        address platformBefore = protector.platform();
        handler.rotateRole(true, 1);
        handler.rotateRole(false, 2);
        assertTrue(protector.pilot() != pilotBefore, "pilot did not rotate");
        assertTrue(protector.platform() != platformBefore, "platform did not rotate");
        handler.runEmergencyBatch(true, true);
        handler.toggleActiveState(true, false);
        assertLt(protector.state(), 1 << 255, "not frozen");
        handler.callMoneyFunctionsWhileFrozen(0);
        handler.toggleActiveState(false, true);
        assertGe(protector.state(), 1 << 255, "not active again");

        address pilotBeforeRegisteredReplacement = protector.pilot();
        handler.registerReplacement(true, 3);
        handler.useRegisteredReplacement(0);
        assertTrue(protector.pilot() != pilotBeforeRegisteredReplacement, "registered replacement did not move the pilot");
        handler.enterAsCandidate(0, true);
        handler.toggleWhitelist(0, true, true);
        handler.replayUsedSignature(2);
        assertEq(handler.violations(), 0, handler.firstViolation());
    }

    function invariant_EveryLifecycleStepFollowsTheRules() public view {
        assertEq(handler.violations(), 0, handler.firstViolation());
    }

    function invariant_LifecycleDoesNotMoveMoney() public view {
        assertEq(uint256(protector.getMainTokenTotalBalance()), totalBalanceAtStart, "total balance changed");
        assertEq(protector.LP_TOKEN().totalSupply(), lpSupplyAtStart, "LP supply changed");
        for (uint256 i = 0; i < holders.length; i++) {
            assertEq(protector.LP_TOKEN().balanceOf(holders[i]), lpBalanceAtStart[holders[i]], "holder LP changed");
            (uint256 highWaterMark,) = protector.hwm_registry(holders[i]);
            assertEq(highWaterMark, highWaterMarkAtStart[holders[i]], "holder high water mark changed");
        }
    }

    function invariant_RolesStayDistinctAndMoveOnlyWithValidSignature() public view {
        assertTrue(protector.pilot() != protector.platform(), "pilot == platform");
        assertTrue(protector.pilot() != address(0) && protector.platform() != address(0), "zero role address");
        assertEq(protector.pilot(), handler.pilot(), "pilot moved without a valid signature");
        assertEq(protector.platform(), handler.platform(), "platform moved without a valid signature");
    }
}

/// forge-config: default.invariant.runs = 64
/// forge-config: default.invariant.depth = 100
contract LifecycleEoaPlatform is LifecycleInvariantsBase {
    function _isPlatformContract() internal pure override returns (bool) {
        return false;
    }

    function _isWhitelistEnabled() internal pure override returns (bool) {
        return false;
    }
}

/// forge-config: default.invariant.runs = 64
/// forge-config: default.invariant.depth = 100
contract LifecycleContractPlatform is LifecycleInvariantsBase {
    function _isPlatformContract() internal pure override returns (bool) {
        return true;
    }

    function _isWhitelistEnabled() internal pure override returns (bool) {
        return false;
    }
}

/// forge-config: default.invariant.runs = 64
/// forge-config: default.invariant.depth = 100
contract LifecycleWhitelist is LifecycleInvariantsBase {
    function _isPlatformContract() internal pure override returns (bool) {
        return false;
    }

    function _isWhitelistEnabled() internal pure override returns (bool) {
        return true;
    }
}
