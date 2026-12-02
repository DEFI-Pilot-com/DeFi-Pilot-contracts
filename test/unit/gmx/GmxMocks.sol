// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Market} from "../../../src/interfaces/gmx/libraries/Market.sol";
import {MarketUtils} from "../../../src/interfaces/gmx/libraries/MarketUtils.sol";
import {Price} from "../../../src/interfaces/gmx/libraries/Price.sol";
import {Deposit} from "../../../src/interfaces/gmx/libraries/Deposit.sol";
import {Withdrawal} from "../../../src/interfaces/gmx/libraries/Withdrawal.sol";
import {MarketPoolValueInfo} from "../../../src/interfaces/gmx/libraries/MarketPoolValueInfo.sol";

/// @notice GMX DataStore subset: uint values and bytes32 sets read by GmxLibrary.
/// @dev getBytes32ValuesAt follows GMX EnumerableValues.valuesAt: values [start, end) capped at the set length.
contract MockGmxDataStore {
    mapping(bytes32 => uint256) public uints;
    mapping(bytes32 => bytes32[]) internal sets;

    function setUint(bytes32 key, uint256 value) external {
        uints[key] = value;
    }

    function addBytes32(bytes32 setKey, bytes32 value) external {
        sets[setKey].push(value);
    }

    function removeBytes32(bytes32 setKey, bytes32 value) external {
        bytes32[] storage set = sets[setKey];
        for (uint256 i; i < set.length; i++) {
            if (set[i] != value) continue;
            set[i] = set[set.length - 1];
            set.pop();
            return;
        }
    }

    function getUint(bytes32 key) external view returns (uint256) {
        return uints[key];
    }

    function getBytes32ValuesAt(bytes32 setKey, uint256 start, uint256 end)
        external
        view
        returns (bytes32[] memory values)
    {
        bytes32[] storage set = sets[setKey];
        if (start >= set.length) return new bytes32[](0);
        if (end > set.length) end = set.length;
        values = new bytes32[](end - start);
        for (uint256 i = start; i < end; i++) {
            values[i - start] = set[i];
        }
    }
}

