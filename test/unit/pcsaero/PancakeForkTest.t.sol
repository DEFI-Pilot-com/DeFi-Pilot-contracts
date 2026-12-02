// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, ProtectorExtension, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {INonfungiblePositionManager} from "../../../src/interfaces/pancake/interfaces/INonfungiblePositionManager.sol";
import {IMasterChefV3} from "../../../src/interfaces/pancake/IMasterChefV3.sol";
import {IUniswapV3Factory} from "@uniswap/v3-core/contracts/interfaces/IUniswapV3Factory.sol";
import {IPancakeV3Pool} from "../../../src/interfaces/pancake/v3-core/IPancakeV3Pool.sol";
import {PancakeAerodromeForkTestBase} from "./PancakeAerodromeForkTestBase.sol";

contract PancakePoolSwapper {
    function swap(address pool, bool zeroForOne, int256 amount) external {
        IPancakeV3Pool(pool)
            .swap(
                address(this),
                zeroForOne,
                amount,
                zeroForOne ? 4295128740 : 1461446703485210103287273052203988822378723970341,
                ""
            );
    }

    function pancakeV3SwapCallback(int256 amount0, int256 amount1, bytes calldata) external {
        if (amount0 > 0) IERC20Extended(IPancakeV3Pool(msg.sender).token0()).transfer(msg.sender, uint256(amount0));
        if (amount1 > 0) IERC20Extended(IPancakeV3Pool(msg.sender).token1()).transfer(msg.sender, uint256(amount1));
    }
}

