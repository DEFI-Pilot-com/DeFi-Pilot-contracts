// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {GmxSwapForkBase, IPermit2Allowance} from "./GmxSwapForkBase.sol";
import {IUniswapQuoterV2} from "./IAerodromeForkUniswapQuoter.sol";
import {IAerodromeRouter} from "./IAerodromeForkRouter.sol";

interface IAerodromeMixedQuoter {
    function quoteExactInput(bytes memory path, uint256 amountIn)
        external
        returns (uint256 amountOut, uint160[] memory, uint32[] memory, uint256);
}

/// @notice Swaps through the Aerodrome Universal Router slot (index 9) and its Permit2 slot (index 10) of ProdReader1
///         on Base: concentrated pools of all three Slipstream factories and the two AMM curves (volatile, stable)
///         through execute(bytes,bytes[],uint256), and the first CL pool once more through execute(bytes,bytes[]),
///         the entry point without a deadline. The router addressed by ProtocolAddressesConfig is
///         velodrome-finance/universal-router deployment-addresses/base.json (0xC5b6786D…11B5, "3 factories support",
///         10.04.2026); the Aerodrome docs table (aerodrome-finance/docs content/security.mdx) still lists the older
///         0x6Cb442ac…Be3E. CL output is checked against MixedRouteQuoterV3 of the Gauges V3 deployment (slipstream
///         README), which reads the same factory flags in the path; AMM output against the Aerodrome Router's
///         getAmountsOut.
contract AerodromeRouterForkTest is GmxSwapForkBase {
    uint8 internal constant AERODROME_SWAP_INDEX = 9;
    uint8 internal constant AERODROME_PERMIT_INDEX = 10;

    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    // bridged USDC, not in the basket: the stable-pool case sells an unaccounted token into USDC
    address internal constant USDBC = 0xd9aAEc86B65D86f6A7B5B1b0c42FFA531710b6CA;

    // aerodrome-finance/contracts README: Router and PoolFactory (AMM); slipstream README: MixedQuoterV3 (Gauges V3)
    address internal constant AERODROME_ROUTER = 0xcF77a3Ba9A5CA399B7c97c74d54e5b1Beb874E43;
    address internal constant AERODROME_POOL_FACTORY = 0x420DD381b31aEf6683db6B902084cB0FFECe40Da;
    address internal constant MIXED_QUOTER_V3 = 0xCd2A7D98e82D6107eac1828ce8DeAA6acB65b555;
    // Uniswap QuoterV2 on Base: Uniswap docs v3-base-deployments.mdx
    address internal constant UNISWAP_QUOTER_V2 = 0x3d4e44Eb1374240CE5F1B871ab261CD16335B76a;

    // factory flags of the tick-spacing word (MixedRouteQuoterV3: clBitmask 1 << 20 = initial factory, cl2Bitmask
    // 1 << 19 = Gauges V3 factory, no flag = gauge-caps factory)
    uint24 internal constant FLAG_GENERATION_I = 0x100000;
    uint24 internal constant FLAG_GENERATION_II = 0;
    uint24 internal constant FLAG_GENERATION_III = 0x080000;

    uint256 internal constant AMOUNT_IN = 0.05 ether;

    address internal router;
    address internal permit2;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_BASE_URL"), BASE_BLOCK);
        router = ProtocolAddressesConfig.getBaseMainnetConfig().aerodromeUniversalRouter;
        permit2 = ProtocolAddressesConfig.getBaseMainnetConfig().aerodromeUniversalRouterPermit2;
        reader = _deployProdReader1();
        _deployDefaultProtector();
        _run(_activateContract(AERODROME_PERMIT_INDEX, hex"00"), _activateContract(AERODROME_SWAP_INDEX, hex"00"));
    }

    /// @dev Initial factory 0x5e7BB104…809A: WETH/USDC CL100 0xb2cc224c…DC59, liquidity 8.4e17 on the fork block.
    function test_AerodromeRouter_ClGenerationI() external {
        _clSwap(100, FLAG_GENERATION_I, 0.05 ether);
    }

    /// @dev The pool of generation I through execute(bytes,bytes[]): the library takes both entry points of the router
    ///      (aerodromeSwapLibrary.sol:48, :75) and the router runs this one without a deadline.
    function test_AerodromeRouter_ClGenerationIWithoutDeadline() external {
        deal(WETH, address(protector), AMOUNT_IN);
        bytes memory path = abi.encodePacked(WETH, uint24(100) | FLAG_GENERATION_I, USDC);
        (uint256 quoted,,,) = IAerodromeMixedQuoter(MIXED_QUOTER_V3).quoteExactInput(path, AMOUNT_IN);
        bytes memory input = abi.encode(address(protector), AMOUNT_IN, quoted, path, true, false);

        _swapAndCheck(_routerExecuteWithoutDeadline(AERODROME_SWAP_INDEX, 0x00, input, WETH, AMOUNT_IN), USDC, quoted);
    }

    /// @dev Gauge-caps factory 0xaDe65c38…716a: WETH/USDC CL50 0xc758d81B…54e0, liquidity 2.2e14, so a small swap.
    function test_AerodromeRouter_ClGenerationII() external {
        _clSwap(50, FLAG_GENERATION_II, 0.002 ether);
    }

    /// @dev Gauges V3 factory 0xf8f2eB49…61Ef: WETH/USDC CL50 0x3FE04A59…392A, liquidity 8.7e17.
    function test_AerodromeRouter_ClGenerationIII() external {
        _clSwap(50, FLAG_GENERATION_III, 0.05 ether);
    }

    /// @dev Volatile pool WETH/USDC 0xcDAC0d6c…5C43, reserves 504 WETH / 1.18M USDC.
    function test_AerodromeRouter_AmmVolatile() external {
        deal(WETH, address(protector), AMOUNT_IN);
        uint256 quoted = _ammQuote(WETH, USDC, false, AMOUNT_IN);
        bytes memory input =
            abi.encode(address(protector), AMOUNT_IN, quoted, abi.encodePacked(WETH, false, USDC), true, false);

        _swapAndCheck(_routerExecute(AERODROME_SWAP_INDEX, 0x08, input, WETH, AMOUNT_IN, 0), USDC, quoted);
    }

    /// @dev Stable pool USDC/USDbC 0x27a8Afa3…B2bD, reserves 6.2k USDC / 6.9k USDbC.
    function test_AerodromeRouter_AmmStable() external {
        uint256 amountIn = 100e6;
        deal(USDBC, address(protector), amountIn);
        uint256 quoted = _ammQuote(USDBC, USDC, true, amountIn);
        bytes memory input =
            abi.encode(address(protector), amountIn, quoted, abi.encodePacked(USDBC, true, USDC), true, false);

        _swapAndCheck(_routerExecute(AERODROME_SWAP_INDEX, 0x08, input, USDBC, amountIn, 0), USDC, quoted);
    }

    /// @dev The library NatSpec says the unchecked isUni flag routes the same command through Uniswap pools: Uniswap V3
    ///      WETH/USDC 0.05 % 0xd0b53D92…F224 on Base, quoted by Uniswap QuoterV2.
    function test_AerodromeRouter_IsUniFlagRoutesUniswapV3() external {
        deal(WETH, address(protector), AMOUNT_IN);
        (uint256 quoted,,,) = IUniswapQuoterV2(UNISWAP_QUOTER_V2)
            .quoteExactInputSingle(IUniswapQuoterV2.QuoteExactInputSingleParams(WETH, USDC, AMOUNT_IN, 500, 0));
        bytes memory input =
            abi.encode(address(protector), AMOUNT_IN, quoted, abi.encodePacked(WETH, uint24(500), USDC), true, true);

        _swapAndCheck(_routerExecute(AERODROME_SWAP_INDEX, 0x00, input, WETH, AMOUNT_IN, 0), USDC, quoted);
    }

    function _clSwap(uint24 tickSpacing, uint24 factoryFlag, uint256 amountIn) internal {
        deal(WETH, address(protector), amountIn);
        bytes memory path = abi.encodePacked(WETH, tickSpacing | factoryFlag, USDC);
        (uint256 quoted,,,) = IAerodromeMixedQuoter(MIXED_QUOTER_V3).quoteExactInput(path, amountIn);
        bytes memory input = abi.encode(address(protector), amountIn, quoted, path, true, false);

        _swapAndCheck(_routerExecute(AERODROME_SWAP_INDEX, 0x00, input, WETH, amountIn, 0), USDC, quoted);
    }

    function _ammQuote(address tokenIn, address tokenOut, bool stable, uint256 amountIn)
        internal
        view
        returns (uint256)
    {
        IAerodromeRouter.Route[] memory routes = new IAerodromeRouter.Route[](1);
        routes[0] = IAerodromeRouter.Route(tokenIn, tokenOut, stable, AERODROME_POOL_FACTORY);
        return IAerodromeRouter(AERODROME_ROUTER).getAmountsOut(amountIn, routes)[1];
    }

    function _swapAndCheck(ProtocolAction memory swap, address tokenOut, uint256 quoted) internal {
        address tokenIn = address(swap.approved_tokens[0]);
        uint256 amountIn = swap.approved_amounts[0];
        uint256 navBefore = _nav();
        assertApproxEqAbs(navBefore, _valueInMain(address(protector)), ROUNDING_PER_TOKEN * basket.length);
        uint256 outBefore = IERC20Extended(tokenOut).balanceOf(address(protector));

        _run(_permit2Approve(AERODROME_PERMIT_INDEX, tokenIn, router, amountIn), swap);

        assertEq(IERC20Extended(tokenOut).balanceOf(address(protector)) - outBefore, quoted);
        assertEq(IERC20Extended(tokenIn).balanceOf(address(protector)), 0);
        uint256 navAfter = _nav();
        assertApproxEqAbs(navAfter, _valueInMain(address(protector)), ROUNDING_PER_TOKEN * basket.length);
        assertGe(navAfter, navBefore * 99 / 100);
        assertEq(IERC20Extended(tokenIn).allowance(address(protector), permit2), 0);
        (uint160 left,,) = IPermit2Allowance(permit2).allowance(address(protector), tokenIn, router);
        assertEq(left, 0);

        _run(_activateContract(AERODROME_SWAP_INDEX, ""), _activateContract(AERODROME_PERMIT_INDEX, ""));
        assertEq(_getActiveContractFlags(), bytes32(0));
        assertEq(_nav(), navAfter);
    }
}
