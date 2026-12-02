// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {INonfungiblePositionManager} from "../../../src/interfaces/aerodrome/INonfungiblePositionManager.sol";
import {
    ApproxParams,
    IPActionSwapPTV3,
    LimitOrderData,
    SwapData,
    SwapType,
    TokenInput,
    TokenOutput
} from "../../../src/interfaces/pendle/IPActionSwapPTV3.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

// Protocol functions used by the independent valuation, taken from the protocols' own sources:
// github.com/aerodrome-finance/slipstream (CLPool, CLGauge), github.com/aerodrome-finance/contracts (Voter),
// github.com/pendle-finance/pendle-core-v2-public (PendleMarketV7, SYBase, PendleYieldToken, router facets).

interface ISlipstreamPool {
    function slot0() external view returns (uint160, int24, uint16, uint16, uint16, bool);
    function tickSpacing() external view returns (int24);
    function token0() external view returns (address);
    function token1() external view returns (address);
    function gauge() external view returns (address);
    function swap(address recipient, bool zeroForOne, int256 amount, uint160 sqrtPriceLimitX96, bytes calldata data)
        external
        returns (int256, int256);
}

interface ISlipstreamGauge {
    function earned(address account, uint256 tokenId) external view returns (uint256);
    function stakedContains(address depositor, uint256 tokenId) external view returns (bool);
    function withdraw(uint256 tokenId) external;
    function periodFinish() external view returns (uint256);
}

interface IAerodromeVoter {
    function emergencyCouncil() external view returns (address);
    function isAlive(address gauge) external view returns (bool);
    function killGauge(address gauge) external;
}

interface IPendleMarketView {
    function readTokens() external view returns (address sy, address pt, address yt);
    function expiry() external view returns (uint256);
    function isExpired() external view returns (bool);
}

interface IPendleSy {
    function exchangeRate() external view returns (uint256);
    function assetInfo() external view returns (uint8, address, uint8);
    function yieldToken() external view returns (address);
    function previewDeposit(address tokenIn, uint256 amountTokenToDeposit) external view returns (uint256);
    function previewRedeem(address tokenOut, uint256 amountSharesToRedeem) external view returns (uint256);
}

interface IPendleOracle {
    function getPtToSyRate(address market, uint32 duration) external view returns (uint256);
}

interface IPendleYt {
    function redeemPY(address receiver) external returns (uint256);
    function pyIndexStored() external view returns (uint256);
}

interface IPendleRouterExits {
    function swapExactPtForSy(
        address receiver,
        address market,
        uint256 exactPtIn,
        uint256 minSyOut,
        LimitOrderData calldata limit
    ) external returns (uint256 netSyOut, uint256 netSyFee);

    function redeemPyToToken(address receiver, address yt, uint256 netPyIn, TokenOutput calldata output)
        external
        returns (uint256 netTokenOut, uint256 netSyInterm);
}

/// @notice Third-party trader moving a Slipstream pool back and forth, so that positions in range earn swap fees.
contract SlipstreamTrader {
    function swap(address pool, bool zeroForOne, int256 amount) external {
        ISlipstreamPool(pool)
            .swap(
                address(this),
                zeroForOne,
                amount,
                zeroForOne ? 4295128740 : 1461446703485210103287273052203988822378723970341,
                ""
            );
    }

    function uniswapV3SwapCallback(int256 amount0, int256 amount1, bytes calldata) external {
        if (amount0 > 0) IERC20Extended(ISlipstreamPool(msg.sender).token0()).transfer(msg.sender, uint256(amount0));
        if (amount1 > 0) IERC20Extended(ISlipstreamPool(msg.sender).token1()).transfer(msg.sender, uint256(amount1));
    }
}

