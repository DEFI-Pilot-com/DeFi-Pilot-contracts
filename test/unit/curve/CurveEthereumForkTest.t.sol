// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtectorExtension, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IRewardContractL1} from "../../../src/interfaces/convex/IRewardContractL1.sol";
import {IStakerL1} from "../../../src/interfaces/convex/IStakerL1.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {CurveForkTestBase} from "./CurveForkTestBase.sol";

interface ICurveEthPool {
    function add_liquidity(uint256[2] calldata amounts, uint256 min_mint_amount) external payable returns (uint256);
    function remove_liquidity(uint256 amount, uint256[2] calldata min_amounts) external returns (uint256[2] memory);
}

interface ICurveNgPool {
    function add_liquidity(uint256[] calldata amounts, uint256 min_mint_amount) external returns (uint256);
    function remove_liquidity(uint256 amount, uint256[] calldata min_amounts) external returns (uint256[] memory);
}

interface ICurveTricryptoPool {
    function add_liquidity(uint256[3] calldata amounts, uint256 min_mint_amount) external returns (uint256);
    function remove_liquidity(uint256 amount, uint256[3] calldata min_amounts) external returns (uint256[3] memory);
    function D() external view returns (uint256);
    function price_scale(uint256 k) external view returns (uint256);
    function totalSupply() external view returns (uint256);
}

/// @dev Withdraws from a Curve pool that pays native ETH and, from the ETH callback, reads the Protector's NAV (as a
///      pilot contract can) and the pool's own get_virtual_price, keeping the revert data of both.
contract EthCallbackNavProbe {
    ProtectorV2 internal immutable protector;
    address internal pool;
    bool public readInside;
    bool public readSucceeded;
    bool public virtualPriceReadSucceeded;
    int256 public navInside;
    bytes public navRevertData;
    bytes public virtualPriceRevertData;

    constructor(ProtectorV2 target) {
        protector = target;
    }

    function addAndRemove(ICurveEthPool curvePool) external payable {
        pool = address(curvePool);
        uint256 lpAmount = curvePool.add_liquidity{value: msg.value}([msg.value, 0], 0);
        curvePool.remove_liquidity(lpAmount, [uint256(0), 0]);
    }

    receive() external payable {
        if (readInside) return;
        readInside = true;
        try protector.getMainTokenTotalBalance() returns (int256 nav) {
            readSucceeded = true;
            navInside = nav;
        } catch (bytes memory reason) {
            navRevertData = reason;
        }
        (bool ok, bytes memory answer) = pool.staticcall(abi.encodeWithSignature("get_virtual_price()"));
        virtualPriceReadSucceeded = ok;
        if (!ok) virtualPriceRevertData = answer;
    }
}