/// @notice GMX Reader subset over a toy pool: GM price is GMX MarketUtils.getMarketTokenPrice without borrowing fees,
///         i.e. 1e18 * (long pool * long price + short pool * short price - capped trader PnL - position impact pool *
///         index price) / GM supply, every price per smallest unit with 30 decimals. The traders' PnL of each side is
///         set per market and capped as MarketUtils.getCappedPnl does: a profit at most the side's pool USD times
///         the MAX_PNL_FACTOR of the PnL factor type read from the DataStore, a loss as it is. Deposit and withdrawal
///         quotes follow gmx-synthetics ReaderDepositUtils and ReaderWithdrawalUtils (a85ea349) over the same pool
///         value, with the deposit and the withdrawal PnL cap.
/// @dev Only the withdrawal and the traders' PnL caps are accepted for the GM price. The swap price impact of a
///      deposit is a signed share of its USD value set per market (GMX derives it from the pool imbalance); a
///      positive impact is not capped by the impact pool, and the fee factor of a positive impact is the
///      "balance improved" one, as GMX takes it.
contract MockGmxReader {
    bytes32 internal constant MAX_PNL_FACTOR = keccak256(abi.encode("MAX_PNL_FACTOR"));
    bytes32 internal constant MAX_PNL_FACTOR_FOR_WITHDRAWALS = keccak256(abi.encode("MAX_PNL_FACTOR_FOR_WITHDRAWALS"));
    bytes32 internal constant MAX_PNL_FACTOR_FOR_TRADERS = keccak256(abi.encode("MAX_PNL_FACTOR_FOR_TRADERS"));
    bytes32 internal constant MAX_PNL_FACTOR_FOR_DEPOSITS = keccak256(abi.encode("MAX_PNL_FACTOR_FOR_DEPOSITS"));
    bytes32 internal constant SWAP_FEE_FACTOR = keccak256(abi.encode("SWAP_FEE_FACTOR"));
    bytes32 internal constant DEPOSIT_FEE_FACTOR = keccak256(abi.encode("DEPOSIT_FEE_FACTOR"));
    bytes32 internal constant WITHDRAWAL_FEE_FACTOR = keccak256(abi.encode("WITHDRAWAL_FEE_FACTOR"));
    uint256 internal constant FLOAT_PRECISION = 1e30;

    struct Pool {
        uint256 long_amount;
        uint256 short_amount;
        uint256 impact_amount;
        bool has_price_override;
        int256 price_override;
    }

    struct PendingDeposit {
        address account;
        address market;
        address initial_long_token;
        address initial_short_token;
        uint256 initial_long_amount;
        uint256 initial_short_amount;
    }

    struct PendingWithdrawal {
        address account;
        address market;
        uint256 market_token_amount;
    }

    mapping(address => Market.Props) internal markets;
    mapping(address => bool) public reverting_markets;
    mapping(address => Pool) public pools;
    mapping(address => int256) public deposit_impact_factors;
    mapping(address => int256) public long_pnls;
    mapping(address => int256) public short_pnls;
    mapping(bytes32 => PendingDeposit) internal deposits;
    mapping(bytes32 => PendingWithdrawal) internal withdrawals;

    function setMarket(address market, address index_token, address long_token, address short_token) external {
        markets[market] = Market.Props({
            marketToken: market, indexToken: index_token, longToken: long_token, shortToken: short_token
        });
    }

    function setMarketProps(address market, Market.Props calldata props) external {
        markets[market] = props;
    }

    function setRevertingMarket(address market) external {
        reverting_markets[market] = true;
    }

    function setPool(address market, uint256 long_amount, uint256 short_amount, uint256 impact_amount) external {
        Pool storage pool = pools[market];
        pool.long_amount = long_amount;
        pool.short_amount = short_amount;
        pool.impact_amount = impact_amount;
    }

    function setPriceOverride(address market, int256 price) external {
        pools[market].has_price_override = true;
        pools[market].price_override = price;
    }

    function setTraderPnl(address market, int256 long_pnl, int256 short_pnl) external {
        long_pnls[market] = long_pnl;
        short_pnls[market] = short_pnl;
    }

    function setDepositImpactFactor(address market, int256 factor) external {
        deposit_impact_factors[market] = factor;
    }

    function setDeposit(bytes32 key, PendingDeposit calldata deposit) external {
        deposits[key] = deposit;
    }

    function setWithdrawal(bytes32 key, PendingWithdrawal calldata withdrawal) external {
        withdrawals[key] = withdrawal;
    }

    function getMarket(address, address key) external view returns (Market.Props memory) {
        require(!reverting_markets[key], "market store");
        return markets[key];
    }

    function getDeposit(address, bytes32 key) external view returns (Deposit.Props memory props) {
        PendingDeposit memory deposit = deposits[key];
        props.addresses.account = deposit.account;
        props.addresses.receiver = deposit.account;
        props.addresses.market = deposit.market;
        props.addresses.initialLongToken = deposit.initial_long_token;
        props.addresses.initialShortToken = deposit.initial_short_token;
        props.numbers.initialLongTokenAmount = deposit.initial_long_amount;
        props.numbers.initialShortTokenAmount = deposit.initial_short_amount;
    }

    function getWithdrawal(address, bytes32 key) external view returns (Withdrawal.Props memory props) {
        PendingWithdrawal memory withdrawal = withdrawals[key];
        props.addresses.account = withdrawal.account;
        props.addresses.receiver = withdrawal.account;
        props.addresses.market = withdrawal.market;
        props.numbers.marketTokenAmount = withdrawal.market_token_amount;
    }

    function getMarketTokenPrice(
        address data_store,
        Market.Props memory market,
        Price.Props memory index_price,
        Price.Props memory long_price,
        Price.Props memory short_price,
        bytes32 pnl_factor_type,
        bool
    ) external view returns (int256, MarketPoolValueInfo.Props memory info) {
        require(
            pnl_factor_type == MAX_PNL_FACTOR_FOR_WITHDRAWALS || pnl_factor_type == MAX_PNL_FACTOR_FOR_TRADERS,
            "pnl factor"
        );
        Pool memory pool = pools[market.marketToken];
        if (pool.has_price_override) return (pool.price_override, info);

        uint256 supply = IERC20(market.marketToken).totalSupply();
        uint256 long_usd = pool.long_amount * long_price.max;
        uint256 short_usd = pool.short_amount * short_price.max;
        info.poolValue = int256(long_usd + short_usd)
            - _netPnl(data_store, market.marketToken, long_usd, short_usd, pnl_factor_type)
            - int256(pool.impact_amount * index_price.min);
        if (supply == 0) return (1e18, info);
        return (1e18 * info.poolValue / int256(supply), info);
    }

    /// @dev ReaderDepositUtils.getDepositAmountOut: each leg pays its fee, carries its USD share of the price impact
    ///      and mints GM at the deposit pool value; a zero total reverts on the division, as in GMX.
    function getDepositAmountOut(
        address data_store,
        Market.Props memory market,
        MarketUtils.MarketPrices memory prices,
        uint256 long_amount,
        uint256 short_amount,
        address,
        uint8 swap_pricing_type,
        bool
    ) external view returns (uint256 mint_amount) {
        uint256 long_usd = long_amount * prices.longTokenPrice.min;
        uint256 short_usd = short_amount * prices.shortTokenPrice.min;
        int256 impact_usd =
            int256(long_usd + short_usd) * deposit_impact_factors[market.marketToken] / int256(FLOAT_PRECISION);
        int256 long_impact_usd = impact_usd * int256(long_usd) / int256(long_usd + short_usd);
        int256 short_impact_usd = impact_usd * int256(short_usd) / int256(long_usd + short_usd);
        uint256 pool_value = _poolValue(data_store, market, prices, MAX_PNL_FACTOR_FOR_DEPOSITS);
        uint256 supply = IERC20(market.marketToken).totalSupply();
        mint_amount = Math.mulDiv(
            supply,
            _mintForLeg(
                data_store,
                market,
                long_amount,
                prices.longTokenPrice,
                long_impact_usd,
                impact_usd > 0,
                swap_pricing_type
            ),
            pool_value
        );
        mint_amount += Math.mulDiv(
            supply,
            _mintForLeg(
                data_store,
                market,
                short_amount,
                prices.shortTokenPrice,
                short_impact_usd,
                impact_usd > 0,
                swap_pricing_type
            ),
            pool_value
        );
    }

    /// @dev ReaderWithdrawalUtils.getWithdrawalAmountOut: the GM's USD value is paid out in proportion to the pool's
    ///      long and short USD, each leg less the "balance not improved" fee of the pricing type.
    function getWithdrawalAmountOut(
        address data_store,
        Market.Props memory market,
        MarketUtils.MarketPrices memory prices,
        uint256 market_token_amount,
        address,
        uint8 swap_pricing_type
    ) external view returns (uint256 long_out, uint256 short_out) {
        Pool memory pool = pools[market.marketToken];
        uint256 gm_usd =
            Math.mulDiv(
                _poolValue(data_store, market, prices, MAX_PNL_FACTOR_FOR_WITHDRAWALS),
                market_token_amount,
                IERC20(market.marketToken).totalSupply()
            );
        uint256 long_pool_usd = pool.long_amount * prices.longTokenPrice.max;
        uint256 short_pool_usd = pool.short_amount * prices.shortTokenPrice.max;
        long_out = Math.mulDiv(gm_usd, long_pool_usd, long_pool_usd + short_pool_usd) / prices.longTokenPrice.max;
        short_out = Math.mulDiv(gm_usd, short_pool_usd, long_pool_usd + short_pool_usd) / prices.shortTokenPrice.max;
        uint256 fee_factor = _feeFactor(data_store, market.marketToken, false, swap_pricing_type);
        long_out -= long_out * fee_factor / FLOAT_PRECISION;
        short_out -= short_out * fee_factor / FLOAT_PRECISION;
    }

    /// @dev USD value one deposit leg mints GM for: the amount after the fee, less a negative impact rounded up in
    ///      tokens, plus a positive impact.
    function _mintForLeg(
        address data_store,
        Market.Props memory market,
        uint256 amount,
        Price.Props memory price,
        int256 impact_usd,
        bool balance_improved,
        uint8 swap_pricing_type
    ) internal view returns (uint256 usd) {
        uint256 amount_in = amount - amount
            * _feeFactor(data_store, market.marketToken, balance_improved, swap_pricing_type) / FLOAT_PRECISION;
        if (impact_usd < 0) amount_in -= Math.ceilDiv(uint256(-impact_usd), price.min);
        usd = amount_in * price.min;
        if (impact_usd > 0) usd += uint256(impact_usd);
    }

    function _feeFactor(address data_store, address market, bool balance_improved, uint8 swap_pricing_type)
        internal
        view
        returns (uint256)
    {
        bytes32 kind = swap_pricing_type == 3
            ? DEPOSIT_FEE_FACTOR
            : swap_pricing_type == 4 ? WITHDRAWAL_FEE_FACTOR : SWAP_FEE_FACTOR;
        return MockGmxDataStore(data_store).getUint(keccak256(abi.encode(kind, market, balance_improved)));
    }

    function _poolValue(
        address data_store,
        Market.Props memory market,
        MarketUtils.MarketPrices memory prices,
        bytes32 pnl_factor_type
    ) internal view returns (uint256) {
        Pool memory pool = pools[market.marketToken];
        uint256 long_usd = pool.long_amount * prices.longTokenPrice.max;
        uint256 short_usd = pool.short_amount * prices.shortTokenPrice.max;
        int256 pool_value = pool.has_price_override
            ? pool.price_override * int256(IERC20(market.marketToken).totalSupply()) / 1e18
            : int256(long_usd + short_usd)
                - _netPnl(data_store, market.marketToken, long_usd, short_usd, pnl_factor_type)
                - int256(pool.impact_amount * prices.indexTokenPrice.min);
        require(pool_value > 0, "pool value");
        return uint256(pool_value);
    }

    /// @dev MarketUtils.getPoolValueInfo: the long and the short PnL, each capped by MarketUtils.getCappedPnl against
    ///      the side's pool USD.
    function _netPnl(address data_store, address market, uint256 long_usd, uint256 short_usd, bytes32 pnl_factor_type)
        internal
        view
        returns (int256)
    {
        return _cappedPnl(data_store, market, true, long_pnls[market], long_usd, pnl_factor_type)
            + _cappedPnl(data_store, market, false, short_pnls[market], short_usd, pnl_factor_type);
    }

    function _cappedPnl(
        address data_store,
        address market,
        bool is_long,
        int256 pnl,
        uint256 pool_usd,
        bytes32 pnl_factor_type
    ) internal view returns (int256) {
        if (pnl <= 0) return pnl;
        uint256 max_pnl_factor = MockGmxDataStore(data_store).getUint(
            keccak256(abi.encode(MAX_PNL_FACTOR, pnl_factor_type, market, is_long))
        );
        int256 max_pnl = int256(pool_usd * max_pnl_factor / FLOAT_PRECISION);
        return pnl > max_pnl ? max_pnl : pnl;
    }
}

