// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IMasterChefV3} from "../../../src/interfaces/pancake/IMasterChefV3.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {DexForkBase, IDexV3Pool} from "./DexForkBase.sol";

interface IMasterChefV3Admin {
    function owner() external view returns (address);
    function setEmergency(bool emergency) external;
    function latestPeriodEndTime() external view returns (uint256);
    function v3PoolAddressPid(address pool) external view returns (uint256);
    function poolInfo(uint256 pid) external view returns (uint256 allocPoint);
}

/// @notice First five words of NonfungiblePositionManager.positions: nonce, operator, token0, token1, fee.
interface IPancakePositionFee {
    function positions(uint256 tokenId) external view returns (uint96, address, address, address, uint24 fee);
}

contract PancakeV3ForkTest is DexForkBase {
    // Pools = PancakeV3Factory(0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865).getPool(WETH, USDC, fee) at the fork block;
    // the factory is the same on the three chains: github.com/pancakeswap/pancake-v3-contracts deployments/eth.json,
    // developer.pancakeswap.finance/contracts/v3/addresses. Farm = MasterChefV3.v3PoolAddressPid(pool) and
    // poolInfo(pid).allocPoint at that block; TVL = pool balances.
    // pid 62, alloc 20, ~0.46 M$
    address internal constant ETHEREUM_USDC_WETH_100 = 0x1445F32D1A74872bA41f3D8cF4022E9996120b31;
    // pid 1, alloc 0, ~0.25 M$
    address internal constant ETHEREUM_USDC_WETH_500 = 0x1ac1A8FEaAEa1900C4166dEeed0C11cC10669D36;
    address internal constant ETHEREUM_USDC_WETH_2500 = 0x19ac5F80EC17497d0E585B953100e6d18c330040; // no farm, ~2 $
    address internal constant ETHEREUM_USDC_WETH_10000 = 0xBAa22bc3b7D9Ed30a3B1DDbC6446AC397a4c80a4; // no farm, ~0.3 $
    // pid 42, alloc 49, ~0.39 M$
    address internal constant ARBITRUM_WETH_USDC_100 = 0x7fCDC35463E3770c2fB992716Cd070B63540b947;
    // pid 1, alloc 108, ~0.8 M$
    address internal constant ARBITRUM_WETH_USDC_500 = 0xd9e2a1a61B6E61b275cEc326465d417e52C1b95c;
    address internal constant ARBITRUM_WETH_USDC_2500 = 0xb3d494d53aAC707c469318f15cFd5d7857a61388; // no farm, ~66 $
    address internal constant ARBITRUM_WETH_USDC_10000 = 0xbeDB464EF776FE208e3F2B5C0BAFBe7983eF49dB; // no farm, ~0.3 k$
    // pid 10, alloc 1083, ~4.5 M$
    address internal constant BASE_WETH_USDC_100 = 0x72AB388E2E2F6FaceF59E3C3FA2C4E29011c2D38;
    // pid 5, alloc 354, ~1.2 M$
    address internal constant BASE_WETH_USDC_500 = 0xB775272E537cc670C65DC852908aD47015244EaF;
    // pid 42, alloc 0, ~11 k$
    address internal constant BASE_WETH_USDC_2500 = 0xE9d76696f8A35e2E2520e3125875C3af23f1E69c;
    address internal constant BASE_WETH_USDC_10000 = 0x118EFEF7DB0712F03E067122b8F89E7a4B79262f; // no farm, ~0.5 k$

    function test_PancakeV3_Ethereum_FarmLifecycle() external {
        _farmLifecycle(ETHEREUM, ETHEREUM_USDC_WETH_100, 100, 1);
    }

    function test_PancakeV3_Arbitrum_FarmLifecycle() external {
        _farmLifecycle(ARBITRUM, ARBITRUM_WETH_USDC_500, 500, 10);
    }

    function test_PancakeV3_Base_FarmLifecycle() external {
        _farmLifecycle(BASE, BASE_WETH_USDC_100, 100, 1);
    }

    function test_PancakeV3_Ethereum_FeeTiers() external {
        _deploy(ETHEREUM);
        _feeTiers([ETHEREUM_USDC_WETH_100, ETHEREUM_USDC_WETH_500, ETHEREUM_USDC_WETH_2500, ETHEREUM_USDC_WETH_10000]);
    }

    function test_PancakeV3_Arbitrum_FeeTiers() external {
        _deploy(ARBITRUM);
        _feeTiers([ARBITRUM_WETH_USDC_100, ARBITRUM_WETH_USDC_500, ARBITRUM_WETH_USDC_2500, ARBITRUM_WETH_USDC_10000]);
    }

    function test_PancakeV3_Base_FeeTiers() external {
        _deploy(BASE);
        _feeTiers([BASE_WETH_USDC_100, BASE_WETH_USDC_500, BASE_WETH_USDC_2500, BASE_WETH_USDC_10000]);
    }

    function test_PancakeV3_Ethereum_InactiveFarmStake() external {
        _deploy(ETHEREUM);
        uint256 pid = IMasterChefV3Admin(cfg.pancakeMasterChefV3).v3PoolAddressPid(ETHEREUM_USDC_WETH_500);
        assertGt(pid, 0);
        assertEq(IMasterChefV3Admin(cfg.pancakeMasterChefV3).poolInfo(pid), 0);
        uint256 id = _mintAround(ETHEREUM_USDC_WETH_500, 500, 10, 1000);
        _stake(PANCAKE_SLOT, id);
        vm.warp(block.timestamp + 1 hours);
        uint256 nav = _nav();
        uint256 cakeBefore = IERC20Extended(cfg.pancakeCake).balanceOf(address(protector));
        _harvest(PANCAKE_SLOT, id);
        assertEq(IERC20Extended(cfg.pancakeCake).balanceOf(address(protector)), cakeBefore, "no emission, no CAKE");
        _checkNeutral(nav, "harvest of an inactive farm");
        _unstake(PANCAKE_SLOT, id);
        _closeAndUnbind(id);
    }

    function test_PancakeV3_Arbitrum_StakeWithoutFarmReverts() external {
        _deploy(ARBITRUM);
        assertEq(IMasterChefV3Admin(cfg.pancakeMasterChefV3).v3PoolAddressPid(ARBITRUM_WETH_USDC_2500), 0);
        uint256 id = _mintAround(ARBITRUM_WETH_USDC_2500, 2500, 50, 50);
        vm.expectRevert(_wrappedRevert(abi.encodeWithSignature("InvalidNFT()")));
        _stake(PANCAKE_SLOT, id);
        _closeAndUnbind(id);
    }

    /// @notice After latestPeriodEndTime the farm stops paying; the expected CAKE in NAV must stop at the same moment.
    function test_PancakeV3_Arbitrum_HarvestAfterPeriodEnd() external {
        _deploy(ARBITRUM);
        uint256 id = _mintAround(ARBITRUM_WETH_USDC_500, 500, 10, 2000);
        _stake(PANCAKE_SLOT, id);
        vm.warp(IMasterChefV3Admin(cfg.pancakeMasterChefV3).latestPeriodEndTime() + 1 hours);
        _roundTripV3(ARBITRUM_WETH_USDC_500, 20_000);
        uint256 reported = _reportedCake();
        uint256 nav = _nav();
        uint256 cakeBefore = IERC20Extended(cfg.pancakeCake).balanceOf(address(protector));
        _harvest(PANCAKE_SLOT, id);
        assertGt(reported, 0);
        assertApproxEqAbs(IERC20Extended(cfg.pancakeCake).balanceOf(address(protector)) - cakeBefore, reported, 2);
        _checkNeutral(nav, "harvest after the period end");
        _unstake(PANCAKE_SLOT, id);
        _closeAndUnbind(id);
    }

    /// @notice In emergency the farm pays only the stored reward and withdraw still returns the position.
    function test_PancakeV3_Arbitrum_EmergencyHarvestAndWithdraw() external {
        _deploy(ARBITRUM);
        uint256 id = _mintAround(ARBITRUM_WETH_USDC_500, 500, 10, 2000);
        _stake(PANCAKE_SLOT, id);
        vm.warp(block.timestamp + 1 hours);
        _roundTripV3(ARBITRUM_WETH_USDC_500, 20_000);
        assertGt(_reportedCake(), 0);
        vm.prank(IMasterChefV3Admin(cfg.pancakeMasterChefV3).owner());
        IMasterChefV3Admin(cfg.pancakeMasterChefV3).setEmergency(true);
        assertEq(_reportedCake(), 0, "emergency pays only the stored reward");
        _checkNav("emergency");

        uint256 nav = _nav();
        _harvest(PANCAKE_SLOT, id);
        _checkNeutral(nav, "emergency harvest");
        _unstake(PANCAKE_SLOT, id);
        assertEq(IERC721(cfg.pancakeNonfungiblePositionManager).ownerOf(id), address(protector));
        _checkNeutral(nav, "emergency withdraw");
        _closeAndUnbind(id);
    }

    function test_PancakeV3_Arbitrum_OutOfRangeStaked() external {
        _deploy(ARBITRUM);
        address pool = ARBITRUM_WETH_USDC_500;
        (, int24 tick) = IDexV3Pool(pool).slot0();
        int24 lower = _floorTick(tick, 10) + 600;
        int24 upper = lower + 200;
        uint256 id = _npmMint(PANCAKE_SLOT, cfg.pancakeNonfungiblePositionManager, pool, 500, lower, upper, 1000);
        _stake(PANCAKE_SLOT, id);
        vm.warp(block.timestamp + 1 hours);
        _roundTripV3(pool, 20_000);
        assertEq(_reportedCake(), 0, "out of range earns no CAKE");
        _checkNav("out of range staked");
        uint256 nav = _nav();
        _unstake(PANCAKE_SLOT, id);
        _checkNeutral(nav, "unstake out of range");
        _closeAndUnbind(id);
    }

    /// @notice Mint, stake, harvest and collect while staked, unstake, increase and partial decrease outside the farm,
    ///         stake again and unstake, close and unbind.
    function _farmLifecycle(uint256 chainId, address pool, uint24 fee, int24 spacing) internal {
        _deploy(chainId);
        address chef = cfg.pancakeMasterChefV3;
        address npm = cfg.pancakeNonfungiblePositionManager;
        assertGt(IMasterChefV3Admin(chef).v3PoolAddressPid(pool), 0);
        uint256 id = _mintAround(pool, fee, spacing, 2000);
        _checkNav("mint");

        uint256 nav = _nav();
        _stake(PANCAKE_SLOT, id);
        assertEq(IERC721(npm).ownerOf(id), chef);
        assertEq(IMasterChefV3(chef).tokenOfOwnerByIndex(address(protector), 0), id);
        _checkNeutral(nav, "stake");

        vm.warp(block.timestamp + 1 hours);
        _roundTripV3(pool, 40_000);
        _checkNav("staked, fees and CAKE accrued");

        uint256 reported = _reportedCake();
        uint256 cakeBefore = IERC20Extended(cfg.pancakeCake).balanceOf(address(protector));
        nav = _nav();
        _harvest(PANCAKE_SLOT, id);
        uint256 paid = IERC20Extended(cfg.pancakeCake).balanceOf(address(protector)) - cakeBefore;
        assertGt(paid, 0, "harvest paid no CAKE");
        // CAKE is priced only where Chainlink has a CAKE/USD feed (Arbitrum); elsewhere it stays outside NAV
        if (net.extra == cfg.pancakeCake) assertApproxEqAbs(paid, reported, 2);
        else assertEq(reported, 0);
        _checkNeutral(nav, "harvest");

        _npmCollect(PANCAKE_SLOT, id);
        _checkNeutral(nav, "collect fees while staked");
        _unstake(PANCAKE_SLOT, id);
        assertEq(IERC721(npm).ownerOf(id), address(protector));
        assertEq(IMasterChefV3(chef).balanceOf(address(protector)), 0);
        _checkNeutral(nav, "unstake");

        uint128 liquidity = _npmLiquidity(npm, id);
        _npmIncrease(PANCAKE_SLOT, npm, id, 1000);
        assertGt(_npmLiquidity(npm, id), liquidity);
        _checkNav("increase");

        _npmDecrease(PANCAKE_SLOT, id, _npmLiquidity(npm, id) / 2);
        _checkNav("partial decrease");
        nav = _nav();
        _npmCollect(PANCAKE_SLOT, id);
        _checkNeutral(nav, "collect");

        _stake(PANCAKE_SLOT, id);
        vm.warp(block.timestamp + 30 minutes);
        _checkNav("staked again");
        nav = _nav();
        _unstake(PANCAKE_SLOT, id);
        _checkNeutral(nav, "unstake again");

        _closeAndUnbind(id);
        assertEq(_checkNav("unbound"), 0);
    }

    function _feeTiers(address[4] memory pools) internal {
        uint256[4] memory ids;
        for (uint256 i; i < 4; i++) {
            ids[i] = _mintTier(uint8(PANCAKE_SLOT + i), pools[i], i);
        }
        for (uint256 i; i < 4; i++) {
            uint8 slot = uint8(PANCAKE_SLOT + i);
            _npmDecrease(slot, ids[i], _npmLiquidity(cfg.pancakeNonfungiblePositionManager, ids[i]));
            _npmCollect(slot, ids[i]);
            _npmBurn(slot, ids[i]);
            _bind(slot, "");
            _checkNav("tier closed");
        }
        assertEq(_checkNav("tiers unbound"), 0);
    }

    /// @notice Pancake fee tiers and tick spacings (PancakeV3Factory.feeAmountTickSpacing): 100/1, 500/10, 2500/50,
    ///         10000/200.
    function _mintTier(uint8 slot, address pool, uint256 tier) internal returns (uint256 id) {
        _allowPriceGap(pool);
        uint24 fee = tier == 0 ? 100 : tier == 1 ? 500 : tier == 2 ? 2500 : 10000;
        int24 spacing = tier == 0 ? int24(1) : tier == 1 ? int24(10) : tier == 2 ? int24(50) : int24(200);
        (, int24 tick) = IDexV3Pool(pool).slot0();
        (int24 lower, int24 upper) = _rangeAround(tick, spacing);
        id = _npmMint(slot, cfg.pancakeNonfungiblePositionManager, pool, fee, lower, upper, 200);
        (,,,, uint24 minted) = IPancakePositionFee(cfg.pancakeNonfungiblePositionManager).positions(id);
        assertEq(minted, fee);
        _checkNav("tier minted");
    }

    function _mintAround(address pool, uint24 fee, int24 spacing, uint256 usd) internal returns (uint256) {
        (, int24 tick) = IDexV3Pool(pool).slot0();
        (int24 lower, int24 upper) = _rangeAround(tick, spacing);
        return _npmMint(PANCAKE_SLOT, cfg.pancakeNonfungiblePositionManager, pool, fee, lower, upper, usd);
    }

    function _closeAndUnbind(uint256 id) internal {
        address npm = cfg.pancakeNonfungiblePositionManager;
        _npmDecrease(PANCAKE_SLOT, id, _npmLiquidity(npm, id));
        _checkNav("closed position with owed tokens");
        uint256 nav = _nav();
        _npmCollect(PANCAKE_SLOT, id);
        _npmBurn(PANCAKE_SLOT, id);
        _checkNeutral(nav, "collect and burn");
        _bind(PANCAKE_SLOT, "");
        assertEq(uint256(_getActiveContractFlags()) & (1 << PANCAKE_SLOT), 0);
    }
}
