// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {TokenAmount, ProtocolModuleResult, HealthInfo} from "./IProtocolViewModule.sol";

/// @notice The little a module may honestly keep to itself.
/// @dev Everything that knows about the Protector and the readers moved into
///      ProtectorBridge, precisely so that a change in their ABI stops meaning a
///      redeploy of thirteen modules. What is left here are pure functions only:
///      they make no external calls, they cannot drift apart from someone else's
///      contract, and an external call for their sake would cost more than
///      inlining them.
///
///      The rule is simple: a new function that needs the address of the
///      Protector or of a reader belongs in the bridge, not here.
library ViewModuleLib {
    /// @notice The other way a chain spells "native".
    /// @dev Curve marks ETH with this sentinel instead of address(0). Both must
    ///      be recognised: calling decimals() or symbol() on it reverts, which
    ///      would take down the whole snapshot over one pool.
    address internal constant NATIVE_SENTINEL =
        0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    function isNative(address token) internal pure returns (bool) {
        return token == address(0) || token == NATIVE_SENTINEL;
    }

    /// @notice One spelling of "native" for everything leaving the viewer.
    /// @dev Protocols disagree: Uniswap V4 writes address(0), Curve and Fluid
    ///      write the sentinel. A client that has to know which protocol it is
    ///      looking at before it can compare two token addresses will sooner or
    ///      later compare them wrong. Outward-facing values are normalised to
    ///      address(0); the sentinel stays only where we talk TO a protocol.
    function normalize(address token) internal pure returns (address) {
        return isNative(token) ? address(0) : token;
    }

    /// @notice Basis points of the risk thresholds: 1e4 == 100%, as Aave reports.
    uint256 internal constant BPS = 1e4;

    /// @notice Health in Aave's units, so numbers from different protocols compare.
    /// @dev The formula is exactly the one behind `getUserAccountData`: collateral
    ///      weighted by the liquidation threshold, divided by the debt;
    ///      1e18 == 1.0. Kept common on purpose — otherwise the client would have
    ///      to work out which protocol it is looking at before it could compare
    ///      two numbers.
    ///
    ///      Computed from `usdValue` of TokenAmount rather than from raw amounts:
    ///      only in a common currency are collateral in ETH and debt in USDC
    ///      comparable. With no price (usdValue == 0 at a non-zero amount) the
    ///      factor is not invented — `present` stays false.
    ///
    ///      No debt, no factor, as in Aave: there is nothing to divide by. The
    ///      thresholds are filled in regardless, they are a property of the market
    ///      rather than of the position.
    function healthFrom(
        uint256 collateralUsd,
        uint256 debtUsd,
        uint256 ltvBps,
        uint256 liquidationThresholdBps
    ) internal pure returns (HealthInfo memory health) {
        health.ltv = ltvBps;
        health.liquidationThreshold = liquidationThresholdBps;
        if (debtUsd == 0 || collateralUsd == 0) return health;
        health.present = true;
        health.healthFactor =
            (collateralUsd * liquidationThresholdBps * 1e18) /
            (debtUsd * BPS);
    }

    /// @notice The sum of usdValue across a position's legs.
    /// @dev Its own function because every leveraged protocol needs it, and raw
    ///      amounts of different tokens must not be added together.
    function usdTotal(
        TokenAmount[] memory legs
    ) internal pure returns (uint256 total) {
        for (uint256 i; i < legs.length; i++) total += legs[i].usdValue;
    }

    /// @notice The reader was found, but its protocol address cannot be asked for.
    /// @dev This is a module failure, not an empty position: the slots may well be
    ///      occupied, and answering "no positions" would be a lie. What used to
    ///      arrive here was an empty revert that the registry turned into a
    ///      faceless "module reverted".
    function noConfigSource(
        ProtocolModuleResult memory result,
        string memory getterName
    ) internal pure returns (ProtocolModuleResult memory) {
        result.ok = false;
        result.error = string.concat("reader does not expose ", getterName);
        return result;
    }

    /// @notice The getter answered zero: the protocol is not wired to this reader.
    /// @dev Unlike the previous one, this is not a failure. A zero immutable means
    ///      the Protector physically cannot hold positions in this protocol, so an
    ///      empty answer here is honest. The string is what separates "the protocol
    ///      is not on this chain" from "there are no positions".
    function notConfigured(
        ProtocolModuleResult memory result,
        string memory getterName
    ) internal pure returns (ProtocolModuleResult memory) {
        result.ok = true;
        result.matchesReader = true;
        result.error = string.concat(
            "not configured on this reader: ",
            getterName
        );
        return result;
    }
}