/// @notice Stand of the AEROPEN fork tests: a Protector over one real production reader on a pinned fork, and an
///         independent valuation of everything it holds at Chainlink prices read here, not through the Protector.
abstract contract AeroPendleForkBase is ProtectorTestBase {
    address internal mainToken;
    address internal wrappedNative;
    address[] internal basket;
    mapping(address => address) internal feedOf;
    uint256 internal blockSeconds = 2;
    /// @notice Optional second reader at READER_INDEX + 1, e.g. a maintenance reader; its address must be the higher.
    IProtocolReaderV2 internal secondReader;

    function _deployProtector(
        IProtocolReaderV2 reader,
        address main,
        address weth,
        address usdc,
        address sequencerFeed,
        address[] memory tokens,
        address[] memory feeds
    ) internal {
        mainToken = main;
        wrappedNative = weth;
        for (uint256 i; i < tokens.length; i++) {
            feedOf[tokens[i]] = feeds[i];
        }
        for (uint256 i = 1; i < tokens.length; i++) {
            for (uint256 j = i; j > 0 && tokens[j] < tokens[j - 1]; j--) {
                (tokens[j], tokens[j - 1]) = (tokens[j - 1], tokens[j]);
            }
        }
        basket = tokens;

        Config memory config;
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(main);
        config.accumulated_decrease_expiry_seconds = 1 days;
        config.accumulated_decrease_limit = 5e16;
        config.action_balance_delta_limit = 1e16;
        config.action_balance_rounding_limit = 1e15;
        config.max_mt_total_tvl = type(uint128).max;
        config.hwm_fee = 1500;
        config.hwm_fee_proportion = 5000;
        config.exit_fee = 10;
        config.regular_hwm_fee_cooldown_seconds = 30 days;
        config.tokens = new TokenConfig[](tokens.length);
        for (uint256 i; i < tokens.length; i++) {
            IChainlinkAggregator feed = IChainlinkAggregator(feedOf[tokens[i]]);
            config.tokens[i] = TokenConfig({
                token: IERC20Extended(tokens[i]),
                token_decimals: IERC20Extended(tokens[i]).decimals(),
                price_feed: feed,
                heartbeat_minutes: type(uint16).max,
                feed_decimals: feed.decimals(),
                is_usd_denominated: true,
                is_synthetic: false
            });
        }
        uint256 readerCount = address(secondReader) == address(0) ? 1 : 2;
        config.protocol_readers = new IProtocolReaderV2[](readerCount);
        config.protocol_readers[0] = reader;
        config.contract_permissions = new bytes32[](readerCount);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        if (readerCount == 2) {
            config.protocol_readers[1] = secondReader;
            config.contract_permissions[1] = bytes32(type(uint256).max);
        }
        config.sequencer_feed_address = IChainlinkAggregator(sequencerFeed);
        config.native_wrapper = IERC20Extended(weth);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(usdc);
        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);
    }

    /// @notice Main-token value of a token amount at the Chainlink prices of the token and of the main token.
    function _mtValue(address token, uint256 amount) internal view returns (uint256) {
        if (amount == 0 || token == mainToken) return amount;
        (uint256 price, uint256 scale) = _usdPrice(token);
        (uint256 mainPrice, uint256 mainScale) = _usdPrice(mainToken);
        return Math.mulDiv(amount * price, mainScale, mainPrice * scale);
    }

    function _usdPrice(address token) private view returns (uint256 price, uint256 scale) {
        IChainlinkAggregator feed = IChainlinkAggregator(feedOf[token]);
        require(address(feed) != address(0), "token has no feed in the stand");
        (, int256 answer,,,) = feed.latestRoundData();
        price = uint256(answer);
        scale = 10 ** (uint256(feed.decimals()) + IERC20Extended(token).decimals());
    }

    /// @notice Value of the basket tokens held by the Protector itself; native counts as the wrapped native token.
    function _walletValue() internal view returns (uint256 value) {
        for (uint256 i; i < basket.length; i++) {
            uint256 amount = IERC20Extended(basket[i]).balanceOf(address(protector));
            if (basket[i] == wrappedNative) amount += address(protector).balance;
            value += _mtValue(basket[i], amount);
        }
    }

    /// @notice Moves time and the block number together, as the chain does: Pendle YT caches its PY index per block.
    function _advanceTo(uint256 timestamp) internal {
        vm.roll(block.number + (timestamp - block.timestamp) / blockSeconds + 1);
        vm.warp(timestamp);
    }

    /// @notice Re-dates the latest answer of every basket feed to now, at the same price, for a step that jumps past
    ///      the stand's heartbeat (65 535 minutes).
    function _refreshFeeds() internal {
        for (uint256 i; i < basket.length; i++) {
            IChainlinkAggregator feed = IChainlinkAggregator(feedOf[basket[i]]);
            (uint80 roundId, int256 answer,,, uint80 answeredInRound) = feed.latestRoundData();
            vm.mockCall(
                address(feed),
                abi.encodeWithSelector(IChainlinkAggregator.latestRoundData.selector),
                abi.encode(roundId, answer, block.timestamp, block.timestamp, answeredInRound)
            );
        }
    }

    function _nav() internal view returns (uint256) {
        int256 nav = protector.getMainTokenTotalBalance();
        assertGe(nav, 0, "negative NAV");
        return uint256(nav);
    }

    /// @notice NAV must lie in [expected - below, expected + above].
    function _assertNav(uint256 expected, uint256 below, uint256 above, string memory step) internal view {
        uint256 nav = _nav();
        assertLe(nav, expected + above, step);
        assertGe(nav + below, expected, step);
    }

    function _run(ProtocolAction memory action) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = action;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function _call(
        uint8 slot,
        address[] memory tokens,
        uint256[] memory amounts,
        uint256 nativeValue,
        bytes memory data
    ) internal pure returns (ProtocolAction memory) {
        IERC20Extended[] memory approved = new IERC20Extended[](tokens.length);
        for (uint256 i; i < tokens.length; i++) {
            approved[i] = IERC20Extended(tokens[i]);
        }
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slot,
            approved_tokens: approved,
            approved_amounts: amounts,
            donation_mt_amount: 0,
            native_value: nativeValue,
            data: data,
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    /// @notice Main-token amount the pilot has to donate so that an action whose result is not yet visible to the
    ///         reader passes the balance check: the NAV drop of the same call made on a snapshot.
    function _donationFor(address callee, address[] memory tokens, uint256[] memory amounts, bytes memory data)
        internal
        returns (uint256 donation)
    {
        uint256 snapshot = vm.snapshotState();
        int256 navBefore = protector.getMainTokenTotalBalance();
        vm.startPrank(address(protector));
        for (uint256 i; i < tokens.length; i++) {
            IERC20Extended(tokens[i]).approve(callee, amounts[i]);
        }
        (bool ok,) = callee.call(data);
        vm.stopPrank();
        require(ok, "donation probe failed");
        int256 navAfter = protector.getMainTokenTotalBalance();
        vm.revertToState(snapshot);
        donation = navBefore > navAfter ? uint256(navBefore - navAfter) : 0;
    }

    function _unbind(uint8 slot) internal {
        _run(_activateContract(slot, new bytes(0)));
        assertEq(uint256(_getActiveContractFlags()) & (uint256(1) << slot), 0, "slot is still active");
        assertEq(protector.reader_data(protector.getProtocolReader(READER_INDEX), slot).length, 0, "slot data left");
    }

    function _pair(address a, address b) internal pure returns (address[] memory pair) {
        pair = new address[](2);
        (pair[0], pair[1]) = (a, b);
    }

    function _amounts(uint256 a, uint256 b) internal pure returns (uint256[] memory amounts) {
        amounts = new uint256[](2);
        (amounts[0], amounts[1]) = (a, b);
    }

    function _one(address a) internal pure returns (address[] memory one) {
        one = new address[](1);
        one[0] = a;
    }

    function _oneAmount(uint256 a) internal pure returns (uint256[] memory one) {
        one = new uint256[](1);
        one[0] = a;
    }

    /// @notice Revert data of performMultipleActions when the called protocol reverts: the protocol revert data is
    ///         re-raised as an Error(string) message.
    function _bubbled(bytes memory protocolRevertData) internal pure returns (bytes memory) {
        return abi.encodeWithSignature("Error(string)", string(protocolRevertData));
    }
}

