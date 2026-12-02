// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {GmxSwapForkBase} from "./GmxSwapForkBase.sol";
import {LiFiQuotes} from "./LiFiQuotes.sol";

/// @notice Same-chain swaps through the LiFi slot (index 11) of ProdReader1 with live LI.FI quotes (LiFiQuotes): the
///         multi-step call exactly as the API returned it (fee collection, then the DEX step) and a single-step call
///         built from the DEX step alone. Output is checked against the quote's toAmountMin, the NAV against the feed
///         valuation, the allowance to the diamond is reset and the slot comes off. BSC and Robinhood: no RPC.
contract LiFiForkTest is GmxSwapForkBase {
    struct SwapData {
        address callTo;
        address approveTo;
        address sendingAssetId;
        address receivingAssetId;
        uint256 fromAmount;
        bytes callData;
        bool requiresDeposit;
    }

    struct Quote {
        string rpc;
        uint256 forkBlock;
        address usdc;
        address weth;
        uint256 toAmountMin;
        bytes data;
    }

    uint8 internal constant LIFI_INDEX = 11;
    uint256 internal constant FROM_AMOUNT = 1000e6;
    bytes4 internal constant SWAP_SINGLE_SELECTOR = 0x4666fc80;
    bytes4 internal constant SWAP_MULTIPLE_SELECTOR = 0x5fd9ae2e;

    Quote internal quote;
    address internal diamond;

    function test_LiFi_Ethereum_SwapMultipleAsQuoted() external {
        _open(_ethereum());
        _swapMultipleAsQuoted();
    }

    function test_LiFi_Ethereum_SwapSingleDexStep() external {
        _open(_ethereum());
        _swapSingleDexStep();
    }

    function test_LiFi_Ethereum_ForeignReceiverRefused() external {
        _open(_ethereum());
        _foreignReceiverRefused();
    }

    function test_LiFi_Arbitrum_SwapMultipleAsQuoted() external {
        _open(_arbitrum());
        _swapMultipleAsQuoted();
    }

    function test_LiFi_Arbitrum_SwapSingleDexStep() external {
        _open(_arbitrum());
        _swapSingleDexStep();
    }

    function test_LiFi_Arbitrum_ForeignReceiverRefused() external {
        _open(_arbitrum());
        _foreignReceiverRefused();
    }

    function test_LiFi_Optimism_SwapMultipleAsQuoted() external {
        _open(_optimism());
        _swapMultipleAsQuoted();
    }

    function test_LiFi_Optimism_SwapSingleDexStep() external {
        _open(_optimism());
        _swapSingleDexStep();
    }

    function test_LiFi_Optimism_ForeignReceiverRefused() external {
        _open(_optimism());
        _foreignReceiverRefused();
    }

    function test_LiFi_Base_SwapMultipleAsQuoted() external {
        _open(_base());
        _swapMultipleAsQuoted();
    }

    function test_LiFi_Base_SwapSingleDexStep() external {
        _open(_base());
        _swapSingleDexStep();
    }

    function test_LiFi_Base_ForeignReceiverRefused() external {
        _open(_base());
        _foreignReceiverRefused();
    }

    function test_LiFi_Polygon_SwapMultipleAsQuoted() external {
        _open(_polygon());
        _swapMultipleAsQuoted();
    }

    function test_LiFi_Polygon_SwapSingleDexStep() external {
        _open(_polygon());
        _swapSingleDexStep();
    }

    function test_LiFi_Polygon_ForeignReceiverRefused() external {
        _open(_polygon());
        _foreignReceiverRefused();
    }

    function _open(Quote memory q) internal {
        quote = q;
        vm.createSelectFork(vm.envString(q.rpc), q.forkBlock);
        diamond = ProtocolAddressesConfig.getConfigByChainId(block.chainid).lifiDiamond;
        reader = _deployProdReader1();
        _deployDefaultProtector();
        _run(_activateContract(LIFI_INDEX, hex"00"));
    }

    function _swapMultipleAsQuoted() internal {
        bytes memory data = quote.data;
        (bytes32 txId, string memory integrator, string memory referrer,, uint256 minOut, SwapData[] memory swaps) =
            abi.decode(_params(data), (bytes32, string, string, address, uint256, SwapData[]));
        assertEq(bytes4(data), SWAP_MULTIPLE_SELECTOR);
        bytes memory call = abi.encodeWithSelector(
            SWAP_MULTIPLE_SELECTOR, txId, integrator, referrer, address(protector), minOut, swaps
        );

        _swapAndCheck(quote.usdc, FROM_AMOUNT, quote.weth, quote.toAmountMin, call);
    }

    function _swapSingleDexStep() internal {
        (bytes32 txId, string memory integrator, string memory referrer,, uint256 minOut, SwapData[] memory swaps) =
            abi.decode(_params(quote.data), (bytes32, string, string, address, uint256, SwapData[]));
        SwapData memory dexStep = swaps[swaps.length - 1];
        bytes memory call = abi.encodeWithSelector(
            SWAP_SINGLE_SELECTOR, txId, integrator, referrer, address(protector), minOut, dexStep
        );

        _swapAndCheck(quote.usdc, dexStep.fromAmount, quote.weth, minOut, call);
    }

    /// @dev The quote as fetched pays the placeholder 0x5555…5555: a receiver other than the Protector is refused.
    function _foreignReceiverRefused() internal {
        deal(quote.usdc, address(protector), FROM_AMOUNT);

        vm.expectRevert(bytes("E_41"));
        _run(_action(LIFI_INDEX, quote.usdc, FROM_AMOUNT, 0, quote.data));
    }

    function _swapAndCheck(address tokenIn, uint256 amountIn, address tokenOut, uint256 minOut, bytes memory call)
        internal
    {
        deal(tokenIn, address(protector), FROM_AMOUNT);
        uint256 navBefore = _nav();
        assertApproxEqAbs(navBefore, _valueInMain(address(protector)), ROUNDING_PER_TOKEN * basket.length);

        _run(_action(LIFI_INDEX, tokenIn, FROM_AMOUNT, 0, call));

        assertEq(IERC20Extended(tokenIn).balanceOf(address(protector)), FROM_AMOUNT - amountIn);
        assertGe(IERC20Extended(tokenOut).balanceOf(address(protector)), minOut);
        uint256 navAfter = _nav();
        assertApproxEqAbs(navAfter, _valueInMain(address(protector)), ROUNDING_PER_TOKEN * basket.length);
        assertGe(navAfter, navBefore * 99 / 100);
        assertEq(IERC20Extended(tokenIn).allowance(address(protector), diamond), 0);

        _run(_activateContract(LIFI_INDEX, ""));
        assertEq(_getActiveContractFlags(), bytes32(0));
        assertEq(_nav(), navAfter);
    }

    function _params(bytes memory data) internal pure returns (bytes memory params) {
        params = new bytes(data.length - 4);
        for (uint256 i; i < params.length; i++) {
            params[i] = data[i + 4];
        }
    }

    function _ethereum() internal pure returns (Quote memory) {
        return Quote(
            "ALCHEMY_ETHEREUM_URL",
            LiFiQuotes.ETHEREUM_BLOCK,
            0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48,
            0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2,
            LiFiQuotes.ETHEREUM_TO_AMOUNT_MIN,
            LiFiQuotes.ETHEREUM_DATA
        );
    }

    function _arbitrum() internal pure returns (Quote memory) {
        return Quote(
            "ALCHEMY_ARBITRUM_URL",
            LiFiQuotes.ARBITRUM_BLOCK,
            0xaf88d065e77c8cC2239327C5EDb3A432268e5831,
            0x82aF49447D8a07e3bd95BD0d56f35241523fBab1,
            LiFiQuotes.ARBITRUM_TO_AMOUNT_MIN,
            LiFiQuotes.ARBITRUM_DATA
        );
    }

    function _optimism() internal pure returns (Quote memory) {
        return Quote(
            "ALCHEMY_OP_URL",
            LiFiQuotes.OPTIMISM_BLOCK,
            0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85,
            0x4200000000000000000000000000000000000006,
            LiFiQuotes.OPTIMISM_TO_AMOUNT_MIN,
            LiFiQuotes.OPTIMISM_DATA
        );
    }

    function _base() internal pure returns (Quote memory) {
        return Quote(
            "ALCHEMY_BASE_URL",
            LiFiQuotes.BASE_BLOCK,
            0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913,
            0x4200000000000000000000000000000000000006,
            LiFiQuotes.BASE_TO_AMOUNT_MIN,
            LiFiQuotes.BASE_DATA
        );
    }

    function _polygon() internal pure returns (Quote memory) {
        return Quote(
            "ALCHEMY_POLYGON_URL",
            LiFiQuotes.POLYGON_BLOCK,
            0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359,
            0x7ceB23fD6bC0adD59E62ac25578270cFf1b9f619,
            LiFiQuotes.POLYGON_TO_AMOUNT_MIN,
            LiFiQuotes.POLYGON_DATA
        );
    }
}
