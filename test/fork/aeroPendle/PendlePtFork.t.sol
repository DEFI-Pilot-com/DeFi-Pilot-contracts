// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtectorV2, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {maintenanceReaderProd} from "../../../src/protocolReaders/maintenanceReaderProd.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {LimitOrderData} from "../../../src/interfaces/pendle/IPActionSwapPTV3.sol";
import {IPendleMarketView, IPendleRouterExits, PendleForkStand} from "./AeroPendleForkBase.sol";

/// @dev Lido wstETH, github.com/lidofinance/core (WstETH.sol).
interface IWstEth {
    function getWstETHByStETH(uint256 stEthAmount) external view returns (uint256);
}

/// @notice Pendle PT on Ethereum: a V7 market priced in its asset (sUSDS), the V1 wstETH market priced in its asset
///         or in its yield token, native ETH as input, and the PT life cycle at expiry.
contract PendlePtEthereumForkTest is PendleForkStand {
    uint256 internal constant ETHEREUM_BLOCK = 26286000; // brief's common block, 27.10.2026 18:59 UTC

    // Markets: api-v2.pendle.finance/core/v1/1/markets/active on 27.10.2026; factory(), readTokens() and
    // isMarketAllowed's conditions (gauge whitelist, oracle cardinality, asset type) checked on chain at the block.
    address internal constant SUSDS_MARKET = 0x9C560eBaF78e596cbcC27411d633a74D628dd7dC; // V7, 26.11.2026, $4.7M
    address internal constant WSTETH_MARKET = 0x34280882267ffa6383B363E278B027Be083bBe3b; // V1, 30.12.2027, $4.9M

    // Tokens: DAI, USDS = SY.getTokensIn() of the sUSDS market; WETH, stETH, wstETH = SY.getTokensIn() of the wstETH
    // market (both read at the block); USDC = Circle developers.circle.com/stablecoins/usdc-contract-addresses.
    // Feeds: proxyAddress in reference-data-directory.vercel.app/feeds-mainnet.json (the data of docs.chain.link):
    // dai-usd, usds-usd, usdc-usd, eth-usd, steth-usd, wsteth-usd-calculated.
    address internal constant DAI = 0x6B175474E89094C44Da98b954EedeAC495271d0F;
    address internal constant USDS = 0xdC035D45d973E3EC169d2276DDab16f1e407384F;
    address internal constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address internal constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address internal constant STETH = 0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84;
    address internal constant WSTETH = 0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0;
    address internal constant DAI_FEED = 0xAed0c38402a5d19df6E4c03F4E2DceD6e29c1ee9;
    address internal constant USDS_FEED = 0xfF30586cD0F29eD462364C7e81375FC0C71219b1;
    address internal constant USDC_FEED = 0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6;
    address internal constant WETH_FEED = 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419;
    address internal constant STETH_FEED = 0xCfE54B5cD566aB89272946F602D76Ea879CAb4a8;
    address internal constant WSTETH_FEED = 0x164b276057258d81941e97B0a900D4C7B358bCe0;

    uint256 internal constant PT_DUMP = 300 ether;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ETHEREUM_URL"), ETHEREUM_BLOCK);
        blockSeconds = 12;
    }

    function _deployStablecoinBasket() internal {
        address[] memory tokens = new address[](4);
        address[] memory feeds = new address[](4);
        (tokens[0], feeds[0]) = (DAI, DAI_FEED);
        (tokens[1], feeds[1]) = (USDS, USDS_FEED);
        (tokens[2], feeds[2]) = (USDC, USDC_FEED);
        (tokens[3], feeds[3]) = (WETH, WETH_FEED);
        _deployPendle(ProtocolAddressesConfig.getEthereumMainnetConfig(), USDC, WETH, USDC, address(0), tokens, feeds);
    }

    function _deployEthBasket(bool withStEth) internal {
        address[] memory tokens = new address[](withStEth ? 4 : 3);
        address[] memory feeds = new address[](tokens.length);
        (tokens[0], feeds[0]) = (WSTETH, WSTETH_FEED);
        (tokens[1], feeds[1]) = (USDC, USDC_FEED);
        (tokens[2], feeds[2]) = (WETH, WETH_FEED);
        if (withStEth) (tokens[3], feeds[3]) = (STETH, STETH_FEED);
        _deployPendle(ProtocolAddressesConfig.getEthereumMainnetConfig(), WETH, WETH, USDC, address(0), tokens, feeds);
    }

    function test_SUsdsV7_BuyTopUpPartialAndFullExit() external {
        _deployStablecoinBasket();
        deal(USDS, address(protector), 10_000e18);
        deal(DAI, address(protector), 5000e18);
        _run(_activateContract(PENDLE_SLOT, abi.encode(SUSDS_MARKET)));
        _assertNav(_walletValue(), 10, 10, "registered market");

        _buyPt(SUSDS_MARKET, USDS, 10_000e18);
        assertEq(IERC20Extended(USDS).balanceOf(address(protector)), 0);
        _assertPtNav(SUSDS_MARKET, "after entry with USDS");

        _buyPt(SUSDS_MARKET, DAI, 5000e18);
        assertEq(IERC20Extended(DAI).balanceOf(address(protector)), 0);
        _assertPtNav(SUSDS_MARKET, "after top-up with DAI");

        _sellPt(SUSDS_MARKET, _ptBalance(SUSDS_MARKET) * 2 / 5, USDS);
        _assertPtNav(SUSDS_MARKET, "after partial exit to USDS");

        _sellPt(SUSDS_MARKET, _ptBalance(SUSDS_MARKET), DAI);
        assertEq(_ptBalance(SUSDS_MARKET), 0);
        _assertNav(_walletValue(), 10, 10, "after full exit to DAI");
        assertGt(_nav(), 14_850e6, "exit returned less than 99% of the 15 000 deposited");

        _unbind(PENDLE_SLOT);
        _assertNav(_walletValue(), 10, 10, "after slot removal");
    }

    /// @dev Holding PT to maturity is an accepted strategy (owner, 26.10). After expiry the market refuses swaps, so
    ///      the position can only leave through redemption, allowed since b305e359 (R-PENDLE-2, M15). A matured PT is
    ///      one unit of the SY asset.
    function test_SUsdsV7_PtRedeemedAfterExpiry() external {
        _deployStablecoinBasket();
        deal(USDS, address(protector), 10_000e18);
        _run(_activateContract(PENDLE_SLOT, abi.encode(SUSDS_MARKET)));
        _buyPt(SUSDS_MARKET, USDS, 10_000e18);

        _advanceTo(IPendleMarketView(SUSDS_MARKET).expiry() + 1 days);
        _assertPtNav(SUSDS_MARKET, "matured PT");
        uint256 ptAmount = _ptBalance(SUSDS_MARKET);
        uint256 payout = _redeemPayout(SUSDS_MARKET, ptAmount, USDS);
        bytes memory redeem = _redeemPtData(SUSDS_MARKET, ptAmount, USDS, ptAmount * 995 / 1000);
        _run(_call(PENDLE_SLOT, _one(_pt(SUSDS_MARKET)), _oneAmount(ptAmount), 0, redeem));

        assertEq(_ptBalance(SUSDS_MARKET), 0);
        assertEq(IERC20Extended(USDS).balanceOf(address(protector)), payout, "what the YT and the SY pay");
        // two roundings through the SY rate move the payout off one USDS per PT by about 1e-15
        assertApproxEqRel(payout, ptAmount, 1e3, "PT redeems 1:1 into USDS");
        _assertNav(_walletValue(), 10, 10, "after redemption");
        _unbind(PENDLE_SLOT);
    }

    function test_SUsdsV7_SellAfterExpiryRevertsInMarket() external {
        _deployStablecoinBasket();
        deal(USDS, address(protector), 10_000e18);
        _run(_activateContract(PENDLE_SLOT, abi.encode(SUSDS_MARKET)));
        _buyPt(SUSDS_MARKET, USDS, 10_000e18);
        _advanceTo(IPendleMarketView(SUSDS_MARKET).expiry() + 1 days);

        uint256 ptAmount = _ptBalance(SUSDS_MARKET);
        ProtocolAction memory sell = _call(
            PENDLE_SLOT, _one(_pt(SUSDS_MARKET)), _oneAmount(ptAmount), 0, _sellPtData(SUSDS_MARKET, ptAmount, USDS)
        );
        vm.expectRevert(_bubbled(abi.encodeWithSignature("MarketExpired()")));
        _run(sell);
    }

    /// @dev 69ebeed6: a zero minimum output is no longer accepted, for a purchase, a sale or a redemption.
    function test_SUsdsV7_ZeroMinimumOutputRefused() external {
        _deployStablecoinBasket();
        deal(USDS, address(protector), 10_000e18);
        _run(_activateContract(PENDLE_SLOT, abi.encode(SUSDS_MARKET)));
        ProtocolAction memory buy =
            _call(PENDLE_SLOT, _one(USDS), _oneAmount(10_000e18), 0, _buyPtData(SUSDS_MARKET, USDS, 10_000e18, 0));
        vm.expectRevert(bytes("E_41"));
        _run(buy);

        _buyPt(SUSDS_MARKET, USDS, 10_000e18);
        uint256 ptAmount = _ptBalance(SUSDS_MARKET);
        ProtocolAction memory sell = _call(
            PENDLE_SLOT, _one(_pt(SUSDS_MARKET)), _oneAmount(ptAmount), 0, _sellPtData(SUSDS_MARKET, ptAmount, USDS, 0)
        );
        vm.expectRevert(bytes("E_41"));
        _run(sell);

        _advanceTo(IPendleMarketView(SUSDS_MARKET).expiry() + 1 days);
        ProtocolAction memory redeem = _call(
            PENDLE_SLOT,
            _one(_pt(SUSDS_MARKET)),
            _oneAmount(ptAmount),
            0,
            _redeemPtData(SUSDS_MARKET, ptAmount, USDS, 0)
        );
        vm.expectRevert(bytes("E_41"));
        _run(redeem);
    }

    /// @dev R-PENDLE-1 (H7), fixed in 69ebeed6: after an outsider dumps PT in the block, the market pays the Protector
    ///      more than 1 % below the TWAP value. A minimum at that price is refused by the reader, a minimum near the
    ///      TWAP value by the Pendle router, so the sale waits until the price returns.
    function test_WstEthV1_SaleAfterOutsiderPtDumpRefused() external {
        _deployEthBasket(true);
        deal(WSTETH, address(protector), 5 ether);
        _run(_activateContract(PENDLE_SLOT, abi.encode(WSTETH_MARKET)));
        _buyPt(WSTETH_MARKET, WSTETH, 5 ether);
        uint256 ptAmount = _ptBalance(WSTETH_MARKET);
        _advanceTo(block.timestamp + 1 hours);
        address dumper = makeAddr("PT dumper");
        deal(_pt(WSTETH_MARKET), dumper, PT_DUMP);
        vm.startPrank(dumper);
        IERC20Extended(_pt(WSTETH_MARKET)).approve(router, PT_DUMP);
        LimitOrderData memory noLimit;
        IPendleRouterExits(router).swapExactPtForSy(dumper, WSTETH_MARKET, PT_DUMP, 0, noLimit);
        vm.stopPrank();

        uint256 fairLessHalfPercent = _minTokenOut(WSTETH_MARKET, ptAmount, WSTETH);
        uint256 marketPays = _probeSale(WSTETH_MARKET, ptAmount, WSTETH);
        assertLt(marketPays, fairLessHalfPercent * 990 / 995, "the dump moved the price less than 1 %");

        ProtocolAction memory atDumpedPrice = _call(
            PENDLE_SLOT,
            _one(_pt(WSTETH_MARKET)),
            _oneAmount(ptAmount),
            0,
            _sellPtData(WSTETH_MARKET, ptAmount, WSTETH, marketPays)
        );
        vm.expectRevert(bytes("E_41"));
        _run(atDumpedPrice);

        ProtocolAction memory atFairPrice = _call(
            PENDLE_SLOT, _one(_pt(WSTETH_MARKET)), _oneAmount(ptAmount), 0, _sellPtData(WSTETH_MARKET, ptAmount, WSTETH)
        );
        vm.expectRevert(_bubbled(abi.encodeWithSignature("Error(string)", "Slippage: INSUFFICIENT_TOKEN_OUT")));
        _run(atFairPrice);
    }

    function test_WstEthV1_PricedInAsset_BuyPartialAndFullExit() external {
        _deployEthBasket(true);
        deal(WSTETH, address(protector), 5 ether);
        _run(_activateContract(PENDLE_SLOT, abi.encode(WSTETH_MARKET)));

        _buyPt(WSTETH_MARKET, WSTETH, 5 ether);
        assertEq(IERC20Extended(WSTETH).balanceOf(address(protector)), 0);
        _assertPtNav(WSTETH_MARKET, "after entry, PT priced as stETH");

        _sellPt(WSTETH_MARKET, _ptBalance(WSTETH_MARKET) / 2, WSTETH);
        _assertPtNav(WSTETH_MARKET, "after partial exit to wstETH");

        _sellPt(WSTETH_MARKET, _ptBalance(WSTETH_MARKET), WSTETH);
        assertEq(_ptBalance(WSTETH_MARKET), 0);
        _assertNav(_walletValue(), 10, 10, "after full exit");
        _unbind(PENDLE_SLOT);
    }

    /// @dev The first-generation market answers isExpired() too, so its matured PT leaves through the redemption. A
    ///      matured PT is one stETH, the SY asset; the YT pays it as wstETH at Lido's own rate.
    function test_WstEthV1_PtRedeemedAfterExpiry() external {
        _deployEthBasket(true);
        deal(WSTETH, address(protector), 5 ether);
        _run(_activateContract(PENDLE_SLOT, abi.encode(WSTETH_MARKET)));
        _buyPt(WSTETH_MARKET, WSTETH, 5 ether);
        _advanceTo(IPendleMarketView(WSTETH_MARKET).expiry() + 1 days);
        _refreshFeeds();
        uint256 ptAmount = _ptBalance(WSTETH_MARKET);
        uint256 wstEthForPt = IWstEth(WSTETH).getWstETHByStETH(ptAmount);
        uint256 payout = _redeemPayout(WSTETH_MARKET, ptAmount, WSTETH);

        _run(
            _call(
                PENDLE_SLOT,
                _one(_pt(WSTETH_MARKET)),
                _oneAmount(ptAmount),
                0,
                _redeemPtData(WSTETH_MARKET, ptAmount, WSTETH, wstEthForPt * 995 / 1000)
            )
        );

        assertEq(_ptBalance(WSTETH_MARKET), 0);
        assertEq(IERC20Extended(WSTETH).balanceOf(address(protector)), payout, "what the YT and the SY pay");
        assertApproxEqRel(payout, wstEthForPt, 1e3, "PT redeems 1:1 into stETH, paid as wstETH");
        _assertNav(_walletValue(), 10, 10, "after redemption");
        _unbind(PENDLE_SLOT);
    }

    function test_WstEthV1_PricedInYieldToken_BuyAndExit() external {
        _deployEthBasket(false);
        deal(WSTETH, address(protector), 5 ether);
        _run(_activateContract(PENDLE_SLOT, abi.encode(WSTETH_MARKET)));

        _buyPt(WSTETH_MARKET, WSTETH, 5 ether);
        _assertPtNav(WSTETH_MARKET, "after entry, PT priced as wstETH through SY.previewRedeem");

        _sellPt(WSTETH_MARKET, _ptBalance(WSTETH_MARKET), WSTETH);
        assertEq(_ptBalance(WSTETH_MARKET), 0);
        _assertNav(_walletValue(), 10, 10, "after exit");
        _unbind(PENDLE_SLOT);
    }

    function test_WstEthV1_BuyWithNativeEth() external {
        _deployEthBasket(true);
        vm.deal(address(protector), 3 ether);
        _run(_activateContract(PENDLE_SLOT, abi.encode(WSTETH_MARKET)));

        _buyPt(WSTETH_MARKET, address(0), 3 ether);
        assertEq(address(protector).balance, 0);
        _assertPtNav(WSTETH_MARKET, "after entry with native ETH");

        _sellPt(WSTETH_MARKET, _ptBalance(WSTETH_MARKET), WSTETH);
        _assertNav(_walletValue(), 10, 10, "after exit to wstETH");
        _unbind(PENDLE_SLOT);
    }

    /// @notice What the market pays for the Protector's PT now, on a snapshot that is rolled back.
    function _probeSale(address market, uint256 ptAmount, address tokenOut) internal returns (uint256 amountOut) {
        uint256 snapshot = vm.snapshotState();
        vm.startPrank(address(protector));
        IERC20Extended(_pt(market)).approve(router, ptAmount);
        (bool ok, bytes memory result) = router.call(_sellPtData(market, ptAmount, tokenOut, 0));
        vm.stopPrank();
        require(ok, "sale probe failed");
        amountOut = abi.decode(result, (uint256));
        vm.revertToState(snapshot);
    }
}