/// @notice Aerodrome Slipstream stand on Base: ProdReader1 with the three configured CL generations; positions live in
///         the AerodromeLibrary slot range.
abstract contract AerodromeForkStand is AeroPendleForkBase {
    // Base tokens: WETH = the OP Stack WETH9 predeploy (= WETH9() of the Slipstream position managers); USDC and EURC =
    // Circle developers.circle.com/stablecoins/usdc-contract-addresses and eurc-contract-addresses; AERO = legacy AERO,
    // the gauge reward token, github.com/aerodrome-finance/contracts README «Deployment»; USDT and cbBTC = token1() of
    // the test pools G1_USDC_USDT_1 and G3_USDC_CBBTC_50 at the brief's block.
    // Feeds: proxyAddress in reference-data-directory.vercel.app/feeds-ethereum-mainnet-base-1.json (the data of
    // docs.chain.link): eth-usd-shared-svr-2 (its secondaryProxyAddress, the non-SVR proxy that the owner's
    // DeploymentConfigV2 also uses on Base), usdc-usd, aero-usd, cbbtc-usd, eurc-usd, usdt-usd and the
    // "L2 Sequencer Uptime Status Feed".
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address internal constant AERO = 0x940181a94A35A4569E4529A3CDfB74e38FD98631;
    address internal constant CBBTC = 0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf;
    address internal constant EURC = 0x60a3E35Cc302bFA44Cb288Bc5a4F316Fdb1adb42;
    address internal constant USDT = 0xfde4C96c8593536E31F229EA8f37b2ADa2699bb2;
    address internal constant WETH_FEED = 0x71041dddad3595F9CEd3DcCFBe3D1F4b0a16Bb70;
    address internal constant USDC_FEED = 0x7e860098F58bBFC8648a4311b374B1D669a2bc6B;
    address internal constant AERO_FEED = 0x4EC5970fC728C5f65ba413992CD5fF6FD70fcfF0;
    address internal constant CBBTC_FEED = 0x07DA0E54543a844a80ABE69c8A12F22B3aA59f9D;
    address internal constant EURC_FEED = 0xDAe398520e2B67cd3f27aeF9Cf14D93D927f8250;
    address internal constant USDT_FEED = 0xf19d560eB8d2ADf07BD6D13ed03e1D11215721F9;
    address internal constant BASE_SEQUENCER_FEED = 0xBCF85224fc0756B9Fa45aA7892530B47e10b6433;
    // Aerodrome Voter on Base, github.com/aerodrome-finance/contracts README «Deployment»
    address internal constant AERODROME_VOTER = 0x16613524e02ad97eDfeF371bC883F2F5d6C480A5;

    uint8 internal constant AERODROME_SLOT = 173;
    uint8 internal constant GENERATION_I = 0;
    uint8 internal constant GENERATION_II = 1;
    uint8 internal constant GENERATION_III = 2;

    ProdReader1 internal reader;
    SlipstreamTrader internal trader;

    function _deployAerodrome() internal {
        ProtocolAddressesConfig.Dev1ReaderConfig memory base = ProtocolAddressesConfig.getBaseMainnetConfig();
        reader = new ProdReader1(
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
            base.aerodromeNonfungiblePositionManager,
            base.aerodromeClFactory,
            base.aerodromeNonfungiblePositionManagerV2,
            base.aerodromeClFactoryV2,
            base.aerodromeNonfungiblePositionManagerV3,
            base.aerodromeClFactoryV3,
            address(0),
            address(0),
            address(0)
        );
        address[] memory tokens = new address[](6);
        address[] memory feeds = new address[](6);
        (tokens[0], feeds[0]) = (WETH, WETH_FEED);
        (tokens[1], feeds[1]) = (USDC, USDC_FEED);
        (tokens[2], feeds[2]) = (AERO, AERO_FEED);
        (tokens[3], feeds[3]) = (CBBTC, CBBTC_FEED);
        (tokens[4], feeds[4]) = (EURC, EURC_FEED);
        (tokens[5], feeds[5]) = (USDT, USDT_FEED);
        _deployProtector(IProtocolReaderV2(address(reader)), WETH, WETH, USDC, BASE_SEQUENCER_FEED, tokens, feeds);
        trader = new SlipstreamTrader();
    }

    function _nfpm(uint8 generation) internal view returns (INonfungiblePositionManager) {
        if (generation == GENERATION_I) {
            return INonfungiblePositionManager(reader.AERODROME_NONFUNGIBLE_POSITION_MANAGER());
        }
        if (generation == GENERATION_II) {
            return INonfungiblePositionManager(reader.AERODROME_NONFUNGIBLE_POSITION_MANAGER_V2());
        }
        return INonfungiblePositionManager(reader.AERODROME_NONFUNGIBLE_POSITION_MANAGER_V3());
    }

    /// @notice Opens a position through the Protector the way the library prescribes: slot with token id 0, mint
    ///         covered by a pilot donation, then the slot bound to the minted token id.
    function _openPosition(uint8 generation, address pool, int24 halfWidth, uint256 amount0, uint256 amount1)
        internal
        returns (uint256 tokenId)
    {
        INonfungiblePositionManager nfpm = _nfpm(generation);
        int24 tickSpacing = ISlipstreamPool(pool).tickSpacing();
        (, int24 tick,,,,) = ISlipstreamPool(pool).slot0();
        address token0 = ISlipstreamPool(pool).token0();
        address token1 = ISlipstreamPool(pool).token1();
        deal(token0, address(protector), IERC20Extended(token0).balanceOf(address(protector)) + amount0);
        deal(token1, address(protector), IERC20Extended(token1).balanceOf(address(protector)) + amount1);

        _run(_activateContract(AERODROME_SLOT, abi.encode(generation, uint256(0))));
        bytes memory data = abi.encodeWithSelector(
            INonfungiblePositionManager.mint.selector,
            INonfungiblePositionManager.MintParams({
                token0: token0,
                token1: token1,
                tickSpacing: tickSpacing,
                tickLower: (tick / tickSpacing - halfWidth) * tickSpacing,
                tickUpper: (tick / tickSpacing + halfWidth) * tickSpacing,
                amount0Desired: amount0,
                amount1Desired: amount1,
                amount0Min: 0,
                amount1Min: 0,
                recipient: address(protector),
                deadline: block.timestamp,
                sqrtPriceX96: 0
            })
        );
        ProtocolAction memory mint = _call(AERODROME_SLOT, _pair(token0, token1), _amounts(amount0, amount1), 0, data);
        mint.donation_mt_amount = _donationFor(address(nfpm), _pair(token0, token1), _amounts(amount0, amount1), data);
        deal(mainToken, PILOT, mint.donation_mt_amount);
        vm.prank(PILOT);
        IERC20Extended(mainToken).approve(address(protector), mint.donation_mt_amount);
        _run(mint);

        tokenId = nfpm.tokenOfOwnerByIndex(address(protector), nfpm.balanceOf(address(protector)) - 1);
        _run(_activateContract(AERODROME_SLOT, abi.encode(generation, tokenId)));
        assertEq(nfpm.ownerOf(tokenId), address(protector), "position is not held by the Protector");
    }

    function _increase(uint8 generation, uint256 tokenId, uint256 amount0, uint256 amount1) internal {
        (,, address token0, address token1,,,,,,,,) = _nfpm(generation).positions(tokenId);
        deal(token0, address(protector), IERC20Extended(token0).balanceOf(address(protector)) + amount0);
        deal(token1, address(protector), IERC20Extended(token1).balanceOf(address(protector)) + amount1);
        bytes memory data = abi.encodeWithSelector(
            INonfungiblePositionManager.increaseLiquidity.selector,
            INonfungiblePositionManager.IncreaseLiquidityParams({
                tokenId: tokenId,
                amount0Desired: amount0,
                amount1Desired: amount1,
                amount0Min: 0,
                amount1Min: 0,
                deadline: block.timestamp
            })
        );
        _run(_call(AERODROME_SLOT, _pair(token0, token1), _amounts(amount0, amount1), 0, data));
    }

    function _decrease(uint256 tokenId, uint128 liquidity) internal {
        bytes memory data = abi.encodeWithSelector(
            INonfungiblePositionManager.decreaseLiquidity.selector,
            INonfungiblePositionManager.DecreaseLiquidityParams({
                tokenId: tokenId, liquidity: liquidity, amount0Min: 0, amount1Min: 0, deadline: block.timestamp
            })
        );
        _run(_call(AERODROME_SLOT, new address[](0), new uint256[](0), 0, data));
    }

    function _collect(uint256 tokenId) internal {
        bytes memory data = abi.encodeWithSelector(
            INonfungiblePositionManager.collect.selector,
            INonfungiblePositionManager.CollectParams({
                tokenId: tokenId,
                recipient: address(protector),
                amount0Max: type(uint128).max,
                amount1Max: type(uint128).max
            })
        );
        _run(_call(AERODROME_SLOT, new address[](0), new uint256[](0), 0, data));
    }

    function _slotCall(bytes memory data) internal {
        _run(_call(AERODROME_SLOT, new address[](0), new uint256[](0), 0, data));
    }

    function _liquidity(uint8 generation, uint256 tokenId) internal view returns (uint128 liquidity) {
        (,,,,,,, liquidity,,,,) = _nfpm(generation).positions(tokenId);
    }

    /// @notice What a full exit returns now, valued at Chainlink prices: unstake if staked, remove all liquidity and
    ///         collect everything owed, on a snapshot that is rolled back.
    function _exitValue(uint8 generation, uint256 tokenId, address gauge) internal returns (uint256 value) {
        INonfungiblePositionManager nfpm = _nfpm(generation);
        uint256 snapshot = vm.snapshotState();
        uint256 walletBefore = _walletValue();
        vm.startPrank(address(protector));
        if (gauge != address(0)) ISlipstreamGauge(gauge).withdraw(tokenId);
        uint128 liquidity = _liquidity(generation, tokenId);
        if (liquidity > 0) {
            nfpm.decreaseLiquidity(
                INonfungiblePositionManager.DecreaseLiquidityParams(tokenId, liquidity, 0, 0, block.timestamp)
            );
        }
        nfpm.collect(
            INonfungiblePositionManager.CollectParams(tokenId, address(protector), type(uint128).max, type(uint128).max)
        );
        vm.stopPrank();
        value = _walletValue() - walletBefore;
        vm.revertToState(snapshot);
    }

    /// @notice NAV against wallet + full-exit value. DFP prices principal at the oracle price, the exit runs at the
    ///         pool price: by CL concavity the oracle-price holdings are never worth more at oracle prices than the
    ///         pool-price holdings, and the gap is second order in the pool/oracle price gap (0.03% of the position
    ///         measured on the G2 pool, which trades 1.2% off the feed), so 0.1% below; above only rounding dust.
    function _assertPositionNav(uint8 generation, uint256 tokenId, address gauge, string memory step) internal {
        uint256 position = _exitValue(generation, tokenId, gauge);
        uint256 expected = _walletValue() + position;
        _assertNav(expected, position / 1000 + 10, expected / 1e6 + 10, step);
    }

    /// @notice Moves the pool there and back: in-range positions earn the swap fees of both legs.
    function _trade(address pool, uint256 amount0) internal {
        address token0 = ISlipstreamPool(pool).token0();
        address token1 = ISlipstreamPool(pool).token1();
        deal(token0, address(trader), amount0);
        trader.swap(pool, true, int256(amount0));
        trader.swap(pool, false, int256(IERC20Extended(token1).balanceOf(address(trader))));
    }
}

