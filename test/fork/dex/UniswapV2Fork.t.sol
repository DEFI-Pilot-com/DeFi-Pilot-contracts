// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IUniswapV2Pair} from "../../../src/interfaces/uniswap/v2/IUniswapV2Pair.sol";
import {IUniswapV2Factory} from "../../../src/interfaces/uniswap/v2/IUniswapV2Factory.sol";
import {DexForkBase} from "./DexForkBase.sol";

interface IUniswapV2FeeTo {
    function feeTo() external view returns (address);
}

contract UniswapV2ForkTest is DexForkBase {
    // Pairs = UniswapV2Factory(configured factory).getPair(...) at the fork block; TVL from getReserves at that block.
    address internal constant ETHEREUM_USDC_WETH = 0xB4e16d0168e52d35CaCD2c6185b44281Ec28C9Dc; // ~19.6 M$
    address internal constant ARBITRUM_WETH_USDC = 0xF64Dfe17C8b87F012FCf50FbDA1D62bfA148366a; // ~53 k$
    // ~0.6 k$: Uniswap V2 on Optimism has no larger WETH pair
    address internal constant OPTIMISM_USDC_WETH = 0x4C43646304492A925E335f2b6d840C1489f17815;
    address internal constant BASE_WETH_USDC = 0x88A43bbDF9D098eEC7bCEda4e2494615dfD9bB9C; // ~0.85 M$
    // ~0.7 k$: the largest pair of WPOL, WETH and USDC on Uniswap V2 Polygon
    address internal constant POLYGON_WPOL_WETH = 0x711B6f6788E4cB0f7034bF02b149118A46e500c2;
    // SushiSwap V2 factory on Base: github.com/sushi-labs/sushi src/evm/config/features/sushiswap-v2.ts
    address internal constant BASE_SUSHI_V2_FACTORY = 0x71524B4f93c58fcbF659783284E38825f0622859;

    function test_UniswapV2_Ethereum_PairLifecycle() external {
        _pairLifecycle(ETHEREUM, ETHEREUM_USDC_WETH, 2000);
    }

    function test_UniswapV2_Arbitrum_PairLifecycle() external {
        _pairLifecycle(ARBITRUM, ARBITRUM_WETH_USDC, 500);
    }

    function test_UniswapV2_Optimism_PairLifecycle() external {
        _pairLifecycle(OPTIMISM, OPTIMISM_USDC_WETH, 20);
    }

    function test_UniswapV2_Base_PairLifecycle() external {
        _pairLifecycle(BASE, BASE_WETH_USDC, 2000);
    }

    function test_UniswapV2_Polygon_PairLifecycle() external {
        _pairLifecycle(POLYGON, POLYGON_WPOL_WETH, 20);
    }

    function test_UniswapV2_Base_ForkPairRejected() external {
        _deploy(BASE);
        address sushiPair = IUniswapV2Factory(BASE_SUSHI_V2_FACTORY).getPair(net.weth, net.usdc);
        assertTrue(sushiPair != address(0));

        ProtocolAction[] memory bind = new ProtocolAction[](1);
        bind[0] = _activateContract(V2_SLOT, abi.encode(sushiPair));
        vm.expectRevert(bytes("E_43"));
        vm.prank(PILOT);
        protector.performMultipleActions(bind, new bytes(0));
    }

    function _pairLifecycle(uint256 chainId, address pair, uint256 usd) internal {
        _deploy(chainId);
        address token0 = IUniswapV2Pair(pair).token0();
        address token1 = IUniswapV2Pair(pair).token1();
        assertEq(IUniswapV2Factory(cfg.uniswapV2Factory).getPair(token0, token1), pair);
        uint256 amount0 = _usd(token0, usd);
        uint256 amount1 = _usd(token1, usd);
        deal(token0, address(protector), 2 * amount0);
        deal(token1, address(protector), 2 * amount1);
        uint256 navStart = _nav();

        ProtocolAction[] memory enter = new ProtocolAction[](2);
        enter[0] = _activateContract(V2_SLOT, abi.encode(pair));
        enter[1] = _v2Add(V2_SLOT, token0, token1, amount0, amount1);
        vm.prank(PILOT);
        protector.performMultipleActions(enter, new bytes(0));
        uint256 lp = IERC20Extended(pair).balanceOf(address(protector));
        assertGt(lp, 0);
        _checkNav("enter");

        _run(_v2Add(V2_SLOT, token0, token1, amount0, amount1));
        assertGt(IERC20Extended(pair).balanceOf(address(protector)), lp);
        _checkNav("add more");

        lp = IERC20Extended(pair).balanceOf(address(protector));
        _run(_v2Remove(V2_SLOT, pair, lp / 3));
        assertEq(IERC20Extended(pair).balanceOf(address(protector)), lp - lp / 3);
        _checkNav("partial exit");

        _run(_v2Remove(V2_SLOT, pair, lp - lp / 3));
        assertEq(IERC20Extended(pair).balanceOf(address(protector)), 0);
        _checkNav("full exit");

        _bind(V2_SLOT, "");
        assertEq(uint256(_getActiveContractFlags()) & (1 << V2_SLOT), 0);
        // add and remove at the pair's own ratio return the deposited tokens less roundings: nothing gained
        assertLe(_nav(), navStart + _dust(), "round trip through the pair gained value");
        assertApproxEqRel(_nav(), navStart, 1e15, "money back in basket tokens");
    }
}
