// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {
    Config,
    ProtectorV2,
    ProtectorExtension,
    ProtocolAction,
    UserHighWaterMark,
    StateChanged,
    AddressChanged,
    DecreaseRequested
} from "../../../src/ProtectorV2.sol";
import {LpToken} from "../../../src/LpToken.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {CoreForkBase} from "./CoreForkBase.sol";

interface ICoreSafeProxyFactory {
    function createProxyWithNonce(address singleton, bytes memory initializer, uint256 saltNonce)
        external
        returns (address proxy);
}

interface ICoreSafe {
    function setup(
        address[] calldata owners,
        uint256 threshold,
        address to,
        bytes calldata data,
        address fallbackHandler,
        address paymentToken,
        uint256 payment,
        address payable paymentReceiver
    ) external;
    function nonce() external view returns (uint256);
    function getOwners() external view returns (address[] memory);
    function getTransactionHash(
        address to,
        uint256 value,
        bytes calldata data,
        uint8 operation,
        uint256 safeTxGas,
        uint256 baseGas,
        uint256 gasPrice,
        address gasToken,
        address refundReceiver,
        uint256 nonce
    ) external view returns (bytes32);
    function execTransaction(
        address to,
        uint256 value,
        bytes calldata data,
        uint8 operation,
        uint256 safeTxGas,
        uint256 baseGas,
        uint256 gasPrice,
        address gasToken,
        address payable refundReceiver,
        bytes memory signatures
    ) external payable returns (bool);
    function swapOwner(address prevOwner, address oldOwner, address newOwner) external;
    function isValidSignature(bytes32 hash, bytes calldata signature) external view returns (bytes4);
}

/// @notice A holder that is a contract: when the pilot lists it among the approved tokens of an action, the
///         Protector calls its approve in the middle of the batch, and it asks for its own full exit there.
contract CoreReenteringHolder {
    ProtectorV2 internal immutable PROTECTOR;
    bool internal reentered;

    constructor(ProtectorV2 protector) {
        PROTECTOR = protector;
    }

    function approve(address, uint256) external returns (bool) {
        if (!reentered) {
            reentered = true;
            // a refused request must not break the pilot's batch: the test judges by whether the exit happened
            try PROTECTOR.requestUserLiquidityDecrease(1e18) {} catch {}
        }
        return true;
    }
}

