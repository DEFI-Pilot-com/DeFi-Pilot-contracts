// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {ProdReader1DeploymentConfig} from "../../../script/deploy/ProdReader1DeploymentConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {INonfungiblePositionManager} from "../../../src/interfaces/uniswap/INonfungiblePositionManager.sol";
import {IMasterChefV3} from "../../../src/interfaces/pancake/IMasterChefV3.sol";
import {IUniswapV2Pair} from "../../../src/interfaces/uniswap/v2/IUniswapV2Pair.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {PositionInfo} from "@uniswap/v4-periphery/src/libraries/PositionInfoLibrary.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

interface IDexV3Pool {
    function slot0() external view returns (uint160 sqrtPriceX96, int24 tick);
    function token0() external view returns (address);
    function token1() external view returns (address);
    function swap(address recipient, bool zeroForOne, int256 amountSpecified, uint160 sqrtPriceLimitX96, bytes calldata)
        external
        returns (int256, int256);
}

/// @notice Swaps against live pools so positions earn fees: Uniswap V3 / Pancake V3 pools directly, V4 through unlock.
contract DexSwapper is IUnlockCallback {
    function swapV3(address pool, bool zeroForOne, uint256 amountIn) external returns (uint256) {
        uint160 limit = zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1;
        (int256 a0, int256 a1) = IDexV3Pool(pool).swap(address(this), zeroForOne, int256(amountIn), limit, "");
        return uint256(-(zeroForOne ? a1 : a0));
    }

    function uniswapV3SwapCallback(int256 a0, int256 a1, bytes calldata) external {
        _payPool(a0, a1);
    }

    function pancakeV3SwapCallback(int256 a0, int256 a1, bytes calldata) external {
        _payPool(a0, a1);
    }

    function _payPool(int256 a0, int256 a1) internal {
        if (a0 > 0) IERC20Extended(IDexV3Pool(msg.sender).token0()).transfer(msg.sender, uint256(a0));
        if (a1 > 0) IERC20Extended(IDexV3Pool(msg.sender).token1()).transfer(msg.sender, uint256(a1));
    }

    function swapV4(IPoolManager manager, PoolKey memory key, bool zeroForOne, uint256 amountIn)
        external
        returns (uint256)
    {
        return abi.decode(manager.unlock(abi.encode(manager, key, zeroForOne, amountIn)), (uint256));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        (IPoolManager manager, PoolKey memory key, bool zeroForOne, uint256 amountIn) =
            abi.decode(data, (IPoolManager, PoolKey, bool, uint256));
        uint160 limit = zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1;
        BalanceDelta delta = manager.swap(key, IPoolManager.SwapParams(zeroForOne, -int256(amountIn), limit), "");
        (Currency payIn, Currency takeOut) =
            zeroForOne ? (key.currency0, key.currency1) : (key.currency1, key.currency0);
        uint256 paid = uint256(int256(-(zeroForOne ? delta.amount0() : delta.amount1())));
        uint256 got = uint256(int256(zeroForOne ? delta.amount1() : delta.amount0()));
        manager.sync(payIn);
        if (payIn.isAddressZero()) {
            manager.settle{value: paid}();
        } else {
            IERC20Extended(Currency.unwrap(payIn)).transfer(address(manager), paid);
            manager.settle();
        }
        manager.take(takeOut, address(this), got);
        return abi.encode(got);
    }

    receive() external payable {}
}

