// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {GmxSwapForkBase, IPermit2Allowance} from "./GmxSwapForkBase.sol";
import {IPancakeQuoterV2} from "./IPancakeV3ForkQuoter.sol";

interface IPancakeV2Router {
    function getAmountsOut(uint256 amountIn, address[] memory path) external view returns (uint256[] memory);
}

/// @notice Swaps through the PancakeSwap Universal Router slot (index 7) and the PancakeSwap Permit2 slot (index 8) of
///         ProdReader1 on the chains where PancakeSwap is enabled and RPC exists (Ethereum, Arbitrum, Base): one V3 and
///         one V2 exact-in swap per chain through execute(bytes,bytes[],uint256), and the V3 swap once more through
///         execute(bytes,bytes[]), the entry point without a deadline. Output is checked against the PancakeSwap
///         quoter, NAV against the feed valuation, the ERC20 allowance to PancakeSwap's own Permit2 is reset and both
///         slots come off. BSC and Robinhood are enabled in the config but have no RPC in .env.
contract PancakeRouterForkTest is GmxSwapForkBase {
    uint8 internal constant PANCAKE_SWAP_INDEX = 7;
    uint8 internal constant PANCAKE_PERMIT_INDEX = 8;
    // QuoterV2 of developer.pancakeswap.finance/contracts/v3/addresses (BSC, ETH, Arbitrum, Base, ...)
    address internal constant PANCAKE_QUOTER_V2 = 0xB048Bbc1Ee6b733FFfCFb9e9CeF7375518e25997;
    // PancakeRouter (V2) of developer.pancakeswap.finance/contracts/v2/addresses
    address internal constant ETH_V2_ROUTER = 0xEfF92A263d31888d860bD50809A8D171709b7b1c;
    address internal constant ARB_BASE_V2_ROUTER = 0x8cFe327CEc66d1C090Dd72bd0FF11d690C33a2Eb;

    address internal constant ETH_WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address internal constant ETH_USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address internal constant ARB_WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant ARB_USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant BASE_WETH = 0x4200000000000000000000000000000000000006;
    address internal constant BASE_USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;

    address internal router;
    address internal permit2;

    // PancakeV3Factory 0x0BFbCF9f…1865 getPool on the fork block: WETH/USDC 0.01 % 0x1445F32D…0b31, liquidity 2.1e16
    function test_PancakeRouter_Ethereum_V3ExactIn() external {
        _open("ALCHEMY_ETHEREUM_URL", ETHEREUM_BLOCK);
        _v3ExactIn(ETH_WETH, ETH_USDC, 100, 0.05 ether);
    }

    // WETH/USDC pair 0x2E8135bE…4226, reserves 61 WETH / 143k USDC
    function test_PancakeRouter_Ethereum_V2ExactIn() external {
        _open("ALCHEMY_ETHEREUM_URL", ETHEREUM_BLOCK);
        _v2ExactIn(ETH_V2_ROUTER, ETH_WETH, ETH_USDC, 0.05 ether);
    }

    // WETH/USDC 0.01 % 0x1445F32D…0b31 again, through execute(bytes,bytes[]) without a deadline
    function test_PancakeRouter_Ethereum_V3ExactInWithoutDeadline() external {
        _open("ALCHEMY_ETHEREUM_URL", ETHEREUM_BLOCK);
        _v3ExactInWithoutDeadline(ETH_WETH, ETH_USDC, 100, 0.05 ether);
    }

    // WETH/USDC 0.05 % 0xd9e2a1a6…b95c, liquidity 7.0e16
    function test_PancakeRouter_Arbitrum_V3ExactIn() external {
        _open("ALCHEMY_ARBITRUM_URL", ARBITRUM_BLOCK);
        _v3ExactIn(ARB_WETH, ARB_USDC, 500, 0.01 ether);
    }

    // WETH/USDC pair 0xA59bd260…75D8 is the deepest PancakeSwap V2 WETH pair on Arbitrum: 0.028 WETH / 65 USDC,
    // so a dust swap
    function test_PancakeRouter_Arbitrum_V2ExactIn() external {
        _open("ALCHEMY_ARBITRUM_URL", ARBITRUM_BLOCK);
        _v2ExactIn(ARB_BASE_V2_ROUTER, ARB_WETH, ARB_USDC, 0.00001 ether);
    }

    // WETH/USDC 0.05 % 0xd9e2a1a6…b95c again, through execute(bytes,bytes[]) without a deadline
    function test_PancakeRouter_Arbitrum_V3ExactInWithoutDeadline() external {
        _open("ALCHEMY_ARBITRUM_URL", ARBITRUM_BLOCK);
        _v3ExactInWithoutDeadline(ARB_WETH, ARB_USDC, 500, 0.01 ether);
    }

    // WETH/USDC 0.01 % 0x72AB388E…2D38, liquidity 6.2e17
    function test_PancakeRouter_Base_V3ExactIn() external {
        _open("ALCHEMY_BASE_URL", BASE_BLOCK);
        _v3ExactIn(BASE_WETH, BASE_USDC, 100, 0.05 ether);
    }

    // WETH/USDC pair 0x79474223…cBF9: 0.16 WETH / 379 USDC, so a dust swap
    function test_PancakeRouter_Base_V2ExactIn() external {
        _open("ALCHEMY_BASE_URL", BASE_BLOCK);
        _v2ExactIn(ARB_BASE_V2_ROUTER, BASE_WETH, BASE_USDC, 0.0001 ether);
    }

    // WETH/USDC 0.01 % 0x72AB388E…2D38 again, through execute(bytes,bytes[]) without a deadline
    function test_PancakeRouter_Base_V3ExactInWithoutDeadline() external {
        _open("ALCHEMY_BASE_URL", BASE_BLOCK);
        _v3ExactInWithoutDeadline(BASE_WETH, BASE_USDC, 100, 0.05 ether);
    }

    function _open(string memory rpc, uint256 forkBlock) internal {
        vm.createSelectFork(vm.envString(rpc), forkBlock);
        router = ProtocolAddressesConfig.getConfigByChainId(block.chainid).pancakeUniversalRouter;
        permit2 = ProtocolAddressesConfig.getConfigByChainId(block.chainid).pancakePermit2;
        reader = _deployProdReader1();
        _deployDefaultProtector();
        _run(_activateContract(PANCAKE_PERMIT_INDEX, hex"00"), _activateContract(PANCAKE_SWAP_INDEX, hex"00"));
    }

    function _v3ExactIn(address tokenIn, address tokenOut, uint24 fee, uint256 amountIn) internal {
        deal(tokenIn, address(protector), amountIn);
        (uint256 quoted,,,) = IPancakeQuoterV2(PANCAKE_QUOTER_V2)
            .quoteExactInputSingle(IPancakeQuoterV2.QuoteExactInputSingleParams(tokenIn, tokenOut, amountIn, fee, 0));
        bytes memory input =
            abi.encode(address(protector), amountIn, quoted, abi.encodePacked(tokenIn, fee, tokenOut), true);

        _swapAndCheck(_routerExecute(PANCAKE_SWAP_INDEX, 0x00, input, tokenIn, amountIn, 0), tokenOut, quoted);
    }

    /// @dev The library takes both entry points of the router (pancakeSwapLibrary.sol:41, :69); this one has no
    ///      deadline.
    function _v3ExactInWithoutDeadline(address tokenIn, address tokenOut, uint24 fee, uint256 amountIn) internal {
        deal(tokenIn, address(protector), amountIn);
        (uint256 quoted,,,) = IPancakeQuoterV2(PANCAKE_QUOTER_V2)
            .quoteExactInputSingle(IPancakeQuoterV2.QuoteExactInputSingleParams(tokenIn, tokenOut, amountIn, fee, 0));
        bytes memory input =
            abi.encode(address(protector), amountIn, quoted, abi.encodePacked(tokenIn, fee, tokenOut), true);

        _swapAndCheck(
            _routerExecuteWithoutDeadline(PANCAKE_SWAP_INDEX, 0x00, input, tokenIn, amountIn), tokenOut, quoted
        );
    }

    function _v2ExactIn(address v2Router, address tokenIn, address tokenOut, uint256 amountIn) internal {
        deal(tokenIn, address(protector), amountIn);
        address[] memory path = new address[](2);
        path[0] = tokenIn;
        path[1] = tokenOut;
        uint256 quoted = IPancakeV2Router(v2Router).getAmountsOut(amountIn, path)[1];
        bytes memory input = abi.encode(address(protector), amountIn, quoted, path, true);

        _swapAndCheck(_routerExecute(PANCAKE_SWAP_INDEX, 0x08, input, tokenIn, amountIn, 0), tokenOut, quoted);
    }

    function _swapAndCheck(ProtocolAction memory swap, address tokenOut, uint256 quoted) internal {
        address tokenIn = address(swap.approved_tokens[0]);
        uint256 amountIn = swap.approved_amounts[0];
        uint256 navBefore = _nav();
        assertApproxEqAbs(navBefore, _valueInMain(address(protector)), ROUNDING_PER_TOKEN * basket.length);
        uint256 outBefore = IERC20Extended(tokenOut).balanceOf(address(protector));

        _run(_permit2Approve(PANCAKE_PERMIT_INDEX, tokenIn, router, amountIn), swap);

        assertEq(IERC20Extended(tokenOut).balanceOf(address(protector)) - outBefore, quoted);
        assertEq(IERC20Extended(tokenIn).balanceOf(address(protector)), 0);
        uint256 navAfter = _nav();
        assertApproxEqAbs(navAfter, _valueInMain(address(protector)), ROUNDING_PER_TOKEN * basket.length);
        assertGe(navAfter, navBefore * 99 / 100);
        assertEq(IERC20Extended(tokenIn).allowance(address(protector), permit2), 0);
        (uint160 left,,) = IPermit2Allowance(permit2).allowance(address(protector), tokenIn, router);
        assertEq(left, 0);

        _run(_activateContract(PANCAKE_SWAP_INDEX, ""), _activateContract(PANCAKE_PERMIT_INDEX, ""));
        assertEq(_getActiveContractFlags(), bytes32(0));
        assertEq(_nav(), navAfter);
    }
}
