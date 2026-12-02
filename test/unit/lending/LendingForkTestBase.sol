// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, Config, ProtectorV2, ProtectorExtension, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {AuxRateReader} from "../../../src/protocolReaders/AuxRateReader.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

/// @notice Arbitrum fork at a pinned block: ProtectorV2 with WETH main token and the WETH/USDC basket, ProdReader1
///         with the Aave V3 and Compound III addresses of ProtocolAddressesConfig, and an AuxRateReader listing USDT
///         (aux 0), WBTC (aux 1) and a token without any Aave reserve or Comet market (aux 2, left inactive).
abstract contract LendingForkTestBase is ProtectorTestBase {
    uint256 internal constant FORK_BLOCK = 518_500_000;

    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant USDT = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;
    address internal constant WBTC = 0x2f2a2543B76A4166549F7aaB2e75Bef0aefC5B0f;
    address internal constant ARB = 0x912CE59144191C1204E64559FE8253a0e49E6548;
    address internal constant DAI = 0xDA10009cBd5D07dd0CeCc66161FC93D7c9000da1;

    address internal constant USDT_USD_FEED = 0x3f3f5dF88dC9F13eac63DF89EC16ef6e7E25DdE7;
    address internal constant WBTC_USD_FEED = 0xd0C7101eACbB49F3deCcCc166d238410D6D46d57;

    uint8 internal constant USDT_AUX_INDEX = 0;
    uint8 internal constant WBTC_AUX_INDEX = 1;
    uint8 internal constant NO_MARKET_AUX_INDEX = 2;

    uint256 internal constant PLATFORM_PRIVATE_KEY = uint256(keccak256(abi.encodePacked("platform")));

    address internal AAVE_POOL = ProtocolAddressesConfig.getArbitrumMainnetConfig().aavePool;
    address internal AAVE_DATA_PROVIDER = ProtocolAddressesConfig.getArbitrumMainnetConfig().aaveDataProvider;
    address internal COMPOUND_CONFIGURATOR = ProtocolAddressesConfig.getArbitrumMainnetConfig().compoundConfigurator;

    address internal ADMIN = makeAddr("aux admin");
    address internal STRANGER = makeAddr("stranger");

    ProdReader1 internal reader;
    AuxRateReader internal auxReader;
    MockToken internal noMarketToken;
    uint8 internal readerIndex;
    uint8 internal auxReaderIndex;

    function setUp() public virtual {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"), FORK_BLOCK);

        reader = _deployReader(AAVE_DATA_PROVIDER, AAVE_POOL, COMPOUND_CONFIGURATOR);

        auxReader = new AuxRateReader(ADMIN);
        noMarketToken = new MockToken("No Market", "NOMKT", 18, false);
        vm.startPrank(ADMIN);
        auxReader.addAuxToken(IERC20Extended(USDT), false, 6, true, 0.9e18, 1.1e18, _feeds(USDT_USD_FEED));
        auxReader.addAuxToken(IERC20Extended(WBTC), false, 8, true, 10_000e18, 1_000_000e18, _feeds(WBTC_USD_FEED));
        auxReader.addAuxToken(
            IERC20Extended(address(noMarketToken)),
            false,
            18,
            true,
            0.5e18,
            2e18,
            _feeds(address(new MockPriceFeed(1e8, 8)))
        );
        vm.stopPrank();

        bool readerFirst = address(reader) < address(auxReader);
        readerIndex = readerFirst ? 0 : 1;
        auxReaderIndex = readerFirst ? 1 : 0;

        Config memory config = DeploymentConfigV2.getArbitrumMainnetConfig();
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

        address holder = makeAddr("holder");
        deal(WETH, holder, 10 ether);
        vm.prank(holder);
        IERC20Extended(WETH).approve(address(protector), 10 ether);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(10 ether, holder, new bytes(0));
        deal(USDC, address(protector), 20_000e6);

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activate(auxReaderIndex, USDT_AUX_INDEX, hex"00");
        actions[1] = _activate(auxReaderIndex, WBTC_AUX_INDEX, hex"00");
        _perform(actions);
    }

    function _deployReader(address aaveDataProvider, address aavePool, address compoundConfigurator)
        internal
        returns (ProdReader1)
    {
        return new ProdReader1(
            aaveDataProvider,
            aavePool,
            address(0),
            address(0),
            WETH,
            compoundConfigurator,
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
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0)
        );
    }

    function _feeds(address feed) internal pure returns (AuxRateReader.AuxFeed[] memory feeds) {
        feeds = new AuxRateReader.AuxFeed[](1);
        feeds[0] = AuxRateReader.AuxFeed({feed: IChainlinkAggregator(feed), heartbeat_minutes: type(uint16).max});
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
    function _action(uint8 contract_index, address approvedToken, uint256 approvedAmount, bytes memory data)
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

    function _perform(ProtocolAction memory action) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = action;
        _perform(actions);
    }

    function _perform(ProtocolAction[] memory actions) internal {
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function _performEmergency(ProtocolAction[] memory actions) internal {
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY,
            protector,
            keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions))
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);
    }

    /// @dev Sum of the reader's getTokenBalances entries for the token with the given debt flag.
    function _reported(address token, bool isDebt) internal view returns (uint256 amount) {
        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory debts) =
            reader.getTokenBalances(protector, bytes32(protector.reader_data(reader, type(uint8).max)));
        for (uint256 i; i < tokens.length; i++) {
            if (address(tokens[i]) == token && debts[i] == isDebt) amount += amounts[i];
        }
    }

    /// @dev Revert data of a protocol failure re-raised by the Protector as revert(string(result)).
    function _reraised(bytes memory protocolRevertData) internal pure returns (bytes memory) {
        return abi.encodeWithSignature("Error(string)", string(protocolRevertData));
    }

    function _assertAllowed(uint8 contractIndex, bytes memory data, address protocol) internal view {
        (ActionType actionType, address callee, address payee) =
            reader.getActionTypeByCalldata(protector, contractIndex, data);
        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING), "call allowed");
        assertEq(callee, protocol, "callee is the protocol of the slot");
        assertEq(payee, protocol, "approval goes to the protocol of the slot");
    }

    function _assertRefused(uint8 contractIndex, bytes memory data) internal view {
        (ActionType actionType, address callee, address payee) =
            reader.getActionTypeByCalldata(protector, contractIndex, data);
        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), "call refused");
        assertEq(callee, address(0), "no callee");
        assertEq(payee, address(0), "no approval receiver");
    }
}
