// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, ActionType} from "../ProtectorV2.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {findPriceSlot} from "./libraries/BalanceAccumulator.sol";
import {IGenericSwapFacetV3} from "../interfaces/lifi/IGenericSwapFacetV3.sol";

/// @notice Library that classifies Protector ERC20-to-ERC20 swaps through the LiFi diamond (GenericSwapFacetV3).
/// @dev The diamond pulls the input token from the Protector, so approvals go to it. Only the receiver and the
///      output token of the last swap step are checked: the DEX calls inside the swap data, the input token, the
///      amounts and the minimum output are not. A value loss on accounted tokens is bound by the Protector's balance
///      check: the delta limit, or only the dust floor when nothing accounted comes back.
library LiFiLibrary {
    /// @notice Sends the single-step and multi-step ERC20-to-ERC20 swap selectors to calldata verification; anything
    ///         else is NOT_ALLOWED.
    /// @param selector First 4 bytes of the action calldata.
    /// @param lifi_diamond LiFi diamond.
    /// @return Action type.
    /// @return Callee, the diamond; zero when not allowed.
    /// @return Approval receiver, the diamond; zero when not allowed.
    function getActionTypeBySelector(bytes4 selector, address lifi_diamond)
        external
        pure
        returns (ActionType, address, address)
    {
        if (
            selector == IGenericSwapFacetV3.swapTokensSingleV3ERC20ToERC20.selector ||
            selector == IGenericSwapFacetV3.swapTokensMultipleV3ERC20ToERC20.selector
        ) {
            return (ActionType.CALLDATA_VERIFICATION_NEEDED, lifi_diamond, lifi_diamond);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Validates a LiFi swap: the receiver is the Protector and the output token of the last swap step is
    ///         accounted.
    /// @dev The output token must be accounted, otherwise the received amount would be invisible to balance
    ///      accounting and the swap would look like a pure loss.
    /// @param protector Protector executing the swap.
    /// @param data Full action calldata, selector included.
    /// @param lifi_diamond LiFi diamond.
    /// @return Action type, ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT or NOT_ALLOWED.
    /// @return Callee, the diamond; zero when not allowed.
    /// @return Approval receiver, the diamond; zero when not allowed.
    function getActionTypeByCalldata(ProtectorV2 protector, bytes calldata data, address lifi_diamond)
        external
        view
        returns (ActionType, address, address)
    {
        if (data.length < 4) return (ActionType.NOT_ALLOWED, address(0), address(0));
        bytes4 _selector = bytes4(data[0:4]);

        address _receiver;
        IGenericSwapFacetV3.SwapData memory _last_swap;
        if (_selector == IGenericSwapFacetV3.swapTokensSingleV3ERC20ToERC20.selector) {
            (, , , _receiver, , _last_swap) =
                abi.decode(data[4:], (bytes32, string, string, address, uint256, IGenericSwapFacetV3.SwapData));
        } else if (_selector == IGenericSwapFacetV3.swapTokensMultipleV3ERC20ToERC20.selector) {
            IGenericSwapFacetV3.SwapData[] memory _swaps;
            (, , , _receiver, , _swaps) =
                abi.decode(data[4:], (bytes32, string, string, address, uint256, IGenericSwapFacetV3.SwapData[]));
            if (_swaps.length == 0) return (ActionType.NOT_ALLOWED, address(0), address(0));
            _last_swap = _swaps[_swaps.length - 1];
        } else {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }

        if (_receiver != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (!_isAccountedToken(protector, _last_swap.receivingAssetId)) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }

        return (ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, lifi_diamond, lifi_diamond);
    }

    /// @notice Checks that the token is visible to balance accounting.
    /// @param protector Protector whose basket and aux registry are checked.
    /// @param token Token to check.
    /// @return found True if the token is a non-synthetic basket token or an active non-synthetic aux registry token.
    function _isAccountedToken(ProtectorV2 protector, address token) internal view returns (bool found) {
        if (token == address(0)) return false;
        (IERC20Extended[] memory _basket, , ) = protector.getTokensInfo(false, false, true);
        (found, ) = findPriceSlot(protector, _basket, IERC20Extended(token));
    }
}
