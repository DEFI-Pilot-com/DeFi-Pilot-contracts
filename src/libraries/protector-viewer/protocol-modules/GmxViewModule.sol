// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {IERC20Extended} from "../../../interfaces/IERC20Extended.sol";
import {IDataStore} from "../../../interfaces/gmx/IDataStore.sol";
import {IReader} from "../../../interfaces/gmx/IReader.sol";
import {Market} from "../../../interfaces/gmx/libraries/Market.sol";
import {Price} from "../../../interfaces/gmx/libraries/Price.sol";
import {Deposit} from "../../../interfaces/gmx/libraries/Deposit.sol";
import {Withdrawal} from "../../../interfaces/gmx/libraries/Withdrawal.sol";
import {MarketPoolValueInfo} from "../../../interfaces/gmx/libraries/MarketPoolValueInfo.sol";
import {MarketUtils} from "../../../interfaces/gmx/libraries/MarketUtils.sol";
import {IProtocolViewModule, ProtocolModuleResult, ProtocolPosition, TokenAmount, RewardAmount, IndexedBalance, HealthInfo} from "../IProtocolViewModule.sol";
import {ViewModuleLib} from "../ViewModuleLib.sol";
import {IProtectorBridge, IBridgeRegistry} from "../ProtectorBridge.sol";
import {IGmxReader} from "../IProtocolReaderViews.sol";

