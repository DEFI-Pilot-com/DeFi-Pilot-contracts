// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtectorV2, ProtectorExtension, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {INonfungiblePositionManager} from "../../../src/interfaces/aerodrome/INonfungiblePositionManager.sol";
import {ICLGauge} from "../../../src/interfaces/aerodrome/ICLGuage.sol";
import {ICLPool} from "../../../src/interfaces/aerodrome/ICLPool.sol";
import {ICLFactory} from "../../../src/interfaces/aerodrome/core/interfaces/ICLFactory.sol";
import {PancakeAerodromeForkTestBase} from "./PancakeAerodromeForkTestBase.sol";

contract ClPoolSwapper {
    function swap(address pool, bool zeroForOne, int256 amount) external {
        ICLPool(pool)
            .swap(
                address(this),
                zeroForOne,
                amount,
                zeroForOne ? 4295128740 : 1461446703485210103287273052203988822378723970341,
                ""
            );
    }

    function uniswapV3SwapCallback(int256 amount0, int256 amount1, bytes calldata) external {
        if (amount0 > 0) IERC20Extended(ICLPool(msg.sender).token0()).transfer(msg.sender, uint256(amount0));
        if (amount1 > 0) IERC20Extended(ICLPool(msg.sender).token1()).transfer(msg.sender, uint256(amount1));
    }
}

