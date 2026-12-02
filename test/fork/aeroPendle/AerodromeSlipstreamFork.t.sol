// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {INonfungiblePositionManager} from "../../../src/interfaces/aerodrome/INonfungiblePositionManager.sol";
import {AerodromeForkStand, IAerodromeVoter, ISlipstreamGauge, ISlipstreamPool} from "./AeroPendleForkBase.sol";

interface ISlipstreamGaugeFactoryV3 {
    function minStakeTimes(address pool) external view returns (uint256);
    function penaltyRate() external view returns (uint256);
}

/// @notice Aerodrome Slipstream positions of the three CL generations on Base at the brief's block. Since the Aero
///         launch of 21.10.2026 every legacy gauge is dead, so here positions stay unstaked.
contract AerodromeSlipstreamForkTest is AerodromeForkStand {
    uint256 internal constant BASE_BLOCK = 53173000; // brief's common block, 27.10.2026 21:09 UTC

    // Pools: CLFactory.getPool(token0, token1, tickSpacing) of the generation's factory at the block (factories from
    // github.com/aerodrome-finance/slipstream README: Initial, Gauge Caps, Gauges V3); pool balances at the block.
    address internal constant G1_WETH_USDC_100 = 0xb2cc224c1c9feE385f8ad6a55b4d94E92359DC59; // 1685 WETH + 1.13M USDC
    address internal constant G2_WETH_USDC_500 = 0x56AeaF4af2DF4bdFD9D865830Fefdd278b25E7Ef; // 44 WETH + 28k USDC
    address internal constant G3_WETH_USDC_50 = 0x3FE04A59Ebd38cF06080a6F60a98D124eb59392A; // 1003 WETH + 1.12M USDC
    address internal constant G1_USDC_USDT_1 = 0xa41Bc0AFfbA7Fd420d186b84899d7ab2aC57fcD1; // 167k USDC + 431k USDT
    address internal constant G1_WETH_AERO_200 = 0x82321f3BEB69f503380D6B233857d5C43562e2D0; // 58 WETH + 284k AERO
    address internal constant G1_USDC_AERO_2000 = 0xBE00fF35AF70E8415D0eB605a286D8A45466A4c1; // 137k USDC + 262k AERO
    address internal constant G3_WETH_USDC_10 = 0x493E74Eda2720e127BAcCC1A19B2D567Bc14aB43; // 2.3 WETH + 755 USDC
    address internal constant G3_USDC_CBBTC_50 = 0x160D7E9d948B16c163332a277b393c288408eb12; // 832k USDC + 9.9 cbBTC

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_BASE_URL"), BASE_BLOCK);
        _deployAerodrome();
    }

    function test_GenerationI_Ts100_FullLifecycle() external {
        _lifecycle(GENERATION_I, G1_WETH_USDC_100, 20, 30 ether);
    }

    function test_GenerationII_Ts500_FullLifecycle() external {
        _lifecycle(GENERATION_II, G2_WETH_USDC_500, 4, 2 ether);
    }

    function test_GenerationIII_Ts50_FullLifecycle() external {
        _lifecycle(GENERATION_III, G3_WETH_USDC_50, 40, 30 ether);
    }

    function test_GenerationI_Ts1_StablePair_EnterExit() external {
        _enterExit(GENERATION_I, G1_USDC_USDT_1, 5, 5000e6, 5000e6);
    }

    function test_GenerationI_Ts200_WethAero_EnterExit() external {
        _enterExit(GENERATION_I, G1_WETH_AERO_200, 10, 1 ether, 3400e18);
    }

    function test_GenerationI_Ts2000_UsdcAero_EnterExit() external {
        _enterExit(GENERATION_I, G1_USDC_AERO_2000, 2, 2000e6, 2900e18);
    }

    function test_GenerationIII_Ts10_WethUsdc_EnterExit() external {
        _enterExit(GENERATION_III, G3_WETH_USDC_10, 100, 0.5 ether, 1200e6);
    }

    function test_GenerationIII_Ts50_UsdcCbBtc_EnterExit() external {
        _enterExit(GENERATION_III, G3_USDC_CBBTC_50, 20, 5000e6, 0.06e8);
    }

    function test_GenerationI_StakeIntoKilledGaugeRevertsInProtocol() external {
        uint256 tokenId = _openPosition(GENERATION_I, G1_WETH_USDC_100, 20, 1 ether, 2500e6);
        address gauge = ISlipstreamPool(G1_WETH_USDC_100).gauge();
        assertFalse(IAerodromeVoter(AERODROME_VOTER).isAlive(gauge), "legacy gauge is alive at the block");

        _slotCall(abi.encodeWithSelector(INonfungiblePositionManager.approve.selector, gauge, tokenId));
        ProtocolAction memory deposit = _call(
            AERODROME_SLOT, new address[](0), new uint256[](0), 0, abi.encodeWithSignature("deposit(uint256)", tokenId)
        );
        vm.expectRevert(_bubbled(abi.encodeWithSignature("Error(string)", "GK")));
        _run(deposit);
    }

    function _lifecycle(uint8 generation, address pool, int24 halfWidth, uint256 tradeWeth) internal {
        uint256 tokenId = _openPosition(generation, pool, halfWidth, 1 ether, 2500e6);
        _assertPositionNav(generation, tokenId, address(0), "after mint and bind");

        _increase(generation, tokenId, 0.5 ether, 1250e6);
        _assertPositionNav(generation, tokenId, address(0), "after top-up");

        _trade(pool, tradeWeth);
        _assertPositionNav(generation, tokenId, address(0), "with uncollected fees");
        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));
        _collect(tokenId);
        assertGt(
            IERC20Extended(WETH).balanceOf(address(protector)) + IERC20Extended(USDC).balanceOf(address(protector)),
            wethBefore + usdcBefore,
            "no fees collected"
        );
        _assertPositionNav(generation, tokenId, address(0), "after fee collect");

        _decrease(tokenId, _liquidity(generation, tokenId) / 2);
        _assertPositionNav(generation, tokenId, address(0), "after partial decrease, principal owed");
        _collect(tokenId);
        _assertPositionNav(generation, tokenId, address(0), "after partial exit");

        _decrease(tokenId, _liquidity(generation, tokenId));
        _collect(tokenId);
        assertEq(_liquidity(generation, tokenId), 0);
        _assertNav(_walletValue(), 10, 10, "after full exit");

        _slotCall(abi.encodeWithSelector(INonfungiblePositionManager.burn.selector, tokenId));
        assertEq(_nfpm(generation).balanceOf(address(protector)), 0, "position NFT left");
        _unbind(AERODROME_SLOT);
        _assertNav(_walletValue(), 10, 10, "after slot removal");
    }

    function _enterExit(uint8 generation, address pool, int24 halfWidth, uint256 amount0, uint256 amount1) internal {
        uint256 tokenId = _openPosition(generation, pool, halfWidth, amount0, amount1);
        assertGt(_liquidity(generation, tokenId), 0);
        _assertPositionNav(generation, tokenId, address(0), "after mint and bind");

        _decrease(tokenId, _liquidity(generation, tokenId));
        _assertPositionNav(generation, tokenId, address(0), "after full decrease, principal owed");
        _collect(tokenId);
        _assertNav(_walletValue(), 10, 10, "after collect");

        _slotCall(abi.encodeWithSelector(INonfungiblePositionManager.burn.selector, tokenId));
        _unbind(AERODROME_SLOT);
        _assertNav(_walletValue(), 10, 10, "after slot removal");
    }
}

