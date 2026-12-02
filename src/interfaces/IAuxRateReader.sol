// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2} from "../ProtectorV2.sol";
import {IERC20Extended} from "./IERC20Extended.sol";

/// @notice Aux part of the reader set as AUX_READER of a Protector: the registry of aux tokens and their rates in the
///         Protector's main token.
/// @dev Bit i of flags is the activation flag of aux index i on the Protector.
interface IAuxRateReader {
    /// @notice Returns registry tokens by aux index, with zero for inactive entries.
    /// @param flags Activation flags of the Protector's aux indexes.
    /// @param with_synthetic Include synthetic tokens; otherwise their entries stay zero.
    /// @return Tokens by aux index, array of registry length.
    function getAuxTokens(bytes32 flags, bool with_synthetic) external view returns (IERC20Extended[] memory);

    /// @notice Returns rates of all active aux indexes in one call.
    /// @param protector Protector whose main token the rates are expressed in.
    /// @param flags Activation flags of the Protector's aux indexes.
    /// @return indexes Active aux indexes.
    /// @return rates Rate of each index: main token base units per one aux token base unit, scale = AUX_RATE_SCALE.
    ///         The Protector skips zero rates.
    function getAuxRates(ProtectorV2 protector, bytes32 flags)
        external view returns (uint8[] memory indexes, uint256[] memory rates);

    /// @notice Returns the rate of one aux index.
    /// @param protector Protector whose main token the rate is expressed in.
    /// @param aux_index Index in the aux registry.
    /// @return Main token base units per one aux token base unit, scale = AUX_RATE_SCALE.
    function getAuxRate(ProtectorV2 protector, uint8 aux_index) external view returns (uint256);
}
