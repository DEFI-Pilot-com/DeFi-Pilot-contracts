# Accepted security findings

This file tracks audit findings that are known to the team and accepted as part of the protocol design, deployment process, or operational model. It intentionally does not list dismissed findings that should not be mentioned in public audit notes.

The monitoring and transaction-submission controls below are requirements for the off-chain services that operate a strategy.

## ProtectorV2

### Trust assumptions

Location: the whole system; see "Roles and their powers" for the roles.

The current Protector model fully trusts its four roles: the pilot, the platform, the maintenance admin and the aux registry admin. None of them acts against the holders or takes funds for its own needs, and none of them discloses its private keys. This is an assumption of the model, not a property enforced by the bytecode.

Consequences:

- Reader permissions, the balance guard (`ACTION_BALANCE_DELTA_LIMIT`, `ACTION_BALANCE_ROUNDING_LIMIT`, `ACCUMULATED_DECREASE_LIMIT`), the 1.05 health-factor buffer of the lending readers and the action lock protect against mistakes, faulty integrations and misbehaving external protocols. They are not a boundary against a malicious or compromised role, and holders must not rely on them as such.
- A finding whose only precondition is that a role acts maliciously or that its key is compromised is accepted under this assumption. Such findings are recorded briefly below, so that the behaviour is known, and each one refers back to this section.
- Findings that do not depend on the honesty of the roles are accepted on their own grounds: actions of third parties, failures of oracles and external protocols, honest mistakes of the operators, and the design of the contract.
- Monitoring that detects mistakes and external failures is kept. Monitoring whose only purpose was to detect a malicious role is not a condition of acceptance.

Losing a key is not covered by this assumption: a lost or unavailable key is handled by role replacement, see "Pilot and platform are replaced through stored candidates".

### Roles and their powers

Location: `src/ProtectorV2.sol` (`ProtectorStorage`, `ProtectorExtension`, `ProtectorV2`), `src/protocolReaders/maintenanceReaderProd.sol`, and `src/protocolReaders/AuxRateReader.sol`.

The system has four roles. Two of them, pilot and platform, belong to each Protector. The other two, the maintenance admin and the aux registry admin, belong to optional readers and are not strategy roles. All four are trusted, see "Trust assumptions".

| Role | Holder | Scope |
| --- | --- | --- |
| Pilot | operational address of the strategy manager | one Protector |
| Platform | dedicated 2-of-3 multisig | one Protector |
| Maintenance admin | beneficiary of the Protector: the client's own 2-of-3 multisig, or the aux registry admin; never the pilot or the platform | every Protector that includes the maintenance reader |
| Aux registry admin | dedicated 2-of-3 multisig of the company founders, unrelated to any strategy; never the pilot or the platform | every Protector that references the registry |

#### Protector: pilot and platform

Pilot and platform are symmetric. When an operation requires confirmation, the confirmation must be a signature of the other role (`_confirmer`, `_signedByConfirmer`).

| Operation | Initiated by | Confirmed by | Code |
| --- | --- | --- | --- |
| Normal strategy actions, within `ACTION_BALANCE_DELTA_LIMIT` and `ACCUMULATED_DECREASE_LIMIT` | pilot or platform | not required | `performMultipleActions` without signature |
| Depositing for a user; tokens are pulled from the user's address under the user's own approval | pilot or platform | not required | `increaseUserLiquidity` |
| Depositing into a Protector that holds assets but has no LP supply | pilot or platform | the other role | `increaseUserLiquidity` |
| Exiting a user; proceeds are always paid to the user's own address | pilot or platform | not required | `decreaseUserLiquidity` |
| Charging regular HWM fees, at most once per `REGULAR_HWM_FEE_COOLDOWN` per user | pilot or platform | not required | `chargeRegularHWMFees` |
| Emergency actions, with balance checks and accumulated decrease accounting skipped | pilot or platform | the other role | `performMultipleActions` with signature |
| Cross-chain transfer of TVL and user state via CCTP, only while the Protector is frozen | pilot or platform | the other role | `initForCCTPTransfer`, `transferTVLViaCCTPv2AndClearData` |
| Freezing the Protector | pilot or platform | not required | `toggleActiveState` |
| Activating a Protector that has no LP supply | pilot or platform | not required | `toggleActiveState` |
| Reactivating a Protector that has LP supply | pilot or platform | the other role | `toggleActiveState` |
| Whitelist changes | pilot or platform | the other role | `toggleWhitelisted` |
| Registering a candidate to replace the caller | pilot or platform | not required | `setReplacementHash` |
| Replacing the platform address | pilot | the platform's stored candidate, no signature | `replaceCounterpart` |
| Replacing the pilot address | platform | the pilot's stored candidate, no signature | `replaceCounterpart` |
| Lifting the action lock | the counterpart of the sender of the last batch | not required | `liftActionLock` |

The contract does not check that a user asked to exit. A user's own path is `requestUserLiquidityDecrease`. A full exit can execute at once with the action lock off and a gap from local main-token balance to NAV between zero and `EXIT_FEE / FEE_SCALE` of NAV, inclusive. Requests outside those conditions emit `DecreaseRequested` for pilot or platform execution. Depositing, exiting a user and charging HWM fees are closed during the action lock, see "Entry, exit and HWM charges are locked after every action batch". All exit paths revert while the Protector is frozen.

Most confirmation signatures are bound to the chain, the Protector address and a nonce (`_verifyConfirmerWithNonce`). `initForCCTPTransfer` builds its own digest in `_cctpInitDigest` with the same chain, address and nonce binding. One signature has no nonce: the CCTP transfer signature (`transferTVLViaCCTPv2AndClearData`) is bound to the Protector address, the destination domain, the fee cap and a deadline, but not to the chain, so it is valid on every chain where the Protector has the same address, until the deadline. Address replacement uses no signature.

Address replacement is designed for recovery from a lost or unavailable key. Each holder registers a backup address as a candidate in advance, and if its key is lost, the other role puts that candidate into the role. The details are in "Pilot and platform are replaced through stored candidates".

Freezing is unilateral by design: either role can stop the Protector on its own if it detects a problem. Reactivating a Protector that has users needs both roles.

#### Maintenance reader: maintenance admin

The maintenance admin edits the maintenance reader's permission tables. It decides which calls, by selector or by exact calldata, the Protector may execute through this reader, and which action type, callee and approval receiver apply to each (`changeDataBySelector`, `changeDataByCalldata`). Nobody confirms these changes, but an entry takes effect for a Protector only after an emergency batch commits its hash in `reader_data`, see "Production maintenance reader is an emergency escape hatch".

The admin approves a call but cannot execute it. Maintenance calls can run only through the emergency path: in normal mode the reader's canary reverts the whole transaction. A maintenance action therefore needs three parties: the maintenance admin to allow it, and pilot and platform together to execute it. While the maintenance admin is also the pilot or the platform of a Protector, the reader refuses to authorise any action for that Protector (`maintainerIsNotPilotOrPlatform`, checked on every permission read). While any slot of this reader is active, every NAV read of the Protector reverts until an emergency batch deactivates it.

The maintenance admin is set once in the constructor. It is the Protector's beneficiary: either the client's own multisig or the aux registry admin.

#### Aux rate registry: aux registry admin

The aux registry admin manages the list of tokens outside the basket that Protectors may account for, and their prices. Nobody confirms its changes. Each change emits `AuxTokenConfigChanged`.

| Operation | Code | Effect |
| --- | --- | --- |
| Listing a token | `addAuxToken` | the token becomes available for Protectors to activate |
| Replacing a token's price feeds | `setAuxTokenFeeds` | the token's price changes, to any value within the bounds the same admin sets, for every Protector that activated it, with no per-Protector approval |
| Replacing a token's price bounds | `setAuxTokenBounds` | if the current price is outside the new bounds, every rate read of the token reverts, which halts NAV for every Protector that activated it |
| Disabling a token (removal) | `setAuxTokenEnabled` | new Protectors can no longer activate the token; Protectors that already activated it keep accounting for it and pricing it |

The registry is shared: a single change applies to every Protector that references it. `admin` is set once in the constructor and has no setter. This is intentional: the address of the role never changes, and the people behind it are replaced inside the multisig, which rotates its owners without changing its address.

The structure of the roles is part of the model: platform, maintenance admin and aux registry admin are held by multisigs, never by externally owned accounts; neither the maintenance admin nor the aux registry admin is ever the pilot or the platform of a Protector they affect; the signer sets of all multisigs are recorded in the deployment configuration.

### Pilot and platform are replaced through stored candidates

Location: `src/ProtectorV2.sol`, `replacement_hashes`, `setReplacementHash`, `replaceCounterpart`, and the constructor (`pilot_replacement_hash`, `platform_replacement_hash`).

A role is replaced in two steps. First, a candidate is stored for the holder: `keccak256(abi.encode(new_address, salt))`. The holder registers it with `setReplacementHash`, and that write is its consent. A candidate can also be set at deployment through `Config`; there the deployer writes it, so the holder has to check it before taking the role. Later, the counterpart calls `replaceCounterpart(new_address, salt)`: the platform replaces the pilot and the pilot replaces the platform. The hash must be registered as a candidate of the current holder of the replaced role, otherwise the call reverts with `E_63`; `new_address` must not be zero, the pilot or the platform (`E_59`). There is no path by which one role replaces the other without a candidate stored for the other.

This is intentional. No signature is checked when the replacement runs, so the replaced side cannot revoke its consent, a contract signer included. The previous design used a pre-signed signature, and a Safe pilot could invalidate it by changing its owners, threshold or fallback handler, and then pause the strategy for good. Neither call requires the Protector to be active, so a role can be replaced while the Protector is frozen.

The following consequences are accepted.

A candidate cannot be overwritten or deleted, and a used one stays in storage. While its holder keeps the role, the only way to retire a candidate is to replace that holder, because candidates are kept per holder address. A candidate key is kept with the same controls as a role key; its disclosure is excluded by "Trust assumptions".

