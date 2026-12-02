// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../../interfaces/IERC20Extended.sol";

struct ExplainedBalanceComponent {
    string name;
    address token_address;
    uint256 token_value;
    uint256 usd_value;
    uint256 main_token_value;
    /// @dev true — an aux registry token, priced by the Protector through its
    ///      aux rate; false — a basket token. TokenPrice carries the same flag,
    ///      so the client can tell the two apart in both lists.
    ///      The name is historical (the second list used to come from
    ///      MultiTokenPriceReader) and kept on purpose: it is part of the
    ///      Viewer's published ABI, and renaming it would break every client that
    ///      decodes by field name, for no change in meaning on the wire.
    bool from_price_reader;
}

/// @notice Price of a single token, tagged with its source and freshness.
/// @dev `from_price_reader` separates the two lists: false — a token of the
///      Protector's basket, true — an aux registry token the Protector has
///      activated (historical name, see ExplainedBalanceComponent). `is_fresh`
///      is a separate field because the viewer must not go silent when a feed
///      stalls: it has to show the last known value and flag it as such.
struct TokenPrice {
    string name;
    address token_address;
    uint256 usd_price;
    bool from_price_reader;
    bool is_fresh;
}

/// @notice All accounting lives here. The viewer is only an entry point: it
///         knows nothing about the aux registry or about which list a token
///         came from.
/// @dev The Protector arrives as an address, not as ProtectorV2. The selectors
///      are unchanged — ProtectorV2 always encoded to an address — so the viewer
///      already deployed keeps calling this contract exactly as before.
interface IBalanceCalculator {
    function getAllowedTokens(
        address _protector,
        address bridge
    ) external view returns (IERC20Extended[] memory);

    function calculateTokenBalances(
        address protector,
        address bridge
    ) external view returns (ExplainedBalanceComponent[] memory);

    function calculateAllBalances(
        address protector,
        address bridge
    ) external view returns (ExplainedBalanceComponent[] memory);

    function collectTokenPrices(
        address protector,
        address bridge
    ) external view returns (TokenPrice[] memory);

    function getTokenPrice(
        address protector,
        IERC20Extended token,
        address bridge
    ) external view returns (uint256);
}