/// @notice Ethereum fork at a pinned block: the Curve and Convex libraries against the live pools. Main token WETH;
///         feeds are Chainlink's, checked by description() at FORK_BLOCK; protocol addresses from
///         ProtocolAddressesConfig.getEthereumMainnetConfig().
contract CurveEthereumForkTest is CurveForkTestBase {
    uint256 internal constant FORK_BLOCK = 26_270_000;

    address internal constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address internal constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address internal constant USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;
    address internal constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;
    address internal constant STETH = 0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84;
    address internal constant WEETH = 0xCd5fE23C85820F7B72D0926FC9b05b43E359b7ee;
    address internal constant CRV = 0xD533a949740bb3306d119CC777fa900bA034cd52;

    address internal constant ETH_USD_FEED = 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419;
    address internal constant USDC_USD_FEED = 0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6;
    address internal constant USDT_USD_FEED = 0x3E7d1eAB13ad0104d2750B8863b489D65364e32D;
    address internal constant BTC_USD_FEED = 0xF4030086522a5bEEa4988F8cA5B36dbC97BeE88c;
    address internal constant STETH_USD_FEED = 0xCfE54B5cD566aB89272946F602D76Ea879CAb4a8;
    address internal constant WEETH_ETH_FEED = 0x5c9C449BbC9a6075A2c061dF312a35fd1E05fF22;
    address internal constant CRV_USD_FEED = 0xCd627aA160A6fA45Eb793D19Ef54f5062F20f33f;

    // stETH/ETH classic pool: pays ETH by raw_call before sending stETH, get_virtual_price has no lock; out of the
    // allow list (DECISIONS 106)
    address internal constant STETH_POOL = 0xDC24316b9AE028F1497c275EB9192a3Ea0f67022;
    // stETH-ng factory pool (Plain2ETHEMA, Vyper 0.3.7: get_virtual_price and remove_liquidity share the lock), item 2
    // of the Ethereum list in curve-whitelist-final-2026-11-06.md
    address internal constant STETH_NG_POOL = 0x21E27a5E5513D6e65C4f830167390997aA84843a;
    address internal constant WEETH_WETH_NG_POOL = 0xDB74dfDD3BB46bE8Ce6C33dC9D82777BCFc3dEd5;
    address internal constant TRICRYPTO_USDC_POOL = 0x7F86Bf177Dd4F3494b841a37e810A34dD56c829B;
    address internal constant TRICRYPTO_USDT_POOL = 0xf5f5B97624542D72A9E06f04804Bf81baA15e2B4;
    // Booster.poolInfo(188) at FORK_BLOCK: lptoken TRICRYPTO_USDT_POOL, crvRewards below, reward period running
    uint256 internal constant TRICRYPTO_USDT_PID = 188;
    address internal constant TRICRYPTO_USDT_REWARDS = 0xb05262D4aaAA38D0Af4AaB244D446ebDb5afd4A7;

    uint8 internal constant CURVE_INDEX = 1;
    uint8 internal constant CONVEX_DEPOSIT_INDEX = 33;
    uint8 internal constant CONVEX_REWARDS_INDEX = 65;

    address internal CURVE_META_REGISTRY = ProtocolAddressesConfig.getEthereumMainnetConfig().curveMetaRegistry;
    address internal CURVE_STABLESWAP_NG_FACTORY =
        ProtocolAddressesConfig.getEthereumMainnetConfig().curveStableswapNgFactory;
    address internal CONVEX_META_REGISTRY = ProtocolAddressesConfig.getEthereumMainnetConfig().convexMetaRegistry;
    address internal CONVEX_BOOSTER = ProtocolAddressesConfig.getEthereumMainnetConfig().convexBooster;

    address internal LP_HOLDER = makeAddr("lp holder");

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ETHEREUM_URL"), FORK_BLOCK);

        reader = new ProdReader2(
            CURVE_META_REGISTRY,
            CURVE_STABLESWAP_NG_FACTORY,
            CONVEX_META_REGISTRY,
            CONVEX_BOOSTER,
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

        protector = new ProtectorV2(_buildConfig());
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");
    }

    /// @dev R-CURVE-2 = XS-6 (H4), closed by the allow list (DECISIONS 106, 108): the stETH pool, whose
    ///      remove_liquidity pays ETH while its unlocked virtual price is inflated, can no longer be stored in a Curve
    ///      slot.
    function test_CheckReaderData_NativeEthStethPoolRefused() external {
        assertFalse(reader.checkReaderData(protector, CURVE_INDEX, abi.encode(STETH_POOL)));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(CURVE_INDEX, abi.encode(STETH_POOL));
        vm.expectRevert(bytes("E_43"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
    }

    /// @dev R-CURVE-2 on the listed native pool: stETH-ng pays ETH inside remove_liquidity too, but get_virtual_price
    ///      holds the same lock (curve-whitelist-final-2026-11-06.md, section 3), so a NAV read from the ETH callback
    ///      reverts instead of settling at a distorted price.
    function test_GetMainTokenTotalBalance_ReadInsideEthCallbackOfListedStethNgPoolReverts() external {
        _activate(CURVE_INDEX, abi.encode(STETH_NG_POOL));
        vm.deal(LP_HOLDER, 100 ether);
        vm.startPrank(LP_HOLDER);
        uint256 lpAmount = ICurveEthPool(STETH_NG_POOL).add_liquidity{value: 100 ether}([uint256(100 ether), 0], 0);
        IERC20Extended(STETH_NG_POOL).transfer(address(protector), lpAmount);
        vm.stopPrank();
        int256 navBefore = protector.getMainTokenTotalBalance();

        EthCallbackNavProbe probe = new EthCallbackNavProbe(protector);
        vm.deal(address(this), 20_000 ether);
        probe.addAndRemove{value: 20_000 ether}(ICurveEthPool(STETH_NG_POOL));

        assertTrue(probe.readInside(), "no ETH callback");
        assertFalse(probe.virtualPriceReadSucceeded(), "get_virtual_price is not locked inside the callback");
        assertFalse(probe.readSucceeded(), "NAV read inside the pool's ETH callback");
        assertEq(probe.navRevertData(), probe.virtualPriceRevertData(), "NAV reverted for another reason");
        assertApproxEqRel(protector.getMainTokenTotalBalance(), navBefore, 0.001e18, "NAV after the callback");
    }

    function test_GetTokenBalances_ListedWeethPoolValuedAtMostAtWhatRemoveLiquidityPays() external {
        _activate(CURVE_INDEX, abi.encode(WEETH_WETH_NG_POOL));
        deal(WETH, LP_HOLDER, 200e18);
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 200e18;
        vm.startPrank(LP_HOLDER);
        IERC20Extended(WETH).approve(WEETH_WETH_NG_POOL, 200e18);
        uint256 lpAmount = ICurveNgPool(WEETH_WETH_NG_POOL).add_liquidity(amounts, 0);
        IERC20Extended(WEETH_WETH_NG_POOL).transfer(address(protector), lpAmount / 2);
        vm.stopPrank();

        uint256 reportedValue = uint256(protector.getMainTokenTotalBalance());
        vm.prank(LP_HOLDER);
        uint256[] memory paid = ICurveNgPool(WEETH_WETH_NG_POOL).remove_liquidity(lpAmount / 2, new uint256[](2));
        uint256 paidValue = paid[0] + protector.getMainTokenValue(_basketIndex(WEETH), paid[1]);

        assertLe(reportedValue, paidValue * 1001 / 1000);
        assertGe(reportedValue, paidValue * 995 / 1000);
    }

    /// @dev H5 (BREAKING_CHANGES 2026-11-05): a tricrypto-NG LP is worth its share of the pool's D, in pool units of
    ///      USDC, at the cheapest oracle price per pool unit (oracle price of a coin over its price_scale); it is not
    ///      above what remove_liquidity pays and, on this pool near the oracle, within the 1 % action limit below it.
    function test_GetTokenBalances_TricryptoValuedAtItsInvariantShareAtTheCheapestCoin() external {
        _activate(CURVE_INDEX, abi.encode(TRICRYPTO_USDC_POOL));
        deal(USDC, LP_HOLDER, 100_000e6);
        vm.startPrank(LP_HOLDER);
        IERC20Extended(USDC).approve(TRICRYPTO_USDC_POOL, 100_000e6);
        uint256 lpAmount = ICurveTricryptoPool(TRICRYPTO_USDC_POOL).add_liquidity([uint256(100_000e6), 0, 0], 0);
        IERC20Extended(TRICRYPTO_USDC_POOL).transfer(address(protector), lpAmount / 2);
        vm.stopPrank();

        ICurveTricryptoPool pool = ICurveTricryptoPool(TRICRYPTO_USDC_POOL);
        uint256 unitUsd = Math.min(
            _usd(USDC_USD_FEED),
            Math.min(_usd(BTC_USD_FEED) * 1e18 / pool.price_scale(0), _usd(ETH_USD_FEED) * 1e18 / pool.price_scale(1))
        );
        uint256 expectedUsd = lpAmount / 2 * pool.D() / pool.totalSupply() * unitUsd / 1e18;
        uint256 reportedUsd = uint256(protector.getMainTokenTotalBalance()) * _usd(ETH_USD_FEED) / 1e18;
        vm.prank(LP_HOLDER);
        uint256[3] memory paid = pool.remove_liquidity(lpAmount / 2, [uint256(0), 0, 0]);
        uint256 paidUsd = paid[0] * 1e12 * _usd(USDC_USD_FEED) / 1e18 + paid[1] * 1e10 * _usd(BTC_USD_FEED) / 1e18
            + paid[2] * _usd(ETH_USD_FEED) / 1e18;

        assertApproxEqRel(reportedUsd, expectedUsd, 0.0001e18, "against the share of D");
        assertLe(reportedUsd, paidUsd, "above what remove_liquidity pays");
        assertGe(reportedUsd, paidUsd * 99 / 100, "more than the action limit below the exit");
    }

    function test_PerformMultipleActions_ConvexStakeKeepsValueAndClaimPaysReportedCrv() external {
        _activate(CURVE_INDEX, abi.encode(TRICRYPTO_USDT_POOL));
        deal(WETH, LP_HOLDER, 10e18);
        vm.startPrank(LP_HOLDER);
        IERC20Extended(WETH).approve(TRICRYPTO_USDT_POOL, 10e18);
        uint256 lpAmount = ICurveTricryptoPool(TRICRYPTO_USDT_POOL).add_liquidity([uint256(0), 0, 10e18], 0);
        IERC20Extended(TRICRYPTO_USDT_POOL).transfer(address(protector), lpAmount);
        vm.stopPrank();
        int256 navWithFreeLp = protector.getMainTokenTotalBalance();

        ProtocolAction[] memory actions = new ProtocolAction[](3);
        actions[0] = _activateContract(CONVEX_DEPOSIT_INDEX, abi.encode(TRICRYPTO_USDT_PID));
        actions[1] = _activateContract(CONVEX_REWARDS_INDEX, abi.encode(TRICRYPTO_USDT_REWARDS));
        actions[2] = _action(
            CONVEX_DEPOSIT_INDEX,
            TRICRYPTO_USDT_POOL,
            lpAmount,
            abi.encodeCall(IStakerL1.deposit, (TRICRYPTO_USDT_PID, lpAmount, true))
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");

        assertEq(IERC20Extended(TRICRYPTO_USDT_REWARDS).balanceOf(address(protector)), lpAmount);
        assertApproxEqAbs(protector.getMainTokenTotalBalance(), navWithFreeLp, 2);

        vm.warp(block.timestamp + 1 days);
        (uint256 reportedCrv,) = _reported(CONVEX_REWARDS_INDEX, CRV);
        assertGt(reportedCrv, 0, "nothing accrued, nothing to compare");

        actions = new ProtocolAction[](1);
        actions[0] = _action(
            CONVEX_REWARDS_INDEX, address(0), 0, abi.encodeCall(IRewardContractL1.getReward, (address(protector), true))
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");

        assertEq(IERC20Extended(CRV).balanceOf(address(protector)), reportedCrv);
    }

    /// @dev USD price (1e18) of one whole token from an 8-decimal Chainlink USD feed.
    function _usd(address feed) internal view returns (uint256) {
        (, int256 answer,,,) = IChainlinkAggregator(feed).latestRoundData();
        return uint256(answer) * 1e10;
    }

    function _basketIndex(address token) internal view returns (uint8 index) {
        while (address(protector.getToken(index).token) != token) index++;
    }

    function _buildConfig() internal view returns (Config memory config) {
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(WETH);
        config.native_wrapper = IERC20Extended(WETH);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(USDC);
        config.action_lock_seconds = 1;
        config.accumulated_decrease_expiry_seconds = 1 days;
        config.accumulated_decrease_limit = 0.05e18;
        config.action_balance_delta_limit = 0.01e18;
        config.action_balance_rounding_limit = 0.001e18;
        config.max_mt_total_tvl = type(uint128).max;
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);

        address[2][7] memory tokens = [
            [WETH, ETH_USD_FEED],
            [USDC, USDC_USD_FEED],
            [USDT, USDT_USD_FEED],
            [WBTC, BTC_USD_FEED],
            [STETH, STETH_USD_FEED],
            [WEETH, WEETH_ETH_FEED],
            [CRV, CRV_USD_FEED]
        ];
        config.tokens = new TokenConfig[](tokens.length);
        for (uint256 i; i < tokens.length; i++) {
            config.tokens[i] = TokenConfig({
                token: IERC20Extended(tokens[i][0]),
                token_decimals: IERC20Extended(tokens[i][0]).decimals(),
                price_feed: IChainlinkAggregator(tokens[i][1]),
                heartbeat_minutes: type(uint16).max,
                feed_decimals: IChainlinkAggregator(tokens[i][1]).decimals(),
                is_usd_denominated: tokens[i][1] != WEETH_ETH_FEED,
                is_synthetic: false
            });
            for (uint256 j = i; j > 0 && config.tokens[j].token < config.tokens[j - 1].token; j--) {
                (config.tokens[j], config.tokens[j - 1]) = (config.tokens[j - 1], config.tokens[j]);
            }
        }
    }
}