/// @notice Pause, role replacement by stored candidates, the action lock, whitelist and the two entry/exit refusals of
///         the owner's answers of 26.10 on Arbitrum; the entry for the Protector itself on Base, where WETH is the
///         WETH9 predeploy.
contract CoreRolesForkTest is CoreForkBase {
    // blocks pinned by the brief of 27.10.2026 (Alchemy RPC from .env)
    uint256 internal constant FORK_BLOCK = 518850000;
    uint256 internal constant BASE_FORK_BLOCK = 53173000;
    // sources: see CoreArbitrumFork.t.sol and CoreBaseFork.t.sol
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC_USD = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant ETH_USD = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant SEQUENCER_FEED = 0xFdB631F5EE196F0ed6FAa767959853A9F217697D;
    address internal constant BASE_USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address internal constant BASE_WETH = 0x4200000000000000000000000000000000000006;
    address internal constant BASE_USDC_USD = 0x7e860098F58bBFC8648a4311b374B1D669a2bc6B;
    address internal constant BASE_ETH_USD = 0x71041dddad3595F9CEd3DcCFBe3D1F4b0a16Bb70;
    address internal constant BASE_SEQUENCER_FEED = 0xBCF85224fc0756B9Fa45aA7892530B47e10b6433;

    // Safe 1.5.0, github.com/safe-global/safe-deployments src/assets/v1.5.0: safe_proxy_factory, safe_l2,
    // compatibility_fallback_handler (canonical addresses, deployed on 42161)
    address internal constant SAFE_PROXY_FACTORY = 0x14F2982D601c9458F93bd70B218933A6f8165e7b;
    address internal constant SAFE_L2_SINGLETON = 0xEdd160fEBBD92E350D4D398fb636302fccd67C7e;
    address internal constant SAFE_FALLBACK_HANDLER = 0x3EfCBb83A4A7AfcB4F68D501E2c2203a38be77f4;
    address internal constant SAFE_SENTINEL_OWNERS = address(0x1);
    // the ten-minute window after a pilot action of decision 95
    uint40 internal constant ACTION_LOCK = 10 minutes;
    bytes32 internal constant SALT = keccak256("CORE replacement salt");

    address internal outsider = makeAddr("outsider");
    address internal backupPilot = makeAddr("backup pilot");
    address internal backupPlatform = makeAddr("backup platform");

    function setUp() external {
        _forkWithProductionReader("ALCHEMY_ARBITRUM_URL", FORK_BLOCK);
        ethUsdFeed = ETH_USD;
    }

    function _basket() internal pure returns (Coin[] memory basket) {
        basket = new Coin[](2);
        basket[0] = Coin(USDC, USDC_USD, true);
        basket[1] = Coin(WETH, ETH_USD, true);
    }

    function _openAave(uint256 amount) internal {
        aaveOn = true;
        ProtocolAction[] memory open = new ProtocolAction[](2);
        open[0] = _activate(0, AAVE_INDEX, hex"00");
        open[1] = _aaveSupply(USDC, amount);
        _batch(open);
    }

    function _extension() internal view returns (ProtectorExtension) {
        return ProtectorExtension(payable(address(protector)));
    }

    function test_Pause_FreezeIsUnilateralAndStopsEverything() external {
        _deployProtector(_basket(), USDC, WETH, USDC, SEQUENCER_FEED);
        _enterExact(holder, 100_000e6);
        _openAave(50_000e6);
        ProtocolAction[] memory withdraw = new ProtocolAction[](1);
        withdraw[0] = _aaveWithdraw(USDC, 10_000e6);
        deal(USDC, second, 1_000e6);
        vm.prank(second);
        IERC20Extended(USDC).approve(address(protector), 1_000e6);
        address[] memory users = new address[](1);
        users[0] = holder;

        vm.expectEmit(address(protector));
        emit StateChanged(false);
        vm.prank(PLATFORM);
        _extension().toggleActiveState(new bytes(0));
        assertLt(protector.state(), 1 << 255, "frozen by one role");

        vm.expectRevert(bytes("E_01"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1_000e6, second, new bytes(0));
        vm.expectRevert(bytes("E_01"));
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(POINTS_SCALE, holder);
        vm.expectRevert(bytes("E_01"));
        vm.prank(holder);
        protector.requestUserLiquidityDecrease(POINTS_SCALE);
        vm.expectRevert(bytes("E_01"));
        vm.prank(PILOT);
        protector.chargeRegularHWMFees(users);
        vm.expectRevert(bytes("E_50"));
        _batch(withdraw);
        bytes memory signature =
            _platformSignature(keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, withdraw)));
        vm.expectRevert(bytes("E_50"));
        vm.prank(PILOT);
        protector.performMultipleActions(withdraw, signature);
        _assertNavExact("nothing moved while frozen");
    }

    function test_Pause_ReactivationNeedsCounterpartSignature() external {
        _deployProtector(_basket(), USDC, WETH, USDC, SEQUENCER_FEED);
        _enterExact(holder, 100_000e6);
        _pause();

        vm.expectRevert(bytes("E_05"));
        vm.prank(PILOT);
        _extension().toggleActiveState(new bytes(0));
        bytes memory ownSignature = ConfirmationSignatures.signConfirmationWithNonce(
            pilotKey, protector, keccak256(abi.encode(ProtectorExtension.toggleActiveState.selector))
        );
        vm.expectRevert(bytes("E_05"));
        vm.prank(PILOT);
        _extension().toggleActiveState(ownSignature);

        uint256 nonce = protector.state() & type(uint208).max;
        vm.expectEmit(address(protector));
        emit StateChanged(true);
        _reactivate();
        assertGe(protector.state(), 1 << 255, "active again");
        assertEq(protector.state() & type(uint208).max, nonce + 1, "the confirmation spends one nonce");
        _exitExact(holder, POINTS_SCALE);
    }

    function test_Pause_EmptyProtectorActivatesWithoutSignature() external {
        Config memory config = _config(_basket(), USDC, WETH, USDC, SEQUENCER_FEED);
        vm.setNonce(address(this), FRESH_DEPLOYER_NONCE);
        protector = new ProtectorV2(config);
        assertEq(protector.state(), 0, "a new Protector is inactive");
        vm.expectRevert(bytes("E_01"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1e6, holder, new bytes(0));

        vm.prank(PILOT);
        _extension().toggleActiveState(new bytes(0));
        assertGe(protector.state(), 1 << 255, "activated without a signature");
        _pause();
        vm.prank(PLATFORM);
        _extension().toggleActiveState(new bytes(0));
        assertGe(protector.state(), 1 << 255, "an empty Protector is reactivated by either role");
        assertEq(protector.state() & type(uint208).max, 0, "no nonce spent");
        assertEq(protector.state() >> 208 & type(uint40).max, vm.getBlockTimestamp(), "time of the last change");
    }

    /// @notice BREAKING_CHANGES 2026-10-27 and owner answer 26.10 No. 2: the pilot's replacement is stored at
    ///         deployment, the platform's by setReplacementHash; each is used by the counterpart, no signature at use.
    function test_RoleChange_StoredCandidatesReplacePilotAndPlatform() external {
        Config memory config = _config(_basket(), USDC, WETH, USDC, SEQUENCER_FEED);
        config.pilot_replacement_hash = keccak256(abi.encode(backupPilot, SALT));
        _deploy(config);
        _enterExact(holder, 1_000e6);
        vm.prank(PILOT);
        _extension().setReplacementHash(keccak256(abi.encode(outsider, SALT)));
        vm.prank(PLATFORM);
        _extension().setReplacementHash(keccak256(abi.encode(backupPlatform, SALT)));

        vm.startPrank(PLATFORM);
        vm.expectRevert(bytes("E_59"));
        _extension().replaceCounterpart(PILOT, SALT);
        vm.expectRevert(bytes("E_59"));
        _extension().replaceCounterpart(PLATFORM, SALT);
        vm.expectRevert(bytes("E_59"));
        _extension().replaceCounterpart(address(0), SALT);
        vm.expectRevert(bytes("E_63"));
        _extension().replaceCounterpart(backupPilot, bytes32(0));
        vm.expectRevert(bytes("E_63"));
        _extension().replaceCounterpart(backupPlatform, SALT);
        vm.expectEmit(address(protector));
        emit AddressChanged(true, PILOT, backupPilot);
        _extension().replaceCounterpart(backupPilot, SALT);
        vm.stopPrank();
        assertEq(protector.pilot(), backupPilot, "pilot replaced by the candidate stored at deployment");
        vm.expectRevert(bytes("E_03"));
        vm.prank(PILOT);
        protector.performMultipleActions(new ProtocolAction[](0), new bytes(0));

        vm.expectEmit(address(protector));
        emit AddressChanged(false, PLATFORM, backupPlatform);
        vm.prank(backupPilot);
        _extension().replaceCounterpart(backupPlatform, SALT);
        assertEq(protector.platform(), backupPlatform, "platform replaced by its registered candidate");

        vm.expectRevert(bytes("E_63"));
        vm.prank(backupPlatform);
        _extension().replaceCounterpart(outsider, SALT);
        assertEq(protector.pilot(), backupPilot, "candidates of the replaced pilot do not replace its successor");

        vm.prank(backupPilot);
        protector.performMultipleActions(new ProtocolAction[](0), new bytes(0));
        // past the one-second action lock of that batch (master 705b0111)
        vm.warp(vm.getBlockTimestamp() + 1);
        _exitExact(holder, POINTS_SCALE);
    }

    /// @notice BREAKING_CHANGES 2026-10-27: candidates are stored on every Protector separately; one registration no
    ///         longer rotates the key everywhere.
    function test_RoleChange_CandidateIsBoundToItsProtector() external {
        Config memory config = _config(_basket(), USDC, WETH, USDC, SEQUENCER_FEED);
        _deploy(config);
        ProtectorV2 first = protector;
        config.pilot_replacement_hash = keccak256(abi.encode(backupPilot, SALT));
        ProtectorV2 second = new ProtectorV2(config);
        ProtectorV2 third = new ProtectorV2(_config(_basket(), USDC, WETH, USDC, SEQUENCER_FEED));
        vm.prank(PILOT);
        ProtectorExtension(payable(address(first))).setReplacementHash(keccak256(abi.encode(backupPilot, SALT)));

        vm.startPrank(PLATFORM);
        ProtectorExtension(payable(address(first))).replaceCounterpart(backupPilot, SALT);
        ProtectorExtension(payable(address(second))).replaceCounterpart(backupPilot, SALT);
        vm.expectRevert(bytes("E_63"));
        ProtectorExtension(payable(address(third))).replaceCounterpart(backupPilot, SALT);
        vm.stopPrank();

        assertEq(first.pilot(), backupPilot, "rotated by the registered candidate");
        assertEq(second.pilot(), backupPilot, "rotated by the candidate of the config");
        assertEq(third.pilot(), PILOT, "no candidate on the third Protector");
    }

    /// @notice Owner answer 26.10 No. 2: when a key is compromised the other role freezes the Protector, replaces the
    ///         address with the candidate prepared at deployment, and the new address lifts the freeze.
    function test_RoleChange_RecoveryOfFrozenProtector() external {
        Config memory config = _config(_basket(), USDC, WETH, USDC, SEQUENCER_FEED);
        config.pilot_replacement_hash = keccak256(abi.encode(backupPilot, SALT));
        _deploy(config);
        _enterExact(holder, 100_000e6);
        _openAave(90_000e6);

        vm.prank(PLATFORM);
        _extension().toggleActiveState(new bytes(0));
        vm.expectRevert(bytes("E_05"));
        vm.prank(PILOT);
        _extension().toggleActiveState(new bytes(0));

        vm.prank(PLATFORM);
        _extension().replaceCounterpart(backupPilot, SALT);
        assertEq(protector.pilot(), backupPilot, "replaced while frozen");
        bytes memory confirmation = ConfirmationSignatures.signConfirmationWithNonce(
            platformKey, protector, keccak256(abi.encode(ProtectorExtension.toggleActiveState.selector))
        );
        vm.prank(backupPilot);
        _extension().toggleActiveState(confirmation);
        assertGe(protector.state(), 1 << 255, "the new pilot lifted the freeze with the platform's confirmation");

        ProtocolAction[] memory unwind = new ProtocolAction[](1);
        unwind[0] = _aaveWithdraw(USDC, type(uint256).max);
        vm.prank(backupPilot);
        protector.performMultipleActions(unwind, new bytes(0));
        _exitExact(holder, POINTS_SCALE);
    }

    /// @notice BREAKING_CHANGES 2026-09-15 and owner answer E-3: the fee exemptions follow the current addresses; a
    ///         replaced pilot exits as a regular holder and pays the HWM fee on its whole growth and the exit fee.
    function test_RoleChange_FeeExemptionFollowsTheRole() external {
        _deployProtector(_basket(), USDC, WETH, USDC, SEQUENCER_FEED);
        _enterExact(PILOT, 100_000e6);
        _enterExact(holder, 100_000e6);
        _openAave(190_000e6);
        vm.warp(vm.getBlockTimestamp() + HWM_COOLDOWN + 1);
        vm.prank(PILOT);
        _extension().setReplacementHash(keccak256(abi.encode(backupPilot, SALT)));
        vm.prank(PLATFORM);
        _extension().replaceCounterpart(backupPilot, SALT);

        ProtocolAction[] memory unwind = new ProtocolAction[](1);
        unwind[0] = _aaveWithdraw(USDC, type(uint256).max);
        vm.prank(backupPilot);
        protector.performMultipleActions(unwind, new bytes(0));
        // past the one-second action lock of that batch (master 705b0111)
        vm.warp(vm.getBlockTimestamp() + 1);
        LpToken lp = _lp();
        uint256 df = _expectedDiscountFactor();
        (uint256 hwm,) = protector.hwm_registry(PILOT);
        uint256 value = lp.balanceOf(PILOT) * df / DISCOUNT_FACTOR_SCALE;
        assertGt(value, hwm, "the old pilot's position grew");
        uint256 newPilotLp = lp.balanceOf(backupPilot);
        uint256 platformLp = lp.balanceOf(PLATFORM);
        _exitExact(PILOT, POINTS_SCALE);
        assertGt(lp.balanceOf(backupPilot), newPilotLp, "the new pilot receives the HWM fee share");
        assertGt(lp.balanceOf(PLATFORM), platformLp, "the platform receives the exit fee and its HWM share");
    }

    /// @notice P-ROLES-1 (H3), red on 9e5f2fed, closed by 3752728f: owner answers 26.10 No. 2 and No. 3, the
    ///         replacement prepared by a Safe 1.5.0 pilot stays usable after the Safe changes its owner and pauses.
    function test_RoleChange_SafePilotCannotRevokePresignedReplacement() external {
        (address ownerA, uint256 ownerAKey) = makeAddrAndKey("safe owner a");
        (address ownerB, uint256 ownerBKey) = makeAddrAndKey("safe owner b");
        address[] memory owners = new address[](1);
        owners[0] = ownerA;
        address safe = ICoreSafeProxyFactory(SAFE_PROXY_FACTORY)
            .createProxyWithNonce(
                SAFE_L2_SINGLETON,
                abi.encodeCall(
                    ICoreSafe.setup,
                    (owners, 1, address(0), "", SAFE_FALLBACK_HANDLER, address(0), 0, payable(address(0)))
                ),
                uint256(keccak256("CORE pilot safe"))
            );
        Config memory config = _config(_basket(), USDC, WETH, USDC, SEQUENCER_FEED);
        config.pilot = safe;
        vm.setNonce(address(this), FRESH_DEPLOYER_NONCE);
        protector = new ProtectorV2(config);
        vm.prank(safe);
        _extension().toggleActiveState(new bytes(0));
        _enterExact(holder, 100_000e6);

        // the pilot Safe registers its replacement through its own transaction
        _execSafe(
            safe,
            ownerAKey,
            address(protector),
            abi.encodeCall(ProtectorExtension.setReplacementHash, (keccak256(abi.encode(backupPilot, SALT))))
        );
        // then it changes its own owner and freezes the strategy
        _execSafe(safe, ownerAKey, safe, abi.encodeCall(ICoreSafe.swapOwner, (SAFE_SENTINEL_OWNERS, ownerA, ownerB)));
        assertEq(ICoreSafe(safe).getOwners()[0], ownerB, "the Safe changed its owner");
        _execSafe(safe, ownerBKey, address(protector), abi.encodeCall(ProtectorExtension.toggleActiveState, ("")));
        assertLt(protector.state(), 1 << 255, "frozen by the pilot Safe");

        vm.prank(PLATFORM);
        _extension().replaceCounterpart(backupPilot, SALT);
        assertEq(protector.pilot(), backupPilot, "the replacement prepared by the Safe still works");
        bytes memory confirmation = ConfirmationSignatures.signConfirmationWithNonce(
            platformKey, protector, keccak256(abi.encode(ProtectorExtension.toggleActiveState.selector))
        );
        vm.prank(backupPilot);
        _extension().toggleActiveState(confirmation);
        _exitExact(holder, POINTS_SCALE);
    }

    /// @notice Every role-gated entry point refuses a caller that is neither pilot nor platform (E_03); lifting the
    ///         action lock refuses everyone but the counterpart of the last batch's sender (E_72).
    function test_Roles_OutsiderIsRefusedEverywhere() external {
        _deployProtector(_basket(), USDC, WETH, USDC, SEQUENCER_FEED);
        _enterExact(holder, 1_000e6);
        address[] memory users = new address[](1);
        users[0] = holder;
        uint256[] memory lps = new uint256[](1);
        UserHighWaterMark[] memory hwms = new UserHighWaterMark[](1);
        vm.prank(PILOT);
        _extension().setReplacementHash(keccak256(abi.encode(outsider, SALT)));

        vm.startPrank(outsider);
        vm.expectRevert(bytes("E_03"));
        protector.increaseUserLiquidity(1e6, holder, new bytes(0));
        vm.expectRevert(bytes("E_03"));
        protector.decreaseUserLiquidity(POINTS_SCALE, holder);
        vm.expectRevert(bytes("E_03"));
        protector.chargeRegularHWMFees(users);
        vm.expectRevert(bytes("E_03"));
        protector.performMultipleActions(new ProtocolAction[](0), new bytes(0));
        vm.expectRevert(bytes("E_03"));
        _extension().toggleActiveState(new bytes(0));
        vm.expectRevert(bytes("E_03"));
        _extension().toggleWhitelisted(holder, new bytes(0));
        vm.expectRevert(bytes("E_03"));
        _extension().setReplacementHash(keccak256(abi.encode(outsider, bytes32(0))));
        vm.expectRevert(bytes("E_03"));
        _extension().replaceCounterpart(outsider, SALT);
        vm.expectRevert(bytes("E_72"));
        _extension().liftActionLock();
        vm.expectRevert(bytes("E_03"));
        _extension().initForCCTPTransfer(0, users, lps, hwms, new bytes(0));
        vm.expectRevert(bytes("E_03"));
        _extension().transferTVLViaCCTPv2AndClearData(0, users, 0, 0, new bytes(0));
        vm.stopPrank();
        assertEq(protector.pilot(), PILOT, "roles unchanged");
        assertGe(protector.state(), 1 << 255, "still active");
    }

    function test_Whitelist_OnlyWhitelistedUsersEnter() external {
        Config memory config = _config(_basket(), USDC, WETH, USDC, SEQUENCER_FEED);
        config.whitelist_enabled = true;
        _deploy(config);
        deal(USDC, holder, 1_000e6);
        vm.prank(holder);
        IERC20Extended(USDC).approve(address(protector), 1_000e6);
        vm.expectRevert(bytes("E_21"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1_000e6, holder, new bytes(0));

        bytes memory forged = ConfirmationSignatures.signConfirmationWithNonce(
            pilotKey, protector, keccak256(abi.encode(ProtectorExtension.toggleWhitelisted.selector, holder))
        );
        vm.expectRevert(bytes("E_06"));
        vm.prank(PILOT);
        _extension().toggleWhitelisted(holder, forged);

        uint256 nonce = protector.state() & type(uint208).max;
        bytes memory confirmation =
            _platformSignature(keccak256(abi.encode(ProtectorExtension.toggleWhitelisted.selector, holder)));
        vm.prank(PILOT);
        _extension().toggleWhitelisted(holder, confirmation);
        assertEq(protector.state() & type(uint208).max, nonce + 1, "the whitelist change spends one nonce");
        _enterExact(holder, 1_000e6);

        bytes32 toggle = keccak256(abi.encode(ProtectorExtension.toggleWhitelisted.selector, holder));
        confirmation = _platformSignature(toggle);
        vm.prank(PILOT);
        _extension().toggleWhitelisted(holder, confirmation);
        deal(USDC, holder, 1_000e6);
        vm.prank(holder);
        IERC20Extended(USDC).approve(address(protector), 1_000e6);
        vm.expectRevert(bytes("E_21"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1_000e6, holder, new bytes(0));
        _exitExact(holder, POINTS_SCALE);
    }

    /// @notice P-MONEY-1 (H1), red on 9e5f2fed, closed by 85a836d2: owner answers 26.10 (No. 9a, No. 2) require
    ///         user != address(this) in increaseUserLiquidity. On WETH9 the transfer from the Protector to itself
    ///         needs no allowance, so LP would be minted against nothing and dilute the holder.
    function test_Entry_ForTheProtectorItselfIsRefused() external {
        vm.createSelectFork(vm.envString("ALCHEMY_BASE_URL"), BASE_FORK_BLOCK);
        _deployProductionReader();
        ethUsdFeed = BASE_ETH_USD;
        Coin[] memory basket = new Coin[](2);
        basket[0] = Coin(BASE_WETH, BASE_ETH_USD, true);
        basket[1] = Coin(BASE_USDC, BASE_USDC_USD, true);
        _deployProtector(basket, BASE_WETH, BASE_WETH, BASE_USDC, BASE_SEQUENCER_FEED);
        _enterExact(holder, 100 ether);
        LpToken lp = _lp();
        uint256 discountFactor = protector.getDiscountFactor();
        uint256 pilotLp = lp.balanceOf(PILOT);

        vm.expectRevert(bytes("E_21"));
        vm.prank(PILOT);
        protector.increaseUserLiquidity(90 ether, address(protector), new bytes(0));

        assertEq(lp.balanceOf(address(protector)), 0, "no LP for the Protector itself");
        assertEq(lp.balanceOf(PILOT), pilotLp, "no entry fee LP for nothing");
        assertEq(protector.getDiscountFactor(), discountFactor, "the holder's share is not diluted");
    }

    /// @notice REENT-1 (H6), red on 9e5f2fed, closed by 3752728f: owner answer 26.10 No. 10, a holder must not exit
    ///         from inside a batch. The holder contract is listed among the approved tokens of the pilot's Aave supply,
    ///         gets control in the Protector's approve and asks for its full exit; the ten-minute action lock of
    ///         decision 95, started by the batch, turns that into a mere request.
    function test_SelfExit_HolderContractCannotExitInsideBatch() external {
        Config memory config = _config(_basket(), USDC, WETH, USDC, SEQUENCER_FEED);
        config.action_lock_seconds = ACTION_LOCK;
        _deploy(config);
        _enterExact(holder, 1_000_000e6);
        CoreReenteringHolder holderContract = new CoreReenteringHolder(protector);
        _enterExact(address(holderContract), 500e6);
        uint256 holderContractLp = _lp().balanceOf(address(holderContract));

        aaveOn = true;
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activate(0, AAVE_INDEX, hex"00");
        actions[1] = _aaveSupply(USDC, 1_000_000e6);
        actions[1].approved_tokens = new IERC20Extended[](2);
        actions[1].approved_amounts = new uint256[](2);
        actions[1].approved_tokens[0] = IERC20Extended(USDC);
        actions[1].approved_amounts[0] = 1_000_000e6;
        actions[1].approved_tokens[1] = IERC20Extended(address(holderContract));
        vm.expectEmit(address(protector));
        emit DecreaseRequested(address(holderContract), POINTS_SCALE);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(_lp().balanceOf(address(holderContract)), holderContractLp, "no exit from inside the pilot's batch");
        assertEq(IERC20Extended(USDC).balanceOf(address(holderContract)), 0, "nothing paid inside the batch");
        _assertNav("after the batch");
    }

    /// @notice BREAKING_CHANGES 2026-10-29 and 2026-10-30 on the live Aave reserve: with the ten-minute lock (decision
    ///         95) every batch closes entry, exit and the HWM charge; the platform lifts the lock of a pilot batch, the
    ///         pilot cannot; the next batch locks again until its time passes.
    function test_ActionLock_AaveCycleWithTheTenMinuteLock() external {
        Config memory config = _config(_basket(), USDC, WETH, USDC, SEQUENCER_FEED);
        config.action_lock_seconds = ACTION_LOCK;
        _deploy(config);
        _enterExact(holder, 100_000e6);
        address[] memory users = new address[](1);
        users[0] = holder;
        _openAave(80_000e6);

        vm.expectRevert(bytes("E_26"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1_000e6, second, new bytes(0));
        vm.expectRevert(bytes("E_26"));
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(POINTS_SCALE / 10, holder);
        vm.expectRevert(bytes("E_26"));
        vm.prank(PILOT);
        protector.chargeRegularHWMFees(users);
        vm.expectRevert(bytes("E_72"));
        vm.prank(PILOT);
        _extension().liftActionLock();

        vm.prank(PLATFORM);
        _extension().liftActionLock();
        _exitExact(holder, POINTS_SCALE / 10);
        _enterExact(second, 1_000e6);

        ProtocolAction[] memory unwind = new ProtocolAction[](1);
        unwind[0] = _aaveWithdraw(USDC, type(uint256).max);
        _batch(unwind);
        vm.warp(vm.getBlockTimestamp() + ACTION_LOCK - 1);
        vm.expectRevert(bytes("E_26"));
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(POINTS_SCALE, holder);
        vm.warp(vm.getBlockTimestamp() + 1);
        _exitExact(holder, POINTS_SCALE);
        _exitExact(second, POINTS_SCALE);
    }

    function _execSafe(address safe, uint256 ownerKey, address to, bytes memory data) internal {
        bytes32 safeTxHash = ICoreSafe(safe)
            .getTransactionHash(to, 0, data, 0, 0, 0, 0, address(0), address(0), ICoreSafe(safe).nonce());
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ownerKey, safeTxHash);
        ICoreSafe(safe)
            .execTransaction(to, 0, data, 0, 0, 0, 0, address(0), payable(address(0)), abi.encodePacked(r, s, v));
    }
}
