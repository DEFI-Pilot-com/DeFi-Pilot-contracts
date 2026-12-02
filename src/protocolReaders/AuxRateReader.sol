// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ActionType, ProtectorV2, TokenConfig, AUX_RATE_SCALE, AUX_RATE_SCALE_EXPONENT, MAX_AUX_TOKENS} from "../ProtectorV2.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {IAuxRateReader} from "../interfaces/IAuxRateReader.sol";
import {IChainlinkAggregator} from "../interfaces/chainLink/IChainlinkAggregator.sol";

/// @notice Registry of aux tokens: tokens outside the Protector baskets that a Protector may hold and account for,
///         with their price sources. Plugged into a Protector as one of its protocol readers.
/// @dev The contract index of a slot is the aux registry index; activating it (reader_data = single 0x00 byte)
///      makes the token count in that Protector's balance, or, for a synthetic token, only be priced. The index
///      of a token never changes. The reader allows no protocol actions: it only prices aux tokens and reports
///      their balances held by the Protector.
contract AuxRateReader is IProtocolReaderV2, IAuxRateReader {
    /// @notice One price feed in a token's feed chain.
    struct AuxFeed {
        /// @notice Chainlink price feed.
        IChainlinkAggregator feed;
        /// @notice Maximum allowed staleness of the feed price, in minutes.
        uint16 heartbeat_minutes;
    }

    /// @notice Registry entry of an aux token.
    struct AuxTokenConfig {
        /// @notice Aux token address.
        IERC20Extended token;
        /// @notice Token decimals used in the rate; checked against the token on listing unless it is synthetic.
        uint8 token_decimals;
        /// @notice True if the token has no usable balanceOf and is listed only for its price
        ///         (for example a GMX index token); its balance is never reported by this reader.
        bool is_synthetic;
        /// @notice True if the feed chain ends in USD, false if it ends in ETH.
        bool is_usd_denominated;
        /// @notice Whether Protectors may activate the token. Disabling does not affect Protectors that already
        ///         activated it: they keep accounting for and pricing it.
        bool is_enabled;
        /// @notice Lower bound of the feed chain product, scale = AUX_RATE_SCALE.
        uint256 min_rate;
        /// @notice Upper bound of the feed chain product, scale = AUX_RATE_SCALE.
        uint256 max_rate;
        /// @notice Feeds multiplied in order into the price of one whole token in USD or ETH
        ///         (for example TOKEN/ETH, then ETH/USD).
        AuxFeed[] feeds;
    }

    /// @notice Main token and WETH prices of the Protector, loaded once per call and reused for every aux rate.
    struct MainTokenLeg {
        /// @notice Protector whose main token the rates are expressed in.
        ProtectorV2 protector;
        /// @notice True if the main token feed is denominated in USD, false if in ETH.
        bool is_usd_denominated;
        /// @notice Main token feed price, scaled by its feed decimals; zero until loaded.
        uint256 price;
        /// @notice 10 ** (main token feed decimals + main token decimals).
        uint256 scale;
        /// @notice WETH feed price, loaded only when the aux and main token denominations differ; zero until loaded.
        uint256 weth_price;
        /// @notice 10 ** WETH feed decimals.
        uint256 weth_feed_scale;
    }

    /// @notice Emitted on every listing or config change of an aux token.
    /// @param aux_index Registry index of the changed token.
    event AuxTokenConfigChanged(uint8 indexed aux_index);

    /// @notice Converts bounds given at 1e18 scale into AUX_RATE_SCALE.
    uint256 internal constant BOUND_SCALE = 10 ** (AUX_RATE_SCALE_EXPONENT - 18);

    /// @notice Must be a multisig: it sets the price of every aux token for every Protector connected to this reader.
    address public admin;

    /// @notice Aux tokens by registry index; entries are only appended, never removed.
    AuxTokenConfig[] internal aux_tokens;
    /// @notice Whether a token is already in the registry; a token can be listed only once.
    mapping(IERC20Extended => bool) internal is_listed;

    /// @notice Restricts registry changes to the admin.
    modifier onlyAdmin() {
        require(msg.sender == admin, "ARR: not admin");
        _;
    }

    /// @notice Sets the admin once; there is no setter, the signers are rotated inside the multisig.
    /// @param initial_admin Registry admin, a multisig.
    constructor(address initial_admin) {
        require(initial_admin != address(0), "ARR: zero admin");
        admin = initial_admin;
    }

    /// @notice Lists a new aux token under the next registry index, enabled.
    /// @dev The feed chain must already give a fresh price within the bounds.
    /// @param token Token to list; must not be zero or already listed.
    /// @param is_synthetic True if the token is listed only for its price, without a balance.
    /// @param token_decimals Token decimals; must match token.decimals() unless synthetic.
    /// @param is_usd_denominated True if the feed chain ends in USD, false if in ETH.
    /// @param min_price Lower bound of the price of one whole token in the feed chain denomination, scale = 1e18.
    /// @param max_price Upper bound, same unit and scale as min_price.
    /// @param feeds Feed chain, multiplied in order.
    function addAuxToken(
        IERC20Extended token,
        bool is_synthetic,
        uint8 token_decimals,
        bool is_usd_denominated,
        uint256 min_price,
        uint256 max_price,
        AuxFeed[] calldata feeds
    ) external onlyAdmin {
        require(aux_tokens.length < MAX_AUX_TOKENS, "ARR: too many tokens");
        require(address(token) != address(0) && !is_listed[token], "ARR: bad token");
        require(is_synthetic || token.decimals() == token_decimals, "ARR: decimals");
        is_listed[token] = true;

        AuxTokenConfig storage _config = aux_tokens.push();
        _config.token = token;
        _config.token_decimals = token_decimals;
        _config.is_synthetic = is_synthetic;
        _config.is_enabled = true;
        _setBounds(_config, min_price, max_price);
        _setFeeds(_config, is_usd_denominated, feeds);
        emit AuxTokenConfigChanged(uint8(aux_tokens.length - 1));
    }

    /// @notice Replaces the feed chain of a listed token; the price changes for every Protector that holds it.
    /// @dev The new chain must give a fresh price within the current bounds.
    /// @param aux_index Registry index of the token.
    /// @param is_usd_denominated True if the new chain ends in USD, false if in ETH.
    /// @param feeds New feed chain, multiplied in order.
    function setAuxTokenFeeds(uint8 aux_index, bool is_usd_denominated, AuxFeed[] calldata feeds) external onlyAdmin {
        _setFeeds(aux_tokens[aux_index], is_usd_denominated, feeds);
        emit AuxTokenConfigChanged(aux_index);
    }

    /// @notice Replaces the price bounds of a listed token.
    /// @dev The current price is not checked against the new bounds here; a price outside them makes every later
    ///      rate read of the token revert.
    /// @param aux_index Registry index of the token.
    /// @param min_price Lower bound of the price of one whole token in the feed chain denomination, scale = 1e18.
    /// @param max_price Upper bound, same unit and scale as min_price.
    function setAuxTokenBounds(uint8 aux_index, uint256 min_price, uint256 max_price) external onlyAdmin {
        _setBounds(aux_tokens[aux_index], min_price, max_price);
        emit AuxTokenConfigChanged(aux_index);
    }

    /// @notice Allows or forbids new activations of a token; Protectors that already activated it are not affected.
    /// @param aux_index Registry index of the token.
    /// @param is_enabled True to allow activation.
    function setAuxTokenEnabled(uint8 aux_index, bool is_enabled) external onlyAdmin {
        aux_tokens[aux_index].is_enabled = is_enabled;
        emit AuxTokenConfigChanged(aux_index);
    }

    /// @notice Describes the contract index map of this reader.
    /// @return info One line: indexes 0..254 are aux registry indexes, no actions.
    function getLibraryInfo() external pure returns (string[] memory info) {
        info = new string[](1);
        info[0] = "0-254 AuxRateReader (aux token rates, no actions)";
    }

    /// @notice Returns the price bounds of a token in the scale they were set in.
    /// @param aux_index Registry index of the token.
    /// @return min_price Lower bound, scale = 1e18.
    /// @return max_price Upper bound, scale = 1e18.
    function getAuxTokenBounds(uint8 aux_index) external view returns (uint256 min_price, uint256 max_price) {
        AuxTokenConfig storage _config = aux_tokens[aux_index];
        return (_config.min_rate / BOUND_SCALE, _config.max_rate / BOUND_SCALE);
    }

    /// @notice Returns registry tokens by index, with zero for inactive entries.
    /// @dev Disabled tokens that are still active on the Protector are returned.
    /// @param flags Activation flags of the Protector's slots of this reader: bit i activates index i.
    /// @param with_synthetic Include synthetic tokens; otherwise their entries stay zero.
    /// @return tokens Array of registry length, indexed by aux index.
    function getAuxTokens(bytes32 flags, bool with_synthetic) external view returns (IERC20Extended[] memory tokens) {
        tokens = new IERC20Extended[](aux_tokens.length);
        for (uint256 i = 0; i < tokens.length; i++) {
            if (uint256(flags) & (1 << i) == 0) continue;
            if (with_synthetic || !aux_tokens[i].is_synthetic) tokens[i] = aux_tokens[i].token;
        }
    }

    /// @notice Returns the rate of one aux token in the Protector's main token.
    /// @dev Reverts on a stale or non-positive feed price, a feed chain product outside the bounds, or a rate
    ///      that rounds to zero.
    /// @param protector Protector whose main token the rate is expressed in.
    /// @param aux_index Registry index of the token.
    /// @return rate Main token units per one aux token unit, scale = AUX_RATE_SCALE; zero for an unknown index.
    function getAuxRate(ProtectorV2 protector, uint8 aux_index) external view returns (uint256 rate) {
        if (aux_index >= aux_tokens.length) return 0;
        MainTokenLeg memory _leg;
        _leg.protector = protector;
        rate = _rate(aux_tokens[aux_index], _leg);
        require(rate != 0, "ARR: no price");
    }

    /// @notice Returns rates of all active aux indexes in one call, sharing the main token and WETH prices.
    /// @dev Reverts on a stale or non-positive feed price or a product outside the bounds; a rate that rounds to
    ///      zero is returned as zero. Flag bits beyond the registry length are ignored.
    /// @param protector Protector whose main token the rates are expressed in.
    /// @param flags Activation flags of the Protector's slots of this reader: bit i activates index i.
    /// @return indexes Active aux indexes, ascending.
    /// @return rates Rate of each index, main token units per one aux token unit, scale = AUX_RATE_SCALE.
    function getAuxRates(ProtectorV2 protector, bytes32 flags)
        external view returns (uint8[] memory indexes, uint256[] memory rates)
    {
        MainTokenLeg memory _leg;
        _leg.protector = protector;

        uint256 _count = aux_tokens.length;
        indexes = new uint8[](_count);
        rates = new uint256[](_count);
        uint256 _found;
        for (uint256 i = 0; i < _count; i++) {
            if (uint256(flags) & (1 << i) == 0) continue;
            indexes[_found] = uint8(i);
            rates[_found++] = _rate(aux_tokens[i], _leg);
        }
        if (_found < _count) assembly { mstore(indexes, _found) mstore(rates, _found) }
    }

    /// @notice Reports the Protector's own balances of its active non-synthetic aux tokens.
    /// @dev This reader only ever reports what the Protector holds, so every entry is an asset and `is_debt`
    ///      stays false throughout. It is returned all the same because the interface is shared.
    /// @param protector Protector whose balances are reported.
    /// @param flags Activation flags of the Protector's slots of this reader: bit i activates index i.
    /// @return tokens Aux tokens with a non-zero balance.
    /// @return amounts Balances in token units.
    /// @return is_debt All false.
    function getTokenBalances(ProtectorV2 protector, bytes32 flags)
        external view returns (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory is_debt)
    {
        require(protector.AUX_READER() == address(this), "ARR: not aux reader");
        uint256 _count = aux_tokens.length;
        tokens = new IERC20Extended[](_count);
        amounts = new uint256[](_count);
        is_debt = new bool[](_count);
        uint256 _found;
        for (uint256 i = 0; i < _count; i++) {
            if (uint256(flags) & (1 << i) == 0 || aux_tokens[i].is_synthetic) continue;
            IERC20Extended _token = aux_tokens[i].token;
            uint256 _balance = _token.balanceOf(address(protector));
            if (_balance == 0) continue;
            tokens[_found] = _token;
            amounts[_found++] = _balance;
        }
        if (_found < _count) assembly { mstore(tokens, _found) mstore(amounts, _found) mstore(is_debt, _found) }
    }

    /// @notice Allows activating an aux index only with the single 0x00 byte, only for an existing enabled token,
    ///         and only if the token is not already in the Protector's basket.
    /// @dev The basket check includes synthetic basket tokens: a token is either a basket token or an aux token,
    ///      never both.
    /// @param protector Protector activating the index.
    /// @param contract_index Aux registry index to activate.
    /// @param data reader_data passed on activation; must be the single 0x00 byte.
    /// @return True if the activation is allowed.
    function checkReaderData(ProtectorV2 protector, uint8 contract_index, bytes calldata data)
        external view returns (bool)
    {
        if (protector.AUX_READER() != address(this)) return false;
        if (contract_index >= aux_tokens.length || data.length != 1 || data[0] != 0) return false;
        if (!aux_tokens[contract_index].is_enabled) return false;
        (IERC20Extended[] memory _basket_tokens,,) = protector.getTokensInfo(false, false, false);
        IERC20Extended _token = aux_tokens[contract_index].token;
        for (uint256 i = 0; i < _basket_tokens.length; i++) if (_basket_tokens[i] == _token) return false;
        return true;
    }

    /// @notice The reader allows no protocol actions.
    /// @return Always NOT_ALLOWED.
    /// @return Callee, always zero.
    /// @return Approval receiver, always zero.
    function getActionTypeBySelector(ProtectorV2, uint8, bytes4) external pure
        returns (ActionType, address, address)
    {
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice The reader allows no protocol actions.
    /// @return Always NOT_ALLOWED.
    /// @return Callee, always zero.
    /// @return Approval receiver, always zero.
    function getActionTypeByCalldata(ProtectorV2, uint8, bytes calldata) external pure
        returns (ActionType, address, address)
    {
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Stores the price bounds converted into AUX_RATE_SCALE.
    /// @param config Registry entry to update.
    /// @param min_price Lower bound, scale = 1e18; must be positive.
    /// @param max_price Upper bound, scale = 1e18; must not be below min_price.
    function _setBounds(AuxTokenConfig storage config, uint256 min_price, uint256 max_price) internal {
        require(min_price > 0 && min_price <= max_price, "ARR: bad bounds");
        config.min_rate = min_price * BOUND_SCALE;
        config.max_rate = max_price * BOUND_SCALE;
    }

    /// @notice Stores a new feed chain and checks that it gives a fresh price within the bounds.
    /// @param config Registry entry to update.
    /// @param is_usd_denominated True if the chain ends in USD, false if in ETH.
    /// @param feeds Feed chain, at least one feed, multiplied in order.
    function _setFeeds(AuxTokenConfig storage config, bool is_usd_denominated, AuxFeed[] calldata feeds) internal {
        require(feeds.length > 0, "ARR: no feeds");
        config.is_usd_denominated = is_usd_denominated;
        delete config.feeds;
        for (uint256 i = 0; i < feeds.length; i++) config.feeds.push(feeds[i]);
        _feedChainProduct(config);
    }

    /// @notice Multiplies the feed chain into the price of one whole token in USD or ETH.
    /// @dev Reverts if any feed price is non-positive or older than its heartbeat, or if the product is outside
    ///      the bounds.
    /// @param config Registry entry of the token.
    /// @return product Price of one whole token in the chain denomination, scale = AUX_RATE_SCALE.
    function _feedChainProduct(AuxTokenConfig storage config) internal view returns (uint256 product) {
        product = AUX_RATE_SCALE;
        for (uint256 i = 0; i < config.feeds.length; i++) {
            AuxFeed storage _feed = config.feeds[i];
            uint256 _price = _getChainlinkPrice(_feed.feed, _feed.heartbeat_minutes);
            product = Math.mulDiv(product, _price, 10 ** uint256(_feed.feed.decimals()));
        }
        require(product >= config.min_rate && product <= config.max_rate, "ARR: out of bounds");
    }

    /// @notice Converts the feed chain price of a token into main token units per one token unit.
    /// @dev Bridges USD and ETH through the Protector's WETH feed when the token and main token denominations
    ///      differ, then divides by the main token price and adjusts for both tokens' decimals.
    /// @param config Registry entry of the token.
    /// @param leg Main token and WETH prices; loaded on first use and reused by later calls with the same leg.
    /// @return rate Main token units per one aux token unit, scale = AUX_RATE_SCALE.
    function _rate(AuxTokenConfig storage config, MainTokenLeg memory leg) internal view returns (uint256 rate) {
        rate = _feedChainProduct(config);

        if (leg.price == 0) {
            TokenConfig memory _main_token = leg.protector.getToken(leg.protector.MAIN_TOKEN_INDEX());
            leg.is_usd_denominated = _main_token.is_usd_denominated;
            leg.price = _getChainlinkPrice(_main_token.price_feed, _main_token.heartbeat_minutes);
            leg.scale = 10 ** (uint256(_main_token.price_feed.decimals()) + uint256(leg.protector.MAIN_TOKEN().decimals()));
        }

        if (config.is_usd_denominated != leg.is_usd_denominated) {
            if (leg.weth_price == 0) {
                TokenConfig memory _weth = leg.protector.getToken(leg.protector.WETH_INDEX());
                leg.weth_price = _getChainlinkPrice(_weth.price_feed, _weth.heartbeat_minutes);
                leg.weth_feed_scale = 10 ** uint256(_weth.price_feed.decimals());
            }
            rate = config.is_usd_denominated
                ? Math.mulDiv(rate, leg.weth_feed_scale, leg.weth_price)
                : Math.mulDiv(rate, leg.weth_price, leg.weth_feed_scale);
        }

        rate = Math.mulDiv(rate, leg.scale, leg.price * 10 ** uint256(config.token_decimals));
    }

    /// @notice Reads a Chainlink price with the same checks as the Protector.
    /// @param feed Chainlink feed of an aux token chain or from the Protector's token config.
    /// @param heartbeat_minutes Maximum allowed staleness, in minutes.
    /// @return Feed price, scaled by the feed decimals; reverts if non-positive or stale.
    function _getChainlinkPrice(IChainlinkAggregator feed, uint16 heartbeat_minutes) internal view returns (uint256) {
        (, int256 _answer,, uint256 _updated_at,) = feed.latestRoundData();
        require(_answer > 0 && block.timestamp < _updated_at + uint256(heartbeat_minutes) * 60, "ARR: bad price");
        return uint256(_answer);
    }
}
