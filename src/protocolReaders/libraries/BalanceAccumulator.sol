// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV2, AUX_BALANCE_OFFSET} from "../../ProtectorV2.sol";
import {IERC20Extended} from "../../interfaces/IERC20Extended.sol";

/// @notice Balance accumulator a reader fills and returns from getTokenBalances. It accepts only tokens the
///         Protector can price: basket tokens (synthetic ones included) and active non-synthetic aux tokens.
struct Balances {
    /// @notice Token of each entry.
    IERC20Extended[] tokens;
    /// @notice Amount of each entry, in token units.
    uint256[] amounts;
    /// @notice Whether each entry is debt.
    bool[] is_debt;
    /// @notice Number of filled entries.
    uint256 count;
    /// @notice Protector basket tokens, synthetic ones included.
    IERC20Extended[] basket;
    /// @notice Active non-synthetic aux tokens by aux index; zero for the rest.
    IERC20Extended[] aux;
}

/// @notice Fixed-capacity list of balances an external library returns to its reader, merged into Balances by addAll.
struct BalanceReport {
    /// @notice Token of each entry.
    IERC20Extended[] tokens;
    /// @notice Amount of each entry, in token units.
    uint256[] amounts;
    /// @notice Whether each entry is debt.
    bool[] is_debt;
    /// @notice Number of filled entries.
    uint256 count;
}

using {addBalance, addAll, toArrays, priceSlot} for Balances global;
using {reportBalance} for BalanceReport global;

/// @notice Creates an empty report able to hold `capacity` distinct (token, is_debt) entries.
/// @param capacity Maximum number of distinct entries; reportBalance panics past it.
/// @return report Empty report.
function newReport(uint256 capacity) pure returns (BalanceReport memory report) {
    report.tokens = new IERC20Extended[](capacity);
    report.amounts = new uint256[](capacity);
    report.is_debt = new bool[](capacity);
}

/// @notice Adds an amount to the report, merging it into an existing entry with the same token and debt flag.
/// @dev Zero amounts and the zero address are skipped. Tokens are not filtered here; addBalance does that.
/// @param report Report to add to.
/// @param token Token of the entry.
/// @param amount Amount in token units.
/// @param token_is_debt True for a debt entry.
function reportBalance(BalanceReport memory report, IERC20Extended token, uint256 amount, bool token_is_debt) pure {
    if (amount == 0 || address(token) == address(0)) return;
    for (uint256 i; i < report.count; i++) {
        if (report.tokens[i] == token && report.is_debt[i] == token_is_debt) {
            report.amounts[i] += amount;
            return;
        }
    }
    uint256 _count = report.count;
    report.tokens[_count] = token;
    report.amounts[_count] = amount;
    report.is_debt[_count] = token_is_debt;
    report.count = _count + 1;
}

/// @notice Merges every entry of a library report into the reader's accumulator through addBalance.
/// @param balances Reader's accumulator.
/// @param report Report returned by a library.
function addAll(Balances memory balances, BalanceReport memory report) pure {
    for (uint256 i; i < report.count; i++) {
        addBalance(balances, report.tokens[i], report.amounts[i], report.is_debt[i]);
    }
}

/// @notice Finds the price slot of a token: its basket index, or AUX_BALANCE_OFFSET plus its aux registry index.
/// @dev Aux tokens are read fresh from the Protector: only active non-synthetic ones are found.
/// @param protector Protector whose aux registry is checked.
/// @param basket_tokens Basket tokens to search first.
/// @param token Token to find.
/// @return True if found.
/// @return Price slot of the token.
function findPriceSlot(ProtectorV2 protector, IERC20Extended[] memory basket_tokens, IERC20Extended token)
    view returns (bool, uint16)
{
    for (uint16 i; i < basket_tokens.length; i++) if (basket_tokens[i] == token) return (true, i);
    IERC20Extended[] memory _aux = protector.getAuxTokensInfo(false);
    for (uint16 i; i < _aux.length; i++) if (_aux[i] == token) return (true, AUX_BALANCE_OFFSET + i);
    return (false, 0);
}

/// @notice Creates an empty accumulator for the Protector with room for an asset and a debt entry per basket token and
///         per aux registry slot.
/// @param protector Protector whose basket and aux registry define the accountable tokens.
/// @return balances Empty accumulator.
function allocateBalances(ProtectorV2 protector) view returns (Balances memory balances) {
    (balances.basket, , ) = protector.getTokensInfo(false, false, false);
    balances.aux = protector.getAuxTokensInfo(false);

    uint256 _capacity = 2 * (balances.basket.length + balances.aux.length);
    balances.tokens = new IERC20Extended[](_capacity);
    balances.amounts = new uint256[](_capacity);
    balances.is_debt = new bool[](_capacity);
}

/// @notice Adds an amount to the accumulator, merging it into an existing entry with the same token and debt flag.
/// @dev An asset in a token the Protector can not price is dropped silently; a debt in such a token reverts,
///      because hiding a debt would overstate the Protector's balance. Zero amounts and the zero address are skipped.
/// @param balances Accumulator to add to.
/// @param token Token of the entry.
/// @param amount Amount in token units.
/// @param token_is_debt True for a debt entry.
function addBalance(Balances memory balances, IERC20Extended token, uint256 amount, bool token_is_debt) pure {
    if (amount == 0 || address(token) == address(0)) return;
    if (!isAccountable(balances, token)) {
        require(!token_is_debt, "BAL: debt token");
        return;
    }

    for (uint256 i; i < balances.count; i++) {
        if (balances.tokens[i] == token && balances.is_debt[i] == token_is_debt) {
            balances.amounts[i] += amount;
            return;
        }
    }
    uint256 _count = balances.count;
    balances.tokens[_count] = token;
    balances.amounts[_count] = amount;
    balances.is_debt[_count] = token_is_debt;
    balances.count = _count + 1;
}

/// @notice True if the token is in the accumulator's basket or aux list.
/// @param balances Accumulator holding the lists.
/// @param token Token to check.
/// @return True if the token can be added.
function isAccountable(Balances memory balances, IERC20Extended token) pure returns (bool) {
    for (uint256 i; i < balances.basket.length; i++) if (balances.basket[i] == token) return true;
    for (uint256 i; i < balances.aux.length; i++) if (balances.aux[i] == token) return true;
    return false;
}

/// @notice Same as findPriceSlot, but uses the aux list already loaded into the accumulator.
/// @param balances Accumulator holding the aux list.
/// @param basket_tokens Basket tokens to search first.
/// @param token Token to find.
/// @return True if found.
/// @return Price slot of the token.
function priceSlot(Balances memory balances, IERC20Extended[] memory basket_tokens, IERC20Extended token)
    pure returns (bool, uint16)
{
    for (uint16 i; i < basket_tokens.length; i++) if (basket_tokens[i] == token) return (true, i);
    for (uint16 i; i < balances.aux.length; i++) {
        if (balances.aux[i] == token) return (true, AUX_BALANCE_OFFSET + i);
    }
    return (false, 0);
}

/// @notice Returns the accumulator as the three getTokenBalances arrays, trimmed in place to the filled length.
/// @param balances Filled accumulator.
/// @return tokens Tokens of the entries.
/// @return amounts Amounts in token units.
/// @return is_debt Debt flag of each entry.
function toArrays(Balances memory balances)
    pure returns (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory is_debt)
{
    tokens = balances.tokens;
    amounts = balances.amounts;
    is_debt = balances.is_debt;
    uint256 _count = balances.count;
    if (_count < tokens.length) {
        assembly { mstore(tokens, _count) mstore(amounts, _count) mstore(is_debt, _count) }
    }
}
