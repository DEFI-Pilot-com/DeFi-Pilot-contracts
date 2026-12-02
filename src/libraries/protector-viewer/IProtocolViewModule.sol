// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

/// @notice Token amount as reported by a view module.
/// @dev `amount` is the raw on-chain value; `usdValue` and `mainTokenValue` are a
///      display convenience priced at the snapshot block. Earnings must never be
///      derived from the latter two: a past snapshot revalued at its own old
///      prices turns price P&L into "income", which is a bug we already shipped
///      once in period_earnings.
struct TokenAmount {
    address token;
    uint256 amount;
    uint8 decimals;
    string symbol;
    uint256 usdValue; // 8 decimals
    uint256 mainTokenValue;
    /// @dev false — no price source for this token on-chain, so usdValue and
    ///      mainTokenValue are zero and mean NOTHING. A zero price is otherwise
    ///      indistinguishable from a worthless asset, and the client must know
    ///      which of the two it is looking at before it fetches a price itself.
    bool priced;
}

/// @notice Incentive payout in a token foreign to the position.
/// @dev `onchain == false` means the claimable amount lives in a merkle tree or
///      an API (Merkl, Incentra, StakeDAO rewards, Compound rewards). In that
///      case `amount` is zero and that zero is NOT authoritative — it is a
///      marker that says "ask the service", not "there is nothing".
struct RewardAmount {
    TokenAmount amount;
    bool onchain;
}

/// @dev Reward tokens are the common case for `priced == false`: AERO, CAKE and
///      friends often sit outside the strategy's basket entirely, because the
///      strategy sells them rather than holds them.

/// @notice One entry of the reader's folded balance, addressed by basket index.
struct IndexedBalance {
    uint8 tokenIndex;
    address token;
    int256 amount; // signed: debt arrives negative
}

/// @notice Risk metrics. Only lending-style protocols fill these.
struct HealthInfo {
    bool present; // false — the protocol has no such notion
    uint256 healthFactor; // 1e18 == 1.0
    uint256 ltv;
    uint256 liquidationThreshold;
}

/// @notice A single position as seen by a module.
/// @dev Solidity has no discriminated unions, so protocol specifics travel in
///      `extra` as abi-encoded bytes and the decoding schema is selected by
///      `kind`. That keeps this struct — and therefore the whole registry —
///      unchanged when a new protocol is added.
struct ProtocolPosition {
    bytes32 kind; // "cl", "lp", "aave", "comet", ...
    uint8 slot; // contract_index in the Protector
    bytes readerData; // raw slot payload, for debugging
    TokenAmount[] supplied; // principal
    TokenAmount[] borrowed; // debt
    TokenAmount[] accrued; // earned in the position's OWN tokens, not yet taken
    RewardAmount[] rewards; // emissions in foreign tokens
    HealthInfo health;
    bytes extra;
}

/// @notice One module's contribution to a snapshot.
struct ProtocolModuleResult {
    bytes32 protocolKey;
    address module;
    uint8 readerIndex;
    /// @dev false is normal: this Protector simply does not use the protocol.
    ///      It must not be reported as an error, otherwise every strategy would
    ///      light up with a dozen false failures.
    bool readerFound;
    bool ok;
    /// @dev Filled when ok == false — and also, with ok == true, as a note that
    ///      the answer is partial: a reader that would not give up an address,
    ///      or a slot pointing at a position that no longer exists. Empty
    ///      positions with a note mean "could not look", not "nothing there".
    string error;
    ProtocolPosition[] positions;
    /// @dev The module computes the position in full, the reader returns its
    ///      folded per-index view, and the module compares them. Divergence
    ///      means the protocol moved under one of the two.
    bool matchesReader;
    /// @dev Filled ONLY when matchesReader == false: a bare false says nothing
    ///      about where the mismatch is. Difference is module minus reader.
    IndexedBalance[] readerMismatch;
}

/// @notice Full state of a strategy at one block.
struct ViewSnapshot {
    address protector;
    uint256 blockNumber;
    uint256 blockTimestamp;
    uint256 chainId;
    ProtocolModuleResult[] modules;
}

/// @notice Per-protocol state adapter, swappable by the viewer's owner.
/// @dev Deliberately separate from the protocol readers. A reader serves the
///      balance guards: it folds everything into per-index numbers because that
///      is all the Protector needs, and it is safety-critical and immutable in
///      practice. A module serves people: it explains the position, and it can
///      be replaced the moment a protocol changes, without touching the reader.
///
///      Modules MUST be stateless and view-only. Otherwise replacing a module
///      would change more than what is displayed.
interface IProtocolViewModule {
    /// @notice Registry key this module claims. Checked on registration so a
    ///         module cannot be installed under someone else's key.
    /// @dev `view`, not `pure`: a module whose key comes from the constructor —
    ///      the wrapped-LP one, so Balancer can be a second deployment — reads an
    ///      immutable here. Implementations that hardcode their key may still
    ///      declare `pure`; mutability can be narrowed by an override, not widened.
    function moduleKey() external view returns (bytes32);

    function moduleInfo()
        external
        pure
        returns (string memory name, string memory version);

    /// @notice Describes every position this protocol holds for `protector`.
    /// @dev Must not revert on a missing reader — return readerFound == false.
    /// @param includeEmpty When true, list every asset the strategy COULD hold in
    ///        this protocol, including the ones sitting at zero. The UI needs
    ///        that to offer a deposit; a dashboard does not, and paying for rows
    ///        of zeroes on every refresh is the wrong default. Hence a flag at
    ///        the call rather than two shapes of answer.
    /// @dev The Protector arrives as an address rather than as ProtectorV2: the
    ///      module knows nothing about its ABI and must not — ProtectorBridge
    ///      speaks for it. The selector is unchanged, `describe(address,bool)`
    ///      exactly as before: ProtectorV2 encoded to the same address, so an
    ///      already deployed viewer calls the new modules without a redeploy.
    /// @param bridge Which bridge to read through. Zero means the one baked into
    ///        the module at deployment — the current generation of Protector. A
    ///        client reading a strategy that runs an older one passes the bridge
    ///        built for it, and the module is neither rebuilt nor re-registered.
    ///        Only a bridge the maintainer registered on the router may be named;
    ///        anything else is refused with "Bridge not registered".
    function describe(
        address protector,
        bool includeEmpty,
        address bridge
    ) external view returns (ProtocolModuleResult memory);
}