/// @notice Pancake V3 on an Arbitrum fork pinned at block 518_000_000: the WETH/USDC 0.01 % pool with its live
///         MasterChefV3 farm (pid 42, LM pool v1). Addresses: ProtocolAddressesConfig.getArbitrumMainnetConfig;
///         tokens and Chainlink feeds as in PancakeV3ForkProperties.
contract PancakeForkTest is PancakeAerodromeForkTestBase {
    uint256 internal constant FORK_BLOCK = 518_000_000;
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant CAKE = 0x1b896893dfc86bb67Cf57767298b9073D2c1bA2c;
    address internal constant WETH_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant USDC_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant CAKE_FEED = 0x256654437f1ADA8057684b18d742eFD14034C400;
    uint8 internal constant SLOT = 141;
    uint24 internal constant FEE = 100;

    address internal NPM = ProtocolAddressesConfig.getArbitrumMainnetConfig().pancakeNonfungiblePositionManager;
    address internal MASTER_CHEF = ProtocolAddressesConfig.getArbitrumMainnetConfig().pancakeMasterChefV3;
    address internal FACTORY = ProtocolAddressesConfig.getArbitrumMainnetConfig().pancakeV3Factory;
    address internal STRANGER = makeAddr("stranger");

    PancakePoolSwapper internal swapper;
    address internal pool;
    int24 internal tickLower;
    int24 internal tickUpper;
    uint256 internal tokenId;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"), FORK_BLOCK);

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
            NPM,
            MASTER_CHEF,
            CAKE,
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
        protector = new ProtectorV2(
            _forkConfig(
                DeploymentConfigV2.getArbitrumMainnetConfig(),
                WETH,
                USDC,
                [CAKE, WETH, USDC],
                [CAKE_FEED, WETH_FEED, USDC_FEED]
            )
        );
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState(new bytes(0));
        deal(WETH, address(protector), 20 ether);

        pool = IUniswapV3Factory(FACTORY).getPool(WETH, USDC, FEE);
        (, int24 currentTick,,,,,) = IPancakeV3Pool(pool).slot0();
        tickLower = currentTick - 100;
        tickUpper = currentTick + 100;
        swapper = new PancakePoolSwapper();

        deal(WETH, MINTER, 3 ether);
        deal(USDC, MINTER, 10_000e6);
        vm.startPrank(MINTER);
        IERC20Extended(WETH).approve(NPM, 3 ether);
        IERC20Extended(USDC).approve(NPM, 10_000e6);
        (tokenId,,,) = INonfungiblePositionManager(NPM)
            .mint(
                INonfungiblePositionManager.MintParams({
                token0: WETH,
                token1: USDC,
                fee: FEE,
                tickLower: tickLower,
                tickUpper: tickUpper,
                amount0Desired: 3 ether,
                amount1Desired: 10_000e6,
                amount0Min: 0,
                amount1Min: 0,
                recipient: address(protector),
                deadline: block.timestamp
            })
            );
        vm.stopPrank();

        _perform(_activateContract(SLOT, abi.encode(tokenId)));
    }

    function test_GetTokenBalances_WindowPastFarmPeriodEndReportsWhatHarvestPays() external {
        _perform(_stakeAction());
        (, uint256 endTime) = IMasterChefV3(MASTER_CHEF).getLatestPeriodInfoByPid(42);
        assertGt(endTime, block.timestamp, "farm period already over at the fork block");

        vm.warp(endTime + 1 hours);
        vm.roll(block.number + 1);

        uint256 reported = _reported(CAKE);
        uint256 paid = _harvestPayout();
        assertGt(reported, IMasterChefV3(MASTER_CHEF).pendingCake(tokenId), "nothing accrued since the LM pool update");
        assertLe(reported, paid, "report above the harvest payout");
        assertApproxEqAbs(reported, paid, 1, "report differs from the harvest payout");
    }

    function test_GetTokenBalances_PriceLeftRangeReportsWhatHarvestPays() external {
        _perform(_stakeAction());
        vm.warp(vm.getBlockTimestamp() + 30 minutes);
        deal(WETH, address(swapper), 30 ether);
        swapper.swap(pool, true, 30 ether);
        (, int24 tickAfter,,,,,) = IPancakeV3Pool(pool).slot0();
        assertLt(tickAfter, tickLower, "swap did not move the price out of the range");
        vm.warp(vm.getBlockTimestamp() + 30 minutes);
        vm.roll(block.number + 1);

        uint256 reported = _reported(CAKE);
        uint256 paid = _harvestPayout();

        assertGt(paid, 0, "farm paid nothing, nothing to compare");
        assertLe(reported, paid, "report above the harvest payout");
        assertApproxEqAbs(reported, paid, 1, "report differs from the harvest payout");
    }

    function test_GetTokenBalances_FarmEmergencyReportsStoredRewardAndWithdrawPaysIt() external {
        _perform(_stakeAction());
        vm.warp(vm.getBlockTimestamp() + 1 hours);
        (bool updated,) = MASTER_CHEF.call(abi.encodeWithSignature("updateLiquidity(uint256)", tokenId));
        assertTrue(updated, "updateLiquidity failed");
        vm.warp(vm.getBlockTimestamp() + 1 hours);
        (,,,,, uint256 stored,,,) = IMasterChefV3(MASTER_CHEF).userPositionInfos(tokenId);
        assertGt(_reported(CAKE), stored, "no accrual since the update, nothing to compare");
        (, bytes memory ownerData) = MASTER_CHEF.staticcall(abi.encodeWithSignature("owner()"));
        vm.prank(abi.decode(ownerData, (address)));
        (bool set,) = MASTER_CHEF.call(abi.encodeWithSignature("setEmergency(bool)", true));
        assertTrue(set, "setEmergency failed");
        int256 navBefore = protector.getMainTokenTotalBalance();

        assertGt(stored, 0, "no stored reward, nothing to compare");
        assertEq(_reported(CAKE), stored, "emergency report differs from the stored reward");

        _perform(_slotCall(SLOT, abi.encodeCall(IMasterChefV3.withdraw, (tokenId, address(protector)))));

        assertEq(IERC20Extended(CAKE).balanceOf(address(protector)), stored, "withdraw paid other than stored reward");
        assertEq(INonfungiblePositionManager(NPM).ownerOf(tokenId), address(protector), "position not returned");
        assertApproxEqAbs(protector.getMainTokenTotalBalance(), navBefore, 1, "withdraw in emergency changed NAV");
    }

    function test_GetMainTokenTotalBalance_StrangerLiquidityAddedToProtectorPositionDoesNotLowerNav() external {
        int256 navBefore = protector.getMainTokenTotalBalance();
        deal(WETH, STRANGER, 1e12);
        deal(USDC, STRANGER, 1);
        vm.startPrank(STRANGER);
        IERC20Extended(WETH).approve(NPM, 1e12);
        IERC20Extended(USDC).approve(NPM, 1);
        INonfungiblePositionManager(NPM)
            .increaseLiquidity(
                INonfungiblePositionManager.IncreaseLiquidityParams({
                tokenId: tokenId,
                amount0Desired: 1e12,
                amount1Desired: 1,
                amount0Min: 0,
                amount1Min: 0,
                deadline: block.timestamp
            })
            );
        vm.stopPrank();

        assertGe(protector.getMainTokenTotalBalance(), navBefore, "dust from a stranger lowered NAV");
        _perform(_stakeAction());
    }

    function test_PerformMultipleActions_DecreaseCollectBurnInOneBatchPassesGuardAndLeavesNoValue() external {
        deal(WETH, address(swapper), 50 ether);
        deal(USDC, address(swapper), 200_000e6);
        swapper.swap(pool, true, 5 ether);
        swapper.swap(pool, false, 15_000e6);
        (,,,,,,, uint128 liquidity,,,,) = INonfungiblePositionManager(NPM).positions(tokenId);
        int256 navBefore = protector.getMainTokenTotalBalance();

        ProtocolAction[] memory actions = new ProtocolAction[](3);
        actions[0] = _slotCall(
            SLOT,
            abi.encodeCall(
                INonfungiblePositionManager.decreaseLiquidity,
                (INonfungiblePositionManager.DecreaseLiquidityParams(tokenId, liquidity, 0, 0, block.timestamp))
            )
        );
        actions[1] = _slotCall(
            SLOT,
            abi.encodeCall(
                INonfungiblePositionManager.collect,
                (INonfungiblePositionManager.CollectParams(
                        tokenId, address(protector), type(uint128).max, type(uint128).max
                    ))
            )
        );
        actions[2] = _slotCall(SLOT, abi.encodeCall(INonfungiblePositionManager.burn, (tokenId)));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, _getActiveContractFlags());
        assertEq(tokens.length, 0, "burned position still reported");
        assertApproxEqRel(
            protector.getMainTokenTotalBalance(), navBefore, 0.01e18, "closing moved NAV beyond the delta limit"
        );
    }

    function _harvestPayout() internal returns (uint256 paid) {
        uint256 snapshot = vm.snapshotState();
        vm.prank(address(protector));
        IMasterChefV3(MASTER_CHEF).harvest(tokenId, address(protector));
        paid = IERC20Extended(CAKE).balanceOf(address(protector));
        vm.revertToState(snapshot);
    }

    function _stakeAction() internal view returns (ProtocolAction memory) {
        return _slotCall(
            SLOT,
            abi.encodeWithSelector(
                INonfungiblePositionManager.safeTransferFrom.selector, address(protector), MASTER_CHEF, tokenId
            )
        );
    }
}
