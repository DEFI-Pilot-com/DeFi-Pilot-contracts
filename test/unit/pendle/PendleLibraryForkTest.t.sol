// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {Config, ProtectorV2, ProtectorExtension, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {TokenOutput} from "../../../src/interfaces/pendle/IPActionSwapPTV3.sol";
import {IPMarket} from "../../../src/interfaces/pendle/IPMarket.sol";
import {IPendlePYLpOracle} from "../../../src/interfaces/pendle/IPendlePYLpOracle.sol";
import {ISYToken} from "../../../src/interfaces/pendle/ISYToken.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {PendleTestBase} from "./PendleTestBase.sol";

/// @dev Market and index views PendlePYOracleLib reads, from pendle-core-v2-public.
interface IPMarketState {
    function expiry() external view returns (uint256);
    function observe(uint32[] memory secondsAgos) external view returns (uint216[] memory lnImpliedRateCumulative);
    function _storage()
        external
        view
        returns (
            int128 totalPt,
            int128 totalSy,
            uint96 lastLnImpliedRate,
            uint16 observationIndex,
            uint16 observationCardinality,
            uint16 observationCardinalityNext
        );
}

interface IPendleIndexes {
    function exchangeRate() external view returns (uint256);
    function pyIndexStored() external view returns (uint256);
}