/// @notice Pendle PT on Arbitrum: the only registrable market with liquidity, sUSDai, whose SY redeems only to sUSDai.
contract PendlePtArbitrumForkTest is PendleForkStand {
    uint256 internal constant ARBITRUM_BLOCK = 518850000; // brief's common block, 27.10.2026 21:03 UTC

    // api-v2.pendle.finance/core/v1/42161/markets/active on 27.10.2026; SY-sUSDai getTokensOut() = [sUSDai] on chain
    address internal constant SUSDAI_MARKET = 0xf86119a39f8654f38aCBbD5488Bd83F3f51983c8; // V7, 25.02.2027, $6.4M

    // Tokens: USDai = SY.assetInfo() and sUSDai = SY.yieldToken() of the market at the block; USDC = Circle
    // developers.circle.com/stablecoins/usdc-contract-addresses; WETH = wrappedNative of the owner's
    // ProtocolAddressesConfig for Arbitrum.
    // Feeds: proxyAddress in reference-data-directory.vercel.app/feeds-ethereum-mainnet-arbitrum-1.json (the data of
    // docs.chain.link): usdai-usd, usdc-usd, eth-usd and the "L2 Sequencer Uptime Status Feed". Chainlink has no push
    // feed for sUSDai on Arbitrum (only a Data Streams exchange rate), so no basket prices it.
    address internal constant USDAI = 0x0A1a1A107E45b7Ced86833863f482BC5f4ed82EF;
    address internal constant SUSDAI = 0x0B2b2B2076d95dda7817e785989fE353fe955ef9;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDAI_FEED = 0xF3d6b05E69918d71807Ab005791daCcEC5de8C78;
    address internal constant USDC_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant WETH_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant ARBITRUM_SEQUENCER_FEED = 0xFdB631F5EE196F0ed6FAa767959853A9F217697D;

    // Maintenance reader of the Protector, its runtime code (MAINTAINER is an immutable) placed above the production
    // reader, so that the latter keeps READER_INDEX
    address internal constant MAINTENANCE_READER = address(type(uint160).max);
    uint8 internal constant MAINTENANCE_SLOT = 0;
    address internal MAINTAINER = makeAddr("maintainer");
    uint256 internal PLATFORM_PRIVATE_KEY = uint256(keccak256(abi.encodePacked("platform")));

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"), ARBITRUM_BLOCK);
        vm.etch(MAINTENANCE_READER, address(new maintenanceReaderProd(MAINTAINER)).code);
        secondReader = IProtocolReaderV2(MAINTENANCE_READER);
        address[] memory tokens = new address[](3);
        address[] memory feeds = new address[](3);
        (tokens[0], feeds[0]) = (USDAI, USDAI_FEED);
        (tokens[1], feeds[1]) = (USDC, USDC_FEED);
        (tokens[2], feeds[2]) = (WETH, WETH_FEED);
        _deployPendle(
            ProtocolAddressesConfig.getArbitrumMainnetConfig(), USDC, WETH, USDC, ARBITRUM_SEQUENCER_FEED, tokens, feeds
        );
    }

    /// @dev K-3, rewritten to the accepted behaviour «Some positions can be entered but left only through an emergency
    ///      action» (accepted-findings.md; decision 101, 04.11). This SY redeems only to sUSDai, which no basket here
    ///      prices: PT bought for USDai is valued like any PT, the reader refuses the regular sale, and the two roles
    ///      sell it through the maintenance reader in an emergency batch (decision 99, 02.11).
    function test_SUsdaiV7_EnteredPositionLeavesOnlyThroughEmergencyMaintenance() external {
        deal(USDAI, address(protector), 10_000e18);
        _run(_activateContract(PENDLE_SLOT, abi.encode(SUSDAI_MARKET)));
        _buyPt(SUSDAI_MARKET, USDAI, 10_000e18);
        assertEq(IERC20Extended(USDAI).balanceOf(address(protector)), 0);
        _assertPtNav(SUSDAI_MARKET, "after entry with USDai");

        uint256 ptAmount = _ptBalance(SUSDAI_MARKET);
        bytes memory sale = _sellPtData(SUSDAI_MARKET, ptAmount, SUSDAI);
        ProtocolAction memory regularSale = _call(PENDLE_SLOT, _one(_pt(SUSDAI_MARKET)), _oneAmount(ptAmount), 0, sale);
        vm.expectRevert(bytes("E_41"));
        _run(regularSale);

        bytes memory entry = abi.encode(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, router, router);
        uint8[] memory slots = new uint8[](1);
        slots[0] = MAINTENANCE_SLOT;
        bytes4[] memory selectors = new bytes4[](1);
        selectors[0] = bytes4(sale);
        ActionType[] memory types = new ActionType[](1);
        types[0] = ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT;
        vm.prank(MAINTAINER);
        maintenanceReaderProd(MAINTENANCE_READER)
            .changeDataBySelector(slots, selectors, types, _one(router), _one(router));
        ProtocolAction[] memory batch = new ProtocolAction[](3);
        batch[0] = _activateContract(MAINTENANCE_SLOT, abi.encode(keccak256(entry)));
        batch[1] = _call(MAINTENANCE_SLOT, _one(_pt(SUSDAI_MARKET)), _oneAmount(ptAmount), 0, sale);
        batch[2] = _activateContract(MAINTENANCE_SLOT, new bytes(0));
        for (uint256 i; i < batch.length; i++) {
            batch[i].reader_index = READER_INDEX + 1;
        }
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY, protector, keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, batch))
        );
        vm.prank(PILOT);
        protector.performMultipleActions(batch, signature);

        assertEq(_ptBalance(SUSDAI_MARKET), 0, "PT stayed in the Protector");
        assertGe(IERC20Extended(SUSDAI).balanceOf(address(protector)), _minTokenOut(SUSDAI_MARKET, ptAmount, SUSDAI));
        assertEq(protector.reader_data(secondReader, MAINTENANCE_SLOT).length, 0, "maintenance slot left active");
        _assertNav(_walletValue(), 10, 10, "sUSDai is outside the basket, as accepted");
    }
}

