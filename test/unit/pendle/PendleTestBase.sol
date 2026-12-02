// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {
    ApproxParams,
    IPActionSwapPTV3,
    LimitOrderData,
    SwapData,
    TokenInput,
    TokenOutput
} from "../../../src/interfaces/pendle/IPActionSwapPTV3.sol";
import {IPActionMiscV3} from "../../../src/interfaces/pendle/IPActionMiscV3.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {MockProtectorTestBase} from "../../helpers/MockProtectorTestBase.sol";

abstract contract PendleTestBase is MockProtectorTestBase {
    uint8 internal constant PENDLE_SLOT = 129;

    ProdReader2 internal reader;
    uint8 internal readerIndex;

    function _reported(ProtectorV2 target, address token) internal view returns (uint256 amount) {
        bytes32 flags = bytes32(target.reader_data(IProtocolReaderV2(address(reader)), type(uint8).max));
        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(target, flags);
        for (uint256 i; i < tokens.length; i++) {
            assertFalse(isDebt[i], "PT reported as debt");
            if (address(tokens[i]) == token) amount += amounts[i];
        }
    }

    function _pendleAction(address approvedToken, uint256 approvedAmount, bytes memory data)
        internal
        view
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(approvedToken);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = approvedAmount;
        return ProtocolAction({
            reader_index: readerIndex,
            contract_index: PENDLE_SLOT,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: data,
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _approx() internal pure returns (ApproxParams memory) {
        return ApproxParams(0, type(uint256).max, 0, 256, 1e14);
    }

    function _emptyLimit() internal pure returns (LimitOrderData memory limit) {}

    function _input(address token, uint256 amount) internal pure returns (TokenInput memory input) {
        SwapData memory emptySwap;
        input = TokenInput({
            tokenIn: token, netTokenIn: amount, tokenMintSy: token, pendleSwap: address(0), swapData: emptySwap
        });
    }

    function _output(address token, uint256 minTokenOut) internal pure returns (TokenOutput memory output) {
        SwapData memory emptySwap;
        output = TokenOutput({
            tokenOut: token, minTokenOut: minTokenOut, tokenRedeemSy: token, pendleSwap: address(0), swapData: emptySwap
        });
    }

    function _buyCalldata(
        address receiver,
        address pendleMarket,
        uint256 minPtOut,
        ApproxParams memory approx,
        TokenInput memory input,
        LimitOrderData memory limit
    ) internal pure returns (bytes memory) {
        return abi.encodeCall(
            IPActionSwapPTV3.swapExactTokenForPt, (receiver, pendleMarket, minPtOut, approx, input, limit)
        );
    }

    function _sellCalldata(
        address receiver,
        address pendleMarket,
        uint256 ptIn,
        TokenOutput memory output,
        LimitOrderData memory limit
    ) internal pure returns (bytes memory) {
        return abi.encodeCall(IPActionSwapPTV3.swapExactPtForToken, (receiver, pendleMarket, ptIn, output, limit));
    }

    function _redeemCalldata(address receiver, address yt, uint256 ptIn, TokenOutput memory output)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encodeCall(IPActionMiscV3.redeemPyToToken, (receiver, yt, ptIn, output));
    }
}