/// @dev Ethereum fork pinned 3 days before the expiry of PT-sUSDe 13AUG2026. Pendle router, oracle, factories and
///      gauge controller from ProtocolAddressesConfig.getEthereumMainnetConfig(); market, tokens and feeds as in
///      the PLANNED proof of concept of 26.10 (PendleDevReaderTest.t.sol at 042740df).
contract PendleLibraryForkTest is PendleTestBase {
    uint256 internal constant FORK_BLOCK = 25_720_000;
    uint256 internal constant EXPIRY = 1_786_579_200;

    address internal constant MARKET = 0x177768caf9D0e036725A51D3f60d7E20F2D4D194;
    address internal constant USDE = 0x4c9EDD5852cd905f086C759E8383e09bff1E68B3;
    address internal constant SUSDE = 0x9D39A5DE30e57443BfF2A8307A4256c8797A3497;
    address internal constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address internal constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;

    address internal constant USDE_FEED = 0xa569d910839Ae8865Da8F8e70FfFb0cBA869F961;
    address internal constant SUSDE_FEED = 0xFF3BC18cCBd5999CE63E788A1c250a88626aD099;
    address internal constant USDC_FEED = 0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6;
    address internal constant WETH_FEED = 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419;

    bytes4 internal constant MARKET_EXPIRED = 0xb2094b59;

    address internal USER = makeAddr("user");

    ProtocolAddressesConfig.Dev1ReaderConfig internal pendle;
    ProtectorV2 internal protectorWithoutUsde;
    address internal sy;
    address internal pt;
    address internal yt;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ETHEREUM_URL"), FORK_BLOCK);
        pendle = ProtocolAddressesConfig.getEthereumMainnetConfig();
        (sy, pt, yt) = IPMarket(MARKET).readTokens();

        reader = new ProdReader2(
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            pendle.pendleRouter,
            pendle.pendleOracle,
            pendle.pendleMarketFactory,
            pendle.pendleMarketFactoryV3,
            pendle.pendleMarketFactoryV4,
            pendle.pendleMarketFactoryV5,
            pendle.pendleMarketFactoryV6,
            pendle.pendleGaugeController,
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
        protector = new ProtectorV2(_buildConfig(true));
        protectorWithoutUsde = new ProtectorV2(_buildConfig(false));
        vm.deal(address(protector), 0);

        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");
        deal(SUSDE, USER, 1000e18);
        vm.prank(USER);
        IERC20Extended(SUSDE).approve(address(protector), type(uint256).max);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1000e18, USER, "");

        // minimum PT output 0.5 % below the TWAP output, as in test/fuzz/readers/PendleForkProperties.t.sol
        uint256 minPtOut = ISYToken(sy).previewDeposit(SUSDE, 900e18) * 1e18
            / IPendlePYLpOracle(pendle.pendleOracle).getPtToSyRate(MARKET, 900) * 995 / 1000;
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(PENDLE_SLOT, abi.encode(MARKET));
        actions[1] = _pendleAction(
            SUSDE,
            900e18,
            _buyCalldata(address(protector), MARKET, minPtOut, _approx(), _input(SUSDE, 900e18), _emptyLimit())
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
    }

    function test_CheckReaderData_LiveMarketAccepted() external view {
        address factory = IPMarket(MARKET).factory();

        assertTrue(
            factory == pendle.pendleMarketFactory || factory == pendle.pendleMarketFactoryV3
                || factory == pendle.pendleMarketFactoryV4 || factory == pendle.pendleMarketFactoryV5
                || factory == pendle.pendleMarketFactoryV6,
            "market of an unconfigured factory"
        );
        assertTrue(reader.checkReaderData(protectorWithoutUsde, PENDLE_SLOT, abi.encode(MARKET)));
    }

    function test_CheckReaderData_PtAddressAsMarketRejected() external view {
        assertFalse(reader.checkReaderData(protectorWithoutUsde, PENDLE_SLOT, abi.encode(pt)));
    }

    /// @dev M-4, fixed in master (9d308b56, decision 136): PT is valued at the 15-minute TWAP alone. The rate is rebuilt
    ///      from the market state as PendlePYOracleLib and MarketMathCore define it: PT in asset is
    ///      1 / e^(lnImpliedRate * timeToExpiry / 365 days), lnImpliedRate the observed cumulative rate over 900 s; no
    ///      haircut while the SY index is not below the PY index.
    function test_GetTokenBalances_PtValuedAtMarketTwap() external view {
        uint256 ptBalance = IERC20Extended(pt).balanceOf(address(protector));
        uint32[] memory secondsAgo = new uint32[](2);
        secondsAgo[0] = 900;
        uint216[] memory cumulative = IPMarketState(MARKET).observe(secondsAgo);
        uint256 timeToExpiry = IPMarketState(MARKET).expiry() - block.timestamp;
        uint256 twapRate = _ptToAssetRate((cumulative[1] - cumulative[0]) / 900, timeToExpiry);

        assertGe(IPendleIndexes(sy).exchangeRate(), IPendleIndexes(yt).pyIndexStored(), "SY index not below PY index");
        assertGt(ptBalance, 900e18, "PT bought below one sUSDe each");
        assertLt(twapRate, 1e18, "PT before expiry at a discount");
        // The exponential carries about 1e-18 of relative error, a wrong window or year moves the rate by over 1e-6
        assertApproxEqRel(_reported(protector, USDE), ptBalance * twapRate / 1e18, 1e4);
    }

    function test_GetTokenBalances_YieldTokenBranchMatchesAssetValue() external {
        uint256 ptBalance = IERC20Extended(pt).balanceOf(address(protector));
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(PENDLE_SLOT, abi.encode(MARKET));
        vm.prank(PILOT);
        protectorWithoutUsde.performMultipleActions(actions, "");
        deal(pt, address(protectorWithoutUsde), ptBalance);

        uint256 reportedSusde = _reported(protectorWithoutUsde, SUSDE);

        assertEq(_reported(protectorWithoutUsde, USDE), 0);
        assertApproxEqRel(IERC4626(SUSDE).convertToAssets(reportedSusde), _reported(protector, USDE), 1e10);
    }

    function test_GetTokenBalances_AfterExpiryPtValuedOneToOne() external {
        uint256 ptBalance = IERC20Extended(pt).balanceOf(address(protector));
        vm.warp(EXPIRY + 1 days);
        vm.roll(block.number + 7200);

        assertEq(_reported(protector, USDE), ptBalance);
    }

    function test_PerformMultipleActions_SaleAfterExpiryRevertsInMarket() external {
        uint256 ptBalance = IERC20Extended(pt).balanceOf(address(protector));
        vm.warp(EXPIRY + 1 days);
        vm.roll(block.number + 7200);
        assertGe(block.timestamp, IPMarketState(MARKET).expiry());

        TokenOutput memory output = _output(SUSDE, IERC4626(SUSDE).convertToShares(ptBalance) * 995 / 1000);
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] =
            _pendleAction(pt, ptBalance, _sellCalldata(address(protector), MARKET, ptBalance, output, _emptyLimit()));
        vm.prank(PILOT);
        vm.expectRevert(abi.encodePacked(MARKET_EXPIRED));
        protector.performMultipleActions(actions, "");
    }

    /// @dev R-PENDLE-2 (M15), fixed in b305e359: after expiry PT is redeemed through the market's YT. A matured PT is
    ///      one USDe of the SY asset: PendleYieldToken pays PT / max(SY.exchangeRate, pyIndexStored) SY, and SY-sUSDe
    ///      is sUSDe one to one, so the payout is worth the PT amount at the sUSDe vault's own rate.
    function test_PerformMultipleActions_AfterExpiryRedeemPtThenUserExitsFully() external {
        uint256 ptBalance = IERC20Extended(pt).balanceOf(address(protector));
        vm.warp(EXPIRY + 1 days);
        vm.roll(block.number + 7200);
        uint256 susdeBefore = IERC20Extended(SUSDE).balanceOf(address(protector));
        uint256 susdeForPt = IERC4626(SUSDE).convertToShares(ptBalance);
        uint256 syRate = IPendleIndexes(sy).exchangeRate();
        uint256 pyIndex = IPendleIndexes(yt).pyIndexStored();
        uint256 syForPt = ptBalance * 1e18 / (syRate > pyIndex ? syRate : pyIndex);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _pendleAction(
            pt, ptBalance, _redeemCalldata(address(protector), yt, ptBalance, _output(SUSDE, susdeForPt * 995 / 1000))
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");

        assertEq(IERC20Extended(pt).balanceOf(address(protector)), 0);
        uint256 paid = IERC20Extended(SUSDE).balanceOf(address(protector)) - susdeBefore;
        assertEq(paid, syForPt, "PT / PY index SY, redeemed one to one into sUSDe");
        // the SY rate is sUSDe's rate rounded down, so the payout is above the exact value by up to PT / rate^2
        assertApproxEqRel(IERC4626(SUSDE).convertToAssets(paid), ptBalance, 1e3);
        vm.warp(block.timestamp + 1); // the action lock (ACTION_LOCK_SECONDS > 0 since 705b0111) ends
        vm.prank(PLATFORM);
        protector.decreaseUserLiquidity(1e18, USER);
        assertEq(protector.LP_TOKEN().balanceOf(USER), 0);
    }

    function test_PerformMultipleActions_RedeemBeforeExpiryRefused() external {
        uint256 ptBalance = IERC20Extended(pt).balanceOf(address(protector));
        assertLt(block.timestamp, EXPIRY);
        uint256 minimum = IERC4626(SUSDE).convertToShares(ptBalance) * 995 / 1000;

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] =
            _pendleAction(pt, ptBalance, _redeemCalldata(address(protector), yt, ptBalance, _output(SUSDE, minimum)));
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_41"));
        protector.performMultipleActions(actions, "");
    }

    /// @dev 2 % below the redemption is below the fair output less ACTION_BALANCE_DELTA_LIMIT (1 %).
    function test_PerformMultipleActions_RedeemWithLowMinimumRefused() external {
        uint256 ptBalance = IERC20Extended(pt).balanceOf(address(protector));
        vm.warp(EXPIRY + 1 days);
        vm.roll(block.number + 7200);
        uint256 lowMinimum = IERC4626(SUSDE).convertToShares(ptBalance) * 98 / 100;

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _pendleAction(
            pt, ptBalance, _redeemCalldata(address(protector), yt, ptBalance, _output(SUSDE, lowMinimum))
        );
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_41"));
        protector.performMultipleActions(actions, "");
    }

    function _buildConfig(bool withUsde) internal view returns (Config memory config) {
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(SUSDE);
        config.accumulated_decrease_expiry_seconds = 1 days;
        config.accumulated_decrease_limit = 5e16;
        config.action_balance_delta_limit = 1e16;
        config.action_balance_rounding_limit = 1e15;
        config.max_mt_total_tvl = 1e30;
        config.hwm_fee_proportion = 5000;
        config.hwm_fee = 1500;
        config.exit_fee = 10;
        config.regular_hwm_fee_cooldown_seconds = 30 days;
        config.action_lock_seconds = 1;
        uint256 offset = withUsde ? 1 : 0;
        config.tokens = new TokenConfig[](3 + offset);
        if (withUsde) config.tokens[0] = _buildTokenConfig(USDE, USDE_FEED);
        config.tokens[offset] = _buildTokenConfig(SUSDE, SUSDE_FEED);
        config.tokens[offset + 1] = _buildTokenConfig(USDC, USDC_FEED);
        config.tokens[offset + 2] = _buildTokenConfig(WETH, WETH_FEED);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.native_wrapper = IERC20Extended(WETH);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(USDC);
    }

    function _buildTokenConfig(address token, address priceFeed) internal view returns (TokenConfig memory) {
        return TokenConfig({
            token: IERC20Extended(token),
            token_decimals: IERC20Extended(token).decimals(),
            price_feed: IChainlinkAggregator(priceFeed),
            heartbeat_minutes: type(uint16).max,
            feed_decimals: IChainlinkAggregator(priceFeed).decimals(),
            is_usd_denominated: true,
            is_synthetic: false
        });
    }

    /// @dev 1e36 / e^x for x = lnImpliedRate * timeToExpiry / 365 days, e^x by its series: three days before expiry
    ///      x is a few thousandths, so the terms after the sixth are below 1e-18.
    function _ptToAssetRate(uint256 lnImpliedRate, uint256 timeToExpiry) internal pure returns (uint256) {
        uint256 x = lnImpliedRate * timeToExpiry / 365 days;
        uint256 term = 1e18;
        uint256 expX = 1e18;
        for (uint256 n = 1; n <= 6; n++) {
            term = term * x / (n * 1e18);
            expX += term;
        }
        return 1e36 / expX;
    }
}