Registration needs no signature, so the other side can register the same hash first, and the original call reverts with `E_73`. The squatted hash is then registered against the squatter, so the original holder can later put its own candidate into the squatter's role with `replaceCounterpart`. A role therefore never registers a hash it did not create, and the holder registers again with a new salt.

The counterpart chooses the candidate, so it can pick only from what the holder registered. The counterpart therefore gets `(new_address, salt)` from the holder when the candidate is registered and checks the hash against `replacement_hashes` off-chain before relying on it.

Candidates are stored separately on every Protector instance and every chain, so registration is repeated for each instance. A new holder has no candidates until it registers them, and until then it cannot be replaced. The candidates of the replaced holder work against that address again if it ever holds the pilot or the platform role again, so a removed address is not given a role again unless its old candidates are acceptable. The replacement address must also differ from the maintainer of `maintenanceReaderProd`, because `maintainerIsNotPilotOrPlatform` would otherwise disable that reader.

The contract cannot tell that a candidate exists: there is no getter and no event for it, and off-chain code reads `replacement_hashes` with `eth_getStorageAt`. A holder without a candidate cannot be replaced. If that holder's key is lost, freezing is the only response, and reactivating a Protector with LP supply needs that same holder's signature, so user funds stay frozen. Storing and checking the pilot's and the platform's candidates is therefore an operational precondition for letting users in, and it is repeated right after every replacement.

### Entry, exit and HWM charges are locked after every action batch

Location: `src/ProtectorV2.sol`, `performMultipleActions`, `liftActionLock`, `onlyUnlocked`, `requestUserLiquidityDecrease`, and `ACTION_LOCK_SECONDS`.

NAV can be off for a while right after an action batch. Every `performMultipleActions` call therefore stores `block.timestamp + ACTION_LOCK_SECONDS` as the end of a lock, emergency and empty batches included. Until then `increaseUserLiquidity`, `decreaseUserLiquidity` and `chargeRegularHWMFees` revert with `E_26`, and `requestUserLiquidityDecrease` only emits `DecreaseRequested`. `initForCCTPTransfer` and `transferTVLViaCCTPv2AndClearData` are not locked, because they run only while the Protector is frozen.

`liftActionLock` clears the lock. Only the counterpart of the sender of the last batch may call it, otherwise it reverts with `E_72`, and it needs no signature. Before any batch the pilot may call it too, with no effect. Nobody can lift the lock of its own batch, but the right follows only the last batch: after a pilot batch and then a platform batch, the pilot can clear the whole lock. Lifting early exposes entries and exits to whatever made NAV unreliable; this is within the trust placed in the two roles together.

The following consequences are accepted.

The lock has one fixed length, and it does not check that NAV has settled. A valuation that stays wrong for longer than `ACTION_LOCK_SECONDS` is not covered. There is no getter for the length or for the end of the lock.

The constructor requires a positive `ACTION_LOCK_SECONDS` and sets no upper bound. The end of the lock is stored as `uint40(block.timestamp + ACTION_LOCK_SECONDS)`, so a value from `2^40 - block.timestamp` to `2^40 - 1` wraps the end into the past and turns the lock off: entries and exits stay open right after a batch, including an exit requested from inside a batch while NAV is inflated. In the same way, `REGULAR_HWM_FEE_COOLDOWN` or `ACCUMULATED_DECREASE_EXPIRY_SECONDS` near the `uint40` maximum make `chargeRegularHWMFees`, or every regular batch after the first, revert with a panic. This is accepted because Protectors are deployed through the platform interface, which sets these durations itself, and the deployment is checked by several roles; the pilot does not enter them by hand. A Protector deployed in any other way must have these three durations checked to be far below the `uint40` maximum.

Because every batch starts the lock, either role can keep the user's own exit path queued by sending batches more often than once per `ACTION_LOCK_SECONDS`. Using this against the users is excluded by "Trust assumptions". Batches sent for normal operation have the same effect, so a strategy operated continuously serves exits through `decreaseUserLiquidity`.

### Confirmed operations use state-bound signatures

Location: `src/ProtectorV2.sol`, `_verifyConfirmerWithNonce`, `_cctpInitDigest`.

Operations confirmed through `_verifyConfirmerWithNonce` (`toggleActiveState`, `toggleWhitelisted`, `increaseUserLiquidity`, emergency `performMultipleActions`) bind the signature to `block.chainid`, `address(this)`, the current `state`, and `keccak256(abi.encode(function selector, all decoded arguments except signature))`. `initForCCTPTransfer` binds the same chain, address and state, but hashes its arguments directly without a selector (`_cctpInitDigest`). Verification increments `state`, so a valid confirmation cannot be replayed after use or reused on another chain or Protector instance.

The signature is a separate proof and does not participate in the operation hash. Decoded arguments are re-encoded in full, so their inclusion does not depend on their position in incoming calldata or on the signature length. This supports variable-length ERC-1271 signatures without allowing an ignored signature suffix to carry unsigned actions.

For emergency batches, the immutable extension computes this hash through its pure `getActionsHash(bytes)` method called directly by the Protector. It decodes the full arguments and returns the same canonical hash; signature verification and nonce consumption remain in the Protector.

An invalid non-empty signature in `performMultipleActions` does not revert: the batch runs in regular mode and the nonce is consumed. Either role can therefore invalidate every outstanding confirmation of the other role while the Protector is active, which also serves as a way to revoke a confirmation given by mistake. Every state toggle also changes `state` and invalidates outstanding confirmations.

The earlier raw-calldata trimming scheme did not enforce that decoded actions were outside the excluded signature region. Its description here addressed length changes and replay, not that overlap, and must not be read as acceptance of unsigned actions. The source fix and signing compatibility requirements are recorded in the 2026-11-13 entry of `BREAKING_CHANGES.md`; existing deployments retain the old verifier.

### A broken valuation dependency halts NAV reads by design

Location: `src/protocolReaders/ProdReader1.sol` and `ProdReader2.sol`, `getTokenBalances` and every reader library they call; `src/ProtectorV2.sol`, `getMainTokenTotalBalance`, `_getMainTokenTotalBalanceWithTracking` and `requestUserLiquidityDecrease`.

Price reads and position valuations in the balance-reading path are not wrapped in `try`/`catch`. If a price oracle, a protocol resolver or a reader library reverts, the whole NAV computation reverts, and with it deposits, both user exit paths, fee charging and every non-emergency action. A known instance is the Pendle oracle: `pendleLibrary` calls `getPtToAssetRate`, or `getPtToSyRate` and `previewRedeem` when only the yield token is accounted, with a fixed 900-second TWAP duration, which reverts once the market's observation buffer no longer covers that window. A stale aux rate is the same class of failure.

This is intentional, and it must not be "fixed" by catching the revert and reporting the position as zero. A silent zero removes value from NAV without anyone noticing: exiting users would be paid less than their share, remaining holders would absorb the difference, and the loss would be indistinguishable from ordinary market movement. A revert is a signal. It stops all value movement at once, the team sees the failure immediately, and the two strategy roles recover the position through an emergency action, which skips the balance snapshots entirely. Availability is deliberately traded for the integrity of the accounting.

The exceptions are narrow. Some lookups in the balance path are wrapped in `try`/`catch`. They fall into five groups.

- NFT ownership lookups: `ownerOf` in `uniswapV3PoolLibrary`, `uniswapV4PoolLibrary`, `pancakeLibrary` and `aerodromeLibrary`, and `positions` in `aerodromeLibrary`. A failure reports the position as absent. These calls revert only for a burned token id, and a position can be burned only when it holds no liquidity and no fees, so absent is the correct answer. The position managers are immutable, so there is nothing else for these calls to fail on. Without the `try`, a `burn` action would revert, because the balance snapshot after it would read the burned id. The stake lookups are not wrapped: `userPositionInfos` in `pancakeLibrary`, and `stakedContains` and the pool's `gauge()` in `aerodromeLibrary` revert if they fail, so a staked position can not drop out of NAV this way.
- Curve meta registry reads in `convexDepositLibrary`, `stakeDAOVaultLibrary` and `CurveLpValuation`: pool resolution, coins and balances. A failure does not drop the position. The code falls back to the LP token as the pool, or to zero coins or balances, and the valuation then reverts: `CRV: no coins`, `CRV: coin count`, `CRV: pool balance`, `SDAO: pool`, or a raw revert from `get_virtual_price` on an address that is not a pool. Stake DAO reports an asset with no Curve pool as itself only when that asset is accounted. `get_lp_token` in `CurveLpValuation.lpToken`, called from `CurveLibrary.getLpPosition`, falls back to the pool address as the LP token; this is correct for pools that are their own LP token. For a pool with a separate LP token the fallback would make the valuation revert rather than report zero; the pools of the allow-list were checked and none of them hits the fallback, and a pool that does is cleaned up through an emergency action.
- `get_underlying_coins` in `CurveLpValuation`, for a stableswap pool without `stored_rates`, is a deliberate fallback. When it fails, the valuation uses `get_coins` instead. For a plain pool the coins are the same and the value is correct. For a lending or meta pool the coins are the wrapped ones, which are not accounted, and the position is reported as absent. The registry answers this call for every known pool type that was checked (factory plain, NG, old native, 2pool, 3pool, Aave lending), so it can fail only if the registry breaks while `get_coins` still works. This residual is accepted.
- Optional pool functions in `CurveLpValuation`: `gamma()` tells a cryptoswap pool from a stableswap pool, and `stored_rates()` gives coin rates. A pool without `stored_rates` is valued at par rates by design. When the rate source of a pool that has `stored_rates` fails, `get_virtual_price` reverts first, because it is read without `try` before the rates.
- Convex reward hook reads on sidechains in `convexRewardsLibrary`: `poolRewardLength`, and `rewardToken` and `earned` of each hook entry. A failure counts as no reward from the hook or from that entry, because the claim swallows the same failures and pays nothing for them. The difference is accepted: it is limited to pending hook rewards, not principal, and an entry whose `rewardToken` or `earned` fails while its `getReward` works is reported as 0 until it is claimed. The opposite case, an entry whose `earned` works and whose `getReward` reverts, is reported and never paid. An entry without code makes the whole hook count as zero, and a repeated entry counts once. `try` does not catch an answer that cannot be decoded, so it reverts, and `poolRewardList` is not wrapped. The same hook reads run for Stake DAO sidecars on sidechains, through `ConvexRewardsLibrary.getSidechainRewardBalance`.