/// @notice GMX ExchangeRouter cancels as gmx-synthetics DepositUtils.cancelDeposit and WithdrawalUtils.cancelWithdrawal
///         do them for the account: only the request's account may cancel, the request leaves the account list and
///         its tokens (the initial long and short tokens of a deposit, the GM of a withdrawal) go back to the account
///         from the vault, which this contract stands for.
contract MockGmxExchangeRouter {
    bytes32 internal constant ACCOUNT_DEPOSIT_LIST = keccak256(abi.encode("ACCOUNT_DEPOSIT_LIST"));
    bytes32 internal constant ACCOUNT_WITHDRAWAL_LIST = keccak256(abi.encode("ACCOUNT_WITHDRAWAL_LIST"));

    MockGmxDataStore internal immutable dataStore;
    MockGmxReader internal immutable reader;

    constructor(MockGmxDataStore data_store, MockGmxReader gmx_reader) {
        dataStore = data_store;
        reader = gmx_reader;
    }

    function cancelDeposit(bytes32 key) external payable {
        Deposit.Props memory deposit = reader.getDeposit(address(dataStore), key);
        require(deposit.addresses.account == msg.sender, "Unauthorized");
        reader.setDeposit(key, MockGmxReader.PendingDeposit(address(0), address(0), address(0), address(0), 0, 0));
        dataStore.removeBytes32(keccak256(abi.encode(ACCOUNT_DEPOSIT_LIST, msg.sender)), key);
        IERC20(deposit.addresses.initialLongToken).transfer(msg.sender, deposit.numbers.initialLongTokenAmount);
        IERC20(deposit.addresses.initialShortToken).transfer(msg.sender, deposit.numbers.initialShortTokenAmount);
    }

    function cancelWithdrawal(bytes32 key) external payable {
        Withdrawal.Props memory withdrawal = reader.getWithdrawal(address(dataStore), key);
        require(withdrawal.addresses.account == msg.sender, "Unauthorized");
        reader.setWithdrawal(key, MockGmxReader.PendingWithdrawal(address(0), address(0), 0));
        dataStore.removeBytes32(keccak256(abi.encode(ACCOUNT_WITHDRAWAL_LIST, msg.sender)), key);
        IERC20(withdrawal.addresses.market).transfer(msg.sender, withdrawal.numbers.marketTokenAmount);
    }
}
