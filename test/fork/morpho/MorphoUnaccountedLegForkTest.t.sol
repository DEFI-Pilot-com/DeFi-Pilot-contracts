// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {IMorphoBase, MarketParams} from "../../../src/interfaces/morpho/IMorphoMarket.sol";
import {AuxRateReader} from "../../../src/protocolReaders/AuxRateReader.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {MorphoForkBase} from "./MorphoForkBase.sol";

/// @notice Morpho Blue markets with a leg in an aux token whose slot is no longer active (78732101). Morpho Blue lets
///         anyone call supply and supplyCollateral on behalf of any address, and only borrow, withdraw and
///         withdrawCollateral need the position owner's authorization (Morpho.sol, _isSenderAuthorized).
contract MorphoUnaccountedLegForkTest is MorphoForkBase {
    uint256 internal constant FORK_BLOCK = 518_850_000;

    // docs.morpho.org/developers/contracts/addresses (Arbitrum)
    address internal constant MORPHO = 0x6c247b1F6182318877311737BaC0844bAa518F5e;
    address internal constant VAULT_V2_FACTORY = 0x6b46fa3cc9EBF8aB230aBAc664E37F2966Bf7971;
    // developers.uniswap.org deployments (Arbitrum): Universal Router, Permit2
    address internal constant UNIVERSAL_ROUTER = 0xA51afAFe0263b40EdaEf0Df8781eA9aa03E381a3;
    address internal constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    // Chainlink L2 sequencer uptime feed, as in DeploymentConfigV2.getArbitrumMainnetConfig
    address internal constant SEQUENCER_FEED = 0xFdB631F5EE196F0ed6FAa767959853A9F217697D;

    // Tokens as returned by Morpho.idToMarketParams of the markets below
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant WSTETH = 0x5979D7b546E38E414F7E9822514be443A4800529;
    address internal constant USDT0 = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;

    // Chainlink Reference Data Directory (Arbitrum); description() read at FORK_BLOCK
    address internal constant USDC_USD_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant ETH_USD_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    // "WSTETH / ETH", 18 decimals
    address internal constant WSTETH_ETH_FEED = 0xb523AE262D20A936BC152e6023996e46FDC2A95D;
    // "USDT / USD", USD₮0 priced as USDT
    address internal constant USDT_USD_FEED = 0x3f3f5dF88dC9F13eac63DF89EC16ef6e7E25DdE7;

    // Morpho Blue markets of the Arbitrum allow-list; Morpho.market read at FORK_BLOCK
    // loan USDC, collateral wstETH, LLTV 86 %: 1 165 300 USDC supplied, 1 038 914 borrowed
    bytes32 internal constant WSTETH_USDC = 0x33e0c8ab132390822b07e5dc95033cf250c963153320b7ffca73220664da2ea0;
    // loan USD₮0, collateral WETH, LLTV 86 %: 63 974 USD₮0 supplied, 57 719 borrowed
    bytes32 internal constant WETH_USDT0 = 0xac6a118134cc4208a22534b041a83f4ac5ca42e2ab9ea732ee53c44b7deebc62;
    // loan USD₮0, collateral wstETH, LLTV 86 %: 80 720 USD₮0 supplied, 66 528 borrowed
    bytes32 internal constant WSTETH_USDT0 = 0x209fa1520640f664f59f7c1f955d52e8b81ead826edf439b48254d21d24b97a9;

    uint8 internal constant WSTETH_AUX_INDEX = 0;
    uint8 internal constant USDT0_AUX_INDEX = 1;
    uint8 internal constant AUX_READER_INDEX = 1;

    address internal OUTSIDER = makeAddr("outsider");

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"), FORK_BLOCK);
        TokenConfig[] memory tokens = new TokenConfig[](2);
        tokens[0] = _token(USDC, USDC_USD_FEED, true);
        tokens[1] = _token(WETH, ETH_USD_FEED, true);
        withAuxReader = true;
        _deployStand(MORPHO, VAULT_V2_FACTORY, UNIVERSAL_ROUTER, PERMIT2, USDC, WETH, SEQUENCER_FEED, tokens);

        AuxRateReader.AuxFeed[] memory feeds = new AuxRateReader.AuxFeed[](1);
        feeds[0] = AuxRateReader.AuxFeed(IChainlinkAggregator(WSTETH_ETH_FEED), HEARTBEAT_MINUTES);
        _listAux(WSTETH, false, feeds);
        feeds[0] = AuxRateReader.AuxFeed(IChainlinkAggregator(USDT_USD_FEED), HEARTBEAT_MINUTES);
        _listAux(USDT0, true, feeds);
    }

    /// @dev R-LEND-12, collateral leg: one wei of wstETH posted by an outsider must not take the USDC supply out of
    ///      NAV.
    function test_UnaccountedCollateral_OutsiderDustKeepsLenderSupplyAndExit() external {
        MarketParams memory mp = _params(WSTETH_USDC);
        _give(USDC, 10_000e6);
        ProtocolAction[] memory enter = new ProtocolAction[](3);
        enter[0] = _activateContract(MARKET_INDEX, abi.encode(WSTETH_USDC));
        enter[1] = _supply(MARKET_INDEX, mp, 10_000e6);
        enter[2] = _auxSlot(WSTETH_AUX_INDEX, "");
        _run(enter);
        int256 navBefore = protector.getMainTokenTotalBalance();

        deal(WSTETH, OUTSIDER, 1);
        vm.startPrank(OUTSIDER);
        IERC20Extended(WSTETH).approve(MORPHO, 1);
        IMorphoBase(MORPHO).supplyCollateral(mp, 1, address(protector), "");
        vm.stopPrank();
        int256 navWithDust = protector.getMainTokenTotalBalance();

        (uint256 shares,,) = _position(mp);
        uint256 payout = _supplyExit(mp);
        ProtocolAction[] memory exit = new ProtocolAction[](2);
        exit[0] = _withdraw(MARKET_INDEX, mp, 0, shares);
        exit[1] = _activateContract(MARKET_INDEX, "");
        _run(exit);

        (,, uint256 collateral) = _position(mp);
        assertEq(collateral, 1, "the outsider's wei stays in the position");
        assertEq(navWithDust, navBefore, "NAV did not move");
        assertApproxEqAbs(navBefore, int256(payout), NAV_TOLERANCE, "NAV is the supply's exit");
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), payout);
        assertEq(uint256(_flags()) & (1 << MARKET_INDEX), 0, "slot freed");
    }

    /// @dev R-LEND-12, loan-token leg: one USD₮0 supplied by an outsider must not take the WETH collateral out of NAV.
    function test_UnaccountedLoanToken_OutsiderSupplyKeepsCollateralAndExit() external {
        MarketParams memory mp = _params(WETH_USDT0);
        _give(WETH, 1 ether);
        ProtocolAction[] memory enter = new ProtocolAction[](3);
        enter[0] = _activateContract(MARKET_INDEX, abi.encode(WETH_USDT0));
        enter[1] = _supplyCollateral(MARKET_INDEX, mp, 1 ether);
        enter[2] = _auxSlot(USDT0_AUX_INDEX, "");
        _run(enter);
        int256 navBefore = protector.getMainTokenTotalBalance();

        deal(USDT0, OUTSIDER, 1e6);
        vm.startPrank(OUTSIDER);
        IERC20Extended(USDT0).approve(MORPHO, 1e6);
        IMorphoBase(MORPHO).supply(mp, 1e6, 0, address(protector), "");
        vm.stopPrank();
        int256 navWithDust = protector.getMainTokenTotalBalance();

        ProtocolAction[] memory exit = new ProtocolAction[](2);
        exit[0] = _withdrawCollateral(MARKET_INDEX, mp, 1 ether);
        exit[1] = _activateContract(MARKET_INDEX, "");
        _run(exit);

        (uint256 supplyShares,, uint256 collateral) = _position(mp);
        assertGt(supplyShares, 0, "the outsider's supply stays in the position");
        assertEq(collateral, 0);
        assertEq(navWithDust, navBefore, "NAV did not move");
        assertApproxEqAbs(navBefore, int256(_convert(WETH, 1 ether, USDC)), NAV_TOLERANCE, "NAV is the collateral");
        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), 1 ether, "collateral back");
        assertEq(uint256(_flags()) & (1 << MARKET_INDEX), 0, "slot freed");
    }

    /// @dev R-LEND-1: once the collateral aux slot is gone, the USDC debt of the market still lowers NAV.
    function test_CollateralAuxRemoved_DebtStaysInNav() external {
        MarketParams memory mp = _params(WSTETH_USDC);
        deal(WSTETH, address(protector), 3 ether);
        ProtocolAction[] memory enter = new ProtocolAction[](3);
        enter[0] = _activateContract(MARKET_INDEX, abi.encode(WSTETH_USDC));
        enter[1] = _supplyCollateral(MARKET_INDEX, mp, 3 ether);
        enter[2] = _borrow(MARKET_INDEX, mp, 2_000e6);
        _run(enter);

        _runReverts(_auxSlot(WSTETH_AUX_INDEX, ""), bytes("E_55"));
        ProtocolAction[] memory drop = new ProtocolAction[](1);
        drop[0] = _auxSlot(WSTETH_AUX_INDEX, "");
        bytes memory signature = _emergencySignature(drop);
        vm.prank(PILOT);
        protector.performMultipleActions(drop, signature);

        address[] memory tokens = new address[](1);
        int256[] memory amounts = new int256[](1);
        (tokens[0], amounts[0]) = (USDC, -int256(_debtExit(mp)));
        int256 expected = _nav(tokens, amounts);
        assertApproxEqAbs(expected, 0, NAV_TOLERANCE, "borrowed USDC held against the same USDC debt");
        _assertNav(expected, "debt kept, collateral skipped");
    }

    /// @dev V22-LEND-1, emergency path, accepted (decision 137, accepted-findings "An emergency action may leave the
    ///      NAV incomplete"): a debt in a loan token that left accounting empties the whole market report, the
    ///      accounted WETH collateral included; NAV is the basket wallet alone, without the borrowed USD₮0 that left
    ///      accounting with its aux slot.
    function test_LoanTokenAuxRemoved_MarketLeavesNav() external {
        MarketParams memory mp = _params(WETH_USDT0);
        _give(WETH, 1 ether);
        ProtocolAction[] memory enter = new ProtocolAction[](3);
        enter[0] = _activateContract(MARKET_INDEX, abi.encode(WETH_USDT0));
        enter[1] = _supplyCollateral(MARKET_INDEX, mp, 1 ether);
        enter[2] = _borrow(MARKET_INDEX, mp, 1_000e6);
        _run(enter);

        ProtocolAction[] memory drop = new ProtocolAction[](1);
        drop[0] = _auxSlot(USDT0_AUX_INDEX, "");
        bytes memory signature = _emergencySignature(drop);
        vm.prank(PILOT);
        protector.performMultipleActions(drop, signature);

        address[] memory tokens = new address[](1);
        int256[] memory amounts = new int256[](1);
        (tokens[0], amounts[0]) = (USDT0, -int256(IERC20Extended(USDT0).balanceOf(address(protector))));
        _assertNav(_nav(tokens, amounts), "collateral, debt and the borrowed USDT0 left NAV, the basket wallet stays");
    }

    /// @dev V22-LEND-1 = R-LEND-7, regular path, accepted as Low (decisions 142, 164): both aux slots are dropped while
    ///      the market is empty, the pilot posts wstETH for the Protector from its own wallet (supplyCollateral takes
    ///      any onBehalf) and borrows USD₮0 in a regular batch; the loan and the debt both stay out of NAV.
    function test_BothAuxDropped_RegularBorrowOfUnaccountedLoanTokenStaysOutOfNav() external {
        MarketParams memory mp = _params(WSTETH_USDT0);
        ProtocolAction[] memory setup = new ProtocolAction[](3);
        setup[0] = _activateContract(MARKET_INDEX, abi.encode(WSTETH_USDT0));
        setup[1] = _auxSlot(WSTETH_AUX_INDEX, "");
        setup[2] = _auxSlot(USDT0_AUX_INDEX, "");
        _run(setup);

        deal(WSTETH, PILOT, 3 ether);
        vm.startPrank(PILOT);
        IERC20Extended(WSTETH).approve(MORPHO, 3 ether);
        IMorphoBase(MORPHO).supplyCollateral(mp, 3 ether, address(protector), "");
        vm.stopPrank();

        int256 navBefore = protector.getMainTokenTotalBalance();
        uint256 usdt0Before = IERC20Extended(USDT0).balanceOf(address(protector));
        _run(_borrow(MARKET_INDEX, mp, 5_000e6));

        assertEq(IERC20Extended(USDT0).balanceOf(address(protector)) - usdt0Before, 5_000e6, "the loan is paid out");
        _assertNav(navBefore, "neither the loan nor the debt reaches NAV");
    }

    function _auxSlot(uint8 auxIndex, bytes memory readerData) internal pure returns (ProtocolAction memory action) {
        action = _activateContract(auxIndex, readerData);
        action.reader_index = AUX_READER_INDEX;
    }

    function _emergencySignature(ProtocolAction[] memory actions) internal returns (bytes memory) {
        (, uint256 platformKey) = makeAddrAndKey("platform");
        return ConfirmationSignatures.signConfirmationWithNonce(
            platformKey, protector, keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions))
        );
    }
}