/// @notice GMX v2 GM-token positions.
/// @dev A GMX position is not just what is held: an order sitting in the queue
///      is already the strategy's money, it has simply left the wallet and not
///      yet arrived in the pool. Counting only the GM balance would make every
///      deposit look like a loss for as long as it is pending, and every
///      withdrawal like a windfall the moment it settles.
///
///      So all three parts are summed, as the reader does: the GM balance,
///      pending deposits in their input tokens, and pending withdrawals valued
///      in the wrapped native.
///
///      The valuation itself mirrors the reader exactly — same price scale, same
///      PnL factor, same maximise flag. The GM price is meaningless without them:
///      a different factor answers a different question about the same pool.
///
///      The GMX fee factors joined that mirror on 2026-09-21 and are why this
///      module is at 1.1.0. Until then it applied none of them and stood above
///      the reader on every GM position, so matchesReader was false there.
contract GmxViewModule is IProtocolViewModule {
    /// @notice The single door to the Protector and its readers.
    /// @dev The proxy address, not the bridge implementation: the implementation
    ///      is swapped underneath it, so a change in the Protector's or the
    ///      reader's ABI does not force this module to be rebuilt.
    IProtectorBridge public immutable BRIDGE;

    /// @notice The bridge for this call: the caller's, or this module's default.
    /// @dev Zero means "the current generation" — then the address baked in at
    ///      deployment is used. A client reading a strategy that still runs an
    ///      older Protector passes the address of the bridge built for it, and
    ///      the module is neither rebuilt nor re-registered.
    function _bridge(address bridge) private view returns (IProtectorBridge) {
        // Zero and the router's own address mean the same "read as usual". The
        // second happens when describe has already resolved the bridge and passes
        // it on to a public helper: demanding that the router be registered with
        // itself would be nonsense.
        if (bridge == address(0) || bridge == address(BRIDGE)) return BRIDGE;
        // Only what the maintainer registered may be named. The question goes to
        // the router whose address is baked in here at deployment — answering it
        // is the router's own method, not a forward to an implementation, so the
        // answer cannot be substituted.
        require(
            IBridgeRegistry(address(BRIDGE)).isBridgeRegistered(bridge),
            "Bridge not registered"
        );
        return IProtectorBridge(bridge);
    }

    constructor(address bridge) {
        require(bridge != address(0), "Zero bridge");
        BRIDGE = IProtectorBridge(bridge);
    }

    bytes32 private constant KEY = bytes32("gmx");
    bytes32 private constant KIND = bytes32("gmx");
    string private constant LIBRARY_NAME = "GmxLibrary";

    /// @dev Copied from gmxLibrary, not chosen here.
    bytes32 private constant MAX_PNL_FACTOR_FOR_WITHDRAWALS =
        keccak256(abi.encode("MAX_PNL_FACTOR_FOR_WITHDRAWALS"));
    bytes32 private constant MAX_PNL_FACTOR_FOR_TRADERS =
        keccak256(abi.encode("MAX_PNL_FACTOR_FOR_TRADERS"));
    uint8 private constant SWAP_PRICING_TYPE_DEPOSIT = 3;
    bytes32 private constant WITHDRAWAL_FEE_FACTOR =
        keccak256(abi.encode("WITHDRAWAL_FEE_FACTOR"));
    bytes32 private constant DEPOSIT_FEE_FACTOR =
        keccak256(abi.encode("DEPOSIT_FEE_FACTOR"));
    bool private constant MAXIMIZE = true;
    uint256 private constant GMX_FLOAT_PRECISION = 1e18;
    uint256 private constant GMX_FEE_FACTOR_PRECISION = 1e30;
    uint256 private constant PRICE_SCALE = 1e30;

    /// @dev The reader reads the first 100 queue entries and so does this. The
    ///      cap is theirs; matching it keeps both sides looking at the same set.
    ///      An account with more than 100 open orders would be truncated by both
    ///      — worth knowing, and worth not hiding.
    uint256 private constant QUEUE_PAGE = 100;
    bytes32 private constant ACCOUNT_DEPOSIT_LIST =
        keccak256(abi.encode("ACCOUNT_DEPOSIT_LIST"));
    bytes32 private constant ACCOUNT_WITHDRAWAL_LIST =
        keccak256(abi.encode("ACCOUNT_WITHDRAWAL_LIST"));

    /// @dev GM and a queued withdrawal are worth what the exit pays; a queued
    ///      deposit is worth the GM it will mint, so it carries both fees.
    ///      `ok` is false when the factors cannot be read: the reader reverts
    ///      there, this module reports nothing for that market instead.
    struct FeeFactors {
        bool ok;
        uint256 withdrawal;
        uint256 depositNet;
        /// @dev Which reader formula to mirror — see describe.
        bool legacy;
    }

    /// @dev One market's pricing, built once and shared by the GM balance,
    ///      the pending withdrawals and the pending deposits of that market.
    struct Pricing {
        MarketUtils.MarketPrices prices;
        int256 gmPrice;
        MarketPoolValueInfo.Props poolValue;
    }

    function moduleKey() external pure returns (bytes32) {
        return KEY;
    }

    function moduleInfo()
        external
        pure
        returns (string memory name, string memory version)
    {
        return ("GmxViewModule", "1.3.0");
    }

    function describe(
        address protector,
        bool includeEmpty,
        address bridgeAddress
    ) external view returns (ProtocolModuleResult memory result) {
        includeEmpty;
        IProtectorBridge bridge = _bridge(bridgeAddress);
        // A Protector keeps the reader it was deployed with. Readers built
        // before GmxLibrary's 2026-10-30 and 2026-11-16 changes value GM at the
        // withdrawals-cap price alone and a pending deposit at its fee-net
        // amounts. The current formula goes first; the previous one is kept
        // only if it is the one that reconciles. Neither matching leaves the
        // current answer and its mismatch in place.
        // One call site on purpose: with via-IR a second call inlines the whole
        // body again and doubles the bytecode.
        for (uint256 pass; pass < 2; pass++) {
            ProtocolModuleResult memory r = _describeAll(protector, bridge, pass == 1);
            if (pass == 0) {
                result = r;
                if (!r.readerFound || !r.ok || r.matchesReader) return result;
            } else if (r.matchesReader) {
                return r;
            }
        }
    }

    function _describeAll(
        address protector,
        IProtectorBridge bridge,
        bool legacy
    ) private view returns (ProtocolModuleResult memory result) {
        result.protocolKey = KEY;
        result.module = address(this);
        result.ok = true;

        IProtectorBridge.LibraryLocation memory location = bridge.locateLibrary(
            protector,
            LIBRARY_NAME
        );
        result.readerIndex = location.readerIndex;
        result.readerFound = location.found;
        if (!location.found) {
            result.matchesReader = true;
            return result;
        }

        address source = bridge.configSource(location);
        (address dataStore, bool okStore) = bridge.readerAddress(
            source,
            IGmxReader.GMX_DATA_STORE.selector
        );
        (address gmxReaderAddress, bool okReader) = bridge.readerAddress(
            source,
            IGmxReader.GMX_READER.selector
        );
        if (!okStore || !okReader)
            return ViewModuleLib.noConfigSource(result, "GMX_DATA_STORE");
        if (dataStore == address(0) || gmxReaderAddress == address(0))
            return ViewModuleLib.notConfigured(result, "GMX_DATA_STORE");
        IReader gmxReader = IReader(gmxReaderAddress);

        uint8[] memory slots = bridge.activeSlots(protector, location);
        ProtocolPosition[] memory positions = new ProtocolPosition[](
            slots.length
        );
        // Three entries per market at most: the GM value in WETH plus the two
        // input tokens of a pending deposit.
        address[] memory foldTokens = new address[](slots.length * 3);
        int256[] memory foldAmounts = new int256[](slots.length * 3);
        uint256 filled;

        // The wrapped native as the basket sees it: address, decimals and feed
        // in a single bridge answer. The Protector's TokenConfig is no longer
        // visible to the module — that is the whole point of the bridge.
        IProtectorBridge.BasketFeed memory weth = bridge.basketFeed(
            protector,
            address(0)
        );

        for (uint256 i; i < slots.length; i++) {
            bytes memory raw = bridge.slotData(protector, location, slots[i]);
            if (raw.length != 32) continue;
            address market = abi.decode(raw, (address));
            if (market == address(0)) continue;

            FeeFactors memory factors = _feeFactors(dataStore, market);
            factors.legacy = legacy;
            Market.Props memory props = gmxReader.getMarket(dataStore, market);
            Pricing memory pricing = _pricing(
                protector,
                dataStore,
                gmxReader,
                props,
                bridge,
                legacy
            );

            (ProtocolPosition memory position, uint256 valueInWeth) = _describe(
                protector,
                weth,
                slots[i],
                raw,
                props,
                bridge,
                factors,
                pricing
            );
            positions[i] = position;

            // Pending withdrawals are valued the same way as the GM balance and
            // land on the same index, so they are simply added to it.
            uint256 pendingWithdrawalWeth = _pendingWithdrawals(
                protector,
                dataStore,
                gmxReader,
                weth,
                market,
                bridge,
                factors,
                pricing
            );
            uint256 wethTotal = valueInWeth + pendingWithdrawalWeth;
            if (wethTotal > 0) {
                // Folded into WETH, exactly where the reader puts it: a GM token
                // has no index of its own, and the strategy's exposure is the
                // pool's value expressed in the wrapped native.
                foldTokens[filled] = weth.token;
                foldAmounts[filled++] = int256(wethTotal);
            }

            // A pending deposit is still in its INPUT tokens — it has not become
            // GM yet — so it folds under those, not under WETH.
            (
                address longToken,
                uint256 longAmount,
                address shortToken,
                uint256 shortAmount
            ) = _pendingDeposits(
                    protector,
                    dataStore,
                    gmxReader,
                    props,
                    factors,
                    pricing
                );
            if (longAmount > 0) {
                foldTokens[filled] = longToken;
                foldAmounts[filled++] = int256(longAmount);
            }
            if (shortAmount > 0) {
                foldTokens[filled] = shortToken;
                foldAmounts[filled++] = int256(shortAmount);
            }
        }

        assembly ("memory-safe") {
            mstore(foldTokens, filled)
            mstore(foldAmounts, filled)
        }
        result.positions = positions;

        (result.matchesReader, result.readerMismatch) = bridge
            .compareWithReader(
                protector,
                location,
                slots,
                bridge.foldToIndexes(protector, foldTokens, foldAmounts)
            );
    }

    function _describe(
        address protector,
        IProtectorBridge.BasketFeed memory weth,
        uint8 slot,
        bytes memory raw,
        Market.Props memory props,
        IProtectorBridge bridge,
        FeeFactors memory factors,
        Pricing memory pricing
    )
        private
        view
        returns (ProtocolPosition memory position, uint256 valueInWeth)
    {
        position.kind = KIND;
        position.slot = slot;
        position.readerData = raw;
        position.borrowed = new TokenAmount[](0);
        position.accrued = new TokenAmount[](0);
        position.rewards = new RewardAmount[](0);
        position.health = HealthInfo(false, 0, 0, 0);
        position.supplied = new TokenAmount[](0);

        address market = _marketOf(props);
        IERC20Extended marketToken = IERC20Extended(props.marketToken);
        uint256 gmBalance = marketToken.balanceOf(address(protector));

        position.extra = abi.encode(
            market,
            props.marketToken,
            props.indexToken,
            props.longToken,
            props.shortToken,
            gmBalance,
            // Pending orders ARE included in this position's totals.
            true
        );

        if (gmBalance == 0 || !factors.ok) return (position, 0);

        // The second return value is the pool composition. It arrives with the
        // same call that prices GM, so splitting the position into sides costs
        // no extra request at all.
        int256 gmPrice = pricing.gmPrice;
        MarketPoolValueInfo.Props memory poolValue = pricing.poolValue;
        // The reader values GM only at a positive price since 2026-10-30; the
        // older one let a zero price through to a zero value. Same outcome.
        if (gmPrice <= 0) return (position, 0);

        uint256 wethPriceE30 = _priceE30(protector, weth.token, bridge);
        if (wethPriceE30 == 0) return (position, 0);

        valueInWeth = _gmToWeth(
            gmBalance,
            gmPrice,
            factors,
            uint256(marketToken.decimals()),
            weth,
            wethPriceE30
        );

        // DISPLAY shows the composition, the FOLD is still WETH.
        //
        // GM is a single fungible token, and the reader folds all of it into
        // NATIVE_INDEX: GM has no basket index of its own. The fold must not
        // change, otherwise matchesReader starts lying — valueInWeth is what
        // still goes up. The client, meanwhile, is shown what stands behind the
        // share: how much of the long side and how much of the short. An ETH/USD
        // position used to look like pure ETH even though half of it is USDC.
        //
        // The pool share is proportional to our GM within the total supply.
        uint256 gmSupply = IERC20Extended(props.marketToken).totalSupply();
        uint256 poolUsd = poolValue.longTokenUsd + poolValue.shortTokenUsd;

        // The scale is derived from GMX numbers ONLY, and within one scale.
        //
        // This is easy to get wrong, and it was got wrong once: usdE30 above is
        // already divided by GMX_FLOAT_PRECISION while longTokenUsd arrives as
        // raw e30 — their ratio is meaningless and zeroed both legs on a live
        // position. Hence poolValue.poolValue, the very figure GMX derives the
        // GM price from: it shares a scale with longTokenUsd/shortTokenUsd, and
        // the gmBalance/gmSupply share cancels out in the ratio.
        //
        // Why scale at all: a plain share of longTokenAmount/shortTokenAmount
        // values MORE than the position, because the GM price also accounts for
        // traders' open PnL and fees. On a live position the two differed by
        // 4.8% ($0.6284 against $0.5997). The client sums usdValue across the
        // legs, and that sum must match the position's value.
        if (gmSupply == 0 || poolUsd == 0 || poolValue.poolValue <= 0) {
            position.supplied = new TokenAmount[](1);
            position.supplied[0] = bridge.toTokenAmount(
                protector,
                weth.token,
                valueInWeth
            );
            return (position, valueInWeth);
        }

        // The legs carry the exit fee too, otherwise their sum stops matching
        // the position's value, which is now net of it.
        uint256 netPoolUsd = (uint256(poolValue.poolValue) *
            (GMX_FEE_FACTOR_PRECISION - factors.withdrawal)) /
            GMX_FEE_FACTOR_PRECISION;
        uint256 longAmount = (((poolValue.longTokenAmount * gmBalance) /
            gmSupply) * netPoolUsd) / poolUsd;
        uint256 shortAmount = (((poolValue.shortTokenAmount * gmBalance) /
            gmSupply) * netPoolUsd) / poolUsd;

        // Single-sided markets: long and short are the same token, and two rows
        // for it would read as two different positions.
        if (props.longToken == props.shortToken) {
            position.supplied = new TokenAmount[](1);
            position.supplied[0] = bridge.toTokenAmount(
                protector,
                props.longToken,
                longAmount + shortAmount
            );
            return (position, valueInWeth);
        }

        position.supplied = new TokenAmount[](2);
        position.supplied[0] = bridge.toTokenAmount(
            protector,
            props.longToken,
            longAmount
        );
        position.supplied[1] = bridge.toTokenAmount(
            protector,
            props.shortToken,
            shortAmount
        );
    }

    function _feeFactors(
        address dataStore,
        address market
    ) private view returns (FeeFactors memory factors) {
        uint256 withdrawalFactor;
        uint256 depositFactor;
        try
            IDataStore(dataStore).getUint(
                keccak256(abi.encode(WITHDRAWAL_FEE_FACTOR, market, false))
            )
        returns (uint256 value) {
            withdrawalFactor = value;
        } catch {
            return factors;
        }
        try
            IDataStore(dataStore).getUint(
                keccak256(abi.encode(DEPOSIT_FEE_FACTOR, market, false))
            )
        returns (uint256 value) {
            depositFactor = value;
        } catch {
            return factors;
        }
        if (
            withdrawalFactor >= GMX_FEE_FACTOR_PRECISION ||
            depositFactor >= GMX_FEE_FACTOR_PRECISION
        ) return factors;

        factors.ok = true;
        factors.withdrawal = withdrawalFactor;
        factors.depositNet =
            ((GMX_FEE_FACTOR_PRECISION - depositFactor) *
                (GMX_FEE_FACTOR_PRECISION - withdrawalFactor)) /
            GMX_FEE_FACTOR_PRECISION;
    }

    /// @notice Input tokens of this market's pending deposits.
    function _pendingDeposits(
        address protector,
        address dataStore,
        IReader gmxReader,
        Market.Props memory props,
        FeeFactors memory factors,
        Pricing memory pricing
    )
        private
        view
        returns (
            address longToken,
            uint256 longAmount,
            address shortToken,
            uint256 shortAmount
        )
    {
        if (!factors.ok) return (address(0), 0, address(0), 0);

        bytes32 listKey = keccak256(
            abi.encode(ACCOUNT_DEPOSIT_LIST, address(protector))
        );
        bytes32[] memory keys;
        try
            IDataStore(dataStore).getBytes32ValuesAt(listKey, 0, QUEUE_PAGE)
        returns (bytes32[] memory k) {
            keys = k;
        } catch {
            return (address(0), 0, address(0), 0);
        }

        for (uint256 i; i < keys.length; i++) {
            try gmxReader.getDeposit(dataStore, keys[i]) returns (
                Deposit.Props memory deposit
            ) {
                // Only this market's orders: the queue is per ACCOUNT, and a
                // deposit into another market belongs to another position.
                if (deposit.addresses.market != _marketOf(props)) continue;
                uint256 netFactor = factors.legacy
                    ? factors.depositNet
                    : _depositNetFactor(
                        dataStore,
                        gmxReader,
                        props,
                        deposit,
                        factors,
                        pricing
                    );
                if (deposit.numbers.initialLongTokenAmount != 0) {
                    longToken = deposit.addresses.initialLongToken;
                    longAmount +=
                        (deposit.numbers.initialLongTokenAmount * netFactor) /
                        GMX_FEE_FACTOR_PRECISION;
                }
                if (deposit.numbers.initialShortTokenAmount != 0) {
                    shortToken = deposit.addresses.initialShortToken;
                    shortAmount +=
                        (deposit.numbers.initialShortTokenAmount * netFactor) /
                        GMX_FEE_FACTOR_PRECISION;
                }
            } catch {}
        }
    }

    /// @notice This market's pending withdrawals, valued in the wrapped native.
    function _pendingWithdrawals(
        address protector,
        address dataStore,
        IReader gmxReader,
        IProtectorBridge.BasketFeed memory weth,
        address market,
        IProtectorBridge bridge,
        FeeFactors memory factors,
        Pricing memory pricing
    ) private view returns (uint256 amountInWeth) {
        if (!factors.ok) return 0;

        bytes32 listKey = keccak256(
            abi.encode(ACCOUNT_WITHDRAWAL_LIST, address(protector))
        );
        bytes32[] memory keys;
        try
            IDataStore(dataStore).getBytes32ValuesAt(listKey, 0, QUEUE_PAGE)
        returns (bytes32[] memory k) {
            keys = k;
        } catch {
            return 0;
        }

        uint256 wethPriceE30 = _priceE30(protector, weth.token, bridge);
        if (wethPriceE30 == 0) return 0;

        for (uint256 i; i < keys.length; i++) {
            try gmxReader.getWithdrawal(dataStore, keys[i]) returns (
                Withdrawal.Props memory withdrawal
            ) {
                if (withdrawal.addresses.market != market) continue;
                if (withdrawal.numbers.marketTokenAmount == 0) continue;

                // Same market as the slot, so the price built for the slot is
                // the one the reader asks for here as well.
                if (pricing.gmPrice <= 0) continue;
                amountInWeth += _gmToWeth(
                    withdrawal.numbers.marketTokenAmount,
                    pricing.gmPrice,
                    factors,
                    uint256(IERC20Extended(market).decimals()),
                    weth,
                    wethPriceE30
                );
            } catch {}
        }
    }

    /// @dev The slot's market address. Market.Props carries the GM token, which
    ///      in GMX V2 IS the market address.
    function _marketOf(
        Market.Props memory props
    ) private pure returns (address) {
        return props.marketToken;
    }

    /// @notice The market's prices and GM price, as the reader of this
    ///         generation builds them.
    /// @dev Current reader (GmxLibrary after 2026-11-16): the LOWER of the GM
    ///      prices with the withdrawals and the traders PnL caps, and no GM
    ///      price at all while a market token is unpriced. Legacy: the
    ///      withdrawals cap only, asked even with a zero price.
    function _pricing(
        address protector,
        address dataStore,
        IReader gmxReader,
        Market.Props memory props,
        IProtectorBridge bridge,
        bool legacy
    ) private view returns (Pricing memory pricing) {
        pricing.prices.indexTokenPrice = _price(protector, props.indexToken, bridge);
        pricing.prices.longTokenPrice = _price(protector, props.longToken, bridge);
        pricing.prices.shortTokenPrice = _price(protector, props.shortToken, bridge);
        if (
            !legacy &&
            (pricing.prices.indexTokenPrice.min == 0 ||
                pricing.prices.longTokenPrice.min == 0 ||
                pricing.prices.shortTokenPrice.min == 0)
        ) return pricing;

        (pricing.gmPrice, pricing.poolValue) = gmxReader.getMarketTokenPrice(
            dataStore,
            props,
            pricing.prices.indexTokenPrice,
            pricing.prices.longTokenPrice,
            pricing.prices.shortTokenPrice,
            MAX_PNL_FACTOR_FOR_WITHDRAWALS,
            MAXIMIZE
        );
        if (legacy) return pricing;
        (int256 tradersPrice, MarketPoolValueInfo.Props memory tradersPool) = gmxReader
            .getMarketTokenPrice(
                dataStore,
                props,
                pricing.prices.indexTokenPrice,
                pricing.prices.longTokenPrice,
                pricing.prices.shortTokenPrice,
                MAX_PNL_FACTOR_FOR_TRADERS,
                MAXIMIZE
            );
        // The pool composition goes with the price that was chosen, so the
        // displayed legs keep summing up to the value.
        if (tradersPrice < pricing.gmPrice) {
            pricing.gmPrice = tradersPrice;
            pricing.poolValue = tradersPool;
        }
    }

    /// @notice A GM amount in wrapped-native units, net of the exit fee.
    /// @dev The order of operations is the reader's, so the fold matches it
    ///      wei for wei. Current: `_gmValueE30(...) / wethPriceE30`, prices per
    ///      smallest unit. Legacy: through a per-whole-token USD value; equal up
    ///      to rounding while GM and the wrapped native both have 18 decimals.
    function _gmToWeth(
        uint256 gmAmount,
        int256 gmPrice,
        FeeFactors memory factors,
        uint256 gmDecimals,
        IProtectorBridge.BasketFeed memory weth,
        uint256 wethPriceE30
    ) private pure returns (uint256) {
        if (!factors.legacy)
            return
                (((uint256(gmPrice) *
                    (GMX_FEE_FACTOR_PRECISION - factors.withdrawal)) /
                    GMX_FEE_FACTOR_PRECISION) * gmAmount) /
                GMX_FLOAT_PRECISION /
                wethPriceE30;
        uint256 usdE30 = (((uint256(gmPrice) *
            (GMX_FEE_FACTOR_PRECISION - factors.withdrawal)) /
            GMX_FEE_FACTOR_PRECISION) * gmAmount) /
            (10 ** gmDecimals * GMX_FLOAT_PRECISION);
        return (usdE30 * (10 ** uint256(weth.tokenDecimals))) / wethPriceE30;
    }

    /// @notice The share of a pending deposit the current reader counts: the
    ///         lower of the fee-net share and what GMX quotes it would mint now,
    ///         price impact included. Zero while the GM price is unknown.
    function _depositNetFactor(
        address dataStore,
        IReader gmxReader,
        Market.Props memory props,
        Deposit.Props memory deposit,
        FeeFactors memory factors,
        Pricing memory pricing
    ) private view returns (uint256) {
        uint256 longAmount = deposit.numbers.initialLongTokenAmount;
        uint256 shortAmount = deposit.numbers.initialShortTokenAmount;
        uint256 depositValueE30 = longAmount *
            pricing.prices.longTokenPrice.min +
            shortAmount *
            pricing.prices.shortTokenPrice.min;
        if (pricing.gmPrice <= 0 || depositValueE30 == 0) return 0;
        uint256 out = gmxReader.getDepositAmountOut(
            dataStore,
            props,
            pricing.prices,
            longAmount,
            shortAmount,
            address(0),
            SWAP_PRICING_TYPE_DEPOSIT,
            true
        );
        uint256 quoted = ((((uint256(pricing.gmPrice) *
            (GMX_FEE_FACTOR_PRECISION - factors.withdrawal)) /
            GMX_FEE_FACTOR_PRECISION) * out) / GMX_FLOAT_PRECISION) *
            GMX_FEE_FACTOR_PRECISION /
            depositValueE30;
        return Math.min(factors.depositNet, quoted);
    }

    function _price(
        address protector,
        address token,
        IProtectorBridge bridge
    ) private view returns (Price.Props memory) {
        uint256 mid = _priceE30(protector, token, bridge);
        // Min and max are the same value on purpose: the reader passes a single
        // mid price too. Widening the band here would quietly change which side
        // of the spread the market token is valued at.
        return Price.Props({min: mid, max: mid});
    }

    /// @dev The reader's own e30 conversion, heartbeat check included. A stale
    ///      feed must stop the valuation rather than pass an old price along —
    ///      GM prices move with the pool, and an outdated one is not a small
    ///      error but a wrong answer. The feed itself and the staleness check
    ///      live in the bridge: that is reading the Protector's config, not
    ///      knowledge about GMX.
    function _priceE30(
        address protector,
        address token,
        IProtectorBridge bridge
    ) private view returns (uint256) {
        IProtectorBridge.BasketFeed memory feed = bridge.basketFeed(
            protector,
            token
        );
        // A market token can be an aux registry token instead of a basket one —
        // the reader prices exactly those, through the main token and the aux
        // rate. Stopping at "not in the basket" would return a zero price, and
        // a zero price silently values the entire GM position at nothing.
        if (!feed.inBasket) return _priceE30FromAux(protector, token, bridge);
        if (!feed.ok) return 0;

        uint256 price = feed.price;
        uint256 decimals = feed.decimals;

        if (!feed.isUsdDenominated) {
            address wethToken = bridge.basketTokens(protector)[bridge.wethIndex(protector)].token;
            IProtectorBridge.BasketFeed memory weth = bridge.basketFeed(
                protector,
                wethToken
            );
            if (!weth.ok) return 0;
            price = price * weth.price;
            decimals =
                uint256(feed.feedDecimals) +
                uint256(weth.feedDecimals) +
                uint256(feed.tokenDecimals);
        }

        if (decimals > 30) return price / (10 ** (decimals - 30));
        return price * (10 ** (30 - decimals));
    }

    /// @dev The reader's own formula for an aux token (`gmxLibrary`): the main
    ///      token's price times the Protector's aux rate. The rate is main-token
    ///      raw units per aux raw unit scaled by 1e45, and the main token's e30
    ///      price is per raw unit too, so the product is the aux token's e30 price
    ///      per raw unit — no decimals needed, which is what lets a synthetic aux
    ///      index token, which has none, be priced at all.
    function _priceE30FromAux(
        address protector,
        address token,
        IProtectorBridge bridge
    ) private view returns (uint256) {
        IProtectorBridge.AuxRate memory r = bridge.auxRate(protector, token);
        if (!r.found || !r.ok) return 0;
        uint256 mainE30 = _priceE30(protector, r.mainToken, bridge);
        if (mainE30 == 0) return 0;
        return Math.mulDiv(mainE30, r.rate, r.scale);
    }
}
