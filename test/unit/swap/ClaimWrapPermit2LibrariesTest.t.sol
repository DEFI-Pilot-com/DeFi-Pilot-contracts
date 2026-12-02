// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {ActionType, ProtectorExtension, ProtectorV2, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {ICometRewards} from "../../../src/interfaces/compound/ICometRewards.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {MockWrappedNative} from "./SwapReaderMocks.sol";
import {SwapReadersTestBase} from "./SwapReadersTestBase.sol";

contract ClaimWrapPermit2LibrariesTest is SwapReadersTestBase {
    bytes4 internal constant MERKL_CLAIM = bytes4(keccak256("claim(address[],address[],uint256[],bytes32[][])"));
    address internal COMET = makeAddr("comet");

    function test_Permit2_ApproveIsAllowedWithoutBalanceDecreaseOnEveryRouterSlot() external view {
        uint8[3] memory slots = [PERMIT2_INDEX, PANCAKE_PERMIT_INDEX, AERODROME_PERMIT_INDEX];
        address[3] memory instances = [address(permit2), PANCAKE_PERMIT2, AERODROME_PERMIT2];
        for (uint256 i; i < slots.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeBySelector(protector, slots[i], PERMIT2_APPROVE);
            assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE));
            assertEq(callee, instances[i]);
            assertEq(receiver, instances[i]);
        }
    }

    function test_Permit2_OtherPermit2FunctionsAreNotAllowed() external view {
        bytes4[4] memory selectors = [
            bytes4(keccak256("transferFrom(address,address,uint160,address)")),
            bytes4(keccak256("permit(address,((address,uint160,uint48,uint48),address,uint256),bytes)")),
            bytes4(keccak256("lockdown((address,address)[])")),
            bytes4(keccak256("invalidateNonces(address,address,uint48)"))
        ];
        uint8[3] memory slots = [PERMIT2_INDEX, PANCAKE_PERMIT_INDEX, AERODROME_PERMIT_INDEX];
        for (uint256 i; i < selectors.length; i++) {
            for (uint256 j; j < slots.length; j++) {
                (ActionType actionType, address callee,) =
                    reader.getActionTypeBySelector(protector, slots[j], selectors[i]);
                assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
                assertEq(callee, address(0));
            }
        }
    }

    function test_Permit2_ApproveAndRevokeChangeNoBalanceAndLeaveNoErc20Allowance() external {
        _perform(_action(PERMIT2_INDEX, _permit2Approve(usdc, address(router), USDC_BALANCE, 0), usdc, USDC_BALANCE));
        (uint160 approvedAmount, uint48 expiration) =
            permit2.allowance(address(protector), address(usdc), address(router));
        int256 navAfterApprove = protector.getMainTokenTotalBalance();

        _perform(_action(PERMIT2_INDEX, _permit2Approve(usdc, address(router), 0, 0), usdc, 0));
        (uint160 revokedAmount,) = permit2.allowance(address(protector), address(usdc), address(router));

        assertEq(approvedAmount, USDC_BALANCE);
        assertEq(expiration, block.timestamp, "expiration 0 lasts only the current block");
        assertEq(usdc.allowance(address(protector), address(permit2)), 0, "ERC20 allowance left to Permit2");
        assertEq(navAfterApprove, protector.getMainTokenTotalBalance());
        assertEq(revokedAmount, 0);
    }

    function test_Permit2_AllowanceOfAnOutsiderIsUselessOutsideActions() external {
        _perform(_action(PERMIT2_INDEX, _permit2Approve(usdc, OUTSIDER, type(uint160).max, type(uint48).max), usdc, 0));
        (uint160 outsiderAllowance, uint48 expiration) = permit2.allowance(address(protector), address(usdc), OUTSIDER);

        vm.prank(OUTSIDER);
        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, address(permit2), 0, 1_000e6)
        );
        permit2.transferFrom(address(protector), OUTSIDER, 1_000e6, address(usdc));

        assertEq(outsiderAllowance, type(uint160).max, "the Permit2 allowance itself persists by design");
        assertEq(expiration, type(uint48).max);
        assertEq(usdc.allowance(address(protector), address(permit2)), 0, "ERC20 allowance left to Permit2");
        assertEq(usdc.balanceOf(address(protector)), USDC_BALANCE);
    }

    function test_Permit2_AllowanceSurvivesPilotRotationAndStaysUnspendable() external {
        _perform(_action(PERMIT2_INDEX, _permit2Approve(usdc, OUTSIDER, type(uint160).max, type(uint48).max), usdc, 0));

        address newPilot = makeAddr("newPilot");
        bytes32 salt = keccak256("newPilot salt");
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).setReplacementHash(keccak256(abi.encode(newPilot, salt)));
        vm.prank(PLATFORM);
        ProtectorExtension(payable(address(protector))).replaceCounterpart(newPilot, salt);
        (uint160 outsiderAllowance,) = permit2.allowance(address(protector), address(usdc), OUTSIDER);

        vm.prank(OUTSIDER);
        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, address(permit2), 0, 1_000e6)
        );
        permit2.transferFrom(address(protector), OUTSIDER, 1_000e6, address(usdc));

        assertEq(protector.pilot(), newPilot);
        assertEq(outsiderAllowance, type(uint160).max, "rotation does not revoke Permit2 allowances by design");
        assertEq(usdc.balanceOf(address(protector)), USDC_BALANCE);
    }

    function test_Permit2_SlotOfRouterMissingOnTheChainChangesNothing() external {
        ProdReader1 noPancake =
            _newReader(address(router), address(permit2), address(weth), address(merkl), address(0), address(0));
        ProtectorV2 noPancakeProtector = _newProtector(_params(), _readers(noPancake), 0);
        usdc.mint(address(noPancakeProtector), USDC_BALANCE);
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(PANCAKE_PERMIT_INDEX, hex"00");
        actions[1] = _action(PANCAKE_PERMIT_INDEX, _permit2Approve(usdc, PANCAKE_ROUTER, USDC_BALANCE, 0), usdc, 0);
        int256 navBefore = noPancakeProtector.getMainTokenTotalBalance();

        vm.prank(PILOT);
        noPancakeProtector.performMultipleActions(actions, new bytes(0));

        assertEq(noPancakeProtector.getMainTokenTotalBalance(), navBefore);
    }

    function test_NativeUnwrap_DepositAndWithdrawAreAllowedWithoutBalanceChange() external view {
        (ActionType deposit, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, NATIVE_UNWRAP_INDEX, bytes4(keccak256("deposit()")));
        (ActionType withdraw,,) =
            reader.getActionTypeBySelector(protector, NATIVE_UNWRAP_INDEX, bytes4(keccak256("withdraw(uint256)")));

        assertEq(uint8(deposit), uint8(ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE));
        assertEq(uint8(withdraw), uint8(ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE));
        assertEq(callee, address(weth));
        assertEq(receiver, address(weth));
    }

    function test_NativeUnwrap_TransfersAndApprovalsOfTheWrapperAreNotAllowed() external view {
        bytes4[3] memory selectors = [
            bytes4(keccak256("transfer(address,uint256)")),
            bytes4(keccak256("transferFrom(address,address,uint256)")),
            bytes4(keccak256("approve(address,uint256)"))
        ];
        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee,) =
                reader.getActionTypeBySelector(protector, NATIVE_UNWRAP_INDEX, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
            assertEq(callee, address(0));
        }
    }

    function test_NativeUnwrap_WrapAndUnwrapKeepNav() external {
        vm.deal(address(protector), 1 ether);
        int256 navBefore = protector.getMainTokenTotalBalance();

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _action(NATIVE_UNWRAP_INDEX, abi.encodeWithSignature("deposit()"), usdc, 0);
        actions[0].native_value = 1 ether;
        actions[1] = _action(NATIVE_UNWRAP_INDEX, abi.encodeWithSignature("withdraw(uint256)", 3 ether), usdc, 0);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(protector.getMainTokenTotalBalance(), navBefore);
        assertEq(address(protector).balance, 3 ether);
        assertEq(weth.balanceOf(address(protector)), WETH_BALANCE + 1 ether - 3 ether);
    }

    function test_NativeUnwrap_WrapperOtherThanProtectorWethIsRefused() external {
        MockWrappedNative otherWrapper = new MockWrappedNative();
        ProdReader1 otherReader = _newReader(
            address(router), address(permit2), address(otherWrapper), address(merkl), PANCAKE_ROUTER, PANCAKE_PERMIT2
        );
        ProtectorV2 otherProtector = _newProtector(_params(), _readers(otherReader), 0);
        usdc.mint(address(otherProtector), USDC_BALANCE);
        vm.deal(address(otherProtector), 1 ether);

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(NATIVE_UNWRAP_INDEX, hex"00");
        actions[1] = _action(NATIVE_UNWRAP_INDEX, abi.encodeWithSignature("deposit()"), usdc, 0);
        actions[1].native_value = 1 ether;
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_52"));
        otherProtector.performMultipleActions(actions, new bytes(0));
    }

    function test_CompoundRewards_ClaimIsAllowedWithoutBalanceDecrease() external view {
        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, COMPOUND_REWARDS_INDEX, ICometRewards.claim.selector);

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE));
        assertEq(callee, address(cometRewards));
        assertEq(receiver, address(cometRewards));
    }

    function test_CompoundRewards_ClaimToOtherAddressIsNotAllowed() external view {
        (ActionType claimTo, address callee,) = reader.getActionTypeBySelector(
            protector, COMPOUND_REWARDS_INDEX, bytes4(keccak256("claimTo(address,address,address,bool)"))
        );
        (ActionType other,,) = reader.getActionTypeBySelector(protector, COMPOUND_REWARDS_INDEX, MERKL_CLAIM);

        assertEq(uint8(claimTo), uint8(ActionType.NOT_ALLOWED), "claimTo sends the rewards wherever the caller says");
        assertEq(callee, address(0));
        assertEq(uint8(other), uint8(ActionType.NOT_ALLOWED));
    }

    function test_CompoundRewards_ClaimAddsTheRewardToNav() external {
        uint256 reward = 0.5 ether;
        cometRewards.setReward(weth, reward);
        int256 navBefore = protector.getMainTokenTotalBalance();

        _perform(_action(COMPOUND_REWARDS_INDEX, _cometClaim(), usdc, 0));

        assertEq(weth.balanceOf(address(protector)), WETH_BALANCE + reward);
        assertEq(protector.getMainTokenTotalBalance(), navBefore + 1_500e6);
    }

    /// M7 (REENT-1, claim branch) accepted as Low, DECISIONS 95 (30.10): a claim is checked by the sign of the total
    ///      change, so a reward in one token covers a loss in another.
    function test_CompoundRewards_ClaimLossInOneTokenCoveredByRewardInAnotherPasses() external {
        uint256 skim = 500e6;
        cometRewards.setReward(weth, 1 ether);
        cometRewards.setSkim(usdc, skim, OUTSIDER);
        int256 navBefore = protector.getMainTokenTotalBalance();

        _perform(_action(COMPOUND_REWARDS_INDEX, _cometClaim(), usdc, skim));

        assertEq(usdc.balanceOf(OUTSIDER), skim);
        assertEq(protector.getMainTokenTotalBalance(), navBefore + 3_000e6 - int256(skim));
    }

    function test_CompoundRewards_ClaimWithNetDecreaseRefused() external {
        uint256 skim = 500e6;
        cometRewards.setReward(weth, 0.1 ether);
        cometRewards.setSkim(usdc, skim, OUTSIDER);

        vm.expectRevert(bytes("E_54"));
        _perform(_action(COMPOUND_REWARDS_INDEX, _cometClaim(), usdc, skim));
    }

    function test_Merkl_ClaimIsAllowedWithoutBalanceDecrease() external view {
        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, MERKL_DISTRIBUTOR_INDEX, MERKL_CLAIM);

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE));
        assertEq(callee, address(merkl));
        assertEq(receiver, address(merkl));
    }

    function test_Merkl_RecipientAndOperatorChangesAreNotAllowed() external view {
        bytes4[4] memory selectors = [
            bytes4(keccak256("claimWithRecipient(address[],address[],uint256[],bytes32[][],address[],bytes[])")),
            bytes4(keccak256("setClaimRecipient(address,address)")),
            bytes4(keccak256("toggleOperator(address,address)")),
            ICometRewards.claim.selector
        ];
        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee,) =
                reader.getActionTypeBySelector(protector, MERKL_DISTRIBUTOR_INDEX, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), vm.toString(i));
            assertEq(callee, address(0));
        }
    }

    function test_Merkl_ChainWithoutDistributorIsNotAllowed() external {
        ProdReader1 noMerkl =
            _newReader(address(router), address(permit2), address(weth), address(0), PANCAKE_ROUTER, PANCAKE_PERMIT2);

        (ActionType actionType, address callee, address receiver) =
            noMerkl.getActionTypeBySelector(protector, MERKL_DISTRIBUTOR_INDEX, MERKL_CLAIM);

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, address(0));
        assertEq(receiver, address(0));
    }

    function test_Merkl_ClaimAddsTheRewardToNav() external {
        int256 navBefore = protector.getMainTokenTotalBalance();

        _perform(_action(MERKL_DISTRIBUTOR_INDEX, _merklClaim(address(protector), 1_000e6), usdc, 0));

        assertEq(usdc.balanceOf(address(protector)), USDC_BALANCE + 1_000e6);
        assertEq(protector.getMainTokenTotalBalance(), navBefore + 1_000e6);
    }

    /// M7 (REENT-1, claim branch) accepted as Low, DECISIONS 95 (30.10): a claim is checked by the sign of the total
    ///      change, so a reward in one token covers a loss in another.
    function test_Merkl_ClaimLossInOneTokenCoveredByRewardInAnotherPasses() external {
        uint256 skim = 500e6;
        merkl.setSkim(usdc, skim, OUTSIDER);
        int256 navBefore = protector.getMainTokenTotalBalance();

        _perform(_action(MERKL_DISTRIBUTOR_INDEX, _merklWethClaim(1 ether), usdc, skim));

        assertEq(usdc.balanceOf(OUTSIDER), skim);
        assertEq(protector.getMainTokenTotalBalance(), navBefore + 3_000e6 - int256(skim));
    }

    function test_Merkl_ClaimWithNetDecreaseRefused() external {
        uint256 skim = 500e6;
        merkl.setSkim(usdc, skim, OUTSIDER);

        vm.expectRevert(bytes("E_54"));
        _perform(_action(MERKL_DISTRIBUTOR_INDEX, _merklWethClaim(0.1 ether), usdc, skim));
    }

    function test_CompoundRewards_ClaimWithRewardEqualToLossPasses() external {
        cometRewards.setReward(weth, 0.1 ether);
        cometRewards.setSkim(usdc, 300e6, OUTSIDER);
        int256 navBefore = protector.getMainTokenTotalBalance();

        _perform(_action(COMPOUND_REWARDS_INDEX, _cometClaim(), usdc, 300e6));

        assertEq(usdc.balanceOf(OUTSIDER), 300e6);
        assertEq(protector.getMainTokenTotalBalance(), navBefore);
    }

    function test_Merkl_ClaimWithRewardEqualToLossPasses() external {
        merkl.setSkim(usdc, 300e6, OUTSIDER);
        int256 navBefore = protector.getMainTokenTotalBalance();

        _perform(_action(MERKL_DISTRIBUTOR_INDEX, _merklWethClaim(0.1 ether), usdc, 300e6));

        assertEq(usdc.balanceOf(OUTSIDER), 300e6);
        assertEq(protector.getMainTokenTotalBalance(), navBefore);
    }

    function test_ProdReader1_IndexTwelveOfRemovedIncentraIsNotAllowed() external view {
        string[] memory info = reader.getLibraryInfo();
        bytes4[3] memory selectors = [MERKL_CLAIM, ICometRewards.claim.selector, PERMIT2_APPROVE];

        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType,,) = reader.getActionTypeBySelector(protector, 12, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
        }
        for (uint256 i; i < info.length; i++) {
            assertEq(vm.indexOf(info[i], "Incentra"), type(uint256).max, info[i]);
        }
    }

    function _readers(ProdReader1 protocolReader) internal pure returns (IProtocolReaderV2[] memory readers) {
        readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(protocolReader));
    }

    function _merklWethClaim(uint256 amount) internal view returns (bytes memory) {
        address[] memory users = new address[](1);
        users[0] = address(protector);
        address[] memory tokens = new address[](1);
        tokens[0] = address(weth);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = amount;
        return abi.encodeWithSelector(MERKL_CLAIM, users, tokens, amounts, new bytes32[][](1));
    }

    function _cometClaim() internal view returns (bytes memory) {
        return abi.encodeCall(ICometRewards.claim, (COMET, address(protector), true));
    }

    function _merklClaim(address user, uint256 amount) internal view returns (bytes memory) {
        address[] memory users = new address[](1);
        users[0] = user;
        address[] memory tokens = new address[](1);
        tokens[0] = address(usdc);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = amount;
        return abi.encodeWithSelector(MERKL_CLAIM, users, tokens, amounts, new bytes32[][](1));
    }
}
