// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.0;

/// @notice Pendle GaugeController public view. Governance-set flag that indicates whether a
///         given market has been curated by Pendle governance (and is therefore eligible to
///         receive PENDLE emissions). Officially exposed for integrators as a "verify market
///         eligibility" check.
interface IPGaugeController {
    function isWhitelisted(address market) external view returns (bool);
}
