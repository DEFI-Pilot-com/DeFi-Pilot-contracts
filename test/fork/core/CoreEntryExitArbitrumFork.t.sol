// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {
    Config,
    ProtectorV2,
    ProtocolAction,
    DecreaseRequested,
    DecreaseCompleted,
    HWMFeeCharged
} from "../../../src/ProtectorV2.sol";
import {LpToken} from "../../../src/LpToken.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {Vm} from "forge-std/Vm.sol";
import {CoreForkBase} from "./CoreForkBase.sol";

/// @notice Entry, exit, self-exit and HWM rules of the Protector on Arbitrum with a USDC main token: the NAV of
///         such a Protector is exact (wallet USDC plus its Aave aUSDC), so every amount is checked to the unit.
contract CoreEntryExitArbitrumForkTest is CoreForkBase {
    // block pinned by the brief of 27.10.2026 (Alchemy RPC from .env)
    uint256 internal constant FORK_BLOCK = 518850000;
    // sources: see CoreArbitrumFork.t.sol (Circle, aave-address-book, Lido, Chainlink reference-data-directory)
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant WSTETH = 0x5979D7b546E38E414F7E9822514be443A4800529;
    address internal constant USDC_USD = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant ETH_USD = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant WSTETH_ETH = 0xb523AE262D20A936BC152e6023996e46FDC2A95D;
    address internal constant SEQUENCER_FEED = 0xFdB631F5EE196F0ed6FAa767959853A9F217697D;

    address internal outsider = makeAddr("outsider");

    function setUp() external {
        _forkWithProductionReader("ALCHEMY_ARBITRUM_URL", FORK_BLOCK);
        ethUsdFeed = ETH_USD;
    }

    function _usdcBasket() internal pure returns (Coin[] memory basket) {
        basket = new Coin[](2);
        basket[0] = Coin(USDC, USDC_USD, true);
        basket[1] = Coin(WETH, ETH_USD, true);
    }

    function _openAave(uint256 amount) internal {
        aaveOn = true;
        ProtocolAction[] memory open = new ProtocolAction[](2);
        open[0] = _activate(0, AAVE_INDEX, hex"00");
        open[1] = _aaveSupply(USDC, amount);
        _batch(open);
    }

    function test_Entry_IntoProtectorHoldingValueNeedsCounterpartSignature() external {
        _deployProtector(_usdcBasket(), USDC, WETH, USDC, SEQUENCER_FEED);
        deal(USDC, outsider, 100e6);
        vm.prank(outsider);
        IERC20Extended(USDC).transfer(address(protector), 100e6);
        assertEq(protector.getMainTokenTotalBalance(), 100e6, "value before the first LP");
        deal(USDC, holder, 1_000e6);
        vm.prank(holder);
        IERC20Extended(USDC).approve(address(protector), 1_000e6);

        vm.expectRevert(bytes("E_23"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1_000e6, holder, new bytes(0));

        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            pilotKey, protector, keccak256(abi.encode(ProtectorV2.increaseUserLiquidity.selector, 1_000e6, holder))
        );
        uint256 nonce = protector.state() & type(uint208).max;
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1_000e6, holder, signature);

        assertEq(protector.state() & type(uint208).max, nonce + 1, "the confirmation spends one nonce");
        assertEq(IERC20Extended(USDC).balanceOf(holder), 0, "the first entry is priced at DF = 1");
        assertEq(_lp().balanceOf(holder), 1_000e6 - 1_000e6 * ENTRY_FEE / FEE_SCALE, "net LP of the first entry");
        _assertNavExact("first entry into a Protector holding value");
        // owner answer C-5: the value held before the first entry goes to the first depositor
        assertEq(
            _lp().balanceOf(holder) * protector.getDiscountFactor() / DISCOUNT_FACTOR_SCALE,
            Math.mulDiv(1_100e6, _lp().balanceOf(holder), _lp().totalSupply()),
            "the first depositor owns its share of the pre-existing value"
        );
    }

    function test_Entry_RefusedForOutsiderPauseZeroAndTvlCap() external {
        Config memory config = _config(_usdcBasket(), USDC, WETH, USDC, SEQUENCER_FEED);
        config.max_mt_total_tvl = 1_000_000e6;
        _deploy(config);
        deal(USDC, holder, 2_000_000e6);
        vm.prank(holder);
        IERC20Extended(USDC).approve(address(protector), 2_000_000e6);

        vm.expectRevert(bytes("E_03"));
        vm.prank(outsider);
        protector.increaseUserLiquidity(1e6, holder, new bytes(0));

        vm.expectRevert(bytes("E_25"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(0, holder, new bytes(0));

        vm.expectRevert(bytes("E_22"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1_000_000e6 + 1, holder, new bytes(0));

        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1_000_000e6, holder, new bytes(0));
        assertEq(protector.getMainTokenTotalBalance(), 1_000_000e6, "an entry up to the TVL cap passes");

        vm.expectRevert(bytes("E_22"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1, holder, new bytes(0));

        _pause();
        vm.expectRevert(bytes("E_01"));
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(1e6, holder, new bytes(0));
    }

    function test_Lp_CannotBeMovedByHolders() external {
        _deployProtector(_usdcBasket(), USDC, WETH, USDC, SEQUENCER_FEED);
        _enterExact(holder, 1_000e6);
        LpToken lp = _lp();
        uint256 balance = lp.balanceOf(holder);

        vm.expectRevert(bytes("Transfers are disabled"));
        vm.prank(holder);
        lp.transfer(second, 1);
        vm.expectRevert(bytes("Burn is disabled"));
        vm.prank(holder);
        lp.burn(1);
        vm.prank(holder);
        lp.approve(second, 1);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, second));
        vm.prank(second);
        lp.transferFrom(holder, second, 1);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, holder));
        vm.prank(holder);
        lp.burnFrom(holder, 1);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, holder));
        vm.prank(holder);
        lp.mint(holder, 1);

        assertEq(lp.balanceOf(holder), balance, "LP stays with its holder and its HWM");
        assertEq(lp.owner(), address(protector), "the Protector owns its LP token");
    }

    function test_Exit_RefusedForZeroShareOutsiderAndMissingLiquidity() external {
        _deployProtector(_usdcBasket(), USDC, WETH, USDC, SEQUENCER_FEED);
        _enterExact(holder, 1_000_000e6);
        _openAave(1_000_000e6);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), 0, "everything is in Aave");
        _waitLock();

        vm.expectRevert(bytes("E_31"));
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(0, holder);

        vm.expectRevert(bytes("E_03"));
        vm.prank(outsider);
        protector.decreaseUserLiquidity(POINTS_SCALE, holder);

        vm.expectRevert(bytes("E_30"));
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(POINTS_SCALE, second);

        vm.expectRevert(bytes("E_32"));
        vm.prank(PILOT);
        protector.decreaseUserLiquidity(POINTS_SCALE, holder);

        _run(_aaveWithdraw(USDC, type(uint256).max));
        _exitExact(holder, POINTS_SCALE);
        _assertNavExact("exit after the operator brought the main token back");
    }

    function test_SelfExit_ImmediateWithinExitFee() external {
        _deployProtector(_usdcBasket(), USDC, WETH, USDC, SEQUENCER_FEED);
        _enterExact(holder, 100_000e6);
        _enterExact(second, 50_000e6);
        LpToken lp = _lp();

        vm.expectRevert(bytes("E_31"));
        vm.prank(holder);
        protector.requestUserLiquidityDecrease(0);
        vm.expectRevert(bytes("E_31"));
        vm.prank(holder);
        protector.requestUserLiquidityDecrease(POINTS_SCALE + 1);
        vm.expectRevert(bytes("E_30"));
        vm.prank(outsider);
        protector.requestUserLiquidityDecrease(POINTS_SCALE);

        _openAave(60_000e6);
        _waitLock();
        uint256 holderLp = lp.balanceOf(holder);
        vm.expectEmit(address(protector));
        emit DecreaseRequested(holder, POINTS_SCALE);
        vm.prank(holder);
        protector.requestUserLiquidityDecrease(POINTS_SCALE);
        assertEq(lp.balanceOf(holder), holderLp, "with value in Aave the request waits for the operator");

        _run(_aaveWithdraw(USDC, type(uint256).max));
        _waitLock();
        vm.expectEmit(address(protector));
        emit DecreaseRequested(holder, POINTS_SCALE / 2);
        vm.prank(holder);
        protector.requestUserLiquidityDecrease(POINTS_SCALE / 2);
        assertEq(lp.balanceOf(holder), holderLp, "a partial request always waits for the operator");

        deal(WETH, outsider, 1 gwei);
        vm.prank(outsider);
        IERC20Extended(WETH).transfer(address(protector), 1 gwei);
        assertGt(
            uint256(protector.getMainTokenTotalBalance()), IERC20Extended(USDC).balanceOf(address(protector)), "dust"
        );

        // waiting out the lock let a second of Aave interest lift the share above the HWM: the exit crystallises
        // the HWM fee first, as an operator exit does
        uint256 secondLp = lp.balanceOf(second);
        uint256 df = _expectedDiscountFactor();
        (uint256 secondHwm,) = protector.hwm_registry(second);
        uint256 secondValue = secondLp * df / DISCOUNT_FACTOR_SCALE;
        if (secondValue > secondHwm) {
            secondLp -= Math.mulDiv(secondValue - secondHwm, HWM_FEE * DISCOUNT_FACTOR_SCALE, FEE_SCALE * df);
        }
        uint256 payout = (secondLp - secondLp * EXIT_FEE / FEE_SCALE) * df / DISCOUNT_FACTOR_SCALE;
        vm.expectEmit(address(protector));
        emit DecreaseCompleted(second, POINTS_SCALE);
        vm.prank(second);
        protector.requestUserLiquidityDecrease(POINTS_SCALE);
        assertEq(IERC20Extended(USDC).balanceOf(second), payout, "immediate self-exit pays as an operator exit");
        assertEq(lp.balanceOf(second), 0, "self-exit burned the whole position");
        _assertNav("immediate self-exit with WETH dust");
    }

    /// @notice Owner decision 42: a stale feed of a basket token the Protector does not hold must not stop NAV.
    ///         The stale answer is the live wstETH/ETH round with an update time beyond the 40-day heartbeat.
    function test_Nav_StaleFeedOfUnheldBasketTokenDoesNotStopTheProtector() external {
        Coin[] memory basket = new Coin[](3);
        basket[0] = Coin(USDC, USDC_USD, true);
        basket[1] = Coin(WETH, ETH_USD, true);
        basket[2] = Coin(WSTETH, WSTETH_ETH, false);
        _deployProtector(basket, USDC, WETH, USDC, SEQUENCER_FEED);
        _enterExact(holder, 100_000e6);
        _openAave(50_000e6);

        (uint80 round, int256 answer, uint256 startedAt,, uint80 answeredIn) =
            IChainlinkAggregator(WSTETH_ETH).latestRoundData();
        vm.mockCall(
            WSTETH_ETH,
            abi.encodeWithSelector(IChainlinkAggregator.latestRoundData.selector),
            abi.encode(round, answer, startedAt, vm.getBlockTimestamp() - 41 days, answeredIn)
        );

        _assertNavExact("stale feed of an unheld token");
        _enterExact(second, 10_000e6);
        _run(_aaveSupply(USDC, 10_000e6));
        _run(_aaveWithdraw(USDC, 20_000e6));
        _exitExact(second, POINTS_SCALE);
        _assertNavExact("entry, batches and exit with the stale feed");

        // control: once the Protector holds wstETH, the same stale feed stops NAV (a broken dependency of a held token)
        deal(WSTETH, address(protector), 1 ether);
        vm.expectRevert(bytes("E_61"));
        protector.getMainTokenTotalBalance();
    }

    /// @notice Owner decision 36: the regular HWM cooldown restarts only when a holder enters with zero LP.
    function test_Hwm_CooldownRestartsOnlyOnEntryFromZero() external {
        _deployProtector(_usdcBasket(), USDC, WETH, USDC, SEQUENCER_FEED);
        uint256 start = vm.getBlockTimestamp();
        _enterExact(holder, 10_000e6);
        (, uint40 lastCharge) = protector.hwm_registry(holder);
        assertEq(lastCharge, start, "entry from zero starts the cooldown");

        vm.warp(start + 20 days);
        _enterExact(holder, 5_000e6);
        (, lastCharge) = protector.hwm_registry(holder);
        assertEq(lastCharge, start, "a top-up keeps the cooldown");
        assertGt(_lp().balanceOf(PILOT), 0, "the pilot holds entry-fee LP");
        _enterExact(PILOT, 1_000e6);
        (, uint40 pilotLastCharge) = protector.hwm_registry(PILOT);
        assertEq(pilotLastCharge, 0, "an entry on top of fee LP is not an entry from zero");

        vm.warp(start + HWM_COOLDOWN);
        address[] memory users = new address[](1);
        users[0] = holder;
        vm.prank(PILOT);
        protector.chargeRegularHWMFees(users);
        (, lastCharge) = protector.hwm_registry(holder);
        assertEq(lastCharge, start + HWM_COOLDOWN, "the regular charge restarts the cooldown");

        _exitExact(holder, POINTS_SCALE);
        vm.warp(start + HWM_COOLDOWN + 1 days);
        _enterExact(holder, 1_000e6);
        (, lastCharge) = protector.hwm_registry(holder);
        assertEq(lastCharge, start + HWM_COOLDOWN + 1 days, "entry after a full exit is an entry from zero");
        vm.expectRevert(bytes("E_70"));
        vm.prank(PILOT);
        protector.chargeRegularHWMFees(users);
    }

    function test_Hwm_PilotAndPlatformPayNoHwmFee() external {
        _deployProtector(_usdcBasket(), USDC, WETH, USDC, SEQUENCER_FEED);
        _enterExact(holder, 100_000e6);
        _enterExact(PILOT, 50_000e6);
        _enterExact(PLATFORM, 50_000e6);
        _openAave(190_000e6);
        vm.warp(vm.getBlockTimestamp() + HWM_COOLDOWN + 1);
        LpToken lp = _lp();
        uint256 df = _expectedDiscountFactor();
        uint256 pilotLp = lp.balanceOf(PILOT);
        uint256 platformLp = lp.balanceOf(PLATFORM);
        (uint256 pilotHwm,) = protector.hwm_registry(PILOT);
        assertGt(pilotLp * df / DISCOUNT_FACTOR_SCALE, pilotHwm, "the pilot's position grew above its HWM");

        address[] memory users = new address[](2);
        users[0] = PILOT;
        users[1] = PLATFORM;
        vm.recordLogs();
        vm.prank(PLATFORM);
        protector.chargeRegularHWMFees(users);

        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; i++) {
            assertTrue(logs[i].topics[0] != HWMFeeCharged.selector, "no HWM fee for pilot or platform");
        }
        assertEq(lp.balanceOf(PILOT), pilotLp, "pilot keeps its LP");
        assertEq(lp.balanceOf(PLATFORM), platformLp, "platform keeps its LP");
        (pilotHwm,) = protector.hwm_registry(PILOT);
        (uint256 platformHwm,) = protector.hwm_registry(PLATFORM);
        assertEq(pilotHwm, pilotLp * df / DISCOUNT_FACTOR_SCALE, "pilot HWM raised to its value");
        assertEq(platformHwm, platformLp * df / DISCOUNT_FACTOR_SCALE, "platform HWM raised to its value");
    }

    /// @notice Accepted (accepted-findings, "HWM fee crystallisation on exit is not bounded by the regular charging
    ///         cooldown"): an exit of 1 % inside the cooldown charges the HWM fee on the whole position.
    function test_Hwm_ExitCrystallisesGrowthOutsideTheCooldown() external {
        _deployProtector(_usdcBasket(), USDC, WETH, USDC, SEQUENCER_FEED);
        uint256 start = vm.getBlockTimestamp();
        _enterExact(holder, 1_000_000e6);
        _openAave(900_000e6);
        vm.warp(start + 10 days);
        address[] memory users = new address[](1);
        users[0] = holder;
        vm.expectRevert(bytes("E_70"));
        vm.prank(PILOT);
        protector.chargeRegularHWMFees(users);

        LpToken lp = _lp();
        uint256 df = _expectedDiscountFactor();
        (uint256 hwm,) = protector.hwm_registry(holder);
        uint256 value = lp.balanceOf(holder) * df / DISCOUNT_FACTOR_SCALE;
        uint256 fee = Math.mulDiv(value - hwm, HWM_FEE * DISCOUNT_FACTOR_SCALE, FEE_SCALE * df);
        assertGt(fee, 0, "ten days of Aave interest");
        uint256 pilotLp = lp.balanceOf(PILOT);
        _exitExact(holder, POINTS_SCALE / 100);
        assertEq(lp.balanceOf(PILOT) - pilotLp, fee * HWM_FEE_PROPORTION / FEE_SCALE, "fee on the whole position");
        (, uint40 lastCharge) = protector.hwm_registry(holder);
        assertEq(lastCharge, start, "an exit does not restart the regular cooldown");
    }
}
