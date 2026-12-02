// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IV4Router} from "@uniswap/v4-periphery/src/interfaces/IV4Router.sol";
import {IV4Quoter} from "@uniswap/v4-periphery/src/interfaces/IV4Quoter.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {GmxSwapForkBase, IPermit2Allowance} from "./GmxSwapForkBase.sol";
import {IQuoterV2} from "./IUniswapV3ForkQuoter.sol";

interface IV2Router {
    function getAmountsOut(uint256 amountIn, address[] memory path) external view returns (uint256[] memory);
}

/// @notice Swaps through the Uniswap Universal Router slot (index 1) and the Permit2 slot (index 0) of ProdReader1,
///         one live pool per kind and chain: V3 single hop, V3 two hops, V2, V4 ERC20-ERC20, V4 from and to native,
///         all through execute(bytes,bytes[],uint256), and the single hop once more through execute(bytes,bytes[]),
///         the entry point without a deadline.
///         Each case checks the received amount against the protocol quoter, the NAV against an independent valuation
///         of the holdings, that the ERC20 allowance to Permit2 is reset and that both slots can be removed.
///         BSC and Robinhood are not covered: no RPC in .env.
contract UniswapRouterForkTest is GmxSwapForkBase {
    uint8 internal constant PERMIT2_INDEX = 0;
    uint8 internal constant UNIVERSAL_ROUTER_INDEX = 1;

    struct UniNet {
        string rpc;
        uint256 forkBlock;
        address tokenIn;
        uint256 amountIn;
        address v3Out;
        uint24 v3Fee;
        bytes v3TwoHopPath;
        address v3TwoHopOut;
        address[] v2Path;
        uint256 v2AmountIn;
        PoolKey v4Erc20Key;
        address v4Erc20TokenIn;
        uint256 v4Erc20AmountIn;
        PoolKey v4NativeKey;
        uint256 v4NativeAmountIn;
        uint256 v4ToNativeAmountIn;
        address quoterV2;
        address v4Quoter;
    }

    // Ethereum: WETH9, Circle USDC, USDT (Uniswap docs v3-ethereum-deployments.mdx)
    address internal constant ETH_WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address internal constant ETH_USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address internal constant ETH_USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;
    // Arbitrum: WETH, native USDC, USDT (v3-arbitrum-deployments.mdx)
    address internal constant ARB_WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant ARB_USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant ARB_USDT = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;
    // Optimism: WETH predeploy, native USDC, OP (v3-optimism-deployments.mdx)
    address internal constant OP_WETH = 0x4200000000000000000000000000000000000006;
    address internal constant OP_USDC = 0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85;
    address internal constant OP_OP = 0x4200000000000000000000000000000000000042;
    // Base: WETH predeploy, native USDC, cbBTC (v3-base-deployments.mdx)
    address internal constant BASE_WETH = 0x4200000000000000000000000000000000000006;
    address internal constant BASE_USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address internal constant BASE_CBBTC = 0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf;
    // Polygon: WPOL is the Protector's native wrapper (owner answer 56), native USDC, bridged WETH, USDT
    address internal constant POL_WPOL = 0x0d500B1d8E8eF31E21C99d1Db9A6444d3ADf1270;
    address internal constant POL_USDC = 0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359;
    address internal constant POL_WETH = 0x7ceB23fD6bC0adD59E62ac25578270cFf1b9f619;
    address internal constant POL_USDT = 0xc2132D05D31c914a87C6611C10748AEb04B58e8F;

    UniNet internal net;
    address internal router;
    address internal permit2;

    function _open(UniNet memory n) internal {
        net = n;
        vm.createSelectFork(vm.envString(n.rpc), n.forkBlock);
        router = ProtocolAddressesConfig.getConfigByChainId(block.chainid).uniswapUniversalRouter;
        permit2 = ProtocolAddressesConfig.getConfigByChainId(block.chainid).permit2;
        reader = _deployProdReader1();
        _deployDefaultProtector();
        _run(_activateContract(PERMIT2_INDEX, hex"00"), _activateContract(UNIVERSAL_ROUTER_INDEX, hex"00"));
    }

    function test_UniswapRouter_Ethereum_V3ExactInSingleHop() external {
        _open(_ethereum());
        _v3ExactInSingleHop();
    }

    function test_UniswapRouter_Ethereum_V3ExactInTwoHops() external {
        _open(_ethereum());
        _v3ExactInTwoHops();
    }

    function test_UniswapRouter_Ethereum_V2ExactIn() external {
        _open(_ethereum());
        _v2ExactIn();
    }

    function test_UniswapRouter_Ethereum_V4ExactInErc20() external {
        _open(_ethereum());
        _v4ExactInErc20();
    }

    function test_UniswapRouter_Ethereum_V4ExactInFromNative() external {
        _open(_ethereum());
        _v4ExactInFromNative();
    }

    function test_UniswapRouter_Ethereum_V4ExactInToNative() external {
        _open(_ethereum());
        _v4ExactInToNative();
    }

    function test_UniswapRouter_Ethereum_V3ExactInWithoutDeadline() external {
        _open(_ethereum());
        _v3ExactInWithoutDeadline();
    }

    function test_UniswapRouter_Arbitrum_V3ExactInSingleHop() external {
        _open(_arbitrum());
        _v3ExactInSingleHop();
    }

    function test_UniswapRouter_Arbitrum_V3ExactInTwoHops() external {
        _open(_arbitrum());
        _v3ExactInTwoHops();
    }

    function test_UniswapRouter_Arbitrum_V2ExactIn() external {
        _open(_arbitrum());
        _v2ExactIn();
    }

    function test_UniswapRouter_Arbitrum_V4ExactInErc20() external {
        _open(_arbitrum());
        _v4ExactInErc20();
    }

    function test_UniswapRouter_Arbitrum_V4ExactInFromNative() external {
        _open(_arbitrum());
        _v4ExactInFromNative();
    }

    function test_UniswapRouter_Arbitrum_V4ExactInToNative() external {
        _open(_arbitrum());
        _v4ExactInToNative();
    }

    function test_UniswapRouter_Arbitrum_V3ExactInWithoutDeadline() external {
        _open(_arbitrum());
        _v3ExactInWithoutDeadline();
    }

    function test_UniswapRouter_Optimism_V3ExactInSingleHop() external {
        _open(_optimism());
        _v3ExactInSingleHop();
    }

    function test_UniswapRouter_Optimism_V3ExactInTwoHops() external {
        _open(_optimism());
        _v3ExactInTwoHops();
    }

    function test_UniswapRouter_Optimism_V2ExactIn() external {
        _open(_optimism());
        _v2ExactIn();
    }

    function test_UniswapRouter_Optimism_V4ExactInErc20() external {
        _open(_optimism());
        _v4ExactInErc20();
    }

    function test_UniswapRouter_Optimism_V4ExactInFromNative() external {
        _open(_optimism());
        _v4ExactInFromNative();
    }

    function test_UniswapRouter_Optimism_V4ExactInToNative() external {
        _open(_optimism());
        _v4ExactInToNative();
    }

    function test_UniswapRouter_Optimism_V3ExactInWithoutDeadline() external {
        _open(_optimism());
        _v3ExactInWithoutDeadline();
    }

    function test_UniswapRouter_Base_V3ExactInSingleHop() external {
        _open(_base());
        _v3ExactInSingleHop();
    }

    function test_UniswapRouter_Base_V3ExactInTwoHops() external {
        _open(_base());
        _v3ExactInTwoHops();
    }

    function test_UniswapRouter_Base_V2ExactIn() external {
        _open(_base());
        _v2ExactIn();
    }

    function test_UniswapRouter_Base_V4ExactInErc20() external {
        _open(_base());
        _v4ExactInErc20();
    }

    function test_UniswapRouter_Base_V4ExactInFromNative() external {
        _open(_base());
        _v4ExactInFromNative();
    }

    function test_UniswapRouter_Base_V4ExactInToNative() external {
        _open(_base());
        _v4ExactInToNative();
    }

    function test_UniswapRouter_Base_V3ExactInWithoutDeadline() external {
        _open(_base());
        _v3ExactInWithoutDeadline();
    }

    function test_UniswapRouter_Polygon_V3ExactInSingleHop() external {
        _open(_polygon());
        _v3ExactInSingleHop();
    }

    function test_UniswapRouter_Polygon_V3ExactInTwoHops() external {
        _open(_polygon());
        _v3ExactInTwoHops();
    }

    function test_UniswapRouter_Polygon_V2ExactIn() external {
        _open(_polygon());
        _v2ExactIn();
    }

    function test_UniswapRouter_Polygon_V4ExactInErc20() external {
        _open(_polygon());
        _v4ExactInErc20();
    }

    function test_UniswapRouter_Polygon_V4ExactInFromNative() external {
        _open(_polygon());
        _v4ExactInFromNative();
    }

    function test_UniswapRouter_Polygon_V4ExactInToNative() external {
        _open(_polygon());
        _v4ExactInToNative();
    }

    function test_UniswapRouter_Polygon_V3ExactInWithoutDeadline() external {
        _open(_polygon());
        _v3ExactInWithoutDeadline();
    }

    function _v3ExactInSingleHop() internal {
        deal(net.tokenIn, address(protector), net.amountIn);
        (uint256 quoted,,,) = IQuoterV2(net.quoterV2)
            .quoteExactInputSingle(
                IQuoterV2.QuoteExactInputSingleParams(net.tokenIn, net.v3Out, net.amountIn, net.v3Fee, 0)
            );
        bytes memory input = abi.encode(
            address(protector), net.amountIn, quoted, abi.encodePacked(net.tokenIn, net.v3Fee, net.v3Out), true
        );

        _swapAndCheck(
            _routerExecute(UNIVERSAL_ROUTER_INDEX, 0x00, input, net.tokenIn, net.amountIn, 0), net.v3Out, quoted
        );
    }

    function _v3ExactInTwoHops() internal {
        deal(net.tokenIn, address(protector), net.amountIn);
        (uint256 quoted,,,) = IQuoterV2(net.quoterV2).quoteExactInput(net.v3TwoHopPath, net.amountIn);
        bytes memory input = abi.encode(address(protector), net.amountIn, quoted, net.v3TwoHopPath, true);

        _swapAndCheck(
            _routerExecute(UNIVERSAL_ROUTER_INDEX, 0x00, input, net.tokenIn, net.amountIn, 0), net.v3TwoHopOut, quoted
        );
    }

    /// @dev The single hop through execute(bytes,bytes[]): the library takes both entry points of the router
    ///      (uniswapSwapLibrary.sol:54, :82) and the router runs this one without a deadline.
    function _v3ExactInWithoutDeadline() internal {
        deal(net.tokenIn, address(protector), net.amountIn);
        (uint256 quoted,,,) = IQuoterV2(net.quoterV2)
            .quoteExactInputSingle(
                IQuoterV2.QuoteExactInputSingleParams(net.tokenIn, net.v3Out, net.amountIn, net.v3Fee, 0)
            );
        bytes memory input = abi.encode(
            address(protector), net.amountIn, quoted, abi.encodePacked(net.tokenIn, net.v3Fee, net.v3Out), true
        );

        _swapAndCheck(
            _routerExecuteWithoutDeadline(UNIVERSAL_ROUTER_INDEX, 0x00, input, net.tokenIn, net.amountIn),
            net.v3Out,
            quoted
        );
    }

    function _v2ExactIn() internal {
        uint256 amountIn = net.v2AmountIn;
        deal(net.v2Path[0], address(protector), amountIn);
        address v2Router = ProtocolAddressesConfig.getConfigByChainId(block.chainid).uniswapV2Router02;
        uint256[] memory amounts = IV2Router(v2Router).getAmountsOut(amountIn, net.v2Path);
        uint256 quoted = amounts[amounts.length - 1];
        bytes memory input = abi.encode(address(protector), amountIn, quoted, net.v2Path, true);

        _swapAndCheck(
            _routerExecute(UNIVERSAL_ROUTER_INDEX, 0x08, input, net.v2Path[0], amountIn, 0),
            net.v2Path[net.v2Path.length - 1],
            quoted
        );
    }

    function _v4ExactInErc20() internal {
        PoolKey memory key = net.v4Erc20Key;
        address tokenIn = net.v4Erc20TokenIn;
        bool zeroForOne = Currency.unwrap(key.currency0) == tokenIn;
        address tokenOut = zeroForOne ? Currency.unwrap(key.currency1) : Currency.unwrap(key.currency0);
        deal(tokenIn, address(protector), net.v4Erc20AmountIn);
        (uint256 quoted,) = IV4Quoter(net.v4Quoter)
            .quoteExactInputSingle(IV4Quoter.QuoteExactSingleParams(key, zeroForOne, uint128(net.v4Erc20AmountIn), ""));

        _swapAndCheck(
            _routerExecute(
                UNIVERSAL_ROUTER_INDEX,
                0x10,
                _v4Input(key, zeroForOne, net.v4Erc20AmountIn, quoted),
                tokenIn,
                net.v4Erc20AmountIn,
                0
            ),
            tokenOut,
            quoted
        );
    }

    function _v4ExactInFromNative() internal {
        PoolKey memory key = net.v4NativeKey;
        vm.deal(address(protector), net.v4NativeAmountIn);
        (uint256 quoted,) = IV4Quoter(net.v4Quoter)
            .quoteExactInputSingle(IV4Quoter.QuoteExactSingleParams(key, true, uint128(net.v4NativeAmountIn), ""));

        _swapAndCheck(
            _routerExecute(
                UNIVERSAL_ROUTER_INDEX,
                0x10,
                _v4Input(key, true, net.v4NativeAmountIn, quoted),
                address(0),
                0,
                net.v4NativeAmountIn
            ),
            Currency.unwrap(key.currency1),
            quoted
        );
        assertEq(address(protector).balance, 0);
    }

    function _v4ExactInToNative() internal {
        PoolKey memory key = net.v4NativeKey;
        address tokenIn = Currency.unwrap(key.currency1);
        uint256 amountIn = net.v4ToNativeAmountIn;
        deal(tokenIn, address(protector), amountIn);
        (uint256 quoted,) = IV4Quoter(net.v4Quoter)
            .quoteExactInputSingle(IV4Quoter.QuoteExactSingleParams(key, false, uint128(amountIn), ""));

        _swapAndCheck(
            _routerExecute(UNIVERSAL_ROUTER_INDEX, 0x10, _v4Input(key, false, amountIn, quoted), tokenIn, amountIn, 0),
            address(0),
            quoted
        );
        assertEq(address(protector).balance, quoted);
    }

    /// @dev Approves through Permit2, swaps, then checks: output equals the quote made at the same state; NAV before
    ///      and after equals the feed valuation of the holdings within per-token rounding; the swap costs at most the
    ///      1 % delta limit of the batch check; the ERC20 allowance to Permit2 is back to zero; the slots come off.
    function _swapAndCheck(ProtocolAction memory swap, address tokenOut, uint256 quoted) internal {
        uint256 navBefore = _nav();
        assertApproxEqAbs(navBefore, _valueInMain(address(protector)), ROUNDING_PER_TOKEN * basket.length);
        uint256 outBefore = tokenOut == address(0)
            ? address(protector).balance
            : IERC20Extended(tokenOut).balanceOf(address(protector));
        address tokenIn = swap.approved_tokens.length == 0 ? address(0) : address(swap.approved_tokens[0]);
        uint256 amountIn = swap.approved_tokens.length == 0 ? swap.native_value : swap.approved_amounts[0];

        if (tokenIn == address(0)) _run(swap);
        else _run(_permit2Approve(PERMIT2_INDEX, tokenIn, router, amountIn), swap);

        uint256 outAfter = tokenOut == address(0)
            ? address(protector).balance
            : IERC20Extended(tokenOut).balanceOf(address(protector));
        assertEq(outAfter - outBefore, quoted);
        uint256 navAfter = _nav();
        assertApproxEqAbs(navAfter, _valueInMain(address(protector)), ROUNDING_PER_TOKEN * basket.length);
        assertGe(navAfter, navBefore * 99 / 100);
        if (tokenIn != address(0)) {
            assertEq(IERC20Extended(tokenIn).balanceOf(address(protector)), 0);
            assertEq(IERC20Extended(tokenIn).allowance(address(protector), permit2), 0);
            (uint160 left,,) = IPermit2Allowance(permit2).allowance(address(protector), tokenIn, router);
            assertEq(left, 0);
        }

        _run(_activateContract(UNIVERSAL_ROUTER_INDEX, ""), _activateContract(PERMIT2_INDEX, ""));
        assertEq(_getActiveContractFlags(), bytes32(0));
        assertEq(_nav(), navAfter);
    }

    function _v4Input(PoolKey memory key, bool zeroForOne, uint256 amountIn, uint256 minOut)
        internal
        pure
        returns (bytes memory)
    {
        bytes[] memory params = new bytes[](3);
        params[0] = abi.encode(
            IV4Router.ExactInputSingleParams({
                poolKey: key,
                zeroForOne: zeroForOne,
                amountIn: uint128(amountIn),
                amountOutMinimum: uint128(minOut),
                hookData: new bytes(0)
            })
        );
        params[1] = abi.encode(zeroForOne ? key.currency0 : key.currency1, uint128(amountIn));
        params[2] = abi.encode(zeroForOne ? key.currency1 : key.currency0, uint128(minOut));
        return abi.encode(
            abi.encodePacked(uint8(Actions.SWAP_EXACT_IN_SINGLE), uint8(Actions.SETTLE_ALL), uint8(Actions.TAKE_ALL)),
            params
        );
    }

    function _key(address a, address b, uint24 fee, int24 tickSpacing) internal pure returns (PoolKey memory) {
        (address c0, address c1) = uint160(a) < uint160(b) ? (a, b) : (b, a);
        return PoolKey(Currency.wrap(c0), Currency.wrap(c1), fee, tickSpacing, IHooks(address(0)));
    }

    function _ethereum() internal pure returns (UniNet memory n) {
        n.rpc = "ALCHEMY_ETHEREUM_URL";
        n.forkBlock = ETHEREUM_BLOCK;
        n.tokenIn = ETH_WETH;
        n.amountIn = 0.05 ether;
        // V3 WETH/USDC 0.05 % 0x88e6A0c2…5640 (factory getPool on the fork block, liquidity 2.95e18)
        n.v3Out = ETH_USDC;
        n.v3Fee = 500;
        // WETH -0.3 %-> USDT (0x4e68Ccd3…Fa36) -0.01 %-> USDC (0x3416cF6C…27C6)
        n.v3TwoHopPath = abi.encodePacked(ETH_WETH, uint24(3000), ETH_USDT, uint24(100), ETH_USDC);
        n.v3TwoHopOut = ETH_USDC;
        // V2 WETH/USDC pair 0xB4e16d01…C9Dc, reserves 4175 WETH / 9.8M USDC on the fork block
        n.v2Path = new address[](2);
        n.v2Path[0] = ETH_WETH;
        n.v2Path[1] = ETH_USDC;
        n.v2AmountIn = 0.05 ether;
        // V4 pools without hooks (StateView liquidity on the fork block): USDC/WETH 0.05 % 3.7e15,
        // ETH/USDC 0.05 % 1.4e17
        n.v4Erc20Key = _key(ETH_USDC, ETH_WETH, 500, 10);
        n.v4Erc20TokenIn = ETH_WETH;
        n.v4Erc20AmountIn = 0.05 ether;
        n.v4NativeKey = _key(address(0), ETH_USDC, 500, 10);
        n.v4NativeAmountIn = 0.05 ether;
        n.v4ToNativeAmountIn = 100e6;
        // QuoterV2 and V4 Quoter: Uniswap docs v3-ethereum-deployments.mdx and v4/deployments.mdx
        n.quoterV2 = 0x61fFE014bA17989E743c5F6cB21bF9697530B21e;
        n.v4Quoter = 0x52F0E24D1c21C8A0cB1e5a5dD6198556BD9E1203;
    }

    function _arbitrum() internal pure returns (UniNet memory n) {
        n.rpc = "ALCHEMY_ARBITRUM_URL";
        n.forkBlock = ARBITRUM_BLOCK;
        n.tokenIn = ARB_WETH;
        n.amountIn = 0.01 ether;
        // V3 WETH/USDC 0.05 % 0xC6962004…E8D0 (liquidity 3.9e18 on the fork block)
        n.v3Out = ARB_USDC;
        n.v3Fee = 500;
        // WETH -0.05 %-> USDT (0x641C00A8…c79d) -0.01 %-> USDC (0xbE3aD6a5…eef6)
        n.v3TwoHopPath = abi.encodePacked(ARB_WETH, uint24(500), ARB_USDT, uint24(100), ARB_USDC);
        n.v3TwoHopOut = ARB_USDC;
        // V2 WETH/USDC pair 0xF64Dfe17…366a, reserves 11.3 WETH / 26.6k USDC
        n.v2Path = new address[](2);
        n.v2Path[0] = ARB_WETH;
        n.v2Path[1] = ARB_USDC;
        n.v2AmountIn = 0.01 ether;
        // V4 without hooks: WETH/USDC 0.05 % liquidity 1.7e16, ETH/USDC 0.05 % 6.0e17
        n.v4Erc20Key = _key(ARB_WETH, ARB_USDC, 500, 10);
        n.v4Erc20TokenIn = ARB_WETH;
        n.v4Erc20AmountIn = 0.01 ether;
        n.v4NativeKey = _key(address(0), ARB_USDC, 500, 10);
        n.v4NativeAmountIn = 0.01 ether;
        n.v4ToNativeAmountIn = 100e6;
        n.quoterV2 = 0x61fFE014bA17989E743c5F6cB21bF9697530B21e;
        n.v4Quoter = 0x3972C00f7ed4885e145823eb7C655375d275A1C5;
    }

    function _optimism() internal pure returns (UniNet memory n) {
        n.rpc = "ALCHEMY_OP_URL";
        n.forkBlock = OPTIMISM_BLOCK;
        n.tokenIn = OP_WETH;
        n.amountIn = 0.01 ether;
        // V3 WETH/USDC 0.3 % 0xc1738D90…bcA4 (liquidity 9.7e17; the 0.05 % pool holds 9.5e15)
        n.v3Out = OP_USDC;
        n.v3Fee = 3000;
        // WETH -0.05 %-> OP (0xFC1f3296…9D05) -0.3 %-> USDC (0xB533c12f…456F)
        n.v3TwoHopPath = abi.encodePacked(OP_WETH, uint24(500), OP_OP, uint24(3000), OP_USDC);
        n.v3TwoHopOut = OP_USDC;
        // V2 WETH/USDC pair 0x4C436463…7815 is the deepest V2 WETH pair on OP: 0.12 WETH / 290 USDC, so a dust swap
        n.v2Path = new address[](2);
        n.v2Path[0] = OP_WETH;
        n.v2Path[1] = OP_USDC;
        n.v2AmountIn = 0.0002 ether;
        // V4 without hooks: USDC/WETH 0.05 % liquidity 6.7e12 (the only ERC20 WETH pool), ETH/USDC 0.3 % 3.9e15
        n.v4Erc20Key = _key(OP_USDC, OP_WETH, 500, 10);
        n.v4Erc20TokenIn = OP_WETH;
        n.v4Erc20AmountIn = 0.0002 ether;
        n.v4NativeKey = _key(address(0), OP_USDC, 3000, 60);
        n.v4NativeAmountIn = 0.01 ether;
        n.v4ToNativeAmountIn = 100e6;
        n.quoterV2 = 0x61fFE014bA17989E743c5F6cB21bF9697530B21e;
        n.v4Quoter = 0x1f3131A13296FB91C90870043742C3CDBFF1A8d7;
    }

    function _base() internal pure returns (UniNet memory n) {
        n.rpc = "ALCHEMY_BASE_URL";
        n.forkBlock = BASE_BLOCK;
        n.tokenIn = BASE_WETH;
        n.amountIn = 0.05 ether;
        // V3 WETH/USDC 0.05 % 0xd0b53D92…F224 (liquidity 9.0e17)
        n.v3Out = BASE_USDC;
        n.v3Fee = 500;
        // WETH -0.05 %-> cbBTC (0x7AeA2E8A…abD1) -0.05 %-> USDC (0xfBB6Eed8…3ef)
        n.v3TwoHopPath = abi.encodePacked(BASE_WETH, uint24(500), BASE_CBBTC, uint24(500), BASE_USDC);
        n.v3TwoHopOut = BASE_USDC;
        // V2 WETH/USDC pair 0x88A43bbD…bB9C, reserves 181 WETH / 424k USDC
        n.v2Path = new address[](2);
        n.v2Path[0] = BASE_WETH;
        n.v2Path[1] = BASE_USDC;
        n.v2AmountIn = 0.05 ether;
        // V4 without hooks: WETH/USDC 0.3 % liquidity 2.5e16, ETH/USDC 0.3 % 5.9e17
        n.v4Erc20Key = _key(BASE_WETH, BASE_USDC, 3000, 60);
        n.v4Erc20TokenIn = BASE_WETH;
        n.v4Erc20AmountIn = 0.05 ether;
        n.v4NativeKey = _key(address(0), BASE_USDC, 3000, 60);
        n.v4NativeAmountIn = 0.05 ether;
        n.v4ToNativeAmountIn = 100e6;
        n.quoterV2 = 0x3d4e44Eb1374240CE5F1B871ab261CD16335B76a;
        n.v4Quoter = 0x0d5e0F971ED27FBfF6c2837bf31316121532048D;
    }

    function _polygon() internal pure returns (UniNet memory n) {
        n.rpc = "ALCHEMY_POLYGON_URL";
        n.forkBlock = POLYGON_BLOCK;
        n.tokenIn = POL_WPOL;
        n.amountIn = 50 ether;
        // V3 WPOL/USDC 0.05 % 0xB6e57ed8…0FcB (liquidity 1.9e18)
        n.v3Out = POL_USDC;
        n.v3Fee = 500;
        // WPOL -0.05 %-> WETH (0x86f1d839…18e0) -0.05 %-> USDC (0xA4D8c89f…28D9)
        n.v3TwoHopPath = abi.encodePacked(POL_WPOL, uint24(500), POL_WETH, uint24(500), POL_USDC);
        n.v3TwoHopOut = POL_USDC;
        // V2 WPOL/USDT pair 0x93CA061a…cF8E, reserves 63.3k WPOL / 5.8k USDT
        n.v2Path = new address[](2);
        n.v2Path[0] = POL_WPOL;
        n.v2Path[1] = POL_USDT;
        n.v2AmountIn = 50 ether;
        // V4 without hooks: USDC/WETH 0.05 % liquidity 1.7e15, POL/USDC 0.3 % 1.2e17
        n.v4Erc20Key = _key(POL_USDC, POL_WETH, 500, 10);
        n.v4Erc20TokenIn = POL_USDC;
        n.v4Erc20AmountIn = 10e6;
        n.v4NativeKey = _key(address(0), POL_USDC, 3000, 60);
        n.v4NativeAmountIn = 50 ether;
        n.v4ToNativeAmountIn = 10e6;
        n.quoterV2 = 0x61fFE014bA17989E743c5F6cB21bF9697530B21e;
        n.v4Quoter = 0xb3d5c3Dfc3a7aEbFF71895A7191796BFFc2c81b9;
    }
}
