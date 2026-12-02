// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, Config, ProtectorV2, ProtectorExtension, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {IEVC} from "../../../src/interfaces/euler/IEVC.sol";
import {IEVault} from "../../../src/interfaces/euler/IEVault.sol";
import {IEulerFactory} from "../../../src/interfaces/euler/IEulerFactory.sol";
import {AuxRateReader} from "../../../src/protocolReaders/AuxRateReader.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

interface IEVaultRisk {
    function EVC() external view returns (address);
    function governorAdmin() external view returns (address);
    function setHookConfig(address newHookTarget, uint32 newHookedOps) external;
    function LTVFull(address collateral) external view returns (uint16, uint16, uint16, uint48, uint32);
    function debtOf(address account) external view returns (uint256);
}

/// @notice Arbitrum fork at a pinned block: ProtectorV2 with WETH main token and the WETH/USDC basket of
///         DeploymentConfigV2, ProdReader2 with the Fluid and Euler addresses of ProtocolAddressesConfig, and an
///         AuxRateReader listing wstETH (aux 0) and USDT0 (aux 1), both active. A holder has entered with 10 WETH.
abstract contract EulerFluidForkTestBase is ProtectorTestBase {
    struct AuxListing {
        address token;
        address feed;
        bool is_usd_denominated;
        uint256 min_rate;
        uint256 max_rate;
    }

    uint256 internal constant FORK_BLOCK = 517_569_365;

    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant USDT0 = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;
    address internal constant WSTETH = 0x5979D7b546E38E414F7E9822514be443A4800529;
    address internal constant ARB = 0x912CE59144191C1204E64559FE8253a0e49E6548;

    address internal constant WSTETH_ETH_FEED = 0xb523AE262D20A936BC152e6023996e46FDC2A95D;
    address internal constant USDT_USD_FEED = 0x3f3f5dF88dC9F13eac63DF89EC16ef6e7E25DdE7;

    uint8 internal constant WSTETH_AUX_INDEX = 0;
    uint8 internal constant USDT0_AUX_INDEX = 1;

    uint256 internal constant PLATFORM_PRIVATE_KEY = uint256(keccak256(abi.encodePacked("platform")));

    ProtocolAddressesConfig.Dev1ReaderConfig internal addresses;

    address internal ADMIN = makeAddr("aux admin");
    address internal STRANGER = makeAddr("stranger");
    address internal HOLDER = makeAddr("holder");

    ProdReader2 internal reader;
    AuxRateReader internal auxReader;
    uint8 internal readerIndex;
    uint8 internal auxReaderIndex;

    function setUp() public virtual {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"), FORK_BLOCK);
        addresses = ProtocolAddressesConfig.getArbitrumMainnetConfig();

        AuxListing[] memory listings = new AuxListing[](2);
        listings[WSTETH_AUX_INDEX] = AuxListing(WSTETH, WSTETH_ETH_FEED, false, 0.5e18, 5e18);
        listings[USDT0_AUX_INDEX] = AuxListing(USDT0, USDT_USD_FEED, true, 0.9e18, 1.1e18);
        _deployStand(DeploymentConfigV2.getArbitrumMainnetConfig(), listings);
    }

    function _deployStand(Config memory config, AuxListing[] memory listings) internal {
        reader = _deployReader(
            addresses.fluidLendingResolver,
            addresses.fluidVaultResolver,
            addresses.eulerEVC,
            addresses.eulerEVaultFactory,
            addresses.eulerEarnFactory
        );

        auxReader = new AuxRateReader(ADMIN);
        for (uint256 i; i < listings.length; i++) {
            AuxRateReader.AuxFeed[] memory feeds = new AuxRateReader.AuxFeed[](1);
            feeds[0] = AuxRateReader.AuxFeed({
                feed: IChainlinkAggregator(listings[i].feed), heartbeat_minutes: type(uint16).max
            });
            uint8 decimals = IERC20Extended(listings[i].token).decimals();
            vm.prank(ADMIN);
            auxReader.addAuxToken(
                IERC20Extended(listings[i].token),
                false,
                decimals,
                listings[i].is_usd_denominated,
                listings[i].min_rate,
                listings[i].max_rate,
                feeds
            );
        }

        bool readerFirst = address(reader) < address(auxReader);
        readerIndex = readerFirst ? 0 : 1;
        auxReaderIndex = readerFirst ? 1 : 0;

        config.pilot = PILOT;
        config.platform = PLATFORM;
        for (uint256 i; i < config.tokens.length; i++) {
            config.tokens[i].heartbeat_minutes = type(uint16).max;
        }
        config.protocol_readers = new IProtocolReaderV2[](2);
        config.protocol_readers[readerIndex] = IProtocolReaderV2(address(reader));
        config.protocol_readers[auxReaderIndex] = IProtocolReaderV2(address(auxReader));
        config.contract_permissions = new bytes32[](2);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.contract_permissions[1] = bytes32(type(uint256).max);
        config.aux_reader_index = auxReaderIndex + 1;
        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);

        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState(new bytes(0));

        IERC20Extended mainToken = config.main_token;
        deal(address(mainToken), HOLDER, 10 ether);
        vm.prank(HOLDER);
        mainToken.approve(address(protector), 10 ether);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(10 ether, HOLDER, new bytes(0));

        ProtocolAction[] memory actions = new ProtocolAction[](listings.length);
        for (uint8 i; i < listings.length; i++) {
            actions[i] = _activate(auxReaderIndex, i, hex"00");
        }
        _perform(actions);
    }

    function _deployReader(
        address fluidLendingResolver,
        address fluidVaultResolver,
        address eulerEvc,
        address eulerEVaultFactory,
        address eulerEarnFactory
    ) internal returns (ProdReader2) {
        return new ProdReader2(
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            fluidLendingResolver,
            fluidVaultResolver,
            eulerEvc,
            eulerEVaultFactory,
            eulerEarnFactory,
            address(0),
            address(0),
            address(0),
            address(0)
        );
    }

    function _activate(uint8 reader_index, uint8 contract_index, bytes memory data)
        internal
        pure
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: reader_index,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(contract_index), data),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    /// @dev approvedToken zero means the action approves nothing.
    function _action(uint8 contract_index, bytes memory data, address approvedToken, uint256 approvedAmount)
        internal
        view
        returns (ProtocolAction memory action)
    {
        action.reader_index = readerIndex;
        action.contract_index = contract_index;
        action.data = data;
        action.relative_amount_slot_indexes = new bytes(0);
        action.approved_tokens = new IERC20Extended[](approvedToken == address(0) ? 0 : 1);
        action.approved_amounts = new uint256[](approvedToken == address(0) ? 0 : 1);
        if (approvedToken != address(0)) {
            action.approved_tokens[0] = IERC20Extended(approvedToken);
            action.approved_amounts[0] = approvedAmount;
        }
    }

    function _single(ProtocolAction memory action) internal pure returns (ProtocolAction[] memory actions) {
        actions = new ProtocolAction[](1);
        actions[0] = action;
    }

    function _batch(IEVC.BatchItem memory item) internal pure returns (bytes memory) {
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](1);
        items[0] = item;
        return abi.encodeCall(IEVC.batch, (items));
    }

    function _perform(ProtocolAction memory action) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = action;
        _perform(actions);
    }

    function _perform(ProtocolAction[] memory actions) internal {
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function _performEmergency(ProtocolAction memory action) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = action;
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY,
            protector,
            keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions))
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);
    }

    function _writeSlot(uint8 contract_index, bytes memory data) internal {
        _perform(_activate(readerIndex, contract_index, data));
    }

    /// @dev Makes the reader see `data` as the stored reader_data of the slot, for payloads the Protector never stores.
    function _mockSlot(uint8 contract_index, bytes memory data) internal {
        vm.mockCall(
            address(protector),
            abi.encodeWithSelector(protector.reader_data.selector, IProtocolReaderV2(address(reader)), contract_index),
            abi.encode(data)
        );
    }

    /// @dev Sum of the reader's getTokenBalances entries for the token with the given debt flag.
    function _reported(address token, bool isDebt) internal view returns (uint256 amount) {
        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory debts) =
            reader.getTokenBalances(protector, bytes32(protector.reader_data(reader, type(uint8).max)));
        for (uint256 i; i < tokens.length; i++) {
            if (address(tokens[i]) == token && debts[i] == isDebt) amount += amounts[i];
        }
    }

    function _reportedCount() internal view returns (uint256) {
        (IERC20Extended[] memory tokens,,) =
            reader.getTokenBalances(protector, bytes32(protector.reader_data(reader, type(uint8).max)));
        return tokens.length;
    }

    function _assertType(uint8 slot, bytes memory data, ActionType expected, address callee, address receiver)
        internal
        view
    {
        (ActionType actionType, address actualCallee, address actualReceiver) =
            reader.getActionTypeByCalldata(protector, slot, data);
        assertEq(uint8(actionType), uint8(expected), "action type");
        assertEq(actualCallee, callee, "callee");
        assertEq(actualReceiver, receiver, "approval receiver");
    }

    function _assertRefused(uint8 slot, bytes memory data) internal view {
        _assertType(slot, data, ActionType.NOT_ALLOWED, address(0), address(0));
    }

    function _assertGenuineVaults(address[] memory vaults, address factory, address evc) internal view {
        assertGt(vaults.length, 0, "list for an Euler chain");
        for (uint256 i; i < vaults.length; i++) {
            assertTrue(IEulerFactory(factory).isProxy(vaults[i]), "deployed by the EVault factory");
            assertEq(IEVaultRisk(vaults[i]).EVC(), evc, "bound to the configured EVC");
            assertTrue(IEVault(vaults[i]).asset() != address(0), "has an asset");
            assertTrue(IEVault(vaults[i]).dToken() != address(0), "has a debt token");
        }
    }
}
