// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {TickMath as V4TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {
    ActionType,
    Config,
    ProtectorV2,
    ProtectorExtension,
    ProtocolAction,
    TokenConfig
} from "../../../src/ProtectorV2.sol";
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

/// @notice Arbitrum fork at a pinned block: ProtectorV2 with WETH main token and the WBTC/WETH/USDC basket,
///         ProdReader1 with the Uniswap V2, V3 and V4 addresses of ProtocolAddressesConfig, and an AuxRateReader
///         listing a mock AUX token at 2 USD (aux 0, active). The protector holds 10 WETH of a holder and 30 000 USDC,
///         no WBTC; the WBTC feed keeps its real one-day heartbeat, the other feeds never go stale.
abstract contract DexForkTestBase is ProtectorTestBase {
    uint256 internal constant FORK_BLOCK = 518_500_000;

    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant WBTC = 0x2f2a2543B76A4166549F7aaB2e75Bef0aefC5B0f;
    address internal constant ARB = 0x912CE59144191C1204E64559FE8253a0e49E6548;

    address internal constant WETH_USD_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant USDC_USD_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant WBTC_USD_FEED = 0xd0C7101eACbB49F3deCcCc166d238410D6D46d57;
    uint16 internal constant WBTC_HEARTBEAT_MINUTES = 1 days / 60;

    uint8 internal constant UNISWAP_V2_SLOT = 61;
    uint8 internal constant UNISWAP_V3_SLOT = 77;
    uint8 internal constant UNISWAP_V4_SLOT = 109;
    uint8 internal constant AUX_INDEX = 0;
    int256 internal constant AUX_USD_PRICE = 2e8;

    uint256 internal constant PLATFORM_PRIVATE_KEY = uint256(keccak256(abi.encodePacked("platform")));

    address internal PERMIT2 = ProtocolAddressesConfig.getArbitrumMainnetConfig().permit2;
    address internal UNISWAP_V2_FACTORY = ProtocolAddressesConfig.getArbitrumMainnetConfig().uniswapV2Factory;
    address internal UNISWAP_V2_ROUTER02 = ProtocolAddressesConfig.getArbitrumMainnetConfig().uniswapV2Router02;
    address internal UNISWAP_V3_NFPM =
        ProtocolAddressesConfig.getArbitrumMainnetConfig().uniswapV3NonfungiblePositionManager;
    address internal UNISWAP_V4_POSITION_MANAGER =
        ProtocolAddressesConfig.getArbitrumMainnetConfig().uniswapV4PositionManager;
    address internal UNISWAP_V4_POOL_MANAGER = ProtocolAddressesConfig.getArbitrumMainnetConfig().uniswapV4PoolManager;

    address internal ADMIN = makeAddr("aux admin");
    address internal MINTER = makeAddr("minter");
    address internal OUTSIDER = makeAddr("outsider");

    ProdReader1 internal reader;
    ProdReader1 internal bareReader;
    AuxRateReader internal auxReader;
    MockToken internal auxToken;
    MockPriceFeed internal auxFeed;
    uint8 internal readerIndex;
    uint8 internal auxReaderIndex;

    function setUp() public virtual {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"), FORK_BLOCK);

        reader = new ProdReader1(
            address(0),
            address(0),
            address(0),
            PERMIT2,
            WETH,
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            UNISWAP_V2_FACTORY,
            UNISWAP_V2_ROUTER02,
            UNISWAP_V3_NFPM,
            UNISWAP_V4_POSITION_MANAGER,
            UNISWAP_V4_POOL_MANAGER,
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
        bareReader = new ProdReader1(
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
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0)
        );

        // salted above USDC and WETH, so AUX is token1 in its pairs with them
        bytes32 auxInitCodeHash =
            keccak256(abi.encodePacked(type(MockToken).creationCode, abi.encode("Aux Token", "AUX", uint8(18), false)));
        uint256 salt;
        while (computeCreate2Address(bytes32(salt), auxInitCodeHash, address(this)) < USDC) salt++;
        auxToken = new MockToken{salt: bytes32(salt)}("Aux Token", "AUX", 18, false);
        auxFeed = new MockPriceFeed(AUX_USD_PRICE, 8);
        AuxRateReader.AuxFeed[] memory auxFeeds = new AuxRateReader.AuxFeed[](1);
        auxFeeds[0] = AuxRateReader.AuxFeed({feed: IChainlinkAggregator(address(auxFeed)), heartbeat_minutes: 1440});
        auxReader = new AuxRateReader(ADMIN);
        vm.prank(ADMIN);
        auxReader.addAuxToken(IERC20Extended(address(auxToken)), false, 18, true, 1e18, 4e18, auxFeeds);

        bool readerFirst = address(reader) < address(auxReader);
        readerIndex = readerFirst ? 0 : 1;
        auxReaderIndex = readerFirst ? 1 : 0;

        Config memory config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        TokenConfig[] memory tokens = new TokenConfig[](3);
        tokens[0] = TokenConfig({
            token: IERC20Extended(WBTC),
            token_decimals: 8,
            price_feed: IChainlinkAggregator(WBTC_USD_FEED),
            heartbeat_minutes: WBTC_HEARTBEAT_MINUTES,
            feed_decimals: 8,
            is_usd_denominated: true,
            is_synthetic: false
        });
        tokens[1] = config.tokens[0];
        tokens[2] = config.tokens[1];
        tokens[1].heartbeat_minutes = type(uint16).max;
        tokens[2].heartbeat_minutes = type(uint16).max;
        config.tokens = tokens;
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
        deal(USDC, address(protector), 30_000e6);

        _runBatch(_activation(auxReaderIndex, AUX_INDEX, hex"00"));
    }

    function _activation(uint8 readerIdx, uint8 slot, bytes memory data) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: readerIdx,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(slot), data),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _slotAction(uint8 slot, bytes memory data) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: readerIndex,
            contract_index: slot,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: data,
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _assertNotAllowed(uint8 slot, bytes memory data) internal view {
        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeByCalldata(protector, slot, data);
        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, address(0));
        assertEq(receiver, address(0));
    }

    function _runBatch(ProtocolAction memory action) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = action;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function _runEmergencyBatch(ProtocolAction memory action) internal {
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

    function _reportedAmount(address token) internal view returns (uint256 amount) {
        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = reader.getTokenBalances(
            protector, bytes32(protector.reader_data(IProtocolReaderV2(address(reader)), type(uint8).max))
        );
        for (uint256 i; i < tokens.length; i++) {
            assertFalse(isDebt[i], "a DEX position reported debt");
            if (address(tokens[i]) == token) amount += amounts[i];
        }
    }

    /// @dev Oracle USD price of a whole token, 8 decimals, and the token decimals.
    function _oraclePrice(address token) internal view returns (uint256 price, uint8 decimals) {
        if (token == address(auxToken)) return (uint256(AUX_USD_PRICE), 18);
        address feed = token == WETH ? WETH_USD_FEED : token == USDC ? USDC_USD_FEED : WBTC_USD_FEED;
        (, int256 answer,,,) = IChainlinkAggregator(feed).latestRoundData();
        return (uint256(answer), IERC20Extended(token).decimals());
    }

    /// @dev USD value at oracle prices, 1e8 = 1 USD.
    function _usdValue(address token, uint256 amount) internal view returns (uint256) {
        (uint256 price, uint8 decimals) = _oraclePrice(token);
        return amount * price / 10 ** decimals;
    }

    /// @dev Oracle sqrt price of token1 units per token0 unit, Q64.96, from the definition sqrt(amount1 / amount0).
    function _oracleSqrtPriceX96(address token0, address token1) internal view returns (uint160) {
        (uint256 price0, uint8 decimals0) = _oraclePrice(token0);
        (uint256 price1, uint8 decimals1) = _oraclePrice(token1);
        return uint160(Math.sqrt(Math.mulDiv(price0 * 10 ** decimals1, 1 << 192, price1 * 10 ** decimals0)));
    }

    /// @dev Amounts of a position at the oracle price with the protocol's own rounding (SqrtPriceMath, round down).
    function _expectedPrincipal(address token0, address token1, int24 lower, int24 upper, uint128 liquidity)
        internal
        view
        returns (uint256 amount0, uint256 amount1)
    {
        uint160 sqrtPrice = _oracleSqrtPriceX96(token0, token1);
        uint160 sqrtLower = V4TickMath.getSqrtPriceAtTick(lower);
        uint160 sqrtUpper = V4TickMath.getSqrtPriceAtTick(upper);
        if (sqrtPrice <= sqrtLower) {
            amount0 = SqrtPriceMath.getAmount0Delta(sqrtLower, sqrtUpper, liquidity, false);
        } else if (sqrtPrice < sqrtUpper) {
            amount0 = SqrtPriceMath.getAmount0Delta(sqrtPrice, sqrtUpper, liquidity, false);
            amount1 = SqrtPriceMath.getAmount1Delta(sqrtLower, sqrtPrice, liquidity, false);
        } else {
            amount1 = SqrtPriceMath.getAmount1Delta(sqrtLower, sqrtUpper, liquidity, false);
        }
    }
}
