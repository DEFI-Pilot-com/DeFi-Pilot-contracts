// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ActionType, ProtectorV2} from "../ProtectorV2.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {BalanceReport, newReport, findPriceSlot} from "./libraries/BalanceAccumulator.sol";
import {
    ApproxParams,
    IPActionSwapPTV3,
    LimitOrderData,
    SwapType,
    TokenInput,
    TokenOutput
} from "../interfaces/pendle/IPActionSwapPTV3.sol";
import {IPActionMiscV3} from "../interfaces/pendle/IPActionMiscV3.sol";
import {IPendlePYLpOracle} from "../interfaces/pendle/IPendlePYLpOracle.sol";
import {IPendleMarketFactory} from "../interfaces/pendle/IPendleMarketFactory.sol";
import {IPGaugeController} from "../interfaces/pendle/IPGaugeController.sol";
import {IPMarket} from "../interfaces/pendle/IPMarket.sol";
import {ISYToken} from "../interfaces/pendle/ISYToken.sol";

/// @notice Library that classifies Protector swaps between a token and Pendle PT and the redemption of PT after
///         expiry through the Pendle router, and reports the Protector's PT as its underlying asset.
/// @dev reader_data of a slot is abi.encode(address market). Pendle's address(0) for native ETH is accounted as the
///      Protector's WETH.
library PendleLibrary {
    /// @notice Router selectors: buy PT for an exact token amount, sell an exact PT amount for a token, redeem PT
    ///         for a token after expiry.
    bytes4 internal constant SWAP_EXACT_TOKEN_FOR_PT = IPActionSwapPTV3.swapExactTokenForPt.selector;
    bytes4 internal constant SWAP_EXACT_PT_FOR_TOKEN = IPActionSwapPTV3.swapExactPtForToken.selector;
    bytes4 internal constant REDEEM_PY_TO_TOKEN = IPActionMiscV3.redeemPyToToken.selector;
    /// @notice 15-minute oracle window, in seconds.
    uint32 internal constant PENDLE_TWAP_DURATION = 900;
    /// @notice Scale of the Pendle oracle rates.
    uint256 internal constant PENDLE_RATE_SCALE = 1e18;
    /// @notice Scale of the Protector's balance change limits (1e18 = 100%).
    uint256 internal constant POINTS_SCALE = 1e18;

    /// @notice Sends both PT swap selectors and the PT redemption to calldata verification when the slot holds a
    ///         market; anything else is NOT_ALLOWED.
    /// @param protector Protector executing the action.
    /// @param selector First 4 bytes of the action calldata.
    /// @param pendle_router Pendle router.
    /// @param contract_index Reader slot of the market, in the Pendle range.
    /// @return Action type.
    /// @return Callee, the router; zero when not allowed.
    /// @return Approval receiver, the router; zero when not allowed.
    function getActionTypeBySelector(ProtectorV2 protector, bytes4 selector, address pendle_router, uint8 contract_index)
        external
        view
        returns (ActionType, address, address)
    {
        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (abi.decode(protocol_data, (address)) == address(0)) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }
        if (pendle_router != address(0) && _isPendleSwapSelector(selector)) {
            return (ActionType.CALLDATA_VERIFICATION_NEEDED, pendle_router, pendle_router);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Validates a PT swap on the slot's market, or the redemption of the market's PT after expiry: the
    ///         market asset or yield token must be accounted, PT or the output goes to the Protector, and the call goes
    ///         straight through the SY without an aggregator or limit orders.
    /// @dev The token swapped in or out must be exactly the token the SY mints from or redeems to, and must be
    ///      accounted. The minimum output (minPtOut, or minTokenOut of the output) must be at least the fair output
    ///      at the 15-minute TWAP PT/SY rate less the Protector's ACTION_BALANCE_DELTA_LIMIT, so neither a sandwich
    ///      nor an underpaid ApproxParams search that leaves part of the payment in the market can cost more than
    ///      that limit. The market stops swaps at expiry, so after it PT is redeemed through the market's YT, which
    ///      needs no YT once expired; the redemption is allowed only then.
    /// @param protector Protector executing the action.
    /// @param data Full action calldata, selector included.
    /// @param pendle_router Pendle router.
    /// @param pendle_oracle Pendle PY/LP oracle, source of the TWAP rate.
    /// @param contract_index Reader slot of the market, in the Pendle range.
    /// @return Action type, ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT or NOT_ALLOWED.
    /// @return Callee, the router; zero when not allowed.
    /// @return Approval receiver, the router; zero when not allowed.
    function getActionTypeByCalldata(
        ProtectorV2 protector,
        bytes calldata data,
        address pendle_router,
        IPendlePYLpOracle pendle_oracle,
        uint8 contract_index
    ) external view returns (ActionType, address, address) {
        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
        address market = abi.decode(protocol_data, (address));
        if (market == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));

        if (pendle_router == address(0) || market == address(0) || data.length < 4) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }
        bytes4 selector = bytes4(data[0:4]);

        (address sy,, address yt) = IPMarket(market).readTokens();
        (, address market_asset,) = ISYToken(sy).assetInfo();
        if (
            !_isAccountedToken(protector, _resolveNative(protector, market_asset))
                && !_isAccountedToken(protector, ISYToken(sy).yieldToken())
        ) return (ActionType.NOT_ALLOWED, address(0), address(0));
        uint256 twap_pt_to_sy_rate = pendle_oracle.getPtToSyRate(market, PENDLE_TWAP_DURATION);

        if (selector == SWAP_EXACT_TOKEN_FOR_PT) {
            (
                address receiver,
                address cd_market,
                uint256 min_pt_out,
                ,
                TokenInput memory input,
                LimitOrderData memory limit
            ) = abi.decode(data[4:], (address, address, uint256, ApproxParams, TokenInput, LimitOrderData));
            if (
                receiver != address(protector) || cd_market != market
                    || input.swapData.swapType != SwapType.NONE || limit.limitRouter != address(0)
                    || input.tokenMintSy != input.tokenIn
                    || !_isAccountedToken(protector, _resolveNative(protector, input.tokenIn))
                    || !_isMinOutFair(
                        protector,
                        min_pt_out,
                        ISYToken(sy).previewDeposit(input.tokenMintSy, input.netTokenIn) * PENDLE_RATE_SCALE
                            / twap_pt_to_sy_rate
                    )
            ) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return (ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, pendle_router, pendle_router);
        }

        if (selector == SWAP_EXACT_PT_FOR_TOKEN) {
            (
                address receiver,
                address cd_market,
                uint256 exact_pt_in,
                TokenOutput memory output,
                LimitOrderData memory limit
            ) = abi.decode(data[4:], (address, address, uint256, TokenOutput, LimitOrderData));
            if (
                receiver != address(protector) || cd_market != market || output.swapData.swapType != SwapType.NONE
                    || limit.limitRouter != address(0)
                    || output.tokenRedeemSy != output.tokenOut
                    || !_isAccountedToken(protector, _resolveNative(protector, output.tokenRedeemSy))
                    || !_isMinOutFair(
                        protector,
                        output.minTokenOut,
                        ISYToken(sy).previewRedeem(
                            output.tokenRedeemSy, exact_pt_in * twap_pt_to_sy_rate / PENDLE_RATE_SCALE
                        )
                    )
            ) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return (ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, pendle_router, pendle_router);
        }

        if (selector == REDEEM_PY_TO_TOKEN) {
            (address receiver, address cd_yt, uint256 net_py_in, TokenOutput memory output) =
                abi.decode(data[4:], (address, address, uint256, TokenOutput));
            if (
                receiver != address(protector) || cd_yt != yt || !IPMarket(market).isExpired()
                    || output.swapData.swapType != SwapType.NONE || output.tokenRedeemSy != output.tokenOut
                    || !_isAccountedToken(protector, _resolveNative(protector, output.tokenRedeemSy))
                    || !_isMinOutFair(
                        protector,
                        output.minTokenOut,
                        ISYToken(sy).previewRedeem(
                            output.tokenRedeemSy, net_py_in * twap_pt_to_sy_rate / PENDLE_RATE_SCALE
                        )
                    )
            ) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return (ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, pendle_router, pendle_router);
        }

        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Reports the Protector's PT of the slot's market as its underlying asset; an empty slot or a zero PT
    ///         balance reports nothing.
    /// @dev PT is valued at the 15-minute TWAP in every NAV and batch snapshot. If the asset is not accounted but the
    ///      yield token is, PT is valued through SY as the yield token (SY.previewRedeem) instead. Reverts if the SY
    ///      asset type is not TOKEN or an oracle or SY call reverts.
    /// @param protector Protector whose PT is reported.
    /// @param pendle_oracle Pendle PY/LP oracle.
    /// @param contract_index Reader slot of the market, in the Pendle range.
    /// @return report At most one entry: the asset or the yield token, in token units.
    function addTokenBalances(ProtectorV2 protector, IPendlePYLpOracle pendle_oracle, uint8 contract_index)
        external
        view
        returns (BalanceReport memory report)
    {
        report = newReport(1);

        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length == 0) return report;
        require(protocol_data.length == 32, "PDL: data");
        address market = abi.decode(protocol_data, (address));
        require(market != address(0), "PDL: market");

        (address sy, address pt,) = IPMarket(market).readTokens();
        (ISYToken.AssetType asset_type, address asset,) = ISYToken(sy).assetInfo();
        require(asset_type == ISYToken.AssetType.TOKEN, "PDL: asset type");

        IERC20Extended asset_token = IERC20Extended(_resolveNative(protector, asset));

        uint256 pt_balance = IERC20Extended(pt).balanceOf(address(protector));
        if (pt_balance == 0) return report;

        (IERC20Extended[] memory tokens,,) = protector.getTokensInfo(false, false, true);
        (bool asset_found,) = findPriceSlot(protector, tokens, asset_token);
        if (!asset_found) {
            address yield_token = ISYToken(sy).yieldToken();
            if (yield_token != address(0)) {
                (bool yield_token_found,) = findPriceSlot(protector, tokens, IERC20Extended(yield_token));
                if (yield_token_found) {
                    uint256 twap_rate = pendle_oracle.getPtToSyRate(market, PENDLE_TWAP_DURATION);
                    uint256 sy_amount = Math.mulDiv(
                        pt_balance,
                        twap_rate,
                        PENDLE_RATE_SCALE
                    );
                    report.reportBalance(
                        IERC20Extended(yield_token), ISYToken(sy).previewRedeem(yield_token, sy_amount), false
                    );
                    return report;
                }
            }
        }

        uint256 twap_rate = pendle_oracle.getPtToAssetRate(market, PENDLE_TWAP_DURATION);
        report.reportBalance(asset_token, Math.mulDiv(pt_balance, twap_rate, PENDLE_RATE_SCALE), false);
    }

    /// @notice Accepts a slot payload naming a market created by an allowed Pendle factory and valid there, with an SY
    ///         of asset type TOKEN, a ready 15-minute TWAP oracle, whitelisted by the gauge controller, and whose PT no
    ///         other slot of the range already holds.
    /// @dev The asset is not required to be accounted here; swaps on the slot are rejected until it or the yield
    ///      token is.
    /// @param protector Protector storing the payload.
    /// @param pendle_oracle Pendle PY/LP oracle.
    /// @param contract_index Reader slot being written.
    /// @param range_start First slot of the Pendle range.
    /// @param range_length Number of slots in the Pendle range.
    /// @param data Payload to store, abi.encode(address market).
    /// @param pendle_market_factory Pendle market factory, first generation.
    /// @param pendle_market_factory_v3 Pendle market factory V3.
    /// @param pendle_market_factory_v4 Pendle market factory V4.
    /// @param pendle_market_factory_v5 Pendle market factory V5.
    /// @param pendle_market_factory_v6 Pendle market factory V6.
    /// @param pendle_gauge_controller Pendle gauge controller.
    /// @return True if the payload may be stored.
    function isMarketAllowed(
        ProtectorV2 protector,
        IPendlePYLpOracle pendle_oracle,
        uint8 contract_index,
        uint8 range_start,
        uint8 range_length,
        bytes calldata data,
        address pendle_market_factory,
        address pendle_market_factory_v3,
        address pendle_market_factory_v4,
        address pendle_market_factory_v5,
        address pendle_market_factory_v6,
        address pendle_gauge_controller
    ) external view returns (bool) {
        if (data.length != 32) return false;

        address market = abi.decode(data, (address));
        if (market == address(0) || address(pendle_oracle) == address(0)) return false;
        if (pendle_gauge_controller == address(0)) return false;

        address factory;
        try IPMarket(market).factory() returns (address _factory) {
            factory = _factory;
        } catch {
            return false;
        }
        if (
            !_isPendleMarketFactoryAllowed(
                factory,
                pendle_market_factory,
                pendle_market_factory_v3,
                pendle_market_factory_v4,
                pendle_market_factory_v5,
                pendle_market_factory_v6
            )
        ) {
            return false;
        }

        try IPendleMarketFactory(factory).isValidMarket(market) returns (bool is_valid_market) {
            if (!is_valid_market) return false;
        } catch {
            return false;
        }

        address sy;
        address pt;
        try IPMarket(market).readTokens() returns (address _sy, address _pt, address) {
            sy = _sy;
            pt = _pt;
        } catch {
            return false;
        }
        if (sy == address(0) || pt == address(0)) return false;

        ISYToken.AssetType asset_type;
        try ISYToken(sy).assetInfo() returns (ISYToken.AssetType _t, address, uint8) {
            asset_type = _t;
        } catch {
            return false;
        }
        if (asset_type != ISYToken.AssetType.TOKEN) return false;

        try pendle_oracle.getOracleState(market, PENDLE_TWAP_DURATION) returns (
            bool increase_cardinality_required, uint16, bool oldest_observation_satisfied
        ) {
            if (increase_cardinality_required || !oldest_observation_satisfied) return false;
        } catch {
            return false;
        }

        try pendle_oracle.getPtToAssetRate(market, PENDLE_TWAP_DURATION) returns (uint256) {} catch {
            return false;
        }

        try IPGaugeController(pendle_gauge_controller).isWhitelisted(market) returns (bool ok) {
            if (!ok) return false;
        } catch {
            return false;
        }
        return _isUniqueInRange(protector, contract_index, range_start, range_length, pt);
    }

    /// @notice Maps Pendle's address(0) for native ETH to the Protector's WETH; other tokens pass through.
    /// @param protector Protector whose WETH is used.
    /// @param token Token address from Pendle.
    /// @return Token address used for accounting.
    function _resolveNative(ProtectorV2 protector, address token) internal view returns (address) {
        return token == address(0) ? address(protector.getToken(protector.NATIVE_INDEX()).token) : token;
    }

    /// @notice True if the minimum output loses at most the Protector's ACTION_BALANCE_DELTA_LIMIT of the fair output.
    /// @param protector Protector executing the action.
    /// @param min_out Minimum output set in the calldata.
    /// @param fair_out Output at the TWAP rate.
    /// @return True if the minimum output is fair enough.
    function _isMinOutFair(ProtectorV2 protector, uint256 min_out, uint256 fair_out) internal view returns (bool) {
        return min_out >= fair_out - fair_out * protector.ACTION_BALANCE_DELTA_LIMIT() / POINTS_SCALE;
    }

    /// @notice True for either PT swap selector or the PT redemption.
    /// @param selector First 4 bytes of the action calldata.
    /// @return True if the selector is allowed.
    function _isPendleSwapSelector(bytes4 selector) internal pure returns (bool) {
        return selector == SWAP_EXACT_TOKEN_FOR_PT || selector == SWAP_EXACT_PT_FOR_TOKEN
            || selector == REDEEM_PY_TO_TOKEN;
    }

    /// @notice True if the factory is one of the configured Pendle market factories.
    /// @param factory Factory of the market.
    /// @param pendle_market_factory Pendle market factory, first generation.
    /// @param pendle_market_factory_v3 Pendle market factory V3.
    /// @param pendle_market_factory_v4 Pendle market factory V4.
    /// @param pendle_market_factory_v5 Pendle market factory V5.
    /// @param pendle_market_factory_v6 Pendle market factory V6.
    /// @return True if the factory is allowed.
    function _isPendleMarketFactoryAllowed(
        address factory,
        address pendle_market_factory,
        address pendle_market_factory_v3,
        address pendle_market_factory_v4,
        address pendle_market_factory_v5,
        address pendle_market_factory_v6
    ) internal pure returns (bool) {
        return factory == pendle_market_factory || factory == pendle_market_factory_v3
            || factory == pendle_market_factory_v4 || factory == pendle_market_factory_v5
            || factory == pendle_market_factory_v6;
    }

    /// @notice True if no other slot of the range stores a market with the same PT.
    /// @dev Two slots with the same PT would report the same PT balance twice.
    /// @param protector Protector storing the payload.
    /// @param currentIndex Reader slot being written, skipped in the comparison.
    /// @param rangeStart First slot of the Pendle range.
    /// @param rangeLength Number of slots in the Pendle range.
    /// @param pt PT of the market being stored.
    /// @return True if the PT is unique within the range.
    function _isUniqueInRange(
        ProtectorV2 protector,
        uint8 currentIndex,
        uint8 rangeStart,
        uint8 rangeLength,
        address pt
    ) internal view returns (bool) {
        for (uint8 i = rangeStart; i < rangeStart + rangeLength; i++) {
            if (i == currentIndex) continue;
            bytes memory existing = protector.reader_data(IProtocolReaderV2(address(this)), i);
            if (existing.length == 0) continue;
            (, address existing_pt,) = IPMarket(abi.decode(existing, (address))).readTokens();
            if (existing_pt == pt) return false;
        }
        return true;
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