Besides `try`, some reads use a low-level `staticcall` whose failure is handled: `_getPoolInfo` in `convexDepositLibrary` returns zeros and the caller then reverts with `CVX: pool info`; `CurveGaugeRewards` probes two `period_timestamp` ABIs and `inflation_params()`, and falls back to the other ABI, which is read without `try`. None of them yields a silent zero.

No price read is protected this way. Apart from the cases named above, no failed amount read turns into a silent zero.

A position can still be reported as absent without a failed read, when it depends on a token that is not accounted. A Curve, Uniswap V3, Uniswap V4, Pancake or Aerodrome position whose coin or pair token is neither a basket token nor an active aux token is not reported at all. In `gmxLibrary`, GM, pending deposits and pending withdrawals of a market are valued at zero when a market token has no price at all or when the conservative GM price is not positive, see "GMX positions are valued at zero while the GM price is not available"; a stale price reverts. Deactivating an aux index that such a position depends on is therefore a NAV decrease: a regular batch rejects it with `E_55`, an emergency batch does not check it, see "An emergency action may leave the NAV incomplete, including dropping a debt or a collateral".

This supersedes the earlier justification in this file, which accepted the behaviour on the grounds that audited readers and verified feeds "are not expected to revert". They can revert, the code does not defend against it, and that is the intended behaviour.

Accepting this carries two operational conditions. First, the emergency recovery path must be exercised and documented, because the acceptance rests on it entirely; the owner confirmed on 2026-11-27 that it has been exercised and verified. Second, every new external call added to the balance-reading path widens the set of failures that can halt the protector, and must therefore be added knowingly and named as such in the change description.

Such changes were made on 2026-10-23 and 2026-11-19, and `BREAKING_CHANGES.md` lists their calls. On 2026-10-23 `pancakeLibrary` added 10 calls for a staked position, to the farm, CAKE, the pool and the LMPool; if any of them fails, NAV reverts. `convexRewardsLibrary` added 22 calls on sidechains when the pool has reward slots and the Protector has a stake, to the reward pool, the booster, the Curve gauge, the gauge factory, CRV, the reward hook and its entries; if any of them fails, NAV reverts, except for the hook reads named above. On 2026-11-19 `StakeDAORewardsLibrary` added the protocol controller, strategy, locker, allocator, sidecar and Curve gauge projection calls (`CurveGaugeRewards`), and `convexRewardsLibrary` added the `pid()` and `token()` reads of L1 stash wrappers. A required read failure still reverts NAV. Inconsistent pending totals revert with `SDAO: pending` or `SDAO: credits`. All of them change only the reported rewards, so a failure can halt the Protector over a small part of its value. Recovery is the same emergency path. The readers must be redeployed for these changes to apply.

Since 2026-12-01, the Ethereum Stake DAO locker gauge projection adds CRV only up to the earlier of the controller's gauge and total checkpoints, capped at the current block time. It keeps the stored gauge integral and counts zero emissions after that limit. Pending CRV can therefore be understated until the controller is checkpointed. This replaces the `SDAO: gauge weights` revert.

### Direct full self-exit is a best-effort shortcut

Location: `src/ProtectorV2.sol`, `requestUserLiquidityDecrease`.

A user can complete a full withdrawal directly when the Protector is active, the action lock is off, and NAV exceeds the local main-token balance by at most `EXIT_FEE / FEE_SCALE` of NAV. The gap can be zero. Requests outside these conditions emit `DecreaseRequested` for pilot or platform execution. A frozen Protector reverts with `E_01`. While no lock is on, a NAV read that reverts makes the whole call revert, a partial request included.

This addresses the reported F-1 dust/ETH self-exit observation. A donation can still move the gap above the tolerance, especially when NAV is small. A zero exit fee sets the tolerance to zero. The payout uses the full oracle-valued NAV, and `E_32` still applies if the payout exceeds the local main-token balance. This can occur when the platform is exempt from the exit fee or the LP fee rounds down. Normal exits are processed by the pilot or platform, and the operational flow can use EIP-7702 delegated batching to process queued withdrawals while skipping requests that cannot be completed in a given pass.

### User withdrawal request intentionally has no reentrancy guard

Location: `src/ProtectorV2.sol`, `requestUserLiquidityDecrease` and `_decreaseUserLiquidity`.

`requestUserLiquidityDecrease` is not marked `nonReentrant`. The direct-exit path burns the user's LP before `MAIN_TOKEN.safeTransfer`, so a reentrant call by the same user reverts with `E_30`. It is not full checks-effects-interactions: the HWM update and the exit-fee mint to the platform run after the transfer, so during a transfer hook the LP supply excludes the pending exit fee, and a reentrant direct exit by another holder would be priced slightly high.

This is accepted only because main tokens never have transfer hooks: production strategies use main tokens such as WETH or USDC. A main token with sender or receiver hooks is unsupported, see "Only standard ERC-20 tokens are supported". Adding a reentrancy guard would be a defense-in-depth hardening, not a required fix for the current deployment model.

### Chainlink feed validation uses price and heartbeat checks

Location: `src/ProtectorV2.sol`, `_getCachedPrice` and `performMultipleActions`; `src/protocolReaders/AuxRateReader.sol`; `src/protocolReaders/gmxLibrary.sol`.

The contract requires positive feed prices (`E_60`) and a price younger than the configured heartbeat (`E_61`). ProtectorV2 reads each basket feed once per transaction and pins it in transient storage; readers such as `gmxLibrary` and `AuxRateReader` read feeds themselves, with the same two checks. Round completeness and sanity bounds are not checked for basket tokens. Aux tokens priced through `AuxRateReader` are additionally bounded by the registry's `min_rate` and `max_rate`. The L2 sequencer feed, when configured, is checked only at the start of a regular `performMultipleActions` (`E_51`), without a grace period; entries, exits and regular HWM charges do not check it, so after an L2 outage they can run at a price that is fresh by heartbeat but behind the market.

This is accepted because the deployed feeds are manually curated for each strategy, and the current checks are considered sufficient for the intended official Chainlink feed set. By the owner's decision of 2026-10-26, the behaviour during an L2 sequencer outage stays as it is: entries, exits and HWM charges are not stopped additionally.

### Pendle TWAP lag is managed by operators

Location: `src/protocolReaders/pendleLibrary.sol`, `addTokenBalances`; `src/ProtectorV2.sol`, entry, exit and HWM paths.

PT is valued at the 15-minute TWAP in every balance calculation, including entry, exit, HWM and batch checks. This replaces the July 23 decision to retain immediate sensitivity to a lower spot through `min(spot, TWAP)`. The owner accepts a single valuation and moves the response to spot/TWAP divergence to the operators. Entries and exits are executed manually by the pilot or the platform. Before an entry or exit request is approved and before a regular HWM charge, the operators' tooling checks the spot/TWAP divergence of the Pendle markets, and runs a similar check for the Curve pools, against a threshold set off-chain, independently of the on-chain action limits, and warns the pilot when the divergence is exceeded.

After a spot fall, TWAP may remain higher. An exit executed against that higher NAV overpays the exiting holder at the expense of the remaining holders, and regular HWM charges and HWM crystallised on exit can use a value above what is currently realisable. The balance limits of protocol actions do not prevent this. The operators suspend entries, exits and regular HWM charges when the divergence is rejected by the monitoring rule; using the lag for their own benefit is excluded by "Trust assumptions".

For each active market with a nonzero PT balance, compare spot and 15-minute TWAP in the same block. Use `getPtToAssetRate` with periods of 0 and 900 seconds for the asset path, or use `getPtToSyRate` with the same periods and the same `previewRedeem` conversion for the yield-token path. Check divergence in both directions before, after and between strategy PT sales. Record the Protector, market, PT balance, both rates and block number. Report failed reads explicitly.

Both roles suspend entries, exits and regular HWM charges when the divergence meets the owner's rejection criterion. Recheck the observation before submitting any of these calls, including after the action lock expires. Monitor executed entries, exits and HWM fees by either role, including fees charged on exit. For alerts, record the submitting role, recipient, Protector, market, transaction hash and block number.

The suspension is an operational policy, not an on-chain block, and monitoring can miss an operation or react after it is included.

A direct user request still executes only for a full LP exit, while active and unlocked, when local main-token balance equals computed NAV. This is a numeric condition, not an explicit ban whenever PT is held; rounding or offsetting positions must not be assumed away. If the active request passes its input and LP checks but does not qualify for direct execution, it is queued for an operator. A frozen Protector still reverts with `E_01`. Outside the action lock, a failure in the NAV read reverts the request rather than queueing it; during the lock NAV is not read and the request is queued.

TWAP damps a one-block change in the market's implied rate, but it still uses current SY/PY indexes and SY conversion quotes. Sustained manipulation or a temporarily elevated TWAP remains a risk. Unlike `min(spot, TWAP)`, TWAP alone does not fall back to the lower spot when spot returns after an upward distortion. The cost and duration needed to distort it are market-dependent, not a guaranteed requirement to hold a price for the entire window. Oracle failures still revert and Pendle minimum-output checks from TWAP remain in place.

### Constructor parameter bounds are checked during deployment operations

Location: `src/ProtectorV2.sol`, constructor.

Some configuration values, including fee bounds and role addresses, are not fully constrained on-chain. Not checked on-chain: fee rates and `HWM_FEE_PROPORTION` against `FEE_SCALE`, non-zero role addresses, balance and accumulated-decrease limits, `MAX_MT_TOTAL_TVL`, the declared `token_decimals` and `feed_decimals` of non-main basket tokens, and that the WETH feed is ETH/USD. A wrong decimals entry misprices that token in every NAV read. Incorrect values could create unusable or economically invalid deployments.

