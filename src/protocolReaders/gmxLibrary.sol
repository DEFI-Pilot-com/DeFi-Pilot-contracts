// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ActionType, ProtectorV2, TokenConfig, AUX_RATE_SCALE} from "../ProtectorV2.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {BalanceReport, newReport} from "./libraries/BalanceAccumulator.sol";
import {IDataStore} from "../interfaces/gmx/IDataStore.sol";
import {IReader} from "../interfaces/gmx/IReader.sol";
import {Market} from "../interfaces/gmx/libraries/Market.sol";
import {MarketUtils} from "../interfaces/gmx/libraries/MarketUtils.sol";
import {Price} from "../interfaces/gmx/libraries/Price.sol";
import {Withdrawal} from "../interfaces/gmx/libraries/Withdrawal.sol";
import {Deposit} from "../interfaces/gmx/libraries/Deposit.sol";
import {DepositUtils} from "../interfaces/gmx/libraries/DepositUtils.sol";
import {WithdrawalUtils} from "../interfaces/gmx/libraries/WithdrawalUtils.sol";

/// @notice Library that classifies Protector deposits into and withdrawals from GMX v2 GM markets and reports the
///         Protector's GM tokens and pending requests as WETH value.
/// @dev reader_data of a slot is abi.encode(address market). GMX deposits and withdrawals are two-step: the
///      Protector sends funds to the GMX vault and creates a request through ExchangeRouter.multicall, and a keeper
///      executes it later: a deposit mints GM to the receiver, a withdrawal burns GM and pays the market's long and
///      short tokens to the receiver. Until then the request is reported from the GMX DataStore. Up to the execution
///      fee paid to the keeper is lost (GMX refunds the unused part); the pilot covers it with a donation.
library GmxLibrary {
    /// @notice GMX DataStore keys: per-account pending request lists, PnL caps and per-market fee factors.
    /// @dev GM is priced at the lower of the prices with the withdrawal and the traders' PnL cap.
    bytes32 internal constant ACCOUNT_DEPOSIT_LIST = keccak256(abi.encode("ACCOUNT_DEPOSIT_LIST"));
    bytes32 internal constant ACCOUNT_WITHDRAWAL_LIST = keccak256(abi.encode("ACCOUNT_WITHDRAWAL_LIST"));
    bytes32 internal constant MAX_PNL_FACTOR_FOR_WITHDRAWALS = keccak256(abi.encode("MAX_PNL_FACTOR_FOR_WITHDRAWALS"));
    bytes32 internal constant MAX_PNL_FACTOR_FOR_TRADERS = keccak256(abi.encode("MAX_PNL_FACTOR_FOR_TRADERS"));
    bytes32 internal constant WITHDRAWAL_FEE_FACTOR = keccak256(abi.encode("WITHDRAWAL_FEE_FACTOR"));
    bytes32 internal constant DEPOSIT_FEE_FACTOR = keccak256(abi.encode("DEPOSIT_FEE_FACTOR"));
    /// @notice Asks the GMX reader for the maximized GM price (higher pool value). Prices passed here have min == max,
    ///         so it has no practical effect.
    bool internal constant MAXIMIZE = true;
    /// @notice GMX precisions: GM token price is scaled by 1e18 on top of the 1e30 USD scale; fee factors by 1e30.
    uint256 internal constant GMX_FLOAT_PRECISION = 1e18;
    uint256 internal constant GMX_FEE_FACTOR_PRECISION = 1e30;
    /// @notice GMX ISwapPricingUtils.SwapPricingType values the keeper executes deposits and withdrawals with; they
    ///         select the deposit and withdrawal fee factors in the GMX reader's quotes.
    uint8 internal constant SWAP_PRICING_TYPE_DEPOSIT = 3;
    uint8 internal constant SWAP_PRICING_TYPE_WITHDRAWAL = 4;
    /// @notice Scale of the Protector's balance change limits (1e18 = 100%).
    uint256 internal constant POINTS_SCALE = 1e18;
    /// @notice Allowed calls: ExchangeRouter multicall with its inner sendWnt / sendTokens / createDeposit /
    ///         createWithdrawal, ExchangeRouter cancelDeposit / cancelWithdrawal of the Protector's own request, and
    ///         WETH withdraw to unwrap WETH into native ETH.
    bytes4 internal constant MULTICALL = bytes4(keccak256("multicall(bytes[])"));
    bytes4 internal constant WETH_WITHDRAW = bytes4(keccak256("withdraw(uint256)"));
    bytes4 internal constant SEND_WNT = bytes4(keccak256("sendWnt(address,uint256)"));
    bytes4 internal constant SEND_TOKENS = bytes4(keccak256("sendTokens(address,address,uint256)"));
    bytes4 internal constant CREATE_DEPOSIT = bytes4(
        keccak256(
            "createDeposit(((address,address,address,address,address,address,address[],address[]),uint256,bool,uint256,uint256,bytes32[]))"
        )
    );
    bytes4 internal constant CREATE_WITHDRAWAL = bytes4(
        keccak256(
            "createWithdrawal(((address,address,address,address,address[],address[]),uint256,uint256,bool,uint256,uint256,bytes32[]))"
        )
    );
    bytes4 internal constant CANCEL_DEPOSIT = bytes4(keccak256("cancelDeposit(bytes32)"));
    bytes4 internal constant CANCEL_WITHDRAWAL = bytes4(keccak256("cancelWithdrawal(bytes32)"));

    /// @notice GMX DepositVault and WithdrawalVault on Arbitrum: pre-funded tokens of a request must go there.
    address internal constant ARBITRUM_DEPOSIT_VAULT = 0xF89e77e8Dc11691C9e8757e84aaFbCD8A67d7A55;
    address internal constant ARBITRUM_WITHDRAWAL_VAULT = 0x0628D46b5D145f183AdB6Ef1f2c97eD1C4701C55;

    /// @notice Inputs for valuing the Protector's pending deposits in one market.
    struct DepositAggregationCtx {
        ProtectorV2 protector;
        IDataStore data_store;
        IReader reader;
        address market;
        bytes32 flags;
        IProtocolReaderV2 protocol_reader;
        uint8 range_start;
        uint8 range_end;
        /// @notice Share of a deposited amount that stays after the deposit fee and the later withdrawal fee,
        ///         scale = GMX_FEE_FACTOR_PRECISION.
        uint256 deposit_net_factor;
        /// @notice The market as the GMX reader returns it.
        Market.Props market_props;
        /// @notice The Protector's prices of the market's index, long and short tokens, in GMX units.
        MarketUtils.MarketPrices prices;
        /// @notice GM price for withdrawals, maximized, as the GMX reader returns it; zero if a market token has no price.
        int256 gm_price;
        /// @notice Market withdrawal fee factor, scale = GMX_FEE_FACTOR_PRECISION.
        uint256 withdrawal_fee_factor;
    }

    /// @notice A GMX request of the multicall as validated: what may be sent, what was sent, and its minimum output.
    struct GmxRequest {
        /// @notice True for createDeposit, false for createWithdrawal.
        bool is_deposit;
        /// @notice DepositVault or WithdrawalVault, matching the request.
        address vault;
        /// @notice Initial long token of a deposit, or the GM token of a withdrawal.
        address first_token;
        /// @notice Initial short token of a deposit, or the GM token of a withdrawal.
        address second_token;
        /// @notice Amount of first_token sent by sendTokens.
        uint256 first_token_sent;
        /// @notice Amount of second_token sent by sendTokens, when it differs from first_token.
        uint256 second_token_sent;
        /// @notice WNT sent by sendWnt.
        uint256 wnt_sent;
        /// @notice Execution fee of a deposit.
        uint256 execution_fee;
        /// @notice minMarketTokens of a deposit.
        uint256 min_market_tokens;
        /// @notice minLongTokenAmount of a withdrawal.
        uint256 min_long_token_amount;
        /// @notice minShortTokenAmount of a withdrawal.
        uint256 min_short_token_amount;
    }

    /// @notice Inputs for valuing the Protector's pending withdrawals in one market.
    struct WithdrawalAggregationCtx {
        ProtectorV2 protector;
        IDataStore data_store;
        IReader reader;
        address market;
        bytes32 flags;
        IProtocolReaderV2 protocol_reader;
        uint8 range_start;
        uint8 range_end;
        /// @notice WETH price per smallest unit, scale = 1e30 USD.
        uint256 weth_price_e30;
        /// @notice Market withdrawal fee factor, scale = GMX_FEE_FACTOR_PRECISION.
        uint256 withdrawal_fee_factor;
    }

    /// @notice Sends ExchangeRouter multicall, cancelDeposit and cancelWithdrawal to calldata verification and allows
    ///         WETH withdraw, when the slot holds a market; anything else is NOT_ALLOWED.
    /// @dev WETH withdraw lets the Protector get native ETH for the execution fee. Native ETH is counted as WETH, so
    ///      the unwrap must not change the balance.
    /// @param protector Protector executing the action.
    /// @param selector First 4 bytes of the action calldata.
    /// @param gmx_router GMX ExchangeRouter.
    /// @param gmx_approval_router GMX Router that pulls approved tokens for sendTokens.
    /// @param weth WETH token.
    /// @param contract_index Reader slot of the market, in the GMX range.
    /// @return Action type.
    /// @return Callee: the ExchangeRouter for multicall and cancels, WETH for withdraw; zero when not allowed.
    /// @return Approval receiver: the GMX Router for multicall and cancels, WETH for withdraw; zero when not allowed.
    function getActionTypeBySelector(
        ProtectorV2 protector,
        bytes4 selector,
        address gmx_router,
        address gmx_approval_router,
        address weth,
        uint8 contract_index
    ) external view returns (ActionType, address, address) {
        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (abi.decode(protocol_data, (address)) == address(0)) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }
        if (
            (selector == MULTICALL || selector == CANCEL_DEPOSIT || selector == CANCEL_WITHDRAWAL)
                && gmx_router != address(0) && gmx_approval_router != address(0)
        ) {
            return (ActionType.CALLDATA_VERIFICATION_NEEDED, gmx_router, gmx_approval_router);
        }
        if (selector == WETH_WITHDRAW && weth != address(0)) {
            return (ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE, weth, weth);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Validates an ExchangeRouter multicall: the last inner call creates a deposit or a withdrawal on the
    ///         slot's market, and every call before it only pre-funds the matching GMX vault. Also allows
    ///         cancelDeposit or cancelWithdrawal of a request whose account is the Protector and whose market is the
    ///         slot's market.
    /// @dev The request must pay the Protector, have no callback contract, no UI fee receiver, no swap paths, no
    ///      native unwrap and an empty data list. The market's index, long and short tokens must have a price, and a
    ///      deposit's initial tokens must be the market's long and short tokens: with empty swap paths GMX executes
    ///      nothing else. The minimum output (minMarketTokens of a deposit, minLongTokenAmount and minShortTokenAmount
    ///      of a withdrawal) must be at least the GMX reader's quote for the pre-funded amounts at the Protector's
    ///      prices less ACTION_BALANCE_DELTA_LIMIT: the request executes later in the keeper's transaction, where the
    ///      Protector's balance check does not run, and GMX cancels it and returns the funds when the output is
    ///      lower. A new request is allowed only while the Protector has no pending deposit or withdrawal in the
    ///      market: each request is then quoted against the pool already moved by the executed earlier ones, so
    ///      splitting a large entry into many requests cannot hide its price impact from the check above.
    ///      sendTokens may send only the request's own tokens: the initial long and short tokens of a deposit, the GM
    ///      token of a withdrawal. GMX credits a request only with them, so any other token sent to the vault would
    ///      stay there for the next request of anyone. A cancel lets the Protector recover a request the keeper did
    ///      not execute: GMX accepts it from the account only after the request expiration time and returns the
    ///      request's tokens and execution fee to the account, so the balance does not decrease.
    /// @param protector Protector executing the action.
    /// @param contract_index Reader slot of the market, in the GMX range.
    /// @param data Full action calldata, selector included.
    /// @param gmx_router GMX ExchangeRouter.
    /// @param gmx_approval_router GMX Router that pulls approved tokens for sendTokens.
    /// @param data_store GMX DataStore.
    /// @param reader GMX Reader.
    /// @return Action type: ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT for a multicall,
    ///         ALLOWED_WITHOUT_BALANCE_DECREASE for a cancel, or NOT_ALLOWED.
    /// @return Callee, the ExchangeRouter; zero when not allowed.
    /// @return Approval receiver: the GMX Router for a multicall, zero for a cancel or when not allowed.
    function getActionTypeByCalldata(
        ProtectorV2 protector,
        uint8 contract_index,
        bytes calldata data,
        address gmx_router,
        address gmx_approval_router,
        IDataStore data_store,
        IReader reader
    ) external view returns (ActionType, address, address) {
        if (data.length < 4) return _notAllowed();
        if (gmx_router == address(0) || gmx_approval_router == address(0)) return _notAllowed();

        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 32) return _notAllowed();
        address expected_market = abi.decode(protocol_data, (address));
        if (expected_market == address(0)) return _notAllowed();

        bytes4 selector = bytes4(data[0:4]);
        if (selector == CANCEL_DEPOSIT || selector == CANCEL_WITHDRAWAL) {
            if (data.length != 36) return _notAllowed();
            bytes32 key = bytes32(data[4:36]);
            address account;
            address market;
            if (selector == CANCEL_DEPOSIT) {
                Deposit.Props memory deposit = reader.getDeposit(address(data_store), key);
                account = deposit.addresses.account;
                market = deposit.addresses.market;
            } else {
                Withdrawal.Props memory withdrawal = reader.getWithdrawal(address(data_store), key);
                account = withdrawal.addresses.account;
                market = withdrawal.addresses.market;
            }
            if (account != address(protector) || market != expected_market) return _notAllowed();
            return (ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE, gmx_router, address(0));
        }
        if (selector != MULTICALL) return _notAllowed();
        if (_hasPendingRequest(protector, data_store, reader, expected_market)) return _notAllowed();

        bytes[] memory inner_calls = abi.decode(data[4:], (bytes[]));
        if (inner_calls.length == 0) return _notAllowed();

        (address deposit_vault, address withdrawal_vault) = _vaultsForChain();

        bytes memory last_call = inner_calls[inner_calls.length - 1];
        if (last_call.length < 4) return _notAllowed();
        bytes4 last_selector = _bytes4At(last_call, 0);

        Market.Props memory market_props = reader.getMarket(address(data_store), expected_market);
        if (
            !_isPricedToken(protector, market_props.indexToken) || !_isPricedToken(protector, market_props.longToken)
                || !_isPricedToken(protector, market_props.shortToken)
        ) return _notAllowed();

        GmxRequest memory request;
        request.is_deposit = last_selector == CREATE_DEPOSIT;
        if (request.is_deposit) {
            DepositUtils.CreateDepositParams memory p =
                abi.decode(_reslice(last_call, 4), (DepositUtils.CreateDepositParams));
            bool ok = p.addresses.receiver == address(protector) && p.addresses.callbackContract == address(0)
                && p.addresses.uiFeeReceiver == address(0) && p.addresses.market == expected_market
                && p.addresses.longTokenSwapPath.length == 0 && p.addresses.shortTokenSwapPath.length == 0
                && !p.shouldUnwrapNativeToken && p.dataList.length == 0
                && p.addresses.initialLongToken == market_props.longToken
                && p.addresses.initialShortToken == market_props.shortToken;
            if (!ok) return _notAllowed();
            request.vault = deposit_vault;
            request.first_token = p.addresses.initialLongToken;
            request.second_token = p.addresses.initialShortToken;
            request.min_market_tokens = p.minMarketTokens;
            request.execution_fee = p.executionFee;
        } else if (last_selector == CREATE_WITHDRAWAL) {
            WithdrawalUtils.CreateWithdrawalParams memory p =
                abi.decode(_reslice(last_call, 4), (WithdrawalUtils.CreateWithdrawalParams));
            bool ok = p.addresses.receiver == address(protector) && p.addresses.callbackContract == address(0)
                && p.addresses.uiFeeReceiver == address(0) && p.addresses.market == expected_market
                && p.addresses.longTokenSwapPath.length == 0 && p.addresses.shortTokenSwapPath.length == 0
                && !p.shouldUnwrapNativeToken && p.dataList.length == 0;
            if (!ok) return _notAllowed();
            request.vault = withdrawal_vault;
            request.first_token = expected_market;
            request.second_token = expected_market;
            request.min_long_token_amount = p.minLongTokenAmount;
            request.min_short_token_amount = p.minShortTokenAmount;
        } else {
            return _notAllowed();
        }

        for (uint256 i = 0; i < inner_calls.length - 1; i++) {
            (bool ok, address token, uint256 amount) = _validatePreFundCall(
                inner_calls[i], request.vault, request.first_token, request.second_token
            );
            if (!ok) return _notAllowed();
            if (token == address(0)) request.wnt_sent += amount;
            else if (token == request.first_token) request.first_token_sent += amount;
            else request.second_token_sent += amount;
        }

        if (!_isRequestMinOutFair(protector, data_store, reader, market_props, request)) return _notAllowed();

        return (ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, gmx_router, gmx_approval_router);
    }

    /// @notice Reports the Protector's position in the slot's market: pending deposits in their deposited tokens, and
    ///         GM tokens plus pending withdrawals as one WETH entry.
    /// @dev GM is priced at the lower of the prices with the withdrawal and the traders' PnL cap, using the
    ///      Protector's own market-token prices and net of the withdrawal fee. A pending deposit is valued at the lower
    ///      of the deposited amounts less the deposit and withdrawal fees and the GM the GMX reader quotes for it now, price impact included,
    ///      valued like GM on the balance; so the impact is seen when the request is created, and a positive impact
    ///      does not raise NAV. Pending deposits are worth zero while a market token has no price. Only the first 100
    ///      pending requests of each kind are read. Reverts if WETH has no price.
    /// @param protector Protector whose position is reported.
    /// @param data_store GMX DataStore.
    /// @param reader GMX Reader.
    /// @param contract_index Reader slot of the market, in the GMX range.
    /// @param flags Activation flags of the reader's slots on the Protector.
    /// @param protocol_reader Reader under which the slots are stored on the Protector.
    /// @param range_start First slot of the GMX range.
    /// @param range_end Last slot of the GMX range, inclusive.
    /// @return report Entries in token units: pending deposit tokens and WETH, at most three distinct tokens (the
    ///         report capacity is 3).
    function addTokenBalances(
        ProtectorV2 protector,
        IDataStore data_store,
        IReader reader,
        uint8 contract_index,
        bytes32 flags,
        IProtocolReaderV2 protocol_reader,
        uint8 range_start,
        uint8 range_end
    ) external view returns (BalanceReport memory report) {
        report = newReport(3);

        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length == 0) return report;
        require(protocol_data.length == 32, "GMX: data");
        address market = abi.decode(protocol_data, (address));
        require(market != address(0), "GMX: market");

        address protector_address = address(protector);
        IERC20Extended weth = protector.getToken(protector.NATIVE_INDEX()).token;
        (bool weth_priced, uint256 weth_price_e30) = _getTokenPriceE30(protector, weth);
        require(weth_priced && weth_price_e30 != 0, "GMX: weth price");
        uint256 withdrawal_fee_factor =
            data_store.getUint(keccak256(abi.encode(WITHDRAWAL_FEE_FACTOR, market, false)));
        require(withdrawal_fee_factor < GMX_FEE_FACTOR_PRECISION, "GMX: fee factor");

        DepositAggregationCtx memory deposit_ctx = _buildDepositCtx(
            protector, data_store, reader, market, flags, protocol_reader, range_start, range_end, withdrawal_fee_factor
        );
        _aggregateDepositsIntoBalances(report, deposit_ctx);

        uint256 pending_withdrawal_value_in_weth = _aggregateWithdrawalsPendingWeth(
            WithdrawalAggregationCtx({
                protector: protector,
                data_store: data_store,
                reader: reader,
                market: market,
                flags: flags,
                protocol_reader: protocol_reader,
                range_start: range_start,
                range_end: range_end,
                weth_price_e30: weth_price_e30,
                withdrawal_fee_factor: withdrawal_fee_factor
            })
        );

        uint256 total_gm_value_in_weth;
        uint256 gm_balance = IERC20Extended(deposit_ctx.market_props.marketToken).balanceOf(protector_address);
        if (gm_balance != 0 && deposit_ctx.gm_price > 0) {
            total_gm_value_in_weth =
                _gmValueE30(gm_balance, deposit_ctx.gm_price, withdrawal_fee_factor) / weth_price_e30;
        }

        report.reportBalance(weth, pending_withdrawal_value_in_weth + total_gm_value_in_weth, false);
    }

    /// @notice Accepts a slot payload naming a market that the GMX reader knows with non-zero market, index, long and
    ///         short tokens, and that no other slot of the range already stores.
    /// @param protector Protector storing the payload.
    /// @param data_store GMX DataStore.
    /// @param reader GMX Reader.
    /// @param contract_index Reader slot being written.
    /// @param range_start First slot of the GMX range.
    /// @param range_length Number of slots in the GMX range.
    /// @param data Payload to store, abi.encode(address market).
    /// @return True if the payload may be stored.
    function isMarketAllowed(
        ProtectorV2 protector,
        IDataStore data_store,
        IReader reader,
        uint8 contract_index,
        uint8 range_start,
        uint8 range_length,
        bytes calldata data
    ) external view returns (bool) {
        if (data.length != 32) return false;
        if (!_isUniqueInRange(protector, contract_index, range_start, range_length, data)) return false;
        if (address(data_store) == address(0) || address(reader) == address(0)) {
            return false;
        }
        address market = abi.decode(data, (address));
        if (market == address(0)) return false;

        Market.Props memory market_props;
        try reader.getMarket(address(data_store), market) returns (Market.Props memory _market_props) {
            market_props = _market_props;
        } catch {
            return false;
        }

        if (
            market_props.marketToken == address(0) || market_props.indexToken == address(0)
                || market_props.longToken == address(0) || market_props.shortToken == address(0)
        ) {
            return false;
        }

        return true;
    }

    /// @notice Builds a GMX price with equal min and max from the Protector's price of the token.
    /// @param protector Protector whose prices are used.
    /// @param token Token to price.
    /// @return priced False if the token has no price.
    /// @return props GMX price per smallest unit, scale = 1e30 USD.
    function _buildPriceProps(ProtectorV2 protector, IERC20Extended token)
        internal
        view
        returns (bool priced, Price.Props memory props)
    {
        uint256 mid_price;
        (priced, mid_price) = _getTokenPriceE30(protector, token);
        props = Price.Props({min: mid_price, max: mid_price});
    }

    /// @notice Prices a basket token from its Chainlink feed, or an aux token through the aux rate, in GMX units.
    /// @dev ETH-denominated feeds are converted to USD through the WETH feed. Reverts on a non-positive or stale feed.
    /// @param protector Protector whose prices are used.
    /// @param token Token to price.
    /// @return False if the token is neither a basket token nor an active aux token.
    /// @return Price per smallest unit, scale = 1e30 USD.
    function _getTokenPriceE30(ProtectorV2 protector, IERC20Extended token) internal view returns (bool, uint256) {
        (bool found, uint8 token_index) = _tryFindTokenIndex(protector, token);
        if (!found) return _getAuxPriceE30(protector, token);

        TokenConfig memory token_config = protector.getToken(token_index);
        (, int256 base_price,, uint256 updated_at,) = token_config.price_feed.latestRoundData();
        require(base_price > 0, "GMX: invalid price");
        require(block.timestamp < updated_at + uint256(token_config.heartbeat_minutes) * 60, "GMX: stale price");
        uint256 price = uint256(base_price);
        uint256 decimals = token_config.feed_decimals + token_config.token_decimals;

        if (!token_config.is_usd_denominated) {
            TokenConfig memory weth_config = protector.getToken(protector.WETH_INDEX());
            (, int256 weth_price,, uint256 weth_updated_at,) = weth_config.price_feed.latestRoundData();
            require(weth_price > 0, "GMX: invalid WETH price");
            require(
                block.timestamp < weth_updated_at + uint256(weth_config.heartbeat_minutes) * 60,
                "GMX: stale WETH price"
            );
            price = price * uint256(weth_price);
            decimals = token_config.feed_decimals + weth_config.feed_decimals + token_config.token_decimals;
        }

        return (true, _scaleTo1e30(price, decimals));
    }

    /// @notice Prices an active aux token as the main token price times the aux rate.
    /// @param protector Protector whose prices are used.
    /// @param token Token to price.
    /// @return False if the token is not an active aux token.
    /// @return Price per smallest unit, scale = 1e30 USD.
    function _getAuxPriceE30(ProtectorV2 protector, IERC20Extended token) internal view returns (bool, uint256) {
        (bool found, uint8 aux_index) = _findAuxToken(protector, address(token));
        if (!found) return (false, 0);
        (, uint256 main_price_e30) = _getTokenPriceE30(protector, protector.MAIN_TOKEN());
        return (true, Math.mulDiv(main_price_e30, protector.getAuxRate(aux_index), AUX_RATE_SCALE));
    }

    /// @notice Finds an active aux token, synthetic ones included: GMX index tokens are often synthetic.
    /// @param protector Protector whose aux registry is checked.
    /// @param token Token to find.
    /// @return True if found.
    /// @return Aux registry index.
    function _findAuxToken(ProtectorV2 protector, address token) internal view returns (bool, uint8) {
        if (token == address(0)) return (false, 0);
        IERC20Extended[] memory aux_tokens = protector.getAuxTokensInfo(true);
        for (uint256 i; i < aux_tokens.length; i++) {
            if (address(aux_tokens[i]) == token) return (true, uint8(i));
        }
        return (false, 0);
    }

    /// @notice True if an active slot of the GMX range stores the market.
    /// @param protector Protector storing the slots.
    /// @param flags Activation flags of the reader's slots on the Protector.
    /// @param protocol_reader Reader under which the slots are stored on the Protector.
    /// @param market Market to find.
    /// @param range_start First slot of the GMX range.
    /// @param range_end Last slot of the GMX range, inclusive.
    /// @return True if the market is active.
    function _isMarketActive(
        ProtectorV2 protector,
        bytes32 flags,
        IProtocolReaderV2 protocol_reader,
        address market,
        uint8 range_start,
        uint8 range_end
    ) internal view returns (bool) {
        for (uint16 i = range_start; i <= range_end; i++) {
            uint8 contract_index = uint8(i);
            if ((flags & bytes32(uint256(1) << contract_index)) == 0) continue;

            bytes memory protocol_data = protector.reader_data(protocol_reader, contract_index);
            if (protocol_data.length != 32) continue;
            if (abi.decode(protocol_data, (address)) == market) return true;
        }
        return false;
    }

    /// @notice True if the token is a basket token or an active aux token, synthetic ones included.
    /// @param protector Protector whose basket and aux registry are checked.
    /// @param token Token to check.
    /// @return found True if the token has a price.
    function _isPricedToken(ProtectorV2 protector, address token) internal view returns (bool found) {
        (found,) = _tryFindTokenIndex(protector, IERC20Extended(token));
        if (!found) (found,) = _findAuxToken(protector, token);
    }

    /// @notice Finds a token in the Protector's basket, synthetic tokens included.
    /// @param protector Protector whose basket is checked.
    /// @param token Token to find.
    /// @return True if found.
    /// @return Basket token index.
    function _tryFindTokenIndex(ProtectorV2 protector, IERC20Extended token) internal view returns (bool, uint8) {
        uint8 token_count = protector.TOKEN_COUNT();
        for (uint8 i; i < token_count; i++) {
            if (protector.getToken(i).token == token) return (true, i);
        }
        return (false, 0);
    }

    /// @notice Rescales a value with the given decimals to 30 decimals.
    /// @param value Value to rescale.
    /// @param decimals Current decimals of the value.
    /// @return Value with 30 decimals.
    function _scaleTo1e30(uint256 value, uint256 decimals) internal pure returns (uint256) {
        if (decimals == 30) return value;
        if (decimals < 30) return value * (10 ** (30 - decimals));
        return value / (10 ** (decimals - 30));
    }

    /// @notice Allows a pre-fund call of the multicall: sendWnt or sendTokens to the expected GMX vault, with the
    ///         exact argument length, and returns what it sends.
    /// @dev sendTokens may send only one of the request's own tokens. GMX credits the request with everything
    ///      received in these tokens, and WNT beyond the execution fee goes into a WNT deposit or into the fee, whose
    ///      unused part is refunded to the receiver.
    /// @param call_data Inner call of the multicall.
    /// @param expected_vault DepositVault or WithdrawalVault, matching the request.
    /// @param first_token Initial long token of a deposit, or the GM token of a withdrawal.
    /// @param second_token Initial short token of a deposit, or the GM token of a withdrawal.
    /// @return True if the call is allowed.
    /// @return Token sent: zero for sendWnt (WNT), the token for sendTokens.
    /// @return Amount sent.
    function _validatePreFundCall(
        bytes memory call_data,
        address expected_vault,
        address first_token,
        address second_token
    )
        private
        pure
        returns (bool, address, uint256)
    {
        if (call_data.length < 4) return (false, address(0), 0);
        bytes4 selector = _bytes4At(call_data, 0);
        if (selector == SEND_WNT) {
            if (call_data.length != 4 + 64) return (false, address(0), 0);
            (address receiver, uint256 amount) = abi.decode(_reslice(call_data, 4), (address, uint256));
            return (receiver == expected_vault, address(0), amount);
        }
        if (selector == SEND_TOKENS) {
            if (call_data.length != 4 + 96) return (false, address(0), 0);
            (address token, address receiver, uint256 amount) =
                abi.decode(_reslice(call_data, 4), (address, address, uint256));
            return (receiver == expected_vault && (token == first_token || token == second_token), token, amount);
        }
        return (false, address(0), 0);
    }

    /// @notice True if the request's minimum output loses at most ACTION_BALANCE_DELTA_LIMIT of the GMX reader's quote
    ///         for the pre-funded amounts at the Protector's prices.
    /// @dev For a deposit whose long or short token is WETH (GMX's WNT on Arbitrum), the WNT sent by sendWnt is added
    ///      to that token and the execution fee is taken from it, as GMX does. False if that leaves less than the fee.
    /// @param protector Protector executing the action.
    /// @param data_store GMX DataStore.
    /// @param reader GMX Reader.
    /// @param market_props The request's market.
    /// @param request The validated request with the sent amounts.
    /// @return True if the minimum output is fair enough.
    function _isRequestMinOutFair(
        ProtectorV2 protector,
        IDataStore data_store,
        IReader reader,
        Market.Props memory market_props,
        GmxRequest memory request
    ) private view returns (bool) {
        MarketUtils.MarketPrices memory prices = _buildMarketPrices(protector, market_props);
        if (!request.is_deposit) {
            (uint256 long_out, uint256 short_out) = reader.getWithdrawalAmountOut(
                address(data_store), market_props, prices, request.first_token_sent, address(0), SWAP_PRICING_TYPE_WITHDRAWAL
            );
            return _isMinOutFair(protector, request.min_long_token_amount, long_out)
                && _isMinOutFair(protector, request.min_short_token_amount, short_out);
        }

        uint256 long_amount = request.first_token_sent;
        uint256 short_amount = request.second_token_sent;
        address weth = address(protector.getToken(protector.NATIVE_INDEX()).token);
        if (market_props.longToken == weth) {
            if (long_amount + request.wnt_sent < request.execution_fee) return false;
            long_amount = long_amount + request.wnt_sent - request.execution_fee;
        } else if (market_props.shortToken == weth) {
            if (short_amount + request.wnt_sent < request.execution_fee) return false;
            short_amount = short_amount + request.wnt_sent - request.execution_fee;
        }
        uint256 market_tokens_out = reader.getDepositAmountOut(
            address(data_store), market_props, prices, long_amount, short_amount, address(0), SWAP_PRICING_TYPE_DEPOSIT, true
        );
        return _isMinOutFair(protector, request.min_market_tokens, market_tokens_out);
    }

    /// @notice True if the Protector has a pending deposit or withdrawal in the market.
    /// @dev Reads the first 100 keys of each of the Protector's request lists, as the balance report does.
    /// @param protector Protector executing the action.
    /// @param data_store GMX DataStore.
    /// @param reader GMX Reader.
    /// @param market Market to check.
    /// @return True if a request in the market is pending.
    function _hasPendingRequest(ProtectorV2 protector, IDataStore data_store, IReader reader, address market)
        private
        view
        returns (bool)
    {
        bytes32[] memory deposit_keys =
            data_store.getBytes32ValuesAt(keccak256(abi.encode(ACCOUNT_DEPOSIT_LIST, address(protector))), 0, 100);
        for (uint256 i; i < deposit_keys.length; i++) {
            if (reader.getDeposit(address(data_store), deposit_keys[i]).addresses.market == market) return true;
        }
        bytes32[] memory withdrawal_keys =
            data_store.getBytes32ValuesAt(keccak256(abi.encode(ACCOUNT_WITHDRAWAL_LIST, address(protector))), 0, 100);
        for (uint256 i; i < withdrawal_keys.length; i++) {
            if (reader.getWithdrawal(address(data_store), withdrawal_keys[i]).addresses.market == market) return true;
        }
        return false;
    }

    /// @notice True if the minimum output loses at most the Protector's ACTION_BALANCE_DELTA_LIMIT of the fair output.
    /// @param protector Protector executing the action.
    /// @param min_out Minimum output set in the request.
    /// @param fair_out Output quoted at the Protector's prices.
    /// @return True if the minimum output is fair enough.
    function _isMinOutFair(ProtectorV2 protector, uint256 min_out, uint256 fair_out) private view returns (bool) {
        return min_out >= fair_out - fair_out * protector.ACTION_BALANCE_DELTA_LIMIT() / POINTS_SCALE;
    }

    /// @notice The Protector's prices of the market's index, long and short tokens, in GMX units.
    /// @dev A token without a price gets a zero price.
    /// @param protector Protector whose prices are used.
    /// @param market_props Market to price.
    /// @return prices Prices with min == max.
    function _buildMarketPrices(ProtectorV2 protector, Market.Props memory market_props)
        private
        view
        returns (MarketUtils.MarketPrices memory prices)
    {
        (, prices.indexTokenPrice) = _buildPriceProps(protector, IERC20Extended(market_props.indexToken));
        (, prices.longTokenPrice) = _buildPriceProps(protector, IERC20Extended(market_props.longToken));
        (, prices.shortTokenPrice) = _buildPriceProps(protector, IERC20Extended(market_props.shortToken));
    }

    /// @notice USD value of a GM amount at a GM price, net of the withdrawal fee.
    /// @dev The GMX GM price is the 1e30 USD price per smallest GM unit scaled by GMX_FLOAT_PRECISION on top.
    /// @param gm_amount GM amount, in its smallest units.
    /// @param gm_price GM price as the GMX reader returns it; must be positive.
    /// @param withdrawal_fee_factor Market withdrawal fee factor, scale = GMX_FEE_FACTOR_PRECISION.
    /// @return Value, scale = 1e30 USD.
    function _gmValueE30(uint256 gm_amount, int256 gm_price, uint256 withdrawal_fee_factor)
        private
        pure
        returns (uint256)
    {
        return uint256(gm_price) * (GMX_FEE_FACTOR_PRECISION - withdrawal_fee_factor) / GMX_FEE_FACTOR_PRECISION
            * gm_amount / GMX_FLOAT_PRECISION;
    }

    function _gmPriceConservative(
        IReader reader,
        address data_store,
        Market.Props memory market,
        Price.Props memory index_price,
        Price.Props memory long_price,
        Price.Props memory short_price
    ) private view returns (int256 price) {
        (int256 price_for_withdrawals,) = reader.getMarketTokenPrice(
            data_store, market, index_price, long_price, short_price, MAX_PNL_FACTOR_FOR_WITHDRAWALS, MAXIMIZE
        );
        (int256 price_for_traders,) = reader.getMarketTokenPrice(
            data_store, market, index_price, long_price, short_price, MAX_PNL_FACTOR_FOR_TRADERS, MAXIMIZE
        );
        price = price_for_withdrawals < price_for_traders ? price_for_withdrawals : price_for_traders;
    }

    // a queued deposit is worth the GM it will mint: the entry fee cuts the minted amount,
    // and every GM on the balance is already valued net of the exit fee
    /// @notice Builds the inputs for valuing pending deposits and GM in the market: the market, the Protector's prices
    ///         of its tokens and the conservative GM price.
    /// @dev The GM price stays zero if a market token has no price.
    /// @param protector Protector whose position is reported.
    /// @param data_store GMX DataStore.
    /// @param reader GMX Reader.
    /// @param market GM market of the slot.
    /// @param flags Activation flags of the reader's slots on the Protector.
    /// @param protocol_reader Reader under which the slots are stored on the Protector.
    /// @param range_start First slot of the GMX range.
    /// @param range_end Last slot of the GMX range, inclusive.
    /// @param withdrawal_fee_factor Market withdrawal fee factor, scale = GMX_FEE_FACTOR_PRECISION.
    /// @return ctx Inputs for _aggregateDepositsIntoBalances.
    function _buildDepositCtx(
        ProtectorV2 protector,
        IDataStore data_store,
        IReader reader,
        address market,
        bytes32 flags,
        IProtocolReaderV2 protocol_reader,
        uint8 range_start,
        uint8 range_end,
        uint256 withdrawal_fee_factor
    ) private view returns (DepositAggregationCtx memory ctx) {
        ctx.protector = protector;
        ctx.data_store = data_store;
        ctx.reader = reader;
        ctx.market = market;
        ctx.flags = flags;
        ctx.protocol_reader = protocol_reader;
        ctx.range_start = range_start;
        ctx.range_end = range_end;
        ctx.deposit_net_factor = _depositNetFactor(data_store, market, withdrawal_fee_factor);
        ctx.withdrawal_fee_factor = withdrawal_fee_factor;
        ctx.market_props = reader.getMarket(address(data_store), market);
        ctx.prices = _buildMarketPrices(protector, ctx.market_props);
        if (
            ctx.prices.indexTokenPrice.min != 0 && ctx.prices.longTokenPrice.min != 0
                && ctx.prices.shortTokenPrice.min != 0
        ) {
            ctx.gm_price = _gmPriceConservative(
                reader,
                address(data_store),
                ctx.market_props,
                ctx.prices.indexTokenPrice,
                ctx.prices.longTokenPrice,
                ctx.prices.shortTokenPrice
            );
        }
    }

    /// @notice Share of a deposited amount left after the market's deposit fee and withdrawal fee.
    /// @param data_store GMX DataStore.
    /// @param market GM market.
    /// @param withdrawal_fee_factor Market withdrawal fee factor, scale = GMX_FEE_FACTOR_PRECISION.
    /// @return Net factor, scale = GMX_FEE_FACTOR_PRECISION.
    function _depositNetFactor(IDataStore data_store, address market, uint256 withdrawal_fee_factor)
        private
        view
        returns (uint256)
    {
        uint256 deposit_fee_factor = data_store.getUint(keccak256(abi.encode(DEPOSIT_FEE_FACTOR, market, false)));
        require(deposit_fee_factor < GMX_FEE_FACTOR_PRECISION, "GMX: fee factor");
        return (GMX_FEE_FACTOR_PRECISION - deposit_fee_factor)
            * (GMX_FEE_FACTOR_PRECISION - withdrawal_fee_factor) / GMX_FEE_FACTOR_PRECISION;
    }

    /// @notice Reports the Protector's pending deposits in the market in their deposited long and short tokens, at the
    ///         lower of the fee-net share and the share the GMX reader's quote is worth.
    /// @param report Report the amounts are added to.
    /// @param ctx Market and fee inputs.
    function _aggregateDepositsIntoBalances(
        BalanceReport memory report,
        DepositAggregationCtx memory ctx
    ) private view {
        bytes32 account_deposit_list_key = keccak256(abi.encode(ACCOUNT_DEPOSIT_LIST, address(ctx.protector)));
        bytes32[] memory position_deposit_keys = ctx.data_store.getBytes32ValuesAt(account_deposit_list_key, 0, 100);

        for (uint256 i; i < position_deposit_keys.length; i++) {
            Deposit.Props memory deposit = ctx.reader.getDeposit(address(ctx.data_store), position_deposit_keys[i]);
            if (
                !_isMarketActive(
                    ctx.protector,
                    ctx.flags,
                    ctx.protocol_reader,
                    deposit.addresses.market,
                    ctx.range_start,
                    ctx.range_end
                )
            ) continue;
            if (deposit.addresses.market != ctx.market) continue;

            uint256 long_amount = deposit.numbers.initialLongTokenAmount;
            uint256 short_amount = deposit.numbers.initialShortTokenAmount;
            uint256 deposit_value_e30 =
                long_amount * ctx.prices.longTokenPrice.min + short_amount * ctx.prices.shortTokenPrice.min;
            uint256 net_factor;
            if (ctx.gm_price > 0 && deposit_value_e30 != 0) {
                uint256 market_tokens_out = ctx.reader.getDepositAmountOut(
                    address(ctx.data_store),
                    ctx.market_props,
                    ctx.prices,
                    long_amount,
                    short_amount,
                    address(0),
                    SWAP_PRICING_TYPE_DEPOSIT,
                    true
                );
                uint256 quoted_factor = _gmValueE30(market_tokens_out, ctx.gm_price, ctx.withdrawal_fee_factor)
                    * GMX_FEE_FACTOR_PRECISION / deposit_value_e30;
                net_factor = Math.min(ctx.deposit_net_factor, quoted_factor);
            }

            report.reportBalance(
                IERC20Extended(deposit.addresses.initialLongToken),
                long_amount * net_factor / GMX_FEE_FACTOR_PRECISION,
                false
            );
            report.reportBalance(
                IERC20Extended(deposit.addresses.initialShortToken),
                short_amount * net_factor / GMX_FEE_FACTOR_PRECISION,
                false
            );
        }
    }

    /// @notice Values the GM locked in the Protector's pending withdrawals from the market, net of the withdrawal fee.
    /// @dev A withdrawal is skipped if any market token has no price or the GM price is not positive.
    /// @param ctx Market, price and fee inputs.
    /// @return pending_withdrawal_value_in_weth Total value in WETH units.
    function _aggregateWithdrawalsPendingWeth(WithdrawalAggregationCtx memory ctx)
        private
        view
        returns (uint256 pending_withdrawal_value_in_weth)
    {
        address protector_address = address(ctx.protector);
        bytes32 account_withdrawal_list_key = keccak256(abi.encode(ACCOUNT_WITHDRAWAL_LIST, protector_address));
        bytes32[] memory position_withdrawal_keys =
            ctx.data_store.getBytes32ValuesAt(account_withdrawal_list_key, 0, 100);

        for (uint256 i; i < position_withdrawal_keys.length; i++) {
            Withdrawal.Props memory withdrawal =
                ctx.reader.getWithdrawal(address(ctx.data_store), position_withdrawal_keys[i]);
            if (
                !_isMarketActive(
                    ctx.protector,
                    ctx.flags,
                    ctx.protocol_reader,
                    withdrawal.addresses.market,
                    ctx.range_start,
                    ctx.range_end
                )
            ) continue;
            if (withdrawal.addresses.market != ctx.market || withdrawal.numbers.marketTokenAmount == 0) continue;

            Market.Props memory withdrawal_market =
                ctx.reader.getMarket(address(ctx.data_store), withdrawal.addresses.market);

            (bool index_priced, Price.Props memory withdrawal_index_price) =
                _buildPriceProps(ctx.protector, IERC20Extended(withdrawal_market.indexToken));
            (bool long_priced, Price.Props memory withdrawal_long_price) =
                _buildPriceProps(ctx.protector, IERC20Extended(withdrawal_market.longToken));
            (bool short_priced, Price.Props memory withdrawal_short_price) =
                _buildPriceProps(ctx.protector, IERC20Extended(withdrawal_market.shortToken));
            if (!index_priced || !long_priced || !short_priced) continue;

            int256 withdrawal_price = _gmPriceConservative(
                ctx.reader,
                address(ctx.data_store),
                withdrawal_market,
                withdrawal_index_price,
                withdrawal_long_price,
                withdrawal_short_price
            );
            if (withdrawal_price <= 0) continue;

            uint256 withdrawal_weth_amount = _gmValueE30(
                withdrawal.numbers.marketTokenAmount, withdrawal_price, ctx.withdrawal_fee_factor
            ) / ctx.weth_price_e30;
            pending_withdrawal_value_in_weth += withdrawal_weth_amount;
        }
    }

    /// @notice Shortcut for the NOT_ALLOWED result.
    /// @return NOT_ALLOWED.
    /// @return Zero callee.
    /// @return Zero approval receiver.
    function _notAllowed() private pure returns (ActionType, address, address) {
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Reads 4 bytes of a memory buffer at an offset.
    /// @param buf Buffer to read.
    /// @param offset Byte offset.
    /// @return out The 4 bytes.
    function _bytes4At(bytes memory buf, uint256 offset) private pure returns (bytes4 out) {
        require(buf.length >= offset + 4, "GMX: short call");
        assembly {
            out := mload(add(add(buf, 32), offset))
        }
    }

    /// @notice Returns the GMX vaults of this chain.
    /// @dev Known only on Arbitrum. On other chains both are zero, so pre-fund calls are only checked against
    ///      address(0); a multicall with only the create call is not blocked by this.
    /// @return deposit_vault GMX DepositVault.
    /// @return withdrawal_vault GMX WithdrawalVault.
    function _vaultsForChain() private view returns (address deposit_vault, address withdrawal_vault) {
        if (block.chainid == 42161) {
            return (ARBITRUM_DEPOSIT_VAULT, ARBITRUM_WITHDRAWAL_VAULT);
        }
        return (address(0), address(0));
    }

    /// @notice Returns a view of a memory buffer from an offset, without copying.
    /// @dev The returned array overwrites the word before its data in the original buffer.
    /// @param buf Buffer to slice.
    /// @param start Byte offset.
    /// @return result Bytes from start to the end.
    function _reslice(bytes memory buf, uint256 start) private pure returns (bytes memory result) {
        require(buf.length >= start, "GMX: slice oob");
        assembly {
            result := add(buf, start)
            mstore(result, sub(mload(buf), start))
        }
    }

    /// @notice True if no other slot of the range stores the same payload.
    /// @dev Two slots with the same market would report the same position twice.
    /// @param protector Protector storing the payload.
    /// @param currentIndex Reader slot being written, skipped in the comparison.
    /// @param rangeStart First slot of the GMX range.
    /// @param rangeLength Number of slots in the GMX range.
    /// @param data Payload to store.
    /// @return True if the payload is unique within the range.
    function _isUniqueInRange(
        ProtectorV2 protector,
        uint8 currentIndex,
        uint8 rangeStart,
        uint8 rangeLength,
        bytes calldata data
    ) internal view returns (bool) {
        bytes32 needle = bytes32(data);
        for (uint8 i = rangeStart; i < rangeStart + rangeLength; i++) {
            if (i == currentIndex) continue;
            bytes memory existing = protector.reader_data(IProtocolReaderV2(address(this)), i);
            if (existing.length == 0) continue;
            if (bytes32(existing) == needle) return false;
        }
        return true;
    }
}
