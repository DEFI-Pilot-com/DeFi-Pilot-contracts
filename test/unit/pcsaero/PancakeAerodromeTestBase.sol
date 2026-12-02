// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {
    ActionType,
    Config,
    ProtectorV2,
    ProtectorExtension,
    ProtocolAction,
    TokenConfig
} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {
    INonfungiblePositionManager as IUniswapV3Npm
} from "../../../src/interfaces/uniswap/INonfungiblePositionManager.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {AuxRateReader} from "../../../src/protocolReaders/AuxRateReader.sol";
import {MockProtectorTestBase, MainTokenKind, ProtectorParams} from "../../helpers/MockProtectorTestBase.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";

/// @notice Stand of the Pancake and Aerodrome position libraries: a USDC-main Protector on mock tokens (WETH, USDC,
///         WBTC that the strategy never holds, and the farm reward token), with ProdReader1 wired to mock protocol
///         contracts and a real AuxRateReader holding one aux token (index 0). Each test contract deploys its protocol
///         mocks and its ProdReader1.
abstract contract PancakeAerodromeTestBase is MockProtectorTestBase {
    uint8 internal constant AUX_INDEX = 0;
    uint256 internal constant USDC_BALANCE = 100_000e6;
    int24 internal constant MIN_TICK = -887272;
    int24 internal constant MAX_TICK = 887272;
    uint160 internal constant MIN_SQRT_RATIO = 4295128739;
    uint160 internal constant MAX_SQRT_RATIO = 1461446703485210103287273052203988822378723970342;
    uint256 internal constant TOKEN_ID = 7;
    uint256 internal constant OTHER_TOKEN_ID = 8;
    uint128 internal constant LIQUIDITY = 1e15;

    address internal ADMIN = makeAddr("admin");
    address internal OUTSIDER = makeAddr("outsider");
    address internal JUNK_LOW = address(0x1000);
    address internal JUNK_HIGH = address(type(uint160).max - 0x1000);

    MockToken internal wbtc;
    MockPriceFeed internal wbtcFeed;
    MockToken internal reward;
    MockPriceFeed internal rewardFeed;
    MockToken internal auxToken;
    MockPriceFeed internal auxFeed;

    ProdReader1 internal reader;
    AuxRateReader internal auxReader;
    uint8 internal readerIndex;
    uint8 internal auxReaderIndex;
    address internal token0;
    address internal token1;
    int24 internal fairTick;

    function setUp() public virtual {
        vm.warp(100 days);
        PILOT = vm.addr(PILOT_PRIVATE_KEY);
        PLATFORM = vm.addr(PLATFORM_PRIVATE_KEY);

        weth = new MockToken("Wrapped Ether", "WETH", 18, false);
        wethFeed = new MockPriceFeed(3000e8, 8);
        usdc = new MockToken("USD Coin", "USDC", 6, false);
        usdcFeed = new MockPriceFeed(1e8, 8);
        wbtc = new MockToken("Wrapped BTC", "WBTC", 8, false);
        wbtcFeed = new MockPriceFeed(60000e8, 8);
        reward = new MockToken("Reward", "RWD", 18, false);
        rewardFeed = new MockPriceFeed(2e8, 8);
        auxToken = new MockToken("Aux", "AUX", 18, false);
        auxFeed = new MockPriceFeed(5e8, 8);
        mainToken = usdc;
        mainTokenFeed = usdcFeed;
        (token0, token1) = _sorted(address(weth), address(usdc));
        // tick of the oracle price: 3000 USDC per WETH, 6 and 18 decimals
        fairTick = token0 == address(weth) ? -196257 : int24(196256);

        _deployProtocol();
        reader = _newReader();
        auxReader = new AuxRateReader(ADMIN);
        AuxRateReader.AuxFeed[] memory feeds = new AuxRateReader.AuxFeed[](1);
        feeds[0] =
            AuxRateReader.AuxFeed({feed: IChainlinkAggregator(address(auxFeed)), heartbeat_minutes: type(uint16).max});
        vm.prank(ADMIN);
        auxReader.addAuxToken(IERC20Extended(address(auxToken)), false, 18, true, 0.01e18, 1_000e18, feeds);

        protector = _newProtector(reader);
        usdc.mint(address(protector), USDC_BALANCE);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _auxSlotAction(hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function _deployProtocol() internal virtual;

    function _newReader() internal virtual returns (ProdReader1);

    function _newProtector(ProdReader1 protocolReader) internal returns (ProtectorV2 newProtector) {
        bool readerFirst = address(protocolReader) < address(auxReader);
        readerIndex = readerFirst ? 0 : 1;
        auxReaderIndex = readerFirst ? 1 : 0;

        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](2);
        readers[readerIndex] = IProtocolReaderV2(address(protocolReader));
        readers[auxReaderIndex] = IProtocolReaderV2(address(auxReader));
        bytes32[] memory permissions = new bytes32[](2);
        permissions[0] = bytes32(type(uint256).max);
        permissions[1] = bytes32(type(uint256).max);

        ProtectorParams memory params;
        params.main_token_kind = MainTokenKind.USDC;
        params.hwm_fee_proportion = 5_000;
        params.max_mt_total_tvl = type(uint256).max;
        Config memory config = _buildConfig(params, readers, permissions);
        config.tokens = _sortedTokenConfigs();
        config.aux_reader_index = auxReaderIndex + 1;
        config.action_lock_seconds = 1;

        newProtector = new ProtectorV2(config);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(newProtector))).toggleActiveState("");
    }

    function _sortedTokenConfigs() internal view returns (TokenConfig[] memory tokenConfigs) {
        tokenConfigs = new TokenConfig[](4);
        tokenConfigs[0] = _buildTokenConfig(weth, wethFeed);
        tokenConfigs[1] = _buildTokenConfig(usdc, usdcFeed);
        tokenConfigs[2] = _buildTokenConfig(wbtc, wbtcFeed);
        tokenConfigs[3] = _buildTokenConfig(reward, rewardFeed);
        for (uint256 i = 1; i < 4; i++) {
            for (uint256 j = i; j > 0 && address(tokenConfigs[j].token) < address(tokenConfigs[j - 1].token); j--) {
                TokenConfig memory swappedConfig = tokenConfigs[j];
                tokenConfigs[j] = tokenConfigs[j - 1];
                tokenConfigs[j - 1] = swappedConfig;
            }
        }
    }

    function _sorted(address tokenA, address tokenB) internal pure returns (address, address) {
        return tokenA < tokenB ? (tokenA, tokenB) : (tokenB, tokenA);
    }

    function _slotAction(uint8 contractIndex, bytes memory data) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: readerIndex,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(contractIndex), data),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _auxSlotAction(bytes memory data) internal view returns (ProtocolAction memory action) {
        action = _slotAction(AUX_INDEX, data);
        action.reader_index = auxReaderIndex;
    }

    function _bind(uint8 contractIndex, bytes memory data) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _slotAction(contractIndex, data);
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

    function _classify(uint8 contractIndex, bytes memory data)
        internal
        view
        returns (ActionType actionType, address callee, address approvalReceiver)
    {
        (actionType, callee, approvalReceiver) = reader.getActionTypeBySelector(protector, contractIndex, bytes4(data));
        if (actionType == ActionType.CALLDATA_VERIFICATION_NEEDED) {
            (actionType, callee, approvalReceiver) = reader.getActionTypeByCalldata(protector, contractIndex, data);
        }
    }

    function _assertNotAllowed(uint8 contractIndex, bytes memory data) internal view {
        (ActionType actionType, address callee, address approvalReceiver) = _classify(contractIndex, data);
        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), "action allowed");
        assertEq(callee, address(0), "callee of a refused action");
        assertEq(approvalReceiver, address(0), "approval receiver of a refused action");
    }

    function _assertAllowed(uint8 contractIndex, bytes memory data, ActionType expectedType, address expectedCallee)
        internal
        view
    {
        (ActionType actionType, address callee, address approvalReceiver) = _classify(contractIndex, data);
        assertEq(uint8(actionType), uint8(expectedType), "action type");
        assertEq(callee, expectedCallee, "callee");
        assertEq(approvalReceiver, expectedCallee, "approval receiver");
    }

    function _reported(uint8 contractIndex, address token) internal view returns (uint256 amount) {
        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << contractIndex));
        for (uint256 i; i < tokens.length; i++) {
            assertFalse(isDebt[i], "position reported as debt");
            if (address(tokens[i]) == token) amount += amounts[i];
        }
    }

    function _reportedCount(uint8 contractIndex) internal view returns (uint256) {
        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, bytes32(uint256(1) << contractIndex));
        return tokens.length;
    }

    function _usdValue(MockToken token, MockPriceFeed feed, uint256 amount) internal view returns (uint256) {
        return amount * uint256(feed.answer()) * 1e18 / 10 ** (token.decimals() + 8);
    }

    function _staleFeed(MockPriceFeed feed) internal {
        vm.mockCall(
            address(feed),
            abi.encodeWithSelector(IChainlinkAggregator.latestRoundData.selector),
            abi.encode(uint80(1), feed.answer(), block.timestamp - 60 days, block.timestamp - 60 days, uint80(1))
        );
    }

    /// @dev Pancake and Slipstream position managers are Uniswap V3 forks with the same increase, decrease and collect.
    function _increaseCall(uint256 tokenId) internal view returns (bytes memory) {
        return abi.encodeCall(
            IUniswapV3Npm.increaseLiquidity,
            (IUniswapV3Npm.IncreaseLiquidityParams(tokenId, 1e18, 3000e6, 0, 0, block.timestamp))
        );
    }

    function _decreaseCall(uint256 tokenId) internal view returns (bytes memory) {
        return abi.encodeCall(
            IUniswapV3Npm.decreaseLiquidity,
            (IUniswapV3Npm.DecreaseLiquidityParams(tokenId, LIQUIDITY, 0, 0, block.timestamp))
        );
    }

    function _collectCall(uint256 tokenId, address recipient) internal pure returns (bytes memory) {
        return abi.encodeCall(
            IUniswapV3Npm.collect,
            (IUniswapV3Npm.CollectParams(tokenId, recipient, type(uint128).max, type(uint128).max))
        );
    }
}
