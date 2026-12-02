// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Config, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {AuxRateReader} from "../../../src/protocolReaders/AuxRateReader.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {CoreForkBase} from "./CoreForkBase.sol";

/// @notice Aux tokens on Arbitrum: a fresh AuxRateReader registry next to the production ProdReader1, ARB (one feed)
///         and wstETH (wstETH/ETH × ETH/USD) listed with their live Chainlink feeds, a USDC Protector.
contract CoreAuxArbitrumForkTest is CoreForkBase {
    // block pinned by the brief of 27.10.2026 (Alchemy RPC from .env)
    uint256 internal constant FORK_BLOCK = 518850000;
    // sources: see CoreArbitrumFork.t.sol; ARB: aave-address-book AaveV3Arbitrum ARB_UNDERLYING;
    // ARB/USD: Chainlink reference-data-directory feeds-ethereum-mainnet-arbitrum-1.json, path arb-usd
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant WSTETH = 0x5979D7b546E38E414F7E9822514be443A4800529;
    address internal constant ARB = 0x912CE59144191C1204E64559FE8253a0e49E6548;
    address internal constant USDC_USD = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant ETH_USD = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant WSTETH_ETH = 0xb523AE262D20A936BC152e6023996e46FDC2A95D;
    address internal constant ARB_USD = 0xb2A824043730FE05F3DA2efaFa1CBbe83fa548D6;
    address internal constant SEQUENCER_FEED = 0xFdB631F5EE196F0ed6FAa767959853A9F217697D;

    uint8 internal constant ARB_AUX = 0;
    uint8 internal constant WSTETH_AUX = 1;
    // gates are wide multiples around the live price, as BREAKING_CHANGES 2026-09-22 advises
    uint256 internal constant ARB_MIN = 0.01e18;
    uint256 internal constant ARB_MAX = 100e18;

    AuxRateReader internal auxReader;
    address internal auxAdmin = makeAddr("aux registry admin");
    address internal outsider = makeAddr("outsider");
    uint8 internal auxIndex;
    uint8 internal prodIndex;

    function setUp() external {
        _forkWithProductionReader("ALCHEMY_ARBITRUM_URL", FORK_BLOCK);
        ethUsdFeed = ETH_USD;
        auxReader = new AuxRateReader(auxAdmin);
        _list(ARB, _feeds(ARB_USD, address(0)), ARB_MIN, ARB_MAX);
        _list(WSTETH, _feeds(WSTETH_ETH, ETH_USD), 100e18, 100_000e18);

        Coin[] memory basket = new Coin[](2);
        basket[0] = Coin(USDC, USDC_USD, true);
        basket[1] = Coin(WETH, ETH_USD, true);
        Config memory config = _config(basket, USDC, WETH, USDC, SEQUENCER_FEED);
        address[] memory readers = new address[](2);
        readers[0] = address(reader);
        readers[1] = address(auxReader);
        _setReaders(config, readers, address(auxReader));
        _deploy(config);
        auxIndex = _readerIndex(address(auxReader));
        prodIndex = _readerIndex(address(reader));
        _enterExact(holder, 100_000e6);
    }

    function _feeds(address first, address next) internal pure returns (address[] memory feeds) {
        feeds = new address[](next == address(0) ? 1 : 2);
        feeds[0] = first;
        if (next != address(0)) feeds[1] = next;
    }

    function _list(address token, address[] memory feeds, uint256 minPrice, uint256 maxPrice) internal {
        AuxRateReader.AuxFeed[] memory chain = new AuxRateReader.AuxFeed[](feeds.length);
        for (uint256 i; i < feeds.length; i++) {
            chain[i] = AuxRateReader.AuxFeed(IChainlinkAggregator(feeds[i]), HEARTBEAT_MINUTES);
        }
        uint8 decimals = IERC20Extended(token).decimals();
        vm.prank(auxAdmin);
        auxReader.addAuxToken(IERC20Extended(token), false, decimals, true, minPrice, maxPrice, chain);
    }

    function _activateArb() internal {
        _run(_activate(auxIndex, ARB_AUX, hex"00"));
        auxCoins.push(AuxCoin(ARB, _feeds(ARB_USD, address(0)), true));
    }

    /// @dev Payout by the owner's rules (HWM fee on the whole position first, then the exit fee) at the independent
    ///      NAV, which differs from the Protector's by the floor of each conversion.
    function _quoteExit(address user, uint256 points) internal view returns (uint256) {
        uint256 df = uint256(_expectedNav()) * DISCOUNT_FACTOR_SCALE / _lp().totalSupply();
        uint256 balance = _lp().balanceOf(user);
        (uint256 hwm,) = protector.hwm_registry(user);
        uint256 value = balance * df / DISCOUNT_FACTOR_SCALE;
        if (value > hwm) balance -= Math.mulDiv(value - hwm, HWM_FEE * DISCOUNT_FACTOR_SCALE, FEE_SCALE * df);
        uint256 burned = balance * points / POINTS_SCALE;
        return (burned - burned * EXIT_FEE / FEE_SCALE) * df / DISCOUNT_FACTOR_SCALE;
    }

    function _paidOnExit(address user, uint256 points) internal returns (uint256 paid) {
        _waitLock();
        uint256 before = IERC20Extended(USDC).balanceOf(user);
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(points, user);
        paid = IERC20Extended(USDC).balanceOf(user) - before;
    }

    function test_Aux_ListActivateValueAndRemove() external {
        (uint256 minPrice, uint256 maxPrice) = auxReader.getAuxTokenBounds(ARB_AUX);
        assertEq(minPrice, ARB_MIN, "gate lower bound");
        assertEq(maxPrice, ARB_MAX, "gate upper bound");
        deal(ARB, address(protector), 20_000 ether);
        // owner decision 91: a token outside the basket and without an active aux slot is not in NAV
        _assertNavExact("ARB held without an active slot");
        assertEq(address(protector.getAuxTokensInfo(false)[ARB_AUX]), address(0), "slot inactive");

        _activateArb();
        assertEq(address(protector.getAuxTokensInfo(false)[ARB_AUX]), ARB, "slot active");
        uint256 expectedRate = Math.mulDiv(
            _price(ARB_USD) * 1e45,
            10 ** (6 + IChainlinkAggregator(USDC_USD).decimals()),
            10 ** IChainlinkAggregator(ARB_USD).decimals() * _price(USDC_USD) * 1e18
        );
        assertApproxEqAbs(protector.getAuxRate(ARB_AUX), expectedRate, 1, "rate = ARB/USD over USDC/USD, scale 1e45");
        assertGt(_auxValue(auxCoins[0], 20_000 ether), 0, "ARB has value");
        _assertNav("ARB counted at the registry price");

        // the ARB value is growth above the holder's HWM, so the exit also crystallises the HWM fee (owner answer E-6)
        uint256 expected = _quoteExit(holder, POINTS_SCALE / 2);
        assertApproxEqAbs(_paidOnExit(holder, POINTS_SCALE / 2), expected, 3, "the exit pays the share of ARB too");

        // a regular batch can not drop a held aux token out of NAV: the activation type allows no decrease
        vm.expectRevert(bytes("E_55"));
        _run(_activate(auxIndex, ARB_AUX, ""));

        _run(_activate(auxIndex, WSTETH_AUX, hex"00"));
        int256 navWithEmptySlot = protector.getMainTokenTotalBalance();
        _run(_activate(auxIndex, WSTETH_AUX, ""));
        assertEq(protector.getMainTokenTotalBalance(), navWithEmptySlot, "an empty aux slot comes and goes freely");
        assertEq(address(protector.getAuxTokensInfo(false)[WSTETH_AUX]), address(0), "wstETH slot removed");
    }

    function test_Aux_ActivationRefusesBasketDisabledUnknownAndMalformed() external {
        _list(WETH, _feeds(ETH_USD, address(0)), 100e18, 100_000e18);

        vm.expectRevert(bytes("E_43"));
        _run(_activate(auxIndex, 2, hex"00"));

        vm.prank(auxAdmin);
        auxReader.setAuxTokenEnabled(WSTETH_AUX, false);
        vm.expectRevert(bytes("E_43"));
        _run(_activate(auxIndex, WSTETH_AUX, hex"00"));

        vm.expectRevert(bytes("E_43"));
        _run(_activate(auxIndex, 3, hex"00"));

        vm.expectRevert(bytes("E_43"));
        _run(_activate(auxIndex, ARB_AUX, hex"01"));

        vm.expectRevert(bytes("E_43"));
        _run(_activate(auxIndex, ARB_AUX, hex"0000"));

        _activateArb();
        assertEq(address(protector.getAuxTokensInfo(false)[ARB_AUX]), ARB, "a valid activation still passes");
    }

    function test_Aux_RegistryChangesOnlyByAdmin() external {
        AuxRateReader.AuxFeed[] memory chain = new AuxRateReader.AuxFeed[](1);
        chain[0] = AuxRateReader.AuxFeed(IChainlinkAggregator(ETH_USD), HEARTBEAT_MINUTES);
        address[3] memory strangers = [PILOT, PLATFORM, outsider];
        for (uint256 i; i < strangers.length; i++) {
            vm.startPrank(strangers[i]);
            vm.expectRevert(bytes("ARR: not admin"));
            auxReader.addAuxToken(IERC20Extended(WETH), false, 18, true, 1e18, 1e24, chain);
            vm.expectRevert(bytes("ARR: not admin"));
            auxReader.setAuxTokenFeeds(ARB_AUX, true, chain);
            vm.expectRevert(bytes("ARR: not admin"));
            auxReader.setAuxTokenBounds(ARB_AUX, 1, 2);
            vm.expectRevert(bytes("ARR: not admin"));
            auxReader.setAuxTokenEnabled(ARB_AUX, false);
            vm.stopPrank();
        }

        vm.startPrank(auxAdmin);
        vm.expectRevert(bytes("ARR: bad token"));
        auxReader.addAuxToken(IERC20Extended(ARB), false, 18, true, ARB_MIN, ARB_MAX, chain);
        vm.expectRevert(bytes("ARR: decimals"));
        auxReader.addAuxToken(IERC20Extended(WETH), false, 6, true, 1e18, 1e24, chain);
        vm.expectRevert(bytes("ARR: out of bounds"));
        auxReader.addAuxToken(IERC20Extended(WETH), false, 18, true, 1e18, 2e18, chain);
        // a new feed chain must land inside the current gate: ETH/USD is far above the ARB bracket
        vm.expectRevert(bytes("ARR: out of bounds"));
        auxReader.setAuxTokenFeeds(ARB_AUX, true, chain);
        vm.stopPrank();
    }

    function test_Aux_PositionInAuxTokenOnAave() external {
        _activateArb();
        deal(ARB, address(protector), 10_000 ether);
        aaveOn = true;
        ProtocolAction[] memory open = new ProtocolAction[](2);
        open[0] = _activate(prodIndex, AAVE_INDEX, hex"00");
        open[1] = _aaveSupply(ARB, 6_000 ether);
        _batch(open);
        (address aArb,) = _aaveTokens(ARB);
        // Aave v3.5 rounds the scaled supply and balanceOf in favour of the pool
        assertApproxEqAbs(IERC20Extended(aArb).balanceOf(address(protector)), 6_000 ether, 2, "aARB");
        _assertNav("ARB in Aave valued through the aux registry");

        vm.warp(vm.getBlockTimestamp() + 1 days);
        _assertNav("aARB after a day of interest");

        _run(_aaveWithdraw(ARB, type(uint256).max));
        assertEq(IERC20Extended(aArb).balanceOf(address(protector)), 0, "aARB withdrawn");
        assertGe(IERC20Extended(ARB).balanceOf(address(protector)), 10_000 ether, "ARB back with its interest");
        _assertNav("ARB position closed");
    }

    /// @notice Owner decisions 5 and 66: a price outside the gate reverts every non-emergency operation until the
    ///         registry admin moves the gate; the emergency path stays available.
    function test_Aux_PriceOutsideBoundsStopsUntilGateMoved() external {
        _activateArb();
        deal(ARB, address(protector), 1_000 ether);
        vm.prank(auxAdmin);
        auxReader.setAuxTokenBounds(ARB_AUX, 50e18, 100e18);
        _waitLock();

        vm.expectRevert(bytes("ARR: out of bounds"));
        protector.getMainTokenTotalBalance();
        vm.expectRevert(bytes("ARR: out of bounds"));
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(POINTS_SCALE / 10, holder);
        deal(USDC, second, 1_000e6);
        vm.prank(second);
        IERC20Extended(USDC).approve(address(protector), 1_000e6);
        vm.expectRevert(bytes("ARR: out of bounds"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1_000e6, second, new bytes(0));
        vm.expectRevert(bytes("ARR: out of bounds"));
        _batch(new ProtocolAction[](0));

        ProtocolAction[] memory recovery = new ProtocolAction[](1);
        recovery[0] = _activate(prodIndex, AAVE_INDEX, hex"00");
        _emergency(recovery);
        assertGt(protector.reader_data(IProtocolReaderV2(address(reader)), type(uint8).max).length, 0, "executed");

        vm.prank(auxAdmin);
        auxReader.setAuxTokenBounds(ARB_AUX, ARB_MIN, ARB_MAX);
        _assertNav("gate moved back");
        assertGt(_paidOnExit(holder, POINTS_SCALE / 10), 0, "exits run again");
        _batch(new ProtocolAction[](0));
    }

    /// @notice Owner decision 4: disabling a listed token forbids only new activations; an active slot keeps
    ///         counting and pricing it.
    function test_Aux_DisabledTokenStaysAccounted() external {
        _activateArb();
        deal(ARB, address(protector), 20_000 ether);
        int256 nav = protector.getMainTokenTotalBalance();

        vm.prank(auxAdmin);
        auxReader.setAuxTokenEnabled(ARB_AUX, false);
        assertEq(protector.getMainTokenTotalBalance(), nav, "disabling does not move NAV");
        assertEq(address(protector.getAuxTokensInfo(false)[ARB_AUX]), ARB, "the slot stays active");
        _batch(new ProtocolAction[](0));
        _assertNav("disabled ARB still counted");

        // re-sending the activation of an active slot of a disabled token is refused (BREAKING_CHANGES 2026-09-21)
        vm.expectRevert(bytes("E_43"));
        _run(_activate(auxIndex, ARB_AUX, hex"00"));
        uint256 expected = _quoteExit(holder, POINTS_SCALE / 2);
        assertApproxEqAbs(_paidOnExit(holder, POINTS_SCALE / 2), expected, 3, "the exit pays the disabled token too");
    }

}
