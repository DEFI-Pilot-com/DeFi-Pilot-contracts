// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtectorExtension, ProtocolAction, ActionType} from "../../../src/ProtectorV2.sol";
import {maintenanceReaderProd} from "../../../src/protocolReaders/maintenanceReaderProd.sol";
import {maintenanceReaderDev} from "../../../src/protocolReaders/maintenanceReaderDev.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {CoreForkBase} from "./CoreForkBase.sol";

interface ICoreAavePoolEMode {
    function getUserEMode(address user) external view returns (uint256);
}

/// @notice Emergency batches, the production maintenance reader and the development wrapper on Arbitrum, around a
///         USDC Protector with a live Aave USDC position.
contract CoreEmergencyArbitrumForkTest is CoreForkBase {
    // block pinned by the brief of 27.10.2026 (Alchemy RPC from .env)
    uint256 internal constant FORK_BLOCK = 518850000;
    // sources: see CoreArbitrumFork.t.sol
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC_USD = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant ETH_USD = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant SEQUENCER_FEED = 0xFdB631F5EE196F0ed6FAa767959853A9F217697D;
    // aave-address-book AaveV3Arbitrum POOL (= ProtocolAddressesConfig aavePool); category 1 answers
    // getEModeCategoryLabel(1) = "Stablecoins" on the pinned block
    address internal constant AAVE_POOL = 0x794a61358D6845594F94dc1DB02A252b5b4814aD;
    uint8 internal constant STABLECOIN_EMODE = 1;
    bytes4 internal constant SET_USER_EMODE = bytes4(keccak256("setUserEMode(uint8)"));
    uint8 internal constant MAINTENANCE_SLOT = 0;

    address internal maintainer = makeAddr("maintainer");
    address internal outsider = makeAddr("outsider");

    function setUp() external {
        _forkWithProductionReader("ALCHEMY_ARBITRUM_URL", FORK_BLOCK);
        ethUsdFeed = ETH_USD;
    }

    function _basket() internal pure returns (Coin[] memory basket) {
        basket = new Coin[](2);
        basket[0] = Coin(USDC, USDC_USD, true);
        basket[1] = Coin(WETH, ETH_USD, true);
    }

    /// @dev 1 000 000 USDC entered, 900 000 of it supplied to Aave by a regular batch.
    function _fundAndSupply() internal {
        _enterExact(holder, 1_000_000e6);
        aaveOn = true;
        ProtocolAction[] memory open = new ProtocolAction[](2);
        open[0] = _activate(_readerIndex(address(reader)), AAVE_INDEX, hex"00");
        open[1] = _aaveSupply(USDC, 900_000e6);
        _batch(open);
        _assertNavExact("Aave position open");
    }

    function _maintenanceProtector() internal returns (maintenanceReaderProd maintenance, uint8 maintenanceIndex) {
        maintenance = new maintenanceReaderProd(maintainer);
        Config memory config = _config(_basket(), USDC, WETH, USDC, SEQUENCER_FEED);
        address[] memory readers = new address[](2);
        readers[0] = address(reader);
        readers[1] = address(maintenance);
        _setReaders(config, readers, address(0));
        _deploy(config);
        maintenanceIndex = _readerIndex(address(maintenance));
        _fundAndSupply();
    }

    function _allowEMode(maintenanceReaderProd maintenance, address callee) internal returns (bytes memory entry) {
        uint8[] memory slots = new uint8[](1);
        bytes4[] memory selectors = new bytes4[](1);
        ActionType[] memory types = new ActionType[](1);
        address[] memory callees = new address[](1);
        address[] memory receivers = new address[](1);
        slots[0] = MAINTENANCE_SLOT;
        selectors[0] = SET_USER_EMODE;
        types[0] = ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE;
        callees[0] = callee;
        receivers[0] = callee;
        vm.prank(maintainer);
        maintenance.changeDataBySelector(slots, selectors, types, callees, receivers);
        entry = abi.encode(ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE, callee, callee);
    }

    /// @dev The documented three-step maintenance batch (BREAKING_CHANGES 2026-09-25): commitment, call, removal.
    function _maintenanceBatch(uint8 maintenanceIndex, bytes memory entry, bool removeCommitment)
        internal
        pure
        returns (ProtocolAction[] memory actions)
    {
        actions = new ProtocolAction[](removeCommitment ? 3 : 2);
        actions[0] = _activate(maintenanceIndex, MAINTENANCE_SLOT, abi.encodePacked(keccak256(entry)));
        actions[1] = _action(
            maintenanceIndex, MAINTENANCE_SLOT, abi.encodeWithSelector(SET_USER_EMODE, STABLECOIN_EMODE), address(0), 0
        );
        if (removeCommitment) actions[2] = _activate(maintenanceIndex, MAINTENANCE_SLOT, "");
    }

    function test_Emergency_RemovesSlotWithoutChecksAndSlotIsRestored() external {
        _deployProtector(_basket(), USDC, WETH, USDC, SEQUENCER_FEED);
        _fundAndSupply();
        ProtocolAction[] memory removal = new ProtocolAction[](1);
        removal[0] = _activate(0, AAVE_INDEX, "");
        vm.expectRevert(bytes("E_55"));
        _batch(removal);

        (uint256 accumulated, uint40 lastBatch) = protector.accumulated_total_decrease();
        uint256 nonce = protector.state() & type(uint208).max;
        _emergency(removal);
        aaveOn = false;
        assertEq(protector.state() & type(uint208).max, nonce + 1, "the emergency confirmation spends one nonce");
        (uint256 accumulatedAfter, uint40 lastBatchAfter) = protector.accumulated_total_decrease();
        assertEq(accumulatedAfter, accumulated, "emergency loss is not accumulated");
        assertEq(lastBatchAfter, lastBatch, "emergency batch does not refresh the idle timer");
        _assertNavExact("slot removed: NAV is the wallet");
        (address aUsdc,) = _aaveTokens(USDC);
        assertApproxEqAbs(IERC20Extended(aUsdc).balanceOf(address(protector)), 900_000e6, 2, "position untouched");

        _run(_activate(0, AAVE_INDEX, hex"00"));
        aaveOn = true;
        _assertNavExact("slot restored by a regular batch");
        assertGt(protector.getMainTokenTotalBalance(), 999_999e6, "NAV back to the whole position");
    }

    function test_Emergency_ForeignSignatureRunsRegularModeAndBurnsNonce() external {
        _deployProtector(_basket(), USDC, WETH, USDC, SEQUENCER_FEED);
        _fundAndSupply();
        ProtocolAction[] memory withdraw = new ProtocolAction[](1);
        withdraw[0] = _aaveWithdraw(USDC, 10_000e6);
        bytes memory ownSignature = ConfirmationSignatures.signConfirmationWithNonce(
            pilotKey, protector, keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, withdraw))
        );
        uint256 nonce = protector.state() & type(uint208).max;
        vm.warp(vm.getBlockTimestamp() + 1 hours);
        vm.prank(PILOT);
        protector.performMultipleActions(withdraw, ownSignature);
        assertEq(protector.state() & type(uint208).max, nonce + 1, "a foreign signature still spends the nonce");
        (, uint40 lastBatch) = protector.accumulated_total_decrease();
        assertEq(lastBatch, vm.getBlockTimestamp(), "the batch ran in the regular mode");
        _assertNavExact("regular withdraw");

        ProtocolAction[] memory removal = new ProtocolAction[](1);
        removal[0] = _activate(0, AAVE_INDEX, "");
        ownSignature = ConfirmationSignatures.signConfirmationWithNonce(
            pilotKey, protector, keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, removal))
        );
        vm.expectRevert(bytes("E_55"));
        vm.prank(PILOT);
        protector.performMultipleActions(removal, ownSignature);
    }

    /// @notice CHK-FLASH-1 = P-ROLES-7, accepted (decision 203, replaces 64 and 88): a flash loan runs in an emergency
    ///         batch. The same Morpho flash loan in a regular batch is the control.
    function test_Emergency_MorphoFlashLoanRuns() external {
        _deployProtector(_basket(), USDC, WETH, USDC, SEQUENCER_FEED);
        _enterExact(holder, 100_000e6);
        _run(_activate(0, MORPHO_FLASH_LOAN_INDEX, hex"00"));
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _action(
            0,
            MORPHO_FLASH_LOAN_INDEX,
            abi.encodeWithSignature(
                "flashLoan(address,uint256,bytes)",
                USDC,
                10_000e6,
                abi.encodeCall(ProtectorV2.performCallbackActions, (new ProtocolAction[](0)))
            ),
            USDC,
            10_000e6
        );
        _batch(actions);
        _assertNavExact("Morpho flash loan in a regular batch costs nothing");

        bytes memory signature =
            _platformSignature(keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions)));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);
        _assertNavExact("Morpho flash loan in an emergency batch costs nothing");
    }

    /// @notice Master 5d2a28ec: with a stale ETH/USD feed a regular batch stops on its snapshot (E_61), and the same
    ///         Morpho flash loan in an emergency batch runs, because its callback takes no snapshot.
    function test_Emergency_MorphoFlashLoanRunsWithAStaleFeed() external {
        _deployProtector(_basket(), USDC, WETH, USDC, SEQUENCER_FEED);
        _enterExact(holder, 100_000e6);
        _run(_activate(0, MORPHO_FLASH_LOAN_INDEX, hex"00"));
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _action(
            0,
            MORPHO_FLASH_LOAN_INDEX,
            abi.encodeWithSignature(
                "flashLoan(address,uint256,bytes)",
                USDC,
                10_000e6,
                abi.encodeCall(ProtectorV2.performCallbackActions, (new ProtocolAction[](0)))
            ),
            USDC,
            10_000e6
        );
        // WETH on the Protector, so that the snapshot prices it (a token with zero balance is not priced)
        deal(WETH, address(protector), 1e18);
        (uint80 roundId, int256 price,,,) = IChainlinkAggregator(ETH_USD).latestRoundData();
        // reported a year ago: older than any heartbeat a token config can hold (uint16 minutes, about 45.5 days)
        vm.mockCall(
            ETH_USD,
            abi.encodeWithSignature("latestRoundData()"),
            abi.encode(roundId, price, block.timestamp - 365 days, block.timestamp - 365 days, roundId)
        );

        vm.expectRevert(bytes("E_61"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");

        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));
        bytes memory signature =
            _platformSignature(keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions)));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), usdcBefore, "USDC after repaying the loan");
    }

    /// @notice The flash-loan callbacks run only for a loan the Protector itself started from an armed action.
    function test_FlashCallback_RefusesForeignCallers() external {
        _deployProtector(_basket(), USDC, WETH, USDC, SEQUENCER_FEED);
        _enterExact(holder, 1_000e6);
        bytes memory nested = abi.encodeCall(ProtectorV2.performCallbackActions, (new ProtocolAction[](0)));

        vm.startPrank(outsider);
        vm.expectRevert(bytes("E_66"));
        protector.onMorphoFlashLoan(0, nested);
        vm.expectRevert(bytes("E_71"));
        protector.executeOperation(new address[](0), new uint256[](0), new uint256[](0), outsider, nested);
        vm.expectRevert(bytes("E_66"));
        protector.executeOperation(new address[](0), new uint256[](0), new uint256[](0), address(protector), nested);
        vm.expectRevert(bytes("E_68"));
        protector.performCallbackActions(new ProtocolAction[](0));
        vm.stopPrank();
    }

    function test_Maintenance_ThreePartyCallRunsInSignedBatch() external {
        (maintenanceReaderProd maintenance, uint8 maintenanceIndex) = _maintenanceProtector();
        bytes memory entry = _allowEMode(maintenance, AAVE_POOL);
        assertEq(ICoreAavePoolEMode(AAVE_POOL).getUserEMode(address(protector)), 0, "outside e-mode");
        int256 nav = protector.getMainTokenTotalBalance();

        _emergency(_maintenanceBatch(maintenanceIndex, entry, true));

        assertEq(ICoreAavePoolEMode(AAVE_POOL).getUserEMode(address(protector)), STABLECOIN_EMODE, "call executed");
        assertEq(
            protector.reader_data(IProtocolReaderV2(address(maintenance)), MAINTENANCE_SLOT).length, 0, "hash removed"
        );
        assertEq(protector.getMainTokenTotalBalance(), nav, "NAV readable and unchanged after the maintenance call");
        _assertNavExact("after maintenance");
    }

    function test_Maintenance_RegularBatchHitsCanary() external {
        (maintenanceReaderProd maintenance, uint8 maintenanceIndex) = _maintenanceProtector();
        bytes memory entry = _allowEMode(maintenance, AAVE_POOL);
        ProtocolAction[] memory actions = _maintenanceBatch(maintenanceIndex, entry, true);

        vm.expectRevert(bytes(""));
        _batch(actions);
        assertEq(ICoreAavePoolEMode(AAVE_POOL).getUserEMode(address(protector)), 0, "nothing executed");
    }

    function test_Maintenance_EntryRewrittenAfterSigningIsRefused() external {
        (maintenanceReaderProd maintenance, uint8 maintenanceIndex) = _maintenanceProtector();
        bytes memory entry = _allowEMode(maintenance, AAVE_POOL);
        ProtocolAction[] memory actions = _maintenanceBatch(maintenanceIndex, entry, true);
        bytes memory signature =
            _platformSignature(keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions)));

        _allowEMode(maintenance, outsider);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);
    }

    /// @notice Owner decision 17: a forgotten removal of the commitment stops NAV until an emergency removal.
    function test_Maintenance_ForgottenCommitmentStopsNavUntilRemoved() external {
        (maintenanceReaderProd maintenance, uint8 maintenanceIndex) = _maintenanceProtector();
        bytes memory entry = _allowEMode(maintenance, AAVE_POOL);
        _emergency(_maintenanceBatch(maintenanceIndex, entry, false));
        assertEq(ICoreAavePoolEMode(AAVE_POOL).getUserEMode(address(protector)), STABLECOIN_EMODE, "call executed");

        vm.expectRevert(bytes(""));
        protector.getMainTokenTotalBalance();
        _waitLock();
        vm.expectRevert(bytes(""));
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(POINTS_SCALE / 10, holder);

        ProtocolAction[] memory removal = new ProtocolAction[](1);
        removal[0] = _activate(maintenanceIndex, MAINTENANCE_SLOT, "");
        _emergency(removal);
        _assertNavExact("NAV back after the emergency removal");
    }

    function test_Maintenance_MaintainerAsPilotDisablesTheReader() external {
        (maintenanceReaderProd maintenance, uint8 maintenanceIndex) = _maintenanceProtector();
        bytes memory entry = _allowEMode(maintenance, AAVE_POOL);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector)))
            .setReplacementHash(keccak256(abi.encode(maintainer, bytes32(0))));
        vm.prank(PLATFORM);
        ProtectorExtension(payable(address(protector))).replaceCounterpart(maintainer, bytes32(0));
        assertEq(protector.pilot(), maintainer, "the maintainer became the pilot");

        ProtocolAction[] memory actions = _maintenanceBatch(maintenanceIndex, entry, true);
        bytes memory signature =
            _platformSignature(keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions)));
        vm.expectRevert(bytes("Maintainer is pilot or platform"));
        vm.prank(maintainer);
        protector.performMultipleActions(actions, signature);
    }

    /// @notice Development wrapper (not in production, owner decision 43) in front of ProdReader1: actions and
    ///         balances are those of ProdReader1, slot data lives under the wrapper and survives a new implementation.
    function test_MaintenanceDev_ForwardsToProdReader1() external {
        maintenanceReaderDev dev = new maintenanceReaderDev(maintainer, true);
        vm.prank(maintainer);
        dev.changeReaderImplementation(IProtocolReaderV2(address(reader)));
        Config memory config = _config(_basket(), USDC, WETH, USDC, SEQUENCER_FEED);
        address[] memory readers = new address[](1);
        readers[0] = address(dev);
        _setReaders(config, readers, address(0));
        _deploy(config);
        _enterExact(holder, 1_000_000e6);

        aaveOn = true;
        bytes memory supply = abi.encodeWithSignature(
            "supply(address,uint256,address,uint16)", USDC, 900_000e6, address(protector), uint16(0)
        );
        ProtocolAction[] memory open = new ProtocolAction[](2);
        open[0] = _activate(0, AAVE_INDEX, hex"00");
        open[1] = _action(0, AAVE_INDEX, supply, USDC, 900_000e6);
        _batch(open);
        _assertNavExact("Aave through the development wrapper");
        assertEq(
            uint256(bytes32(protector.reader_data(IProtocolReaderV2(address(dev)), type(uint8).max)))
                & (1 << AAVE_INDEX),
            1 << AAVE_INDEX,
            "the slot lives under the wrapper"
        );

        _deployProductionReader();
        vm.prank(maintainer);
        dev.changeReaderImplementation(IProtocolReaderV2(address(reader)));
        _assertNavExact("same NAV after a new implementation");
        bytes memory withdraw =
            abi.encodeWithSignature("withdraw(address,uint256,address)", USDC, type(uint256).max, address(protector));
        _run(_action(0, AAVE_INDEX, withdraw, address(0), 0));
        _exitExact(holder, POINTS_SCALE);
    }

    /// @notice Development wrapper without an implementation: its tables answer the action checks without a
    ///         commitment, and its balance read reverts, so a slot of it can only be used in an emergency batch.
    function test_MaintenanceDev_TableModeWorksOnlyInEmergency() external {
        maintenanceReaderDev dev = new maintenanceReaderDev(maintainer, true);
        Config memory config = _config(_basket(), USDC, WETH, USDC, SEQUENCER_FEED);
        address[] memory readers = new address[](2);
        readers[0] = address(reader);
        readers[1] = address(dev);
        _setReaders(config, readers, address(0));
        _deploy(config);
        uint8 devIndex = _readerIndex(address(dev));
        _fundAndSupply();
        uint8[] memory slots = new uint8[](1);
        bytes4[] memory selectors = new bytes4[](1);
        ActionType[] memory types = new ActionType[](1);
        address[] memory callees = new address[](1);
        slots[0] = MAINTENANCE_SLOT;
        selectors[0] = SET_USER_EMODE;
        types[0] = ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE;
        callees[0] = AAVE_POOL;
        vm.prank(maintainer);
        dev.changeDataBySelector(slots, selectors, types, callees, callees);

        ProtocolAction[] memory actions = new ProtocolAction[](3);
        actions[0] = _activate(devIndex, MAINTENANCE_SLOT, hex"00");
        actions[1] = _action(
            devIndex, MAINTENANCE_SLOT, abi.encodeWithSelector(SET_USER_EMODE, STABLECOIN_EMODE), address(0), 0
        );
        actions[2] = _activate(devIndex, MAINTENANCE_SLOT, "");
        vm.expectRevert(bytes("Not implemented"));
        _batch(actions);

        _emergency(actions);
        assertEq(ICoreAavePoolEMode(AAVE_POOL).getUserEMode(address(protector)), STABLECOIN_EMODE, "call executed");
        _assertNavExact("NAV readable once the wrapper slot is removed");
    }
}