/// @notice Pendle PT on Base: apxUSD, the largest market that passes the slot checks on Base.
contract PendlePtBaseForkTest is PendleForkStand {
    uint256 internal constant BASE_BLOCK = 53173000; // brief's common block, 27.10.2026 21:09 UTC

    // api-v2.pendle.finance/core/v1/8453/markets/active on 27.10.2026; SY asset = yield token = apxUSD on chain
    address internal constant APXUSD_MARKET = 0xF5E6cF47eE975600786248cae0A80aB99daF0350; // V7, 05.11.2026, $80k

    // Tokens: apxUSD = SY.assetInfo() of the market at the block (also the API's underlyingAsset); USDC = Circle
    // developers.circle.com/stablecoins/usdc-contract-addresses; WETH = the OP Stack WETH9 predeploy.
    // Feeds: proxyAddress in reference-data-directory.vercel.app/feeds-ethereum-mainnet-base-1.json (the data of
    // docs.chain.link): apxusd-usd-exchange-rate-shared-svr (APXUSD / USD Exchange Rate, 18 decimals; the only APXUSD
    // record there, an SVR one), usdc-usd and the "L2 Sequencer Uptime Status Feed"; ETH / USD is the
    // secondaryProxyAddress of eth-usd-shared-svr-2, the non-SVR proxy that the owner's DeploymentConfigV2 also uses.
    address internal constant APXUSD = 0xD993935E13851dd7517af10687EC7e5022127228;
    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant APXUSD_FEED = 0x2B5f2D558BEb94d2FE5D97f53b564B5e17715c39;
    address internal constant USDC_FEED = 0x7e860098F58bBFC8648a4311b374B1D669a2bc6B;
    address internal constant WETH_FEED = 0x71041dddad3595F9CEd3DcCFBe3D1F4b0a16Bb70;
    address internal constant BASE_SEQUENCER_FEED = 0xBCF85224fc0756B9Fa45aA7892530B47e10b6433;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_BASE_URL"), BASE_BLOCK);
        address[] memory tokens = new address[](3);
        address[] memory feeds = new address[](3);
        (tokens[0], feeds[0]) = (APXUSD, APXUSD_FEED);
        (tokens[1], feeds[1]) = (USDC, USDC_FEED);
        (tokens[2], feeds[2]) = (WETH, WETH_FEED);
        _deployPendle(
            ProtocolAddressesConfig.getBaseMainnetConfig(), USDC, WETH, USDC, BASE_SEQUENCER_FEED, tokens, feeds
        );
    }

    function test_ApxUsdV7_BuyTopUpPartialAndFullExit() external {
        deal(APXUSD, address(protector), 1500e18);
        _run(_activateContract(PENDLE_SLOT, abi.encode(APXUSD_MARKET)));

        _buyPt(APXUSD_MARKET, APXUSD, 1000e18);
        _assertPtNav(APXUSD_MARKET, "after entry");

        _buyPt(APXUSD_MARKET, APXUSD, 500e18);
        assertEq(IERC20Extended(APXUSD).balanceOf(address(protector)), 0);
        _assertPtNav(APXUSD_MARKET, "after top-up");

        _sellPt(APXUSD_MARKET, _ptBalance(APXUSD_MARKET) * 2 / 5, APXUSD);
        _assertPtNav(APXUSD_MARKET, "after partial exit");

        _sellPt(APXUSD_MARKET, _ptBalance(APXUSD_MARKET), APXUSD);
        assertEq(_ptBalance(APXUSD_MARKET), 0);
        _assertNav(_walletValue(), 10, 10, "after full exit");
        _unbind(PENDLE_SLOT);
    }

    /// @dev Same life cycle as on Ethereum: matured PT leaves only through redemption into the SY token.
    function test_ApxUsdV7_PtRedeemedAfterExpiry() external {
        deal(APXUSD, address(protector), 1000e18);
        _run(_activateContract(PENDLE_SLOT, abi.encode(APXUSD_MARKET)));
        _buyPt(APXUSD_MARKET, APXUSD, 1000e18);

        _advanceTo(IPendleMarketView(APXUSD_MARKET).expiry() + 1 days);
        _assertPtNav(APXUSD_MARKET, "matured PT");
        uint256 ptAmount = _ptBalance(APXUSD_MARKET);
        uint256 payout = _redeemPayout(APXUSD_MARKET, ptAmount, APXUSD);
        bytes memory redeem = _redeemPtData(APXUSD_MARKET, ptAmount, APXUSD, ptAmount * 995 / 1000);
        _run(_call(PENDLE_SLOT, _one(_pt(APXUSD_MARKET)), _oneAmount(ptAmount), 0, redeem));

        assertEq(_ptBalance(APXUSD_MARKET), 0);
        assertEq(IERC20Extended(APXUSD).balanceOf(address(protector)), payout, "what the YT and the SY pay");
        assertApproxEqRel(payout, ptAmount, 1e3, "PT redeems 1:1 into apxUSD");
        _assertNav(_walletValue(), 10, 10, "after redemption");
        _unbind(PENDLE_SLOT);
    }
}