This is accepted because deployments are reviewed manually by the pilot and platform before use. Configuration validation is part of the deployment process rather than fully enforced in bytecode.

### Pilot and platform can manage strategy actions

Location: `src/ProtectorV2.sol`, `increaseUserLiquidity`, `decreaseUserLiquidity`, `performMultipleActions`.

The pilot or platform can execute strategy operations, including strategy entry, exit execution, and protocol actions within configured reader permissions and balance checks.

This is an intended feature. Pilot and platform are trusted operator roles with different responsibilities, not a multisig pair, see "Trust assumptions". The pilot is responsible for strategy execution, while the platform is responsible for automated actions. If needed, either role can temporarily cover the other role's operational actions.

### User entry and exit execution is controlled by the pilot or platform

Location: `src/ProtectorV2.sol`, `increaseUserLiquidity`, `decreaseUserLiquidity` and `_distributeFees`.

The `user` address and requested amount passed to the operator-facing entry and exit functions are not authenticated with a user signature or matched against an on-chain withdrawal request. Either the pilot or platform can initiate an entry for a user with an existing main-token approval, or execute an exit for any user and amount permitted by the function.

Funds and LP tokens are transferred from or to the supplied user address, but entry and exit fees are minted to the operators: the entry fee is split between the pilot and the platform by `HWM_FEE_PROPORTION`, and the exit fee goes to the platform. Entry and exit do not start the action lock, so they can be repeated for the same user, and every round costs the user about `ENTRY_FEE + EXIT_FEE` of the amount, up to the user's remaining approval.

This is accepted because strategy entry and normal exit execution are intentionally initiated only by the trusted pilot or platform after validating the corresponding user instruction off-chain, and a role acting against a user is excluded by "Trust assumptions". The platform interface requests from the user an approval only for the amount being deposited, so an entry cannot pull more than the user chose to deposit, and the pilot and the platform execute an exit only on the user's request.

### Either strategy role can freeze the contract

Location: `src/ProtectorV2.sol`, `toggleActiveState`.

Either the pilot or the platform can freeze an active Protector without a confirmation signature from the other role. Reactivating a non-empty Protector requires confirmation from the counterpart role. While a Protector with LP supply is frozen, `performMultipleActions` reverts with `E_50`, emergency batches included, so recovery actions require reactivation by both roles.

This is an intended emergency-stop feature: either role must be able to stop strategy operations immediately when it detects a problem. A role whose key is lost can be replaced, also while the Protector is frozen, only if a candidate of that key's holder is stored, as described in "Pilot and platform are replaced through stored candidates".

### Only standard ERC-20 tokens are supported

Location: `src/ProtectorV2.sol` and the protocol readers in `src/protocolReaders/`.

The Protector and its readers assume every token behaves as a standard ERC-20. This covers the main token, basket tokens, aux tokens, and reward tokens that arrive at the Protector. Standard means four things. A transfer moves exactly the requested amount. A balance changes only through transfers. Nobody can spend the owner's tokens without an approval the owner granted. A transfer does not call the sender or the receiver.

Tokens that break this assumption are unsupported. Examples are fee-on-transfer tokens, rebasing tokens, tokens with transfer hooks such as ERC-777, and tokens with built-in approvals, such as a hardcoded infinite approval to Permit2 (the default in recent Solady ERC20, `_givePermit2InfiniteAllowance()`) or to the token's creator. With such a token the Protector's accounting can be wrong, a hook can reenter the direct exit, and a built-in approval lets a Permit2 spender move the token out past the balance guard.

This is accepted for two reasons. First, strategies use large official tokens, and none of the current ones behave this way. On 2026-09-25 all 95 token–network pairs in the strategy database on Ethereum, Arbitrum, Polygon, Base, and OP were checked: `allowance(random, Permit2)` is zero for every one. Second, the Protector cannot defend itself against every non-standard behaviour. A token is listed in a basket or in the aux registry only after it is confirmed to be a standard ERC-20.

### CCTP migration loops over all migrated users

Location: `src/ProtectorV2.sol`, `initForCCTPTransfer` and `transferTVLViaCCTPv2AndClearData`.

CCTP migration functions process the provided user list in a single transaction. A very large number of users with non-zero LP balances could exceed the per-transaction gas limit.

This is accepted because strategies are not expected to have a large number of LP holders. If a strategy ever has too many users to migrate safely in one transaction, that strategy should not be migrated with this flow. In practice, CCTP is primarily used to pull rewards from other networks, where there are usually zero LP users.

The destination-side initialization path is the limiting side because it writes HWM data and mints LP balances for each user. A fork measurement on Arbitrum with the real Circle `MessageTransmitter` gives the 30M execution-gas boundary at 414 non-zero users: 413 users cost about 29.91M gas, 414 users about 29.998M gas, and 415 users about 30.09M gas. Operationally, migrations should stay below that hard edge because 414 users leaves only about 2.4k gas of margin in the measured environment. The zero-user reward-pull flow is not affected by this limit.

### CCTP confirmation data is bound to current state

Location: `src/ProtectorV2.sol`, `handleReceiveFinalizedMessage` and `transferTVLViaCCTPv2AndClearData`.

CCTP receive data is stored under a key that includes the Protector's `state` at the moment the message is received, and is accepted only with finality threshold 2000 or higher. If a state-changing or nonce-incrementing operation is executed between `handleReceiveFinalizedMessage` and `transferTVLViaCCTPv2AndClearData`, the stored confirmation is no longer reachable by the transfer path and the migration transfer reverts, unless the transferred LP total is zero.

A confirmation message does not expire. An attested message relayed later is stored under the state current at relay time, and the last relayed message overwrites the previous one, so repeating `initForCCTPTransfer` does not revoke the hash of an earlier initialisation whose message is still undelivered. The stored hash must still match the source's LP and HWM data, and the transfer needs the other role's signature.

This is accepted as an operational footgun, not an unprivileged attack. CCTP migration is a controlled operator flow and should not be interleaved with unrelated confirmed operations. CCTP receive confirmations are accepted only from the canonical Circle message transmitter with the expected same-address sender on the source chain. The zero-LP path intentionally bypasses LP/HWM confirmation for incentive collection because no user balances are migrated, and the transfer still requires pilot/platform authorization plus a confirmation signature from the other role. That signature is bound to the destination, the Protector address, `max_fee` and `deadline` only, not to a nonce.

For both LP migration and incentive collection, `transferTVLViaCCTPv2AndClearData` sends the full local USDC balance. It values the USDC in the main token and allows a NAV gap from zero through `EXIT_FEE / FEE_SCALE` of NAV. A gap outside this range reverts with `E_91`. Other assets and positions stay on the source. After LP migration the destination share value reflects the assets received there.

### CCTP destination-side setup is confirmed and covers the whole LP supply

Location: `src/ProtectorV2.sol`, `initForCCTPTransfer`.

The destination side of a CCTP migration sets LP balances and rewrites `hwm_registry` for the supplied user list. It requires a confirmation signature from the other strategy role over `_cctpInitDigest`, which includes `block.chainid`, the destination Protector address, its current `state`, `source`, and the full `users`, `lps` and `hwms` arrays. The call advances the nonce. This signature is separate from the migration hash sent to the source chain and from the signature required to send the source TVL.

After setting the listed balances, `initForCCTPTransfer` requires the destination LP total supply to equal the sum of `lps`, otherwise it reverts with `E_83` before sending the confirmation message. Users are strictly sorted without duplicates, so this excludes any positive LP balance outside the signed list. A failed call rolls back all LP, HWM and nonce changes.

Initialization can be repeated with a fresh signature; an earlier undelivered confirmation is not revoked, see "CCTP confirmation data is bound to current state". Any previous destination holder who is no longer part of the migration must be included with `lps[i] == 0` to burn the old LP. Use the same ordered list on the source, including those zero-balance entries, with matching HWM data. The source side separately checks the migration hash against its LP and HWM data and requires its LP supply to be zero after burning every listed balance.

### Synthetic-token filtering preserves token indexes

Location: `src/ProtectorV2.sol`, `getTokensInfo`; `src/protocolReaders/AuxRateReader.sol`, `getAuxTokensInfo`; `src/protocolReaders/libraries/BalanceAccumulator.sol`.

When `getTokensInfo(..., no_synthetic = true)` skips a synthetic token, it leaves the corresponding array slot as `address(0)` instead of compacting the token list. This preserves token indexes for readers that map balances back into Protector token indexes. `getAuxTokensInfo(false)` has the same zero holes for inactive and synthetic aux slots.

This is accepted because the lookup helpers (`findPriceSlot`, `priceSlot`) do not skip zero entries themselves, but every current caller rejects `address(0)` before the lookup (`_isAccountedToken`), maps native `address(0)` to the native wrapper first (`_resolveNative`), or drops zero-address entries in `reportBalance` and `addBalance`. Future readers must apply the same rule before calling the lookup helpers and must not treat a zero-address hole as a valid tracked token.

### Discount-factor and HWM accounting invariants are intentional

Location: `src/ProtectorV2.sol`, `_decreaseUserLiquidity`, `_chargeHWMFeeAndUpdateHWM`, `_distributeFees`, and `getDiscountFactor`.

Withdrawal accounting computes the discount factor before the HWM fee flow. The HWM fee flow burns fee LP and mints the same LP amount to the fee recipients, so total LP supply is preserved and the previously computed discount factor remains valid for the withdrawal.

The HWM update raises the user's HWM to current NAV before applying the withdrawal reduction, which prevents underflow under the intended accounting model. If the strategy is truly underwater and the discount factor is zero, the payout is zero because NAV is zero or negative. A negative NAV sends user requests to the queue. With zero NAV and an empty local main-token balance, the gap is zero.