/// @notice Staking of Slipstream positions in their gauges, on the last day the legacy gauges were alive, and a staked
///         position surviving the gauge kill that the Aero launch applied to every legacy gauge.
contract AerodromeSlipstreamStakeForkTest is AerodromeForkStand {
    // 21.10.2026 11:59:59 UTC: Voter.isAlive(gauge) = true here and false from 22.10.2026 00:35 UTC (checked on chain);
    // legacy emissions stopped at the Aero launch, aero.xyz/aero-upgrade. The brief's block has no live legacy gauge.
    uint256 internal constant BASE_BLOCK_GAUGES_ALIVE = 52897326;

    // Same pools as at the brief's block; gauges by pool.gauge(): G1 0xF33a96b5932D9E9B9A0eDA447AbD8C9d48d2e0c8,
    // G2 0xC1d25a7ADfEB674AEFDd654008dbDc46FedbC1dD, G3 0xA0B61fdB9f1FB9b917Fe38b49427Fd4D87472D28 (Gauges V3 factory).
    address internal constant G1_WETH_USDC_100 = 0xb2cc224c1c9feE385f8ad6a55b4d94E92359DC59;
    address internal constant G2_WETH_USDC_500 = 0x56AeaF4af2DF4bdFD9D865830Fefdd278b25E7Ef;
    address internal constant G3_WETH_USDC_50 = 0x3FE04A59Ebd38cF06080a6F60a98D124eb59392A;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_BASE_URL"), BASE_BLOCK_GAUGES_ALIVE);
        _deployAerodrome();
    }

    function test_GenerationI_StakeClaimUnstake() external {
        _stakeCycle(GENERATION_I, G1_WETH_USDC_100, 20);
    }

    function test_GenerationII_StakeClaimUnstake() external {
        _stakeCycle(GENERATION_II, G2_WETH_USDC_500, 4);
    }

    function test_GenerationIII_StakeClaimUnstake() external {
        _stakeCycle(GENERATION_III, G3_WETH_USDC_50, 40);
    }

    /// @dev Gauges V3 forfeit the reward of a position claimed or unstaked before the pool's minimum stake time
    ///      (penaltyRate of the gauge factory, 100% here); earned() already nets the penalty.
    function test_GenerationIII_ClaimInsideMinimumStakeTimeForfeitsReward() external {
        (uint256 tokenId, address gauge) = _stake(GENERATION_III, G3_WETH_USDC_50, 40);
        ISlipstreamGaugeFactoryV3 factory = ISlipstreamGaugeFactoryV3(_gaugeFactory(gauge));
        assertGt(factory.minStakeTimes(G3_WETH_USDC_50), 10);
        assertEq(factory.penaltyRate(), 10_000);

        _advanceTo(block.timestamp + 10);
        assertEq(ISlipstreamGauge(gauge).earned(address(protector), tokenId), 0);
        _assertPositionNav(GENERATION_III, tokenId, gauge, "inside the minimum stake time");
        uint256 aeroBefore = IERC20Extended(AERO).balanceOf(address(protector));
        _slotCall(abi.encodeWithSignature("getReward(uint256)", tokenId));
        assertEq(IERC20Extended(AERO).balanceOf(address(protector)), aeroBefore, "penalised claim paid AERO");
        _assertPositionNav(GENERATION_III, tokenId, gauge, "after the forfeited claim");

        _advanceTo(block.timestamp + 1 hours);
        assertGt(ISlipstreamGauge(gauge).earned(address(protector), tokenId), 0, "no emissions after the minimum time");
        _assertPositionNav(GENERATION_III, tokenId, gauge, "after the minimum stake time");
        _unstakeAndClose(GENERATION_III, tokenId, gauge);
    }

    function test_GenerationI_StakedPositionSurvivesGaugeKill() external {
        (uint256 tokenId, address gauge) = _stake(GENERATION_I, G1_WETH_USDC_100, 20);
        _advanceTo(block.timestamp + 1 hours);
        vm.prank(IAerodromeVoter(AERODROME_VOTER).emergencyCouncil());
        IAerodromeVoter(AERODROME_VOTER).killGauge(gauge);
        _advanceTo(ISlipstreamGauge(gauge).periodFinish() + 1 hours);
        uint256 frozen = ISlipstreamGauge(gauge).earned(address(protector), tokenId);
        assertGt(frozen, 0);
        _advanceTo(block.timestamp + 1 days);
        assertEq(ISlipstreamGauge(gauge).earned(address(protector), tokenId), frozen, "killed gauge kept emitting");
        _assertPositionNav(GENERATION_I, tokenId, gauge, "staked in the killed gauge");

        uint256 aeroBefore = IERC20Extended(AERO).balanceOf(address(protector));
        _slotCall(abi.encodeWithSignature("withdraw(uint256)", tokenId));
        assertEq(
            IERC20Extended(AERO).balanceOf(address(protector)) - aeroBefore, frozen, "unstake paid other than earned"
        );
        assertEq(_nfpm(GENERATION_I).ownerOf(tokenId), address(protector));
        _assertPositionNav(GENERATION_I, tokenId, address(0), "after unstake from the killed gauge");
        _close(GENERATION_I, tokenId);
    }

    function _stakeCycle(uint8 generation, address pool, int24 halfWidth) internal {
        (uint256 tokenId, address gauge) = _stake(generation, pool, halfWidth);
        _assertPositionNav(generation, tokenId, gauge, "staked");

        _advanceTo(block.timestamp + 1 hours);
        uint256 earned = ISlipstreamGauge(gauge).earned(address(protector), tokenId);
        assertGt(earned, 0, "no emissions earned");
        _assertPositionNav(generation, tokenId, gauge, "staked with earned AERO");

        uint256 aeroBefore = IERC20Extended(AERO).balanceOf(address(protector));
        _slotCall(abi.encodeWithSignature("getReward(uint256)", tokenId));
        assertEq(
            IERC20Extended(AERO).balanceOf(address(protector)) - aeroBefore, earned, "claim paid other than earned"
        );
        _assertPositionNav(generation, tokenId, gauge, "after reward claim");

        _advanceTo(block.timestamp + 1 hours);
        _unstakeAndClose(generation, tokenId, gauge);
    }

    function _stake(uint8 generation, address pool, int24 halfWidth) internal returns (uint256 tokenId, address gauge) {
        tokenId = _openPosition(generation, pool, halfWidth, 1 ether, 2500e6);
        gauge = ISlipstreamPool(pool).gauge();
        assertTrue(IAerodromeVoter(AERODROME_VOTER).isAlive(gauge), "gauge is dead at the block");
        _slotCall(abi.encodeWithSelector(INonfungiblePositionManager.approve.selector, gauge, tokenId));
        _slotCall(abi.encodeWithSignature("deposit(uint256)", tokenId));
        assertTrue(ISlipstreamGauge(gauge).stakedContains(address(protector), tokenId), "position is not staked");
        assertEq(_nfpm(generation).ownerOf(tokenId), gauge);
    }

    function _unstakeAndClose(uint8 generation, uint256 tokenId, address gauge) internal {
        uint256 earned = ISlipstreamGauge(gauge).earned(address(protector), tokenId);
        uint256 aeroBefore = IERC20Extended(AERO).balanceOf(address(protector));
        _slotCall(abi.encodeWithSignature("withdraw(uint256)", tokenId));
        assertEq(
            IERC20Extended(AERO).balanceOf(address(protector)) - aeroBefore, earned, "unstake paid other than earned"
        );
        assertFalse(ISlipstreamGauge(gauge).stakedContains(address(protector), tokenId));
        _assertPositionNav(generation, tokenId, address(0), "after unstake");
        _close(generation, tokenId);
    }

    function _close(uint8 generation, uint256 tokenId) internal {
        _decrease(tokenId, _liquidity(generation, tokenId));
        _collect(tokenId);
        _slotCall(abi.encodeWithSelector(INonfungiblePositionManager.burn.selector, tokenId));
        _unbind(AERODROME_SLOT);
        _assertNav(_walletValue(), 10, 10, "after full exit and slot removal");
    }

    function _gaugeFactory(address gauge) internal view returns (address factory) {
        (bool ok, bytes memory result) = gauge.staticcall(abi.encodeWithSignature("gaugeFactory()"));
        require(ok, "gaugeFactory()");
        factory = abi.decode(result, (address));
    }
}