/// @notice Common stand of the DEX fork tests: a real ProtectorV2 with a ProdReader1 built from the production
///         deployment config of the forked chain, Chainlink-valued checks of NAV against a simulated protocol exit.
abstract contract DexForkBase is ProtectorTestBase {
    using StateLibrary for IPoolManager;

    uint256 internal constant ETHEREUM = 1;
    uint256 internal constant ARBITRUM = 42161;
    uint256 internal constant OPTIMISM = 10;
    uint256 internal constant BASE = 8453;
    uint256 internal constant POLYGON = 137;

    uint8 internal constant PERMIT2_SLOT = 0;
    uint8 internal constant NATIVE_SLOT = 3;
    uint8 internal constant V2_SLOT = 61;
    uint8 internal constant V3_SLOT = 77;
    uint8 internal constant V4_SLOT = 109;
    uint8 internal constant PANCAKE_SLOT = 141;

    struct Net {
        string rpc;
        uint256 forkBlock;
        address weth;
        address wethFeed;
        address usdc;
        address usdcFeed;
        address extra;
        address extraFeed;
        address mainToken;
        address sequencer;
    }

    Net internal net;
    ProdReader1DeploymentConfig.ProdReader1Config internal cfg;
    ProdReader1 internal reader;
    DexSwapper internal swapper;
    address[] internal basket;
    /// @notice How far NAV may stay below the exit, in basis points of the exited value; raised by `_allowPriceGap`.
    uint256 internal navToleranceBps = 10;

    /// @notice Tokens, Chainlink feeds and fork blocks of the brief.
    ///         Tokens: WETH/WPOL = NonfungiblePositionManager.WETH9() of the chain; USDC = Circle
    ///         developers.circle.com/stablecoins/usdc-contract-addresses; CAKE on Arbitrum = MasterChefV3.CAKE();
    ///         WETH on Polygon (PoS bridge) = token1() of the Uniswap V2 pair WPOL/WETH
    ///         0x711B6f6788E4cB0f7034bF02b149118A46e500c2 at the fork block.
    ///         Feeds: proxyAddress in reference-data-directory.vercel.app/feeds-<network>.json (the data of
    ///         docs.chain.link): eth-usd, usdc-usd, cake-usd, matic-usd and "L2 Sequencer Uptime Status Feed"; Base
    ///         ETH / USD is the secondaryProxyAddress of eth-usd-shared-svr-2 (its proxyAddress is the SVR proxy).
    function _net(uint256 chainId) internal pure returns (Net memory n) {
        if (chainId == ETHEREUM) {
            n = Net(
                "ALCHEMY_ETHEREUM_URL",
                26286000,
                0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2,
                0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419, // eth-usd
                0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48,
                0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6, // usdc-usd
                address(0),
                address(0),
                0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2,
                address(0)
            );
        } else if (chainId == ARBITRUM) {
            n = Net(
                "ALCHEMY_ARBITRUM_URL",
                518850000,
                0x82aF49447D8a07e3bd95BD0d56f35241523fBab1,
                0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612, // eth-usd
                0xaf88d065e77c8cC2239327C5EDb3A432268e5831,
                0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3, // usdc-usd
                0x1b896893dfc86bb67Cf57767298b9073D2c1bA2c,
                0x256654437f1ADA8057684b18d742eFD14034C400, // cake-usd
                0x82aF49447D8a07e3bd95BD0d56f35241523fBab1,
                0xFdB631F5EE196F0ed6FAa767959853A9F217697D
            );
        } else if (chainId == OPTIMISM) {
            n = Net(
                "ALCHEMY_OP_URL",
                158768000,
                0x4200000000000000000000000000000000000006,
                0x13e3Ee699D1909E989722E753853AE30b17e08c5, // eth-usd
                0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85,
                0x16a9FA2FDa030272Ce99B29CF780dFA30361E0f3, // usdc-usd
                address(0),
                address(0),
                0x4200000000000000000000000000000000000006,
                0x371EAD81c9102C9BF4874A9075FFFf170F2Ee389
            );
        } else if (chainId == BASE) {
            n = Net(
                "ALCHEMY_BASE_URL",
                53173000,
                0x4200000000000000000000000000000000000006,
                0x71041dddad3595F9CEd3DcCFBe3D1F4b0a16Bb70, // eth-usd
                0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913,
                0x7e860098F58bBFC8648a4311b374B1D669a2bc6B, // usdc-usd
                address(0),
                address(0),
                0x4200000000000000000000000000000000000006,
                0xBCF85224fc0756B9Fa45aA7892530B47e10b6433
            );
        } else if (chainId == POLYGON) {
            n = Net(
                "ALCHEMY_POLYGON_URL",
                96286000,
                0x0d500B1d8E8eF31E21C99d1Db9A6444d3ADf1270,
                0xAB594600376Ec9fD91F8e885dADF0CE036862dE0, // matic-usd
                0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359,
                0xfE4A8cc5b5B2366C1B58Bea3858e81843581b2F7, // usdc-usd
                0x7ceB23fD6bC0adD59E62ac25578270cFf1b9f619,
                0xF9680D99D6C9589e2a93a78A04A279e509205945, // WETH, eth-usd
                0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359,
                address(0)
            );
        } else {
            revert("chain");
        }
    }

    /// @notice Forks the chain at the brief's block, deploys ProdReader1 with the production deployment config of the
    ///         chain (original positional constructor) and a ProtectorV2 with the template limits.
    function _deploy(uint256 chainId) internal {
        net = _net(chainId);
        vm.createSelectFork(vm.envString(net.rpc), net.forkBlock);
        cfg = ProdReader1DeploymentConfig.getConfigByChainId(block.chainid);
        reader = new ProdReader1(
            cfg.aaveDataProvider,
            cfg.aavePool,
            cfg.uniswapUniversalRouter,
            cfg.permit2,
            cfg.wrappedNative,
            cfg.compoundConfigurator,
            cfg.compoundRewards,
            cfg.merklDistributor,
            cfg.morphoMarket,
            cfg.morphoVaultV2Factory,
            cfg.uniswapV2Factory,
            cfg.uniswapV2Router02,
            cfg.uniswapV3NonfungiblePositionManager,
            cfg.uniswapV4PositionManager,
            cfg.uniswapV4PoolManager,
            cfg.pancakeNonfungiblePositionManager,
            cfg.pancakeMasterChefV3,
            cfg.pancakeCake,
            cfg.pancakeUniversalRouter,
            cfg.pancakePermit2,
            cfg.aerodromeNonfungiblePositionManager,
            cfg.aerodromeClFactory,
            cfg.aerodromeNonfungiblePositionManagerV2,
            cfg.aerodromeClFactoryV2,
            cfg.aerodromeNonfungiblePositionManagerV3,
            cfg.aerodromeClFactoryV3,
            cfg.aerodromeUniversalRouter,
            cfg.aerodromeUniversalRouterPermit2,
            cfg.lifiDiamond
        );
        swapper = new DexSwapper();

        delete basket;
        basket.push(net.weth);
        basket.push(net.usdc);
        if (net.extra != address(0)) basket.push(net.extra);
        for (uint256 i = 1; i < basket.length; i++) {
            for (uint256 j = i; j > 0 && basket[j] < basket[j - 1]; j--) {
                (basket[j], basket[j - 1]) = (basket[j - 1], basket[j]);
            }
        }

        Config memory config;
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(net.mainToken);
        // limits and fees of the DeploymentConfigV2 templates (Arbitrum/Base/Optimism)
        config.accumulated_decrease_expiry_seconds = 1 days;
        config.accumulated_decrease_limit = 5e16;
        config.action_balance_delta_limit = 1e16;
        config.action_balance_rounding_limit = 1e15;
        config.max_mt_total_tvl = 100000 ether;
        config.hwm_fee_proportion = 5000;
        config.hwm_fee = 1500;
        config.exit_fee = 10;
        config.regular_hwm_fee_cooldown_seconds = 30 days;
        config.tokens = new TokenConfig[](basket.length);
        for (uint256 i; i < basket.length; i++) {
            address feed = _feed(basket[i]);
            config.tokens[i] = TokenConfig({
                token: IERC20Extended(basket[i]),
                token_decimals: IERC20Extended(basket[i]).decimals(),
                price_feed: IChainlinkAggregator(feed),
                // three days: the tests move time up to two days and fork feeds do not update
                heartbeat_minutes: 3 days / 60,
                feed_decimals: IChainlinkAggregator(feed).decimals(),
                is_usd_denominated: true,
                is_synthetic: false
            });
        }
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.sequencer_feed_address = IChainlinkAggregator(net.sequencer);
        config.native_wrapper = IERC20Extended(net.weth);
        // decision 190: on Polygon net.weth is WPOL, the native wrapper; the ETH bridge is the real WETH (net.extra)
        config.weth = IERC20Extended(block.chainid == POLYGON ? net.extra : net.weth);
        config.action_lock_seconds = 1;
        config.usdc = IERC20Extended(net.usdc);
        protector = new ProtectorV2(config);
    }

    /// @notice deal() behind an external self-call: under via-IR the optimizer otherwise inlines forge-std's storage
    ///         search into the callers and runs out of stack.
    function dealTo(address token, address to, uint256 amount) external {
        require(msg.sender == address(this), "self only");
        deal(token, to, amount);
    }

    /// @notice Adds `amount` of `token` to the Protector's balance.
    function _give(address token, uint256 amount) internal {
        this.dealTo(token, address(protector), IERC20Extended(token).balanceOf(address(protector)) + amount);
    }

    // --- batches ---

    function _run(ProtocolAction memory action) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = action;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function _action(uint8 slot, bytes memory data, address token0, uint256 amount0, address token1, uint256 amount1)
        internal
        pure
        returns (ProtocolAction memory action)
    {
        uint256 count = (token0 != address(0) ? 1 : 0) + (token1 != address(0) ? 1 : 0);
        action.approved_tokens = new IERC20Extended[](count);
        action.approved_amounts = new uint256[](count);
        if (token0 != address(0)) {
            (action.approved_tokens[0], action.approved_amounts[0]) = (IERC20Extended(token0), amount0);
        }
        if (token1 != address(0)) {
            action.approved_tokens[count - 1] = IERC20Extended(token1);
            action.approved_amounts[count - 1] = amount1;
        }
        action.reader_index = READER_INDEX;
        action.contract_index = slot;
        action.data = data;
        action.relative_amount_slot_indexes = new bytes(0);
    }

    /// @notice Sets the donation that covers a mint into an unbound slot: the Protector's NAV drop measured by running
    ///         the same call from the Protector on a snapshot. The pilot pays it in the main token.
    function _withDonation(ProtocolAction memory action, address callee, address spender)
        internal
        returns (ProtocolAction memory)
    {
        uint256 snapshot = vm.snapshotState();
        int256 navBefore = protector.getMainTokenTotalBalance();
        vm.startPrank(address(protector));
        for (uint256 i; i < action.approved_tokens.length; i++) {
            action.approved_tokens[i].approve(spender, action.approved_amounts[i]);
        }
        (bool ok, bytes memory result) = callee.call{value: action.native_value}(action.data);
        vm.stopPrank();
        require(ok, string(result));
        int256 navAfter = protector.getMainTokenTotalBalance();
        vm.revertToState(snapshot);
        action.donation_mt_amount = uint256(navBefore - navAfter);
        this.dealTo(net.mainToken, PILOT, action.donation_mt_amount);
        vm.prank(PILOT);
        IERC20Extended(net.mainToken).approve(address(protector), action.donation_mt_amount);
        return action;
    }

    /// @notice Revert data of a failed protocol call as the Protector re-throws it: Error(string) over the raw bytes.
    function _wrappedRevert(bytes memory inner) internal pure returns (bytes memory) {
        return abi.encodeWithSignature("Error(string)", string(inner));
    }

    function _bind(uint8 slot, bytes memory data) internal {
        _run(_activateContract(slot, data));
    }

    // --- valuation ---

    function _feed(address token) internal view returns (address) {
        if (token == net.weth) return net.wethFeed;
        if (token == net.usdc) return net.usdcFeed;
        if (token == net.extra) return net.extraFeed;
        revert("feed");
    }

    /// @notice Value of a token amount in main token units straight from the Chainlink answers (all feeds are USD).
    function _mt(address token, uint256 amount) internal view returns (uint256) {
        (, int256 price,,,) = IChainlinkAggregator(_feed(token)).latestRoundData();
        (, int256 mainPrice,,,) = IChainlinkAggregator(_feed(net.mainToken)).latestRoundData();
        uint256 up =
            10 ** (IERC20Extended(net.mainToken).decimals() + IChainlinkAggregator(_feed(net.mainToken)).decimals());
        uint256 down = 10 ** (IERC20Extended(token).decimals() + IChainlinkAggregator(_feed(token)).decimals());
        return Math.mulDiv(amount * uint256(price), up, uint256(mainPrice) * down);
    }

    /// @notice Token amount worth `usd` whole dollars at the Chainlink price.
    function _usd(address token, uint256 usd) internal view returns (uint256) {
        (, int256 price,,,) = IChainlinkAggregator(_feed(token)).latestRoundData();
        return
            usd * 10 ** (IERC20Extended(token).decimals() + IChainlinkAggregator(_feed(token)).decimals())
                / uint256(price);
    }

    function _held(address token) internal view returns (uint256 amount) {
        amount = IERC20Extended(token).balanceOf(address(protector));
        if (token == net.weth) amount += address(protector).balance;
    }

    function _nav() internal view returns (uint256) {
        return uint256(protector.getMainTokenTotalBalance());
    }

    /// @notice Rounding allowance of value-neutral steps: three smallest units of every basket token plus three of the
    ///         main token (per-token floors in the reader, the Protector conversion and NPM collect).
    function _dust() internal view returns (uint256 dust) {
        dust = 3;
        for (uint256 i; i < basket.length; i++) {
            dust += _mt(basket[i], 3);
        }
    }

    /// @notice NAV against an independent estimate: basket balances after exiting every bound position through the
    ///         protocol itself (snapshot, reverted), valued at Chainlink. NAV holds the principal the curve has at the
    ///         oracle price, the exit pays what it has at the pool price; the curve's holdings at a price are its
    ///         cheapest point at that price, so at the oracle price the exit is worth at least the NAV principal.
    ///         Above the exit only rounding dust is allowed; below it the gap (sqrtP_pool - sqrtP_oracle)^2 * L /
    ///         sqrtP_pool, under 0.1 % of the exited value with pool and oracle a few tenths of a percent apart.
    /// @return positions Value of everything the exit returned, in main token units.
    function _checkNav(string memory step) internal returns (uint256 positions) {
        uint256 nav = _nav();
        uint256 expected;
        (expected, positions) = _exitValue();
        assertLe(nav, expected + _dust(), string.concat(step, ": NAV above the exit"));
        assertGe(nav + positions * navToleranceBps / 10_000 + _dust(), expected, string.concat(step, ": NAV below"));
    }

    /// @notice Widens the lower side of the NAV check by the pool's own distance from the oracle: valuing at the
    ///         oracle price P_o and exiting at the pool price P_p differ by the integral of x'(P)(P_o - P), at most
    ///         value * |P_p/P_o - 1|, and always in the exit's favour.
    function _allowPriceGap(address pool) internal {
        uint256 gap = _priceGapBps(pool);
        if (10 + gap > navToleranceBps) navToleranceBps = 10 + gap;
    }

    /// @return Distance between the pool price and the Chainlink ratio of its tokens, in basis points.
    function _priceGapBps(address pool) internal view returns (uint256) {
        (uint160 sqrtPrice,) = IDexV3Pool(pool).slot0();
        address token0 = IDexV3Pool(pool).token0();
        address token1 = IDexV3Pool(pool).token1();
        (, int256 price0,,,) = IChainlinkAggregator(_feed(token0)).latestRoundData();
        (, int256 price1,,,) = IChainlinkAggregator(_feed(token1)).latestRoundData();
        uint256 scale1 = 10 ** (IERC20Extended(token1).decimals() + IChainlinkAggregator(_feed(token1)).decimals());
        uint256 scale0 = 10 ** (IERC20Extended(token0).decimals() + IChainlinkAggregator(_feed(token0)).decimals());
        uint256 poolX128 = Math.mulDiv(sqrtPrice, sqrtPrice, 1 << 64);
        uint256 oracleX128 = Math.mulDiv(uint256(price0) * scale1, 1 << 128, uint256(price1) * scale0);
        uint256 diff = poolX128 > oracleX128 ? poolX128 - oracleX128 : oracleX128 - poolX128;
        return diff * 10_000 / oracleX128;
    }

    /// @return total Basket balances after the simulated exit, in main token units.
    /// @return positions What the exit itself returned, in main token units.
    function _exitValue() internal returns (uint256 total, uint256 positions) {
        uint256 snapshot = vm.snapshotState();
        uint256[] memory before = new uint256[](basket.length);
        for (uint256 i; i < basket.length; i++) {
            before[i] = _held(basket[i]);
        }
        _exitEverything();
        for (uint256 i; i < basket.length; i++) {
            uint256 held = _held(basket[i]);
            total += _mt(basket[i], held);
            if (held > before[i]) positions += _mt(basket[i], held - before[i]);
        }
        vm.revertToState(snapshot);
    }

    function _checkNeutral(uint256 navBefore, string memory step) internal view {
        assertApproxEqAbs(_nav(), navBefore, _dust(), step);
    }

    /// @notice Exits every bound DEX slot from the Protector straight through the protocol contracts.
    function _exitEverything() internal {
        bytes32 flags = _getActiveContractFlags();
        IProtocolReaderV2 r = IProtocolReaderV2(address(reader));
        vm.startPrank(address(protector));
        for (uint256 slot = V2_SLOT; slot < PANCAKE_SLOT + 32; slot++) {
            if (uint256(flags) & (1 << slot) == 0) continue;
            bytes memory data = protector.reader_data(r, uint8(slot));
            if (data.length != 32) continue;
            if (slot < V3_SLOT) {
                address pair = abi.decode(data, (address));
                uint256 lp = IERC20Extended(pair).balanceOf(address(protector));
                if (lp == 0) continue;
                IERC20Extended(pair).transfer(pair, lp);
                IUniswapV2Pair(pair).burn(address(protector));
                continue;
            }
            uint256 id = abi.decode(data, (uint256));
            if (id == 0) continue;
            if (slot < V4_SLOT) {
                _exitNpm(cfg.uniswapV3NonfungiblePositionManager, id);
            } else if (slot < PANCAKE_SLOT) {
                _exitV4(id);
            } else {
                if (cfg.pancakeMasterChefV3 != address(0) && _stakedUser(id) == address(protector)) {
                    IMasterChefV3(cfg.pancakeMasterChefV3).withdraw(id, address(protector));
                }
                _exitNpm(cfg.pancakeNonfungiblePositionManager, id);
            }
        }
        vm.stopPrank();
    }

    /// @notice Burned positions are skipped: the OpenZeppelin 3.4 ERC721 of the Uniswap V3 and Pancake position
    ///         managers refuses ownerOf of a burned token with this message.
    function _exitNpm(address npm, uint256 id) internal {
        try IERC721(npm).ownerOf(id) returns (address owner) {
            if (owner != address(protector)) return;
        } catch Error(string memory reason) {
            assertEq(reason, "ERC721: owner query for nonexistent token");
            return;
        }
        (,,,,,,, uint128 liquidity,,,,) = INonfungiblePositionManager(npm).positions(id);
        if (liquidity > 0) {
            INonfungiblePositionManager(npm)
                .decreaseLiquidity(
                    INonfungiblePositionManager.DecreaseLiquidityParams(id, liquidity, 0, 0, block.timestamp)
                );
        }
        INonfungiblePositionManager(npm)
            .collect(
                INonfungiblePositionManager.CollectParams(id, address(protector), type(uint128).max, type(uint128).max)
            );
    }

    /// @notice Burned positions are skipped: the solmate ERC721 of the V4 PositionManager refuses their ownerOf with
    ///         NOT_MINTED.
    function _exitV4(uint256 id) internal {
        address posm = cfg.uniswapV4PositionManager;
        try IERC721(posm).ownerOf(id) returns (address owner) {
            if (owner != address(protector)) return;
        } catch Error(string memory reason) {
            assertEq(reason, "NOT_MINTED");
            return;
        }
        uint128 liquidity = IPositionManager(posm).getPositionLiquidity(id);
        if (liquidity == 0) return;
        IPositionManager(posm)
            .modifyLiquidities(_v4Calldata(id, Actions.DECREASE_LIQUIDITY, liquidity), block.timestamp);
    }

    function _stakedUser(uint256 id) internal view returns (address user) {
        (,,,,,, user,,) = IMasterChefV3(cfg.pancakeMasterChefV3).userPositionInfos(id);
    }

    // --- Uniswap V2 ---

    function _v2Add(uint8 slot, address tokenA, address tokenB, uint256 amountA, uint256 amountB)
        internal
        view
        returns (ProtocolAction memory)
    {
        return _action(
            slot,
            abi.encodeWithSignature(
                "addLiquidity(address,address,uint256,uint256,uint256,uint256,address,uint256)",
                tokenA,
                tokenB,
                amountA,
                amountB,
                0,
                0,
                address(protector),
                block.timestamp
            ),
            tokenA,
            amountA,
            tokenB,
            amountB
        );
    }

    function _v2Remove(uint8 slot, address pair, uint256 lp) internal view returns (ProtocolAction memory) {
        return _action(
            slot,
            abi.encodeWithSignature(
                "removeLiquidity(address,address,uint256,uint256,uint256,address,uint256)",
                IUniswapV2Pair(pair).token0(),
                IUniswapV2Pair(pair).token1(),
                lp,
                0,
                0,
                address(protector),
                block.timestamp
            ),
            pair,
            lp,
            address(0),
            0
        );
    }

    /// @notice Swaps through the pair with the Uniswap V2 constant product rule (0.3 % fee) so the pair earns fees.
    function _swapV2(address pair, address tokenIn, uint256 amountIn) internal returns (uint256 out) {
        (uint112 r0, uint112 r1,) = IUniswapV2Pair(pair).getReserves();
        bool zeroIn = tokenIn == IUniswapV2Pair(pair).token0();
        (uint256 rIn, uint256 rOut) = zeroIn ? (uint256(r0), uint256(r1)) : (uint256(r1), uint256(r0));
        out = amountIn * 997 * rOut / (rIn * 1000 + amountIn * 997);
        this.dealTo(tokenIn, address(this), amountIn);
        IERC20Extended(tokenIn).transfer(pair, amountIn);
        IUniswapV2Pair(pair).swap(zeroIn ? 0 : out, zeroIn ? out : 0, address(this), "");
    }

    // --- Uniswap V3 and PancakeSwap V3 position managers (same ABI) ---

    /// @notice Mints into the unbound slot with the covering donation, then binds the slot to the new token id.
    function _npmMint(uint8 slot, address npm, address pool, uint24 fee, int24 lower, int24 upper, uint256 usd)
        internal
        returns (uint256 id)
    {
        address token0 = IDexV3Pool(pool).token0();
        address token1 = IDexV3Pool(pool).token1();
        uint256 amount0 = _usd(token0, usd);
        uint256 amount1 = _usd(token1, usd);
        _give(token0, amount0);
        _give(token1, amount1);
        _bind(slot, abi.encode(uint256(0)));
        ProtocolAction memory mint = _action(
            slot,
            abi.encodeWithSelector(
                INonfungiblePositionManager.mint.selector,
                INonfungiblePositionManager.MintParams(
                    token0, token1, fee, lower, upper, amount0, amount1, 0, 0, address(protector), block.timestamp
                )
            ),
            token0,
            amount0,
            token1,
            amount1
        );
        _run(_withDonation(mint, npm, npm));
        uint256 held = INonfungiblePositionManager(npm).balanceOf(address(protector));
        id = INonfungiblePositionManager(npm).tokenOfOwnerByIndex(address(protector), held - 1);
        _bind(slot, abi.encode(id));
    }

    function _npmIncrease(uint8 slot, address npm, uint256 id, uint256 usd) internal {
        (,, address token0, address token1,,,,,,,,) = INonfungiblePositionManager(npm).positions(id);
        uint256 amount0 = _usd(token0, usd);
        uint256 amount1 = _usd(token1, usd);
        _give(token0, amount0);
        _give(token1, amount1);
        _run(
            _action(
                slot,
                abi.encodeWithSelector(
                    INonfungiblePositionManager.increaseLiquidity.selector,
                    INonfungiblePositionManager.IncreaseLiquidityParams(id, amount0, amount1, 0, 0, block.timestamp)
                ),
                token0,
                amount0,
                token1,
                amount1
            )
        );
    }

    function _npmDecrease(uint8 slot, uint256 id, uint128 liquidity) internal {
        _run(
            _action(
                slot,
                abi.encodeWithSelector(
                    INonfungiblePositionManager.decreaseLiquidity.selector,
                    INonfungiblePositionManager.DecreaseLiquidityParams(id, liquidity, 0, 0, block.timestamp)
                ),
                address(0),
                0,
                address(0),
                0
            )
        );
    }

    /// @notice collect(tokenId, Protector, max, max): the same calldata for a position manager and MasterChefV3.
    function _npmCollect(uint8 slot, uint256 id) internal {
        _run(
            _action(
                slot,
                abi.encodeWithSelector(
                    INonfungiblePositionManager.collect.selector,
                    INonfungiblePositionManager.CollectParams(
                        id, address(protector), type(uint128).max, type(uint128).max
                    )
                ),
                address(0),
                0,
                address(0),
                0
            )
        );
    }

    function _npmBurn(uint8 slot, uint256 id) internal {
        _run(
            _action(
                slot,
                abi.encodeWithSelector(INonfungiblePositionManager.burn.selector, id),
                address(0),
                0,
                address(0),
                0
            )
        );
    }

    function _npmLiquidity(address npm, uint256 id) internal view returns (uint128 liquidity) {
        (,,,,,,, liquidity,,,,) = INonfungiblePositionManager(npm).positions(id);
    }

    /// @notice Round trip through the pool: `usd` worth of token0 in, everything received back in, so both legs earn
    ///         fees and the price returns close to where it was.
    function _roundTripV3(address pool, uint256 usd) internal {
        address token0 = IDexV3Pool(pool).token0();
        uint256 amountIn = _usd(token0, usd);
        this.dealTo(token0, address(swapper), amountIn);
        uint256 out = swapper.swapV3(pool, true, amountIn);
        swapper.swapV3(pool, false, out);
    }

    /// @notice Range of about two percent each side of the current tick, on the pool's tick spacing.
    function _rangeAround(int24 tick, int24 spacing) internal pure returns (int24 lower, int24 upper) {
        int24 width = spacing >= 200 ? spacing : (200 / spacing) * spacing;
        int24 base = _floorTick(tick, spacing);
        return (base - width, base + width + spacing);
    }

    function _floorTick(int24 tick, int24 spacing) internal pure returns (int24) {
        int24 compressed = tick / spacing;
        if (tick < 0 && tick % spacing != 0) compressed--;
        return compressed * spacing;
    }

    // --- Uniswap V4 ---

    function _v4Key(address currency0, address currency1, uint24 fee, int24 spacing)
        internal
        pure
        returns (PoolKey memory)
    {
        return PoolKey(Currency.wrap(currency0), Currency.wrap(currency1), fee, spacing, IHooks(address(0)));
    }

    function _v4Calldata(uint256 id, uint256 action, uint128 liquidity) internal view returns (bytes memory) {
        (PoolKey memory key,) = IPositionManager(cfg.uniswapV4PositionManager).getPoolAndPositionInfo(id);
        bytes memory actions = abi.encodePacked(uint8(action), uint8(Actions.TAKE_PAIR));
        bytes[] memory params = new bytes[](2);
        params[0] = action == Actions.BURN_POSITION
            ? abi.encode(id, uint128(0), uint128(0), new bytes(0))
            : abi.encode(id, uint256(liquidity), uint128(0), uint128(0), new bytes(0));
        params[1] = abi.encode(key.currency0, key.currency1, address(protector));
        return abi.encode(actions, params);
    }

    function _v4Modify(
        uint8 slot,
        bytes memory unlockData,
        address token0,
        uint256 amount0,
        address token1,
        uint256 amount1,
        uint256 native
    ) internal view returns (ProtocolAction memory action) {
        action = _action(
            slot,
            abi.encodeWithSelector(IPositionManager.modifyLiquidities.selector, unlockData, block.timestamp),
            token0,
            amount0,
            token1,
            amount1
        );
        action.native_value = native;
    }

    /// @notice Activates Permit2 and the wrap slot, gives Permit2 the right to move both pool currencies to the
    ///         position manager and, for a native pool, unwraps `nativeAmount` of the Protector's WETH.
    function _v4Prepare(PoolKey memory key, uint256 nativeAmount) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](4);
        actions[0] = _activateContract(PERMIT2_SLOT, hex"00");
        actions[1] = _activateContract(NATIVE_SLOT, hex"00");
        actions[2] = _permit2Approve(Currency.unwrap(key.currency1));
        if (key.currency0.isAddressZero()) {
            bytes memory unwrap = abi.encodeWithSignature("withdraw(uint256)", nativeAmount);
            actions[3] = _action(NATIVE_SLOT, unwrap, address(0), 0, address(0), 0);
        } else {
            actions[3] = _permit2Approve(Currency.unwrap(key.currency0));
        }
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function _permit2Approve(address token) internal view returns (ProtocolAction memory) {
        address spender = cfg.uniswapV4PositionManager;
        uint48 expiration = uint48(block.timestamp + 30 days);
        uint160 amount = type(uint160).max;
        bytes memory data =
            abi.encodeWithSignature("approve(address,address,uint160,uint48)", token, spender, amount, expiration);
        return _action(PERMIT2_SLOT, data, address(0), 0, address(0), 0);
    }

    /// @notice Mints a V4 position worth about `usd` per side into the unbound slot with the covering donation, then
    ///         binds it.
    function _v4Mint(uint8 slot, PoolKey memory key, int24 lower, int24 upper, uint256 usd)
        internal
        returns (uint256 id)
    {
        (uint256 max0, uint256 max1) = _v4Fund(key, usd, true);
        _bind(slot, abi.encode(uint256(0)));
        uint128 liquidity = _v4Liquidity(key, lower, upper, max0 - 1, max1 - 1);
        bytes memory first = _v4MintParams(key, lower, upper, liquidity, max0, max1);
        ProtocolAction memory mint = _v4Settle(slot, key, Actions.MINT_POSITION, first, max0, max1);
        id = IPositionManager(cfg.uniswapV4PositionManager).nextTokenId();
        _run(_withDonation(mint, cfg.uniswapV4PositionManager, cfg.permit2));
        _bind(slot, abi.encode(id));
    }

    /// @notice MINT_POSITION params (key, ticks, liquidity, maxima, owner = Protector, empty hook data). The key is
    ///         encoded apart to keep the IR stack shallow; 384 = 12 head words, the offset of the empty hook data.
    function _v4MintParams(PoolKey memory key, int24 lower, int24 upper, uint256 liquidity, uint256 max0, uint256 max1)
        internal
        view
        returns (bytes memory)
    {
        return bytes.concat(
            abi.encode(key),
            abi.encode(
                lower, upper, liquidity, uint128(max0), uint128(max1), address(protector), uint256(384), uint256(0)
            )
        );
    }

    function _v4Increase(uint8 slot, uint256 id, uint256 usd) internal {
        (PoolKey memory key,) = IPositionManager(cfg.uniswapV4PositionManager).getPoolAndPositionInfo(id);
        (, int24 lower, int24 upper) = _v4Range(id);
        (uint256 max0, uint256 max1) = _v4Fund(key, usd, false);
        uint128 liquidity = _v4Liquidity(key, lower, upper, max0 - 1, max1 - 1);
        bytes memory first = abi.encode(id, uint256(liquidity), uint128(max0), uint128(max1), new bytes(0));
        _run(_v4Settle(slot, key, Actions.INCREASE_LIQUIDITY, first, max0, max1));
    }

    /// @notice Gives the Protector `usd` worth of each currency plus one unit. On the first funding a native leg is
    ///         unwrapped from WETH together with the Permit2 rights; later native legs are dealt as native.
    function _v4Fund(PoolKey memory key, uint256 usd, bool prepare) internal returns (uint256 max0, uint256 max1) {
        address token0 = _accounting(Currency.unwrap(key.currency0));
        address token1 = Currency.unwrap(key.currency1);
        max0 = _usd(token0, usd) + 1;
        max1 = _usd(token1, usd) + 1;
        _give(token1, max1);
        if (prepare || !key.currency0.isAddressZero()) {
            _give(token0, max0);
        } else {
            vm.deal(address(protector), address(protector).balance + max0);
        }
        if (prepare) _v4Prepare(key, max0);
    }

    function _v4Liquidity(PoolKey memory key, int24 lower, int24 upper, uint256 amount0, uint256 amount1)
        internal
        view
        returns (uint128)
    {
        (uint160 sqrtPrice,,,) = IPoolManager(cfg.uniswapV4PoolManager).getSlot0(key.toId());
        return LiquidityAmounts.getLiquidityForAmounts(
            sqrtPrice, TickMath.getSqrtPriceAtTick(lower), TickMath.getSqrtPriceAtTick(upper), amount0, amount1
        );
    }

    /// @notice One liquidity action, SETTLE_PAIR, and for a native pool SWEEP of the unused native value back.
    function _v4Settle(uint8 slot, PoolKey memory key, uint256 action, bytes memory first, uint256 max0, uint256 max1)
        internal
        view
        returns (ProtocolAction memory)
    {
        bool native = key.currency0.isAddressZero();
        bytes[] memory params = new bytes[](native ? 3 : 2);
        params[0] = first;
        params[1] = abi.encode(key.currency0, key.currency1);
        if (native) params[2] = abi.encode(key.currency0, address(protector));
        bytes memory actions = native
            ? abi.encodePacked(uint8(action), uint8(Actions.SETTLE_PAIR), uint8(Actions.SWEEP))
            : abi.encodePacked(uint8(action), uint8(Actions.SETTLE_PAIR));
        return _v4Modify(
            slot,
            abi.encode(actions, params),
            native ? address(0) : Currency.unwrap(key.currency0),
            max0,
            Currency.unwrap(key.currency1),
            max1,
            native ? max0 : 0
        );
    }

    function _v4Range(uint256 id) internal view returns (uint128 liquidity, int24 lower, int24 upper) {
        (, PositionInfo info) = IPositionManager(cfg.uniswapV4PositionManager).getPoolAndPositionInfo(id);
        lower = info.tickLower();
        upper = info.tickUpper();
        liquidity = IPositionManager(cfg.uniswapV4PositionManager).getPositionLiquidity(id);
    }

    /// @notice DECREASE_LIQUIDITY or BURN_POSITION followed by TAKE_PAIR to the Protector.
    function _v4Exit(uint8 slot, uint256 id, uint256 action, uint128 liquidity) internal {
        _run(_v4Modify(slot, _v4Calldata(id, action, liquidity), address(0), 0, address(0), 0, 0));
    }

    function _roundTripV4(PoolKey memory key, uint256 usd) internal {
        IPoolManager manager = IPoolManager(cfg.uniswapV4PoolManager);
        address token0 = _accounting(Currency.unwrap(key.currency0));
        uint256 amountIn = _usd(token0, usd);
        if (key.currency0.isAddressZero()) vm.deal(address(swapper), amountIn);
        else this.dealTo(token0, address(swapper), amountIn);
        uint256 out = swapper.swapV4(manager, key, true, amountIn);
        swapper.swapV4(manager, key, false, out);
    }

    /// @notice V4 native currency is accounted as the Protector's wrapped native token.
    function _accounting(address currency) internal view returns (address) {
        return currency == address(0) ? net.weth : currency;
    }

    // --- PancakeSwap MasterChefV3 ---

    function _stake(uint8 slot, uint256 id) internal {
        address chef = cfg.pancakeMasterChefV3;
        bytes memory data =
            abi.encodeWithSignature("safeTransferFrom(address,address,uint256)", address(protector), chef, id);
        _run(_action(slot, data, address(0), 0, address(0), 0));
    }

    function _unstake(uint8 slot, uint256 id) internal {
        bytes memory data = abi.encodeWithSelector(IMasterChefV3.withdraw.selector, id, address(protector));
        _run(_action(slot, data, address(0), 0, address(0), 0));
    }

    function _harvest(uint8 slot, uint256 id) internal {
        bytes memory data = abi.encodeWithSelector(IMasterChefV3.harvest.selector, id, address(protector));
        _run(_action(slot, data, address(0), 0, address(0), 0));
    }

    /// @notice Pending CAKE the reader reports for the Protector, zero when CAKE is not in the basket. Reads only the
    ///         first two of the three returned arrays (tokens, amounts) to keep the decoder small.
    function _reportedCake() internal view returns (uint256 amount) {
        bytes memory call = abi.encodeCall(reader.getTokenBalances, (protector, _getActiveContractFlags()));
        (bool ok, bytes memory result) = address(reader).staticcall(call);
        require(ok, "getTokenBalances");
        (address[] memory tokens, uint256[] memory amounts) = abi.decode(result, (address[], uint256[]));
        for (uint256 i; i < tokens.length; i++) {
            if (tokens[i] == cfg.pancakeCake) amount = amounts[i];
        }
    }
}