An operator exit executed while NAV is temporarily understated or non-positive burns the user's LP for the understated payout, and the difference accrues to the remaining holders once NAV recovers. This is excluded operationally, see the operational conditions of "An emergency action may leave the NAV incomplete, including dropping a debt or a collateral".

### HWM fee crystallisation on exit is not bounded by the regular charging cooldown

Location: `src/ProtectorV2.sol`, `_decreaseUserLiquidity`, `_chargeHWMFeeAndUpdateHWM`, and `chargeRegularHWMFees`.

The `REGULAR_HWM_FEE_COOLDOWN` check exists in one place only, in `chargeRegularHWMFees`, which also advances `last_regular_update`. The exit path reaches the same `_chargeHWMFeeAndUpdateHWM` through `_decreaseUserLiquidity` without consulting that cooldown and without advancing the timestamp, and it charges the fee on the user's whole position rather than on the fraction being withdrawn, because `lp_amount_points` is not applied until after the fee call returns. An operator can therefore crystallise a user's high-water mark outside the regular schedule.

When the value of the holder's LP exceeds their HWM, the contract calculates the fee on the gain and records the position value before the fee as the new HWM. The fee is paid in LP, so the holder has fewer shares exposed to subsequent price changes.

Total fees depend on the timing of charges. An early charge can lower the total fee even when the LP price rises throughout, because subsequent gains accrue on fewer shares. A charge at an interim peak can also collect a fee on gains that are gone by the next scheduled charge. This dependence on timing is accepted.

The regular cooldown runs from the date the regular charge actually executes. Delaying a regular charge moves the next eligible date.

`_decreaseUserLiquidity` rejects `lp_amount_points == 0` with `E_31`. This does not guarantee that funds move: the withdrawn LP is `lp_balance * lp_amount_points / 1e18`, which rounds to zero whenever `lp_amount_points < 1e18 / lp_balance`. LP has the decimals of the main token, so for a 6-decimal main token `lp_amount_points = 1` withdraws nothing for any holder below 1e12 tokens. Such a call still crystallises the whole position, because the fee is computed from the full LP balance before `lp_amount_points` is applied.

This is accepted. The state is reachable only when a user queues a request with a tiny `lp_amount_points` through `requestUserLiquidityDecrease`, which accepts any non-zero share, and an operator executes it with `decreaseUserLiquidity`; the direct self-exit takes only 100%. Nobody gains from it: the fee is charged only on the gain above the user's HWM, which the next regular charge would collect anyway, so the call only moves the charge earlier, within the timing dependence accepted above. No LP or funds move, so the other holders are not affected.

Choosing the moment of a charge for the operator's benefit is excluded by "Trust assumptions"; the HWM fee pays the operator directly, since `_distributeFees` mints `HWM_FEE_PROPORTION` of it to the pilot.

One implementation detail is recorded here because it constrains a future change rather than the current code. `chargeRegularHWMFees` writes `last_regular_update` before it calls `_chargeHWMFeeAndUpdateHWM`, so the window is consumed whether or not a fee was actually taken. Under the current `onlyPilotOrPlatform` gate this is harmless, because only the fee recipient can burn its own window. It stops being harmless if charging is ever opened to anyone: a user could then call the function every period while NAV sits below the mark, consume the window with a zero charge, and never pay the fee at all. Moving that write under a "the fee was actually charged" condition is a precondition for opening the function, not an improvement on its own.

### Emergency actions intentionally bypass balance checks

Location: `src/ProtectorV2.sol`, `performMultipleActions`.

Normal strategy actions are checked against before and after balance snapshots, configured loss limits, and the accumulated decrease limit. When a relative delta or rounding check applies to a mixed balance change, it uses the larger of the tracked increase and decrease as its base. The difference must fit within either the relative limit or the rounding floor (`_deltaFloor`). A tracked decrease with no tracked increase is allowed only up to the rounding floor. A larger pure decrease reverts with `E_56`.

When one strategy role calls `performMultipleActions` with a valid confirmation signature from the other role, the batch skips balance checks and accumulated decrease accounting. Flash-loan callbacks in the batch also skip their initial snapshot and per-action balance checks. Reader validation and callback restrictions still apply. This lets the two roles recover positions when NAV cannot be calculated. The emergency mode also skips the sequencer check (`E_51`). It is not available while a Protector with LP supply is frozen (`E_50`), and it starts the action lock like any batch.

### An emergency action may leave the NAV incomplete, including dropping a debt or a collateral

Location: `src/ProtectorV2.sol`, `performMultipleActions` (emergency mode skips the balance snapshots), `_activateContractAndStoreReaderData` (slot removal); lending readers `aaveLibrary.sol`, `compoundCometLibrary.sol`, `eulerLendLibrary.sol`, `fluidVaultT1Library.sol`, `morphoMarketLibrary.sol`; `src/protocolReaders/AuxRateReader.sol` (aux slots).

An emergency action skips the balance checks entirely (see "Emergency actions intentionally bypass balance checks"). The reader calldata checks still apply, but nothing compares the NAV before and after. In particular, an emergency action may remove a reader slot or an aux slot while a position is still open in it. If the removed token is the collateral or the debt of a lending position, the position leaves the NAV in part or in full:

- Removing a debt token makes Aave, Comet and Euler stop reporting that debt. For a debt-only exposure to the removed token, the NAV rises by the debt amount. Any deposits in the same removed token also leave accounting. Morpho drops the whole market when a nonzero debt has an unaccounted loan token, removing its collateral and any loan-token supply as well as its debt; for a collateral-and-debt position, the NAV falls by the collateral net of the debt.
- Where collateral and debt are accounted independently, removing the collateral token drops the collateral from the NAV while the debt stays, so the NAV falls and may become negative. Fluid T1 instead drops the whole position if either nonzero leg has an unaccounted token. Removing a reader slot drops everything that slot reports.

This is used on purpose. Removing an aux slot is the standard way to recover a Protector whose NAV reads are blocked by a broken feed (see "A broken valuation dependency halts NAV reads by design"), and the operators may need to drop a collateral or a debt from tracking to do it.

This is accepted. An emergency action is sent by one strategy role and confirmed by the signature of the other, and the platform is a dedicated 2-of-3 multisig. The emergency path is a recovery tool of the two trusted roles together and may leave the NAV temporarily incomplete.

Operational conditions:

1. Before an emergency action that removes a slot with an open position, the signers check its effect on the NAV. The platform console must compute the NAV after the batch on the Protector itself and ask for separate consent when the batch changes slots and the NAV.
2. Where possible, the position is unwound in the same emergency batch before the slot is removed: the debt is repaid and the collateral is withdrawn while the slot is still active, so nothing leaves the NAV unaccounted.
3. If recovery returns assets outside the accounted set, the operators convert them into an accounted token so their value is included in the NAV. Until the NAV is complete again, the operators do not execute entries, operator exits or HWM charges for that Protector.

These are requirements for the operators and platform tooling, not checks enforced by ProtectorV2. The console implementation is outside the scope of this repository and is not verified here.

A debt can also leave the NAV through regular actions of the pilot alone: after the tokens of an empty lending position are removed from tracking, the pilot posts collateral from their own wallet and borrows, and the borrow checks the market and the position health, not whether the position's tokens are accounted (Morpho with an unaccounted loan token, Fluid T1 with a removed collateral aux slot). The borrowed tokens stay on the Protector and the collateral is the pilot's own. This is accepted (Low) under "Trust assumptions".

### GMX positions are valued at zero while the GM price is not available

Location: `src/protocolReaders/gmxLibrary.sol`, `_aggregateDepositsIntoBalances`, `_buildDepositCtx` and the GM balance and pending withdrawal valuation.

A pending GMX deposit is valued at the lower of the deposited tokens' value after the deposit and withdrawal fees and the value of the quoted GM output after the withdrawal fee. The GMX deposit quote already includes the deposit fee and price impact. GM is priced at the lower of the prices returned by the GMX Reader under the withdrawal and trader PnL caps.

A pending deposit, a pending withdrawal and the GM balance of the slot's market are valued at zero in either of the following cases.

- The strategy has no tracked price for the market's index, long, or short token. For example, the index token's aux slot was deactivated during emergency recovery.
- The selected GM price is not positive. The GMX Reader caps the counted trader profit, so the price is not negative; the reader treats a non-positive price as zero only defensively.

If a required price feed is stale or reverts, or a required GMX Reader call reverts, the NAV calculation reverts.