/// @notice Aerodrome Slipstream on a Base fork pinned at block 52_800_000, the last week the WETH/USDC gauges were
///         alive: WETH/USDC pools of tick spacing 50 in CL generations II and III. Addresses:
///         ProtocolAddressesConfig.getBaseMainnetConfig; tokens and Chainlink feeds as in AerodromeForkProperties.
contract AerodromeForkTest is PancakeAerodromeForkTestBase {
    uint256 internal constant FORK_BLOCK = 52_800_000;
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address internal constant AERO = 0x940181a94A35A4569E4529A3CDfB74e38FD98631;
    address internal constant WETH_FEED = 0x71041dddad3595F9CEd3DcCFBe3D1F4b0a16Bb70;
    address internal constant USDC_FEED = 0x7e860098F58bBFC8648a4311b374B1D669a2bc6B;
    address internal constant AERO_FEED = 0x4EC5970fC728C5f65ba413992CD5fF6FD70fcfF0;
    uint8 internal constant WETH_INDEX = 0;
    uint8 internal constant USDC_INDEX = 1;
    uint8 internal constant SLOT = 173;
    uint8 internal constant GEN_I = 0;
    uint8 internal constant GEN_II = 1;
    uint8 internal constant GEN_III = 2;
    int24 internal constant TICK_SPACING = 50;

    address internal NPM_I = ProtocolAddressesConfig.getBaseMainnetConfig().aerodromeNonfungiblePositionManager;
    address internal FACTORY_I = ProtocolAddressesConfig.getBaseMainnetConfig().aerodromeClFactory;
    address internal NPM_II = ProtocolAddressesConfig.getBaseMainnetConfig().aerodromeNonfungiblePositionManagerV2;
    address internal FACTORY_II = ProtocolAddressesConfig.getBaseMainnetConfig().aerodromeClFactoryV2;
    address internal NPM_III = ProtocolAddressesConfig.getBaseMainnetConfig().aerodromeNonfungiblePositionManagerV3;
    address internal FACTORY_III = ProtocolAddressesConfig.getBaseMainnetConfig().aerodromeClFactoryV3;
    ClPoolSwapper internal swapper;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_BASE_URL"), FORK_BLOCK);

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
            NPM_I,
            FACTORY_I,
            NPM_II,
            FACTORY_II,
            NPM_III,
            FACTORY_III,
            address(0),
            address(0),
            address(0)
        );
        protector = new ProtectorV2(
            _forkConfig(
                DeploymentConfigV2.getBaseMainnetConfig(),
                WETH,
                USDC,
                [WETH, USDC, AERO],
                [WETH_FEED, USDC_FEED, AERO_FEED]
            )
        );
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState(new bytes(0));
        deal(WETH, address(protector), 20 ether);
        swapper = new ClPoolSwapper();
    }

    function test_GetMainTokenTotalBalance_GenerationIIIPositionValuedAtItsMintedAmounts() external {
        address pool = ICLFactory(FACTORY_III).getPool(WETH, USDC, TICK_SPACING);
        int256 navBefore = protector.getMainTokenTotalBalance();
        (uint256 tokenId, uint256 usedWeth, uint256 usedUsdc) = _mintToProtector(NPM_III, pool);

        _perform(_activateContract(SLOT, abi.encode(GEN_III, tokenId)));

        uint256 mintedValue =
            protector.getMainTokenValue(WETH_INDEX, usedWeth) + protector.getMainTokenValue(USDC_INDEX, usedUsdc);
        assertApproxEqRel(
            uint256(protector.getMainTokenTotalBalance() - navBefore),
            mintedValue,
            0.005e18,
            "gen III position mispriced"
        );
    }

    function test_GetActionTypeByCalldata_GenerationIIIApprovalToAnotherGenerationGaugeNotAllowed() external {
        (uint256 tokenId,,) = _bindGenerationIII();
        address genIGauge = ICLPool(ICLFactory(FACTORY_I).getPool(WETH, USDC, TICK_SPACING)).gauge();

        (ActionType foreignApprove,,) = reader.getActionTypeByCalldata(
            protector, SLOT, abi.encodeCall(INonfungiblePositionManager.approve, (genIGauge, tokenId))
        );

        assertEq(uint8(foreignApprove), uint8(ActionType.NOT_ALLOWED), "approval to another generation's gauge");
    }

    function test_PerformMultipleActions_GenerationIIIStakeInItsOwnGaugeKeepsNav() external {
        (uint256 tokenId, address gauge,) = _bindGenerationIII();
        int256 navHeld = protector.getMainTokenTotalBalance();

        _stake(tokenId, gauge);

        assertTrue(ICLGauge(gauge).stakedContains(address(protector), tokenId), "position not staked");
        assertEq(protector.getMainTokenTotalBalance(), navHeld, "staking changed NAV");
    }

    function test_GetTokenBalances_GenerationIIIStakedPositionReportsEarnedNotSwapFees() external {
        (uint256 tokenId, address gauge, address pool) = _bindGenerationIII();
        _stake(tokenId, gauge);
        uint256 stakedWeth = _reported(WETH);

        _tradeAndWait(pool);

        uint256 earned = ICLGauge(gauge).earned(address(protector), tokenId);
        assertGt(earned, 0, "gauge paid nothing, nothing to compare");
        assertEq(_reported(WETH), stakedWeth, "swap fees of a staked position reported");
        assertEq(_reported(AERO), earned, "reported reward differs from earned");
    }

    function test_PerformMultipleActions_GenerationIIIGetRewardPaysTheReportedReward() external {
        (uint256 tokenId, address gauge, address pool) = _bindGenerationIII();
        _stake(tokenId, gauge);
        _tradeAndWait(pool);
        uint256 reported = _reported(AERO);

        _perform(_slotCall(SLOT, abi.encodeCall(ICLGauge.getReward, (tokenId))));

        assertEq(IERC20Extended(AERO).balanceOf(address(protector)), reported, "getReward paid other than reported");
    }

    function test_PerformMultipleActions_GenerationIIIWithdrawReturnsPositionWithoutSwapFees() external {
        (uint256 tokenId, address gauge, address pool) = _bindGenerationIII();
        _stake(tokenId, gauge);
        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));
        _tradeAndWait(pool);

        _perform(_slotCall(SLOT, abi.encodeCall(ICLGauge.withdraw, (tokenId))));

        assertEq(INonfungiblePositionManager(NPM_III).ownerOf(tokenId), address(protector), "position not returned");
        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore, "staked position collected WETH fees");
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), usdcBefore, "staked position collected USDC fees");
    }

    function test_PerformMultipleActions_GenerationIIPositionBindsAndIsValuedOnlyUnderItsGeneration() external {
        address pool = ICLFactory(FACTORY_II).getPool(WETH, USDC, TICK_SPACING);
        int256 navBefore = protector.getMainTokenTotalBalance();
        (uint256 tokenId, uint256 usedWeth, uint256 usedUsdc) = _mintToProtector(NPM_II, pool);

        ProtocolAction[] memory wrongGeneration = new ProtocolAction[](1);
        wrongGeneration[0] = _activateContract(SLOT, abi.encode(GEN_I, tokenId));
        vm.expectRevert(bytes("E_43"));
        vm.prank(PILOT);
        protector.performMultipleActions(wrongGeneration, new bytes(0));
        _perform(_activateContract(SLOT, abi.encode(GEN_II, tokenId)));

        uint256 mintedValue =
            protector.getMainTokenValue(WETH_INDEX, usedWeth) + protector.getMainTokenValue(USDC_INDEX, usedUsdc);
        assertApproxEqRel(
            uint256(protector.getMainTokenTotalBalance() - navBefore),
            mintedValue,
            0.005e18,
            "gen II position mispriced"
        );
    }

    function _mintToProtector(address npm, address pool)
        internal
        returns (uint256 tokenId, uint256 usedWeth, uint256 usedUsdc)
    {
        (, int24 currentTick,,,,) = ICLPool(pool).slot0();
        int24 aligned = (currentTick / TICK_SPACING) * TICK_SPACING;
        deal(WETH, MINTER, 3 ether);
        deal(USDC, MINTER, 10_000e6);
        vm.startPrank(MINTER);
        IERC20Extended(WETH).approve(npm, 3 ether);
        IERC20Extended(USDC).approve(npm, 10_000e6);
        (tokenId,, usedWeth, usedUsdc) = INonfungiblePositionManager(npm)
            .mint(
                INonfungiblePositionManager.MintParams({
                token0: WETH,
                token1: USDC,
                tickSpacing: TICK_SPACING,
                tickLower: aligned - 20 * TICK_SPACING,
                tickUpper: aligned + 20 * TICK_SPACING,
                amount0Desired: 3 ether,
                amount1Desired: 10_000e6,
                amount0Min: 0,
                amount1Min: 0,
                recipient: address(protector),
                deadline: block.timestamp,
                sqrtPriceX96: 0
            })
            );
        vm.stopPrank();
    }

    function _bindGenerationIII() internal returns (uint256 tokenId, address gauge, address pool) {
        pool = ICLFactory(FACTORY_III).getPool(WETH, USDC, TICK_SPACING);
        gauge = ICLPool(pool).gauge();
        (tokenId,,) = _mintToProtector(NPM_III, pool);
        _perform(_activateContract(SLOT, abi.encode(GEN_III, tokenId)));
    }

    function _stake(uint256 tokenId, address gauge) internal {
        ProtocolAction[] memory stake = new ProtocolAction[](2);
        stake[0] = _slotCall(SLOT, abi.encodeCall(INonfungiblePositionManager.approve, (gauge, tokenId)));
        stake[1] = _slotCall(SLOT, abi.encodeCall(ICLGauge.deposit, (tokenId)));
        vm.prank(PILOT);
        protector.performMultipleActions(stake, new bytes(0));
    }

    /// @dev Swaps both ways through the pool and lets an hour of emissions accrue.
    function _tradeAndWait(address pool) internal {
        deal(WETH, address(swapper), 100 ether);
        deal(USDC, address(swapper), 300_000e6);
        swapper.swap(pool, true, 2 ether);
        swapper.swap(pool, false, 6_000e6);
        vm.warp(vm.getBlockTimestamp() + 1 hours);
        vm.roll(block.number + 1);
    }
}
