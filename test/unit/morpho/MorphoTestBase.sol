// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtectorV2, ProtectorExtension, ProtocolAction, Config} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {AuxRateReader} from "../../../src/protocolReaders/AuxRateReader.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {MockProtectorTestBase, ProtectorParams, MainTokenKind} from "../../helpers/MockProtectorTestBase.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";

abstract contract MorphoTestBase is MockProtectorTestBase {
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant WSTETH = 0x5979D7b546E38E414F7E9822514be443A4800529;
    address internal constant USDT = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;

    uint256 internal constant FORK_BLOCK = 518_500_000;

    uint8 internal constant MORPHO_FLASH_LOAN_INDEX = 6;
    uint8 internal constant MORPHO_MARKET_INDEX = 29;
    uint8 internal constant MORPHO_MARKET_LAST_INDEX = 44;
    uint8 internal constant MORPHO_EARN_INDEX = 45;
    uint8 internal constant MORPHO_EARN_LAST_INDEX = 60;
    uint8 internal constant WSTETH_AUX_INDEX = 0;
    uint8 internal constant USDT_AUX_INDEX = 1;

    address internal ADMIN = makeAddr("admin");
    address internal OUTSIDER = makeAddr("outsider");

    ProdReader1 internal reader;
    AuxRateReader internal auxReader;
    uint8 internal readerIndex;
    uint8 internal auxReaderIndex;

    /// @dev Arbitrum stand on mocks: USDC main token, WETH in the basket, wstETH and USDT listed in the aux reader
    ///      but not active.
    function _deployMockStand(address morphoMarket, address vaultV2Factory) internal {
        vm.chainId(42161);
        weth = _etchToken(WETH, "Wrapped Ether", "WETH", 18);
        usdc = _etchToken(USDC, "USD Coin", "USDC", 6);
        _etchToken(WSTETH, "Wrapped liquid staked Ether", "wstETH", 18);
        _etchToken(USDT, "Tether USD", "USDT", 6);
        wethFeed = new MockPriceFeed(3000e8, 8);
        usdcFeed = new MockPriceFeed(1e8, 8);
        mainToken = usdc;
        mainTokenFeed = usdcFeed;
        reader = _deployReader(morphoMarket, vaultV2Factory);

        auxReader = new AuxRateReader(ADMIN);
        AuxRateReader.AuxFeed[] memory wstethFeeds = new AuxRateReader.AuxFeed[](1);
        wstethFeeds[0] = AuxRateReader.AuxFeed({
            feed: IChainlinkAggregator(address(new MockPriceFeed(3600e8, 8))), heartbeat_minutes: type(uint16).max
        });
        AuxRateReader.AuxFeed[] memory usdtFeeds = new AuxRateReader.AuxFeed[](1);
        usdtFeeds[0] = AuxRateReader.AuxFeed({
            feed: IChainlinkAggregator(address(new MockPriceFeed(1e8, 8))), heartbeat_minutes: type(uint16).max
        });
        vm.startPrank(ADMIN);
        auxReader.addAuxToken(IERC20Extended(WSTETH), false, 18, true, 1_000e18, 10_000e18, wstethFeeds);
        auxReader.addAuxToken(IERC20Extended(USDT), false, 6, true, 0.5e18, 2e18, usdtFeeds);
        vm.stopPrank();

        bool readerFirst = address(reader) < address(auxReader);
        readerIndex = readerFirst ? 0 : 1;
        auxReaderIndex = readerFirst ? 1 : 0;
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](2);
        readers[readerIndex] = IProtocolReaderV2(address(reader));
        readers[auxReaderIndex] = IProtocolReaderV2(address(auxReader));
        bytes32[] memory permissions = new bytes32[](2);
        permissions[0] = bytes32(type(uint256).max);
        permissions[1] = bytes32(type(uint256).max);

        ProtectorParams memory params;
        params.main_token_kind = MainTokenKind.USDC;
        params.max_mt_total_tvl = type(uint128).max;
        Config memory config = _buildConfig(params, readers, permissions);
        config.aux_reader_index = auxReaderIndex + 1;
        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");
    }

    /// @dev Arbitrum fork at FORK_BLOCK with the deployment config and the reader on the live Morpho contracts.
    function _deployForkStand() internal {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"), FORK_BLOCK);
        ProtocolAddressesConfig.Dev1ReaderConfig memory addresses = ProtocolAddressesConfig.getArbitrumMainnetConfig();
        reader = _deployReader(addresses.morphoMarket, addresses.morphoVaultV2Factory);

        Config memory config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);
    }

    function _deployReader(address morphoMarket, address vaultV2Factory) internal returns (ProdReader1) {
        return new ProdReader1(
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            morphoMarket,
            vaultV2Factory,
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

    function _etchToken(address at, string memory name, string memory symbol, uint8 decimals)
        internal
        returns (MockToken)
    {
        vm.etch(at, address(new MockToken(name, symbol, decimals, false)).code);
        return MockToken(at);
    }

    function _activate(uint8 contractIndex, bytes memory readerData) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(contractIndex, readerData);
        actions[0].reader_index = readerIndex;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
    }

    function _setAuxActive(uint8 auxIndex, bool active) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(auxIndex, active ? bytes(hex"00") : bytes(""));
        actions[0].reader_index = auxReaderIndex;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
    }

    function _protocolAction(uint8 contractIndex, address approvedToken, uint256 approvedAmount, bytes memory data)
        internal
        view
        returns (ProtocolAction memory action)
    {
        bool approves = approvedToken != address(0);
        action = ProtocolAction({
            reader_index: readerIndex,
            contract_index: contractIndex,
            approved_tokens: new IERC20Extended[](approves ? 1 : 0),
            approved_amounts: new uint256[](approves ? 1 : 0),
            donation_mt_amount: 0,
            native_value: 0,
            data: data,
            relative_amount_slot_indexes: new bytes(0)
        });
        if (approves) {
            action.approved_tokens[0] = IERC20Extended(approvedToken);
            action.approved_amounts[0] = approvedAmount;
        }
    }

    /// @dev The Protector stores only payloads the reader accepted, so a malformed slot exists only as a mocked read.
    function _mockReaderData(uint8 contractIndex, bytes memory readerData) internal {
        vm.mockCall(
            address(protector),
            abi.encodeCall(protector.reader_data, (IProtocolReaderV2(address(reader)), contractIndex)),
            abi.encode(readerData)
        );
    }

    function _readerFlags() internal view returns (bytes32) {
        return bytes32(protector.reader_data(IProtocolReaderV2(address(reader)), type(uint8).max));
    }

    function _reported(address token) internal view returns (uint256 assetAmount, uint256 debtAmount) {
        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, _readerFlags());
        for (uint256 i; i < tokens.length; i++) {
            if (address(tokens[i]) != token) continue;
            if (isDebt[i]) debtAmount += amounts[i];
            else assetAmount += amounts[i];
        }
    }

    function _assertNotAllowed(ActionType actionType, address callee, address receiver) internal pure {
        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, address(0));
        assertEq(receiver, address(0));
    }
}