This is accepted. If a price was removed in an emergency, the incomplete NAV is covered by [An emergency action may leave the NAV incomplete, including dropping a debt or a collateral](#an-emergency-action-may-leave-the-nav-incomplete-including-dropping-a-debt-or-a-collateral): until the NAV is complete again, the operators do not execute entries, operator exits or HWM charges. A price can be missing only after an emergency batch: a GMX position cannot be opened with a market token that has no price, because the reader rejects the deposit (`_isPricedToken`, `E_41`), and a regular batch cannot remove the price later, because deactivating the aux slot lowers the NAV and is rejected with `E_55`. The funds are not lost: GM stays on the Protector's balance and pending requests stay with GMX; only their valuation is missing. For pending requests the understatement is temporary: the keeper executes the request or it is cancelled (after the request expiration, also through an emergency action) and the tokens come back. GM held on the balance would stay valued at zero until the price is restored. Under "Trust assumptions" this does not happen: when an emergency batch removes the price of a market token, the pilot and the platform unwind the positions that depend on it in the same recovery, so that no holder's balance is affected (see condition 2 of "An emergency action may leave the NAV incomplete, including dropping a debt or a collateral").

Operational condition: the off-chain monitor alerts when a GM market with a pending deposit or withdrawal of a Protector has a pool value at or below zero, and when a pending request of a Protector is valued at zero while its tokens are tracked.

### Reader checks limit but do not eliminate pilot trust

Location: `src/ProtectorV2.sol`, `performMultipleActions`, `ACTION_BALANCE_DELTA_LIMIT`, `ACCUMULATED_DECREASE_LIMIT`, and `ACCUMULATED_DECREASE_EXPIRY_SECONDS`.

Configured readers restrict which protocol calls are allowed and Protector enforces per-action and per-window loss limits for normal strategy operations. These checks reduce the damage from a bad action, but they do not make the pilot trustless, see "Trust assumptions".

Both limits are measured at the Protector's oracle prices, not at realisable value, and only inside the Protector's own transactions. Losses of nested flash-loan actions reach the accumulated counter only by the net result of the loan (see "Losses inside a flash-loan callback reach the accumulated decrease only by their net result"), and losses outside the Protector's transactions, such as a market-driven liquidation or the sale of tokens outside the accounted set, are not measured at all. Production configurations must set these limits conservatively.

### The accumulated decrease budget does not refill while the protector is in use

Location: `src/ProtectorV2.sol`, `performMultipleActions`, `accumulated_total_decrease`, and `ACCUMULATED_DECREASE_EXPIRY_SECONDS`.

Every non-emergency batch writes `last_decreased = block.timestamp`, including a batch that causes no decrease at all. The accumulated counter is carried into the next batch whenever `block.timestamp < last_decreased + ACCUMULATED_DECREASE_EXPIRY_SECONDS`, and is reset to zero otherwise. The period is therefore measured from the last activity of any kind, not from the last loss.

This is intentional. `ACCUMULATED_DECREASE_LIMIT` is meant to be a budget for a strategy under operation, not an allowance that is handed out again every period. A strategy that keeps transacting never reaches a fresh window. Clearing the counter requires both roles to stand the protector down completely for the full period.

The accepted cost is that legitimate decreases accumulate over the working life of an active strategy, and a strategy that has been operated continuously will eventually be stopped by `E_58` until it is idle for the full period. The emergency path stays available throughout, since emergency batches neither check the counter nor refresh the timer.

The decrease points of an action are computed as `delta * 1e18 / uint256(total_balance)`. A negative NAV after an action is cast to a huge number, so the action adds about zero to the counter, and a NAV of exactly zero reverts with a division panic instead of `E_58`. This is accepted: a negative NAV needs an effective loan-to-value above 99%, beyond the 98% maximum measured through the current readers on 2026-08-26, and under "Trust assumptions" the operators unwind the positions long before that.

### Tokens outside the accounted set are not protected from the pilot

Location: `src/protocolReaders/uniswapSwapLibrary.sol`, `aerodromeSwapLibrary.sol`, `pancakeSwapLibrary.sol`, `lifiLibrary.sol`; reward libraries `merklLibrary`, `convexRewardsLibrary`, `stakeDAORewardsLibrary`, `compoundRewardsLibrary`; `src/protocolReaders/libraries/BalanceAccumulator.sol`, `addBalance`.

A token is accounted only if it is in the basket or in an aux slot that is active on this Protector. Any other token is invisible to NAV and to both balance limits. In practice these are protocol rewards: they arrive when the pilot claims them, and they stay unaccounted until their aux slot is activated.

The swap gates check the recipient and the last token of the route (for Uniswap V4: the settle and take currencies and the absence of hooks), not the token being sold, the amount or the minimum output. A sale of an unaccounted token at a bad price is therefore not seen by the guard. Selling such tokens against the holders is excluded by "Trust assumptions"; a sale of an accounted token is measured by the guard.

Rewards that are not accounted are also missing from the NAV. Every reward token that has a price source is therefore listed in the aux registry, and the pilot activates its aux slot on the Protector before claiming it, so that the reward is accounted like any basket token. The value of rewards that cannot be listed because no price source exists, and of listed rewards between the claim and the activation of their slot, is accepted as small relative to the Protector's balance.

### Native value left in the callee can be taken by anyone

Location: `src/ProtectorV2.sol`, `_performAction` (`_callee.call{value: action.native_value}`); the readers of payable targets: EVC, Uniswap V3 / PancakeSwap / Slipstream position managers, Uniswap and Aerodrome Universal Routers, Uniswap V4 PositionManager, GMX ExchangeRouter, Pendle Router, Curve pools.

The pilot sets `native_value` of an action freely, and the readers do not see it: `getActionTypeBySelector` and `getActionTypeByCalldata` receive only the selector or the calldata. A payable target that does not spend all of it keeps the rest, and several of them let any caller take it in a separate transaction: `EVC.call` / `batch`, `refundETH` of the position managers, `SWEEP` of the routers and of PositionManager V4, `sendNativeToken` of the GMX router, a Pendle multicall. An honest mistake therefore leaves the remainder to whoever takes it first. In the Curve pools the remainder becomes a reserve shared by all LPs or stays in the pool.

The native coin is valued as the wrapped native token, so the value that leaves the Protector is measured by the balance guard like any other decrease: in a regular batch it is bounded by the action's balance rule and by `ACCUMULATED_DECREASE_LIMIT`. An emergency batch is not bounded by the guard; it requires the other strategy role's signature ("Emergency actions intentionally bypass balance checks"). Sending excess value on purpose is excluded by "Trust assumptions".

This is accepted. A check in the Protector that the callee's native balance does not grow was prototyped and works, but it needs moving the flash-loan callbacks to ProtectorExtension to fit the bytecode limit and is not adopted.

Operational conditions:

1. For a native Universal Router V4 swap, send `amountIn` and use a final ETH `SWEEP` in the same call to return the router's remaining ETH to the Protector. Use `SWEEP(address(0), Protector)` after a native PositionManager V4 operation. Send exactly the sum of `sendWnt` in a GMX multicall, `netTokenIn` in a native Pendle entry, and the ETH leg of a Curve native entry. Send no native value for other actions.
2. The off-chain monitor compares the native value of each Protector action with what the target spent and alerts on a remainder.

### Losses inside a flash-loan callback reach the accumulated decrease only by their net result

Location: `src/ProtectorV2.sol`, `performCallbackActions`, `performMultipleActions`, `_requireAllowedBalanceChange`.

In a regular batch, every nested action of a flash-loan callback is checked against its own balance rule, including `ACTION_BALANCE_DELTA_LIMIT`, but its decrease points are discarded. The accumulated decrease counter sees the flash loan as one outer action, measured from before the loan to after the whole callback. A loss in one nested action is therefore offset by a gain in another: a swap that loses 1 % followed by an action that gains 1 % adds 1 % to the counter in a regular batch and 0 % inside a flash loan.

The hidden loss is bounded by the measured gain that offsets it. That gain is measured at the Protector's oracle prices, so it can come from rewards entering the accounted set, and also from any swap or deposit that is favourable at the oracle price but not at the market price, for example a purchase of a token whose feed lags above the market within its deviation threshold or heartbeat. A loss of the same size inside the same loan is then not counted, and the NAV stays overstated until the feed updates. This is bounded per nested action by `ACTION_BALANCE_DELTA_LIMIT` and by the available oracle deviation, not by `ACCUMULATED_DECREASE_LIMIT`. The same netting happens inside one multi-step action, such as a LiFi route.

This is accepted. Pairing such a gain with a deliberate loss is excluded by "Trust assumptions". Adding nested points to the counter needs the loss in absolute units, because inside the loan the total balance includes the borrowed funds and would dilute the points, and it costs runtime bytecode that `ProtectorV2` does not have.

### Position health is managed by the pilot, and liquidation losses are outside the balance guard

**Updated by the owner's decision of 2026-11-11 (O-5).** The previous decision to omit an on-chain health buffer is superseded for the updated lending readers.

Aave V3, Compound III, Euler V2, Fluid T1 and Morpho Blue reject borrowing and collateral withdrawals with `E_41` when the projected liquidation health factor is below 1.05. The calculation uses the protocol's own liquidation oracle and threshold, including Aave eMode and Euler's liquidation mid-price. Repayment and collateral deposits remain possible even below 1.05; debt-free positions may withdraw all collateral. Fluid T1 uses gross debt including dust at the liquidation tick; combined repayment and withdrawal may remain below 1.05 if the liquidation tick does not worsen. Euler applies the check to the net effect of an EVC batch. Earn vaults and Fluid fTokens are unaffected.

This bounds direct borrowing and collateral withdrawal through the lending libraries and closes single-transaction leveraged self-liquidation (O-5). Swapping a transferable lending position token can bypass the buffer; see "The health-factor buffer can be bypassed by swapping a lending position token". The buffer is not a guarantee against liquidation after a real price movement or later interest accrual larger than the remaining margin. Liquidations occur outside the Protector's own transactions, so neither `ACTION_BALANCE_DELTA_LIMIT` nor `ACCUMULATED_DECREASE_LIMIT` measures the resulting loss.

Direct borrowing beyond the buffer through an explicit lending call requires a three-party recovery path: the maintainer commits the exact calldata in `maintenanceReaderProd`, and both operator roles authorize the emergency batch. Emergency mode alone does not bypass a regular reader's HF check. The batch activates the committed maintenance slot, performs the operation and disables that slot; NAV reads revert while it is active.

This residual risk is accepted under the following requirements:

1. Monitor every borrowing position's health factor using its protocol's liquidation oracle and threshold. Alert on every liquidation and whenever HF falls below 1.05, including after market movement or interest accrual.
2. Restore the position promptly by repaying or adding collateral through an ordinary batch. Either operator role can do this without an emergency signature. Further direct borrowing or collateral withdrawal that leaves HF below 1.05 is refused, except Fluid T1 combined repayment and withdrawal that does not worsen its liquidation tick.
3. Treat liquidation as an incident: check the preceding position changes and the price movement that caused it.
4. Before deploying each looping strategy, verify that its target LTV is at most `liquidationThreshold / 1.05`, with margin for rounding, execution and interest. At a 95% threshold this permits about 90.48% LTV and 10.5x theoretical loop leverage.

Losses from market-driven liquidations before monitoring reacts remain accepted.

### The health-factor buffer can be bypassed by swapping a lending position token

Location: `src/protocolReaders/aaveLibrary.sol`, `compoundCometLibrary.sol`, `eulerLendLibrary.sol` (the 1.05 health-factor check); `src/protocolReaders/permit2Library.sol` (approve is allowed for any token without calldata checks); `src/protocolReaders/uniswapSwapLibrary.sol`, `pancakeSwapLibrary.sol`, `aerodromeSwapLibrary.sol`, `lifiLibrary.sol` (only the output token of a swap is checked); `src/ProtectorV2.sol`, `_performAction` (approves any `approved_tokens` to the action's receiver).

The lending libraries refuse a borrow or a collateral withdrawal that leaves the liquidation health factor below 1.05 (see "Position health is managed by the pilot…"). The check runs only on direct calls to the lending protocol. In Aave V3, Compound III and Euler V2 the position itself is a transferable ERC-20 held by the Protector — the aToken, the Comet token, the EVault shares — and moving it changes the health factor without calling the lending library. A regular batch of two allowed actions does this:

```text
Permit2.approve(<position token>, UniversalRouter, amount, expiry)
UniversalRouter.execute(swap <position token> -> accounted token, recipient = Protector)
    approved_tokens = [<position token>]
```

Through `lifiLibrary` the same swap is a single action: the approval receiver is the LiFi diamond itself, so no Permit2 approval is needed.

The balance guard sees the value of the position move into an accounted token and treats the action as neutral, apart from the pool fee. What the protocol itself enforces on such a transfer sets the floor:

- Aave V3: an aToken transfer only requires HF ≥ 1 (`SupplyLogic.executeFinalizeTransfer` → `ValidationLogic.validateHFAndLtvzero`). On an Optimism fork a position at HF 1.167 that was refused a 0.7057 WETH withdrawal reached HF 1.002 by swapping the same amount of aWETH; after 15 days of interest a related address liquidated it for about 1.6% of the NAV. With a leveraged position the loss per liquidation round is larger, roughly proportional to the debt.
- Compound III: a `transferFrom` of the base token beyond the balance opens debt and only checks the borrow collateral factor, so HF can fall to about `min(liquidateCollateralFactor / borrowCollateralFactor)` of the collateral, 1.02–1.03 on the markets checked. A further price move of 2–3.5% is needed before liquidation.
- Euler V2: a share transfer only checks the borrow LTV, so HF can fall to `LTVLiquidation / LTVBorrow`, about 1.01–1.03. A collateral with zero borrow LTV can be sold entirely. Euler's liquidation discount equals `1 − HF`, so self-liquidation pays only when HF is well below 1.

Fluid T1 (the position is an NFT that only its owner can operate, and there is no debt or collateral ERC-20) and Morpho Blue (positions are not tokenised) are not affected.

This is accepted. Using the bypass to expose the position to liquidation is excluded by "Trust assumptions", and an honest operator does not sell a lending position token while the position has debt in the same protocol. Closing the path would require either blocking swaps of lending tokens, which normal strategies need, or a health-factor comparison before and after every action in the Protector, for which there is no bytecode room today. The 1.05 check in the lending libraries is kept: it bounds the direct borrow and withdrawal paths, including inside flash-loan callbacks, and closes the single-transaction leveraged self-liquidation (O-5).

Operational conditions:

1. The conditions of "Position health is managed by the pilot…" apply: monitor every borrowing position's protocol health factor and every liquidation, restore an unhealthy position by repaying or adding collateral, and treat a liquidation as an incident.
2. A swap or a Permit2 approval of an aToken, a Comet token or EVault shares while the Protector has a debt in the same protocol is a monitoring signal. Check debt and health factor before and after the transaction to include positions with newly opened debt. Record the protocol, position token, amount, spender or router, health factor, debt, transaction hash and block number.
3. Alert separately when HF below 1.05 is unexplained by market movement or interest accrual. Apply the recovery requirements above to any position below 1.05 and account for Fluid T1's permitted combined repayment and withdrawal when classifying the action.

### A gift into a slot's position can block normal slot removal

Location: `src/ProtectorV2.sol`, `_requireAllowedBalanceChange`, the `ALLOWED_WITHOUT_BALANCE_DECREASE_AND_NEGATIVE_BALANCE_CHANGE` branch (error `E_55`); `src/protocolReaders/gmxLibrary.sol`, valuation of GM tokens of an active slot.

Removing a protocol slot is allowed only when the NAV does not decrease at all. Anyone can transfer a protocol position token to the Protector: GM tokens of the slot's GMX market, an aux token, lending shares, Curve LP, Stake DAO vault shares, Pendle PT, a Uniswap V2 LP token. NFT positions are bound to a token id in `reader_data`, so a gifted NFT is not counted. While the slot is active, the reader counts the gift as part of the NAV. When the pilot removes the slot, the gift drops out of the NAV, the guard sees a decrease and rejects the action with `E_55`. Exiting "everything" in the same batch is often impossible: exits from LP, shares, PT and GM are given as exact amounts, and the GMX exit is two-step (request, then keeper execution), so a new gift can arrive between the steps. The cost of the gift is negligible: about 2·10⁻¹² $ of GM, 1–10 wei of lending shares, about 0.00001 $ of Curve LP, 0.001 ARB for aux.

This is accepted. A gift does not move value out of the Protector: it is counted in the NAV like any other balance, and the strategy keeps working with the slot active. The only consequence is that the slot can not be removed by a normal batch.

The one case with a wider effect is GMX. While a GMX slot is active, the reader values GM through the prices of all tokens of the market (index, long and short), including tokens the Protector does not hold, each with its own freshness check. If any of these feeds is stale, the valuation reverts, and with it the NAV, user exits, fee charging and every non-emergency action; a token with no price at all values GM at zero instead, see "GMX positions are valued at zero while the GM price is not available". This is the same class of failure as described in "A broken valuation dependency halts NAV reads by design": a stale feed already stops the whole Protector, by design, and the recovery is the same — the two strategy roles remove the slot or move the position through an emergency action, which skips the balance snapshots entirely.

For the same reason a dust threshold on slot removal is not introduced: the existing dust floor (`_deltaFloor`) is a few units of the main token, so an outsider would simply gift slightly more; a threshold large enough to make each gift costly would let a slot be removed together with a noticeable part of the NAV. The emergency path covers the case without widening the normal one.

Accepting this carries the same operational condition as the halted-NAV case: the emergency recovery path, including removal of a GMX slot with a non-zero GM balance, must be exercised and documented; the owner confirmed on 2026-11-27 that it has been exercised and verified.

### Some positions can be entered but left only through an emergency action

Location: `src/protocolReaders/pendleLibrary.sol` (market and PT purchase checks); `src/protocolReaders/libraries/CurveLpValuation.sol` (`isPoolValuable`, `_coinsAndRates`); `src/protocolReaders/convexDepositLibrary.sol`, `src/protocolReaders/stakeDAOVaultLibrary.sol` (deposit into wrappers); `src/protocolReaders/gmxLibrary.sol` (`_isPricedToken` on deposit, withdrawal payout).

A reader admits a position when it can value it, not when its regular exit pays tokens the Protector accounts for. These are different checks, and in some cases the position is valued in one token while the regular exit pays another one that is not accounted. Known cases:

- Pendle. A market is admitted when the SY asset or the yield token is accounted, but PT is sold before expiry and redeemed after it only into `SY.getTokensOut()`. Examples: PT sUSDai on Arbitrum is valued in USDai and pays out only sUSDai, which has no Chainlink feed; PT apyUSD on Ethereum is valued in apxUSD and pays out only apyUSD. The sale is rejected by the reader with `E_41`. A basket with USDe but without sUSDe makes the sUSDe markets behave the same way.
- Curve. Only the balanced `remove_liquidity` is allowed, and it pays every coin of the pool, while a stableswap pool without `stored_rates` is valued in the registry's underlying coins. A metapool pays its own coin and the LP token of its base pool, which is counted only while a Curve slot of the base pool is open. Old lending pools pay cTokens or yTokens. Some pools hold coins that can no longer be paid out: the Iron Bank pool (ib), saave (the Aave v2 sUSD reserve has no cash) and the sUSD pools on Optimism (sUSD transfers are disabled).
- Convex and Stake DAO. A withdrawal pays the Curve LP token, which is counted only by an open Curve slot of the same pool. The empty Curve slot can be closed while all LP sits in the wrapper; the withdrawal is then rejected with `E_56` until the slot is opened again.
- GMX. A GM withdrawal pays the long and the short token of the market, but a deposit only requires them to have a price, and a synthetic basket entry or aux token has a price while its balance is not read. The withdrawal request passes the balance check, the keeper pays out in its own transaction, and the payout in the synthetic token drops out of the NAV without a revert.

This is accepted. In every case the funds stay in the Protector's own balance or position and can be moved by the two strategy roles through an emergency action, which skips the balance checks. Rejecting such positions at entry would need a per-protocol exit check, and it would still not cover the cases where the exit stops working after entry because of the external protocol (empty cash reserves, withdrawal limits such as the Midas daily limit, pauses, retired tokens), which are a matter of trust in that protocol in any case.

Two operational conditions come with it. The pilot does not open positions without a regular exit on purpose, and the off-chain monitor simulates the regular exit of every open position and alerts when it fails. For GMX there is no revert to notice: the monitor alerts when a token outside the accounted set with a noticeable value appears in the Protector's balance, in particular after a GMX request is executed, and the token is recovered through an emergency action. Until it is recovered, the NAV is understated by its value.

### Curve cryptoswap valuation requires monitoring against pool balances

For each cryptoswap pool considered for admission or currently held by a Protector, regularly compare the following at the same block:

- The reader's valuation of the LP position.
- The value of its proportional share of pool balances using the same oracle prices, token decimals and aux rates as the Protector.
- The pool's `price_scale` values and the corresponding ratios of oracle prices to the price of the first pool coin.

Alert if the reader's valuation exceeds the proportional value of the balances. Distinguish rounding differences of a few base units from economically material differences. For existing positions, watch the discount relative to the value of contributed assets and alert as it approaches the entry limit.

Read the current allowlist through `CurveLibrary.getAllowedPools(chainId)`. Before admitting a new pool, simulate a regular entry batch at the intended size. The result depends on `price_scale` lag, deposit composition, fees and pool imbalance. Repeat the checks after changes to the allowlist. The current allowlist includes Ethereum TricryptoGHO and Arbitrum Tricrypto-crvUSD. Entries into either pool still face `ACTION_BALANCE_DELTA_LIMIT` and can revert with `E_56` if the valuation discount exceeds the applicable limit. Changes to the compiled allowlist require a library update.

### A heavily imbalanced Curve stableswap pool can halt the NAV

Location: `src/protocolReaders/libraries/CurveLpValuation.sol`, the `get_virtual_price` read in `addLpBalances` and the pool allow-list `allowedPools`; Curve stableswap pools, `get_D`.

Curve computes the stableswap invariant D iteratively and stops when two consecutive values differ by at most 1 (`get_D`, for example `CurveStableSwapNG.vy:1079-1125`). With an extreme imbalance the iteration can oscillate between two integers, and after 255 steps it reverts. An exchange computes D on the state before the swap, so the exchange itself succeeds and leaves the pool in this state. After that `get_virtual_price`, exchanges and deposits of the pool revert; only the balanced `remove_liquidity` still works. This was reproduced for every tested stableswap-ng configuration (A from 1 to 1e9, coins with 18/18 and 18/6 decimals).

The reader reads `get_virtual_price` without `try`, so while the Protector holds LP of such a pool, the NAV reverts, and with it deposits, user exits, fee charging and every non-emergency action.

Deliberately causing this is not economically viable. It gives the attacker no profit: no value leaves the Protector. The cost is set by the liquidity the attacker does not own: an attacker who first provides most of the pool's liquidity recovers its share through `remove_liquidity` and loses only what the other LPs receive, so the lost funds stay in the pool and accrue to its LPs, the Protector included. On a fork, a pool with 1 million dollars of third-party liquidity cost about 10 million dollars to put into this state. Admission is limited to the pools in `CurveLpValuation.allowedPools`; the smallest of them held about 0.1 million dollars of TVL on 2026-11-06, which puts the cost in the order of a million dollars for a temporary halt of one strategy. Whether an ordinary depeg can reach the same state was not tested.

This is accepted, in line with "A broken valuation dependency halts NAV reads by design". The position remains withdrawable through the balanced `remove_liquidity`, and the two strategy roles recover it through an emergency action, which skips the balance snapshots.

Accepting this carries an operational condition: the off-chain monitor alerts when `get_virtual_price` of a pool whose LP the Protector holds starts to revert.

### Curve pool data is read from the Curve meta registry, which is trusted

Location: `src/protocolReaders/libraries/CurveLpValuation.sol` (`_coins`, `_poolBalances`, `_coinsAndRates`, `lpToken`); `src/protocolReaders/convexDepositLibrary.sol` and `src/protocolReaders/stakeDAOVaultLibrary.sol` (`_resolveCurvePool`).

The Curve readers take the coins, balances and LP token of a pool, and for Convex and Stake DAO the pool behind an LP token, from the Curve meta registry on every NAV read. The meta registry forwards each query to registry handlers, and its admin can add or replace a handler in one transaction without a delay: a single externally owned account on Arbitrum, Optimism, Base, Polygon, BSC and Robinhood, and either of two externally owned accounts behind a proxy admin on Ethereum. A replaced handler can report any coins, balances or pool, and the valuation of Curve, Convex and Stake DAO positions, including positions already open, follows it: the NAV can be inflated, deflated, or made to revert.

This is accepted as trust in Curve, the same way the strategy trusts the contracts and the governance of every protocol it uses: a compromised or malicious operator of such a protocol can take the funds deposited into it regardless of how the Protector values them. The off-chain monitor alerts on `add_registry_handler` and `update_registry_handler` events of the meta registries in use, and the Protector is paused until the valuation is checked.

### Protocol approvals are scoped and cleared in the same transaction

Location: `src/ProtectorV2.sol`, `_performAction`; `src/protocolReaders/permit2Library.sol`.

ERC20 approvals are granted to the receiver returned by the configured reader and reset to zero right after the external call of the same action. The pilot or platform supplies the action data and chooses the approved tokens, but the effective callee and approval receiver come from the reader decision, not directly from the operator.

Permit2's internal allowances are not scoped: `Permit2.approve` is allowed with any token, spender, amount and expiration and persists across transactions. It can be spent only while the Protector's ERC20 allowance to Permit2 is set, that is inside an action whose receiver is Permit2, and the loss is bounded by that action's balance check.

This is accepted because normal approvals are constrained by audited reader logic and the remaining freedom is used by trusted operators, see "Trust assumptions".

### Some state changes intentionally do not emit events

Location: `src/ProtectorV2.sol`: whitelist changes, reader data changes, CCTP receive data, action batches including emergency batches and nonce consumption, flash-loan callback batches, `liftActionLock`, `setReplacementHash`, and the HWM registry written by `initForCCTPTransfer`; `src/protocolReaders/maintenanceReaderProd.sol`, `changeDataBySelector` and `changeDataByCalldata`.

Not every internal configuration or bookkeeping mutation emits a dedicated event. Emergency batches, maintenance operations and replacement candidates are therefore detected from transaction traces, not from events.

This is accepted to reduce contract bytecode size. The most important user-facing and accounting events are still emitted. The production maintenance reader is only used for emergency operations, which the team coordinates through the emergency process.

### Production maintenance reader is an emergency escape hatch

Location: `src/protocolReaders/maintenanceReaderProd.sol`, `src/ProtectorV2.sol`, `performMultipleActions`.

The production maintenance reader is intentionally able to map a contract index and selector, or exact calldata, to an arbitrary callee, approval receiver, and action type. Its purpose is to recover from unexpected production protocol changes, such as a supported protocol changing selectors, requiring a call to a new helper contract, or needing a one-off call to a new or old protocol address after the normal reader no longer recognizes the required action. A maintenance mapping can therefore authorize a broad or unusual action that would not be allowed by a normal protocol reader.

This is accepted as an operational three-party emergency mechanism. The maintainer first adds the required maintenance mapping. The pilot or platform then executes the action through `performMultipleActions` with an emergency signature from the other strategy role, causing Protector balance checks to be skipped for that emergency transaction. In this flow, the effective approval set is maintainer + pilot + platform. The Protector enforces emergency-only execution through the balance canary described below.

The maintainer cannot change what a signed batch executes. The batch first writes `keccak256(abi.encode(ActionType, callee, receiver))` of the checked entry into `reader_data` under the call's label with a `contract_index = 255` action. The reader returns an entry only if its hash matches that value. If the maintainer rewrites the entry after signing, the hash no longer matches and the whole batch reverts with `E_41`. The maintainer can still block an operation this way, as they already could by deleting the entry, but cannot redirect approvals or `native_value` to another address. This relies on two things:

- The `getTokenBalances` canary. It reverts balance snapshots taken while a maintenance flag is active, including snapshots inside regular flash-loan callbacks. Only an emergency batch signed by the other role can write the hash: in a regular batch the balance check right after the `contract_index = 255` action hits the canary, and inside a flash-loan callback that action is rejected with `E_69`.
- Direct registration of `maintenanceReaderProd` in the Protector. The reader reads `reader_data` at its own address, so behind a wrapper the comparison always fails. That fails safe but makes the reader unusable.

### Production maintenance roles must be three distinct addresses

Location: `src/protocolReaders/maintenanceReaderProd.sol`, constructor and `maintainerIsNotPilotOrPlatform`.

The production maintenance reader rejects action classification if the immutable maintainer address is also the current pilot or platform. This can make a bad role configuration unusable, but it is intentional: maintenance actions are meant to require three parties, not a two-address setup where one party can satisfy two roles.

This is accepted because role separation is part of the safety model for production maintenance. Deployments and later pilot/platform rotations must preserve the invariant that maintainer, pilot, and platform are distinct addresses.

### Exact calldata maintenance entries require a selector gate

Location: `src/protocolReaders/maintenanceReaderProd.sol`, `changeDataByCalldata`, and `src/ProtectorV2.sol`, `_performAction`.

Protector first asks the reader for an action decision by selector. It only asks for full calldata verification when the selector entry returns `CALLDATA_VERIFICATION_NEEDED`. Therefore, adding an exact calldata entry to `data_by_calldata` is intentionally a documented two-step admin operation: first configure the selector as `CALLDATA_VERIFICATION_NEEDED`, then configure the exact calldata entry with the final action type, callee, and approval receiver. The exact calldata is compared after relative amounts are substituted; in an emergency batch they resolve to zero, so the entry is written with explicit amounts.

This is accepted because production maintenance operations are performed by admins following operational documentation. The contract does not automatically create or overwrite the selector gate when an exact calldata entry is added.

### Production maintenance mappings are shared per reader instance

Location: `src/protocolReaders/maintenanceReaderProd.sol`, `data_by_selector` and `data_by_calldata`.

Production maintenance mappings are keyed by contract index and selector or calldata, not by Protector address. A rule can be used by a Protector only after that Protector's own signed emergency batch commits the rule's hash in `reader_data`, so sharing a reader does not let one Protector's rule run on another. Rewriting a shared rule for one Protector invalidates the commitment of any other Protector using it, which then reverts with `E_41`.

This is accepted because maintenance readers are operational emergency tools. When different Protector instances need different emergency permissions, admins deploy and connect separate maintenance reader instances.

### Production maintenance reader does not account external protocol balances

Location: `src/protocolReaders/maintenanceReaderProd.sol`, `getTokenBalances`.

The production maintenance reader always reverts from `getTokenBalances`. The Protector skips it when all its slots are inactive. While any slot is active, NAV reads and operations that depend on them revert, even after the action lock expires; only `requestUserLiquidityDecrease` during the action lock does not read NAV and queues the request.

This is accepted because production maintenance actions are intended to be executed through emergency flows for recovery, escape, or one-off remediation. They are not intended to create normal long-lived positions that rely on the maintenance reader for ongoing accounting.