/// @notice Pendle PT stand: ProdReader2 with the chain's configured Pendle addresses; markets live in the
///         PendleLibrary slot range.
abstract contract PendleForkStand is AeroPendleForkBase {
    uint8 internal constant PENDLE_SLOT = 129;

    ProdReader2 internal reader;
    address internal router;
    address internal oracle;

    function _deployPendle(
        ProtocolAddressesConfig.Dev1ReaderConfig memory chain,
        address main,
        address weth,
        address usdc,
        address sequencerFeed,
        address[] memory tokens,
        address[] memory feeds
    ) internal {
        router = chain.pendleRouter;
        oracle = chain.pendleOracle;
        reader = new ProdReader2(
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            chain.pendleRouter,
            chain.pendleOracle,
            chain.pendleMarketFactory,
            chain.pendleMarketFactoryV3,
            chain.pendleMarketFactoryV4,
            chain.pendleMarketFactoryV5,
            chain.pendleMarketFactoryV6,
            chain.pendleGaugeController,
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
        _deployProtector(IProtocolReaderV2(address(reader)), main, weth, usdc, sequencerFeed, tokens, feeds);
    }

    function _pt(address market) internal view returns (address pt) {
        (, pt,) = IPendleMarketView(market).readTokens();
    }

    function _ptBalance(address market) internal view returns (uint256) {
        return IERC20Extended(_pt(market)).balanceOf(address(protector));
    }

    /// @notice Minimum outputs the pilot sets, 0.5 % below the output at Pendle's 15-minute TWAP PT/SY rate, as the
    ///      owner's test/integration/PendleTest.t.sol does; the reader takes up to ACTION_BALANCE_DELTA_LIMIT (1 %).
    function _minPtOut(address market, address tokenIn, uint256 amountIn) internal view returns (uint256) {
        (address sy,,) = IPendleMarketView(market).readTokens();
        return IPendleSy(sy).previewDeposit(tokenIn, amountIn) * 1e18 / IPendleOracle(oracle).getPtToSyRate(market, 900)
            * 995 / 1000;
    }

    function _minTokenOut(address market, uint256 ptAmount, address tokenOut) internal view returns (uint256) {
        (address sy,,) = IPendleMarketView(market).readTokens();
        return IPendleSy(sy).previewRedeem(tokenOut, ptAmount * IPendleOracle(oracle).getPtToSyRate(market, 900) / 1e18)
            * 995 / 1000;
    }

    function _buyPtData(address market, address tokenIn, uint256 amountIn) internal view returns (bytes memory) {
        return _buyPtData(market, tokenIn, amountIn, _minPtOut(market, tokenIn, amountIn));
    }

    function _buyPtData(address market, address tokenIn, uint256 amountIn, uint256 minPtOut)
        internal
        view
        returns (bytes memory)
    {
        LimitOrderData memory noLimit;
        return abi.encodeWithSelector(
            IPActionSwapPTV3.swapExactTokenForPt.selector,
            address(protector),
            market,
            minPtOut,
            ApproxParams(0, type(uint256).max, 0, 256, 1e14),
            TokenInput({
                tokenIn: tokenIn,
                netTokenIn: amountIn,
                tokenMintSy: tokenIn,
                pendleSwap: address(0),
                swapData: SwapData(SwapType.NONE, address(0), "", false)
            }),
            noLimit
        );
    }

    /// @notice Buys PT for an exact amount of an SY input token; tokenIn = address(0) pays native.
    function _buyPt(address market, address tokenIn, uint256 amountIn) internal {
        bytes memory data = _buyPtData(market, tokenIn, amountIn);
        if (tokenIn == address(0)) _run(_call(PENDLE_SLOT, new address[](0), new uint256[](0), amountIn, data));
        else _run(_call(PENDLE_SLOT, _one(tokenIn), _oneAmount(amountIn), 0, data));
    }

    function _sellPtData(address market, uint256 ptAmount, address tokenOut) internal view returns (bytes memory) {
        return _sellPtData(market, ptAmount, tokenOut, _minTokenOut(market, ptAmount, tokenOut));
    }

    function _sellPtData(address market, uint256 ptAmount, address tokenOut, uint256 minTokenOut)
        internal
        view
        returns (bytes memory)
    {
        LimitOrderData memory noLimit;
        return abi.encodeWithSelector(
            IPActionSwapPTV3.swapExactPtForToken.selector,
            address(protector),
            market,
            ptAmount,
            TokenOutput({
                tokenOut: tokenOut,
                minTokenOut: minTokenOut,
                tokenRedeemSy: tokenOut,
                pendleSwap: address(0),
                swapData: SwapData(SwapType.NONE, address(0), "", false)
            }),
            noLimit
        );
    }

    /// @notice What a redemption of matured PT pays: the YT gives PT / max(SY.exchangeRate, pyIndexStored) SY
    ///      (PendleYieldToken._pyIndexCurrent, _calcSyRedeemableFromPY), which the SY redeems into the token.
    function _redeemPayout(address market, uint256 ptAmount, address tokenOut) internal view returns (uint256) {
        (address sy,, address yt) = IPendleMarketView(market).readTokens();
        uint256 index = Math.max(IPendleSy(sy).exchangeRate(), IPendleYt(yt).pyIndexStored());
        return IPendleSy(sy).previewRedeem(tokenOut, ptAmount * 1e18 / index);
    }

    /// @notice Redemption of matured PT through the market's YT; a matured PT is one unit of the SY asset.
    function _redeemPtData(address market, uint256 ptAmount, address tokenOut, uint256 minTokenOut)
        internal
        view
        returns (bytes memory)
    {
        (,, address yt) = IPendleMarketView(market).readTokens();
        return abi.encodeWithSelector(
            IPendleRouterExits.redeemPyToToken.selector,
            address(protector),
            yt,
            ptAmount,
            TokenOutput({
                tokenOut: tokenOut,
                minTokenOut: minTokenOut,
                tokenRedeemSy: tokenOut,
                pendleSwap: address(0),
                swapData: SwapData(SwapType.NONE, address(0), "", false)
            })
        );
    }

    function _sellPt(address market, uint256 ptAmount, address tokenOut) internal {
        _run(_call(PENDLE_SLOT, _one(_pt(market)), _oneAmount(ptAmount), 0, _sellPtData(market, ptAmount, tokenOut)));
    }

    /// @notice Value of SY shares: the SY asset at SY.exchangeRate when the stand prices the asset, otherwise the
    ///         yield token the SY redeems to.
    function _syValue(address sy, uint256 shares) internal view returns (uint256) {
        (, address asset,) = IPendleSy(sy).assetInfo();
        if (feedOf[asset] != address(0)) return _mtValue(asset, shares * IPendleSy(sy).exchangeRate() / 1e18);
        address yieldToken = IPendleSy(sy).yieldToken();
        return _mtValue(yieldToken, IPendleSy(sy).previewRedeem(yieldToken, shares));
    }

    /// @notice What the Protector's PT returns now: sold for SY in the market before expiry, redeemed through the YT
    ///         after it; run on a snapshot that is rolled back.
    function _ptExitValue(address market) internal returns (uint256 value) {
        (address sy, address pt, address yt) = IPendleMarketView(market).readTokens();
        uint256 ptAmount = IERC20Extended(pt).balanceOf(address(protector));
        if (ptAmount == 0) return 0;
        uint256 snapshot = vm.snapshotState();
        uint256 shares;
        vm.startPrank(address(protector));
        if (IPendleMarketView(market).isExpired()) {
            IERC20Extended(pt).transfer(yt, ptAmount);
            shares = IPendleYt(yt).redeemPY(address(protector));
        } else {
            LimitOrderData memory noLimit;
            IERC20Extended(pt).approve(router, ptAmount);
            (shares,) = IPendleRouterExits(router).swapExactPtForSy(address(protector), market, ptAmount, 0, noLimit);
        }
        vm.stopPrank();
        value = _syValue(sy, shares);
        vm.revertToState(snapshot);
    }

    /// @notice NAV against wallet + PT exit value. DFP prices PT at min(spot, 15-min TWAP) of Pendle's oracle, which
    ///         leaves out the swap fee and price impact a sale pays: NAV above the sale by at most 0.059% of the PT was
    ///         measured for the trades here (up to 2% of a market's liquidity), so 0.1% of the PT above. Below, the
    ///         TWAP lag after our own trade and a matured PT read through the oracle (0.31% measured), so 0.5%.
    function _assertPtNav(address market, string memory step) internal {
        uint256 pt = _ptExitValue(market);
        uint256 expected = _walletValue() + pt;
        _assertNav(expected, pt / 200 + 10, pt / 1000 + expected / 1e6 + 10, step);
    }
}
