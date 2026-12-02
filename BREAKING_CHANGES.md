# Breaking changes

A simple log of breaking changes in Protector V2. Newest on top.

---

## 2026-12-01 — commit `TBD` (Stake DAO CRV projection stops at recorded gauge weights)

- On Ethereum, the Stake DAO locker gauge projection uses the stored integral and adds CRV only up to the earlier of the gauge and total weight checkpoints, capped at the current block time. CRV for the remaining time counts as zero. This replaces the `SDAO: gauge weights` revert from 2026-11-19.
- Deploy `StakeDAORewardsLibrary` and relink `ProdReader2` to apply the change.

---

## 2026-11-30 — commit `TBD` (CCTP migration tolerates a small NAV gap)

- `transferTVLViaCCTPv2AndClearData` sends the full local USDC balance when the gap between NAV and the value of that USDC is between zero and `EXIT_FEE / FEE_SCALE` of NAV, inclusive. Both values are measured in the main token. A gap outside the range reverts with `E_91`.
- Other assets stay on the source after LP migration. The destination's share value reflects the USDC received through CCTP.
- **Must be redeployed:** ProtectorV2 with its matching extension.

---

## 2026-11-30 — commit `TBD` (full self-exit tolerates a small NAV gap)

- After the action lock, a full `requestUserLiquidityDecrease` can execute immediately when the gap between NAV and the wallet's main-token balance is between zero and `EXIT_FEE / FEE_SCALE` of NAV, inclusive. A zero exit fee requires the balances to match.
- Integrators can receive `DecreaseCompleted` for a full request within the tolerance. The payout uses NAV, and `E_32` still checks the available main-token balance.
- **Must be redeployed:** ProtectorV2.

---

## 2026-11-27 — commit `TBD` (automatic reader batch QR)

- The terminal shows each reader batch QR automatically. Approve each transaction in Tangem. The next QR appears after the previous batch is confirmed.

---

## 2026-11-27 — commit `TBD` (WalletConnect reader batch size)

- Reader deployment calldata is capped at 38,500 bytes so the signed response fits the WalletConnect relay. On restart, the script repacks the remaining calls from the saved plan. Each reader follows its linked libraries.

---

## 2026-11-27 — commit `TBD` (reader batch recovery)

- Retry the original reader command after an interruption. The script resolves the saved transaction by hash and can retransmit its original signed bytes at the original nonce. Set `TANGEM_RETRY_REVERTED` to the reported hash to authorize a new attempt after a confirmed revert.

---

## 2026-11-27 — commit `TBD` (manual reader batch signing)

- Type `sign` in the terminal before each reader batch. Each batch opens a WalletConnect session labelled with the network and batch number and requires Tangem support for `eth_signTransaction`. The script checks the signed transaction and broadcasts it with the prepared nonce.

---

## 2026-11-27 — commit `TBD` (reader deployment batches)

- The pre-commit hook uses `make deploy-readers-if-needed`. Reader deployment transactions target Multicall3 and call the existing `CREATE2` factory for each contract. Approve each batch once in Tangem. For a partial deployment, reuse the same command, deployer and source version to resume the saved plan.

---

## 2026-11-26 — commit `TBD` (Protector deployment command)

- Removed the `make deploy-protector-v2` target. Run `./script/deploy-protector-v2.sh <network>` to deploy ProtectorV2 manually.

---

## 2026-11-26 — commit `TBD` (Tangem deployment signing)

- The reader and Protector deployment scripts now request transaction approval in Tangem through WalletConnect. Set `DEPLOYER_ADDRESS` and `WALLETCONNECT_PROJECT_ID` and install the locked Node dependencies in `script/tangem`.
- Deployment calls use the canonical `CREATE2` factory. The factory is the immediate constructor caller, and future contract addresses depend on the factory, salt, and init code. Protector role addresses still come from the deployment config.
- Deployment output files and the reader address registry are published after the relevant transactions succeed.

---

## 2026-11-25 — commit `TBD` (vault deployment examples)

- `DeployProtectorV2Enhanced` requires explicit, distinct `PILOT_ADDRESS` and `PLATFORM_ADDRESS` values. The deployment wrapper checks that the RPC chain matches the selected `NETWORK`.
- Deployment presets cover Ethereum, Arbitrum, Base, Optimism, Polygon, BSC, and Robinhood Chain. The BSC and Robinhood Chain presets disable CCTP migration. CCTP overrides apply to enabled presets, and the script verifies the resulting domain against the transmitter.
- Example limits are 100 main tokens of TVL, a 0.5% relative action delta, and a 1% accumulated loss budget. Set the basket, fees, limits, and reader permissions for the target strategy before deployment.

---

## 2026-11-23 — commit `TBD` (emergency flash-loan callbacks)

- Aave and Morpho flash loans in a signed emergency batch skip the callback's balance snapshot and per-action balance checks. Regular batches continue to run these checks.
- Relative amount slots in an emergency callback now resolve to zero, as they do in the outer emergency batch. Use explicit amounts in emergency flash-loan calldata.

---

## 2026-11-20 — commit `TBD` (aggregate Curve LP positions before valuation)

- ProdReader2 combines free Curve LP and LP held through active Convex and Stake DAO slots before valuing each pool once. Moving the same LP between these positions no longer changes NAV through separate rounding or spends the accumulated decrease budget.
- CurveLibrary and ConvexDepositLibrary replace `addTokenBalances` with `getLpPosition`. StakeDAOVaultLibrary returns its normal balance report and a separate LP position. Deploy these three libraries and a matching ProdReader2 together; their library ABI is incompatible with the previous reader. The external reader ABI, constructor, indexes, `reader_data`, Protector storage and balance limits are unchanged.
- The same physical balance-token position is counted once. Positions of the same LP token must agree on pool and meta registry; inconsistent positions revert. Aggregation is local to one ProdReader2 instance and does not combine positions reported by different readers. Rewards and non-Curve assets keep their existing accounting.
- The Curve valuation formula is unchanged. An already split position can have a slightly different NAV because the combined LP is rounded once. Directly connected reader addresses are immutable; this source change does not update deployed strategies. No deployment is part of this change.

---

## 2026-11-19 — commit `TBD` (Convex and Stake DAO rewards; Curve partial unstake rounding)

- Convex L1 reports the underlying token of canonical stash reward wrappers, so tracked extra rewards such as PYUSD count before claim.
- Stake DAO vault slots accept `claim(address[],address)` only when the receiver is the Protector. Pending vault extra rewards count even after all shares are withdrawn. Curve main rewards include the projected locker and active sidecar rewards, net of accountant fees and rewards already credited.
- Mainnet Curve reward projection requires gauge-controller weights checkpointed through the current week. If they are stale, NAV reverts with `SDAO: gauge weights`; anyone can call the canonical controller's `checkpoint_gauge(gauge)` before the strategy batch. The Stake DAO locker projection supports packed and separate mainnet inflation parameters and both child-gauge period ABIs. The inherited Convex sidecar gauge model still uses the older uint256 period ABI. Private upstream sidecar migration queues cannot be enumerated by a view reader; rewards held only in that queue remain outside the active-target projection, and inconsistent pending totals revert.
- Curve cryptoswap valuation uses full pool composition for distribution weights before rounding the LP share. Partial unstaking no longer introduces an artificial loss from separately valuing the free and staked LP balances. Invariant valuation and Protector balance limits are unchanged.
- Reader indexes, `reader_data`, constructor ABI and Protector storage are unchanged. Deploy new `ConvexRewardsLibrary`, `StakeDAOVaultLibrary`, `StakeDAORewardsLibrary`, and the libraries that inline `CurveLpValuation` (`CurveLibrary`, `ConvexDepositLibrary`), then relink ProdReader2. Existing directly connected readers are immutable; this source update does not change deployed strategies. No deployment is part of this change.

---

## 2026-11-16 — commit `TBD` (M11: separate native and WETH basket indexes)

- `Config` now contains `native_wrapper` followed by `weth`. The old `weth` value becomes `native_wrapper`; the new `weth` is the actual ETH wrapper used for the ETH/USD bridge. Both must be in `tokens` (`E_19`); `native_wrapper` must not be synthetic (`E_16`). On Ethereum, Arbitrum, Base and Optimism the two addresses are equal.
- Protector exposes two public immutable `uint8` indexes: `NATIVE_INDEX()` for the chain's wrapped native token and `WETH_INDEX()` for the ETH/USD bridge. `WETH_INDEX()` keeps its selector but now refers only to the actual ETH wrapper. Move native accounting callers to `NATIVE_INDEX()` and update constructor tuple encoding in backend/frontend/scripts. ETH-denominated price conversion and its cache use `WETH_INDEX()`.
- Readers, aux and viewer use the two separate index getters. `IProtectorBridge` adds `nativeIndex(address)`; `wethIndex(address)` now means only the ETH bridge. Native reporting, including BalanceCalculator, uses `nativeIndex`; GMX ETH-feed conversion uses the actual WETH basket token rather than the native alias.
- Web2 must check that `native_wrapper` is the chain's wrapped native coin, and the WETH basket entry has an ETH/USD feed with `is_usd_denominated = true`. Configure the WETH bridge as non-synthetic when using ETH-denominated position feeds: position helpers exclude synthetic basket entries. The constructor checks the native-wrapper synthetic flag only, as specified.
- Arbitrum/Base/Optimism presets set `native_wrapper == weth`. BSC/Robinhood presets remain unconfigured stubs with two separate fields; a Polygon deployment preset is not present. Polygon requires WPOL/POL-USD and WETH/ETH-USD entries; BSC requires WBNB/BNB-USD and ETH/ETH-USD entries.
- Deploy Protector, readers, aux and viewer as a matching set. Mixing old and new contracts is unsupported. Before that rollout, do not enable ETH-denominated basket or aux feeds on Polygon/BSC; use USD feeds or leave the token unlisted. This change replaces the previously reverted separate-feed proposal; it does not add `eth_usd_feed` or `ETH_BRIDGE_FEED()`.
- This change preserves the separately committed runtime-size optimization (`9cdce9ae`). Compiler settings remain Solidity 0.8.30, via-IR, optimizer-runs 10. The two public getters replace the earlier packed-getter proposal. The final production build is 24,570 bytes at runtime (6 bytes below EIP-170), with 45,144 bytes of initcode.

---

## 2026-11-16 — commit `TBD` (GMX uses the lower GM price from two PnL caps)

- GM balances, pending deposits and pending withdrawals now use the lower of the GMX Reader prices calculated with `MAX_PNL_FACTOR_FOR_WITHDRAWALS` and `MAX_PNL_FACTOR_FOR_TRADERS`. The input prices, `MAXIMIZE` flag and fee deductions are unchanged.
- When the traders-cap price is lower, GM NAV falls to that price. Existing zero valuation for a non-positive selected GM price is preserved. Reader call failures still revert.
- Each priced market slot and each priced pending withdrawal adds one GMX Reader call. Recheck transaction gas when using many GMX slots or requests.
- On Arbitrum fork block 524745858, the warm execution section of an empty one-slot batch (one NAV snapshot) used 274,082 -> 371,769 gas with GM on the balance, 610,544 -> 708,236 with a pending deposit, and 474,562 -> 669,960 with a pending withdrawal. These measurements exclude transaction intrinsic gas and L1 fees and do not establish the worst-case cost of a 15-slot batch.
- A separate Reader-only loop over 15 distinct markets with fixed price inputs used 2,167,986 -> 3,667,063 gas on its first pass and 1,470,189 -> 2,941,477 on the next warm pass: 2,970,365 extra gas across both passes. This excludes Protector accounting, oracle reads and pending requests; the full R-GMX-7 batch has not been reproduced.
- The change is confined to `GmxLibrary`; no public ABI, storage, Protector guards or reader routing changes. Applying it requires the new library and a linked ProdReader2 for a new Protector deployment; existing immutable reader addresses do not update automatically.

---

## 2026-11-16 — commit `TBD` (CCTP destination list must cover all LP)

- `initForCCTPTransfer` requires the destination LP supply to match the signed distribution. If they differ, the call reverts with `E_83` before sending the CCTP confirmation.
- In a repeated initialization, include each previous holder who should be removed with a target balance of zero. Use the same ordered list and matching HWM data on the source so the migration hashes agree.
- Apply this change by deploying a new ProtectorV2 with its matching extension. The public ABI, storage and signature encoding stay the same.

---

## 2026-11-13 — commit `TBD` (confirmed calls hash decoded arguments)

- Each nonce-bound confirmation now binds the function selector and all decoded operation arguments using `abi.encode`. ERC-1271 signatures can still have variable length.
- Web2 must compute `call_hash` with these exact ABI types and values, without a signature placeholder:

  | Function | `call_hash` |
  | --- | --- |
  | `performMultipleActions` | `keccak256(abi.encode(bytes4 selector, ProtocolAction[] actions))` |
  | `toggleActiveState` | `keccak256(abi.encode(bytes4 selector))` |
  | `toggleWhitelisted` | `keccak256(abi.encode(bytes4 selector, address user))` |
  | `increaseUserLiquidity` | `keccak256(abi.encode(bytes4 selector, uint256 lp_amount, address user))` |

- Use the selector of the called function. Encode the selector as a `bytes4` ABI value with padding to 32 bytes; this is not `abi.encodeCall`, a packed selector followed by encoded arguments, or a raw calldata slice. `ProtocolAction` keeps its existing field order and ABI types.
- The next steps are unchanged: `digest = keccak256(abi.encode(uint256 chainId, address protector, uint256 state, bytes32 call_hash))`, then sign EIP-712 `Confirmation(bytes32 digest)` under `{name: "ProtectorV2", version: "1"}`. Safe/ERC-1271 validation, nonce consumption and the regular-mode fallback for invalid emergency signatures are unchanged. CCTP confirmations that build their own digest are unchanged.
- Recreate any outstanding nonce-bound signatures for the new verifier and use the signing format supported by the vault version you call. Apply the fix by deploying a new ProtectorV2 with its matching extension. The public ABI and storage of ProtectorV2 stay the same. See `test/helpers/ConfirmationSignatures.sol` for signing examples.
- The extension ABI adds `getActionsHash(bytes)`, which computes the canonical `performMultipleActions` hash shown above. ProtectorV2 calls this helper when it checks an emergency confirmation.
- The equivalent early-return forms of `_confirmer` and `_signedByConfirmer` save the remaining bytes. With Solidity 0.8.30 / via-IR / optimizer-runs 10, runtime is 24,574 bytes for ProtectorV2 and 8,245 bytes for ProtectorExtension. The Protector margin is only 2 bytes, so repeat the size check for every subsequent code change.

---


## 2026-11-12 — commit `TBD` (lending health checks and Fluid recovery)

- Fluid T1 checks the stored gross debt including dust against the liquidation threshold, closing the one-tick gap below 1.05. Combined repayment and withdrawal may remain below 1.05 when the liquidation tick does not worsen. Pure repayment or collateral deposit validates the NFT owner and vault without querying the oracle; normal NAV reads still require working valuation dependencies.
- The Fluid resolver must expose `FACTORY()` and `vaultByNftId(uint256)` as well as its existing raw-position views. The deployed fee rounds down; the ceil-rounded alternative remains a conservative model, not a second deployed variant.
- Comet skips zero remaining collateral balances and zero liquidation factors before reading their feeds. Euler allows withdrawal of a vault with zero liquidation LTV without a health-buffer check when debt does not increase. Morpho share-denominated borrowing converts the requested shares to assets with floor rounding, matching Morpho; total position debt remains rounded up.
- Some lending position-token swaps can reduce the health factor below the lending-library buffer. Direct lending checks and O-5 protection still apply. See the [accepted risk and monitoring requirements](accepted-findings.md#the-health-factor-buffer-can-be-bypassed-by-swapping-a-lending-position-token).
- Aave pools with `POOL_REVISION >= 9` (v3.5 onward) use the full weighted collateral threshold for borrow and withdrawal projections. Earlier revisions, and pools without the revision getter, retain the conservative average-threshold calculation. Modern borrow checks now read all active collateral reserves, increasing gas use. Revision 9 still excludes zero base-threshold collateral before eMode overrides; revision 10 onward allows its eMode threshold.
- ProtectorV2, reader routing, storage and external reader ABIs are unchanged. Deploy the five changed libraries and relink/redeploy ProdReader1/2 to apply these fixes; existing Protectors retain their immutable readers.

---

## 2026-11-11 — commit `TBD` (minimum lending health factor of 1.05)

- Borrowing and collateral withdrawals in Aave V3, Compound III, Euler V2, Fluid T1 and Morpho Blue are rejected with `E_41` if the projected liquidation health factor is below 1.05, using the protocol's oracle and liquidation threshold. Debt is rounded up and collateral down. Repayment, collateral deposits and supply are unrestricted by this check; a debt-free position may withdraw all collateral.
- Euler evaluates the net effect of each EVC batch, including controller activation and max repay/redeem. Aave supports both legacy and bitmap eMode configurations. Fluid projects raw position data, including the old-debt restoration before repayment, tick write/read, 56-bit storage compression and the deployed floor-rounded borrow fee and a conservative ceil-rounded fee alternative. Its resolver must expose getPositionDataRaw/getTickDataRaw; liquidated positions use the vault's fetchLatestPosition. Conservative rounding can reject amounts exactly at the limit; leave a small margin.
- Emergency mode does not bypass regular reader calldata validation. Deeper borrowing requires the maintainer's exact calldata commitment through `maintenanceReaderProd`, an emergency batch confirmed by the second operator role, and removal of the maintenance slot in that batch. Active maintenance slots make NAV reads revert.
- ProtectorV2, storage, reader routing and external reader ABIs are unchanged. Redeploy the five libraries and relink/redeploy ProdReader1 and ProdReader2 with the other post-audit readers. Existing Protectors retain their immutable readers.

---

## 2026-11-10 — commit `TBD` (Fluid fToken actions use the rounding limit)

- Fluid fToken `deposit`, `depositNative`, `withdraw` and `withdrawNative` now return `ALLOWED_WITH_BALANCE_ROUNDING`. Their mixed balance changes are checked against `ACTION_BALANCE_ROUNDING_LIMIT` instead of `ACTION_BALANCE_DELTA_LIMIT`, while the existing dust floor and accumulated loss cap remain unchanged. Configurations that previously relied on the larger delta allowance may now revert with `E_56`.
- ABI, storage and ProtectorV2 are unchanged. Redeploy FluidFTokenLibrary and relink/redeploy ProdReader2 to apply the change. Existing Protectors retain their immutable reader addresses.

---

## 2026-11-10 — commit `TBD` (AuxRateReader requires assignment as AUX_READER)

- `getTokenBalances` now reverts with `ARR: not aux reader` unless the Protector's `AUX_READER` is this registry. `checkReaderData` returns false under the same condition. Listing the registry as an ordinary reader can no longer activate a slot through a normal action and double-count a basket token.
- Direct balance queries must use a Protector configured with this registry as its aux reader. ABI and storage are unchanged; ProtectorV2 source is unchanged.
- Deploy a new AuxRateReader to use this fix. Existing Protectors have immutable reader addresses and keep their old registry; they cannot adopt the new registry in place.

---

## 2026-11-09 — commit `TBD` (Pendle PT uses one TWAP valuation everywhere)

- Pendle PT now uses the 15-minute TWAP for entry, exit, HWM and batch balance checks, in both the asset and yield-token paths. Spot is no longer read for valuation. A sale no longer marks down the unsold PT solely because it moved the spot.
- This explicitly supersedes the intentional downside sensitivity of the July 23 `min(spot, TWAP)` decision for new deployments. NAV can remain above spot after a fall, so exits can overpay and HWM can charge against value that cannot currently be realised. The owner accepts this risk subject to operator monitoring and response. [Pendle monitoring requirements](accepted-findings.md#pendle-twap-lag-is-managed-by-operators)
- Minimum-output checks remain based on TWAP. SY/PY indexes and SY redemption quotes remain current, so TWAP does not freeze every component of valuation or guarantee that every sale passes. A one-block spot markdown no longer lowers PT NAV by that spot leg, but sustained oracle manipulation remains possible.
- ProtectorV2, reader flags, storage layout and all existing external ABIs, including PendleLibrary, are unchanged. The discarded batch-only flag is not introduced.
- Redeploy PendleLibrary and relink/redeploy ProdReader2. Existing Protectors have immutable readers, so applying the new reader to a production strategy requires a new Protector; its source does not change for this fix. Already deployed Protectors retain their original readers and valuation.

---

## 2026-11-09 — commit `TBD` (action lock must be enabled)

- The ProtectorV2 constructor now reverts if `action_lock_seconds` is zero. Deployment configs must set a positive lock duration. The constructor ABI is unchanged; existing deployments are unaffected.

---

## 2026-11-06 — commit `TBD` (Curve pool allow-list)

- A Curve pool can be stored in a Curve, Convex deposit or Stake DAO Curve-LP slot only if its address is in the list for the current chain. The list has exactly the entries marked `whitelist` in the supplied JSON: 33 Ethereum, 8 Arbitrum and 1 Robinhood. Other chains have an empty list.
- The address check runs at the start of `CurveLpValuation.isPoolValuable`, during slot data validation. It is not repeated during NAV reads, entry, exit or action execution for an existing slot. The remaining pool and token checks still apply.
- `CurveLibrary.getAllowedPools(uint256)` exposes the same list used for admission. Reader constructor ABI, ProtectorV2 and H5 valuation formulas are unchanged.
- The latest supplied list supersedes the earlier admission recommendations below: TricryptoGHO, Arbitrum Tricrypto-crvUSD and Robinhood wstETH/WETH are included. The action delta limit is unchanged. Both excluded native-ETH pools, all six Yield Basis pools and the previous oracle exception `0x9EfE1A1Cbd6Ca51Ee8319AFc4573d253C3B732af` are absent.
- Redeploy CurveLibrary, ConvexDepositLibrary, StakeDAOVaultLibrary and ProdReader2. The list is compiled into the libraries; existing deployments keep their original list and reader code.

---

## 2026-11-06 — commit `TBD` (Curve removes the separate oracle-pool admission check)

- Curve, Convex deposit and Stake DAO slot validation no longer rejects StableSwap NG oracle-rate coins or meta pools through a separate oracle-pool list. Live pool, LP supply, virtual price, accounted coins and price feed checks remain.
- `CurveLibrary.getAllowedOraclePools(uint256)` is removed from the library ABI. `allowedOraclePools`, `_isAllowedOraclePool` and the NG asset-type check are removed from shared valuation.
- The StableSwap NG factory argument and reader constructor configuration are retained for compatibility, but shared admission no longer queries the factory or requires a non-zero factory address. ProtectorV2 and valuation formulas are unchanged by this removal.
- A general pool allow-list is not implemented yet. Until it is added, oracle and meta pools can pass the remaining checks without an address allow-list. For the future list, review each rate oracle, retain the two previous Ethereum exceptions (`0xDB74dfDD3BB46bE8Ce6C33dC9D82777BCFc3dEd5` and `0x9EfE1A1Cbd6Ca51Ee8319AFc4573d253C3B732af`), exclude meta pools, and keep Robinhood wstETH/WETH out until its rate oracle is reviewed.
- Redeploy CurveLibrary, ConvexDepositLibrary, StakeDAOVaultLibrary and ProdReader2 to use the updated libraries.

---

## 2026-11-05 — commit `TBD` (Curve cryptoswap uses a conservative invariant valuation, H5)

Cryptoswap LP positions now use the pool's `price_scale` to recover their share of the invariant, then value it at the cheapest oracle-priced coin relative to that scale. The previous geometric mean of oracle prices could overvalue positions when the internal pool prices differed from the market.

- Applies to two- and three-coin cryptoswap positions held through Curve, Convex deposits or Stake DAO vaults. StableSwap valuation and the distribution between reported coins are unchanged.
- The pool must expose `price_scale()` for two coins or `price_scale(uint256)` for three coins. A missing or zero scale, or an overflowing scale product, reverts valuation. A non-zero three-coin position requires `price_scale(0) * price_scale(1) * 1e18` to fit in uint256.
- NAV can decrease. A regular entry into a pool can revert with `E_56` when the valuation discount exceeds the action balance delta limit. With a 1% admission threshold, do not add TricryptoGHO or Arbitrum Tricrypto-crvUSD to the planned pool allow-list based on the supplied 2026-11-05 measurements. There is no new runtime deviation filter or general pool allow-list in this change.
- Redeploy `CurveLibrary`, `ConvexDepositLibrary`, `StakeDAOVaultLibrary` and `ProdReader2`. H5 does not change ProtectorV2, its storage or its interfaces. Existing deployments keep their original reader code; their valuation does not change automatically.
- [Curve cryptoswap monitoring requirements](accepted-findings.md#curve-cryptoswap-valuation-requires-monitoring-against-pool-balances)

---

## 2026-10-30 — commit `TBD` (GMX allows one pending request per market)

- `createDeposit` and `createWithdrawal` now return `NOT_ALLOWED` (`E_41`) while the Protector has a pending deposit or withdrawal in the same market.
- Requests in other markets do not block each other. `cancelDeposit` and `cancelWithdrawal` are unchanged, so a request the keeper did not execute can be cancelled, and a new one created after it.
- Off-chain code must wait for the keeper to execute a request, or cancel it, before it creates the next one in that market. Two requests in one market in the same batch are no longer allowed: the second is checked after the first is created.
- `GmxLibrary` and `ProdReader2` must be redeployed. Storage and ABI are unchanged.

---

## 2026-10-30 — commit `TBD` (GMX pending deposits carry price impact; requests must set a fair minimum output)

- A pending deposit is now valued at the lower of the deposited amounts less the fees and the GM that `Reader.getDepositAmountOut` quotes for it now at the Protector's prices, price impact included, valued like GM on the balance. The guard sees the impact when the request is created, and a positive impact does not raise NAV. While a market token has no price, pending deposits are worth zero.
- `createDeposit` now needs `minMarketTokens >= quote * (1 - ACTION_BALANCE_DELTA_LIMIT)`, where the quote is `getDepositAmountOut` for the amounts the same multicall pre-funds. If the long or short token is WETH, the WNT of `sendWnt` is added to it and the execution fee taken from it, as GMX does.
- `createWithdrawal` now needs `minLongTokenAmount` and `minShortTokenAmount` each at least `getWithdrawalAmountOut` for the pre-funded GM, less `ACTION_BALANCE_DELTA_LIMIT`. With such minimums GMX cancels an execution that pays less and returns the funds.
- A deposit's `initialLongToken` and `initialShortToken` must be the market's long and short tokens. With empty swap paths GMX executes nothing else, and the quote needs amounts in the market's tokens.
- The quotes use the pricing types the keeper executes with: `SwapPricingType.Deposit` (3) for deposits and `Withdrawal` (4) for withdrawals, so they include the deposit and withdrawal fee factors, not the swap fee. Off-chain code should quote the same way.
- A pending deposit's valuation now calls `Reader.getDepositAmountOut`; if that call reverts, the NAV read reverts too, like any broken valuation dependency.
- GM on the balance and pending withdrawals are valued by one formula with finer rounding; the values are the same up to rounding.
- Off-chain code must set these minimum outputs; zero is no longer accepted. `IReader` gains `getDepositAmountOut` and `getWithdrawalAmountOut`, with the new `MarketUtils.MarketPrices` struct. `GmxLibrary` and `ProdReader2` must be redeployed; external signatures are unchanged. `GmxViewModule` mirrors the old pending deposit valuation and now differs from the reader.

---

## 2026-10-30 — commit `TBD` (Pendle swaps and redemption must set a fair minimum output)

- `swapExactTokenForPt` now needs `minPtOut >= fair * (1 - ACTION_BALANCE_DELTA_LIMIT)`, where `fair = SY.previewDeposit(tokenMintSy, netTokenIn) * 1e18 / twap` and `twap` is the Pendle oracle's 15-minute `getPtToSyRate` of the market. Otherwise the action is `NOT_ALLOWED`.
- `swapExactPtForToken` and `redeemPyToToken` now need `output.minTokenOut >= fair * (1 - ACTION_BALANCE_DELTA_LIMIT)`, where `fair = SY.previewRedeem(tokenRedeemSy, ptAmount * twap / 1e18)`.
- The minimum output must be within `ACTION_BALANCE_DELTA_LIMIT` of the fair quote on the downside. Pendle enforces the supplied minimum during execution.
- Off-chain code must set these minimum outputs; a zero minimum is no longer accepted. When the spot price moves away from the TWAP by more than the limit, a trade cannot be sent until they converge.
- `PendleLibrary.getActionTypeByCalldata` takes a new `IPendlePYLpOracle pendle_oracle` argument after `pendle_router`; `ProdReader2` passes `PENDLE_ORACLE`. `ISYToken` gains `previewDeposit`. `PendleLibrary` and `ProdReader2` must be redeployed.

---

## 2026-10-30 — commit `TBD` (Pendle PT can be redeemed after the market expires)

- New allowed action: `redeemPyToToken(address receiver, address YT, uint256 netPyIn, TokenOutput output)` on the Pendle router. It is allowed only when the receiver is the Protector, `YT` is the YT of the slot's market, the market is expired (`IPMarket.isExpired()`), and the output goes straight through the SY: no aggregator swap, `tokenRedeemSy == tokenOut`, and the token is accounted by the Protector. After expiry the router burns only PT, so no YT is needed.
- The action type is `ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT`, the same as selling PT; the approval receiver is the router, which pulls the PT.
- New interface `src/interfaces/pendle/IPActionMiscV3.sol`; `IPMarket` gains `isExpired()` and `expiry()`.
- `PendleLibrary` and `ProdReader2` must be redeployed, before the reader is frozen. Storage and ABI of the Protector are unchanged.

---

## 2026-10-30 — commit `TBD` (GMX deposit pre-funding sends only the deposit's own tokens; own requests can be cancelled)

- In a deposit multicall `sendTokens` may now send only the deposit's `initialLongToken` or `initialShortToken`; any other token makes the action `NOT_ALLOWED`. A withdrawal multicall still allows only the market's GM token.
- Amounts are not checked: GMX credits the request with everything it receives in these tokens. `sendWnt` is unchanged: WNT beyond the execution fee goes into a WNT deposit or into the fee, and GMX refunds the unused fee to the receiver, which must be the Protector.
- Off-chain code that pre-funds a deposit with a token other than its initial tokens must stop doing so.
- `cancelDeposit(bytes32 key)` and `cancelWithdrawal(bytes32 key)` are available on the ExchangeRouter for requests owned by the Protector in the slot's market. They use `ALLOWED_WITHOUT_BALANCE_DECREASE` and require no token approvals. Once GMX allows cancellation, the request's tokens and execution fee return to the Protector.
- `GmxLibrary` and `ProdReader2` must be redeployed. Storage and ABI are unchanged.

---

## 2026-10-29 — commit `TBD` (entry, exit and HWM are locked for a while after every action batch)

Right after an action batch the strategy NAV can be off for a while. Now every `performMultipleActions` call starts a lock: until `ACTION_LOCK_SECONDS` pass, nobody can enter, exit or charge HWM, the pilot and the platform included. The CCTP functions are not locked: they run only while the strategy is paused.

- `Config` has a new field `action_lock_seconds` (`uint40`, seconds) right after `regular_hwm_fee_cooldown_seconds`. It is stored in the new immutable `ACTION_LOCK_SECONDS`, which has no public getter to save bytecode. Zero turns the lock off. The constructor ABI tuple changes: off-chain code that encodes `Config` must add the field.
- Every `performMultipleActions` call stores `block.timestamp + ACTION_LOCK_SECONDS` at its start, as the time the lock ends. This includes emergency batches, batches sent by the platform and empty batches.
- `increaseUserLiquidity`, `decreaseUserLiquidity` and `chargeRegularHWMFees` revert with the new `E_26` until `ACTION_LOCK_SECONDS` have passed since the last batch. HWM is charged on an exit, so it is not charged during the lock either.
- `requestUserLiquidityDecrease` does not revert during the lock. It skips the instant exit and emits `DecreaseRequested`, as it does for a strategy that is not fully liquid. After the lock the user can call it again to exit at once, or the pilot or the platform executes the request with `decreaseUserLiquidity`.
- New `liftActionLock()`. Only the counterpart of the role that sent the last batch may call it: the platform after a pilot batch, the pilot after a platform batch, emergency batches included. No signature is needed. Any other caller gets the new `E_72`. It clears the stored time, so everything is open again until the next batch. Nobody can lift the lock of its own batch, so a role that is a contract cannot batch, lift and exit in one transaction.
- The pilot can keep exits closed for as long as it wants by sending a batch, even an empty one, more often than once per `ACTION_LOCK_SECONDS`. The platform's `liftActionLock` does not help against that, because the next batch locks again. Before this change a user could exit a fully liquid strategy at once without the pilot; under such a lock the request is only queued. The way out is to replace the pilot with `replaceCounterpart`, which needs the pilot's replacement hash to be stored beforehand.
- New storage slot at the end of `ProtectorStorage`: `action_unlock_timestamp` (`uint40`) and `last_action_by_pilot` (`bool`), packed together. There is no getter and no event. Only new deployments get this.

---

## 2026-10-27 — commit `TBD` (pilot and platform are replaced by a stored candidate, not a pre-signed signature)

`approvePilotOrPlatformChange` is removed. A pre-signed replacement could be revoked by a contract signer: a Safe pilot changed its owners, threshold or fallback handler, the ERC-1271 check failed at submission, and the pilot could then pause the strategy for good. Now the consent is stored on-chain once and is not checked again.

- New storage mapping `replacement_hashes` (`bytes32 => address`) in `ProtectorStorage`, right after `cctp_data`. The key is a candidate hash `keccak256(abi.encode(new_address, salt))`. The value is the pilot or platform address that this candidate may replace.
- New `setReplacementHash(bytes32 replacement_hash)`. The pilot or the platform registers a candidate to replace itself. No signature and no nonce: the write is the holder's consent to be replaced by this candidate, and the counterpart gives its consent by choosing the candidate in `replaceCounterpart`. Before relying on a candidate, the counterpart must get `(new_address, salt)` from the holder and check its hash against `replacement_hashes` off-chain. A holder may register any number of candidates. The salt hides the new address until it is used.
- A candidate is written once. It can be neither overwritten nor deleted, by anyone. A hash that is already registered, by either side, reverts with the new `E_73`. To register the same address again, use a new salt.
- Because registration needs no signature, the other side can see a pending registration and register the same hash for itself first, so the original call fails with `E_73`. This does no harm: a candidate can only be used against its registrant, so the squatted hash only lets the squatter itself be replaced. Register again with a new salt or send the call privately.
- New `replaceCounterpart(address new_address, bytes32 salt)`. The platform replaces the pilot, the pilot replaces the platform. `keccak256(abi.encode(new_address, salt))` must be registered as a candidate of the current holder of the replaced role, otherwise it reverts with `E_63`. `E_63` used to mean an aux index outside the registry; that use is gone (see the aux registry entry), so the code now means only this. `E_59` stays for a new address that is zero, the pilot or the platform. No signature is checked at this moment, so the replaced side cannot revoke it. `AddressChanged` is emitted as before.
- `Config` has two new fields right after `platform`: `pilot_replacement_hash` and `platform_replacement_hash`. The constructor registers each non-zero one as a candidate of the pilot or of the platform, so a replacement can be ready from the deployment. Zero means not set. Equal non-zero hashes for both roles revert with `E_73`. The constructor ABI tuple changes: off-chain code that encodes `Config` must add both fields.
- A registered candidate cannot be revoked while its holder keeps the role. If the key and the salt of a candidate leak, the counterpart can put that candidate into the role, and the holder cannot stop it. A leaked candidate alone does nothing: only the counterpart may call `replaceCounterpart`. Register only addresses you are ready to see in the role at any moment.
- Candidates are kept per holder address, not per role. After a replacement the new holder has no candidates until it registers them. The candidates of the replaced holder, the used one included, stay in storage and work against that address again if it ever holds the pilot or the platform role again, whichever of the two it is.
- Until the pilot has a candidate, from `Config` or from `setReplacementHash`, the platform cannot replace it. There is no getter and no event for candidates: off-chain code reads `replacement_hashes` with `eth_getStorageAt`. Do not let users in before the pilot's candidate is stored.
- Candidates are stored separately on every Protector instance and every chain. One EOA signature no longer rotates a key everywhere. Old pre-signed `approvePilotOrPlatformChange` signatures do not work with the new version.
- New storage slot, new ABI. Only new deployments get this.

---

## 2026-10-23 — commits `2007dd4`, `9e5f2fe` (Convex sidechain rewards count what the next checkpoint pulls in)

On sidechains `ConvexRewardsLibrary.addTokenBalances` reported the stored claimable amount plus reward tokens already in the reward pool. Rewards the pool's next checkpoint pulls in were left out: CRV the gauge factory would mint, the gauge's extra rewards and the reward hook's entries. Now they are replayed from view reads and added to the reward integral. Ethereum is unchanged.

- Reported Convex sidechain rewards step up on the first read after the upgrade, and so does NAV if the reward token is accounted.
- New external calls in the NAV path, 22 in total, run only when the pool has reward slots and the Protector has a stake in it:
  - Reward pool: `convexPoolId`, `curveGauge`, `convexStaker`, `crv`, `rewardHook`.
  - Booster: `poolInfo`.
  - Curve gauge: `period`, `period_timestamp`, `integrate_inv_supply`, `working_supply`, `inflation_rate`, `integrate_fraction`, `working_balances`, `integrate_inv_supply_of`, `claimable_reward`.
  - Gauge factory: `minted`.
  - CRV: `balanceOf` of the factory and `balanceOf` of the gauge.
  - Reward hook: `poolRewardLength`, `poolRewardList`.
  - Hook entries: `rewardToken`, `earned`.
- Not all of them run every time:
  - A shut-down pool stops after `convexPoolId` and `poolInfo`, and a pool without a hook skips the hook calls and the entry calls.
  - `working_supply` is read only if time has passed since the gauge's last checkpoint.
  - The two CRV `balanceOf` calls run only if the gauge owes more than the factory has minted.
  - `earned` is skipped after a failed `rewardToken`, and a repeated entry is skipped.
- When a call fails, the whole NAV read reverts, with these exceptions, which follow what the claim itself swallows:
  - A reverting `poolRewardLength` means no hook rewards.
  - An entry without code means no hook rewards at all.
  - A reverting `rewardToken` or `earned` counts that entry as 0.
  - `try` does not catch a hook address without code or an answer that cannot be decoded, so those revert.
- Three estimates can differ from the real claim, and none is checked on-chain. An entry whose `earned` works but whose `getReward` reverts is still counted. An entry whose `rewardToken` or `earned` fails while its `getReward` works is reported as 0 until it is claimed. The factory's weekly emission request is assumed to succeed.
- The gas of a NAV read grows too. `inflation_rate` is read once per week since the gauge's last checkpoint, at most 256 times, and not at all when `working_supply` is zero. The hook entry calls grow with the number of entries, and the gauge's `claimable_reward` is read once per non-zero reward token.
- `reader_data` format, contract indexes, library ABI and action types are unchanged.
- **Must be redeployed:** `ConvexRewardsLibrary`, and `ProdReader2` relinked to it. Readers deployed before these commits keep the old valuation.

---

## 2026-10-23 — commit `9e5f2fe` (Pancake staked positions count CAKE accrued since the LMPool's last update)

`PancakeLibrary.addTokenBalance` reported `pendingCake` for a staked position. That amount leaves out what the LMPool accrued since its last update, which `harvest` and `withdraw` add before paying. Now the library adds this part, pays only the stored reward when the farm is in emergency, and caps the result at the farm's CAKE balance, as the farm caps its transfer.

- Reported CAKE of a staked position steps up on the first read after the upgrade, and so does NAV if CAKE is accounted. In emergency, or when the farm holds too little CAKE, the report can go down instead.
- New external calls in the NAV path, 10 in total, run only for a staked position when `cake` is configured:
  - MasterChefV3: a second `userPositionInfos` read, `emergency`, `poolInfo`, `getLatestPeriodInfoByPid`.
  - CAKE: `balanceOf` of the farm.
  - Pancake V3 pool: `lmPool`, `slot0`.
  - LMPool: `getRewardGrowthInside`, `lmLiquidity`, `lastRewardTimestamp`.
- Not all of them run every time. In emergency only `userPositionInfos`, `emergency` and `balanceOf` run. A pool with no LMPool, an out-of-range position, a position whose stored growth is above the current one, zero `lmLiquidity`, or no time since `lastRewardTimestamp` stops early and adds nothing. Zero reward duration or a growth overflow also adds nothing.
- None of these calls is wrapped in `try`. If any of them fails, the whole NAV read reverts. This includes a farm or pool version that does not have one of these functions.
- `reader_data` format, contract indexes, library ABI and action types are unchanged.
- **Must be redeployed:** `PancakeLibrary`, and `ProdReader1` relinked to it. Readers deployed before this commit keep the old valuation.

---

## 2026-10-20 — commit `TBD` (HWM on exit drops in proportion to the LP burned)

The high water mark now follows the holder's shares on an exit, and the HWM fee cooldown restarts only when a holder enters from zero LP.

- On an exit, `_decreaseUserLiquidity` sets the holder's HWM to `HWM × remaining LP / LP before the exit`. Both LP amounts are taken after the HWM fee charged at this exit, and the burned LP includes the exit fee. Before, the HWM was reduced only by the main token paid out, so the remaining LP kept the whole exit fee and the whole HWM fee charged at this exit in their HWM. Now they keep none of the exit fee and only their own share of the HWM fee. The new HWM is lower or equal, so later HWM fees can be higher. A full exit sets the HWM to 0. Off-chain code that predicts the HWM or the HWM fee after an exit must use the new formula.
- `increaseUserLiquidity` restarts the HWM fee cooldown (`last_regular_update`) only when the holder has no LP before the entry. Before, it also restarted when the holder had LP and an HWM of 0, for example a pilot or platform holding only fee LP.
- ABI, events and storage are unchanged. `HighWaterMarkUpdated` on an exit carries the new value. Only new deployments get this. Existing Protectors keep the old rules.

---

## 2026-10-14 — commit `TBD` (pilot and platform signatures use EIP-712)

Pilot and platform confirmations are signed as EIP-712 typed data instead of an EIP-191 message.

- The signed hash is the EIP-712 hash of `Confirmation(bytes32 digest)` under the domain `{name: "ProtectorV2", version: "1"}`, with no `chainId` and no `verifyingContract`. The digest is built the same way as before. EIP-191 (`personal_sign`) signatures are no longer accepted: off-chain code signs with `eth_signTypedData_v4` or `signTypedData`, using primary type `Confirmation` and the message `{digest}`.
- The signature length is no longer part of the signed data. `toggleActiveState`, `toggleWhitelisted`, `increaseUserLiquidity`, `performMultipleActions` and `approvePilotOrPlatformChange` hash the calldata without the signature length word and bytes; `approvePilotOrPlatformChange` signs its first 68 bytes (selector, new address, offset 0x40). This replaces the length note of the 2026-10-13 entry: a Safe signature works with any number of owner signatures.
- A Safe can sign through the Safe{Wallet} interface over WalletConnect with `eth_signTypedData_v4`. Safe{Wallet} hashes a `personal_sign` request of raw bytes as text, so the old EIP-191 format did not work there.
- ABI and storage are unchanged. Only new deployments get this. Existing Protectors keep the EIP-191 check, so off-chain code must sign for the version of the Protector it calls, and pre-signed `approvePilotOrPlatformChange` signatures do not carry over between the two.

---

## 2026-10-13 — commit `TBD` (pilot and platform signatures can come from contracts via ERC-1271)

The pilot or the platform can now be a contract, for example a Safe, and still confirm the other side's calls.

- The signature is first checked by ECDSA against the confirmer's address, then with the confirmer's ERC-1271 `isValidSignature`. The ECDSA step keeps wallets working as before, EIP-7702 delegated ones included, even when their delegate has no `isValidSignature`.
- A malformed signature no longer reverts with an `ECDSA...` error. Like a valid signature of the wrong signer, it counts as not signed: functions that require the signature revert with their own error code, `performMultipleActions` runs in the regular mode with the nonce consumed, and `approvePilotOrPlatformChange` does nothing.
- ABI and storage are unchanged. Only new deployments get this. Existing Protectors keep the old check.
- In `toggleActiveState`, `toggleWhitelisted`, `increaseUserLiquidity`, `performMultipleActions` and `approvePilotOrPlatformChange` the signed data includes the signature length, because it is part of the calldata kept by `_msgDataHashWithoutSignature`. A Safe signature for these calls must be made for the exact length it will be submitted with: threshold × 65 bytes when all owners are wallets.
- Safe signatures are bound to the chain and the Safe address. A pre-signed `approvePilotOrPlatformChange` from a Safe works only on its chain and stops working when the Safe's owners or threshold change.

---

## 2026-10-09 — commit `TBD` (nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2 reader removed)

The reader `nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2` is gone. Its protocols (Permit2, Uniswap Universal Router, Aave, native unwrap, Uniswap V3) live in `ProdReader1`.

- Removed: `src/protocolReaders/nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2.sol`, its test, `DeployNativeUnWrap_Aave_US3Pools_USUniRouter_Permit2.s.sol`, `deploy-native-unwrap-aave-us3-reader-if-needed.sh`, the make target of the same name, `public/v2/nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2.json`, and the `nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2` and `nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2BytecodeHash` fields in `public/v2/reader-addresses.json`. Off-chain code that reads them must switch to `ProdReader1`.
- `script/deploy/NativeUnWrap_Aave_US3Pools_USUniRouter_Permit2DeploymentConfig.sol` is removed. Its addresses moved to `ProtocolAddressesConfig`, which gets new struct fields: `aaveDataProvider`, `aavePool`, `uniswapUniversalRouter`, `uniswapV3NonfungiblePositionManager`, `wrappedNative`. `uniswapV3Factory` was not moved, nothing used it. The config `ProdReader1DeploymentConfig` builds is unchanged on every network.
- `src/protocolReaders/nativeUnWrapLibrary.sol` stays: `ProdReader1` links it.

---

## 2026-10-08 — commit `TBD` (Dev1Reader and Dev0Reader removed; tests use ProdReader1 and ProdReader2)

`Dev1Reader` is gone. `ProdReader1` and `ProdReader2` replace it.

- Removed: `src/protocolReaders/Dev1Reader.sol`, its deploy scripts (`DeployDev1Reader.s.sol`, `LogDev1ReaderDeployment.s.sol`, `deploy-dev1reader-if-needed.sh`), the `make deploy-dev1reader-if-needed` target, `public/v2/Dev1Reader.json`, and the `dev1Reader` and `dev1ReaderBytecodeHash` fields in `public/v2/reader-addresses.json`. Off-chain code that reads those fields or that ABI must switch to the prod readers.
- `script/deploy/Dev1ReaderDeploymentConfig.sol` is renamed to `ProtocolAddressesConfig.sol`, and the library inside to `ProtocolAddressesConfig`. Its struct and functions keep their names. Scripts and tests that import the old file must update the import.
- The protocol slot numbers changed, because the prod readers use their own maps (see `getLibraryInfo`). A Protector that stored slot data or enabled slots for `Dev1Reader` must set them up again under the prod reader's address and slot numbers.
- Already deployed `Dev1Reader` contracts keep working on-chain. Nothing in this repository builds or deploys them any more.
- `script/deploy/DeployDev1ReaderLibraries.s.sol` is removed. `DeployProdReader1Libraries.s.sol` and `DeployProdReader2Libraries.s.sol` replace it. Each one deploys every library its reader links. New scripts `deploy-prodreader1-if-needed.sh` and `deploy-prodreader2-if-needed.sh` (make targets of the same name) redeploy a reader and its libraries when their sources change.
- `public/v2/reader-addresses.json` gets new fields per network: `prodReader1`, `prodReader1BytecodeHash`, `prodReader2`, `prodReader2BytecodeHash`. The fields `morphoEarnLibrary`, `morphoMarketLibrary`, `eulerEarnLibrary`, `eulerLendLibrary` and `curveLibrary` keep their names. After the first prod reader deploy on a network they point to the libraries linked into the prod readers, no longer to the ones linked into `Dev1Reader`.
- `public/v2` now ships `ProdReader1.json` and `ProdReader2.json`.
- `Dev0Reader` is removed too: `src/protocolReaders/Dev0Reader.sol`, `DeployDev0Reader.s.sol`, `deploy-dev0reader-if-needed.sh`, the `make deploy-dev0reader-if-needed` target, `public/v2/Dev0Reader.json`, and the `dev0Reader` and `dev0ReaderBytecodeHash` fields in `public/v2/reader-addresses.json`. Its protocols live in `ProdReader1`. Permit2, Universal Router, Aave and native unwrap keep slots 0 to 3. Uniswap V3 positions move from slots 4..254 to 77..108, so at most 32 positions instead of 251. `ProdReader1` has no `UNISWAP_V3_FACTORY` getter, and its slot index constants are not public.
- Tests `Dev0ReaderTest.t.sol` and `AaveFlashLoanDev0ReaderTest.t.sol` are renamed to `UniswapV3AaveRouterTest.t.sol` and `AaveFlashLoanTest.t.sol`.

---

## 2026-10-08 — commit `TBD` (libraries read slot data under `address(this)`; maintenanceReaderDev delegates; new ProdReader1 and ProdReader2)

Protocol libraries used to find their slot data by asking the Protector for the data stored under `msg.sender`. That only worked when the reader sat behind `maintenanceReaderDev`, which called it with a plain call. A reader registered in the Protector directly read empty data.

- Aerodrome, CompoundComet, ConvexDeposit, ConvexRewards, Curve, EulerEarn, EulerLend, FluidFToken, FluidVaultT1, Gmx, MorphoEarn, MorphoMarket, Pancake, Pendle, StakeDAOVault, UniswapV2Pool and UniswapV4Pool now read slot data under `address(this)`. Function signatures are unchanged.
- `maintenanceReaderDev` now runs the implementation's code in its own context: a static call to itself, then a delegatecall to the implementation. Both `address(this)` and `msg.sender` seen by the implementation are the wrapper, so a reader that reads slot data under `address(this)` (ProdReader1, ProdReader2, nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2) works registered directly or behind the wrapper. Dev1Reader and Dev0Reader still pass `msg.sender` and work only behind the wrapper. The implementation must not declare storage variables. The wrapper has a new external function `delegateToImplementation`, callable only by the wrapper itself.
- Behind an old `maintenanceReaderDev` (plain call), readers built with these libraries read empty data. The wrapper must be redeployed together with them. Slot data stored under an old wrapper stays under its address.
- `getActionTypeByCalldata` of the Aave, UniswapUniversalSwapRouter and UniswapV3Pool libraries and `checkReaderData` of UniswapV3Pool are now external. These libraries must be deployed and linked; before, they were built into the reader.
- New readers `ProdReader1` and `ProdReader2`. Their slot maps are in `getLibraryInfo`. Both expose the same protocol address getters as `Dev1Reader` and `Dev0Reader`, for the protocols they host. Slot index constants are internal, so `Dev0Reader` index getters such as `AAVE_INDEX()` do not exist on them.
- **Must be redeployed:** all libraries listed above, the Aave, UniswapUniversalSwapRouter and UniswapV3Pool libraries, `maintenanceReaderDev`, `Dev1Reader`, `Dev0Reader` and `nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2` (relinked).

---

## 2026-10-06 — commit `TBD` (getTokensInfo returns configs without prices)

`getTokensInfo(with_prices = false, with_config = true, …)` reverted with `Panic(0x32)`. The configs array took its length from the prices array, which is empty when prices are not requested.

- The configs array now has `TOKEN_COUNT` entries whenever `with_config` is true. This combination returns the tokens and their configs, and an empty prices array. No price feed is read.
- The other three combinations of `with_prices` and `with_config` return exactly what they returned before.
- Nothing in the repository calls this combination. Off-chain callers that read configs had to pass `with_prices = true` or call `getToken(i)` per index; both still work.
- **Must be redeployed:** `ProtectorV2`. Protectors deployed before this change keep the revert.

---

## 2026-10-06 — commit `43cd424` (Morpho Blue market slots allow lending the loan token)

A Morpho Blue market slot allowed only the borrower side: `supplyCollateral`, `borrow`, `repay` and `withdrawCollateral`. Now the Protector can also lend the market's loan token and earn the lender rate.

- `supply` and `withdraw` are allowed on a market slot. Both return `ALLOWED_WITH_BALANCE_ROUNDING`. The checks are the same as for the borrower calls: the market params must hash to the slot's market id, `onBehalf` must be the Protector, `supply` must pass no callback data, and `withdraw` must send the assets to the Protector.
- `MorphoMarketLibrary.addTokenBalances` now reports the supply position as an asset in the loan token. Supply shares are converted to assets with interest accrued up to now and the market fee taken out, the same way Morpho accrues it, rounding down. The report holds up to three entries instead of two: supply, collateral and debt. If the Protector both lends and borrows in one market, the loan token comes as two entries, an asset and a debt.
- The loan token is now also checked when only a supply position exists. If it is not accounted, the slot reports nothing, as it already does for collateral and debt.
- Lender risks the borrower side does not have: `withdraw` reverts while the market is fully borrowed, until borrowers repay or new supply comes in; and a bad debt left after a liquidation is taken from all lenders of the market, so the supply position can shrink with no action of the Protector. NAV follows that loss.
- `MorphoViewModule` is not updated and does not show the supply position yet.
- **Must be redeployed:** `MorphoMarketLibrary`, and `Dev1Reader` relinked to it.

---

## 2026-10-05 — commit `TBD` (a broken farm or gauge lookup reverts instead of hiding a staked position)

Three lookups that decide whether a position is staked were wrapped in `try`/`catch`: `userPositionInfos` on PancakeSwap MasterChefV3, and `stakedContains` and the pool's `gauge()` on Aerodrome. A failure counted as "not staked", so a staked position, with its principal, fees and farm rewards, dropped out of NAV without a revert.

- The three calls are no longer wrapped. If one of them fails, NAV reverts.
- The same helpers are used to check actions and to activate slots. There a failure used to give `NOT_ALLOWED` (`E_41`) or a refused slot; now it is a raw revert. The action or slot is refused either way.
- Nothing changes while the farm and the gauge work: these are plain storage getters that do not revert, and a pool without a gauge still returns `address(0)`. `ownerOf` and `positions` keep their `try`, so a burned token id is still reported as absent.
- `require(_gauge != address(0), "AERO: gauge")` in `_addStakeReward` stays. It was unreachable before and still is.
- `accepted-findings.md`, section "A broken valuation dependency halts NAV reads by design", is updated: the stake lookups are no longer an accepted residual, and the `get_underlying_coins` fallback in `CurveLpValuation` is named as the remaining one.
- **Must be redeployed:** `PancakeLibrary`, `AerodromeLibrary`, and `Dev1Reader` relinked to them.

---

## 2026-10-05 — commit `TBD` (Stake DAO position no longer drops out of NAV when the Curve registry fails)

`StakeDAOVaultLibrary.addTokenBalances` looks up the Curve pool of the vault asset through the meta registry, and the lookup is wrapped in `try`/`catch`. When the registry reverted, the pool came back as zero, and the staked Curve LP was reported as a plain token. The LP token is not accounted, so the accumulator dropped it, and the whole position disappeared from NAV without a revert. A user who exited at that moment through the direct self-exit path could receive nothing for their LP.

- When no Curve pool is found, the vault asset must now be accounted, or the read reverts with `SDAO: pool`. A registry failure now stops NAV, as other broken dependencies do.
- A vault over a non-Curve asset works as before while that asset is accounted. If its aux slot is cleared later, NAV now reverts instead of dropping the position. The way out is to withdraw from the vault with an emergency batch: the vault `withdraw` does not check the asset.
- `accepted-findings.md`, section "A broken valuation dependency halts NAV reads by design": the list of allowed `try`/`catch` sites is rewritten to match the code.
- **Must be redeployed:** `StakeDAOVaultLibrary`, and `Dev1Reader` relinked to it.

---

## 2026-10-05 — commit `TBD` (Aerodrome gauge withdraw and getReward no longer need an accounted reward token)

Aerodrome gauge `deposit`, `withdraw` and `getReward` all required the gauge's `rewardToken()` to be accounted. When the AERO aux slot was cleared, for example after its feed broke, a staked position could not be taken out of the gauge and its rewards could not be claimed, and an emergency batch did not help, because it still goes through the reader gate (`E_41`).

- `withdraw` and `getReward` no longer check the reward token. Only `deposit` still does.
- All other checks stay: the gauge must be the position's own gauge and the NFT must be staked by the Protector. The action types do not change: `ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT` for `withdraw`, `ALLOWED_WITH_BALANCE_ROUNDING` for `getReward`.
- With an unaccounted reward token, both calls send the earned AERO to the Protector. That AERO is outside NAV, which is the accepted class "Tokens outside the accounted set are not protected from the pilot" in `accepted-findings.md`. The principal is counted the same way before and after the withdraw. Condition 1 of that class (activate the reward's aux slot before claiming it) is no longer enforced by the reader for Aerodrome gauges and rests on the operational conditions alone.
- This supersedes two lines of the 2026-09-17 entry "reader gates accept only basket or aux tokens": that gauge `withdraw` and `getReward` require the reward token to be accounted, and that unstaking is blocked until the reward token is accounted again.
- **Must be redeployed:** `AerodromeLibrary`, and `Dev1Reader` relinked to it.

---

## 2026-10-05 — commit `TBD` (Curve valuation of a dust LP position no longer reverts)

`CurveLpValuation` reverted with `CRV: spot total` when the Protector held so little LP that its share of every pool coin rounded down to zero. Anyone could cause this by sending the Protector 1 wei of LP, or by staking 1 wei on its behalf in Convex, and that stopped NAV and everything that reads it.

- Such a position is now reported as worth nothing, and NAV is read as usual.
- A new check, `CRV: pool balance`, reverts when the pool balance of any coin is zero. The registry balance reads are wrapped in `try`/`catch` and return zeros on failure. The removed `CRV: spot total` was what caught that case, and this check keeps it a revert instead of a silent zero.
- A pool with a zero balance of one coin used to be valued. Now its valuation reverts. Registration (`isPoolValuable`) does not check pool balances, so such a pool can still be registered.
- **Must be redeployed:** `CurveLibrary`, `ConvexDepositLibrary`, `StakeDAOVaultLibrary` (they include `CurveLpValuation`), and `Dev1Reader` relinked to them. The viewer inlines the same code in `CurveFoldHelper`, so `CurveFoldHelper` and `ProtectorBridgeV1` (it holds the helper address as the immutable `CURVE_FOLD`) must be redeployed too, or the viewer keeps the old behaviour.

---

## 2026-10-01 — commit `TBD` (AuxRateReader reads Chainlink feeds directly)

Each feed in an aux token's feed chain used to be an `IAuxPriceFeed` wrapper (`ChainlinkAuxPriceFeed`) in front of a Chainlink aggregator. Now `AuxFeed.feed` is the Chainlink aggregator itself, and the reader calls `latestRoundData` and `decimals` on it directly.

- `addAuxToken` and `setAuxTokenFeeds` now expect Chainlink aggregator addresses in `AuxFeed.feed`. A wrapper address no longer works: it has no `latestRoundData`, so the listing reverts.
- The selectors and the ABI do not change: the field is still encoded as `address`.
- The price checks are the same, but a non-positive price now reverts with `ARR: bad price` instead of the wrapper's `CAPF: bad price`. A stale price reverts with `ARR: bad price`, as before.
- `IAuxPriceFeed` and `ChainlinkAuxPriceFeed` stay in the repo but are not used by the reader.
- For integrators: deploy scripts and admin calls must pass aggregator addresses, not deploy wrappers.
- **Must be redeployed:** AuxRateReader.

---

## 2026-09-30 — commit `TBD` (requestUserLiquidityDecrease reverts instead of doing nothing)

`requestUserLiquidityDecrease` used to return without doing anything when the request made no sense. The transaction succeeded, but no exit happened and no event was emitted. Now these calls revert.

- `E_31` when `lp_amount_points` is zero or above `1e18` (100%).
- `E_30` when the caller holds no LP.
- The share is checked first, so a caller with no LP and a bad share gets `E_31`.
- The selector and the ABI do not change. Valid requests work as before.
- For integrators: a frontend or script that sends such a call now gets a revert instead of a successful empty transaction.
- **Must be redeployed:** ProtectorV2.

---

## 2026-09-30 — commit `TBD` (Entry fee is rounded down, not the user's LP)

`increaseUserLiquidity` used to round the user's share down and send everything that rounding cut off to the entry fee. When the LP price was inflated, that was up to one whole LP unit: a user who asked for 2 LP at a 0.1% fee got 1 LP and paid the other one as the fee. Now the fee is rounded down and the user gets the rest.

- The user gets `lp_amount - floor(lp_amount * ENTRY_FEE / 1e4)` LP. Before it was `floor(lp_amount * (1e4 - ENTRY_FEE) / 1e4)`. The new amount is the same or one LP unit higher, never lower.
- The entry fee is `floor(lp_amount * ENTRY_FEE / 1e4)`. A deposit where `lp_amount * ENTRY_FEE` is below `1e4` pays no entry fee at all.
- Code `24` (user receives zero LP) can no longer happen while `ENTRY_FEE` is below `1e4`. A very small deposit that used to revert with `24`, such as 1 LP with any entry fee, now goes through and pays no fee.
- The main token charged for the deposit does not change. The platform still pays no entry fee.
- This replaces the rounding described in the 2026-09-28 entry below.
- For integrators: any off-chain calculation of the LP a user receives must use the new formula, or it can be one LP unit too low.
- **Must be redeployed:** ProtectorV2. The ABI does not change.

---

## 2026-09-29 — commit `TBD` (Enum member ALLOWED_WITH_BALANCE_ICREASE_OR_DELTA_LIMIT renamed)

A typo in the `ActionType` enum is fixed: `ALLOWED_WITH_BALANCE_ICREASE_OR_DELTA_LIMIT` is now `ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT`.

- The ordinal does not change and the ABI carries the enum as `uint8`, so the behavior, the deployed contracts and the artifacts in `public/v2/` are not affected.
- Source code that references the old name no longer compiles. Readers and tests outside this repository must switch to the new name. Inside the repository all libraries and the test are updated.
- Older entries in this log keep the old name.
- **Must be redeployed:** nothing. The bytecode of ProtectorV2 and the libraries differs only in the metadata hash.

---

## 2026-09-29 — commit `TBD` (Curve stableswap-NG oracle pools need an allow-list entry)

- `Dev1Reader` has a new constructor parameter `curve_stableswap_ng_factory`, right after `curve_meta_registry`, and a new public getter `CURVE_STABLESWAP_NG_FACTORY`. All later parameters move by one position.
- `CurveLibrary.isPoolAllowed`, `ConvexDepositLibrary.isPidAllowed` and `StakeDAOVaultLibrary.isRewardVaultAllowed` take the factory as a new parameter, right after the meta registry.
- Setting reader data for a Curve pool, a Convex pid or a Stake DAO vault now fails with `E_43` when the underlying pool is a stableswap-NG pool with an oracle-rate coin, or a stableswap-NG meta pool, unless the pool is on the allow-list. This includes pools that worked before, such as weETH/WETH and osETH/rETH. Slots that are already active keep working.
- The allow-list is per chain and starts empty. `CurveLibrary.getAllowedOraclePools(chainId)` returns it.
- If the factory is zero, every Curve pool is rejected, and so is every Convex pid or Stake DAO vault backed by a Curve pool.
- `public/v2/reader-addresses.json` gets a `curveLibrary` field on the next deploy.
- **Must be redeployed:** Dev1Reader libraries (CurveLibrary, ConvexDepositLibrary, StakeDAOVaultLibrary) and Dev1Reader.

---

## 2026-09-28 — commit `TBD` (Entry is priced in LP, minimum LP total supply removed)

`increaseUserLiquidity` used to take an amount of main token and mint `floor(mt_amount * 1e27 / discountFactor)` LP. When the LP price was inflated, the user lost up to one LP unit to rounding. Now the caller asks for an amount of LP and the Protector charges exactly what it costs, rounded up, like `mint` in ERC-4626. The user always gets LP worth what they paid, so the `1e6` minimum LP total supply is no longer needed.

- The first argument of `increaseUserLiquidity(uint256, address, bytes)` is now `lp_amount`: the gross amount of LP to mint, entry fee included. The selector does not change, but callers that pass a main token amount will now mint that many LP.
- The Protector pulls `ceil(lp_amount * discountFactor / 1e27)` main token from the user. The user gets `floor(lp_amount * (1 - ENTRY_FEE))` LP (all of `lp_amount` for the platform), and the rest goes to the pilot and platform as before. Because the user's share is rounded down, the entry fee can be up to one LP unit higher than exact. That unit goes to the pilot and platform, not to other holders.
- The ABI parameter name changes from `mt_amount` to `lp_amount`. `public/v2/ProtectorV2.json` must be rebuilt and synced.
- The TVL check (code `22`) now runs after the confirmer signature check (code `23`) and the zero-charge check (code `25`), so a call that fails several checks may return a different code than before.
- There is no max-payment argument. The user's allowance is the limit: if the LP price rises while the transaction is pending and the charge exceeds the allowance, the transfer reverts. Frontends should approve with some headroom.
- `MAX_MT_TOTAL_TVL` is now checked against the computed main token charge.
- Code `25` now means the main token charge is zero: `lp_amount` is zero, or the discount factor is zero (LP supply exists but NAV is not positive). Without this check, LP would be minted for free in that state. Code `24` (user receives zero LP) stays.
- `MIN_LP_TOTAL_SUPPLY` is removed. Code `33` in `_decreaseUserLiquidity` is gone, so the last holder can always exit fully.
- **Must be redeployed:** ProtectorV2.

---

## 2026-09-25 — commit `TBD` (Maintenance calls must match a hash signed in the same batch)

`maintenanceReaderProd` returned whatever `(ActionType, callee, receiver)` its tables held at execution time. The maintainer could change an entry after the platform signed an emergency batch. The calldata still matched the key and the signature was still valid, so the batch's approvals and `native_value` went to the maintainer's contract.

- `checkReaderData` now accepts exactly 32 bytes instead of always returning `false`. The 32 bytes are `keccak256(abi.encode(ActionType, callee, receiver))`, the hash of the table entry the pilot and platform checked.
- `getActionTypeBySelector` and `getActionTypeByCalldata` hash the entry they are about to return and compare it with `protector.reader_data(reader, contract_index)`. If it does not match, they return `NOT_ALLOWED` and the Protector reverts the batch with `E_41`. A selector entry of type `CALLDATA_VERIFICATION_NEEDED` is not compared, because callee and receiver then come from the calldata table, which is compared.
- New emergency batch layout for label `N`:
  1. `contract_index = 255`, `data = bytes1(N) ‖ hash` — stores the hash and raises flag `N`.
  2. The maintenance call itself under `contract_index = N`.
  3. `contract_index = 255`, `data = bytes1(N)` — deletes the hash and clears flag `N`.
- Raising the flag with a single zero byte does not write a hash. A call opens only if a hash written by a `255` action is present, in this batch or left over from an earlier batch that skipped step 3.
- If a batch needs several different entries under the same label, write the new hash with another `255` action before each call.
- Do not skip step 3. A leftover hash cannot be used without a new confirmer signature from the other role, but the raised flag makes the canary `getTokenBalances` revert every normal batch and every NAV read until it is cleared.
- The comparison reads `reader_data` at the reader's own address. It works only while `maintenanceReaderProd` is registered in the Protector directly, not behind a wrapper.
- The Protector code does not change, but reader addresses are immutable in the Protector (`getProtocolReader` reads them from immutable slots). **An existing Protector keeps the old `maintenanceReaderProd` and stays exposed. Only Protectors deployed with a new `maintenanceReaderProd` instance get the fix.** Table entries do not carry over to the new instance and must be written again.

---

## 2026-09-25 — commit `TBD` (Pendle swaps check the token the router actually uses)

`PendleLibrary.getActionTypeByCalldata` checked `output.tokenOut` when selling PT and `input.tokenIn` when buying PT. The gate only allows `swapType == NONE`, and in that mode the Pendle router ignores those fields. It redeems SY straight into `output.tokenRedeemSy` and mints SY from `input.tokenMintSy`. A pilot could put a tracked token in `tokenOut` to pass the gate and an untracked token (for example stETH) in `tokenRedeemSy`. The protector then received a token that NAV does not count.

- `swapExactPtForToken`: the tracked-token check now runs on `output.tokenRedeemSy`, the token that actually arrives. `output.tokenRedeemSy` must also equal `output.tokenOut`.
- `swapExactTokenForPt`: `input.tokenMintSy` must equal `input.tokenIn`. The tracked-token check on `tokenIn` stays as it was.
- Calldata where these fields differ now gets `NOT_ALLOWED`. Without an aggregator swap, the router cannot convert one token into the other, so any valid call already had them equal. Off-chain code that builds Pendle calldata must set them to the same address.
- No `reader_data` format change, no contract-index change, no selector change. **`PendleLibrary` must be redeployed and `Dev1Reader` relinked against it.** An existing Protector picks up the new reader only through `maintenanceReader.changeReaderImplementation`.

---

## 2026-09-24 — commit `TBD` (FullMath overflow fix in Pancake and Aerodrome)

`FullMath.mulDiv` in the Pancake and Aerodrome copies (`src/interfaces/pancake/libraries/FullMath.sol`, `src/interfaces/aerodrome/core/libraries/FullMath.sol`) no longer reverts with `Panic(0x11)`. The algorithm was written for Solidity 0.7 and depends on multiplication wrapping modulo 2^256. Under 0.8.30, two lines were still checked: `prod0 |= prod1 * twos` and the seed `inv = (3 * denominator) ^ 2`. For some price and liquidity values they overflowed, so a healthy position could make the NAV read revert after an ordinary price move. Both lines are now wrapped in `unchecked`, the same fix the Uniswap copy got in `e110d75`.

- Only these two lines change in each file. After the fix, the two copies match the Uniswap one except for comments and license headers. TickMath, LiquidityAmounts and PositionValue already had the same `unchecked` blocks in all three copies.
- The three copies are still separate files, so a future fix still has to be applied to each of them.
- **Must be redeployed:** `PancakeLibrary` (runtime 11,679 → 11,620 bytes), `AerodromeLibrary` (13,609 → 13,550), and `Dev1Reader` relinked to them. Until then the `dev1Reader` entry in `public/v2/reader-addresses.json` and the library addresses in `deployments/` are stale. The viewer modules `PancakeV3ViewModule` and `AerodromeViewModule` inline `PositionValue`, so they have the same panic until they are redeployed and `public/v2/viewer/` is synced.

---

## 2026-09-24 — commit `TBD` (minimum LP total supply)

After a user enters or exits, the LP total supply must be either zero or at least `MIN_LP_TOTAL_SUPPLY = 1e6` raw LP units. This is a constant: it does not depend on the LP decimals, which the LP token copies from the main token.

- `increaseUserLiquidity` reverts with code `25` if the total supply after the mint and the entry fee distribution is below `1e6`. Normally only a first deposit can hit this. The exception is `initForCCTPTransfer`, which is not checked and can leave the supply between 1 and `1e6`; after that, any deposit that does not lift the supply to `1e6` reverts too.
- `_decreaseUserLiquidity` reverts with code `33` if the total supply after the burn and the exit fee mint to the platform is neither zero nor at least `1e6`. The check applies to both `decreaseUserLiquidity` and the instant path of `requestUserLiquidityDecrease`.
- The check runs after the exit fee is minted, so the rule has no exceptions. The cost: if the last LP holder exits fully and the exit fee is below `1e6`, the exit reverts. With a 0.1% exit fee, this happens when the position is below `1e9` raw LP; for a USDC strategy with a discount factor near 1, that is about 1,000 USDC. `requestUserLiquidityDecrease` gives no way around this: a full exit from a fully liquid strategy always takes the instant path, so it reverts and no `DecreaseRequested` is emitted. That user can still exit partially, or fully once the platform or pilot holds enough LP to keep the supply at `1e6` or above.
- CCTP (`initForCCTPTransfer`, `transferTVLViaCCTPv2AndClearData`) and the HWM fee paths are not checked.
- The ABI does not change: the constant is not public.
- **Must be redeployed:** ProtectorV2.

---

## 2026-09-24 — commit `TBD` (MultiTokenPriceReader removed)

`MultiTokenPriceReader` is removed from the repository.

- Deleted: `src/protocolReaders/MultiTokenPriceReader.sol`, `test/unit/MultiTokenPriceReaderTest.t.sol`, `public/v2/MultiTokenPriceReader.json`, and its line in `[profile.production].artifacts` in `foundry.toml`.
- A new instance can no longer be deployed from this repository. A Protector that already has this reader registered keeps working with it.
- The viewer is not changed. It still looks for this reader by its `getLibraryInfo()` marker through its own `IMultiTokenPriceReader` interface, and shows an empty second basket when no such reader is registered.
- **Must be redeployed:** nothing.

---

## 2026-09-23 — commit `TBD` (flash-loan callback checks every nested action)

The Protector now checks every nested action in an Aave or Morpho flash-loan callback against its own action type, as it does for top-level actions.

- The check block moved out of the `performMultipleActions` loop into `_requireAllowedBalanceChange`, which the loop and the callback both call. The body is the same; the only edit is that `|| _is_emergency_action` was dropped from its `_require`, which was already dead code — the loop skips the call entirely in emergency mode.
- The callback takes a baseline snapshot before its loop and then checks after every action, so `performCallbackActions` can now revert with `E_52`, `E_54` and `E_56`. `E_53`, `E_55` and `E_57` are unreachable there with today's readers: no library returns `ALLOWED_WITH_BALANCE_INCREASE` or `ALLOWED_WITHOUT_BALANCE_DECREASE_AND_NEGATIVE_BALANCE_CHANGE`, and every type a nested action can carry is handled.
- That baseline snapshot prices the whole portfolio, which the callback previously did only for an action carrying `relative_amount_slot_indexes`. `E_60`, `E_61`, `E_62` and `E_64` — a non-positive feed answer, a stale heartbeat, a zero aux rate, a token the strategy cannot price — therefore become reachable inside a flash loan for the first time.
- The per-action cache refresh for `relative_amount_slot_indexes` is gone: the baseline snapshot covers the first nested action and each check refreshes the cache for the ones after it, so the cache is in the same state the old code produced.
- **The callback is checked even under an emergency signature.** Emergency calls still skip every balance check at the top level, including the flashLoan action itself, but a nested action inside the callback is now always measured. An emergency unwind routed through a flash loan can therefore be rejected by a nested check.
- The daily decrease accumulator still takes only the net result of the flashLoan action. Nested actions do not add to it, so one loss is not counted twice.
- Deployed bytecode is 3 bytes smaller, 24,303 to 24,300: the extracted function pays for the new checks.
- **Must be redeployed:** `ProtectorV2`.

---

## 2026-09-23 — commit `TBD` (a zero price no longer values a DEX position at nothing)

`OraclePriceMath` returned zero when it could not price a token, and `fairSqrtPriceX96` passed that zero to `PositionValue.principal`, which folds the position as if it held nothing. The whole loss was silent: the principal vanished from NAV and the exiting user was paid less than their share, with nothing in the trace to show for it.

- `normalizedPriceAux` now requires a non-zero aux rate instead of returning `(0, 0)`. This is the only live source of a zero price today: basket prices come from `getTokensInfo`, where `_getCachedPrice` already reverts with `E_60` on a zero feed answer, so the remaining zero branches in this library (the WETH leg and the main-token leg) are unreachable through the Protector and are left as they are.
- `fairSqrtPriceX96` now requires both normalized prices to be non-zero instead of returning a zero sqrt price. This is the backstop, and it is the line that matters: the damage is done where the zero is consumed, not where it is produced. It covers callers and token types that do not exist yet, including a viewer passing its own price array.
- Both are reverts rather than skips, for the reason already recorded in `accepted-findings.md`: a reader that cannot price a position must stop the Protector, not quietly remove value from it.
- Five readers fold DEX positions through this library — `uniswapV3PoolLibrary`, `uniswapV4PoolLibrary`, `pancakeLibrary`, `aerodromeLibrary`, `uniswapV2Pool` — plus `CurveLpValuation` through `normalizedPriceBySlot`. All of them now revert where they used to report a position worth nothing.
- `ProtectorBridge.fairSqrtPrice` in the viewer calls the same function and will now revert in that case rather than return a zero price. Its NatSpec still describes the old contract, where a zero meant "the reader then folds fees only, without the principal"; the reader no longer does that.
- **Must be redeployed:** every reader that links `OraclePriceMath`, and the viewer.

---

## 2026-09-22 — commit `TBD` (every aux token carries price bounds)

An aux rate enters the LP share price one to one, and nothing bounded it: `_rate` multiplied the feed chain and returned whatever came out. A configuration mistake at listing — the wrong feed, the wrong denomination — is wrong by orders of magnitude, and no one would see it. Each aux token now has a gate: a bracket its price must sit inside, checked at listing, at every feed replacement and on every rate read.

- The gate is on the feed-chain product, not on the finished rate. The finished rate is divided by the main token price of one Protector, while the registry is shared by Protectors with different main tokens; the chain product is the token's price in its own denomination and does not depend on the caller. The loop moved out of `_rate` into `_feedChainProduct`, which is where the check lives, so listing, feed replacement and runtime all go through the same two comparisons.
- `addAuxToken` takes `min_price` and `max_price` before `feeds`. There is no unbounded state: a token cannot be listed without a gate, and the listed price must already be inside it.
- `setAuxTokenBounds(aux_index, min_price, max_price)` moves the gate. It deliberately does not check the current price, so it keeps working when the price has left the bracket or a feed has gone stale — that is the recovery path, and it must not be possible to brick it.
- Bounds are given as a price with 18 decimals — `1e18` is one unit of the denomination — and stored pre-scaled to `AUX_RATE_SCALE`. The conversion happens once, on write, where an absurd value overflows in front of the admin instead of on a hot read. `getAuxTokenBounds` divides back exactly and exists for external monitoring, which is the other half of the accepted decision.
- Out of bounds reverts, it does not return a zero rate. A zero would be worse than an outage: `gmxLibrary.sol` prices an aux token as `main_price * rate / AUX_RATE_SCALE` and reports the result as valid, so a zero rate silently values the position at nothing, and `ProtectorV2` only rejects a zero rate when the balance is non-zero.
- The per-feed validation loop in `_setFeeds` is gone, not weakened: `_feedChainProduct` makes the same `"ARR: bad price"` requirement on every feed while multiplying them.
- **Accept this cost knowingly.** A token that honestly leaves its bracket freezes every non-emergency pilot action on any Protector that has the slot activated, because `_loadAuxRates` prices every active flag whether or not the token is held. NAV, deposits and user exits freeze on top of that only where the Protector actually holds the token, or held it earlier in the same transaction — `ProtectorV2.sol` reads the rate only for a non-zero balance. Both last until the registry admin moves the gate, and a reward token doubling in a week is not a rare event. Emergency actions still work — `_loadAuxRates` sits inside `if (!_is_emergency_action)` — so pilot and platform can still unwind a position while reads are down; ordinary user exits cannot. Set the brackets wide, in multiples rather than percent.
- Replacing feeds on an approved slot must now land inside the same gate, so a chain cannot be swapped for one with a materially different price. What remains is substitution within the bracket, which is bounded by its width.
- **Must be redeployed:** `AuxRateReader`. `ProtectorV2.AUX_READER` is immutable, so this reaches a strategy only through a newly deployed registry and the Protectors built against it.

---

## 2026-09-22 — commit `TBD` (transient slots are hashes of their own names)

`AUX_RATE_SLOT_BASE = 257`, `AUX_FLOOR_SLOT = 256` and `CALLBACK_CALLER_SLOT = 0xff` were hand-picked numbers. Only the last one was ever close to the price cache: as a `bytes1` it right-padded to `255 << 248`, which is price slot 255, and it stayed clear only because `TOKEN_COUNT <= 16` keeps the cache inside the first sixteen top-byte values. The other two have non-zero low bytes and could not equal `i << 248` for any `i`. What all three shared is that the argument for their safety lived in a comment rather than in the layout itself. Each of the three is now `keccak256` of its own name.

- `AUX_RATE_SLOT` is `keccak256("AUX_RATE_SLOT")` = `0x458c6d1299540f6d58681f1ddc9ab48a07b6f2cfce7c6afc1bd8d77506a5dd3d`, and a rate sits at `AUX_RATE_SLOT + aux_index`. The addition is checked and cannot wrap: the base is far below `type(uint256).max - 255`. `AUX_RATE_SLOT_BASE` is gone.
- `AUX_FLOOR_SLOT` is `keccak256("AUX_FLOOR_SLOT")` = `0xf35be005a9b5cef359cc451dd8f2fa147096251561edf5138db14ee17bf58992`. `CALLBACK_CALLER_SLOT` is `keccak256("CALLBACK_CALLER_SLOT")` = `0xc4a2c8ffad9b22f73242cb8bd55e64c4ec3b8c49dc4c7cd4ef5975d9f562c1a1`, and its type changed from `bytes1` to `bytes32`.
- The 256 slots from `AUX_RATE_SLOT` upwards contain neither of the other two constants, nor OpenZeppelin's `ReentrancyGuardTransient` slot, nor any price slot. A price slot needs 31 zero low bytes, which no hash in this set has.
- The price cache did not move. Token `i` is still read and written at `i << 248`, and `MAX_AUX_TOKENS = 255` and the `TOKEN_COUNT <= 16` check keep their own justifications — the byte-wide `contract_index` and the basket size, not the slot layout.
- Nothing outside `ProtectorV2.sol` ever addressed these slots. No getter returns a slot number, no ABI entry changes, and readers reach an aux rate through `getAuxRate`, never by slot. No integrator has to do anything; this is logged because the previous move of the aux slots, on 2026-09-03, is logged here too.
- The exact spelling matters. solc evaluates `keccak256("NAME")` at compile time, but wrapping the literal in `abi.encode` or `abi.encodePacked` defeats that: the string is then emitted into the runtime code and hashed on every single slot access. Both wrapped forms were built and measured before this one was kept. Deployed bytecode grew by 167 bytes, from 24,136 to 24,303, which is a 32-byte constant where a `PUSH1`/`PUSH2` used to be.
- This supersedes one sentence in the entry of 2026-09-03: "Rates now sit at `aux_index + 1` in the low bytes, where a price slot can never land." Rates no longer live in the low bytes at all, and that sentence was already off when it was written — the code placed them at `257 + aux_index`.
- **Must be redeployed:** `ProtectorV2`. Transient state lives inside a single transaction, so there is no migration and no mixed-layout window.

---

## 2026-09-21 — commit `TBD` (disabling an aux token no longer stops the Protector)

`is_enabled` in `AuxRateReader` used to be read by exactly one function out of four. `_rate` returned zero for a disabled token, so `getAuxRate` reverted with `"ARR: no price"`, while `getAuxTokens`, `getTokenBalances` and the batch `getAuxRates` ignored the flag and kept reporting the token as usual. A Protector therefore received a balance it could not price, and `_getMainTokenTotalBalanceWithTracking` reverted on it. That takes down the whole NAV, and with it deposits, exits, `chargeRegularHWMFees`, every non-emergency pilot action, and `requestUserLiquidityDecrease`, which reads NAV before any branch — so a user could not even join the withdrawal queue. The trigger was disabling a token that a Protector still held, which is the obvious reaction to a feed going stale.

- `_rate` no longer returns zero for a disabled token. The rate is computed from the feeds as usual, so a token that a Protector has already activated keeps being priced and counted for as long as that slot exists, whatever the registry admin does with the flag and whatever the balance is. Disabling is an administrative decision, not a breakage, and it no longer removes value from anyone's NAV.
- `checkReaderData` now returns `false` for a disabled token. That is what the flag does from now on: a disabled token cannot be taken into a new reader-data slot. The stored state of a slot that already holds it does not change, and it keeps being priced and counted. One consequence to know about: the aux reader is the one reader whose activation payload is validated even when it carries no data (`ProtectorV2.sol:642`), so re-sending the activation action for an already-active slot of a disabled token now reverts with `E_43`. The slot survives that revert untouched; only an idempotent "re-arm every aux slot" batch has to skip disabled tokens. Clearing a slot never calls `checkReaderData` and is unaffected.
- A broken feed still reverts every time, everywhere: `_rate` requires a positive price within its heartbeat, and `_require(_aux_rate != 0, 62)` in `ProtectorV2` remains the net behind it. There is no silent zero. The way out of a broken feed is unchanged — the registry admin repoints the feeds with `setAuxTokenFeeds`, or pilot and platform clear the aux slot with a signed emergency action, which returns before any NAV work and therefore still executes while NAV is down.
- The flag itself is still not readable from outside: `is_enabled` lives in an `internal` array and no getter was added. What a caller can observe is `checkReaderData`, which now answers `false` for a disabled token.
- A registry admin can no longer take down the NAV of a strategy by flipping one flag. That admin is shared by every Protector connected to the reader, so this is a reduction in blast radius, not only a bug fix.
- This supersedes three older statements in this log that described the flag as stopping accounting or exits: the Curve entry of 2026-09-17 ("`getAuxRate` reverts and the whole balance read reverts with it"), and the reader-gate entry's claims that a disabled aux token makes a Morpho or Fluid position "no longer reported" and that a position "cannot be unwound through the reader until the token is enabled again", including the Aerodrome unstaking note. The last two were already inaccurate about the mechanism before this change: the gates run through `findPriceSlot` → `getAuxTokensInfo`, which never looked at `is_enabled`. What actually blocked unwinding was the NAV revert, and that is what this change removes.
- **Must be redeployed:** `AuxRateReader`. Note that `ProtectorV2.AUX_READER` is immutable, so this fix reaches a strategy only through a newly deployed registry and the Protectors built against it; already deployed Protectors keep talking to their existing registry and keep the old behaviour.

---

## 2026-09-21 — commit `TBD` (a queued GMX deposit is valued net of both GMX fees)

A GMX deposit is asynchronous: the Protector creates the order, a GMX keeper executes it in a later block. `performMultipleActions` measures balances only inside its own transaction, so the step from "order at face value" to "GM valued net of the exit fee" happened in a block where the Protector does nothing. The NAV dropped there silently: nothing was checked against the per-action delta limit and nothing was added to the daily accumulator. On the Arbitrum WETH/USDC market the step is 16.4 bps — 7.00 entry fee, 7.00 exit fee and about 2.4 of price impact.

- `GmxLibrary` no longer credits a queued deposit at face value. `initialLongTokenAmount` and `initialShortTokenAmount` are multiplied by `(1e30 - DEPOSIT_FEE_FACTOR) * (1e30 - WITHDRAWAL_FEE_FACTOR) / 1e30`, so the order is worth the GM it will mint. Both factors are read from the GMX DataStore under the negative-impact key (`false`), the conservative one the withdrawal side already used, and both must be below `1e30` or the read reverts with `"GMX: fee factor"` — the deposit key can now revert it too.
- The NAV of a strategy with a queued deposit is lower by that amount for as long as the order sits in the queue. 14 of the 16.4 bps — the two fees — are now recognised in the Protector's own transaction, where the delta limit sees them and the daily accumulator records them. The rest is price impact: it is still unmodelled, so the valuation still moves a little in the keeper's block, in either direction. Measured against `getDepositAmountOut` on the live WETH/USDC market, the new valuation of a 100 USDC order sits 3.5 bps below what GMX would actually pay, because that order improves the pool balance and earns the cheaper fee and a positive impact; an order that worsens the balance leaves us optimistic by the impact instead.
- In the reader, nothing changed for a queued withdrawal or for a GM balance: both were already net of the exit fee. In the viewer both did change — see below.
- `minMarketTokens` / `minLongTokenAmount` / `minShortTokenAmount` are still not required by the action gate, so the impact in a keeper block is still not bounded on a skewed market.
- `GmxViewModule` has caught up with the reader on fees and moves to 1.1.0. It applies `WITHDRAWAL_FEE_FACTOR` to the GM balance, to queued withdrawals and to the long/short legs it displays, and both factors to queued deposits, in the reader's order of operations so that the fold matches wei for wei. It applied none of them before, so its numbers stood above the reader's on any GM position and `matchesReader` was false there. When a factor cannot be read the module reports nothing for that market rather than reverting as the reader does.
- Two older viewer gaps are untouched and still make `matchesReader` false in their cases: `_pendingDeposits` keeps one long and one short token address per market, so two queued deposits into the same market with different input tokens fold into the last one; and `getMarket`, `getMarketTokenPrice` and `totalSupply` are still called outside a `try`, so a market whose index token the basket cannot price is passed to GMX with a zero price and may revert the whole module, where the reader simply skips that market.
- **Must be redeployed:** `GmxLibrary` (runtime 14,434 → 14,746 bytes) and `Dev1Reader` relinked to it (24,237 bytes, unchanged); `GmxViewModule` (11,568 → 12,392 bytes), after which `public/v2/viewer/GmxViewModule.json` must be synced.

---

## 2026-09-17 — commit `TBD` (Curve, Convex and Stake DAO accept aux tokens)

Curve pools can now hold aux registry tokens. `CurveLpValuation`, which Curve, Convex and Stake DAO (vaults over Curve pools) share, used to look a pool coin up in the basket only and price it through the basket config. It now finds the coin in the basket or in the aux registry (`findPriceSlot`) and prices it with `OraclePriceMath.normalizedPriceBySlot`, the same way the Uniswap, Pancake and Aerodrome libraries do.

- `checkReaderData` for Curve pools, Convex pids and Stake DAO vaults over Curve pools accepts a pool whose coins are basket tokens with a price feed or active aux tokens. Before, every coin had to be a basket token.
- LP valuation (stableswap and cryptoswap) prices an aux coin through `protector.getAuxRate`. Its decimals come from `token.decimals()`, because an aux token has no `TokenConfig`. A synthetic aux token cannot match a pool coin, because `getAuxTokensInfo(false)` hides it.
- This replaces the "Curve basket-only" notes in the 2026-09-08 aux entry and in the reader-gate entry below.
- The unused `CoinAccounting.token_indexes` field and `_tryFindIndex` were removed.
- If an aux token that a held Curve LP depends on is disabled, `getAuxRate` reverts and the whole balance read reverts with it, as for the other DEX libraries.
- `CurveViewModule` still lists basket coins only, so the viewer leaves the aux coin out of such a position.
- **Must be redeployed:** `CurveLibrary` (runtime 10,908 → 11,570 bytes), `ConvexDepositLibrary` (11,742 → 12,404), `StakeDAOVaultLibrary` (13,963 → 14,287), `Dev1Reader`.

---

## 2026-09-17 — commit `TBD` (aux registry holds synthetic tokens; GMX prices aux tokens)

The aux registry can now hold a synthetic token, the same way the Protector's basket does: a price-only address with no contract behind it, such as the index token of a GMX synthetic market. GMX valuation and the GMX action gate now accept aux tokens next to basket tokens.

- `AuxRateReader.addAuxToken` takes two new arguments: `addAuxToken(token, is_synthetic, token_decimals, is_usd_denominated, feeds)`. For a regular token, `token_decimals` must equal `token.decimals()` or the call reverts with `ARR: decimals`. For a synthetic token, the value is stored as given, because there is no contract to ask.
- `AuxTokenConfig` has a new `is_synthetic` field.
- **Aux lists take a `with_synthetic` flag** (`true` means "include synthetic tokens"):
  - `AuxRateReader.getAuxTokens(flags, with_synthetic)`. With `false` it returns `address(0)` in the slot of a synthetic token.
  - `ProtectorV2.getAuxTokensInfo()` became `getAuxTokensInfo(bool with_synthetic)` and passes the flag to the aux reader. Both functions gained an argument, so their selectors changed and an old caller reverts. A web2 caller must pass `false` to get the previous result.
  - `ProtectorV2.getTokensInfo` is unchanged and still takes `no_synthetic`, so the basket and aux flags have opposite polarity.
- Protector accounting, `BalanceAccumulator` and `AaveLibrary` call `getAuxTokensInfo(false)`, so a synthetic aux slot looks like an inactive one (a slot whose flag is not set): a synthetic aux token is never a token that can be held, swapped into or deposited, the same as a synthetic basket token under `getTokensInfo(..., true)`. The slot keeps its index, and `getAuxRate` still prices it.
- `getTokenBalances` skips synthetic tokens instead of calling `balanceOf` on them.
- `GmxLibrary` no longer talks to the aux reader directly: it calls `protector.getAuxTokensInfo(true)` and takes a token's aux index from its position in that list, and it prices the token with `protector.getAuxRate`. Only the Protector calls the aux reader. Every `IAuxRateReader` implementation needs the new `getAuxTokens` signature.
- GMX: when a token is not in the basket, `GmxLibrary` prices it through the aux registry: the main token's GMX price times the aux rate. This applies to the market's index, long and short tokens. The action gate accepts the same set: basket tokens (synthetic entries included) or active aux tokens, synthetic ones included. This replaces the "basket only" GMX rule in the previous entry and the note that GMX was "deliberately left basket-only" in the earlier aux entry.
- `GmxViewModule` still prices the basket only, so the viewer shows no price for a GM position that depends on an aux token. No other view module supports aux either.
- **Must be redeployed:** `ProtectorV2` (runtime 23,988 → 24,136 bytes, 440 left under EIP-170; `public/v2/ProtectorV2.json` must be synced), `AuxRateReader`, `GmxLibrary`, and every reader and external library that calls `getAuxTokensInfo` directly or through `BalanceAccumulator` (`Dev1Reader`, `Dev0Reader`, `nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2` and the libraries they link). A Protector's `AUX_READER` is immutable, so the new `ProtectorV2` works only with the new `AuxRateReader`; with an older aux reader the `getAuxTokens` call reverts, and the whole balance read reverts with it. New readers call `getAuxTokensInfo(bool)`, so they revert against an old Protector.

---

## 2026-09-17 — commit `TBD` (reader gates accept only basket or aux tokens)

Reader libraries now reject an action or a slot when the token it touches is neither a basket token nor an enabled aux registry token. Balance accounting sees nothing outside those two lists, so such tokens could enter a protocol or leave the Protector without being counted. The check treats native ETH as WETH, the same way the Protector counts it.

- Aave `supply`, `borrow`, `withdraw`, `repay`: the `asset` argument is checked. Before this change only `onBehalfOf`/`to` were checked.
- Aave and Morpho `flashLoan`: aux registry tokens are now accepted. The previous entry said these accepted basket tokens only; that no longer holds.
- Compound Comet: `checkReaderData` rejects a comet whose base token is not accounted. `supply` and `withdraw` check the `asset` argument.
- Euler Lend: an `EVC.batch` with any item addressed to the vault (including `disableController`) requires the vault's `asset()` to be accounted. Euler Earn, Morpho Earn and Fluid fToken actions require the vault's or fToken's `asset()` to be accounted.
- Morpho Market: `checkReaderData` rejects a market unless both its loan token and its collateral token are accounted. Fluid T1: `checkReaderData` rejects a vault unless both its supply token and its borrow token are accounted. These two are checked only when the slot is set. If an aux token is disabled later, the slot stays, and its position is no longer reported.
- Pendle `swapExactTokenForPt` / `swapExactPtForToken`: the `tokenIn` / `tokenOut` must be accounted, and so must the market's SY asset, or, when the asset is not, the SY's `yieldToken()`. This is the same fallback `addTokenBalances` uses.
- Exits are gated too (Aave `withdraw`/`repay`, Compound `withdraw`, Euler, Morpho Earn and Fluid fToken withdrawals). If an aux token is disabled later, a position in it cannot be unwound through the reader until the token is enabled again.
- Uniswap Universal Router (`0x00`, `0x08`, `0x10`), Pancake and Aerodrome (`0x00`, `0x08`): the output token (the last token of the path, or the V4 output currency) must be accounted. Uniswap and Pancake V3 paths must now have a valid length (20 + 23·n bytes, n ≥ 1).
- LiFi `swapTokensSingleV3ERC20ToERC20` / `swapTokensMultipleV3ERC20ToERC20`: the `receivingAssetId` of the (last) `SwapData` must be accounted, and an empty `SwapData[]` is rejected.
- Uniswap V3, Pancake and Aerodrome `mint` / `increaseLiquidity`: both pool tokens must be accounted (`token0`/`token1` from the mint parameters, or from `positions(tokenId)` for an increase).
- Uniswap V4 `modifyLiquidities`: `MINT_POSITION` and `INCREASE_LIQUIDITY` require both pool currencies to be accounted (native ETH counts as WETH). The increase check sits in the same helper `checkReaderData` uses, so a V4 position whose currencies are not accounted can no longer be registered either.
- Uniswap V2 `addLiquidity` / `removeLiquidity`: `tokenA` and `tokenB` must be accounted.
- Pancake MasterChef staking (`safeTransferFrom`, `withdraw`, `harvest`) does not check CAKE.
- Aerodrome gauge `deposit` / `withdraw` / `getReward` require the gauge's `rewardToken()` to be accounted.
- Stake DAO: `checkReaderData` now rejects a vault over a non-Curve asset unless that asset is accounted; before, such a vault was accepted unchecked. `deposit` / `withdraw` do not check the reward token.
- GMX `multicall`: `createDeposit` requires `initialLongToken` and `initialShortToken`, and both `createDeposit` and `createWithdrawal` require the market's index, long and short tokens, to be basket tokens (synthetic basket entries count, aux tokens do not, because GMX valuation prices the basket only). A `sendTokens` pre-fund call must send a basket token for a deposit, and the slot's own GM market token for a withdrawal. `GmxLibrary.getActionTypeByCalldata` takes new `data_store` and `reader` arguments.
- If an Aerodrome gauge reward token is not accounted, or its aux entry is disabled later, unstaking is blocked as well, and the position stays staked until the token is accounted again.
- Curve and Convex pools are unchanged: registration already requires every coin of the underlying Curve pool to be a basket token. The same holds for Stake DAO vaults over Curve pools.
- Swap minimum outputs (`amountOutMinimum`, `_minAmountOut`) are still not checked.
- **Must be redeployed:** the external libraries `CompoundCometLibrary`, `EulerLendLibrary`, `EulerEarnLibrary`, `MorphoEarnLibrary`, `MorphoMarketLibrary`, `FluidVaultT1Library`, `FluidFTokenLibrary`, `PendleLibrary`, `LiFiLibrary`, `PancakeUniversalSwapRouterLibrary`, `AerodromeUniversalSwapRouterLibrary`, `UniswapV4PoolLibrary`, `UniswapV2Pool`, `PancakeLibrary`, `AerodromeLibrary`, `StakeDAOVaultLibrary`, `GmxLibrary`, and the readers `Dev1Reader`, `Dev0Reader` and `nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2` (the Aave, Uniswap swap and Uniswap V3 pool code is compiled into them). The addresses in `public/v2/reader-addresses.json` are stale until then.

---

## 2026-09-17 — commit `TBD` (chargeRegularHWMFees moved back into ProtectorV2)

`chargeRegularHWMFees` lives in `ProtectorV2` again, and it no longer goes through the `fallback` into `ProtectorExtension`. Until now the extension kept its own copy of the HWM fee and fee distribution code, and the two copies had already drifted apart once (the pilot and platform exemption from master reached only the protector's copy). There is now only one copy, the one in `ProtectorV2`.

- `chargeRegularHWMFees(address[])` is back in the `ProtectorV2` ABI and is no longer in the `ProtectorExtension` ABI. The selector did not change, so calls encoded with either ABI still reach the same code.
- Six functions still go through the `fallback`: `initForCCTPTransfer`, `transferTVLViaCCTPv2AndClearData`, `handleReceiveFinalizedMessage`, `toggleActiveState`, `toggleWhitelisted`, `approvePilotOrPlatformChange`.
- Behaviour, error codes (`E_70` for the cooldown) and events did not change. The call is a little cheaper, because the delegatecall and the external reads of `LP_TOKEN`, `HWM_FEE`, `HWM_FEE_PROPORTION` and `REGULAR_HWM_FEE_COOLDOWN` are gone.
- `ProtectorV2` runtime grew from 23,644 to 23,988 bytes (588 bytes left under EIP-170). `ProtectorExtension` shrank from 8,519 to 6,756 bytes.
- **`ProtectorV2` produces different bytecode and must be redeployed.** `public/v2/ProtectorV2.json` was synced again.

---

## 2026-09-17 — commit `TBD` (master merged into audit-protector: Aave flash loan, Morpho flash-loan index 227, pilot and platform fee exemptions)

- The Aave `executeOperation` callback from master reverts with `E_71` when the flash loan was not initiated by the Protector itself. master used `E_66`, which on this branch already means that the callback caller is not the recorded one. The shared callback body keeps this branch's codes: `E_66` (wrong caller) and `E_67` (callback data does not call `performCallbackActions`).
- The Aave and Morpho flash-loan checks accept only strategy (basket) tokens. Aux registry tokens cannot be flash-borrowed, even though Aave supply and borrow no longer check the asset on this branch.
- The pilot and platform HWM fee exemption from master now also applies in `ProtectorExtension`, where `chargeRegularHWMFees` runs on this branch. Without it, the pilot could still charge the platform an HWM fee through `chargeRegularHWMFees`, and the platform could do the same to the pilot.
- An Aave flash loan that only pays the premium is rejected with `E_56`. On this branch an action with no increase may lose only the rounding floor. master accepted it, so master's `test_PerformMultipleActions_AaveFlashLoanWithoutReaderData` was removed. A flash loan whose callback grows any token (for example a leverage loop) is checked against the delta limit as before.
- `Dev1Reader.getLibraryInfo` has 31 entries and no `override`, as on this branch.
- `public/v2/reader-addresses.json` keeps this branch's addresses and still has no `cctpLibrary` entry. They do not match the merged code: `Dev1Reader`, `Dev0Reader`, `nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2` and `MorphoMarketLibrary` must be redeployed. The readers master deployed with the flash-loan changes are not listed here, because they do not contain this branch's changes.
- `public/v2/CctpLibrary.json` and `public/v2/maintenanceReader.json` stay deleted. The other `public/v2` ABI files were rebuilt from the merged code.

---

## 2026-09-16 — commit `TBD` (Aave V3 flash loan added; ProtectorV2 gains an executeOperation callback)

Aave V3's multi-asset `flashLoan(address,address[],uint256[],uint256[],address,bytes,uint16)` is now an allowed action on the existing Aave contract index (`2` in both `Dev0Reader` and `nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2`). Unlike Morpho markets, that index never carried any `reader_data`, so nothing had to be moved: activate it with the usual one-byte `0x00` payload and the flash loan works. No new contract index, no shrunk range, no reader dispatch change — `AaveLibrary` is shared, so both readers pick it up.

- **`ProtectorV2` now exposes `executeOperation(address[],uint256[],uint256[],address,bytes) returns (bool)`.** Aave calls it on the borrower and requires it to return `true`, where Morpho's `onMorphoFlashLoan` is a void callback. The shared body of both callbacks moved into a private helper; the Morpho path is unchanged in behaviour.
- **`ProtectorV2` produces different bytecode and must be redeployed.** Already deployed instances cannot take an Aave flash loan at all — the callback simply does not exist on them, so the pool's call reverts the whole transaction. This is the main difference from the Morpho flash-loan change, which was reader-only.
- New revert reason `66` (`71` on audit-protector after the 2026-09-17 merge): the flash loan was not initiated by the Protector itself. Aave lets the caller name an arbitrary `receiverAddress`, and the existing callback-caller slot already rejects anything arriving outside one of our own actions. Reason `66` covers the narrow remainder: a third party starting its own loan with the Protector as receiver while our slot is still armed to the same pool.
- The reader now rejects every Aave action when the configured pool address is `address(0)`, which is the case on Robinhood Chain. Previously such a call landed on `address(0)`, succeeded silently and was reported to the pilot as executed. This also closes the same hole for the pre-existing `supply`/`borrow`/`withdraw`/`repay` actions.
- The reader rejects the action unless: `receiverAddress` and `onBehalfOf` are the Protector, `assets`/`amounts`/`interestRateModes` are the same non-zero length, every amount is non-zero, every asset is one of the strategy's tracked non-synthetic tokens, the callback payload starts with `performCallbackActions.selector`, and — most importantly — **every `interestRateModes` entry is `0`**. A non-zero rate mode tells Aave to leave the borrow as an open debt position instead of repaying it.
- **Aave charges a premium, Morpho does not.** It is `FLASHLOAN_PREMIUM_TOTAL` (5 basis points, i.e. 0.05%, on every V3 pool checked, but a governance parameter — read it from the pool, do not hard-code it) and it rounds **up**. The Protector must hold the premium and approve `amount + premium`, and every flash loan is therefore a guaranteed small TVL decrease that counts against both `ACTION_BALANCE_DELTA_LIMIT` and `ACCUMULATED_DECREASE_LIMIT`.
- Two internal refactors were needed to fit the new callback under the EIP-170 limit: `_getMainTokenTotalBalanceWithTracking` and `_convertToMainToken` now cache repeatedly-read immutables in locals, and `_convertToMainToken` folds its two mirror-image USD/ETH branches into one. Both are behaviour-preserving; the resulting contract is 24,476 bytes, 26 bytes smaller than before this change despite the added callback.

---

## 2026-09-16 — commit `TBD` (Morpho flashLoan moved to its own contract index 227)

`flashLoan(address,uint256,bytes)` used to be accepted on every Morpho market index, 220 through 227. Both validation entry points in `MorphoMarketLibrary` start by requiring a non-empty 32-byte market id in `reader_data`, which is correct for `supplyCollateral` / `borrow` / `repay` / `withdrawCollateral` but wrong for a flash loan: in Morpho Blue `flashLoan` is a method of the singleton and is not tied to any market, and the flash-loan branch decoded the market id and then never used it. The practical cost was that a pilot who only wanted to borrow had to spend one of the eight market slots on an allow-listed market they did not need.

- The Morpho market range is now **220-226, seven slots instead of eight**. Any integration that stored a market id in slot 227 must move it to a free slot in 220-226.
- **Index 227 is now the Morpho flash-loan index.** It takes no `reader_data` at all: activate it the same way as Permit2 or Merkl, with `contract_index = 255` and `data = 0xE3 0x00`. `checkReaderData` returns `false` for it by design, so no protocol data can be written to it.
- `flashLoan` is **no longer accepted on indexes 220-226**. Calls that used to work there now return `NOT_ALLOWED`. Move them to index 227.
- The flash-loan calldata checks are unchanged in substance: non-zero amount, non-zero token, callback data starting with `performCallbackActions.selector`, and the flashed token must be one of the strategy's tracked non-synthetic tokens.
- Index 227 reports no balances. This matters in one place: when an action produces no increase in any token, `ProtectorV2` falls back to an action-filtered total as the base for the delta limit. That total always includes the Protector's own wallet balances and only narrows the protocol-held half to the action's index, so for index 227 the base is the wallet balances alone, where the old market index also contributed its collateral minus debt. The base is therefore smaller than before, not zero, and the delta limit is correspondingly tighter. In leverage loops and unwinds at least one token always grows, so `_increase > 0` and this fallback is not reached at all.
- **`Dev1Reader` and `MorphoMarketLibrary` produce different bytecode and must be redeployed.** Already deployed instances keep the old behaviour.

---

## 2026-09-16 — commit `TBD` (the protector deploys its own extension contract)

The CCTP and admin functions were moved out of `ProtectorV2` into a second contract, `ProtectorExtension`, reached by `delegatecall` (that move was commit `040d449`). `ProtectorV2` now creates that contract inside its own constructor, so its address can no longer be passed in or set by hand.

- `Config` no longer has the `extension` field. The `ProtectorV2` constructor ABI changed, and any deploy script or test that filled that field must drop it.
- `ProtectorExtension` is no longer its own file. It lives in `src/ProtectorV2.sol`, above `contract ProtectorV2`. `src/ProtectorExtension.sol` is deleted, so imports of it must point at `src/ProtectorV2.sol` instead. The contract code itself did not change.
- Every protector deploys its own extension instance. Two protectors never share one, and the address is a `CREATE` from the protector, so it cannot point at the wrong contract.
- Deploying a protector costs about 1.7 million gas more, because the extension code is deposited in the same transaction.
- These seven functions are still called on the protector address with the same selectors, through the protector's `fallback`: `initForCCTPTransfer`, `transferTVLViaCCTPv2AndClearData`, `handleReceiveFinalizedMessage`, `toggleActiveState`, `toggleWhitelisted`, `chargeRegularHWMFees`, `approvePilotOrPlatformChange`. They are not in the `ProtectorV2` ABI, so a caller needs the `ProtectorExtension` ABI to encode them.
- Why this was needed: a protector deployed from `040d449` got `EXTENSION = address(0)`, because no deploy script ever set `config.extension`. A `delegatecall` to an address with no code returns success, so all seven functions silently did nothing instead of reverting. That is no longer possible.

---

## 2026-09-15 — commit `TBD` (Pilot and platform no longer pay HWM fee; platform no longer pays entry fee)

Pilot and platform receive their fees as newly minted LP, but their HWM was never raised for those mints. The HWM fee therefore treated all of their fee income as profit. When the platform exited, 15% of its fee LP was burned and half of it went to the pilot, and the same happened in reverse when the pilot exited. Either role could also call `chargeRegularHWMFees` with the other role's address and take that cut at any time. The platform also paid the entry fee on its own deposits, and part of it went to the pilot. Regular users were never affected: the LP burned and the LP minted were equal, so the discount factor did not change.

- `_chargeHWMFeeAndUpdateHWM` now charges zero HWM fee when the user is `pilot` or `platform`. Their HWM is still raised to their current NAV, so the exit accounting works exactly as before.
- `increaseUserLiquidity` now charges zero entry fee when the user is `platform`. The pilot still pays the entry fee, and it is still split between the pilot and the platform.
- The exit fee is unchanged: the platform does not pay it, the pilot and users pay it to the platform.
- `HWMFeeCharged` is no longer emitted for the pilot or the platform. `HighWaterMarkUpdated` still is.
- For integrators: a platform deposit now mints more LP, and pilot and platform exits no longer lose LP to the HWM fee. Any off-chain calculation of expected payouts must drop the HWM fee for both roles and the entry fee for the platform.
- **`ProtectorV2` produces different bytecode and must be redeployed.** Already deployed instances keep the old behaviour.
- Still open: the exemptions follow the current `pilot` and `platform` addresses. After `approvePilotOrPlatformChange`, the old address is treated as a regular user, and it pays all fees again.

---

## 2026-09-14 — commit `TBD` (the aux reader became a registry managed by its own admin, and aux prices come through feed wrappers)

The aux reader is now a registry of aux tokens that its own admin can change on a live chain. A Protector picks which registry tokens it uses with the usual reader activation action.

- `AuxRateReader` takes only an admin address in its constructor. The admin should be a multisig, and it is neither the pilot nor the platform. The admin address cannot be changed after deployment.
- The admin adds a token with `addAuxToken(token, is_usd_denominated, feeds)`, replaces the feed chain and the denomination of a token with `setAuxTokenFeeds`, and turns a token off or on with `setAuxTokenEnabled`. A token keeps its index forever and cannot be removed or replaced by another address. The registry holds at most 255 tokens.
- Every price source is plugged in through a wrapper that implements `IAuxPriceFeed.latestPrice()`. It returns the price, its decimals and the update time. `ChainlinkAuxPriceFeed` wraps a Chainlink feed. The reader stores a heartbeat for every feed in the chain and checks it.
- When a token or a feed chain is set, every feed must return a price above zero that is not stale, otherwise the call reverts.
- `IAuxRateReader.getAuxTokens()` is now `getAuxTokens(bytes32 flags)`. The list is as long as the registry, and a token the Protector did not activate comes back as the zero address. `ProtectorV2.getAuxTokensInfo()` passes the Protector's activation flags, so readers and libraries only count activated aux tokens.
- A feed of an activated token that returns zero or a stale price makes `getAuxRates` and `getAuxRate` revert with `ARR: bad price`, and a failing wrapper makes them revert with its own error. `ChainlinkAuxPriceFeed` reverts with `CAPF: bad price` on a price at or below zero. Every non-emergency batch of a Protector that activated such a token reverts, even if it holds none of it, until the admin fixes the feed or turns the token off, or the token is deactivated with an emergency action.
- A token turned off by the admin gets rate 0 from `getAuxRates`, so the Protector does not pin it and keeps working if it holds none of it. `getAuxRate` reverts with `ARR: no price` for it, so every balance read of a Protector that holds it, directly or inside a pool position, reverts until the admin turns it back on or the token is moved out with an emergency action.
- Activating an aux token (`contract_index = 255` on the aux reader, data = the index plus one zero byte) is now checked by the aux reader's `checkReaderData`. The index must be in the registry, the data must be exactly that one zero byte, and the token must not be a strategy token of the Protector, otherwise `E_43`. Deactivation is not checked.
- `ProtectorV2` no longer reads the aux list in its constructor. `E_20` (an aux token is also a strategy token) is gone, because that rule is now checked on activation, and `E_18` now only means that `aux_reader_index` points past the reader list. `getAuxRate` no longer reverts with `E_63`; it returns 0 for a token that is not activated or not in the registry.
- Admin changes apply to every connected Protector right away. Only rates already pinned in the current transaction stay fixed until it ends. A token activated in the middle of a batch is priced live.
- To deploy: a feed wrapper for every feed, a new `AuxRateReader`, `addAuxToken` calls from the admin, then a new `ProtectorV2`. `public/v2/ProtectorV2.json` must be synced again.

---

## 2026-09-10 — commit `TBD` (master merged into audit-protector: CctpLibrary follows the audited CCTP rules, callback error codes moved)

- `CctpLibrary` now follows the same CCTP rules as the audited inline code it replaced. `initTransfer` no longer requires an empty LP supply (`E_80` is gone), and it folds every listed user into the confirmation hash, including users whose new LP balance is zero, so the hash matches the one `burnAndHash` builds on the source chain. The confirmation signatures (`E_82`, `E_94`) and the transfer deadline (`E_95`) are still checked inside `ProtectorV2`.
- `CctpLibrary.deploymentMarker()` is now `keccak256("ProtectorV2.CctpLibrary.v2")`. The `cctpLibrary` addresses already listed in `public/v2/reader-addresses.json` are v1 libraries with the old rules. `DeployProtectorV2Enhanced` refuses to link them, so a new library must be deployed before the next Protector.
- The flash-loan callback from master reverts with `E_66` (caller is not the recorded callback caller), `E_67` (callback data does not call `performCallbackActions`), `E_68` (`performCallbackActions` not called by the Protector itself) and `E_69` (a nested action writes reader data or carries a donation). master used `E_62`–`E_65`, which on this branch already mean aux pricing errors.
- The Morpho flash-loan callback from master is new here. `ActionType` gains `ALLOWED_WITH_CALLBACK_AND_BALANCE_DELTA_LIMIT` (ordinal 9, appended at the end). `ProtectorV2` gains `onMorphoFlashLoan` and `performCallbackActions`. `MorphoMarketLibrary` accepts `flashLoan(address,uint256,bytes)` only when the callback data calls `performCallbackActions` and the borrowed token is a strategy token; aux tokens are rejected, because the Protector does not count an aux token held on the contract. To use it, redeploy `MorphoMarketLibrary`, relink and redeploy `Dev1Reader`, and deploy a new `ProtectorV2`.
- Nested callback actions use this branch's relative amount layout: cache index in byte 23, points in the low 64 bits, `1e18` is 100%.

---

## 2026-09-09 — commit `TBD` (Pendle PT falls back to the SY yield token when the asset cannot be priced)

`PendleLibrary.addTokenBalances` always reported a PT position in the SY's EIP-5115 asset. When the strategy could not price that asset, the Protector rejected every balance read with `E_64` as soon as the PT balance was above zero. `PT-stETH-30DEC2027` (`0x3428…bBe3b`) hits this on any strategy that holds wstETH: its SY reports `asset = stETH`, and wstETH is only its yield token.

- The asset is checked first, against the strategy tokens and the aux registry. If it is found, nothing changes.
- If the asset is not found but the SY's `yieldToken()` is, the PT is valued with `min(spot, 15-min TWAP)` of `getPtToSyRate`, converted to the yield token with `ISYToken.previewRedeem`, and reported under the yield token address.
- If neither is found, the asset is reported as before and the read still fails with `E_64`.
- A reverting `previewRedeem` makes the balance read revert. The position is not skipped.
- `ISYToken` gained `previewRedeem(address,uint256)`.
- `PendleLibrary` and `Dev1Reader` bytecode changed. Redeploy the library and relink `Dev1Reader`.
- `PendleViewModule` still values PT through the asset only, so its reader comparison reports a mismatch for positions valued through the yield token.
- Test coverage: `testPendle_PT_wstETH_Buy_AssetNotTracked`.

---

## 2026-09-08 — commit `TBD` (Dev1Reader and its twenty libraries report by address, and Dev1Reader was broken)

`Dev1Reader` and `MultiTokenPriceReader` now declare `IProtocolReaderV2` and return
`(IERC20Extended[] tokens, uint256[] amounts, bool[] is_debt)`. All twenty protocol libraries behind
`Dev1Reader` report token addresses instead of writing into a slot-indexed `uint256[]`.

**`Dev1Reader` was not merely unmigrated, it was broken in production.** `maintenanceReaderDev` had already
moved to the address format and forwards `getTokenBalances` straight through, so it decoded a three-tuple out
of Dev1Reader's two-tuple returndata. Every balance read through it produced nonsense, which
`ProtectorV2` rejected as `E_56` — a balance delta far past the limit. That is `getDiscountFactor`, so
deposits, redemptions and `performMultipleActions` were all failing on any strategy wired to `Dev1Reader`.
Nineteen test files were red on arrival. This change is the repair.

**The external boundary forced a different shape than Dev0Reader uses.** The two libraries behind
`Dev0Reader` are `internal`, so they are inlined and a `Balances memory` accumulator can be passed by
reference. All twenty Dev1Reader libraries are `external`, deployed separately and reached by DELEGATECALL,
which ABI-encodes its arguments — memory is not shared and a mutation would be lost. Making them `internal`
is not an option either: `Dev1Reader` is 23,718 bytes against a 24,576 limit, and it carries nineteen
libraries. So each library returns a `BalanceReport` — one uniform struct, the same for all twenty — and the
reader folds it with `accumulator.addAll(...)`, one line per protocol. It is cheaper than what it replaces:
the old shape shipped a 32-word array across the boundary in *both* directions on every call, where a report
carries one to three entries back and nothing in.

**A token outside the basket and the aux registry is a denial of service, not a rounding error.**
`ProtectorV2._resolveSlot` reverts with `E_64`, which takes `getDiscountFactor` with it and bricks entry,
exit and every non-emergency action. Until now the thing standing between the protocol and that outcome was
a lookup miss: nineteen libraries each carried a private copy of `_tryFindIndex`, and failing to find a token
was what kept it out of the answer. That is a lot of load-bearing weight on an accident.

`BalanceAccumulator.addBalance` filters unaccounted assets and reverts with `BAL: debt token` on unaccounted debt.
Protocol libraries still validate position-level accounting.

**Aux tokens now count in seventeen protocols.** The nineteen copies of `_tryFindIndex` collapsed into one
`priceSlot`/`findPriceSlot` in `BalanceAccumulator`, which walks the basket and then the aux registry —
so Uniswap V4, Pancake, Aerodrome, Uniswap V2, Compound, Euler, Fluid, Morpho, Pendle and the Convex and
StakeDAO reward paths accept an aux token wherever they previously accepted only a basket one.
`OraclePriceMath.normalizedPriceBySlot` was added for the four call sites that took a `uint8` basket index
and were therefore blind to aux.

Two are deliberately left basket-only. Curve, because `CurveLpValuation.isPoolValuable` requires a
`price_feed`, which an aux token does not have; and GMX, because it needs a whole `TokenConfig` — feed,
decimals, heartbeat — to price a token, and aux tokens are priced through the aux reader instead.

**Position accounting fixes.** Morpho reports collateral and debt together. Curve valuation checks
whether each coin has a configured accounting slot before using the resolved index.

**Test suite.** Every fork test now pins a block. None did before, so a failure could not be told apart from
the market moving — during this work the same assertion failed at 5.53% and passed on re-run minutes later
with no code change. `IDevProtocolReaderV2` moved to the three-tuple, thirteen copies of
`_findAmountByTokenIndex` now look a token up by address, and roughly sixty destructuring sites moved.
One assertion was loosened: `UniswapV3AuxTokenTest` compared oracle-priced amounts against pool-priced
deposits within 5%, which is a claim about the market, not the code; it is 10% now. `LiFiDevReaderTest` is
the one file left floating: it replays hardcoded aggregator calldata whose slippage floor only clears near
chain head, and pinning it made all three of its tests revert on `Min return not reached`. Verified by
unpinning — it passes 3/3 at head.

The tests also read balances from `Dev1Reader` directly rather than through the maintenance reader. That
was a workaround introduced by `c4ebfc4`, when `maintenanceReaderDev` had moved to the three-tuple and
`Dev1Reader` had not, so the call no longer type-checked through the interface. Reaching past the
maintenance reader had a side effect nobody noticed: `Dev1Reader` keys `reader_data` by `msg.sender`, so a
direct call from a test looks the data up under the test's own address and finds nothing. With the formats
back in agreement the workaround is unnecessary, and these call sites revert to the pre-`c4ebfc4` form —
through the maintenance reader, the way `ProtectorV2` reaches a reader in production.

What breaks: `Dev1Reader.getTokenBalances` and `MultiTokenPriceReader.getTokenBalances` changed return type,
so every off-chain decoder must be regenerated. `getTokenBalancesByAddress` is deleted from both — it had no
callers anywhere and was absent from the published ABI. All twenty library `addTokenBalance(s)` signatures
changed. `DEBT_BALANCE_OFFSET` is no longer imported by any reader or library.

Deployment: the bytecode of `Dev1Reader` and all nineteen libraries changes, so
`deploy-dev1reader-if-needed.sh` will see hash drift and redeploy on every chain. Any live Protector holding
an old `dev1Reader` address must be re-pointed — though note that such a Protector is already reverting on
every balance read, so it is not a working deployment being disturbed. `public/v2/` also needs a re-sync:
`Dev0Reader.json` still publishes the *old* packed shape, having never been re-synced after that migration.

Size: `Dev1Reader` 23,486 to 23,718 bytes, so 858 under the limit — it gained aux support across seventeen
protocols for 232 bytes, because nineteen inlined `_tryFindIndex` copies left with it.

At this release, the Viewer handled basket tokens only. Aux positions could therefore produce a
Viewer mismatch. The historical fork tests also recorded an expired Pendle fixture and a Convex
partial unstake that reverted with `E_56`.

---

## 2026-09-07 — commit `TBD` (one shared accumulator, not one return shape per library)

The libraries write into a caller-owned `Balances` struct again instead of each returning its own shape.
`src/protocolReaders/libraries/BalanceAccumulator.sol` holds the struct — parallel `tokens`, `amounts`,
`is_debt` plus a fill `count` — and three file-level functions attached to it with `using ... global`:
`allocateBalances` sizes the arrays from the reader's capacity, `addBalance` folds one entry in, `toArrays`
cuts the arrays to `count` and hands them back.

**This is shared memory, not shared slots, and the difference is the whole point.** The slot array removed
earlier today made a library name a position by number: basket asset at `i`, basket debt at
`DEBT_BALANCE_OFFSET + i`, aux above that. A library had to know the layout, and a drifting debt boundary
misplaced a balance silently. `addBalance` takes a token address and a debt flag; nothing in a library names
an index, and the accumulator decides where the entry lands. Reintroducing the buffer does not reintroduce
the numbering.

Why it was worth doing at all: the return-shape design cost more at every call site than it saved. Aave
returned three parallel arrays, Uniswap V3 four scalars, so each reader unpacked each library differently —
four to six lines where the old buffer took one. The merge helper `_add` was copied verbatim into both
readers and would have become a third copy in `Dev1Reader`, which has twenty library call sites waiting.

What breaks: `AaveLibrary.addTokenBalances` and `UniswapV3PoolLibrary.addTokenBalance` changed signature for
the second time today. Both now take `Balances memory` as their first argument and return nothing; the four
`return (token0, amount0, token1, amount1)` early exits in the Uniswap library are bare `return`s again.
Only `Dev0Reader` and `nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2` call them, and both moved. The
external `IProtocolReaderV2.getTokenBalances` ABI is untouched — still
`(IERC20Extended[], uint256[], bool[])` — so `ProtectorBridge`, the viewer modules and every test that goes
through a reader are unaffected.

What it gives up. A library now holds a memory pointer to every entry accumulated before it, so it could in
principle overwrite a neighbour's figure; under the return shape it could only produce its own numbers. That
is the same degree of trust the slot array required, and these are all in-repo internal libraries. The
guarantee that matters is untouched: `amounts` is `uint256` and debt is a separate flag, so there is still no
way for a library to express a netted balance.

Capacity is unchanged at `2 * (TOKEN_COUNT + aux registry size)` and is tight rather than slack — it is
reached exactly when every basket and aux token carries both a supply and a debt on Aave. `addBalance` does
not bounds-check: a library that ever books a token outside the basket and the aux registry overruns by one
and dies on `Panic(0x32)`. Nothing can reach that today, because `ProtectorV2._resolveSlot` rejects such a
token anyway, but the next lending library to be migrated is the place to check it.

`assembly ("memory-safe")` was tried on the length trim in `toArrays` and reverted: it moves enough onto the
stack elsewhere to break `PositionValue.positions` with a stack-too-deep at `via_ir`. The block stays
unannotated, as it was in the readers it came from.

What it costs: `Dev0Reader` went from 17,571 to 17,385 bytes and
`nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2` from 17,625 to 17,439 — the same 186 bytes each.

Gas moves in both directions, measured on a pinned OP fork so the two runs see one state. Every reader call
pays a few hundred more: `_add` was a private function with the three arrays in its own scope, and
`addBalance` reads their pointers out of a memory struct instead. One `getTokenBalances` costs about +570 to
+950, and an action that measures balances before and after pays it twice — the router swaps are a flat
+1,890. Against that, the Aave path drops 26,728 in
`NativeUnWrap_Aave_US3Pools_USUniRouter_Permit2::test_PerformMultipleActions_AaveSupplyBorrowRepayWithdraw`,
because the library stopped allocating three `basket + aux` arrays per call and copying the two registries
into them. Over that suite's twenty-one tests the total is 26,888,001 to 26,879,695, a net 8,306 cheaper; a
strategy that never touches Aave sees only the small increase. The `_add` copies are gone from both readers,
and Aave stopped allocating three intermediate arrays per call.

Verified on a fork this time — the RPC endpoints came back. `UniswapV3AuxTokenTest`, `AuxRateReaderTest`,
`AuxDebtBalanceTest`, `AuxRegistryCeilingTest` and `ProtectorV2BalanceDeltaTest` pass. `Dev0ReaderTest`
(6 failures) and `NativeUnWrap_Aave_US3Pools_USUniRouter_Permit2.t.sol` (1) fail identically on `b5e042c`
without this change, so they are not caused by it. `UniswapV3AuxTokenTest` forks at head rather than a
pinned block, so its 5% assertions flake when the OP/WETH market moves between runs.

---

## 2026-09-07 — commit `TBD` (Aave counts aux tokens, and an unaccounted debt closes with it)

`AaveLibrary.addTokenBalances` walks the aux registry after the basket, so an aux token supplied or borrowed
on Aave is reported like any other. The reader needed no change at all: it already folds whatever the library
returns through `_add`, keyed by address. That is the payoff of dropping the slot array — the last time this
was tried, the same feature meant threading a dynamic debt boundary into the library and a silent
misplacement if it ever drifted. There is no boundary now.

The Aave balance report now includes the matching debt for borrowed aux tokens.
This release covered reporting. The September 17 reader-gate change added asset validation for Aave actions.

Reader capacity is now exactly `2 * (TOKEN_COUNT + aux registry size)` rather than that bound with slack —
Aave fills both halves of it, Uniswap only the asset half, and `_add` merges, so the count cannot pass it.

What it costs: `getReserveTokensAddresses` now runs once per aux token as well as per basket token, on every
balance read, whether or not the strategy has an Aave position in any of them. At the two or three aux tokens
a strategy actually configures this is noise; on a large registry it is the dominant cost of the call and
wants the resolved addresses cached in `reader_data` before the registry grows. `Dev0Reader` went from 17,394
to 17,571 bytes.

Fork tests were unavailable at the time of this change.

---

## 2026-09-07 — commit `TBD` (Dev0Reader and its libraries account by address, not by slot)

The array a reader handed its protocol libraries was indexed by slot: basket assets at `i`, basket debt at
`DEBT_BALANCE_OFFSET + i`, aux above that. The reader then translated those numbers back into token addresses
on the way out, and the protector resolved the addresses again into its own cells. Address, slot, address,
cell — three translations for one fact. The middle two are gone.

The accounting moved into the readers. Each one allocates parallel `tokens`, `amounts` and `is_debt` arrays
and folds entries in with a private `_add` that merges only when the token address **and** the debt flag both
match — so two Uniswap positions holding the same token fold into one figure while an asset can never fold
into a debt. Amounts stay `uint256`, which is what leaves no way to express a netted balance at all.

The libraries stopped writing into a shared buffer and now return what they found. `AaveLibrary` hands back
the strategy's token list with a supply and a debt per token, kept apart rather than netted.
`UniswapV3PoolLibrary` hands back a position's two legs as token amounts. Both keep their `addTokenBalance(s)`
names, which the other eighteen libraries also use. Neither knows a
slot number any more, and `DEBT_BALANCE_OFFSET` and `AUX_BALANCE_OFFSET` are gone from both readers and from
Aave. `AaveLibrary.getATokens` went with them: it had no callers and still built the old packed index word,
so it was a working example of the format the change removes.

One index survives, and it is worth being precise about why. `uniswapV3PoolLibrary._findSlot` is now
`_priceSlot`: `OraclePriceMath.fairSqrtPriceX96` decides between the basket price and the aux rate by slot
number, and that function is shared with the Pancake, Uniswap V4 and Aerodrome libraries plus
`ProtectorBridge`. Changing its signature would break four call sites outside this reader, so the number
stays — but it now selects an oracle leg and addresses nothing.

**Entry order changed.** The answer used to come out in slot order; it now comes out in the order libraries
wrote it — Aave by strategy-token index, then each Uniswap position's two legs. Nothing in `src/` depends on
the order, and the assertions in `UniswapV3AuxTokenTest` that did were rewritten to look an amount up by token
address instead of by position.

Capacity is `2 * (TOKEN_COUNT + aux registry size)`: every token a reader can name is either a strategy token
or an aux token, and each can appear once as an asset and once as a debt. It is an upper bound with slack, not
a tight one — no library reports an aux debt today, so that quarter goes unused. The slack is deliberate, so
that a lending library learning about aux tokens does not quietly need a wider array. Overrunning it panics on
the write rather than landing in a neighbour's entry.

What breaks: `AaveLibrary.addTokenBalances` and `UniswapV3PoolLibrary.addTokenBalance` kept their names but
changed signature — they return instead of writing, so every call site had to move.
Only `Dev0Reader` and `nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2` call them, and both moved. Readers
still on the slot array — `Dev1Reader`, `MultiTokenPriceReader` — are untouched and still cannot declare the
interface.

What it costs: `Dev0Reader` grew from 17,223 to 17,394 bytes, the price of the merge scan, which each of the
two readers carries. `ProtectorV2` is
unchanged at 27,431, still 2,855 over the EIP-170 limit.

Still not verified on a fork: the RPC endpoints have been unreachable across these sessions, so no Aave
position, no aux token and no Uniswap V3 aux leg has been exercised by a running test. Only the mock suites
pass, and they reach none of these paths.

---

## 2026-09-07 — commit `TBD` (a reader's balances are unsigned again, with debt marked by a flag)

`IProtocolReaderV2.getTokenBalances` returns `(IERC20Extended[] tokens, uint256[] amounts, bool[] is_debt)`.
The signed array it briefly used is gone. The reason is the one recorded on 2026-08-03, when the same array
went from `int256[]` to `uint256[]` in the packed format: with a signed array a library can write
`balances[i] -= debt`, the asset and the debt net inside the reader, and the gross debt never becomes a
negative entry — so it never reaches `negative_balance_hash`, and clearing a leveraged slot passes both halves
of the `E_55` check while TVL is overstated by the debt that just left the accounting.

Moving to addresses had quietly given that back. The readers in the tree were never at risk — their internal
accumulator is still `uint256[]`, so `-=` still underflows — but the guarantee had moved from "the type makes
it impossible" to "our readers happen not to do it". A reader written against the interface could net and
return one signed number per token, and nothing would object. Now there is no way to spell a negative in the
return, and recording debt means adding a magnitude and setting the flag beside it.

`ProtectorV2` reads the flag rather than the sign, and its loop is the shape it had before addresses: hash the
magnitude into `negative_balance_hash`, then negate before adding to the running total. The hash preimage is
unchanged — it always packed the positive magnitude.

A side effect worth knowing. The packed and address formats share a selector, and a packed answer used to
decode into the address format cleanly in one degenerate case: a reader whose only balance sat in token slot
zero packed `indexes` to zero, which decoded as an empty token array beside a full amount array, so every
balance was dropped without a revert. With three return values that case no longer decodes — the third offset
is read from the amount array's length and lands unaligned, so the decode reverts. The window is closed as a
consequence of the shape, not by a check.

What breaks: every reader implementation and anything decoding a reader's answer off-chain. Migrated:
`AuxRateReader` (every entry is an asset, so its flags are always false), `Dev0Reader`,
`nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2`, both maintenance readers, and `ProtectorBridge`. The two
readers still on the packed format are unaffected, being already unable to declare the interface.

What it costs: `ProtectorV2` runtime grew from 27,234 to 27,431 bytes, so it is 2,855 over the EIP-170 limit
rather than 2,658. `AuxRateReader` lost 27 bytes and `Dev0Reader` two, since both stopped range-checking a
cast that no longer exists.

---

## 2026-09-04 — commit `TBD` (the aux half of a reader's slot array grew to the whole registry)

A reader's balance array used to be a fixed sixty-four slots split four ways, sixteen each. The aux quarter
was the odd one: the basket's sixteen come from the protector itself, which holds tokens in sixteen immutable
pairs, but the aux sixteen were only symmetry — and they stopped matching anything on 2026-09-03, when the
registry went to 255 and the window did not follow. A Uniswap V3 position whose leg was aux token seventeen
was unreachable no matter how the registry was configured.

The array is now `AUX_BALANCE_OFFSET + 2 * aux_count` long: basket assets and debt as before, then the aux
registry twice, assets first and debt right after. `AUX_DEBT_BALANCE_OFFSET` and `BALANCE_SLOT_COUNT` are gone
— where aux debt starts depends on the registry, so the reader computes it and no constant can state it.
`Dev0Reader` and `nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2` both moved, and their adapters index with
`uint256` because a full registry puts the last slot at 542, past what the old `uint8` counter could reach.

`uniswapV3PoolLibrary._findSlot` lost the sixteen-token bound and the `V3: aux slot overflow` revert added
earlier the same day; it returns `uint16` now, because `AUX_BALANCE_OFFSET + 254` does not fit a byte. The
same widening runs through `OraclePriceMath.fairSqrtPriceX96`, whose two slot arguments are `uint16`. The aux
index it hands to `normalizedPriceAux` stays `uint8` — that is the slot minus the offset, and it never passes
254.

The aux registry also stopped being fetched inside the library. `_findSlot` used to call
`getAuxTokensInfo()` once per pool token, so every position pulled the whole registry over the wire twice;
`addTokenBalance` now takes the list as a parameter and the reader reads it once per call. It needs no debt
boundary — a position has no debt, so the library only ever writes the aux asset half.
On a large registry that was the dominant cost of reading a position.

What breaks: any reader that allocates its own balance array must size the aux half from
`getAuxTokensInfo().length` instead of assuming sixteen, and anything that imported `BALANCE_SLOT_COUNT` or
`AUX_DEBT_BALANCE_OFFSET` must be rewritten — nothing in the tree still did. `AaveLibrary` is untouched: it
writes the basket half only.

What this does not fix: no other protocol library knows about aux tokens yet, so a position in Uniswap V4,
Pancake, Aerodrome, Uniswap V2 or any lending market still drops out of the balance entirely when one of its
tokens is aux. Uniswap V3 is the only path where an aux leg counts, and now it counts for the whole registry.

Not verified on a fork: the RPC endpoints were unreachable, so `UniswapV3AuxTokenTest` and the two reader
suites did not run. Only the mock-based tests were exercised, and `AuxRegistryCeilingTest` does not reach the
aux path at all — it never activates the reader, so `_flags` is zero and the registry is skipped.

---

## 2026-09-04 — commit `TBD` (an aux token's feed chain is capped at three again)

`AuxTokenConfig` is back to `feed1`/`feed2`/`feed3` plus `heartbeat_minutes1..3`, reverting the array form
introduced on 2026-09-03. The arrays bought a chain longer than three hops, and that turned out to be worth
almost nothing: `_rate` only has to reach USD, because the USD to main-token leg is `_mainTokenLeg`'s job and
sits outside the chain. Two hops cover the ordinary case, three cover the exotic one, and the log's own
warning still stands — the value is multiplied hop by hop and `Math.mulDiv` reverts around six BTC-scale ones.

What the arrays cost was real. `aux_tokens = configs`, a single compiler-generated copy, had become a
hand-written loop pushing every token and every feed one at a time. Storage went from a flat five slots per
token — address plus two bytes in one, three feeds in three, three `uint16` heartbeats packed into one — to
six for a two-hop chain, scattered across keccak-derived regions instead of lying next to each other.

The validation the arrays added is not an argument for them. Neither shape ever failed quietly: a zero
`feed1` reverts inside `_applyFeed` when the decode of an empty return hits it, and a forgotten heartbeat
makes every price stale, both at construction. The arrays introduced one new way to be wrong — two arrays of
different lengths — and then added a `require` against it.

The constructor ABI changes again, so tooling that builds `AuxTokenConfig` positionally must be regenerated.
A zero address in `feed2`/`feed3` means "unused" once more. Runtime dropped from 5,818 to 5,060 bytes.
`test_GetAuxRate_ChainLongerThanThreeFeeds` became `test_GetAuxRate_ThreeFeedChain`, and the test for
mismatched array lengths is gone with the thing it guarded.

---

## 2026-09-04 — commit `TBD` (three holes found by review of the format merge)

- Use matching Protector and reader versions when migrating from packed indexes to address-based
  balance reports. Mixed formats can produce incorrect balance reports or revert.
- `ProtectorBridge._compare` now reads address-based reports and resolves tokens against the basket.
  A legacy response can be reported as a mismatch.
- Aux accounting now respects the configured registry capacity and excludes snapshot balances
  from movement totals.

---

## 2026-09-04 — commit `TBD` (one balance method, and it speaks addresses)

`IProtocolReaderV2.getTokenBalances` now returns balances keyed by token address instead of by packed index.
The sign convention it first shipped with was replaced the same day — see the entry above. The packed
`(bytes32 indexes, uint256[] amounts)` pair is gone
from the interface, and so is `IAddressBalanceReader`: readers no longer carry two balance methods, they carry
one. This is a merge of the two formats rather than a new one — the address form is what the previous change
already added under a second name.

Solidity cannot overload on return type, so `getTokenBalances(address,bytes32)` exists in exactly one shape
per reader. That also means the two shapes share a selector. A protector calling the new form on a reader that
still answers the old one gets a packed tuple back, whose first word is a `bytes32` where an array offset was
expected, and the decode reverts. Such a pairing fails loudly, not quietly.

Migrated: `ProtectorV2`, `AuxRateReader`, `Dev0Reader`, `nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2`,
`maintenanceReaderDev`, `maintenanceReaderProd`. `AuxRateReader` lost the guard that rejected an aux index
past sixteen, because nothing packs an index any more.

Not migrated, on purpose: `Dev1Reader` and `MultiTokenPriceReader` keep the packed method, and their
`is IProtocolReaderV2` declaration is commented out because they can no longer honour it. They still compile,
still classify actions, and still answer their own tests. Registering one with a protector is what breaks:
action checks keep working and the first balance read reverts. Migrating them is the next step.

Callers that want the packed form now ask for it through `IDevProtocolReaderV2`, which already declared that
signature. `ProtectorBridge` does this, and so do the fork tests of the unmigrated readers — they reach past
the maintenance wrapper to `reader.reader_implementation()`, which is the same call the wrapper used to make.

Two live bugs fixed along the way.

`nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2` allocated a 32-slot balance array while sharing
`uniswapV3PoolLibrary` with `Dev0Reader`, which allocates 64. The library writes aux legs at slots 32 to 47,
so a Uniswap V3 position with an aux token wrote past the end of the array and panicked, taking every balance
read and therefore every action down with it. The array is now `BALANCE_SLOT_COUNT` and the adapter reads aux
slots the way `Dev0Reader` does.

`uniswapV3PoolLibrary._findSlot` bounded its aux scan to sixteen and returned "not found" beyond it, which
made the library skip the whole position — a silent zero of exactly the kind this audit has been removing. It
now reverts with `V3: aux slot overflow` when a token is in the aux registry but cannot be addressed in the
reader's slot layout. A token in neither registry still skips, as before.

Worth stating plainly: the protector accepts 255 aux tokens, but a reader's slot array still carries only the
first sixteen. That ceiling lives in the reader balance layout, not in the protector, and lifting it is a
separate change.

What breaks: every reader implementation, and any tooling that decodes a reader's balance answer. Runtime is
unchanged for `ProtectorV2` at 27,297 bytes, still 2,721 over the EVM limit; `AuxRateReader` lost 501 bytes,
`maintenanceReaderDev` 375, `Dev0Reader` 263 and the native-unwrap reader 82.

---

## 2026-09-04 — commit `TBD` (the protector reads balances by address only)

`ProtectorV2` no longer understands the packed-index balance format. It calls
`IAddressBalanceReader.getTokenBalancesByAddress` on every reader, unconditionally. The branch that decoded
`bytes32 indexes` plus unsigned amounts is gone, and with it `Config.address_format_readers`, the
`ADDRESS_FORMAT_READERS` immutable and the two constructor checks that guarded the mask. Runtime dropped from
28,930 to 27,297 bytes.

The aux registry bound relaxed as a side effect: a registry above sixteen no longer has to declare the aux
reader in a mask, because the packed window that limited it is not consulted any more. `MAX_AUX_TOKENS` (255)
is now the only ceiling.

Readers keep their packed `getTokenBalances`. Each one gained a hand-written `getTokenBalancesByAddress`
beside it, both built on a shared internal `_collectBalances` so the slot array is walked once and the two
public methods only differ in how they package it — the shape `Dev0Reader` already used. `Dev1Reader`,
`nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2` and `MultiTokenPriceReader` migrated this way.
`maintenanceReaderProd` got a second reverting method: its `getTokenBalances` reverts on purpose, so that
maintenance actions only pass through the emergency path, and the new method has to behave identically.

Writing the layer per reader rather than sharing one translation matters for capacity: a layer built on the
slot array emits every non-empty slot, while anything derived from the packed answer would inherit its
32-entry ceiling.

The viewer is untouched and needs no change. `ProtectorBridge` calls `getTokenBalances` on readers directly,
bypassing the protector, and that method still exists everywhere. Worth knowing for whoever removes it later:
the bridge wraps the call in `try`, and its `catch` reports a mismatch rather than an error, so dropping the
method would degrade every module silently instead of failing loudly.

What breaks: the `Config` ABI changed again, so deployment tooling must be regenerated. A reader registered
with a protector must now implement the address format — a reader that does not will revert when balances are
read, not at deployment. Test doubles that stand in for readers need the adapter too; three did.

Removed `test_AddressFormat_MatchesPackedIndexFormat`, which compared the two formats against each other.

---

## 2026-09-03 — commit `TBD` (the aux registry ceiling went from 16 to 255)

`MAX_AUX_TOKENS` is 255, the most a byte-indexed registry can hold: an aux token is activated through the
`contract_index` byte, which `_activateContractAndStoreReaderData` caps below `type(uint8).max`. Five things
had to move for the higher bound to be correct rather than merely allowed.

Aux rate transient slots moved out of the top byte. They used to be `(aux_index + 16) << 248`, sharing the
byte with token price slots `i << 248`, which overflows into slot zero at index 240. Rates now sit at
`aux_index + 1` in the low bytes, where a price slot can never land.

`_resolveSlot` returns `uint16`. It answers `TOKEN_COUNT + aux_index`, which reaches 270 on a full registry
and silently wrapped in `uint8`.

`IAuxRateReader.getAuxRates` returns `uint8[] indexes` instead of a packed `bytes32`. The packing held 32
entries, and the 33rd underflowed its shift.

`_deltaFloor` no longer walks the registry. It used to `TLOAD` every aux rate on every call, twice per
action — 255 registered tokens cost that whether or not any were held. The floor is now summed once in
`_loadAuxRates` and read back from a single slot.

The packed-index format still addresses only 16 aux slots (`32..47` assets, `48..63` debt), so three guards
now keep a large registry away from it: the constructor rejects a registry past 16 unless the aux reader is
declared in `address_format_readers`; `AuxRateReader.getTokenBalances` reverts on an index past 16 rather
than packing it; and `uniswapV3PoolLibrary` bounds its aux scan to the same window.

That last guard fixes a live bug rather than preparing for one. `_findSlot` returned `AUX_BALANCE_OFFSET + i`
unbounded, so aux index 16 produced slot 48 — `AUX_DEBT_BALANCE_OFFSET` — and an asset would have been booked
as the debt of aux token 0. It was unreachable only because the registry could not hold a 17th token.

What this does not change: a strategy on the packed format still gets 16 aux tokens, and none of the rate
math moved. What it costs beyond bytecode: `_resolveSlot` scans the basket and then the aux registry
linearly, and `getAuxTokensInfo()` returns the whole registry on every balance read, so both scale with
registry size rather than with how many tokens are actually held.

---

## 2026-09-03 — commit `TBD` (readers may report balances by token address; aux got its own cells)

Two changes that belong together.

**Aux tokens now accumulate in their own accounting cells.** `_temp_balances` used to hold one entry per
strategy token, and an aux balance was converted to main token immediately and added to the main token's
cell. Everything aux collapsed into a single number, so a move between two aux tokens — an aux/aux swap, a
rebalance of a position with two aux legs — netted to zero before the protector saw it, `_increase` came out
zero, and the action fell into the `_deltaFloor` branch where `ACTION_BALANCE_DELTA_LIMIT` never applies. Such
an action was rejected at any real slippage. Aux balances now accumulate in native units in cells
`[TOKEN_COUNT, TOKEN_COUNT + AUX_RATE_COUNT)` and are converted once at the end, so they are tracked with the
same resolution as basket tokens. One rounding per token instead of one per reader entry, as a side effect.

**A reader may now report balances keyed by token address.** New optional interface `IAddressBalanceReader`
returns balances keyed by token address — see the newest entry for the shape it ended up with — instead of
32 one-byte indexes packed into a `bytes32`. The wire format no longer caps a reader at 32 entries and no
longer forces the reader to know the slot layout. The protector resolves each address to an accounting slot
and prices it exactly as before, so rates, heartbeats and all TVL arithmetic stay in the core and readers
learn nothing about oracles.

`Config` gained `address_format_readers`, a bitmask: bit i means `protocol_readers[i]` speaks the address
format. Zero — including an unset field — keeps every reader on `getTokenBalances`, so existing deployments
are unaffected. The constructor ABI changed again, so tooling that encodes `Config` positionally must be
regenerated. `AuxRateReader`, `Dev0Reader` and `maintenanceReaderDev` implement both formats; every other
reader is untouched and keeps working through the packed-index path.

New error `E_64`: a reader reported a token that is neither a strategy token nor a registered aux token. It
cannot be priced, so it reverts rather than being counted as zero.

Capacity is now bounded by the registries in the protector — 16 basket plus 16 aux — and no longer by the
return format. Raising that ceiling is a protector-only change and needs no reader migration.

What this costs: `ProtectorV2` runtime grew from 26,363 to 28,411 bytes, so it is 3,835 over the 24,576 EVM
limit and needs an extraction — the CCTP block is the obvious candidate — before it can be deployed.

---

## 2026-09-03 — commit `TBD` (an aux token's feed chain is no longer capped at three)

`AuxRateReader.AuxTokenConfig` replaced the fixed `feed1`/`feed2`/`feed3` plus `heartbeat_minutes1..3` fields
with two parallel arrays, `feeds` and `heartbeat_minutes`. A chain can now be any length, and `_rate` walks it
in a loop instead of testing three optional slots against the zero address.

The constructor ABI changed, so anything that builds `AuxTokenConfig` positionally must be regenerated. A
config that used to pass `address(0)` for an unused feed now passes a shorter array instead; a zero address
inside `feeds` is rejected outright rather than silently skipped, and the two arrays must be the same non-zero
length (`ARR: bad feeds`). Every feed is still probed once at deployment, so a stale or zero-priced feed still
fails construction.

Nothing else changed: the rate math, the `1e45` scale, and the `_mainTokenLeg` conversion on top of the chain
are the same, and a two-feed chain produces exactly the value it produced before.

Two limits are worth knowing rather than enforcing. `rate` starts at `1e45` and is multiplied by each hop, so
a chain of high-priced feeds can overflow — `Math.mulDiv` reverts when it does, around six BTC-scale hops.
And a chain is only as fresh as its stalest feed, so each added hop is one more oracle that can block pricing
for that token, which now reverts the balance read (`E_62`) rather than counting as zero.

---

## 2026-09-02 — commit `TBD` (aux debt slots, aux registry shrank to 16, unpriceable entries revert)

Reader balance slots are now laid out symmetrically: `0..15` basket assets, `16..31` basket debt, `32..47`
aux assets, `48..63` aux debt. `BALANCE_SLOT_COUNT` stays 64, so no reader allocates a larger array and no
balance scan got longer — the aux half was simply split the same way the basket half already was.

The price of the symmetry is that an aux registry now holds at most 16 tokens instead of 32. Both the
`AuxRateReader` constructor and the `ProtectorV2` constructor derive that bound from
`AUX_DEBT_BALANCE_OFFSET - AUX_BALANCE_OFFSET`, so the two can no longer drift apart. A deployment that
configured seventeen or more aux tokens would now be rejected at construction; none exists yet.

A reader entry the protector cannot price is now a revert rather than a silent zero, for assets as much as
for debt. An index past the aux registry reverts with `E_63`, and a registered but unactivated aux token
reverts with `E_62`. Previously such an asset entry counted as zero, which quietly understated the total and
hid the fact that a reader was reporting something the strategy has no rate for; only debt reverted. Aux debt
also feeds `negative_balance_hash`, using the raw slot index (`48..63`) rather than the offset-stripped one,
so it cannot collide with a basket debt entry carrying the same token index.

What this means in practice: an aux token must be activated before a reader can report a balance in it. A
Uniswap V3 position minted with an unactivated aux leg blocks balance reads until the token is activated,
which takes an emergency action because `performMultipleActions` reads balances before it runs anything.
Activate the aux token first and the ordinary path is unaffected.

`getAuxRate` moved its out-of-range check from `E_21` to `E_63`. `E_21` was shared with the whitelist check
in `increaseUserLiquidity` and was unreachable from the balance loop until this change made it reachable.

Nothing writes aux debt slots yet — the lending libraries still look tokens up in the basket only. This
change puts the accounting in place ahead of them.

---

## 2026-09-02 — commit `TBD` (Uniswap V3 positions now count aux tokens)

`uniswapV3PoolLibrary` used to skip a whole position when either pool token was missing from `TokenConfig`,
so such a position contributed nothing to the strategy balance. It now looks the token up in the aux
registry as well, prices it through `getAuxRate`, and folds that leg into the main token slot. A pool where
both tokens are aux works too. `OraclePriceMath` gained `normalizedPriceAux`, and the two token arguments
of `fairSqrtPriceX96` now mean "balance slot" rather than "token index": zero to fifteen still address the
basket, `AUX_BALANCE_OFFSET` and above address the aux registry. The signature keeps its five `uint8`
arguments, so `pancakeLibrary`, `uniswapV4PoolLibrary` and `aerodromeLibrary` pass basket indexes as before
and are untouched.

For a strategy with no aux reader nothing changes: the aux lookup returns empty and the library behaves
exactly as before. For a strategy that does configure one, positions that used to read as zero now report
their real value, so `getMainTokenTotalBalance` and `getDiscountFactor` go up.

Two related behaviour changes in `ProtectorV2`. `_deltaFloor` now also grants a rounding allowance for one
wei of each active aux token — without it, dust in a high unit value aux token such as WBTC blows past the
floor and reverts rounding-class actions with `E_56`. And `getAuxRate` now reverts with `E_21` on an index
past the aux registry instead of returning zero; a silent zero there would read as "this position is worth
nothing". `getAuxRate` still returns zero when aux pricing is disabled entirely.

Other DEX libraries (Uniswap V4, Pancake, Aerodrome, Uniswap V2) and the lending libraries still ignore aux
tokens. They follow in separate changes.

---

## 2026-09-01 — commit `TBD` (Config gained an aux pricing field)

`Config` has one new field, `aux_reader_index`. It enables a new `AuxRateReader`, which prices tokens that
are not listed in `TokenConfig` and folds their value into the main token slot. The protector loads those
rates into transient storage once at the start of `performMultipleActions`, so every reader in the same
transaction sees the same rate.

The field is a position in `protocol_readers` counted from one, not an address: the aux reader is read for
balances like any other reader, and its activation flags can only be written for a listed reader, so the two
references had to point at the same entry anyway. Zero means aux pricing is off, which is also what an unset
field reads as, so existing configs keep behaving exactly as before.

When it is set, the reader's token list must hold between 1 and 32 entries, and no aux token may also appear
in `TokenConfig` — that token would otherwise be counted twice, once by its own slot and once through the
aux reader.

What breaks: the `ProtectorV2` constructor ABI changed, so deployment tooling that encodes `Config` by
position must be regenerated, `public/v2/ProtectorV2.json` included. Code that builds `Config` with named
fields must add the field; code that assigns fields one by one on top of `DeploymentConfigV2` needs no
change. No reader interface changed, so existing readers and their deployments are unaffected.

New public getters: `getAuxRate(uint8)` and `getAuxTokensInfo()`. Aux indexes are positions in the reader's
token list and must stay append-only — reordering that list silently repoints every cached rate.

---

## 2026-08-31 — commit `TBD` (GM positions are valued net of the GMX withdrawal fee)

`GmxLibrary` used to value GM tokens at the gross pool value returned by `Reader.getMarketTokenPrice`. GMX
keeps a swap fee when a withdrawal is executed, so that value was never obtainable. The library now reads
`WITHDRAWAL_FEE_FACTOR` for the market from the GMX DataStore and applies it to both the GM held by the
protector and the GM sitting in the withdrawal vault under an open request.

`getTokenBalances` therefore reports a smaller WETH amount for the same GM position than before. On the
Arbitrum ETH/USD and BTC/USD markets the fee factor is 0.0007, so the reported value drops by 7 basis points
of the GM leg. Nothing else changed: the ABI, the `protocol_data` layout and the contract index map are the
same.

The viewer has not caught up yet. `GmxViewModule` keeps its own copy of the GM valuation, and
`ProtectorBridge.compareWithReader` matches the two vectors wei for wei, so `matchesReader` now returns
false for every protector holding GM and `readerMismatch` shows the fee on the WETH index. Fixing the
module is tracked separately.

---

## 2026-08-28 — commit `TBD` (Exit with a zero share is rejected instead of silently charging the HWM fee)

`_decreaseUserLiquidity` now starts with `_require(lp_amount_points > 0, 31)`. A call to
`decreaseUserLiquidity(0, user)` reverts with `E_31` where it previously succeeded.

The old behaviour was not a no-op. The HWM fee is charged at the top of `_decreaseUserLiquidity`, before
`lp_amount_points` is used for anything, so a zero-share call burned no LP and transferred no main token
but still took the performance fee and raised the user's high-water mark to the current NAV. That is a
charge outside the `REGULAR_HWM_FEE_COOLDOWN` schedule, since the cooldown is only checked in
`chargeRegularHWMFees`, and it did not advance `last_regular_update`. Requiring a non-zero share means every
such crystallisation has to be a real withdrawal to the user. The residual case, where a dust withdrawal
crystallises the whole position, is documented in `accepted-findings.md` together with the monitoring this
depends on.

**What changes for a caller.** Only operator integrations are affected, and only if they call
`decreaseUserLiquidity` with a share of zero. Any caller that used a zero share as a way to trigger fee
collection must use `chargeRegularHWMFees` instead, which is the function that owns the cooldown. The
user-facing `requestUserLiquidityDecrease` is unchanged: it already returned early on a zero share and never
reached the internal function with one. No other revert code, event, or fee amount changes.

---

## 2026-08-26 — commit `TBD` (Per-action balance delta is measured against the move, not against the fund)

`performMultipleActions` bounds the loss of every non-emergency action by comparing
`|increase - decrease|` against a relative base. That base is now derived from the move itself, and the
three action types that use it — `ALLOWED_WITH_BALANCE_DELTA_LIMIT`, `ALLOWED_WITH_BALANCE_ROUNDING`
and `ALLOWED_WITH_BALANCE_ICREASE_OR_DELTA_LIMIT` — share one rule instead of three.


The new rule has three cases. When both legs of the move are visible — something left and something
arrived — the base is the larger of the two, which reduces to "the two legs must agree within the
configured limit": 1% for the delta types, 0.1% for rounding. When nothing arrived, the value left the
tracked accounting with no counterpart and there is nothing to measure it against, so the action is
refused. When nothing left, a pure gain is allowed unless the negative-balance hash changed, i.e. unless
the gain comes from a debt that disappeared. `E_56` remains the only revert code for all three.

On top of that the allowance never drops below the granularity of the measurement itself. One unit of
any token can be off: twice because `_convertToMainToken` truncates on each side of the comparison, and
once because the reader reports that token in its own units. `_deltaFloor` sums that over the tokens
that actually took part — a token with no cached price took no part in this comparison and cannot have
rounded — and the main token contributes its own unit, needing no conversion. A difference at or below
that sum is not treated as a movement of value, in the two-sided case and in the one-sided decrease
alike.

The per-token term matters because the two sides have very different granularity. On a strategy whose
main token has 18 decimals, one unit of a 6-decimal stablecoin is worth about 2e8 main token units, so a
single unit lost by a reader is eight orders of magnitude above anything our own truncation can produce.
That is a real case, not a hypothetical: `testConvex_Unstake` reverted with `E_56` because unstaking
merged two shares of one Curve pool and the reader's decomposition came back one stablecoin unit lower,
with no counterpart on the wallet side.

The floor does not scale with the fund, it is bounded by the composition of the token basket, and it is
orders of magnitude below what the relative limit already allows on any normally sized action. It is
computed only when it can change the outcome — never on a two-sided action that already fits the
relative limit, and never on a pure gain — so a normal action pays about 16 gas for it.

The scoped form of `_getMainTokenTotalBalanceWithTracking` existed solely to compute the old base and
was removed with it. This is internal only — `getMainTokenTotalBalance()` is unchanged.

**What changes for a caller.** Three things.

An outflow larger than the rounding floor without a visible counterpart now reverts with `E_56`.
Set `donation_mt_amount` to cover an outflow such as a native execution fee when the action requires it.

Rounding tolerance is now proportional to the action rather than to the fund. A small rounding action on
a large strategy has a much smaller budget than before — 0.1% of what moved, not 0.1% of NAV. Flows that
relied on the fund-wide tolerance will start reverting with `E_56` and need either a donation or a
different action type. The floor keeps the smallest actions workable: with an 8-decimal main token the
relative limit resolves to zero below 100 units on the delta types and below 1000 on rounding, and the
floor is what covers a one or two unit difference there. With an 18-decimal main token neither the cliff
nor the floor is ever reached in practice.

An action that only increases tracked balances now passes where it used to revert with `E_56`, because
the base is no longer zero. GMX and Pendle were already unaffected either way: `gmxLibrary.sol:139` and
`pendleLibrary.sol:76,91` return `ALLOWED_WITH_BALANCE_ICREASE_OR_DELTA_LIMIT`, whose guard skips the
whole check on a net gain, so the usual 5% donation buffer keeps working.

---

## 2026-08-25 — commit `TBD` (Stake DAO vault slots must match the reader's accountant protocol)

Activating a Stake DAO reward vault slot now also requires the vault's gauge to be registered under the same
protocol id as the accountant wired into the reader. `StakeDAOVaultLibrary._isRegisteredRewardVault` reads
`PROTOCOL_ID()` from `STAKEDAO_ACCOUNTANT` and compares it with the `protocolId` field that
`IProtocolController.gauge()` already returned but the library used to drop.

The reason is that the Stake DAO protocol controller is global: `gauge()` is keyed by gauge address only, and
the protocol id is a field of the record, not part of the key. One controller serves several accountants, while
`Dev1Reader` holds a single immutable accountant. Without the comparison a vault belonging to another protocol
passed slot validation, and its rewards accrued in an accountant the reader never queries, so they were invisible
in NAV and could not be claimed.

**What changes for a caller.** Nothing for current deployments: every accountant in
`script/deploy/Dev1ReaderDeploymentConfig.sol` is the Curve one (`PROTOCOL_ID() = 0xc715e373`), and Curve vaults
keep working on all five networks. An integration that stored a vault of a different Stake DAO protocol (for
example a Balancer vault) is now rejected by `checkReaderData` instead of being accepted and silently losing
its rewards.

---

## 2026-08-25 — commit `TBD` (Fluid smart-vault T2/T3/T4 support switched off)

Fluid smart-vault support is disabled in `Dev1Reader`. The three libraries
`src/protocolReaders/fluidVaultT2Library.sol`, `fluidVaultT3Library.sol` and `fluidVaultT4Library.sol` are
commented out, together with their imports, their four dispatch branches in `Dev1Reader`, their entries in
`script/deploy/DeployDev1ReaderLibraries.s.sol` and `script/deploy-dev1reader-if-needed.sh`, and the T2/T3/T4
tests and helpers in `test/unit/FluidDevReaderTest.t.sol`. Nothing was deleted: this may be restored in the
future, and a restore is just uncommenting those blocks.

This also takes back out the oracle guard added one day earlier in commit `045158b` (the entry below): it was
never deployed, and with the libraries disabled there is nothing left for it to guard.

**What changes for a caller.** Contract indexes 140-147 (T2), 148-155 (T3) and 156-163 (T4) stay reserved and
keep their place in `getLibraryInfo()`, now marked `(disabled)`, but they no longer do anything. Storing
`reader_data` for those indexes is rejected, because `checkReaderData` falls through to `false`. Every action on
them is `NOT_ALLOWED`, because both `getActionTypeBySelector` and `getActionTypeByCalldata` fall through. They
contribute no balance to `getTokenBalances`, because the balance branch is gone. `Dev1Reader` no longer links
against the three libraries, so they are not deployed either.

**Positions opened before this change.** A newly deployed `Dev1Reader` cannot value them and cannot act on them.
A slot that still holds T2/T3/T4 `reader_data` on an already deployed reader keeps whatever is stored, but a
reader deployed from this commit will not accept new data for it. Any such position must be closed on the old
reader before switching, otherwise its value silently disappears from the strategy NAV.

**Fluid fTokens and T1 vaults are untouched.** Indexes 108-123 (fTokens) and 124-139 (T1) keep working, and
their libraries are still built, deployed and linked.

**Viewer not changed.** `src/libraries/protector-viewer/protocol-modules/FluidViewModule.sol` still reads
T2/T3/T4 shapes. It has no compile-time dependency on the disabled libraries and only reports what is already
stored, so it was left as is.

---

## 2026-08-24 — commit `045158b` (Fluid T2/T3/T4 vaults with an unsupported dex oracle are rejected at activation)

`isVaultAllowed` in `fluidVaultT2Library`, `fluidVaultT3Library` and `fluidVaultT4Library` — the helpers behind
`Dev1Reader.checkReaderData` for indexes 140-163 — now also check the vault's dex oracle, not just the vault
itself. A vault whose oracle does not answer the exact getters `addTokenBalances` calls is no longer accepted,
so `reader_data` for it can never be stored.

**Why.** Fluid has shipped more than one generation of dex oracle. Only the current one is read by the balance
code (`dexOracleData()`, plus `dexSmartColSharesRates()` / `dexSmartDebtSharesRates()`, plus
`getDexColDebtOracleData()` for a T4 whose collateral and debt sit in different dex pools). Nothing used to check
that. A vault on an older oracle passed activation, and the failure landed later inside `getTokenBalances`, which
reverts. That call sits under `getDiscountFactor()`, so it blocks entries, exits, fees and every non-emergency
action until an emergency action signed by the second role is used. The check is moved to the one place where a
rejection is cheap.

**What is rejected now.** On Ethereum, 28 of the 80 smart vaults: 19 wired to the older oracle generation
(which exposes `dexSmartColOracleData()` / `dexSmartDebtOracleData()` instead), 2 FLUID staking vaults wired to
a static oracle that has no dex getters at all, and 7 vaults with no oracle set. On Arbitrum, Base and Polygon
nothing is rejected — every smart vault there is on the current oracle generation. This was checked against all
four chains: the guard's answer matches, vault by vault, whether the balance path resolves.

**Not changed.** The balance math, the accepted vaults, the `reader_data` format (still `abi.encode(vault,
nftId)`, 64 bytes), and the index ranges are all untouched. `addTokenBalances` still reverts on a broken oracle;
it is now a backstop rather than the first line of defence.

**Known gap.** The check runs when `reader_data` is stored. If Fluid later points an already-activated vault at
an oracle of another shape, the balance path can still revert; the guard cannot see that in advance.

---

## 2026-08-21 — commit `TBD` (protocol readers revert on broken state instead of valuing a position at zero)

Every `addTokenBalances` in `src/protocolReaders/` used to answer an anomaly the same way: `return balances`,
which silently prices the position at zero. That number feeds `getDiscountFactor()`, so a reader that quietly
broke made a depositor buy LP cheap and an exiting user leave with less than their share, and nobody saw a
failure. The balance path now reverts on states that mean the library or its stored handle is broken, and the
checks that could never be true were deleted.

**Reverts that used to be a silent zero.** A stored `reader_data` payload of the wrong length, a handle that
decodes to the zero address or a zero market id, a Convex pid whose `poolInfo` no longer resolves, a Curve pool
whose LP total supply or `get_virtual_price()` is zero, coin decimals above 36, a zero `stored_rates` entry, a
cryptoswap pool with fewer than two or more than three priced coins, an all-zero pool balance sheet, a Uniswap V2
pair with zero total supply or empty reserves, a Fluid vault whose smart-collateral / smart-debt flavour does not
match the library reading it, a Pendle market whose SY asset type is not `TOKEN`, and an Aerodrome position that
reports itself staked without a gauge. Each one is now a `require` with a short prefixed message, so a broken
reader stops the Protector instead of misreporting TVL.

**Two states still skip quietly, on purpose.** An index can be flagged active with no payload at all —
`ProtectorV2._activateContractAndStoreReaderData` sets the bit for a one-byte zero payload without storing
anything — and a reverting reader would make that state permanent, because the balance sweep runs before and
after the very action that would clear the flag. An empty slot therefore still returns the balances untouched.
A slot with no position yet (zero shares, zero liquidity, zero token id, a burned or transferred NFT) is also
normal and still skips.

**Known gap, unchanged for now.** When a position's token is not in the Protector's token config,
`_tryFindIndex` reports it as not found and the position is still valued at zero instead of reverting;
`CurveLpValuation` does not even look at the flag and would attribute the value to token index 0. Only the
Curve family validates the token list at activation time. This is left as is deliberately and will be fixed
separately.

**Dead checks removed.** `ProtectorV2._getCachedPrice` rejects a non-positive Chainlink answer (`E_60`), so a
configured token's price is never zero. Every `prices[i] == 0`, `normalizedPrice(...) == 0` and
`fairSqrtPriceX96(...) == 0` branch was unreachable, including the Pancake and Aerodrome fallback that added
only the owed fees and dropped the principal. Also removed: duplicated zero-address tests after an early
return, the second `market == address(0)` in `pendleLibrary` and `gmxLibrary`, the zero-address tests on
`Dev1Reader` immutables inside `gmxLibrary`, and the `data.length < 4` / booster / `reader_data` re-checks in
`getActionTypeByCalldata`, which `ProtectorV2` only reaches after `getActionTypeBySelector` has already proven
them. The hook check in `uniswapV4PoolLibrary.addTokenBalance` went the same way: `checkReaderData` rejects a
hooked pool at activation and a position's pool key cannot change afterwards — `PositionManager` writes
`poolKeys[poolId]` once and never overwrites it — so the balance path can only see a hookless pool. The test
that pinned the old skip behaviour, `test_GetTokenBalances_HookedPosition_SilentlySkipped`, mocked the position
manager into lying about its own storage and was removed with the check.

**All touched libraries produce different bytecode and must be redeployed, with `Dev1Reader` relinked.**
No library signature, contract index, or `reader_data` payload layout changed, so `Dev1Reader` itself and every
stored handle stay valid.

---

## 2026-08-18 — commit `TBD` (Curve LP is valued from the invariant instead of spot reserves)

The position is now valued as `min(price per peg unit) * D`, where `D = get_virtual_price() * lp_total_supply` and our share of it is simply `lp_balance * get_virtual_price() / 1e18`. Swaps do not move `D`, so composition is no longer an input to the valuation at all. This is the same idea `uniswapV2Pool` already uses with the `x * y` invariant.

**Balances now land on one token index instead of being spread across the pool's coins.** The library picks the coin with the lowest price per peg unit and adds the whole position there. The total main token value is the same to within a few hundredths of a percent, but anything that reads per-token protocol balances for the Curve indexes sees a different distribution — including a pilot that addresses the protocol-held section of the balance cache when substituting relative amounts. An action that used to say "spend 50% of what we hold in USDC in this pool" now reads a slot that is either the whole position or zero.

**Cryptoswap pools use a separate formula.** This release identifies them by `gamma()` and values
their positions using the geometric mean of oracle prices. The November 5 H5 change supersedes
this formula for cryptoswap positions.

**Cryptoswap activation additionally requires two or three coins**, which is what Curve deploys, and takes the coin list from `get_coins` rather than the underlying expansion, because the geometric valuation runs over the pool's own coins. A cryptoswap metapool whose second coin is a base LP token — `EURT/3Crv` and `EURC/3Crv` on Ethereum — is therefore rejected: `3Crv` has no price feed of its own.

**Activation is stricter in three more ways, and pools that used to pass can now fail.** Every coin of the pool must be a configured Protector token with a non-zero price feed; `get_virtual_price()` must succeed and be non-zero; the LP token must have a non-zero total supply. The coin requirement is not a convenience check: with the old formula a coin missing from the token list was skipped and the position was understated, which was safe, while under the new formula the minimum would run over a subset of coins and overstate it. The liveness checks matter more than they look — of 78 stableswap pools sampled across the four Ethereum sources, 28 revert on `get_virtual_price()` because they are empty.

The StableSwap valuation applies a discount when the oracle prices per peg unit differ.

**`curveLibrary` produces different bytecode and must be redeployed, with `Dev1Reader` relinked against the new address.** `Dev1Reader` itself is unchanged: both library signatures are the same and the `reader_data` payload is still exactly `abi.encode(address pool)`.

At this release, the Convex deposit and Stake DAO vault libraries still used their previous Curve LP valuation. See subsequent Curve entries for those integrations.

---

## 2026-08-14 — commit `TBD` (`POINTS_SCALE` is 1e18, the loss accumulator counts points again, and two encodings had to move with it)

The entry from 2026-08-11 below switched the drawdown accumulator from points of total balance to raw main token units, because at `POINTS_SCALE = 1e4` every loss under one basis point of TVL divided down to exactly zero and the daily budget bound nothing. That fixed the truncation but bought a second problem: the stored number is absolute for the whole `accumulated_decrease_expiry_seconds` window while TVL moves under it, so a deposit inside the window silently widens the remaining budget and a withdrawal narrows it, and the cap is checked against whatever the balance happened to be after the last action of the batch.

Points are the right unit — each loss measured against the balance at the moment it happened — and the truncation was never a property of points, only of the scale. `POINTS_SCALE` is now `1e18`, so a loss has to be smaller than 1e-16 of total balance before it rounds away.

- `AccumulatedTotalDecrease.accumulated_decrease_mt` is `accumulated_decrease_points` again, and the value is a fraction of total balance scaled by `POINTS_SCALE`, not an amount. Storage layout is unchanged — same `uint256`, same slot — but a deployed contract's stored value would be read under the wrong unit, so this is for new deployments. The `uint40` narrowing on write that the old points version had is not coming back; it truncated.
- `_require(_accumulated_decrease_points <= ACCUMULATED_DECREASE_LIMIT, 58)` compares directly, with no multiplication on either side. The `_last_total_balance` local is gone, and with it the edge case noted below on 2026-08-11: `performMultipleActions` with an empty `actions` array passes again instead of reverting with `E_58`.

**Every configured limit in `POINTS_SCALE` units is multiplied by 1e14.** In `DeploymentConfigV2` that is `accumulated_decrease_limit` 500 → `5e16` (5%), `action_balance_delta_limit` 100 → `1e16` (1%), `action_balance_rounding_limit` 10 → `1e15` (0.1%), across all five chain configs. **Deploying a new `ProtectorV2` with an old config passes limits a hundred trillion times too tight: every action that moves any balance reverts with `E_56`, and any batch that loses anything reverts with `E_58`.** Fee fields are not affected — `hwm_fee`, `hwm_fee_proportion`, `exit_fee` and `entry_fee` go through `FEE_SCALE`, which stays `1e4`.

**`requestUserLiquidityDecrease` changed signature, so its selector changed.** The parameter was `uint16`, which caps at 65535 and cannot express 1e18. At the new scale that function would have accepted a user's call, computed `lp_balance * 65535 / 1e18 ≈ 0`, transferred nothing, burned nothing, and emitted `DecreaseCompleted` as if the exit had happened — a silent hole in user withdrawals rather than a revert. It now takes `uint256`, which also revives the two dead guards in its body: the `> POINTS_SCALE` rejection and the `== POINTS_SCALE` fast path for a fully liquid full exit, neither of which a `uint16` could ever satisfy. **Any web2 caller keyed on `requestUserLiquidityDecrease(uint16)` breaks, and callers must send points in the new scale — 100% is `1e18`, not `10000`.** `decreaseUserLiquidity` already took `uint256` and is unchanged apart from the scale of the value.

**The relative-amount placeholder word is repacked.** Points lived in the last two bytes of the 32-byte slot, which is the same 65535 ceiling and the same silent failure — every substituted amount would have come out as zero. The layout is now:

```
bytes 0..22  — unused
byte  23     — token index (uint8)
bytes 24..31 — points (uint64), 1e18 = 100%

word = (token_index << 64) | points
```

The old idiom `(uint256(token_index) << 16) + points` becomes `(uint256(token_index) << 64) | points`. This supersedes the claim in the 2026-08-10 entry below that the encoding of the slot payload is unchanged. `_performAction` now reads the word with a single `mload` instead of three byte loads.

**Two new error codes.** `E_45`: relative-amount points above 100%. There was no ceiling before — a `uint16` could ask for 655% of a balance. With a 64-bit field, stray high bits would ask for an arbitrarily large amount, so `points <= POINTS_SCALE` is now enforced, and an action that deliberately relied on points above 100% is rejected. `E_47`: the named slot does not fit inside `action.data`. The old byte-wise reads were bounds-checked by Solidity, which implicitly proved the following unchecked `mstore` was in range; a raw `mload` proves nothing, so the bound is now explicit. A malformed action that used to fail with `Panic(0x32)` fails with `E_47`.

**`DecreaseRequested` and `DecreaseCompleted` now carry points in the new scale.** The events emit `lp_amount_points` unchanged, so a full exit logs `1e18` where it used to log `10000`. Any indexer reading these as basis points reads a number 1e14 times larger without any signature change to warn it.

Tests were rescaled along with the configs. `test/unit/ProtectorV2Test.t.sol` gained a separate `FEE_SCALE = 1e4` constant: its local `POINTS_SCALE` had been doing double duty as the fee scale, and leaving the exit-fee math on the renamed constant would have quietly computed a zero fee. In `EthereumConvexDevReaderTest` the three rescaled limits are assigned from a small `_applyRiskLimits` helper rather than inline — three 1e18-scale literals in the same function pushed `setUp` over the via-IR stack limit.

---

## 2026-08-13 — commit `TBD` (Aerodrome Universal Router swaps are now calldata-verified)

`aerodromeSwapLibrary` now validates the commands and inputs passed to `execute()` on the Aerodrome Universal Router.

The library now answers `CALLDATA_VERIFICATION_NEEDED` and implements `getActionTypeByCalldata`, matching what `pancakeSwapLibrary` and `uniswapSwapLibrary` already do. `Dev1Reader` routes index 246 to it in `getActionTypeByCalldata`.

**What is rejected now that used to be accepted:** anything other than exactly one command with one input; the `allow_revert` flag (top bit of the command byte), so a failing swap reverts instead of being silently skipped; any command other than `V3_SWAP_EXACT_IN` (0x00) and `V2_SWAP_EXACT_IN` (0x08); a swap recipient that is not the Protector; `payer_is_user = false`, which would spend router-held funds instead of pulling from the Protector via Permit2; and a packed route whose length is not a whole number of hops (20 + 23·n bytes for CL, 20 + 21·n for the AMM).

**What is still allowed:** the trailing `is_uni` flag stays free. It only chooses between Aerodrome and Uniswap V3 pools on the same router, and both are legitimate routes for the same swap.

**`aerodromeSwapLibrary` and `Dev1Reader` both produce different bytecode and must be redeployed, with `Dev1Reader` relinked against the new library address.** Any web2 caller that builds multi-command `execute()` batches for index 246 must split them into one action per command.

---

## 2026-08-12 — commit `TBD` (Dev1Reader stopped reading reader_data; seventeen libraries changed signatures)

`Dev1Reader` used to read `reader_data` for most protocols, check its length, decode the handle and reject zeros before delegating. That is per-protocol validation living in the router, and it cost enough bytecode to put the contract over EIP-170: after the Aerodrome generation work it measured 24,807 bytes against a 24,576 limit and could not be deployed.

All of it moved into the protocol libraries, which is where Aerodrome, Pancake and Uniswap V4 already kept it. `Dev1Reader` is now a pure dispatcher: it resolves a `contract_index` to a library, hands over the index and the stable endpoints it owns as immutables, and reads no payload of its own. Thirty-one `abi.decode` calls, twenty-one length checks and twenty-nine zero checks are gone from it; `Dev1Reader` is 22,673 bytes, 1,903 under the limit.

**Library signatures changed.** Seventeen libraries now take `uint8 contract_index` where they used to take an already-decoded handle, and each fetches `protector.reader_data(IProtocolReaderV2(msg.sender), contract_index)` itself:

`compoundCometLibrary`, `curveLibrary`, `convexDepositLibrary`, `convexRewardsLibrary`, `stakeDAOVaultLibrary`, `pendleLibrary`, `fluidFTokenLibrary`, `fluidVaultT1Library`–`T4Library`, `gmxLibrary`, `morphoEarnLibrary`, `morphoMarketLibrary`, `eulerEarnLibrary`, `eulerLendLibrary`, `uniswapV2Pool`.

Several `getActionTypeBySelector` implementations became `view` because they now read state; mutability is not part of a selector, so callers are unaffected. **All seventeen produce different bytecode and must be redeployed, and `Dev1Reader` must be redeployed relinked against the new addresses.**

**No `reader_data` format changed.** Every range stores exactly what it stored before — the same bytes, validated in a different contract.

**External behaviour is unchanged**, deliberately. A malformed or zeroed payload still makes `getTokenBalances` skip that slot and return the balances untouched — never a revert, because a revert there takes down the NAV computation and with it user entry and exit — and still makes `getActionTypeBySelector` / `getActionTypeByCalldata` answer `(NOT_ALLOWED, address(0), address(0))`. The security boundary did not move either: `checkReaderData` validates at activation exactly as before, and the relocated checks remain what they always were, a second line of defence on the hot path.

**Two guards dropped as redundant rather than moved.** `getTokenBalances` no longer reads the payload at the top of its loop to skip empty slots: a slot is only visited when its bit is set in the flags word, and that bit is only set for non-empty data (`ProtectorV2._activateContractAndStoreReaderData`). `getActionTypeBySelector` no longer applies a shared `length != 32` gate before the address-handle ranges, since each library now checks the length it actually expects. External call counts are unchanged — the reader's single read per slot became the library's single read per slot.

---

## 2026-08-12 — commit `TBD` (Aerodrome slots carry a CL generation; reader_data payload is now 64 bytes)

Aerodrome ships each new concentrated-liquidity generation as a complete redeployment: a new CL factory with its own NonfungiblePositionManager. Three are live on Base and `Dev1Reader` knew only the first, so positions in the other two could neither be registered nor counted in the NAV. All three are now reachable from the same slot range.

**`reader_data` for indexes 196–211 changed shape.** It was `abi.encode(uint256 token_id)`, 32 bytes. It is now:

```
abi.encode(uint8 generation, uint256 token_id)   // exactly 64 bytes
generation: 0 = CL generation I, 1 = generation II, 2 = generation III
```

Every existing 32-byte payload is rejected by `checkReaderData`, and so is any generation above 2. **This breaks integrations that write Aerodrome slots**, including for generation I, which previously needed no tag — they must send the new encoding from the moment the new reader is live.

| Generation | CL factory | Position manager |
|---|---|---|
| I (`0`) | `0x5e7BB104d84c7CB9B682AaC2F3d509f5F406809A` | `0x827922686190790b37229fd06084350E74485b72` |
| II (`1`) | `0xaDe65c38CD4849aDBA595a4323a8C7DdfE89716a` | `0xa990C6a764b73BF43cee5Bb40339c3322FB9D55F` |
| III (`2`) | `0xf8f2eB4940CFE7d13603DDDD87f123820Fc061Ef` | `0xe1f8cd9AC4e4A65F54f38a5CdAfCA44f6dD68b53` |

**Contract indexes did not move.** 196–211 remains one range of sixteen interchangeable slots; any slot may hold any generation, and capacity is not partitioned. `getLibraryInfo()` still returns 29 entries.

**Why the generation cannot be inferred.** Each generation numbers its tokenIds from one, independently, and the ranges overlap in practice — id `100000` exists in all three position managers today, owned by three different addresses. A tokenId is meaningful only against a specific position manager, so probing the three and taking whichever one answers would be ambiguous, and the ambiguity is not stable over time: a slot that resolves uniquely at registration stops being unique the moment the strategy acquires the colliding twin, and the NAV would silently switch which position it counts.

**Duplicate detection now keys on the whole payload.** Two slots may hold the same tokenId under different generations — they are different positions. The same `(generation, tokenId)` in two slots is still refused. `AerodromeLibrary._noCrossSlotDuplicates` compares payload hashes rather than decoded ids.

**Minting is bound to the slot's generation.** `getActionTypeByCalldata` now reads the slot before classifying `mint`, and permits the call only against the position manager the payload names. Previously mint always resolved to the single configured manager.

**New constructor invariant.** `Dev1Reader` rejects a configuration in which two generations share a position manager. Without it the duplicate scan — which keys on `(generation, tokenId)` — would read one real position registered under two generations as two distinct entries and count it twice in the NAV. `DeployDev1Reader.s.sol` additionally asserts `positionManager.factory() == configured factory` for each configured generation, which catches the mirror mistake of pairing one generation's manager with another's factory.

**Position accounting is unchanged.** All three generations expose the same ABI — the three position managers are the same contract bytecode differing only in embedded immutables — so `PositionValue`, principal/fee accounting and gauge resolution work as-is once handed the right pair.

**Viewer.** `AerodromeViewModule` decodes the new payload and skips slots whose generation is not I. It resolves addresses from a single reader-exposed pair, so later generations are not displayable yet; this keeps generation I working exactly as before rather than breaking every Aerodrome slot on the new encoding.

**Deployment.** `Dev1Reader` takes four new constructor arguments (`aerodrome_nonfungible_position_manager_v2`, `aerodrome_cl_factory_v2` and the `_v3` pair) inserted after `aerodrome_cl_factory` — arity 44 to 48, so every positional call site must be updated. Only Base is configured; other chains pass `address(0)`, and a zero pair makes `checkReaderData` refuse to activate a slot naming that generation. `AerodromeLibrary` changed signatures and must be redeployed with `Dev1Reader` relinked. Also dropped: the duplicate `protocol_data.length != 32` guards on the Uniswap V4, Pancake and Aerodrome ranges in `Dev1Reader.getTokenBalances`, since those libraries already perform the identical check on the payload they read themselves — behaviour is unchanged.


---

## 2026-08-11 — commit `TBD` (the accumulated loss cap counts main token units again, so small losses stop rounding to nothing)

The daily drawdown budget did not exist. `performMultipleActions` converted each action's loss into basis points of total balance with integer division — `_balance_delta * POINTS_SCALE / _total_balance` with `POINTS_SCALE = 1e4` — so any single action that lost less than one point of TVL contributed exactly zero to the accumulator. On the deployed configs (`action_balance_delta_limit = 100`, i.e. 1% of what the action moved) a swap of just under 1% of TVL at the full allowed slippage loses just under one point, contributes zero, and can be repeated without limit inside a transaction and across transactions. `accumulated_decrease_limit = 500` (5% per day) never bound anything; only gas did, which on Arbitrum and Base is not a bound at all.

This was fixed once in `4ffccbe` (2026-08-06) and reverted in `3c910a7` (2026-08-10, "reverted changes") — that revert was the exact inverse of the fix and nothing else. This change restores `4ffccbe`.

- The accumulator now adds raw main token units (`_accumulated_decrease_mt += _balance_delta`) and the cap is checked as a proportion at the end of the batch: `_accumulated_decrease_mt * POINTS_SCALE <= ACCUMULATED_DECREASE_LIMIT * _last_total_balance`. Nothing is divided per action, so nothing truncates.
- `AccumulatedTotalDecrease.accumulated_decrease_points` was renamed to `accumulated_decrease_mt` because the stored number changed meaning: it used to be basis points, it is now an amount in main token units. Storage layout is unchanged — same `uint256`, same slot — but a deployed contract's stored value would be read under the wrong unit, so this is for new deployments. The pointless `uint40` narrowing on write is gone with it; an amount in token units does not fit in 40 bits.
- The comparison base is the total balance measured after the last action of the batch (`_last_total_balance`), and the stored amount stays absolute for the whole `accumulated_decrease_expiry_seconds` window while TVL moves under it. Deposits during the window therefore widen the remaining budget in absolute terms and withdrawals narrow it. This is the behaviour of `4ffccbe` as written and is accepted knowingly.
- One edge case changes: `performMultipleActions` with an empty `actions` array now reverts with `E_58` if a non-expired loss is already accumulated, because `_last_total_balance` stays zero when the loop never runs. Previously it passed. An empty batch does nothing useful in either case.
- Expect previously passing operations to start reverting with `E_58`. That is the point — the budget is real now. Anything that relied on splitting a drawdown into sub-point slices has to fit inside 5% per day.

## 2026-08-11 — commit `TBD` (`maintenanceReader` is gone, and it is no longer published as a production artifact)

`maintenanceReader` and `maintenanceReaderDev` were the same contract under two names — the source files were identical apart from the contract name. Only `maintenanceReaderDev` remains; `src/protocolReaders/maintenanceReader.sol` was deleted and every reference now points at `maintenanceReaderDev`.

- **`public/v2/maintenanceReader.json` is no longer published, and nothing replaces it.** The entry was dropped from the production artifact list in `foundry.toml`, so `make sync-production` now prunes the file. Anything on the web2 side that fetches this path breaks. The wrapper's ABI did not change: build `maintenanceReaderDev` and read `out/maintenanceReaderDev.sol/maintenanceReaderDev.json` instead. A development wrapper whose maintainer can swap the whole reader implementation was never meant to sit in the production manifest, which is why it is not simply republished under the new name.
- Nothing changes on-chain. The wrapper's bytecode, constructor, storage layout, and behaviour are untouched, so contracts already deployed from `maintenanceReader` keep working and need no migration.
- `maintenanceReaderProd` is a different contract and is not affected.

## 2026-08-10 — commit `TBD` (Readers now verify the calldata after relative amount substitution)

`_performAction` used to verify `action.data` as it was sent and only afterwards replace the words listed in `relative_amount_slot_indexes`, so the bytes the reader approved were not the bytes that were executed.

Substitution now happens first, and `getActionTypeByCalldata` receives the final calldata.

- A reader now sees the real absolute amount in a substituted slot instead of the relative placeholder (token index in the 29th byte, points in the 30th and 31st bytes).
- An action that mixes `relative_amount_slot_indexes` with a contract index that needs calldata verification can now be rejected with error `41` where it used to pass, if the substituted value breaks a reader rule.
- Nothing changes for actions without relative slots, and the encoding of `relative_amount_slot_indexes` itself is unchanged.

---

## 2026-08-07 — commit `TBD` (No reader requires a token to be in the strategy config any more, and balance reads can no longer be bricked)

The entry below removed the price-feed requirement. This one removes the requirement underneath it: a protocol may now be registered and used even when the tokens it holds are absent from `TokenConfig`. The motivation is `MultiTokenPriceReader`, which prices tokens the strategy deliberately does not configure.

**Read this before deploying.** Balance arrays are indexed by `TokenConfig` index (`ProtectorV2.sol:653`), so there is no slot for an unconfigured token and no reader can credit one. `MultiTokenPriceReader` does not fill the gap — it reads `balanceOf(protector)` (`MultiTokenPriceReader.sol:120`), i.e. the wallet only. **A token it prices stops being counted the moment it enters a protocol.** Concretely: swapping into such a token keeps the NAV intact, but depositing it into Curve/Fluid/Euler/… drops its whole leg out of the TVL. Usually the per-action delta check rejects that with error `56`; when the leg is small enough to fit under `ACTION_BALANCE_DELTA_LIMIT` it does not, and the TVL stays understated, which mis-prices LP↔mainToken for every holder. Do not register a protocol whose tokens are outside `TokenConfig` unless you accept that.

**Checks removed from `checkReaderData`.** `curveLibrary`, `convexDepositLibrary`, `uniswapV2Pool`, `uniswapV4PoolLibrary`, `fluidFTokenLibrary`, `fluidVaultT1–T4Library`, `gmxLibrary`, `morphoEarnLibrary`, `morphoMarketLibrary`, `eulerEarnLibrary`, `eulerLendLibrary`, `stakeDAOVaultLibrary`, `pendleLibrary` no longer require pool/vault/market tokens to be configured. Everything else they validate is untouched: registry membership, factory/allow-list membership, vault shape (`isSmartCol`/`isSmartDebt`), NFT ownership, hook-freeness, slot uniqueness. `uniswapV4PoolLibrary` keeps the `currency0 < currency1` ordering check.

**Checks removed from `getActionTypeByCalldata`.** `aaveLibrary` (supply/borrow/withdraw/repay), `compoundCometLibrary` (supply/withdraw), `uniswapV3PoolLibrary`, `pancakeLibrary`, `aerodromeLibrary` (mint and every liquidity action), `pendleLibrary` (`swapExactPtForToken` output). Recipient/`onBehalfOf`/ownership/interest-rate-mode checks all stay.

**Balance reads are now fail-safe.** Previously a registered-but-unpriceable position could revert `getTokenBalances`, and since `performMultipleActions` reads balances around every action, that would have bricked the strategy including user exits. Now:

- `gmxLibrary` — an untracked market token makes pricing return "not priced" instead of reverting (`GMX: token not tracked` is gone); a non-positive GM or withdrawal price, and a WETH-overflow, skip the position instead of reverting. The dead `GMX: WETH mismatch` assert is gone. The stale/zero-feed reverts stay: they only run for configured tokens, where `ProtectorV2._getCachedPrice` would revert anyway.
- `curveLibrary`, `stakeDAOVaultLibrary` — a registry lookup that fails, or a zero LP supply, now skips instead of reverting.
- `fluidVaultT1–T4Library` — the shape asserts (`FLT1: only T1` and friends) became silent returns.

Fluid reports both legs of a position together. This release skipped the entire position if either
settlement token was unconfigured and resolved both indexes before adding balances.

**Tests.** Four tests asserted the removed invariant and were rewritten to the new contract rather than deleted: `testPendle_RejectsMarketWhenAssetNotTracked` → `…AcceptsMarketWhenAssetNotTracked`, `test_CheckReaderData_RejectsUntrackedCurrencyTokenIdRegistration` → `…Accepts…`, `test_PerformMultipleActions_UniswapV4MintWithUntrackedCurrencyReverts` → `…ReachesPoolManager` (the revert now comes from the PoolManager, not from us), `test_PerformMultipleActions_GMX_BTCUSD_BuyGM_Fail` → `…BuyGM_UntrackedIndexToken`.

**Deployment.** No `reader_data` format change, no contract-index change, no function selector change. `aaveLibrary.getActionTypeByCalldata` and `pendleLibrary.getActionTypeByCalldata` became `pure` — mutability is not part of a selector, so callers are unaffected. Twenty libraries produce different bytecode and must be redeployed, and `Dev1Reader` must be redeployed against the new addresses. Already deployed readers keep the old, stricter behaviour.

---

## 2026-08-07 — commit `TBD` (Swap readers no longer check the output token, and no reader demands a price feed on top of the config)

Two related checks were removed from the protocol libraries. Both were second lines of defence sitting on top of a rule that `ProtectorV2` already enforces on its own, and both cost a `getTokensInfo` call on every action that touched them.

**Swap output tokens are no longer validated.** `uniswapSwapLibrary`, `pancakeSwapLibrary` and `aerodromeSwapLibrary` used to require that the last token of the route was one of the strategy's configured tokens; `lifiLibrary` required the same of `receivingAssetId`. The input token was already deliberately unchecked so the pilot could sell reward tokens. Now neither side is checked.

- This does not open a hole by itself. TVL is computed only over configured tokens, so a swap into an unconfigured token shows up as a pure decrease with `_increase = 0`, and the delta check in `performMultipleActions` rejects it. What changes is the failure mode: such an action now reverts with error `56` (balance delta) instead of `57`/`NOT_ALLOWED`, and the reason is no longer visible from a static `getActionTypeByCalldata` call. Backends that pre-flight actions through the reader and expect `NOT_ALLOWED` for a bad route will now see the action accepted by the reader and rejected on execution.
- Everything else the three universal-router libraries check is untouched: single command per `execute()`, no allow-revert flag, recipient must be the Protector, `payer_is_user` must be true, non-empty route, no V4 hooks or hookData, `SETTLE_ALL`/`TAKE_ALL` pinned to the swap currencies.
- `lifiLibrary` lost its oracle slippage guard with the check, because the guard needed the output token's index to price the expected output. `_minAmountOut` is no longer compared against an oracle estimate at all — the only remaining LiFi check is that the receiver is the Protector. The per-action delta limit is now the only bound on how much a LiFi swap may lose. This is a real reduction in protection, not a redundant one: it was the only place a bad `_minAmountOut` was caught before execution.

**The extra `price_feed != address(0)` requirement is gone.** `eulerEarnLibrary`, `eulerLendLibrary`, `fluidFTokenLibrary`, `morphoEarnLibrary`, `morphoMarketLibrary`, `pendleLibrary` and `stakeDAOVaultLibrary` required a configured token *and* a non-zero Chainlink feed on it. A token with a zero feed cannot work in the first place — `_getCachedPrice` calls `latestRoundData()` on whatever feed the config holds, so such a token reverts every TVL computation — which made the second half of the condition unreachable. These readers now accept a token on the same terms as everywhere else in the codebase: present in the config.

- `morphoMarketLibrary._isProtectorTokenWithFeed`, `pendleLibrary._isTrackedTokenWithFeed` and `stakeDAOVaultLibrary._isTokenAllowed` were renamed to `_isTracked` to match the rest of the repo. `stakeDAOVaultLibrary._isTracked` also gained the `token == address(0)` guard the other two already had. These are internal helpers — no ABI impact.
- `stakeDAOVaultLibrary.addTokenBalances` no longer skips a claimable reward whose token has a zero feed. As above, such a token cannot be in a working config, so the accounted amount is unchanged in practice.

**Deployment.** No `reader_data` format change, no contract-index change, no function selector change. Four library functions became `pure` because they stopped reading chain state (`getActionTypeByCalldata` in the Pancake and Aerodrome swap libraries and in `lifiLibrary`, plus the private verifiers) — mutability is not part of a selector, so callers are unaffected. All eleven libraries produce different bytecode and must be redeployed, and `Dev1Reader` must be redeployed against the new addresses. Already deployed readers keep the old behaviour.

---

## 2026-08-06 — commit `TBD` (MultiTokenPriceReader heartbeats are minutes, not hours)

`MultiTokenPriceReader.PriceConfig` measured feed heartbeats in hours while `ProtectorV2.TokenConfig` measured them in minutes. The reader already converted correctly when it borrowed the protector's own heartbeat for the destination feed, so nothing was broken at runtime, but two units for one concept in two files that get deployed together is a configuration mistake waiting to happen. The reader now uses minutes everywhere, matching the protector.

- The three fields `heartbeat1`, `heartbeat2`, `heartbeat3` were renamed to `heartbeat_minutes1`, `heartbeat_minutes2`, `heartbeat_minutes3`, and their type widened from `uint8` to `uint16`. The rename is deliberate: the constructor ABI takes positional values, so a config that kept the old names and the old numbers would deploy fine and silently make every staleness check 60× stricter. A renamed field forces the deployment code to be looked at.
- **Every existing deployment config must multiply its heartbeat values by 60.** A feed previously configured as `24` (24 hours) is now `1440`. Leaving `24` in place means the reader rejects any price older than 24 minutes and reverts with `MTPR: stale price` on ordinary use.
- `uint16` is required, not cosmetic. `uint8` in minutes tops out at 255 (~4.25 hours), which cannot express the 24-hour heartbeat most Chainlink feeds ship with.
- Storage layout is unchanged. `address(20) + bool(1) + uint16 × 3(6) = 27` bytes still packs into one slot, and the three feed addresses still take one slot each, so `PriceConfig` remains 4 slots.
- Only `MultiTokenPriceReader` is affected. `ProtectorV2` was already in minutes and is untouched.

## 2026-08-03 — commit `TBD` (readers report balances unsigned and debt gross, so the negative balance hash can finally see it)

The `reader_data` guard checks gross debt before and after a write and reverts with `E_55` when
that debt changes. Readers must report debt separately from assets.

- **`getTokenBalances` now returns `uint256[] amounts` instead of `int256[]`, and the arrays are 32 entries instead of 16.** Entries `0..15` are amounts the Protector owns; entry `DEBT_BALANCE_OFFSET + i` is token `i`'s **gross** debt, written as a magnitude. The split point is the new file-level constant `DEBT_BALANCE_OFFSET` in `src/ProtectorV2.sol`, imported by everything that touches the layout. Sign no longer lives in the value at all — it is implied entirely by the index, so anything reading this function off-chain must know the offset rule.
- The unsigned type is the actual enforcement. With a signed array `balances[i] -= debt` compiles, matches the pre-migration idiom and silently defeats the hash; with an unsigned one there is no way to express a negative balance, so the only way to record debt is to add a positive number, and the author has to decide where. Writing the old idiom underflows and reverts on the first test that touches the protocol. Changing the return type also forces the compiler through every implementation and every destructuring site, which is what guarantees no reader was left behind.
- `ProtectorV2._getMainTokenTotalBalanceWithTracking` decides what enters `negative_balance_hash` by *where* the entry sits, not by its sign: an index at or above the offset is a debt leg, gets folded into the hash, and is subtracted from the token's running total after the offset is taken off. The amount is converted with the existing checked `_toInt256`. Nothing else in the accounting changed.
- **This is TVL-neutral.** The per-token total the protector computes receives the same addends as before, just as two entries instead of one netted entry. Every existing test that asserts a TVL number, an `increase`/`decrease` outcome or a discount factor passes with its numbers untouched — that was the main thing verified.
- Eight libraries now write their debt leg into the upper half: `eulerLendLibrary`, `morphoMarketLibrary`, `fluidVaultT1Library` through `fluidVaultT4Library` (T4 in two places) are a one-line index change each; `aaveLibrary` and `compoundCometLibrary` had to have their netting expression split into two writes. All 22 libraries lost their `int256` casts on the way in — 32 `_toInt256` call sites and six overflow `require`s are gone, and `uniswapV4PoolLibrary._getUniswapV4AmountsInPool` and `gmxLibrary._aggregateWithdrawalsPendingWeth` simply return `uint256` now, since both already computed unsigned and only cast up at the end.
- Two readers were migrated: `Dev1Reader` and `nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2`. The other four implementations of `getTokenBalances` are correct as they stand — `maintenanceReader` and `maintenanceReaderDev` forward to an inner reader, `maintenanceReaderProd` is a canary that always reverts, and `MultiTokenPriceReader` reads plain `balanceOf` and has no debt to report.
- Readers must keep supplies and debts in separate entries for the debt guard to account for them correctly.
- **Deployment is all-or-nothing.** The selector of `getTokenBalances` is unchanged — selectors are computed from parameters only — and `int256[]` and `uint256[]` encode identically, so an old and a new contract still link and simply misread each other. A new `ProtectorV2` with an old reader silently loses the protection: the old reader returns netted balances, nothing lands in the upper half, and the hash goes back to being blind. An old `ProtectorV2` with a new reader would read upper-half entries as token indexes above `TOKEN_COUNT` and revert out of bounds. `ProtectorV2`, `Dev1Reader` and `nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2` must be redeployed together.
- Index packing is now saturated. `getTokenBalances` packs one byte per non-empty entry into a single `bytes32`, which holds 32 of them, and 32 is exactly the new array length. It fits, with nothing to spare — any future widening of the balances array needs a different return encoding.
- `ProtectorV2` runtime is 24,537 bytes, **39** under the EIP-170 limit at `optimizer_runs = 50`; `Dev1Reader` is 23,948 and `nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2` is 16,607. The decode loop is written with a single checked cast and a negation rather than two branches: the two-branch form put `ProtectorV2` 55 bytes *over* the limit. There is almost no room left in the core.
- Sixteen test files change type in their destructuring of `getTokenBalances`. The decode helper `_findAmountByTokenIndex` in `CompoundDevReaderTest`, `EulerDevReaderTest`, `MorphoDevReaderTest` and `FluidDevReaderTest` subtracts the upper half so every call site keeps its old meaning of "net balance for this token". No assertion was weakened or removed.
- One test needed restructuring for an unrelated reason: `EthereumConvexDevReaderTest.testConvex_Stake` hit solc's `stack too deep` under `via_ir` once the type changed. It duplicated the `_stakeCurveLp` helper line for line, so it now calls it — about fifty lines removed, every assertion kept, and no compiler settings touched.
- Recommended follow-up: per-protocol tests asserting that a borrow produces a non-zero entry at an index at or above the offset, for all eight debt libraries. They are the only thing that can catch a future library that nets inside one index, and they are not part of this change.

---

## 2026-07-31 — commit `TBD` (`initForCCTPTransfer` now requires a confirmation signature)

The destination side of a CCTP migration took no signature at all. `initForCCTPTransfer` was gated only by the pilot-or-platform role, the non-active state and an empty LP supply, and inside the loop it minted LP and overwrote `hwm_registry` for whatever addresses it was given. The `_confirmation_hash` it builds was never checked there — it was only shipped to the source chain, where `transferTVLViaCCTPv2AndClearData` compares it and demands the counterpart signature. So every other operation that moves shares — reactivating a non-empty strategy, whitelist changes, emergency actions, the TVL transfer itself — needed both roles, and this one did not.

User funds were never reachable through this: minting is only possible when LP supply is zero, so there are no shares to dilute, and any doctored list changes the hash and stops the transfer on the source chain. What one compromised role could do is brick a migration target permanently. Minting one wei of LP to any address makes LP supply non-zero, the legitimate `initForCCTPTransfer` then reverts forever, and that LP cannot be burned because `decreaseUserLiquidity` needs an active contract while activating a non-empty contract needs the other role's signature. The same call also let the caller write themselves an arbitrary high water mark and escape HWM fees.

- `initForCCTPTransfer` takes a fifth argument, `bytes calldata signature`. **The function selector changed.** Any backend that builds this transaction must be updated; the old four-argument call no longer exists.
- The signature must come from the other role — platform signs when the pilot sends, pilot signs when the platform sends — and it is checked with error code `E_82` after the loop, immediately before `sendMessage`. A wrong or missing signature reverts the whole transaction, so nothing is minted.
- The signed digest is the same `_confirmation_hash` the source chain already verifies, so the confirming role signs the distribution it will later confirm. To reproduce it off-chain: start with `keccak256(abi.encode(CCTP_DOMAIN, address(this), transferTVLViaCCTPv2AndClearData.selector))`, where `CCTP_DOMAIN` is the destination's own domain, then for every entry with `lps[i] > 0`, in the same ascending address order the call uses, fold `hash = keccak256(abi.encode(hash, users[i], lps[i], hwms[i]))`. Sign the result as an EIP-191 personal message (`toEthSignedMessageHash`), the same encoding `_signedByConfirmer` expects everywhere else in the contract.
- Nothing else in the migration flow changed: the loop body, the ascending-address requirement, the hash formula, the CCTP message payload and the whole source side are untouched. A migration that was correct before stays correct — it just needs one more artefact collected before the call.
- `optimizer_runs` in `foundry.toml` went from 100 to 50. `ProtectorV2` had only 42 bytes of room under the EIP-170 limit before this change and the extra check costs 78, so the contract no longer fit. At 50 runs it is 24,432 bytes with 144 to spare. Measured on the core test suite, the hot paths pay between +0.09% and +0.28% gas — the worst single case is a full exit at +787 gas — while deployment gets cheaper because initcode shrinks too. Every contract in the repo now compiles to different bytecode, so anything redeployed from now on has a new address and needs re-verification; already deployed contracts are untouched.
- No `reader_data` format change, no contract-index change, no library ABI change. `ProtectorV2` itself must be redeployed for this to take effect; already deployed strategies keep the old behaviour.

---

## 2026-07-29 — commit `TBD` (Readers that price a position through an oracle no longer demand an exact match)

The two entries below fixed the moment a position is *opened*. The same defect survived on a position that is already bound to a slot, and it is not about donations at all. Wherever a reader reconstructs a position from an oracle price, the two sides of the balance check are computed by different rules: the reader splits the position into token amounts at the oracle price, while the protocol hands over the amounts the pool actually holds. The gap between them is the oracle-versus-pool divergence plus one minimal unit of rounding per token, and `ALLOWED_WITH_BALANCE_ROUNDING` allows only 1% of the leg that went down — symmetrically, so a surplus fails exactly like a shortfall.

Measured case: strategy `0x7d60…3b10`, slot 180, Uniswap V3 tokenId 2075383, USDC/cbBTC 0.01% pool. The reader valued the position at 232674 USDC + 392 satoshi cbBTC, i.e. $0.486, with the pool price 0.0388% away from the oracle. A full `decreaseLiquidity` returned 1250 fewer USDC units and 2 more satoshi, so `|increase - decrease|` was 42 against a tolerance of 12, and the action reverted with `E_56`. The same position at $48.63 passes and at $12.16 fails; between roughly five and twenty-five dollars the outcome depends on which way the satoshi rounds. The old rule of thumb was that the moving leg had to be at least a hundred minimal units of the coarser token — about $0.065 of movement for an 8-decimal token, which at a normal divergence means a position of several tens of dollars. Nothing on the front end helped: neither the order of the actions nor the size of the withdrawal.

- Every action of this shape now returns `ALLOWED_WITH_BALANCE_ICREASE_OR_DELTA_LIMIT`. When the action ends flat or up on measured value the delta check is skipped entirely; when it ends down, `ACTION_BALANCE_DELTA_LIMIT` (5% on the deployed strategies) applies instead of 1%. The reverting transaction above ended up, so it is now skipped rather than merely widened.
- Concentrated liquidity, `increaseLiquidity` and `decreaseLiquidity` on a bound tokenId: `uniswapV3PoolLibrary`, `pancakeLibrary`, `aerodromeLibrary`. Uniswap V4 classifies the whole `modifyLiquidities` batch, so every batch now gets the looser type and the `MINT_POSITION` special case added yesterday is gone.
- Staking legs of the same position: Aerodrome gauge `deposit` and `withdraw`, Pancake MasterChefV3 `withdraw` and `harvest`. This also fixes the zero-sized budget noted in the entry below — an action whose only movement was a donation had nothing to take a percentage of, so the only donation it accepted was `0`.
- Uniswap V2 `addLiquidity` / `removeLiquidity`: the reader values the LP share off oracle-implied fair reserves rather than the spot reserves, so it belongs to the same class. It was already on the 5% budget; it now also skips the check when the action ends up.
- Pendle `swapExactTokenForPt` / `swapExactPtForToken`: PT is valued at `min(spot, twap)` from the Pendle oracle while the swap moves real tokens, so the two legs never match exactly. Same change.
- Fluid smart collateral and smart debt: `fluidVaultT2Library`, `fluidVaultT3Library`, `fluidVaultT4Library`. Shares are converted to a settlement token through the Fluid dex oracle, and `operate` / `operatePerfect` move real token0/token1 amounts. Since both branches now return the same type, the `nftId == 0` split added yesterday collapses back into a single return; the ownership and slot checks around it are unchanged.
- Not changed, and deliberately: `fluidVaultT1Library` reads exact supply and borrow amounts from the resolver, and `curveLibrary` takes a pro-rata share of the pool's real balances. No oracle takes part, so the legs match and the tighter budget still fits. `collect`, `burn`, `safeTransferFrom` and `getReward` keep `ALLOWED_WITHOUT_BALANCE_DECREASE`. Lending readers — Aave, Compound, Morpho, Euler, Convex, StakeDAO, Fluid f-tokens — are untouched for the same reason.
- What this does not loosen: the accumulated-decrease cap is counted outside the per-action type and still accrues on every action that ends down, so the daily drawdown limit is unchanged. Position valuation is unchanged. Nothing new is allowed through `getActionTypeByCalldata` — the ownership, tracked-token, tokenId and recipient checks are all as they were.
- What this does loosen, knowingly: the symmetric ceiling on the profitable side is gone. An action that ends up on measured value is no longer compared against 1% or 5% of anything. For Fluid T2–T4 and Pendle that means an overstated share rate from their own oracle is no longer caught by this particular check; it remains bounded by the accumulated-decrease cap and by the allow-lists on markets and vaults.
- No `reader_data` format change, no contract-index change, no library ABI change. `UniswapV4PoolLibrary`, `PancakeLibrary`, `AerodromeLibrary`, `UniswapV2Pool`, `PendleLibrary` and `FluidVaultT2/T3/T4Library` are deployed libraries and must be redeployed with `Dev1Reader` relinked. `UniswapV3PoolLibrary` is inlined into `nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2`, so that reader must be redeployed instead.

---

## 2026-07-29 — commit `TBD` (Fluid vaults: opening a position no longer demands an exact donation)

Same defect as the DEX entry below, in `fluidVaultT1Library` through `fluidVaultT4Library`. `addTokenBalances` returns early on `nftId == 0`, so an unbound slot reports nothing, and `getActionTypeByCalldata` allows `operate` with a zero nftId in the calldata precisely on such a slot — that is how a new position is opened. The collateral therefore leaves the Protector while the fresh position counts for nothing, the pilot has to donate the whole supplied amount back, and the per-action budget is measured against a number the size of the position. Measured on a fork: opening a T1 wstETH/USDC position with 0.1 wstETH needs a donation of exactly 0.1 wstETH, and adding a 5% buffer on top reverts with `E_56`.

- All four libraries now return `ALLOWED_WITH_BALANCE_ICREASE_OR_DELTA_LIMIT` when the calldata carries `nftId == 0`. Operations on an already bound position are untouched: T1/T2 keep `ALLOWED_WITH_BALANCE_ROUNDING`, T3/T4 keep `ALLOWED_WITH_BALANCE_DELTA_LIMIT`.
- Fluid routes opening and every later supply/borrow/repay/withdraw through the same `operate` / `operatePerfect` selectors, so the split is on the already-decoded nftId rather than on the selector.
- T3 and T4 were on the 5% budget rather than 1%, which is not enough either: a 5% buffer lands just past the boundary once the base is the measured decrease rather than the donation, and both reverted on a fork before this change.
- As with the DEX mints, this does not loosen position valuation: a position that no slot points at contributes zero to NAV, so the increase side of an opening action is the donation alone. The NAV step happens later, when the nftId is written into the slot.
- `fluidFTokenLibrary` is not affected. Its slot holds the f-token address, the f-tokens land on the Protector and are counted immediately, so there is no window where the value is invisible.
- No `reader_data` format change, no contract-index change, no library ABI change. All four are deployed libraries and must be redeployed with `Dev1Reader` relinked.

---

## 2026-07-29 — commit `TBD` (DEX readers: minting a position no longer demands an exact donation)

Minting a concentrated-liquidity position returned `ALLOWED_WITH_BALANCE_ROUNDING` in all four position readers — `uniswapV3PoolLibrary`, `uniswapV4PoolLibrary`, `pancakeLibrary`, `aerodromeLibrary`. That is the same 1% budget the GMX entry below describes, and on a mint it is applied to the whole position rather than to a small residue. At mint time the new tokenId is not bound to a slot yet, so the reader values the fresh position at zero and the entire amount sent into the pool drops out of NAV; the pilot has to donate that full amount back to keep the action balanced. The window was therefore `exact_loss * (1 ± 1%)` on a number the size of the position, and it is symmetric — donating too much reverts exactly like donating too little. A fixed safety buffer on the front end (the GMX path used +5%) reverted every mint with `E_56`, and even an exactly measured donation was fragile, because the pool price moves between the simulation and inclusion and changes how much of each token the mint actually consumes.

- All four libraries now return `ALLOWED_WITH_BALANCE_ICREASE_OR_DELTA_LIMIT` for the mint action. An over-donation ends the action flat or up and skips the delta check; an under-donation is now bounded by `ACTION_BALANCE_DELTA_LIMIT` (5% on the deployed strategies) instead of 1%.
- This does not loosen position valuation. The freshly minted position contributes zero to NAV no matter what the slot holds — the readers only count the bound tokenId — so the increase side of a mint is the donation alone, which is real value arriving from the pilot's wallet. The NAV jump happens later, on the slot-binding action, which is unchanged.
- `increaseLiquidity`, `decreaseLiquidity`, `collect`, `burn`, staking and unstaking keep their existing types. There the moved value is counted on both sides, so the 1% budget is measured against the full amount moved and a normal donation fits inside it.
- Uniswap V4 classifies the whole `modifyLiquidities` batch, not individual actions: a batch that contains `MINT_POSITION` gets the looser type, any other batch keeps `ALLOWED_WITH_BALANCE_ROUNDING`.
- Still unchanged and still worth knowing: an action whose only balance movement is a donation — staking into an Aerodrome gauge or a Pancake MasterChef — has a zero-sized budget, because nothing decreases and the base of the percentage is zero. The only donation those actions accept is `0`.
- No `reader_data` format change, no contract-index change, no library ABI change. `uniswapV4PoolLibrary`, `pancakeLibrary` and `aerodromeLibrary` are deployed libraries and must be redeployed with `Dev1Reader` relinked. `uniswapV3PoolLibrary` is inlined into `nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2`, so that reader must be redeployed instead.

---

## 2026-07-28 — commit `TBD` (GMX reader: deposit/withdrawal actions no longer demand an exact fee match)

`GmxLibrary.getActionTypeByCalldata` (`src/protocolReaders/gmxLibrary.sol`) returned `ALLOWED_WITH_BALANCE_ROUNDING` for the `createDeposit` / `createWithdrawal` multicall. That is the tightest budget the Protector has — on the deployed strategies `ACTION_BALANCE_ROUNDING_LIMIT` is 100 points, i.e. 1% of the value that moved. Selling GM broke against it. GM tokens are not a tracked token: they leave the Protector but are immediately re-counted as a pending withdrawal at the same market-token price, so the only balance movement the check sees is the execution fee leaving as native and the main-token donation arriving to compensate it. The front end sizes that donation with a 5% buffer against a gas-price spike, and the check compares `|increase - decrease|` — a surplus is a violation exactly like a loss — so a normal sell reverted with `E_56`. Buying GM was unaffected only because the deposited tokens themselves count as the decrease, which makes the 1% budget large enough to absorb the same buffer.

- The action now returns `ALLOWED_WITH_BALANCE_ICREASE_OR_DELTA_LIMIT`. When the action ends with the total balance flat or up, the Protector skips the delta check; when it ends down, `ACTION_BALANCE_DELTA_LIMIT` (5% on the deployed strategies) applies. `aerodromeSwapLibrary` already uses this type.
- Loosening applies to `createDeposit` too, not only `createWithdrawal` — both go through the same return.
- Callers may keep donating slightly more than the execution fee. Donating less is still allowed, but only within the 5% delta budget.
- No `reader_data` format change, no contract-index change, no library ABI change. `GmxLibrary` is a deployed library, so it must be redeployed and `Dev1Reader` relinked against the new address.

---

## 2026-07-28 — commit `TBD` (Uniswap V4 reader: both pool currencies must be tracked)

`UniswapV4PoolLibrary` (`src/protocolReaders/uniswapV4PoolLibrary.sol`) accepted a `MINT_POSITION` action after checking only that the pool carried no hooks and that the position owner was the Protector. It never looked at `poolKey.currency0` / `currency1`. The three sibling readers it is modelled on — Uniswap V3, Pancake and Aerodrome — all reject a mint whose tokens the Protector does not track. The gap mattered because `addTokenBalance` drops such a position from NAV entirely (`_addPositionAmounts` returns early when either currency is missing from the token list), so a mint into a pool with an untracked token moved tracked value into something worth zero to the accounting, and the position could still be bound to a slot and later unwound at a time of the pilot's choosing. The per-action rounding budget and the accumulated-decrease cap bounded the leak but did not close it.

- `MINT_POSITION` now also requires both pool currencies to be tracked. The native sentinel `address(0)` stays allowed — `_addPositionAmounts` prices it at `WETH_INDEX` — so native ETH pools are unaffected.
- `checkReaderData` applies the same rule to an already minted position: a tokenId whose pool holds an untracked currency can no longer be bound to a slot.
- `INCREASE_LIQUIDITY` gets the same check, because a slot bound before this upgrade would otherwise keep accepting more value into a position worth zero to NAV. `DECREASE_LIQUIDITY` and `BURN_POSITION` deliberately keep the old hooks-only check, so such a slot can always be unwound.
- The currency check also requires `currency0 < currency1`, which every real V4 pool satisfies. This is what rejects the all-zero `PoolKey` that `PositionManager.getPoolAndPositionInfo` returns for a tokenId it does not know — without it, an unknown tokenId would read as a native/native pool and pass.
- Behavioural break for existing deployments: if a V4 slot is currently bound to a position whose pool holds an untracked token, that slot can no longer be re-bound, and liquidity can no longer be added to it. Its balance already read as zero, and decrease / burn keep working, so nothing gets stuck.
- No `reader_data` format change, no contract-index change, no library ABI change. `UniswapV4PoolLibrary` is a deployed library, so it must be redeployed and `Dev1Reader` relinked against the new address.

---

## 2026-07-27 — commit `TBD` (Convex sidechain rewards: count accrual since the last checkpoint)

`ConvexRewardsLibrary` (`src/protocolReaders/convexRewardsLibrary.sol`) read sidechain reward balances with a plain `claimable_reward(token, protector)` call. On the deployed `ConvexRewardPool` that is a storage mapping, not a calculation: it only moves when the Protector's own account is checkpointed (`stakeFor` / `withdraw` / `transfer` / `getReward`). A position that is simply held therefore reported zero accrued rewards for as long as nobody touched it, so TVL was understated, `getDiscountFactor()` was understated, entries minted too many LP tokens, exits paid out too little, and HWM fees were undercharged. Ethereum was never affected — that path uses `BaseRewardPool.earned()`, which is a live view.

- `ConvexRewardsLibrary.addTokenBalances` now takes an extra `address convex_booster` argument, placed before `reward_pool`. This is a library ABI change: `ConvexRewardsLibrary` must be redeployed and `Dev1Reader` relinked against the new address.
- On sidechains the library now replays `ConvexRewardPool._calcRewardIntegral()` from view reads — it adds `balanceOf(protector) * (current_integral - reward_integral_for[token][protector]) / 1e20` on top of `claimable_reward`, where `current_integral` folds in reward tokens already sitting in the pool but not yet integrated, minus the CRV platform fee that the pool skims off slot 0.
- Rewards still held by the Curve gauge and not yet swept into the reward pool remain excluded. They cannot be read from a view context (`claimable_tokens` is state-mutating and the gauge does not expose CRV as an extra reward), and any activity in the pool by any staker sweeps them in. Accepted limitation, covered by a test.
  **Correction (2026-10-30):** this is no longer true. Since `2007dd4` and `9e5f2fe` (2026-10-23) these rewards are replayed from view reads and counted, see that entry. The claim that they cannot be read from a view was wrong.
- `getTokenBalances` values for Convex sidechain reward indexes will jump upward on the first read after the upgrade. Anything tracking TVL or the discount factor over time sees a one-off step, not a gradual change.
- `IRewardContract` gained `reward_integral_for(address,address)` and `IStaker` gained `calculatePlatformFees(uint256)`. Both already exist on the deployed Arbitrum and Polygon contracts. Base and Optimism have no Convex deployment and are unaffected.
- A zero reward-token address is now skipped explicitly on both the sidechain and the Ethereum path. Previously it could match a synthetic token slot, since `getTokensInfo(false, false, true)` leaves those as `address(0)`, and the reward would be added to the wrong token. On sidechains `invalidateReward()` produces exactly that zero.
- No `reader_data` format change, no contract-index change, no action-gating change. Ethereum behaviour is unchanged.

---

## 2026-07-27 — commit `TBD` (Fluid T4 reader: one slot holds one nftId)

`FluidVaultT4Library` (`src/protocolReaders/fluidVaultT4Library.sol`) completes the Fluid migration: every slot of the `Dev1Reader` T4 range now stores `abi.encode(address vault, uint256 nftId)` — exactly 64 bytes — instead of `abi.encode(address vault, uint256[] nftIds)`. Any integration that still sends the array encoding will be rejected by `isVaultAllowed`. All four Fluid vault types now use the single-nftId payload.

- New payload format, unbound-slot marker (`nftId == 0`), ownership requirement in `isVaultAllowed`, single-id cross-slot uniqueness and the single-position balance path all behave exactly as described in the Fluid T1 entry below.
- Both T4 selectors — `operate` and `operatePerfect` — follow the same rule: a zero nftId in the calldata opens a brand-new position and is the only thing an unbound slot allows.
- Both T4 balance shapes are preserved: the same-pool branch (supply and borrow tokens identical, priced off one dex oracle) and the different-pools branch (separate smart-debt and smart-collateral peg oracles).
- `Dev1Reader` now guards the T4 payload length before decoding the vault for `getActionTypeBySelector`, same as for T1, T2 and T3.

---

## 2026-07-27 — commit `TBD` (Fluid T3 reader: one slot holds one nftId)

`FluidVaultT3Library` (`src/protocolReaders/fluidVaultT3Library.sol`) gets the same treatment as Fluid T1 and T2: every slot of the `Dev1Reader` T3 range now stores `abi.encode(address vault, uint256 nftId)` — exactly 64 bytes — instead of `abi.encode(address vault, uint256[] nftIds)`. Any integration that still sends the array encoding will be rejected by `isVaultAllowed`. Fluid T4 is unchanged and still uses the array payload.

- New payload format, unbound-slot marker (`nftId == 0`), ownership requirement in `isVaultAllowed`, single-id cross-slot uniqueness and the single-position balance path all behave exactly as described in the Fluid T1 entry below.
- Both T3 selectors — `operate` and `operatePerfect` — follow the same rule: a zero nftId in the calldata opens a brand-new position and is the only thing an unbound slot allows.
- `Dev1Reader` now guards the T3 payload length before decoding the vault for `getActionTypeBySelector`, same as for T1 and T2.

---

## 2026-07-27 — commit `TBD` (Fluid T2 reader: one slot holds one nftId)

`FluidVaultT2Library` (`src/protocolReaders/fluidVaultT2Library.sol`) gets the same treatment as Fluid T1: every slot of the `Dev1Reader` T2 range now stores `abi.encode(address vault, uint256 nftId)` — exactly 64 bytes — instead of `abi.encode(address vault, uint256[] nftIds)`. Any integration that still sends the array encoding will be rejected by `isVaultAllowed`. Fluid T3 and T4 are unchanged and still use the array payload.

- New payload format, unbound-slot marker (`nftId == 0`), ownership requirement in `isVaultAllowed`, single-id cross-slot uniqueness and the single-position balance path all behave exactly as described in the Fluid T1 entry below.
- Both T2 selectors — `operate` and `operatePerfect` — follow the same rule: a zero nftId in the calldata opens a brand-new position and is the only thing an unbound slot allows.
- `Dev1Reader` now guards the T2 payload length before decoding the vault for `getActionTypeBySelector`, same as for T1.

---

## 2026-07-27 — commit `TBD` (Fluid T1 reader: one slot holds one nftId)

`FluidVaultT1Library` (`src/protocolReaders/fluidVaultT1Library.sol`) moves to the same single-id model as the four DEX readers. Every slot of the `Dev1Reader` range 124..139 used to store `abi.encode(address vault, uint256[] nftIds)` (128 bytes for one id); it now stores `abi.encode(address vault, uint256 nftId)` — exactly 64 bytes. Any integration that still sends the array encoding will be rejected by `isVaultAllowed`. Fluid T2, T3 and T4 are unchanged and still use the array payload.

- New payload format: `abi.encode(address vault, uint256 nftId)`. Payloads of any other length are rejected, both by `isVaultAllowed` and by the `Dev1Reader` branch that decodes the vault for `getActionTypeBySelector`.
- A zero nftId is a valid payload and means "vault pinned, no position bound to this slot". The slot reports no balance, and `operate` with a non-zero nftId is rejected for it. Only `operate` with nftId 0 — which opens a brand-new position — works through an unbound slot.
- `isVaultAllowed` now requires a non-zero nftId to already belong to the Protector in that same vault (`positionByNftId(...).owner == protector` and `vault_data.vault == vault`), which is the check `getActionTypeByCalldata` already performed at action time. NftIds can no longer be pre-registered from the vault factory's `totalSupply()` before the position exists.
- The intended flow is now: activate the slot with `(vault, 0)`, call `operate(0, ...)` to open the position while compensating the outgoing value with `ProtocolAction.donation_mt_amount`, read the created nftId, then bind `(vault, nftId)` to the slot.
- Unbinding a position that still carries supply or debt fails with `E_55`, same as in the DEX readers.
- Cross-slot uniqueness is still enforced, now comparing single ids. Several slots may sit unbound (nftId 0) at the same time, including slots pinned to the same vault.
- The balance path no longer sums several positions per slot. A slot now contributes one position's supply minus its debt.

---

## 2026-07-27 — commit `TBD` (Aerodrome reader: one slot holds one tokenId)

`AerodromeLibrary` (`src/protocolReaders/aerodromeLibrary.sol`) moves to the same single-tokenId model as the Uniswap V3/V4 and Pancake readers, completing the migration for all four DEX readers. Every slot of the `Dev1Reader` aerodrome range used to store `abi.encode(uint256[] tokenIds)`; it now stores a single `abi.encode(uint256 tokenId)` — exactly 32 bytes. Any integration that still sends the array encoding will be rejected by `checkReaderData`.

- New payload format: `abi.encode(uint256 tokenId)`. Payloads of any other length are rejected. `Dev1Reader.getTokenBalances` skips aerodrome slots whose payload is not exactly 32 bytes. As with Pancake this is not a behavior change for actions: every id-carrying selector already refused any slot whose array did not hold exactly one id.
- A zero tokenId is a valid payload and means "slot is active but no position is bound to it". The slot reports no balance and every position-touching selector — including `approve`, `deposit`, `withdraw` and `getReward` — is rejected for it. Only `mint` works through an unbound slot.
- `checkReaderData` now requires the position to already belong to the strategy: a non-zero tokenId is only accepted if `_resolveState` reports `POOL` (held in the position manager by the Protector) or `STAKED` (staked in the pool's CL gauge on the Protector's behalf). TokenIds can no longer be pre-registered before they exist.
- The intended flow is now: activate the slot with tokenId 0, `mint` through it while compensating the outgoing value with `ProtocolAction.donation_mt_amount`, read the minted tokenId, then bind it to the slot.
- `mint` still reads no slot payload at all. It requires `recipient == protector` and both pool tokens to be tracked.
- Unbinding a position that still carries value fails with `E_55`, same as in the other DEX readers.
- Cross-slot uniqueness is still enforced, now comparing single ids. Several slots may sit unbound (tokenId 0) at the same time.
- `deposit` on a nonexistent tokenId now returns `NOT_ALLOWED` instead of bubbling up an ERC721 revert: the gauge is resolved (via a try/catch on `positions`) before the ownership check.

---

## 2026-07-27 — commit `TBD` (Pancake reader: one slot holds one tokenId)

`PancakeLibrary` (`src/protocolReaders/pancakeLibrary.sol`) moves to the same single-tokenId model as the Uniswap V3 and V4 readers. Every slot of the `Dev1Reader` range 180..195 used to store `abi.encode(uint256[] tokenIds)`; it now stores a single `abi.encode(uint256 tokenId)` — exactly 32 bytes. Any integration that still sends the array encoding will be rejected by `checkReaderData`.

- New payload format: `abi.encode(uint256 tokenId)`. Payloads of any other length are rejected. `Dev1Reader.getTokenBalances` skips Pancake slots whose payload is not exactly 32 bytes. In practice this is not a behavior change for actions: `getActionTypeByCalldata` already refused any slot whose array did not hold exactly one id.
- A zero tokenId is a valid payload and means "slot is active but no position is bound to it". The slot reports no balance and every position-touching selector is rejected for it. Only `mint` works through an unbound slot.
- `checkReaderData` now requires the position to already belong to the strategy: a non-zero tokenId is only accepted if `_resolveState` reports `POOL` (held in the position manager by the Protector) or `STAKED` (staked in MasterChefV3 on the Protector's behalf). TokenIds can no longer be pre-registered before they exist.
- The intended flow is now: activate the slot with tokenId 0, `mint` through it while compensating the outgoing value with `ProtocolAction.donation_mt_amount`, read the minted tokenId, then bind it to the slot.
- `mint` still reads no slot payload at all, exactly as before. It requires `recipient == protector` and both pool tokens to be tracked.
- Unbinding a position that still carries value fails with `E_55`, same as in the V3 and V4 readers.
- Cross-slot uniqueness is still enforced, now comparing single ids. Several slots may sit unbound (tokenId 0) at the same time.
- The balance path no longer sums several positions per slot. A slot now contributes one position's principal + fees, plus pending CAKE when the position is staked.

---

## 2026-07-27 — commit `TBD` (Uniswap V4 reader: one slot holds one tokenId)

`UniswapV4PoolLibrary` (`src/protocolReaders/uniswapV4PoolLibrary.sol`) moves to the same single-tokenId model as the Uniswap V3 reader. Every slot of the `Dev1Reader` range 1..8 used to store `abi.encode(uint256[] tokenIds)`; it now stores a single `abi.encode(uint256 tokenId)` — exactly 32 bytes. Any integration that still sends the array encoding will be rejected by `checkReaderData`.

- New payload format: `abi.encode(uint256 tokenId)`. Payloads of any other length are rejected. `Dev1Reader.getTokenBalances` skips V4 slots whose payload is not exactly 32 bytes.
- A zero tokenId is a valid payload and means "slot is active but no position is bound to it". The slot reports no balance, and `INCREASE_LIQUIDITY` / `DECREASE_LIQUIDITY` / `BURN_POSITION` inside `modifyLiquidities` are rejected for it. Only `MINT_POSITION` works through an unbound slot.
- `checkReaderData` now requires the Protector to already own the position: a non-zero tokenId is only accepted if `ownerOf(tokenId) == protector`. Ownership is checked before the hook check. TokenIds can no longer be pre-registered from `IPositionManager.nextTokenId()` before they exist.
- The intended flow is now: activate the slot with tokenId 0, run `modifyLiquidities` with `MINT_POSITION` while compensating the outgoing value with `ProtocolAction.donation_mt_amount`, read the minted tokenId, then bind it to the slot.
- `MINT_POSITION` no longer reads the slot payload at all. It still requires `hooks == address(0)` and `owner == protector`.
- Unbinding a position that still carries value fails with `E_55`, same as in the V3 reader.
- Cross-slot uniqueness is still enforced, now comparing single ids. Several slots may sit unbound (tokenId 0) at the same time.

---

## 2026-07-27 — commit `TBD` (Uniswap V3 reader: one slot holds one tokenId)

`UniswapV3PoolLibrary` (`src/protocolReaders/uniswapV3PoolLibrary.sol`) used to store `abi.encode(uint256[] tokenIds)` in every slot of the `nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2` range 4..254. Each slot now stores a single `abi.encode(uint256 tokenId)` instead — exactly 32 bytes. Any integration that still sends the array encoding will be rejected by `checkReaderData`.

- New payload format: `abi.encode(uint256 tokenId)`. Payloads of any other length are rejected.
- A zero tokenId is a valid payload and means "slot is active but no position is bound to it". The slot reports no balance and every position-touching action (`increaseLiquidity`, `decreaseLiquidity`, `collect`, `burn`) is rejected for it. Only `mint` works through an unbound slot.
- `checkReaderData` now requires the Protector to already own the position: a non-zero tokenId is only accepted if `ownerOf(tokenId) == protector`. Slots can no longer hold ids that do not belong to the strategy, and tokenIds can no longer be pre-registered before they exist.
- The intended flow is now: activate the slot with tokenId 0, `mint` through it while compensating the outgoing value with `ProtocolAction.donation_mt_amount`, read the minted tokenId, then bind it to the slot. Alternatively mint the position on the pilot's own wallet, transfer the NFT to the Protector, and bind it. No tokenId prediction is needed in either case.
- `mint` no longer reads the slot payload at all. It still requires `recipient == protector` and both pool tokens to be tracked.
- Unbinding a position that still carries value fails with `E_55`, because the value would drop out of the strategy balance. Empty the position (`decreaseLiquidity` + `collect`) before writing tokenId 0 over it.
- Cross-slot uniqueness is still enforced, now comparing single ids. Several slots may sit unbound (tokenId 0) at the same time.

---

## 2026-07-24 — commit `TBD` (Uniswap V4 reader: per-slot tokenIds, header removed)

`UniswapV4PoolLibrary` (`src/protocolReaders/uniswapV4PoolLibrary.sol`) previously used a header-slot model: `reader_data[Dev1Reader][UNISWAP_V4_RANGE_START=1]` held a single `uint256[] tokenIds` allowlist (up to 64 ids), and each subsequent slot in the range 2..8 acted as a per-position activation flag whose `contract_index N` resolved to the `(N - 1)`-th **owned** id via `resolveOwnedTokenId` (rank-count over live IERC721 ownership). This is the last of the NFT-based readers to move to the per-slot Fluid-style model; V3 / Pancake V3 / Aerodrome CL are already there. Each `contract_index` in [1..8] now independently stores `abi.encode(uint256[] tokenIds)`.

- New payload format: every V4 slot now stores `abi.encode(uint256[] tokenIds)` independently. `addTokenBalance` iterates every id in the slot, silently skips ids that are not currently owned by the Protector (`IERC721.ownerOf` try/catch), and adds each owned position's principal (oracle-priced against a fair sqrt from Chainlink feeds) + fees (via `PoolManager.getFeeGrowthInside` deltas). Positions in pools with non-zero hooks are silently skipped in balance (`pool_key.hooks != address(0)`) — same tolerance as before.
- Action gating (`getActionTypeByCalldata`): a single outer selector (`modifyLiquidities(bytes, uint256)`) unpacks a heterogeneous `(bytes actions, bytes[] params)` batch and walks each `Actions.*` code. `MINT_POSITION` requires `hooks == address(0)` and `owner == protector` and does NOT check `_ids.length` (mirrors Fluid T1's `nftId == 0` branch and V3/Aerodrome/Pancake mint behaviour). `INCREASE_LIQUIDITY` / `DECREASE_LIQUIDITY` / `BURN_POSITION` now require `_ids.length == 1 && _ids[0] == calldata.tokenId`, plus the pre-existing `_positionHasHooks` guard. `TAKE_PAIR` / `SWEEP` still enforce `recipient == protector`; `SETTLE_PAIR` remains whitelisted; every other action code returns `NOT_ALLOWED`. Result on the batch is unchanged: `(ALLOWED_WITH_BALANCE_ROUNDING, position_manager, permit2)`.
- Cross-slot uniqueness: `checkReaderData` scans every other active slot in the V4 range (8 slots max — near-free) on every write and rejects any payload that reuses an id already registered elsewhere. Same optimized `flags`-word scan used by V3/Pancake/Aerodrome. Additionally continues to reject hooked-pool tokenIds at write-time (`_positionHasHooks`) — that was already the header-model behaviour, preserved.
- Ownership at write-time intentionally NOT checked. Pre-registering a future tokenId ahead of its mint remains supported; the id enters accounting only after `IERC721.ownerOf(id) == protector`.
- Removed symbols: `MAX_TOKEN_IDS_PER_HEADER`, `resolveOwnedTokenId`, `areTokenIdsAllowed`. Signatures changed: `range_start` dropped from `addTokenBalance` / `getActionTypeByCalldata`; `range_length` added to `checkReaderData`.
- Preserved 1-for-1: `MODIFY_LIQUIDITIES` selector, `Q128` constant, `_positionHasHooks`, `_getUniswapV4AmountsInPool`, `_tryFindIndex`, native-ETH resolution via `protector.WETH_INDEX()`. All existing V4-specific validation stays untouched.
- Dev1Reader (`src/protocolReaders/Dev1Reader.sol`) updated at 4 call-sites (`getTokenBalances`, `getActionTypeBySelector`, `checkReaderData`, `getActionTypeByCalldata`) plus the old header/activation pre-gate in `getTokenBalances` collapsed to a single `protocol_data.length < 64` check; layout / payload-format comments for indexes 1..8 refreshed to per-slot description.
- Trust-model impact: identical for the single-id-per-slot use case that the header model supported in practice. Write-cost grows by ~8 slot SLOADs per V4 reader_data write (the smallest cross-slot scan of the four NFT readers — trivially cheap). No new external trust assumptions.
- Deployment: clean break with no on-chain migration. V4 is supported on Ethereum / Arbitrum / Base / Optimism / Polygon via `Dev1Reader` — a fresh Dev1Reader instance on each active chain + Protector pointer swap + re-registration of V4 slots under the new format is required. `UniswapV4PoolLibrary` is a linked external library and gets a fresh deploy alongside the new `Dev1Reader`.
- Test coverage in `test/unit/UniswapV4Test.t.sol` updated: `test_PerformMultipleActions_UniswapV4MintTwoPositions` reworked to use per-slot payloads on both slots (was header-with-rank-count activation); `test_GetTokenBalances_MultiSlot_NoDoubleCount_WhenFirstIdUnowned` removed (obsolete — the "double-count via dup across slots" scenario the test guarded is now forbidden at write-time by `checkReaderData` cross-slot scan); new tests added: `_RejectsCrossSlotDuplicate`, `_RejectsEmptyTokenIdList`, `_MultiIdSlot_IncreaseRejected`. All 22 tests in the suite pass.

---

## 2026-07-24 — commit `TBD` (Pancake V3 reader: per-slot tokenIds, header removed)

`PancakeLibrary` (`src/protocolReaders/pancakeLibrary.sol`) previously used a header-slot model: `reader_data[Dev1Reader][PANCAKE_RANGE_START=180]` held a single `uint256[] tokenIds` allowlist (up to 64 ids), and each subsequent slot in the range 181..195 acted as a per-position activation flag whose `contract_index N` resolved to the `(N - 180)`-th **owned** id via `resolveOwnedPosition` (which additionally applied POOL/STAKED state filtering via `INonfungiblePositionManager.ownerOf` vs `IMasterChefV3.userPositionInfos`). This mirrors the header→per-slot rework already applied to Uniswap V3 and Aerodrome. Each `contract_index` in [180..195] now independently stores `abi.encode(uint256[] tokenIds)`.

- New payload format: every Pancake slot now stores `abi.encode(uint256[] tokenIds)` independently. `addTokenBalance` iterates every id in the slot, resolves POOL/STAKED via `_resolveState`, and adds position amounts (both states) + pending CAKE rewards (STAKED only). Ids that are neither owned by the Protector nor staked on its behalf are silently skipped.
- Action gating (`getActionTypeByCalldata`): mint is always allowed if the slot decodes, recipient is the Protector, and both pool tokens are tracked — length is not constrained (mirrors Fluid T1's `nftId == 0` branch). `increaseLiquidity` / `decreaseLiquidity` / `collect` / `burn` / `safeTransferFrom` (POOL selectors) and `IMasterChefV3.withdraw` / `IMasterChefV3.harvest` / `IMasterChefV3.collect` (STAKED selectors) all require `tokenIds.length == 1 && tokenIds[0] == calldata.tokenId`, plus the same ownership / recipient / tracked-tokens / state checks the header model already ran.
- **Preserved outer POOL/STAKED state-branch** (differs from the Aerodrome rework). `INonfungiblePositionManager.collect(CollectParams)` and `IMasterChefV3.collect(CollectParams)` compile to the **same 4-byte selector** because both take an ABI-identical `CollectParams` struct — so the reader has to consult the resolved state to decide which contract is the correct callee. Keeping the outer state-branch is the cleanest way to preserve this dispatch.
- Cross-slot uniqueness: `checkReaderData` scans every other active slot in the pancake range (16 slots max — cheap) on every write and rejects any payload that reuses an id already registered elsewhere. The scan uses the reader's `flags` activation word to skip empty slots.
- Ownership at write-time is intentionally NOT checked. Pre-registering a future tokenId ahead of its mint remains supported: the id enters accounting only after `NFPM.ownerOf(id) == protector` or `MasterChefV3.userPositionInfos(id).user == protector`.
- Removed symbols: `MAX_TOKEN_IDS_PER_HEADER`, `resolveOwnedPosition`, `areTokenIdsAllowed`. Signatures changed: `range_start` dropped from `addTokenBalance` / `getActionTypeByCalldata`; `range_length` added to `checkReaderData`.
- Preserved 1-for-1: `PancakePositionState { NONE, POOL, STAKED }`, `_resolveState`, `_addPositionAmounts`, `_addPendingCake`, and every state-per-selector rule.
- Dev1Reader (`src/protocolReaders/Dev1Reader.sol`) updated at 4 call-sites (`getTokenBalances`, `getActionTypeBySelector`, `checkReaderData`, `getActionTypeByCalldata`) plus the old header/activation pre-gate in `getTokenBalances` collapsed to a single `protocol_data.length < 64` check; payload-format comments for indexes 180..195 refreshed.
- Trust-model impact: identical for the single-id-per-slot use case that the header model actually supported in practice. Write-cost grows by ~16 slot SLOADs per pancake reader_data write — pilot-controlled and infrequent.
- Deployment: clean break with no on-chain migration. Pancake V3 is present on Arbitrum/Base/Ethereum via `Dev1Reader` — new instances of Dev1Reader on those chains + Protector pointer swap + re-registration of pancake slots under the new format. `PancakeLibrary` is a linked external library and gets a fresh deploy alongside the new `Dev1Reader`.
- Test coverage in `test/unit/PancakeDevReaderTest.t.sol` updated: `test_PerformMultipleActions_PancakeCloseWithNoisyAllowlist` (header noise-mixing) replaced by `_RejectsCrossSlotDuplicate`, `_RejectsEmptyTokenIdList`, `_MultipleIdsInSingleSlot_BalanceSums_ActionsRejected`, `_NftTransferredOut_BalanceZeroAndActionRejected`. All 14 tests in the suite pass (10 existing pool/stake tests + 4 new coverage tests).

---

## 2026-07-24 — commit `TBD` (Aerodrome reader: per-slot tokenIds, header removed)

`AerodromeLibrary` (`src/protocolReaders/aerodromeLibrary.sol`) previously used a header-slot model: `reader_data[Dev1Reader][AERODROME_RANGE_START=196]` held a single `uint256[] tokenIds` allowlist (up to 64 ids), and each subsequent slot in the range 197..211 acted as a per-position activation flag whose `contract_index N` resolved to the `(N - 196)`-th **owned** id via `resolveOwnedPosition` (which additionally applied POOL/STAKED state filtering). This asymmetry between slot 196 (header) and the other 15 slots mirrored the pattern I just removed from Uniswap V3 and Pancake. The rework aligns Aerodrome with the Fluid T1 / Uniswap V3 per-slot model so each `contract_index` in [196..211] independently stores `abi.encode(uint256[] tokenIds)`.

- New payload format: every Aerodrome slot now stores `abi.encode(uint256[] tokenIds)` independently. `addTokenBalance` iterates every id in the slot, resolves POOL/STAKED via `_resolveState`, and sums principal + fees (POOL) or principal + accrued gauge reward (STAKED). Ids that are neither owned by the Protector nor staked on its behalf are silently skipped — same tolerance the header model had.
- Action gating (`getActionTypeByCalldata`): mint is always allowed if the slot decodes, recipient is the Protector, and both pool tokens are tracked — length is not constrained (mirrors Fluid T1's `nftId == 0` branch). `increaseLiquidity` / `decreaseLiquidity` / `collect` / `burn` / `approve` / `deposit` / `withdraw` / `getReward` all require `tokenIds.length == 1 && tokenIds[0] == calldata.tokenId`, plus the same ownerOf / recipient / tracked-tokens / gauge-state checks the header model already ran. `withdraw` / `getReward` additionally require the id to be currently staked on the Protector's behalf via `ICLGauge.stakedContains`; `approve` / `deposit` require it to be currently owned by the Protector (POOL state).
- Cross-slot uniqueness: `checkReaderData` scans every other active slot in the aerodrome range (16 slots max — cheap) on every write and rejects any payload that reuses an id already registered elsewhere. The scan uses the reader's `flags` activation word (`reader_data[reader][255]`) to skip empty slots.
- Ownership at write-time is intentionally NOT checked. Pre-registering a future tokenId ahead of its mint remains supported: the id enters accounting only after `NFPM.ownerOf(id) == protector` or `gauge.stakedContains(protector, id)`.
- Removed symbols: `MAX_TOKEN_IDS_PER_HEADER`, `resolveOwnedPosition`, `areTokenIdsAllowed`. Callers that used those directly must move to the new per-slot layout (only `Dev1Reader.sol` used them internally in this repo; both `checkReaderData` and `addTokenBalance` signatures also changed — `range_start` dropped from `addTokenBalance`/`getActionTypeByCalldata`, `range_length` added to `checkReaderData`).
- Preserved 1-for-1: `AerodromePositionState { NONE, POOL, STAKED }`, `_resolveState`, `_resolveGauge`, `_addPositionTotal`, `_addPositionPrincipal`, `_addStakeReward`, and every gauge-selector rule (approve/deposit/withdraw/getReward). All 9 supported selectors work exactly as before.
- Dev1Reader (`src/protocolReaders/Dev1Reader.sol`) updated at 4 call-sites (`getTokenBalances`, `getActionTypeBySelector`, `checkReaderData`, `getActionTypeByCalldata`) plus the old header/activation pre-gate in `getTokenBalances` collapsed to a single `protocol_data.length < 64` check; comments describing the payload layout for indexes 196..211 refreshed.
- Trust-model impact: identical for the single-id-per-slot use case that the header model actually supported in practice. Write-cost grows by roughly `active_aerodrome_slots * (SLOAD + decode)` per aerodrome reader_data write — pilot-controlled and infrequent, and bounded at 16 slots (negligible next to Uniswap V3's 251).
- Deployment: this is a clean break with no on-chain migration. Aerodrome is Base-only (`aerodromeNonfungiblePositionManager` = `address(0)` on OP/ARB/ETH/POL — see `Dev1ReaderDeploymentConfig.sol:82,129-130,223-224,270-271`), so only the Base `Dev1Reader` instance needs a new deployment + Protector pointer swap + re-registration of aerodrome slots under the new format. `AerodromeLibrary` is a linked external library and gets a fresh deploy alongside the new `Dev1Reader`. Existing header payloads in the old reader's storage do not need to be cleared — they are simply unreachable from the new reader.
- Test coverage in `test/unit/AerodromeDevReaderTest.t.sol` updated: `test_PerformMultipleActions_AerodromePoolForwardScanThroughSparseAllowlist` (header sparse-scan) replaced by `_RejectsCrossSlotDuplicate`, `_RejectsEmptyTokenIdList`, `_MultipleIdsInSingleSlot_BalanceSums_ActionsRejected`, and `_NftTransferredOut_BalanceZeroAndActionRejected`. All 13 tests in the suite pass (9 existing pool/stake tests + 4 new coverage tests).
---

## 2026-07-24 — commit `TBD` (Convex L2 rewards: getReward action type relaxed to WITHOUT_BALANCE_DECREASE)

**Correction (2026-10-30):** this entry no longer describes the code. Commit `4d03e73` (2026-08-21) returned sidechain `getReward` to `ALLOWED_WITH_BALANCE_ROUNDING` without a log entry. Ethereum keeps `ALLOWED_WITHOUT_BALANCE_DECREASE`. The under-reporting between checkpoints described below was fixed by the 2026-07-27 entry and the 2026-10-23 entry.

`convexRewardsLibrary.getActionTypeBySelector` in `src/protocolReaders/convexRewardsLibrary.sol` used to classify `getReward` as `ALLOWED_WITH_BALANCE_ROUNDING`. That type is symmetric — it requires the reader's pre-account of pending rewards (in `addTokenBalances`) to match, within rounding, the amount the pool actually pays on the checkpoint fired by `getReward`. On Ethereum this held because `_addL1RewardBalance` reads live `earned(account)` off the L1 BaseRewardPool (which is a pure view). On L2 (Arbitrum/Base/Optimism) the sidechain `ConvexRewardPool` does not expose a view `earned` — its `earned(address)` mutates state via `_calcRewardIntegral`, so the reader reads the stored `claimable_reward(token, account)` mapping instead. That mapping is only refreshed during a `_checkpoint`; between checkpoints it stays stale while the pool's internal integrals keep accruing. When a pilot calls `getReward` after the position has accrued but before any external checkpoint, the reader's pre-account reports `0` for the tracked reward token, the pool checkpoints and pays out the true accrual, and the `ROUNDING` guard sees `_increase > 0 && _decrease == 0` → `_relative_delta_base = _decrease = 0` → `_max_relative_delta = 0` → E_56 revert on every non-trivial L2 claim.

- New classification: L2 branch (and L1 branch — the selector split still happens at `:22-23`) returns `ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE`. Guard invariant in `ProtectorV2.sol:585-586` becomes `_increase >= _decrease`: a claim that grows the tracked balance is allowed, a nop claim (nothing pending, or all reward tokens untracked) is allowed, only a claim that somehow shrinks tracked balances reverts (E_54). This unblocks the L2 E_56 without touching `addTokenBalances`, and matches L1 semantics for free (L1 pre-account was already balance-neutral, so `_increase == _decrease` there — same guard passes).
- What the change intentionally does NOT fix: L2 `getMainTokenTotalBalance` still under-reports Convex rewards between checkpoints (the stale `claimable_reward` read at `:56` is unchanged). The tracked-token NAV only jumps up at claim time rather than accruing continuously. This is a visibility issue, not a safety one — HWM fees are computed off the same snapshot, so users exiting between claims exit at the pre-claim NAV. If continuous accrual visibility on L2 becomes a requirement, the follow-up is a view-safe replica of the pool's `_calcRewardIntegral` (using `rewards(i)`, `totalSupply`, `balanceOf`, `reward_integral_for(token, account)`) — deferred.
- Trust-model impact: the guard is strictly weaker than the previous `ROUNDING` bound. Under `ROUNDING`, any deviation from "claim = balance-neutral" beyond rounding would revert — catching upstream anomalies such as an upgradeable Convex pool routing tokens somewhere unexpected. Under `WITHOUT_BALANCE_DECREASE`, any-magnitude upward drift passes silently as long as no tracked balance decreases. For a fixed `getReward(address)` selector on an already-registered Convex L2 pool this is acceptable — the amount paid is bounded by the pool's public emission schedule — but this action type would be the wrong default for any future non-`getReward` classification through the same library.
- Trust-model impact for L1: strict no-op — the pre-account is exact under both types, so both invariants held and continue to hold.
- Compilation clean under `forge build` (via_ir, 0.8.30). No test coverage change in this commit. Existing `testConvex_ClaimRewards` at `test/unit/ConvexDevReaderTest.t.sol:235` does not reproduce the pre-fix E_56 because (a) it calls `getReward` immediately after `deposit` with no `vm.warp`, so live earned is ~0, and (b) `_buildConfigWithReader` does not include any Convex reward token (CRV/CVX/crvUSD/ARB) in `config.tokens`, so the guard never sees a delta on tracked tokens. A follow-up test PR should add a repro with `vm.warp(block.timestamp + N days)` and CRV registered as a tracked token — that test would have caught the bug under the old classification and should continue to pass under the new one.

---

## 2026-07-24 — commit `TBD` (Uniswap V3 reader: per-slot tokenIds, header removed)

`UniswapV3PoolLibrary` in `src/protocolReaders/uniswapV3PoolLibrary.sol` and its host reader `nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2` (`src/protocolReaders/nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2.sol`) previously used a header-slot model: `reader_data[reader][UNISWAP_V3_RANGE_START]` held a single `uint256[] tokenIds` allowlist (up to 251 ids), and each subsequent slot in the range acted as a per-position activation flag whose `contract_index N` resolved to the `(N - UNISWAP_V3_RANGE_START)`-th tokenId currently owned by the Protector. This asymmetry between slot 4 (header) and the rest of the range made the V3 range structurally different from every other multi-instance protocol in the codebase (Fluid vault ranges, Convex, Pendle markets, …) — all of which store per-slot payloads. The rework unifies V3 with the Fluid T1 pattern so slots become independent and the reader has one uniform mental model.

- New payload format: every V3 slot now stores `abi.encode(uint256[] tokenIds)` independently. There is no header slot. Balance accounting sums principal + unclaimed fees across every id in the slot that is still owned by the Protector; ids that were burned or transferred out are silently skipped (same tolerance the header model had).
- Action gating (`getActionTypeByCalldata`): mint is always allowed if the slot decodes, recipient is the Protector, and both pool tokens are tracked — length is not constrained (mirrors Fluid T1's `nftId == 0` branch). `increaseLiquidity` / `decreaseLiquidity` / `collect` / `burn` all require `tokenIds.length == 1 && tokenIds[0] == calldata.tokenId`, plus the same ownerOf / recipient / tracked-tokens checks the header model already ran.
- Cross-slot uniqueness: `checkReaderData` scans every other active slot in the V3 range on every write and rejects any payload that reuses an id already registered elsewhere. The scan uses the reader's `flags` activation word (`reader_data[reader][255]`) to skip empty slots, keeping the worst-case at ~active-slots SLOADs rather than 250. Empty payload (`abi.encode(new uint256[](0))`) is rejected — a slot that is registered must carry at least one id; deactivation still goes through the zero-length spec-action path that `ProtectorV2._activateContractAndStoreReaderData` already handles.
- Ownership at write-time is intentionally NOT checked. Pre-registering a future tokenId ahead of its mint remains supported: the id enters accounting only after `NPM.ownerOf(id) == protector`. This is a straight port of the header-model tolerance.
- Removed symbols: `MAX_TOKEN_IDS_PER_HEADER`, `resolveOwnedTokenId`, `areTokenIdsAllowed`, `UNISWAP_V3_PROTOCOL_DATA_INDEX`. Any external tooling that referenced them by name needs to move to per-slot payloads.
- Trust-model impact: strict reduction versus pre-fix on the read path (semantics are identical for the single-id-per-slot use case that the header model actually supported in practice) and unchanged on the write path other than an added cross-slot dupe scan. No new external trust assumptions. Write cost grows by roughly `active_v3_slots * (SLOAD + decode)` per V3 reader_data write; pilot-controlled and infrequent.
- Deployment: this is a clean break with no on-chain migration. Any already-deployed instance of `nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2` stays bound to the old library through its immutable bytecode and continues to expect the header payload; a new instance must be deployed and V3 slots re-registered under the new format before the Protector points at it. Existing header payloads in the old reader's storage do not need to be cleared — they are simply unreachable from the new reader.
- Compilation clean under `forge build` (via_ir, 0.8.30). Test coverage in `test/unit/NativeUnWrap_Aave_US3Pools_USUniRouter_Permit2.t.sol` updated in-place: `_RejectsTokenIdsOutsideIndexRange` (header cap enforcement) replaced by `_RejectsCrossSlotDuplicate` and `_RejectsEmptyTokenIdList`; multi-mint test rewritten to use per-slot single-id payloads; new coverage `_MultipleIdsInSingleSlot_BalanceSums_ActionsRejected` (multi-id balance sum + length-guard on actions) and `_NftTransferredOut_BalanceZeroAndActionRejected` (silent skip on ownership loss). All 20 tests in the suite pass.

---

## 2026-07-24 — commit `0da8a97` (StakeDAO accountant: fix wrong-protocol address on Arbitrum and Ethereum)

`script/deploy/Dev1ReaderDeploymentConfig.sol` was configuring `stakeDaoAccountant` to `0xC64dDf4bAB7fDEcA7086ec22d785472ABc29364a` on both Arbitrum (line 109) and Ethereum (line 203). That address is the StakeDAO **Balancer** accountant (`PROTOCOL_ID = bytes4(keccak256("BALANCER"))`, `REWARD_TOKEN = BAL`). The correct StakeDAO **Curve** accountant on both chains is `0x93b4B9bd266fFA8AF68e39EDFa8cFe2A62011Ce0` (per `stake-dao/offchain-registry`, `curve/{arbitrum,ethereum}/ACCOUNTANT`). Base and Optimism were already correct at `0x8f872cE018898ae7f218E5a3cE6Fe267206697F8`.

- Impact on already-deployed instances of `Dev1Reader` on Arbitrum/Ethereum: `STAKEDAO_ACCOUNTANT` is `immutable` in `src/protocolReaders/Dev1Reader.sol:152`, so any live reader constructed from the old config is stuck with the Balancer accountant. `stakeDAOVaultLibrary.addTokenBalances` reads `stake_dao_accountant.vaults(vault)` and `.accounts(vault, protector)` on a StakeDAO Curve vault; the Balancer accountant does not know that vault, so both calls return zeros and `_pending_rewards = 0`. Result: **all StakeDAO Curve claimable rewards on Arbitrum/Ethereum were silently under-counted to zero in the NAV snapshot**, and any `claim()` routed through it would net zero. No funds at risk (only unrealised rewards); users exiting during the misconfig window exited with a NAV that omitted pending StakeDAO Curve rewards on those two chains.
- Why the existing guard didn't catch it: `stakeDAORewardsLibrary._isRegisteredAccountant` (`src/protocolReaders/stakeDAORewardsLibrary.sol:23-47`) reads `PROTOCOL_ID` from the accountant itself and verifies `ProtocolController.accountant(PROTOCOL_ID) == accountant`. The Balancer accountant self-registers under the Balancer PID, so the check trivially passes even though the accountant belongs to a different protocol than the vaults being priced. The check is a "this address is a live StakeDAO accountant" gate, not a "this accountant matches the vault's protocol" gate. A follow-up (out of scope for this PR) is to resolve `accountant/allocator/locker` on demand from `vault.PROTOCOL_CONTROLLER()` so the reader cannot be misconfigured this way in the first place.
- No source-tree changes outside `Dev1ReaderDeploymentConfig.sol` — the reader library code is unchanged. Live Arbitrum/Ethereum deployments require a new `Dev1Reader` instance and a Protector pointer swap to pick up the fix. Base/Optimism deployments are unaffected. Compilation clean under `forge build`.

---

## 2026-07-23 — commit `TBD` (Pendle PT valuation: min of spot and 15-min TWAP)

- `addTokenBalances` now calls `getPtToAssetRate` twice — with `duration = 0` (spot) and `duration = 900` (15-min TWAP) — and uses `Math.min(spot_rate, twap_rate)` as the effective rate. `amount = pt_balance * rate / 1e18` is monotonic in `rate`, so `min` on the rate is equivalent to `min` on the amount; one `Math.mulDiv` at the end keeps the 512-bit safety and avoids a second multiplication. Two constants replace the old `PENDLE_DURATION`: `PENDLE_SPOT_DURATION = 0` and `PENDLE_TWAP_DURATION = 900`. Constant rename is deliberate — a single unqualified `PENDLE_DURATION` next to a second window would misread at review; the split makes the intent visible at the call site.
- `isMarketAllowed` gains a write-time probe: `try pendle_oracle.getPtToAssetRate(market, PENDLE_TWAP_DURATION) returns … catch return false`. Pendle's oracle reverts when the market's observation ring buffer cannot serve the requested TWAP window (needs `PMarket.increaseObservationsCardinalityNext(N)` bumped and the buffer filled to a state where the oldest observation is at least `900` seconds old). The probe forces the pilot to bump-and-warm the market before registering it, so `addTokenBalances` can never revert on the TWAP call for a registered market at write time. Post-write degradation (e.g. Pendle governance replacing an oracle contract, market approaching expiry) is not defended against — that path yields the same DoS window as the other unfixed M-4-shape libraries (Convex rewards, Fluid T2/T3/T4, Morpho IRM, StakeDAO accountant) and is covered by the same emergency-action rationale documented in the reverted Compound entry below.
- The 15-minute TWAP caps the rate used to value the PT position. The valuation can fall when the spot rate falls below the TWAP.
- User-observable effect on live deployments: any PT market with a warm 15-min buffer continues to work unchanged, with the effective rate being spot 99%+ of the time (spot and TWAP align under normal conditions). Any PT market where the buffer was left at cardinality 1 will start returning `false` from `isMarketAllowed` and refuse re-registration. To restore accounting the pilot must call `PMarket.increaseObservationsCardinalityNext(N)` on the market and wait for the buffer to warm past 900 seconds, then re-register. Existing live registrations are not re-validated automatically — they will start double-calling the oracle from the next `getMainTokenTotalBalance()` invocation, so a live market with a cold buffer will DoS the snapshot until pilot clears the `contract_index` (emergency path). Recommend a manual off-chain audit of currently-registered Pendle markets against the new 900-sec probe before this change ships to any network with live PT positions.
- Compilation clean under `forge build`; no new warnings on `pendleLibrary.sol` (pre-existing `mixed-case-variable` notes are the codebase's `snake_case` convention). No test coverage added yet — existing PT tests exercise markets with warm buffers on the Ethereum fork, so the min semantics can be verified by comparing PT contribution before/after against a hand-computed `min(spot, twap)`; new coverage for the cold-buffer rejection at `isMarketAllowed` requires either an unwarmed Pendle market fork block or a stub — deferred to a follow-up test PR.

---

## 2026-07-23 — commit `TBD` (Compound Comet ABI probe — M-4 fix reverted)

The `isCometAllowed` probe added on 2026-07-22 (`ceff21f`, see entry below) is rolled back. `src/protocolReaders/compoundCometLibrary.sol` returns to the pre-`ceff21f` behaviour: `isCometAllowed` validates only `ICompoundConfigurator.getConfiguration(comet).baseToken != address(0)` and does not probe `comet.baseToken()`, `assetList()`, `numAssets()`, `getAssetInfo(0)`, `collateralBalanceOf`, `balanceOf`, `borrowBalanceOf`. The seven external calls remain in `_addTokenBalancesForComet` (read path), so if one of them ever reverts on a registered comet, `Dev1Reader.getTokenBalances` reverts, `getMainTokenTotalBalance` reverts, and both user-facing exit paths (`requestUserLiquidityDecrease`, `decreaseUserLiquidity`) revert. M-4 is knowingly re-opened as an unfixed finding.

- Rationale for the revert: the write-time probe closed one narrow window — pilot registering an obviously-broken comet at `_activateContractAndStoreReaderData` time — but did not close the wider window where a comet passes the probe on the write, and later drifts (Compound governance upgrades an `extensionDelegate`, changes an assetList wiring, deploys a market whose configurator entry precedes storage initialisation, etc.). The realistic failure mode is post-write, not write-time. The emergency-action path on `performMultipleActions` (`ProtectorV2.sol:540-568`, `_is_emergency_action` gate at L547 skips both pre- and post-snapshots and every action's balance-delta check) already lets pilot+platform+confirmer defuse a DoS by clearing the broken `contract_index` from `reader_data` — no NAV snapshot is called on that path. Given the emergency escape hatch exists, the audit-side burden of a partial fix (looks like the class is closed, only the write window is guarded) was judged higher than the incident-response burden of leaving the class open with a documented escape hatch. The revert is a deliberate trade-off, not an oversight.
- User-visible operational contract: an active-mode DoS on Compound reads still forces an emergency-signed maintenance transaction from pilot+platform+confirmer to clear the broken `contract_index` before regular exits resume. `maintenanceReaderProd` is the tooling path (`getTokenBalances` on it always reverts, so it is only reachable in emergency mode). During the DoS window, `increaseUserLiquidity`, `requestUserLiquidityDecrease`, `decreaseUserLiquidity`, and `chargeRegularHWMFees` all revert. Funds are not at risk; the strategy pauses until the emergency response completes.
- What did NOT revert from `ceff21f`: the Convex and GMX fixes in the same commit (`convexDepositLibrary.sol`, `convexRewardsLibrary.sol`, `gmxLibrary.sol`, interfaces `IRewardContractL1.sol` / `IStakerL1.sol`, test `EthereumConvexAbiMismatchTest.t.sol`) all remain in place. This entry is scoped strictly to the Compound Comet probe.
- Imports of `IComet`, `IAssetList`, `AssetInfo`, `ICompoundConfigurator`, `CompoundConfiguration` are retained — `_addTokenBalancesForComet` still uses them.
- Compilation clean under `forge build`. No test changes: no test in the current suite exercised the added probe branches, so nothing needs removing.
- Follow-up (not done here, documented for continuity): the same "allow-check does less than read-path" pattern exists in `convexRewardsLibrary.sol` (highest severity, external booster registers pools autonomously), `fluidVaultT2/T3/T4Library.sol` (oracle path), `morphoMarketLibrary.sol` (IRM path), `stakeDAOVaultLibrary.sol` (accountant sig-mismatch), and lightly in `aerodromeLibrary.sol` (gauge path). All left as-is under the same emergency-escape-hatch rationale. If that rationale is reversed later, revisit all six together rather than piecemeal.

---

## 2026-07-23 — commit `TBD` (Pendle PT accounts via EIP-5115 asset — M-6)

`PendleLibrary` in `src/protocolReaders/pendleLibrary.sol` previously treated `ISYToken.yieldToken()` as if it were the SY's underlying value asset: `addTokenBalances` computed a `pt_to_sy_rate`-scaled amount and dropped it into the protector token slot indexed by `yieldToken`, then priced that slot with the yieldToken's Chainlink feed. This silently equated SY with yieldToken at 1:1 both in value and in decimals. That equality does not hold in general — Pendle SY is an EIP-5115 wrapper whose *asset* (the thing 1 SY redeems to) can differ from its *yieldToken* (the thing SY holds internally). Two concrete on-chain examples on the fork used by tests: the wstETH-based SY (`0xcbC7…0C0BC`) has yieldToken=wstETH but `assetInfo()` returns stETH; the sUSDe-based SY has yieldToken=sUSDe but `assetInfo()` returns USDe. In both cases the SY internally accrues yield against the asset, so `SY.exchangeRate()` drifts away from 1e18 over time, and using yieldToken as the value anchor produces a systematic NAV skew that grows with the SY's rate. Even in the value-neutral case, SY is 18-decimal by Pendle convention while an asset like USDC is 6-decimal, so a mismatched-decimal SY would silently overcount by 10^12 in the yieldToken slot. Operator-gated (pilot has to register a market), so severity is Medium, but the drift is monotonic and unbounded per accruing epoch, so LP share pricing / HWM fee accrual walk off truth quietly.

- `ISYToken.sol` extended with the EIP-5115 `assetInfo()` selector — returns `(AssetType, address, uint8)` where `AssetType` is the standard enum `{ TOKEN, LIQUIDITY }`. `yieldToken()` is kept in the interface for diagnostics but is no longer read by accounting. Matches the actual on-chain ABI of Pendle SY tokens (verified via `cast call assetInfo()(uint8,address,uint8)` against wstETH and sUSDe SYs on the Ethereum fork).
- `IPendlePYLpOracle.sol` extended with `getPtToAssetRate(market, duration) → uint256` — Pendle's own oracle method that composes `getPtToSyRate * SY.exchangeRate / 1e18` internally, so the returned rate already folds both the accrual factor and any decimal difference between PT (Pendle-canonical 18-dec) and the asset. Callers apply `asset_wei = pt_wei * rate / 1e18` and get amount in asset-wei directly, no rescaling by hand. Same primitive the Pendle team recommends for integrators pricing PT off the oracle.
- `PendleLibrary.addTokenBalances` now resolves the value token via `ISYToken(sy).assetInfo()` instead of `yieldToken()`; skips silently if `assetType != TOKEN` (LIQUIDITY assets are LP tokens and need a bespoke oracle, not a Chainlink feed); resolves the target slot by the asset address; multiplies through `getPtToAssetRate` using `Math.mulDiv` (defensive, keeps the multiplication safe under 512-bit intermediate regardless of PT / rate magnitude). Constant renamed `PT_TO_SY_RATE_SCALE` → `PENDLE_RATE_SCALE` — same 1e18, shared by both oracle methods, so the old name became misleading once we stopped calling the SY-rate variant.
- `PendleLibrary.isMarketAllowed` now enforces the same asset invariant at write time: the market's SY must resolve to a `TOKEN`-typed asset that is (a) tracked in the protector's `tokens[]` and (b) has a non-zero Chainlink feed. LIQUIDITY assets, unknown assets, and assets without a feed are rejected. The pre-fix check on `yieldToken()` had the same shape but against the wrong address, so market lists compiled against the old logic may now include markets that the new logic refuses — intentional, and exactly the drift the finding was about.
- Trust-model impact: the reader now trusts Pendle's own oracle (`getPtToAssetRate`) to combine PT/SY and SY.exchangeRate correctly. Strict trust reduction versus the pre-fix implementation, which trusted the same oracle for PT/SY *and* silently assumed `SY.exchangeRate() == 1e18`. Everything the oracle computes is Pendle-audited and used by their own SDK / router — same contract surface every Pendle integrator relies on.
- User-observable effect on existing pilot deployments: any Pendle market currently registered where `SY.assetInfo().assetAddress ≠ SY.yieldToken()` and the asset is NOT already in the protector's `tokens[]` will start returning `0` from `addTokenBalances` (silent skip) and refuse re-registration. To restore accounting the pilot must add the asset to the token list (with a feed) and re-register the market. On markets where asset == yieldToken and both have 18 decimals, behaviour is unchanged in the value dimension — the rate simply comes through a slightly different oracle path (`getPtToAssetRate` vs `getPtToSyRate`) that folds the identity `SY.exchangeRate()==1e18` implicitly.
- Test coverage: `test/unit/PendleDevReaderTest.t.sol` `_buildConfigWithReader` extended by one entry — `STETH (0xae7a…fe84)` with the mainnet `STETH/USD` Chainlink feed `0xCfE5…B4a8`, inserted in address-sorted order between `USDC` and `WETH` so the ascending-address invariant holds; the wstETH-market tests would otherwise revert with E_43 at market registration because the wstETH SY's asset is stETH not wstETH. New test `testPendle_RejectsMarketWhenAssetNotTracked` explicitly asserts the invariant: build a protector *without* stETH, try to register the wstETH Pendle market, expect revert. Existing sUSDe tests were already passing (USDe is tracked).

---

## 2026-07-23 — commit `TBD` (Convex rewards L1-mainnet support)

`ConvexRewardsLibrary` in `src/protocolReaders/convexRewardsLibrary.sol` previously used only L2-sidechain Convex reward-pool ABI (`convexPoolId`, `rewardLength`, `rewards(i)`, `claimable_reward`) in both write-path (`isRewardPoolAllowed`) and read-path (`addTokenBalances`). On Ethereum L1 the equivalent contract (`BaseRewardPool`, e.g. 3CRV `0x689440f2Ff927E1f24c72F1087E1FAF471eCe1c8`) exposes a different set of selectors: `pid`, `rewardToken`, `earned(address)`, `extraRewardsLength`, `extraRewards(i)`. As a result any attempt to register a mainnet BaseRewardPool as `reader_data` for a Convex-rewards `contract_index` was rejected: `isRewardPoolAllowed` called `convexPoolId()`, which does not exist on the mainnet pool, the try/catch caught, and returned false. `_activateContractAndStoreReaderData` then reverted with reason 43. Effect: Convex rewards accounting was structurally impossible on Ethereum mainnet — pilot could not attach a rewards pool, so NAV never counted pending CRV/CVX and the `getReward(address,bool)` action itself was unreachable through the reader-data-gated action path. `convexDepositLibrary` had already been made chainid-aware for `poolInfo` decoding and for deposit/withdraw selectors; this fix brings the rewards library to the same level.

- `IRewardContractL1.sol` extended with the five read-view selectors used by mainnet `BaseRewardPool` and its `VirtualBalanceRewardPool` extra-rewards children: `pid()`, `rewardToken()`, `earned(address)`, `extraRewardsLength()`, `extraRewards(uint256)`. The primary reward token is exposed by the pool itself; every extra reward is a separate contract that carries its own `rewardToken()` and `earned(address)`. This mirrors the on-chain contract layout Convex has used on mainnet since launch — no ABI invention, no probe of undocumented behaviour.
- `ConvexRewardsLibrary.isRewardPoolAllowed` now branches on `block.chainid`. On `ETHEREUM_CHAIN_ID` it try/catches `IRewardContractL1(reward_pool).pid()` and cross-checks `booster.poolInfo(pid).crvRewards == reward_pool`. On every other chain it keeps the existing L2 path via `convexPoolId()`. Same accept/reject semantics on both branches — a pool is allowed iff (a) its self-reported pid resolves through the booster and (b) the booster's `crvRewards` slot for that pid matches the pool address the pilot supplied. Same defence against pilot pointing at an off-registry contract.
- `ConvexRewardsLibrary.addTokenBalances` also branches. On L1 it reads `earned(protector)` from the primary pool (per its `rewardToken()`), then iterates `extraRewardsLength()` and reads `earned(protector)` from each extra-rewards child (per its own `rewardToken()`). On other chains it keeps the existing `rewardLength / rewards(i) / claimable_reward` loop. New helper `_addL1RewardBalance` unifies the "find token index → sanity-guard `earned` → add" step so the branch body stays small; helper is private and non-mutating.
- `_getPoolInfo` was already chainid-aware for the 5-word (L2) vs 6-word (L1) `poolInfo` decode — no change needed there. Same for `getActionTypeBySelector` which was already chainid-aware for `getReward(address)` (L2) vs `getReward(address,bool)` (L1).
- Trust-model impact: none new. On L1 the pilot can now register a `BaseRewardPool`, but only one whose `pid()` maps back through the booster registry to the same address — exactly the invariant enforced on L2. Pilot cannot inject an arbitrary contract and have Protector count its `earned()` output. The `earned(address)` return path is bounded by `uint256(type(int256).max)` sanity, matching the L2 branch.
- User-observable effect on L1 deployments: after this fix, TVL correctly includes pending CRV/CVX rewards for any Convex position the pilot registers under a `CONVEX_REWARDS_INDEX` (66–81) slot. On L1 deployments that already have live Convex deposits registered but no rewards pool, NAV was previously under-counting by exactly the unclaimed rewards value; once pilot writes the corresponding reward pool into a rewards slot, NAV jumps by that value and users get the correct exit rate. Not a retroactive migration — pilot must perform the write action for the jump to happen.
- L2 regression: `test/unit/ConvexDevReaderTest.t.sol` (Arbitrum fork, 4 tests) passes unchanged. L2 code path is unmodified except by the new `if (block.chainid == ETHEREUM_CHAIN_ID)` guard that short-circuits to L1 handling only when chainid matches, otherwise the pre-fix control flow runs verbatim.
- New coverage: `test/unit/EthereumConvexDevReaderTest.t.sol` (Ethereum mainnet fork) is a straight port of the Arbitrum suite with mainnet Convex ABI (`deposit(uint,uint,bool)`, `withdrawAndUnwrap`, `withdrawAllAndUnwrap`, `getReward(address,bool)`), Curve 3Pool (pid=9, LP `0x6c3F90f043a72FA612cbac8115EE7e52BDe6E490`, `add_liquidity(uint256[3],uint256)`) and stripped hand-built `Config` (no CCTP, no sequencer feed, four ordered tokens DAI/USDC/WETH/USDT). All 4 scenarios (Stake, Unstake, UnstakeAll, ClaimRewards) pass on the fix. Prior to this library patch, only 3 of the 4 passed — ClaimRewards reverted with E_43 exactly at the reward-pool registration action, which was the entry point for this diagnosis.
- Not addressed here: separate deployment concern — the M-1 hash-gate widening from 2026-07-22 now watches `convexRewardsLibrary.sol` (it was already in `WATCHED_SOURCES` pre-M-1), so this bytecode change will trigger auto-redeploy of `Dev1Reader` on all four networks in the `deploy-dev1reader-if-needed.sh` cadence. `Dev1Reader` addresses in `public/v2/reader-addresses.json` will rotate on next run for arbitrum/optimism/base/polygon; ethereum is not in that script's network list, so mainnet redeploy remains a manual operation.

Each entry has:
- date of the change
- commit hash
- short plain-English description of what broke

---

## 2026-07-22 — commit `TBD` (Compound Comet ABI probe — M-4, partial)

`CompoundCometLibrary.isCometAllowed` in `src/protocolReaders/compoundCometLibrary.sol` is the `checkReaderData` gate invoked from `ProtectorV2._activateContractAndStoreReaderData` whenever pilot writes a Compound Comet address into `reader_data`. Previously it delegated ABI validation entirely to `ICompoundConfigurator.getConfiguration(comet).baseToken != address(0)` — a check on the *configurator's registry*, not on the comet proxy itself. The read-path function `_addTokenBalancesForComet` (same file) then unconditionally called seven external methods on the comet: `assetList()`, `numAssets()`, `getAssetInfo(i)`, `collateralBalanceOf(protector, asset)`, `baseToken()`, `balanceOf(protector)`, `borrowBalanceOf(protector)`. If any one of those reverted — because the comet was a partially-initialised proxy, a non-standard experimental market, or a market whose configurator entry existed before the comet's `extensionDelegate` was wired up — `Dev1Reader.getTokenBalances` reverted → `getMainTokenTotalBalance` reverted → every user's `requestUserLiquidityDecrease` / `decreaseUserLiquidity` reverted. Global DoS on withdrawals, triggerable by pilot's write of a single misconfigured comet address that passes configurator's baseToken check.

- `isCometAllowed` now extracts the configurator's `baseToken` (via the existing try/catch on `getConfiguration`) and then, inline in the same function body, runs the exact same external calls the read path makes later — each wrapped in `try/catch`, `return false` on any revert or hard-invariant violation. No new helper function; everything lives inside `isCometAllowed`:
  - `comet.baseToken()` must equal the configurator's `baseToken` (catches configurator↔comet desync — a partially-deployed comet whose configurator entry was set but whose storage was not initialised will return `address(0)` on the comet side while returning a real token on the configurator side).
  - `comet.assetList()` must return a non-zero delegatee address.
  - `IAssetList(assetList).numAssets()` must succeed.
  - If `numAssets > 0`, both `IAssetList.getAssetInfo(0)` and `IComet.collateralBalanceOf(protector, sample.asset)` must succeed. The `i == 0` sample is representative: read-path also iterates from `i = 0`, so a broken `getAssetInfo` selector is guaranteed to hit index 0 first, and `collateralBalanceOf` on a valid asset checks the selector without needing to loop all assets (adds ~2k gas per registration, negligible for a write-time-only path).
  - `comet.balanceOf(protector)` and `comet.borrowBalanceOf(protector)` must succeed. Both return 0 for a fresh protector position, so they don't gate on actual position state, only on selector wiring.
- Selector coverage is exhaustive against `_addTokenBalancesForComet`: subagent-verified 7-of-7 external call parity between probe and read path, plus signature parity against `IComet.sol` / `IAssetList.sol`. Nothing else in the read path can revert on ABI grounds — only on `_toInt256` overflow, which is an internal arithmetic invariant unrelated to comet wiring.
- **Not addressed (explicitly out of scope, tracked as separate concern)**: the probe defends only against comets that are already broken *at the moment pilot writes reader_data*. It does not defend against **post-write** breakage — e.g. Compound governance replacing `extensionDelegate` of an existing comet with a new implementation that removes or renames one of the seven selectors. That is the more likely real-world failure mode for a live deployment. Full defence requires wrapping `_addTokenBalancesForComet` itself in a try/catch at the `Dev1Reader` level so that a post-upgrade breakage skips the comet's NAV contribution instead of DoSing the whole strategy. That fix is deliberately deferred: it requires touching Dev1Reader (adds a new read-path try/catch boundary and changes the fan-out shape), which has cross-cutting size and gas implications across all 27 linked libraries, and warrants its own review pass. This ticket is the cheaper, less invasive half of a two-part defence-in-depth strategy — it prevents pilot from registering an obviously-broken comet, but the DoS window on post-write governance changes remains open.
- Trust-model impact: pilot cannot register a partially-initialised or non-standard comet by mistake. Pre-existing registrations are not re-validated automatically — an already-active comet that would fail the new probe today remains active in `reader_data` until pilot next re-writes it. If M-4 concern is that such comets exist in current production `reader_data`, a manual off-chain audit of the four networks' `reader_data[compound_index]` should be run against the new probe to enumerate stale registrations. No storage migration in code.
- Compilation clean under `forge build`. Only pre-existing style warnings from other libraries surface (no new ones from this change). No test coverage added because the failure surface is external-Comet-side ABI behaviour, which cannot be exercised without either mocking a broken Comet or forking a real broken deployment; neither exists in the current test suite. Recommend a follow-up unit test that deploys a stub comet with a missing `assetList()` selector and asserts `isCometAllowed` returns false — deferred with the read-path wrap.

---

## 2026-07-22 — commit `TBD` (GMX NAV DoS — M-3)

- In this release, GMX balance reads skip pending requests for inactive markets. Pending requests for the active market retain their existing accounting.
- Skipped requests are excluded from NAV. Reconcile pending requests when migrating or changing the reader configuration. Existing checks on reader-data writes still apply.
- The ABI and storage layout stay the same.

---

## 2026-07-22 — commit `TBD` (Dev1Reader deploy hash-gate coverage — M-1)

The conditional-redeploy gate in `script/deploy-dev1reader-if-needed.sh` decides whether to re-broadcast `Dev1Reader` on each network by hashing the compiled bytecode of everything listed in the bash array `WATCHED_SOURCES` and comparing that hash to `dev1ReaderBytecodeHash` stored in `public/v2/reader-addresses.json`. Previously the array covered `Dev1Reader.sol` + 20 library source files, but the on-chain `Dev1Reader` binary links **27** libraries (per `linkReferences` in `out/Dev1Reader.sol/Dev1Reader.json`). Eight linked libraries were not being watched: `aerodromeLibrary.sol` (`AerodromeLibrary`), `aerodromeSwapLibrary.sol` (`AerodromeUniversalSwapRouterLibrary`), `gmxLibrary.sol` (`GmxLibrary`), `incentraLibrary.sol` (`IncentraLibrary`), `lifiLibrary.sol` (`LiFiLibrary`), `pancakeLibrary.sol` (`PancakeLibrary`), `pancakeSwapLibrary.sol` (`PancakeUniversalSwapRouterLibrary`), and `uniswapV2Pool.sol` (`UniswapV2Pool`). Any source-only edit to one of the eight would not shift the recorded hash, so the gate would report "bytecode unchanged, skipping" and the deployed `Dev1Reader` binary on Arbitrum / Optimism / Base / Polygon would silently drift from the source tree. This class of drift already bit us once: bug E_43 lived inside `uniswapV2Pool.sol` and was invisible to the gate.

- `WATCHED_SOURCES` in `script/deploy-dev1reader-if-needed.sh` extended by the eight missing entries. All eight source files exist and produce non-empty bytecode artifacts in `out/*.sol/`, so `compute_bytecode_hash` no longer risks "missing artifact dir" and every part contributes to the digest.
- `compute_bytecode_hash` is a byte-for-byte diff sensor: it strips Solidity's CBOR metadata trailer per contract (parses the last 2 bytes as big-endian metadata length, drops `metadataLen + 2` bytes) then sha256s a newline-joined manifest of `basename/artifact.json:strippedBytecode`. Adding files shifts the manifest, so the recorded hash on all four networks (`0x6f7cf1...`) is now stale-by-design and will not match the new digest (`0x5be4d6...`) computed off the current build. That is intentional — the next run of `make deploy-dev1reader-if-needed` will treat every network as changed and re-broadcast `Dev1Reader` with fresh library link addresses.
- User-observable consequence per network: on next successful gate-run, `dev1Reader` and `dev1ReaderBytecodeHash` fields under `arbitrum` / `optimism` / `base` / `polygon` inside `public/v2/reader-addresses.json` will be overwritten with the freshly deployed addresses and the new digest. `ethereum` is not in the `networks` list inside the script's `main()` (it lists arbitrum / optimism / base / polygon only), so ETH stays untouched by this gate. Consumers pinning `dev1Reader` off the JSON should re-read after the redeploy pass; the pre-fix address values and hash become historical.
- Downstream integration is unchanged: `deploy_network` still runs `DeployDev1ReaderLibraries.s.sol`, still parses `LIBRARIES=` out of `deployments/dev1reader-libraries.txt`, still strips the Permit2 entry from the `--libraries` flags passed into `DeployDev1Reader.s.sol`, and still writes only the Morpho + Euler library addresses back into the JSON (per current schema). No JSON schema field was added or renamed by this fix.
- Not addressed here: `script/deploy/DeployDev1ReaderLibraries.s.sol` still hardcodes `libraries[19]` and only broadcasts the same 19 libs, so the eight newly-watched libs still fall back to Foundry's implicit unlinked-library auto-deploy inside `forge script "$READER_DEPLOY_SCRIPT"`. This is pre-existing behaviour and not part of M-1; the fix here only ensures that source-only edits to those eight libs cannot slip past the gate. A follow-up ticket should either widen the Solidity deploy script to cover 27 libs and record their addresses, or explicitly delegate the eight to `--libraries`-less auto-deploy with a comment stating so.
- Compatibility with existing on-chain state: no ABI changes anywhere, no contract source touched, no on-chain migration required. Only the *deploy pipeline's change-detection* was widened. Existing `ProtectorV2` instances continue to point at whatever `Dev1Reader` address they were configured with; the redeploy pass simply replaces the currently-live `Dev1Reader` binary on each network, and any `ProtectorV2` that wants the new binary must be re-pointed by its owner in the normal way. Nothing in this fix forces or automates that re-pointing.

---

## 2026-07-22 — commit `TBD` (Fluid vault accounting)

- `addTokenBalances` in all four T1/T2/T3/T4 libs now sums contributions from every owned NFT in `nftIds`. The loop no longer terminates on the first match: it applies the ownership check per entry and, for every owned entry, adds `+supply / -borrow` (or the T2/T3/T4-specific settlement-token amounts) to `balances`. Non-owned entries and empty positions are still skipped as before.
- T4 needed one extra detail: the inner Type1/Type2 branch previously ended with `return balances;` in each branch (one branch per if/else). The Type1 branch now ends with `continue;` (so the loop advances to the next `nftId` without falling through to Type2 for the same entry); the Type2 branch just naturally advances now that the terminal `return` was removed. Subagent review confirmed Type1 and Type2 are mutually exclusive per iteration (gated by `supplyToken == borrowToken` at the top of the block), so no double-counting risk.
- Signatures unchanged. Nothing else in the fluid libraries changed. Action-side check `if (nftIds.length != 1 || nftIds[0] != nftId) return NOT_ALLOWED;` inside `getActionTypeByCalldata` is intentionally kept as-is: for any single Fluid write action pilot still has to narrow `protocol_data` down to a one-element list containing exactly the target `nftId`. This preserves the invariant that no action can act on an NFT the pilot did not explicitly pin, and it means the sum-accounting change opens no new attack path on the action side.
- Reported TVL changes when a slot has multiple owned NFTs in its configured list.
- Known operational consequence: once an NFT that yields non-zero `position.supply` or `position.borrow` is owned by the protector *and* is inside the pre-approved list, it cannot be removed from the list by a plain `reader_data` write — `ProtectorV2._walkTokensCache` will see the corresponding TVL drop or `negative_balance_hash` change and revert the write with reason 55 (`ALLOWED_WITHOUT_BALANCE_DECREASE_AND_NEGATIVE_BALANCE_CHANGE` violated). To retire such an NFT from accounting scope, pilot must first bring `supply` and `borrow` to zero through legitimate fluid actions (withdraw supply, repay borrow), *then* remove it from the list. This is a general Protector property, not new to this fix — the change makes it visible for previously-hidden NFTs.
- Not addressed here: `fluidFTokenLibrary.sol` (F-tokens) uses a different mechanism (`balanceOf` on the F-token ERC20, not NFT-based positions) and is not affected by first-owned-only semantics; no change needed there.
- All 56 tests in `test/unit/FluidDevReaderTest.t.sol` pass unchanged. Consistency scan verified no test or caller relies on first-owned-only semantics, no test asserts hard-coded TVL numbers that would break under sum accounting, and T4's Type1/Type2 branches remain mutually exclusive after the `return → continue` swap.

## 2026-07-21 — commit `TBD` (Uniswap V4)

Uniswap V4 principal valuation now uses oracle-implied prices.

- `_getUniswapV4AmountsInPool` no longer calls `getSlot0` at all. It now takes `uint160 fair_sqrt_price_x96` as its 7th parameter (was 6) and uses that with `LiquidityAmounts.getAmountsForLiquidity`. The caller (`addTokenBalance`) computes it via `OraclePriceMath.fairSqrtPriceX96(prices, configs, index0, index1, protector)` — the same shared helper used by V2/V3/Pancake/Aerodrome. No new math.
- Fees are computed exactly as before (inline via `getFeeGrowthInside` + `getPositionInfo` + delta * liquidity / Q128 — no external `PositionValue` library involved in V4). They are added regardless of whether `fair_sqrt` is zero or non-zero: if `fair == 0` or `liquidity == 0`, principal is skipped and only fees contribute, matching the V3/Pancake/Aerodrome-POOL behaviour.
- `addTokenBalance` reorders its work so that token indices are resolved *before* the amounts helper is called: first `getTokensInfo(true, true, true)` returns tokens + prices + configs, then `index0/index1` are resolved (with the existing native-ETH → `WETH_INDEX` special case preserved intact), then `found/prices` are checked, then `fair_sqrt` is computed and passed to the helper. This lets us short-circuit correctly when a token is unpriced or unlisted, without wasting a `getFeeGrowthInside`/`getPositionInfo` roundtrip on positions we're going to skip anyway.
- **Public signatures unchanged**: `UniswapV4PoolLibrary.addTokenBalance` and `checkReaderData` keep the same parameter lists. `Dev1Reader` is untouched. `_getUniswapV4AmountsInPool` is `internal` (only reachable from within the library itself) — the 6→7 arg bump is fully internal.
- Native-ETH handling (a V4 specific: pool can be built on `Currency(address(0))` rather than wrapped WETH) works unchanged. The existing `token == address(0) ? WETH_INDEX : _tryFindIndex(...)` branch resolves the index; the fair-price then uses `WETH/USD` Chainlink oracle for that side. `ProtectorV2` constructor already requires `WETH_INDEX` to be populated with a live WETH token (line ~325 `_require(config.tokens[WETH_INDEX].token == config.weth, 19)`), so this is safe by construction.
- `UniswapV4PoolLibrary` bytecode changes → `Dev1Reader` bytecode also changes (library link address). Both must be redeployed on every chain where V4 positions are used. Existing `contract_index` bindings and pre-registered tokenIds in `reader_data` are preserved.
- Gas impact (from `--gas-report` on `test/unit/UniswapV4Test.t.sol`, baseline = HEAD `1aad0eb`):
  - `UniswapV4Mint`: 1_666_955 → 1_673_983 (+7_028, +0.42%).
  - `UniswapV4MintWithNativeEth`: 1_296_930 → 1_303_963 (+7_033, +0.54%).
  - `UniswapV4IncreaseLiquidity`: 2_196_150 → 2_225_333 (+29_183, +1.33%).
  - `UniswapV4IncreaseLiquidityWithNativeEth`: 1_815_578 → 1_844_768 (+29_190, +1.61%).
  - `UniswapV4DecreaseLiquidity`: 2_160_853 → 2_190_036 (+29_183, +1.35%).
  - `UniswapV4DecreaseLiquidityWithNativeEth`: 1_824_371 → 1_853_561 (+29_190, +1.60%).
  - `UniswapV4Burn`: 2_273_867 → 2_296_002 (+22_135, +0.97%).
  - `UniswapV4MintTwoPositions` (multi-position): 2_870_529 → 2_927_879 (+57_350, +2.00%).
  - `UniswapV4PoolLibrary.addTokenBalance` isolated: avg 29_084 → 37_324 (+8_240, +28.3%); max 75_706 → 120_822 (+45_116, +59.6%). The max delta is dominated by cold Chainlink `latestRoundData` reads inside `getTokensInfo(true, ...)`; subsequent V4 reads within the same tx hit the transient cache and cost stays modest.
- All 18 tests in `test/unit/UniswapV4Test.t.sol` pass unchanged, including all three native-ETH tests. Consistency scan verified no stale internal callsites (the 6-arg version of `_getUniswapV4AmountsInPool` is gone), no test asserts hard-coded per-token amounts (all V4 asserts use `assertGt/assertLt/assertGe` on relative liquidity changes), and native-ETH handling remains intact.
- The Uniswap V2, Uniswap V3, Pancake V3, Aerodrome CL and Uniswap V4 readers now use oracle-based principal valuation.

## 2026-07-21 — commit `TBD` (Aerodrome CL / Slipstream)

Aerodrome Slipstream now uses oracle-implied prices for principal in both pool and staked positions.

- Both private helpers now recover `sqrtPriceX96` from `OraclePriceMath.fairSqrtPriceX96(prices, configs, index0, index1, protector)` — same shared helper as V2/V3/Pancake, no new math.
- `_addPositionTotal` (POOL): the old single `PositionValue.total(sqrt)` call is split into `PositionValue.principal(fair_sqrt) + PositionValue.fees()`. Only principal is priced through the oracle; fees are still spot-tick based (same call-shape as pancake/V3).
- `_addPositionPrincipal` (STAKED in CLGauge): only `sqrtPriceX96` is swapped from spot to fair — fees are intentionally not added here (this was the baseline behaviour and it is correct for Aerodrome: fees accrued while a position is staked are redirected into gauge emissions, not into the position's owed amounts, so `PositionValue.fees` would double-count against the emissions that `_addStakeReward` already accounts for via `ICLGauge.earned`).
- Graceful skip in `_addPositionTotal`: if either price is 0 (Chainlink unpriced or missing WETH-fold price), the position still contributes fees (partial TVL better than silent zeroing). In `_addPositionPrincipal`: skip fully — no fees to fall back on.
- Prices are read via `protector.getTokensInfo(true, true, true)`, reusing the Protector's transient-storage price cache across positions in the same tx.
- **Public signatures unchanged**: `AerodromeLibrary.addTokenBalance`, `AerodromeLibrary.checkReaderData`, `AerodromeLibrary.resolveOwnedPosition` keep the same parameter lists — `cl_factory` is still legitimately needed for `_resolveGauge` (factory→pool→gauge) inside `_resolveState` and `_addStakeReward`. Only the two private helpers dropped their `cl_factory` parameter (no external impact).
- `Dev1Reader` is untouched. No call-site changes anywhere in `src/` or `test/`.
- `AerodromeLibrary` bytecode changes → `Dev1Reader` bytecode also changes (library link address). Both must be redeployed on every chain where Aerodrome CL is active. Existing per-position `contract_index` bindings and pre-registered tokenIds in `reader_data` are preserved; action validation is untouched.
- Gas impact (from `--gas-report` on `test/unit/AerodromeDevReaderTest.t.sol`, baseline = HEAD `1aad0eb`):
  - `AerodromePoolMint`: 1_660_009 → 1_746_757 (+86_748, +5.23%).
  - `AerodromePoolIncreaseLiquidity`: 2_183_578 → 2_251_662 (+68_084, +3.12%).
  - `AerodromePoolDecreaseLiquidity`: 2_173_357 → 2_252_757 (+79_400, +3.65%).
  - `AerodromePoolBurn`: 3_150_124 → 3_262_004 (+111_880, +3.55%).
  - `AerodromeStakeDeposit`: 3_139_780 → 3_330_337 (+190_557, +6.07%).
  - `AerodromeStakeWithdraw`: 3_736_121 → 3_919_331 (+183_210, +4.90%).
  - `AerodromeStakeGetReward`: 3_498_216 → 3_669_787 (+171_571, +4.90%).
  - `AerodromePoolForwardScanThroughSparseAllowlist` (multi-position worst case): 3_822_726 → 4_006_614 (+183_888, +4.81%).
  - `AerodromeLibrary.addTokenBalance` isolated: avg 72_410 → 96_493 (+24_083, +33.3%); max 223_510 → 242_910 (+19_400, +8.7%). Overhead dominated by cold Chainlink `latestRoundData` inside `getTokensInfo(true, ...)`; transient cache reuse keeps subsequent positions cheap.
- All 10 tests in `test/unit/AerodromeDevReaderTest.t.sol` pass unchanged. Consistency scan verified no stale internal callsites, no test asserts hard-coded per-token amounts, and no test spectulates on STAKED-fees inclusion.
- Not addressed here: Aerodrome sAMM (stable AMM) pools — those use a different invariant (`x³y + y³x = k`) and are not accessed through `AerodromeLibrary` (they live in the swap-only `aerodromeSwapLibrary.sol`). Curve, Balancer, and any other non-CPAMM/non-V3 pools are also out of scope.

## 2026-07-21 — commit `TBD` (Pancake V3)

Pancake V3 now uses oracle-implied prices for principal in both pool and staked positions.

- `_addPositionAmounts` now recovers `sqrtPriceX96` from `OraclePriceMath.fairSqrtPriceX96(prices, configs, index0, index1, protector)` (the same shared helper used by uniswapV2Pool and uniswapV3PoolLibrary — no new math). The old single `PositionValue.total(sqrt)` call is split into `PositionValue.principal(fair_sqrt) + PositionValue.fees()` so that only principal is priced through the oracle; fees are still computed via `PositionValue.fees` (spot-tick based), consistent with the V3 decision documented above.
- Graceful skip: if either pool token is not in the strategy's tracked list, or its Chainlink price is zero, or the WETH-fold price is zero (for ETH-denominated feeds) — the position contributes zero principal but still contributes fees (so a temporarily-unpriced oracle does not erase the fee-only portion of TVL). If both tokens are unpriced, the position is skipped entirely.
- Prices are read via `protector.getTokensInfo(true, true, true)` instead of the previous `(false, false, true)`. This reuses the Protector's transient-storage price cache, so subsequent pancake positions in the same tx read from `tload` instead of doing fresh Chainlink calls.
- **Signature change on the library**: `PancakeLibrary.addTokenBalance` dropped its `address pancake_v3_factory` parameter (7 args now, was 8) — the reader no longer resolves the pool because it never reads `slot0()`. `PancakeLibrary.checkReaderData` also dropped `pancake_v3_factory` (6 args now, was 7); the corresponding nullity check on that param was removed. `IPancakeV3Pool` and `IPancakeV3Factory` imports removed from the library. Both `Dev1Reader` call-sites updated in lockstep.
- `Dev1Reader.PANCAKE_V3_FACTORY` immutable is now dead storage — kept for now to avoid touching the reader's constructor signature and the corresponding deploy scripts. Same treatment as `UNISWAP_V3_FACTORY` in the V3 fix; a separate cleanup PR can remove both.
- `PancakeLibrary` bytecode changes → `Dev1Reader` bytecode changes too (library link address). Both must be redeployed on every chain where the Pancake path is active. Existing per-position `contract_index` bindings and pre-registered tokenIds in `reader_data` are preserved.
- Known limitation, **not introduced by this fix** but explicitly kept as-is: for STAKED positions (NFT is held by MasterChef V3, not by the Protector) `PositionValue.fees(nfpm, id)` returns the raw fee-growth-based amount even though the Protector cannot `collect` those fees directly — MasterChef governs fee accounting for staked positions and rerouts a portion via CAKE emissions. TVL therefore may report fees the Protector cannot immediately withdraw. This was the behavior before the fix and remains unchanged; addressing it correctly requires MasterChef-specific accounting, which is outside the scope of this security patch.
- Gas impact (from `--gas-report` on `test/unit/PancakeDevReaderTest.t.sol`, baseline = HEAD `1aad0eb`):
  - `PancakePoolMint`: 1_729_235 → 1_810_080 (+80_845, +4.68%).
  - `PancakePoolIncreaseLiquidity`: 2_257_068 → 2_329_826 (+72_758, +3.22%).
  - `PancakePoolDecreaseLiquidity`: 2_407_094 → 2_490_889 (+83_795, +3.48%).
  - `PancakePoolBurn`: 3_574_711 → 3_698_394 (+123_683, +3.46%).
  - `PancakePoolStake`: 2_603_000 → 2_724_506 (+121_506, +4.67%).
  - `PancakePoolUnstake`: 3_121_491 → 3_235_075 (+113_584, +3.64%).
  - `PancakeCloseWithNoisyAllowlist` (worst-case, 8M-gas tx with many positions): 7_653_430 → 8_014_893 (+361_463, +4.72%).
  - `PancakeLibrary.addTokenBalance` isolated: avg 69_650 → 89_935 (+20_285, +29.1%); max 149_288 → 208_926 (+59_638, +40.0%). The +40% max delta is dominated by cold Chainlink `latestRoundData` reads inside `getTokensInfo(true, ...)` when many pancake positions are aggregated in the same tx; transient-storage cache reuse across positions keeps average manageable.

## 2026-07-21 — commit `TBD` (V3)

Uniswap V3 principal valuation now uses oracle-implied prices on the `nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2` reader path.

- Also extracted `_normalizedPrice` (and the new V3-only helper `fairSqrtPriceX96`) from `uniswapV2Pool.sol` into a shared library `src/protocolReaders/libraries/OraclePriceMath.sol`. `uniswapV2Pool.sol` now imports it instead of defining its own `_normalizedPrice`; behaviour is unchanged, tests and gas numbers match. This is a plain refactor and the same shared helper is reused by V3 and available for future DEX-side fixes.
- `UniswapV3PoolLibrary.addTokenBalance` now recovers `sqrtPriceX96` from `OraclePriceMath.fairSqrtPriceX96(prices, configs, index0, index1, protector)`: given the oracle-implied ratio `v0 / v1` of USD-per-wei values of the two pool tokens, it returns `sqrt(v0 / v1) * 2**96`. That value is then passed into `PositionValue.principal(...)` verbatim in place of the spot `slot0().sqrtPriceX96`. `LiquidityAmounts.getAmountsForLiquidity` (which `PositionValue.principal` calls under the hood) accepts arbitrary `sqrtPriceX96` — no `TickMath` bound check is needed on our end.
- The reader continues to use `PositionValue.fees` for trading fees. Oracle-implied pricing applies to principal.
- Prices are read via `protector.getTokensInfo(true, true, true)` (previously `(false, false, true)`), reusing the Protector's transient-storage price cache the same way the V2 fix does. Mixed USD/ETH-numeraire feeds are handled inside `OraclePriceMath.normalizedPrice` via the WETH/USD feed exposed by `ProtectorV2.WETH_INDEX`.
- Graceful skip: if either pool token is not in the strategy's tracked list, or its oracle price is zero, or WETH-fold is required but WETH price is zero — `addTokenBalance` returns without touching `balances` (or with fees-only if the fair-price path fails but fees are available).
- Signature change on the internal library: `UniswapV3PoolLibrary.addTokenBalance` **dropped its trailing `address uniswap_v3_factory` parameter** — the reader no longer needs the factory to resolve the pool (it never reads `slot0()` anymore). `IUniswapV3Pool` and `IUniswapV3Factory` imports removed from the library. The only caller (`nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2.getTokenBalances`) was updated in lockstep and passes 5 args instead of 6.
- Reader still keeps its `UNISWAP_V3_FACTORY` immutable in storage and its constructor still accepts the factory address — cleanup of that dead immutable is a separate change because it touches the reader's constructor signature and the corresponding deploy script / deployment config, which is outside the scope of this security fix.
- `UniswapV3PoolLibrary` bytecode changes, so `nativeUnWrap_Aave_US3Pools_USUniRouter_Permit2` bytecode changes too (library link address). Both must be redeployed on every chain where this reader is active. Existing per-position `contract_index` bindings and pre-registered tokenIds in `reader_data` are preserved — the fix is behind `addTokenBalance` only, action validation (`getActionTypeByCalldata`, `checkReaderData`) is untouched.
- Gas impact (from `--gas-report` on `test/unit/NativeUnWrap_Aave_US3Pools_USUniRouter_Permit2.t.sol`, baseline = HEAD `6bfc0c5`):
  - `UniswapV3Mint`: 1_222_863 → 1_223_826 (+963, +0.08%) — transient cache warm.
  - `UniswapV3IncreaseLiquidity`: 1_796_494 → 1_811_996 (+15_502, +0.86%).
  - `UniswapV3DecreaseLiquidity`: 1_749_396 → 1_770_379 (+20_983, +1.20%).
  - `UniswapV3Burn`: 2_257_939 → 2_287_906 (+29_967, +1.33%).
  - `UniswapV3MultipleMintsAndDecreaseByIndex` (worst-case, 5M gas tx with several active positions): 4_910_217 → 5_064_636 (+154_419, +3.14%).
  - The overhead is dominated by cold Chainlink `latestRoundData` reads for the strategy's tokens inside `getTokensInfo(true, ...)`; subsequent V3 reads within the same tx hit the transient cache.

## 2026-07-21 — commit `TBD`

Uniswap V2 now derives the reserves used for LP valuation from the pool invariant and oracle prices.

- `addTokenBalances` now recovers "fair" reserves from the CPAMM invariant `k = R0 * R1` (which only grows with fees and is not movable by swaps) combined with Chainlink oracle prices exposed by `ProtectorV2`: `R0_fair = sqrt(k * v1 / v0)`, `R1_fair = k / R0_fair`, where `v_i` is the USD-denominated value of 1 wei of token `i`. `amount_i = liquidity * R_i_fair / totalSupply`.
- Oracle prices are read via `protector.getTokensInfo(true, true, true)` so the library reuses the Protector's transient-storage price cache (no extra `latestRoundData` calls when this reader runs alongside others in the same tx).
- Mixed numeraires supported: if a token's Chainlink feed is ETH-denominated (`is_usd_denominated == false`), it is converted into USD in-place using the Protector's WETH/USD feed (`WETH_INDEX`), matching the accounting rules already used inside `ProtectorV2._convertToMainToken`. The library gracefully returns unchanged balances (i.e. skips the position) if either token is not in the strategy's token list, either price is 0, or either reserve is 0.
- `UniswapV2Pool` now imports `TokenConfig` from `ProtectorV2.sol` and ships two new internal helpers: Babylonian `_sqrt(uint256)` and a 512-bit `_mulDiv(x, y, d)` (needed because `k * v_ratio` easily exceeds `2^256`). Public library surface (`getActionTypeBySelector`, `getActionTypeByCalldata`, `addTokenBalances`, `isPairAllowed`) is signature-compatible; no changes required in `Dev1Reader`.
- `UniswapV2Pool` bytecode changes, so `Dev1Reader` bytecode changes too (library link address). Both must be redeployed on every chain that uses V2 pairs.
- Reported token amounts can differ from spot reserve proportions when pool and oracle prices diverge.

## 2026-07-20 — commit `TBD`

Uniswap V4 now resolves each owned NFT to a distinct slot, preventing duplicate NAV reporting (audit H-4).

- `UniswapV4PoolLibrary.resolveOwnedTokenId` switched to rank-count over currently-owned entries (same shape as `PancakeLibrary` / `AerodromeLibrary`): `contract_index N` now binds to the `(N - RANGE_START + 1)`-th tokenId currently owned by the Protector in the header allowlist. Unminted / no-longer-owned entries are skipped in the rank count, not in a positional offset. Function signature and visibility are unchanged.
- Behaviour change affects both call sites of the resolver in lockstep (`addTokenBalance` for TVL, `getActionTypeByCalldata` for the `modifyLiquidities` expected-tokenId check), so validation and accounting cannot drift apart.
- Semantics change is user-observable for existing V4 strategies that had gaps in the header (a slot's binding may shift to a different tokenId after a burn / transfer). Forward-scan already did not give stable positional bindings when the header contained unminted / unowned entries, so no strategy could have relied on positional semantics.
- `UniswapV4PoolLibrary` bytecode changes; `Dev1Reader` bytecode also changes (library link address). Both must be redeployed on every chain.
- Regression test: `test/unit/UniswapV4Test.t.sol::test_GetTokenBalances_MultiSlot_NoDoubleCount_WhenFirstIdUnowned` — header `[dummyId, realId]`, only `realId` minted, both slot 1 (header) and slot 2 active, asserts `getTokenBalances` equals the single-active-slot baseline.

## 2026-07-17 — commit `TBD`

`lifiLibrary` now validates calldata for LI.FI GenericSwapFacetV3 same-chain ERC20-to-ERC20 swaps.

- `LiFiLibrary.getActionTypeBySelector` for `swapTokensSingleV3ERC20ToERC20` and `swapTokensMultipleV3ERC20ToERC20` now returns `CALLDATA_VERIFICATION_NEEDED` (was `ALLOWED_WITH_BALANCE_ICREASE_OR_DELTA_LIMIT`). Bridge / permit2 / native / other facet selectors remain rejected.
- New `LiFiLibrary.getActionTypeByCalldata` decodes both entry points, extracts `_receiver` and the terminal `receivingAssetId` (from `SwapData` for Single, from `SwapData[last]` for Multiple), and requires:
  - `_receiver` must be the Protector.
  - `receivingAssetId ∈ tracked tokens` — required for the balance-delta framework to see the incoming value at all.
- Neither `sendingAssetId` nor intermediate `SwapData[i].receivingAssetId` are validated: LiFi swaps are atomic inside the diamond, and validating input would break the reward-liquidation use case (reward tokens are typically not in the strategy's tracked list).
- No new oracle-slippage check: for tracked→tracked swaps the balance-delta framework already provides equivalent protection via `_convertToMainToken` using the same Chainlink feeds; for non-tracked inputs an oracle check is not implementable (most reward tokens have no feed) and is not added in `uniswapSwapLibrary` / `aerodromeSwapLibrary` / `pancakeSwapLibrary` either.
- `Dev1Reader.getActionTypeByCalldata` now routes `contract_index == LIFI_INDEX` (248) into the new library entry point.
- Library functions changed from `internal` to `external`. `lifiLibrary` must now be deployed as a standalone contract and linked when deploying `Dev1Reader`. `Dev1Reader` bytecode changes and must be redeployed on every chain.

## 2026-07-17 — commit `TBD`

`pancakeSwapLibrary` now validates calldata for PancakeSwap Universal Router `execute(...)` calls.

- `PancakeUniversalSwapRouterLibrary.getActionTypeBySelector` for `execute(bytes,bytes[])` and `execute(bytes,bytes[],uint256)` now returns `CALLDATA_VERIFICATION_NEEDED` (was `ALLOWED_WITH_BALANCE_ICREASE_OR_DELTA_LIMIT`). `router == address(0)` still short-circuits to `NOT_ALLOWED`.
- New `PancakeUniversalSwapRouterLibrary.getActionTypeByCalldata` decodes the two `execute(...)` overloads and dispatches by the single UR command:
  - Exactly one command per call, `allow_revert` bit (0x80) forbidden.
  - `V3_SWAP_EXACT_IN` (0x00, Pancake V3): `recipient == protector`, `payerIsUser == true`, last 20 bytes of the path (output token) must be tracked. Input token is intentionally not validated so pilots can sell reward tokens.
  - `V2_SWAP_EXACT_IN` (0x08, Pancake V2 `address[]`): `recipient == protector`, `payerIsUser == true`, `path.length >= 2`, `path[last]` must be tracked. Input and intermediate hops are not validated.
- `Dev1Reader.getActionTypeByCalldata` now routes `contract_index == PANCAKE_SWAP_INDEX` (244) into the new library entry point.
- Library functions changed from `internal` to `external`. `pancakeSwapLibrary` must now be deployed as a standalone contract and linked when deploying `Dev1Reader`. `Dev1Reader` bytecode changes and must be redeployed on every chain.

## 2026-07-17 — commit `TBD`

`aerodromeSwapLibrary` now validates calldata for Aerodrome Universal Router `execute(...)` calls.

- `AerodromeUniversalSwapRouterLibrary.getActionTypeBySelector` for `execute(bytes,bytes[])` and `execute(bytes,bytes[],uint256)` now returns `CALLDATA_VERIFICATION_NEEDED` (was `ALLOWED_WITH_BALANCE_ICREASE_OR_DELTA_LIMIT`). `router == address(0)` still short-circuits to `NOT_ALLOWED`.
- New `AerodromeUniversalSwapRouterLibrary.getActionTypeByCalldata` decodes the two `execute(...)` overloads and dispatches by the single UR command:
  - Exactly one command per call, `allow_revert` bit (0x80) forbidden.
  - `V3_SWAP_EXACT_IN` (0x00, Slipstream CL): `recipient == protector`, `payerIsUser == true`, last 20 bytes of the path (output token) must be tracked. Input token is intentionally not validated so pilots can sell reward tokens.
  - `V2_SWAP_EXACT_IN` (0x08, Aerodrome V2 `Route[]`): `recipient == protector`, `payerIsUser == true`, `routes.length >= 1`, `routes[last].to` must be tracked. Intermediate hops and the input token are not validated.
- `Dev1Reader.getActionTypeByCalldata` now routes `contract_index == AERODROME_SWAP_INDEX` (246) into the new library entry point — without this the reader would loop the selector back through `getActionTypeBySelector`.
- Library functions changed from `internal` to `external`. `aerodromeSwapLibrary` must now be deployed as a standalone contract and linked when deploying `Dev1Reader`; skipping the link flag will fail deployment. This matches how `AerodromeLibrary`, `PancakeLibrary`, `GmxLibrary`, etc. already work. `Dev1Reader` bytecode changes and must be redeployed on every chain that uses it.

## 2026-07-14 — commit `TBD`

Readers no longer require `reader_data` payloads to be sorted. Every reader now validates only uniqueness — the invariant that actually matters is that no protocol position can be accounted under two different `contract_index` slots (which would double-count TVL). Sorting was previously just a cheap way to guarantee that; it is now checked directly.

- Single-value readers (`compoundCometLibrary`, `eulerLendLibrary`, `eulerEarnLibrary`, `morphoMarketLibrary`, `morphoEarnLibrary`, `pendleLibrary`, `gmxLibrary`, `uniswapV2Pool`, `fluidFTokenLibrary`): the per-range ascending check `_isStrictlyAscendingInRange` is replaced by `_isUniqueInRange`, which rejects a value only if it is already registered under another slot in the range.
- TokenId-array readers (`uniswapV3PoolLibrary`, `uniswapV4PoolLibrary`, `aerodromeLibrary`, `pancakeLibrary`): `areTokenIdsAllowed` no longer requires strictly ascending tokenIds; it now rejects a payload only if a tokenId repeats (pairwise within the array). The non-zero check is unchanged.
- Fluid vault readers (`fluidVaultT1Library`–`fluidVaultT4Library`): `isVaultAllowed` no longer requires nftIds to be ascending, and the interval-disjoint check between slots (`_isAscending` + `_rangesDisjointInRange`) is replaced by `_noDuplicateNftIds`, which rejects any nftId that repeats within the array or against any other slot in the range. Granularity is the nftId (the vault address between slots was never compared and still isn't). Interleaving nftId ranges across slots — previously rejected — is now allowed.
- Net effect: previously-rejected payloads that were unsorted but unique are now accepted. Double-count protection is preserved in every case. No `ActionType` or ABI change. All modified library bytecodes must be redeployed alongside `Dev1Reader` (linked-library addresses change).

## 2026-06-29 — commit `TBD`

Same asymmetric reclassification extended to the three Universal Router swap readers. The pattern that broke LiFi (a swap selector returning `ALLOWED_WITH_BALANCE_DELTA_LIMIT`, with the sending asset intentionally not validated so the pilot can sell non-tracked reward tokens) was present in five more sites — the input validation only pinned the OUTPUT to a tracked token, but selling a non-tracked input collapses `_decrease` to zero and reverts with `E_56`.

- `uniswapSwapLibrary._verifyV3SwapExactIn`, `_verifyV2SwapExactIn`, `_verifyV4Swap` now return `ALLOWED_WITH_BALANCE_ICREASE_OR_DELTA_LIMIT` (was `ALLOWED_WITH_BALANCE_DELTA_LIMIT`). Covers Uniswap V3/V2/V4 swaps routed via Universal Router.
- `pancakeSwapLibrary.getActionTypeBySelector` for `execute(...)` returns the new variant. Covers PancakeSwap Universal Router (Infinity).
- `aerodromeSwapLibrary.getActionTypeBySelector` for `execute(...)` returns the new variant. Covers Aerodrome / Velodrome-fork Universal Router.
- Output tokens must still be tracked.
- All three library bytecodes must be redeployed alongside `Dev1Reader` (linked-library address changes).

## 2026-06-29 — commit `TBD`

Added a new asymmetric `ActionType` and reclassified LiFi same-chain swaps to use it. `LiFiLibrary.getActionTypeBySelector` used to return `ALLOWED_WITH_BALANCE_DELTA_LIMIT` for both `swapTokensSingleV3ERC20ToERC20` and `swapTokensMultipleV3ERC20ToERC20`. That branch's `_max_relative_delta = _decrease * ACTION_BALANCE_DELTA_LIMIT / POINTS_SCALE` math collapses to zero when the sending asset is not in the strategy's tracked tokens (e.g. converting a non-tracked reward like COMP into USDC): `_decrease == 0`, so any positive `_increase` reverts with `E_56`.

- New enum variant `ActionType.ALLOWED_WITH_BALANCE_INCREASE_DELTA_LIMIT` (appended to the end of the enum so existing integer values are preserved). Semantics: net increase is unrestricted; only a net decrease is bounded by `ACTION_BALANCE_DELTA_LIMIT` relative to the decrease. `ProtectorV2._performMultipleActions` gained a matching branch. `E_56` is the same revert code, only now it fires only on a net decrease that overshoots the limit.
- `LiFiLibrary.getActionTypeBySelector` returns the new variant for both LiFi ERC20-to-ERC20 swap selectors. Tracked-to-tracked swaps (USDC → WETH) still pass within the configured slippage tolerance; non-tracked-to-tracked swaps (COMP → USDC) now pass as pure income with no upper bound on the increase.
- ProtectorV2 and `lifiLibrary` bytecodes both change and must be redeployed together. External clients that decoded `ActionType` by integer should be unaffected because the new variant is appended after `CALLDATA_VERIFICATION_NEEDED`.

## 2026-06-29 — commit `TBD`

Tightened `EulerLendLibrary._isAllowedBatchItem`: every direct vault call inside `EVC.batch` must now target EXACTLY the slot's vault (the one stored in `reader_data[contract_index]`), not just any registered / allow-listed vault. EVC self-calls (`enableCollateral` / `enableController`) still verify `target_vault` argument against the appropriate allow-list (no slot constraint, since these are state-only and don't move tokens). HARD BREAK for any pilot relying on cross-vault batches.

Implication for borrow flows: a single batch can no longer combine collateral deposit (on vault A) with borrow (from vault B). Operations remain reproducible — just split across separate actions, one per slot vault. Example for Borrow:
- action[i]: `setReaderData[COLL_SLOT] = collateral_vault`
- action[i+1]: `setReaderData[BORROW_SLOT] = borrow_vault`
- action[i+2]: batch on `COLL_SLOT` with `[enableCollateral, deposit, enableController]` (the enableController on the debt vault is an EVC self-call so it's still allowed).
- action[i+3]: batch on `BORROW_SLOT` with `[borrow]`.

EVC state (enabled collateral, registered controller) persists between batches, so the borrow-side health check in the final batch sees the full picture and passes.

The three `test_PerformMultipleActions_EulerBorrow_{Borrow,Repay,RepayMax}` tests in `test/unit/EulerDevReaderTest.t.sol` have been rewritten to split the borrow flow into two batches as above.

## 2026-06-29 — commit `TBD`

Added curated allow-lists to the two Euler readers (mirrors Morpho Earn's pattern). `isVaultAllowed` and `getActionTypeByCalldata` now anchor on hardcoded vault addresses instead of trusting whatever the pilot pre-registered in `reader_data`.

- `EulerEarnLibrary`: new `_isAllowedVault` / `_allowedVaults(chainId)` / `getAllowedVaults(chainId)`. `isVaultAllowed` rejects any vault not in `_allowedVaults(block.chainid)`. Arbitrum (42161) seeded with `0xe4783824593a50Bfe9dc873204CEc171ebC62dE0`; other chains empty until populated.
- `EulerLendLibrary`: TWO lists — `_allowedSupplyVaults(chainId)` and `_allowedBorrowVaults(chainId)`, exposed via `getAllowedSupplyVaults` / `getAllowedBorrowVaults`. `isVaultAllowed` requires the vault to be in EITHER list (per-batch-item validation picks the right list).
- Per-selector list pairing in `_isAllowedBatchItem` (Lend):
  - EVC `enableCollateral`, vault `deposit` / `withdraw` / `redeem` → target must be in the SUPPLY list.
  - EVC `enableController`, vault `borrow` / `repay` / `disableController` → target must be in the BORROW list.
  - As a side effect, the previous `registered[]` scan across the EulerLend reader_data range is gone — the allow-lists are the single source of truth, so `getActionTypeByCalldata` no longer needs `range_start` / `range_length` parameters. HARD BREAK for any external caller.
- `Dev1Reader.getActionTypeByCalldata` updated: `EulerLendLibrary.getActionTypeByCalldata(protector, data, contract_index, EULER_EVC)` (4 args, was 6).
- Arbitrum (42161) seeds for Lend: supply `[0x44C10DA836d2aBe881b77bbB0b3DCE5f85C0C1Cc]` (USDC), borrow `[0x44C10DA836d2aBe881b77bbB0b3DCE5f85C0C1Cc, 0xEE074ceB44adA094391B9C71A7Fb8ba6962D492c]` (USDC + USDT). Other chains empty.
- Library bytecodes must be redeployed. `reader-addresses.json` should expose both Euler libraries (Earn + Lend) so the web2 layer can read the lists via the new getters.

## 2026-06-29 — commit `TBD`

Euler Earn and Euler Lend now validate each item in an `EVC.batch`.

- `EulerEarnLibrary.getActionTypeBySelector` now returns `CALLDATA_VERIFICATION_NEEDED` (was `ALLOWED_WITH_BALANCE_ROUNDING`) for `EVC.batch`. New `getActionTypeByCalldata(ProtectorV2, bytes, uint8 contract_index, address evc)` decodes the batch and rejects any item that does not target the slot's vault with `onBehalfOfAccount == protector`, `value == 0`, selector ∈ {deposit, withdraw, redeem}, and `receiver` / `owner` arguments equal to the Protector. HARD BREAK for any external caller of either library entry point.
- `EulerLendLibrary.getActionTypeBySelector` same change. `getActionTypeByCalldata` extended with `uint8 range_start, uint8 range_length` so it can walk the full EulerLend range and build the curated set of registered vaults — a single batch can legitimately touch the collateral vault AND the controller (debt) vault, so both must be pre-registered via `setReaderData` in the same range. Allowed targets per item:
  - the EVC itself: only `enableCollateral` / `enableController` with `account == protector`, `vault` argument ∈ registered set, `onBehalfOfAccount == address(0)`;
  - any registered vault: `onBehalfOfAccount == protector`, selector ∈ {deposit, withdraw, redeem, borrow, repay, disableController}, `receiver`/`owner` arguments pinned to the Protector.
- `Dev1Reader.getActionTypeByCalldata` routes the two Euler ranges to the new library entry points (Earn: `(protector, data, contract_index, EULER_EVC)`; Lend: `(protector, data, contract_index, EULER_LEND_RANGE_START, EULER_LEND_RANGE_LEN, EULER_EVC)`). Without these routes the framework would loop back into `getActionTypeBySelector` and revert with `E_41`.
- Both Euler library bytecodes must be redeployed alongside `Dev1Reader` (linked-library addresses change).

## 2026-06-29 — commit `TBD`

Closed a balance-inflation hole in the two Euler readers. The same Euler vault could previously be registered in multiple `reader_data` slots within the EulerEarn (228..235) or EulerLend (236..243) range — `getTokenBalances` then summed that vault's TVL once per slot, inflating the Protector's accounted balance up to 8x per range.

- `EulerEarnLibrary.isVaultAllowed` signature changed from `(ProtectorV2, IEulerEarnFactory, address vault)` to `(ProtectorV2, IEulerEarnFactory, uint8 contract_index, uint8 range_start, uint8 range_length, bytes calldata data)`. Decoding the vault address moved inside the library. New `_isStrictlyAscendingInRange` helper requires the 32-byte `reader_data` payload to be strictly ascending relative to every other occupied slot in the range, guaranteeing per-vault uniqueness. HARD BREAK for any external caller of the library — `Dev1Reader` is updated in lockstep.
- `EulerLendLibrary.isVaultAllowed` updated identically (signature + ascending helper). HARD BREAK same as above.
- `Dev1Reader.checkReaderData` no longer pre-decodes the vault for the two Euler ranges — passes raw `data`/`contract_index`/`range_start`/`range_length` through to the library, matching the Compound Comet / Morpho Earn / Pendle / GMX call shape.
- Both Euler library bytecodes must be redeployed; `Dev1Reader` itself is unchanged in storage layout but its emitted library link addresses change, so it must be redeployed too.

## 2026-06-26 — commit `TBD`

Added Uniswap V2 LP reader. Two new constructor parameters on `Dev1Reader` and two new fields on `Dev1ReaderConfig`.

- New library `UniswapV2LpLibrary` at `src/protocolReaders/uniswapV2LpLibrary.sol`. Validates `addLiquidity` and `removeLiquidity` on Uniswap V2 Router02, unwraps pair shares to underlying reserves for TVL accounting.
- New `Dev1Reader` range `249..254` (6 slots) for Uniswap V2 pairs. `reader_data` format per slot is `abi.encode(address pair)`. Strictly-ascending uniqueness enforced across the whole range.
- `Dev1Reader` constructor signature changed: appended `address uniswap_v2_factory, address uniswap_v2_router02` at the end (41 → 43 params). HARD BREAK for any external deployer / test that constructs `Dev1Reader` directly.
- `Dev1ReaderConfig` struct in `script/deploy/Dev1ReaderDeploymentConfig.sol` got two new fields `uniswapV2Factory` and `uniswapV2Router02`. All 5 per-chain configs filled in (Arbitrum / Ethereum populated with canonical Uniswap V2 deployments; Optimism / Base / Polygon left as `address(0)` placeholders pending canonical-address verification).
- `getLibraryInfo` array length grew from 28 to 29.
- Setting the V2 LP pair address requires `checkReaderData` → `UniswapV2LpLibrary.isPairAllowed`, which checks: factory `getPair` canonical match, both tokens are tracked by the Protector and have a non-zero Chainlink price feed.

## 2026-06-25 — commit `TBD`

Fluid Vault T2 / T3 / T4 readers now use the same per-slot candidate nftId list format that was applied to T1 in the previous entry. Completes the T1–T4 series.

- `reader_data` format for FLUID_T2, FLUID_T3, FLUID_T4 slots changed from `abi.encode(address vault)` to `abi.encode(address vault, uint256[] nftIds)` (sorted strictly ascending, length ≥ 1). HARD BREAK, same as T1.
- For each of `FluidVaultT2Library`, `FluidVaultT3Library`, `FluidVaultT4Library`:
  - `addTokenBalances` no longer iterates `positionsNftIdOfUser(protector)`; iterates only the slot's pre-committed `nftIds`, picks the first one matching `position.owner == protector && vault_data.vault == vault`, accounts its supply/borrow, returns.
  - `isVaultAllowed` rewritten to validate the new format: non-empty + strictly ascending list + per-range disjointness check (`max(this) < min(other) || min(this) > max(other)`). Old `_isStrictlyAscendingInRange` deleted; new `_isAscending` + `_rangesDisjointInRange` added.
  - `getActionTypeByCalldata` now decodes `(address, uint256[])` from reader_data and, for any `nftId != 0` (non-mint operate / operatePerfect), requires `nftIds.length == 1 && nftIds[0] == nftId`. Forces the pilot to prune the candidate list to `[actualMintedId]` via a `setReaderData` action between mint and any subsequent regular operate.
- `Dev1Reader` updated for T2/T3/T4: `getTokenBalances` passes raw `protocol_data` directly into each library; `getActionTypeBySelector` decode changed from `(address)` to `(address, uint256[])` for all three ranges.

## 2026-06-25 — commit `TBD`

The Fluid Vault T1 reader now stores a list of candidate NFT IDs for each slot.

- `reader_data` format for FLUID_T1 slots changed from `abi.encode(address vault)` to `abi.encode(address vault, uint256[] nftIds)`, where `nftIds` is sorted strictly ascending and length ≥ 1. This is a HARD BREAK — old format will not decode; new deployments only, no migration shim.
- `FluidVaultT1Library.addTokenBalances` counts the first NFT in the slot's candidate list that belongs to the Protector and matches the configured vault.
- `FluidVaultT1Library.isVaultAllowed` now validates the new format: `nftIds` non-empty and strictly ascending within the list, plus a per-range disjointness check (`max(this) < min(other) || min(this) > max(other)`) replacing the previous strict-ascending-bytes32 single-value check. The old `_isStrictlyAscendingInRange` helper was deleted; `_isAscending` and `_rangesDisjointInRange` replace it.
- `FluidVaultT1Library.getActionTypeByCalldata` now also enforces: for `nftId != 0` (any non-mint operate), `nftIds.length == 1 && nftIds[0] == nftId`. This forces the pilot to prune the candidate list to `[actualMintedId]` via a `setReaderData` action (`contract_index = type(uint8).max`) between the mint action and any subsequent regular operate. Mint actions (`nftId == 0`) accept any list length.
- `Dev1Reader.getTokenBalances` for FLUID_T1: now passes raw `protocol_data` directly to the library (validation moved inside). `getActionTypeBySelector` decode updated to `(address, uint256[])` tuple, vault extracted as first element.

## 2026-06-25 — commit `TBD`

Fluid Vault T4 reader now verifies `operate` / `operatePerfect` calldata, enforces nftId ownership, and rejects vaults with untracked sides or wrong shape — completes the T1/T2/T3/T4 series.

- `FluidVaultT4Library.getActionTypeBySelector` now returns `CALLDATA_VERIFICATION_NEEDED` for both `operate(uint256,int256,int256,int256,int256,int256,int256,address)` and `operatePerfect(uint256,int256,int256,int256,int256,int256,int256,address)` instead of `ALLOWED_WITH_BALANCE_DELTA_LIMIT`. Note T4 selectors take 8 args (1 uint256 + 6 int256 + address) — different from T2/T3 which take 6.
- New `FluidVaultT4Library.getActionTypeByCalldata(protector, fluid_vault_resolver, data, contract_index)` reads `reader_data` for the slot, decodes the 8-arg call, and rejects unless `to == protector`. For `nftId != 0` it also queries the vault resolver and rejects unless `position.owner == protector` and `vault_data.vault == vault`. On success returns `ALLOWED_WITH_BALANCE_DELTA_LIMIT`.
- `FluidVaultT4Library.isVaultAllowed` now also reads `getVaultEntireData(vault)` and rejects if `!isSmartCol || !isSmartDebt` (T4 must have both smart) or if any of `supplyToken.token0`, `supplyToken.token1`, `borrowToken.token0`, `borrowToken.token1` (after `_resolveNative`) is not in `protector.getTokensInfo(false, false, true)`.
- `Dev1Reader.getActionTypeByCalldata` now routes the Fluid T4 vault range to the new library entry point.
- `addTokenBalances` was simplified to drop all three `found` membership guards (gated upstream by the stricter `isVaultAllowed`); this matches the T1/T2/T3 style. The same-DEX path's `if (!found) continue;` was also removed.

## 2026-06-25 — commit `TBD`

Fluid Vault T3 reader now verifies `operate` / `operatePerfect` calldata, enforces nftId ownership, and rejects vaults with untracked sides or wrong shape — same package of fixes applied earlier to T1 and T2.

- `FluidVaultT3Library.getActionTypeBySelector` now returns `CALLDATA_VERIFICATION_NEEDED` for both `operate(uint256,int256,int256,int256,int256,address)` and `operatePerfect(uint256,int256,int256,int256,int256,address)` instead of `ALLOWED_WITH_BALANCE_DELTA_LIMIT`.
- New `FluidVaultT3Library.getActionTypeByCalldata(protector, fluid_vault_resolver, data, contract_index)` reads `reader_data` for the slot, decodes the call, and rejects unless `to == protector`. For `nftId != 0` it also queries the vault resolver and rejects unless `position.owner == protector` and `vault_data.vault == vault`. On success returns `ALLOWED_WITH_BALANCE_DELTA_LIMIT` (the wider tolerance is preserved because the borrow side uses a DEX oracle).
- `FluidVaultT3Library.isVaultAllowed` now also reads `getVaultEntireData(vault)` and rejects if `isSmartCol || !isSmartDebt` (T3 must be normal-col with smart debt) or if any of `supplyToken.token0`, `borrowToken.token0`, `borrowToken.token1` (after `_resolveNative`) is not in `protector.getTokensInfo(false, false, true)`.
- `Dev1Reader.getActionTypeByCalldata` now routes the Fluid T3 vault range to the new library entry point.
- `addTokenBalances` was simplified to drop the `found` membership guards (gated upstream by the stricter `isVaultAllowed`); this matches the T1/T2 style.

## 2026-06-25 — commit `TBD`

Fluid Vault T2 reader now verifies `operate` / `operatePerfect` calldata, enforces nftId ownership, and rejects vaults with untracked sides or wrong shape — same package of fixes applied earlier to T1.

- `FluidVaultT2Library.getActionTypeBySelector` now returns `CALLDATA_VERIFICATION_NEEDED` for both `operate(uint256,int256,int256,int256,int256,address)` and `operatePerfect(uint256,int256,int256,int256,int256,address)` instead of `ALLOWED_WITH_BALANCE_ROUNDING`.
- New `FluidVaultT2Library.getActionTypeByCalldata(protector, fluid_vault_resolver, data, contract_index)` reads `reader_data` for the slot, decodes the call, and rejects unless `to == protector`. For `nftId != 0` it also queries the vault resolver and rejects unless `position.owner == protector` and `vault_data.vault == vault`. On success returns `ALLOWED_WITH_BALANCE_ROUNDING`.
- `FluidVaultT2Library.isVaultAllowed` now also reads `getVaultEntireData(vault)` and rejects if `!isSmartCol || isSmartDebt` (T2 must be smart-col with normal debt) or if any of `supplyToken.token0`, `supplyToken.token1`, `borrowToken.token0` (after `_resolveNative`) is not in `protector.getTokensInfo(false, false, true)`.
- `Dev1Reader.getActionTypeByCalldata` now routes the Fluid T2 vault range to the new library entry point.
- `addTokenBalances` was simplified to drop the `found` membership guards (gated upstream by the stricter `isVaultAllowed`); this matches the T1 style.

## 2026-06-24 — commit `TBD`

Fluid Vault T1 reader now verifies `operate` calldata and rejects withdrawals/borrows routed to a non-protector address.

- `FluidVaultT1Library.getActionTypeBySelector` now returns `CALLDATA_VERIFICATION_NEEDED` for `operate(uint256,int256,int256,address)` instead of `ALLOWED_WITH_BALANCE_ROUNDING`.
- New `FluidVaultT1Library.getActionTypeByCalldata(protector, fluid_vault_resolver, data, contract_index)` reads `reader_data` for the slot, decodes the call, and rejects unless `to == protector`. For `nftId != 0` it also queries the vault resolver and rejects unless `position.owner == protector` and `vault_data.vault == vault` — defense-in-depth in case Fluid ever loosens its own owner-check (e.g. allowing "supply on behalf of others") and to guarantee the nftId is bound to the registered vault. If all checks pass it returns `ALLOWED_WITH_BALANCE_ROUNDING` so the existing tracked-NAV tolerance still applies.
- `Dev1Reader.getActionTypeByCalldata` now routes the Fluid T1 vault range to the new library entry point.

## 2026-06-24 — commit `TBD`

Fluid Vault T1 reader now rejects registration of vaults whose supply or borrow token is not tracked by the protector.

- `FluidVaultT1Library.isVaultAllowed` now additionally calls `getVaultEntireData(vault)` on the Fluid Vault Resolver and reads `constantVariables.supplyToken.token0` and `constantVariables.borrowToken.token0` (after `_resolveNative` to map Fluid's 0xEee...Eee native to WETH).
- Both the supply and the borrow token must appear in `protector.getTokensInfo(false, false, true)`. Otherwise activation is rejected.
- Also rejects vaults flagged `isSmartCol` or `isSmartDebt` (those belong to T2/T3/T4 ranges, not T1) so the wrong-typed vault can't be activated in a T1 slot and silently mis-accounted.
- New interface method: `IFluidVaultResolver.getVaultEntireData(address vault) returns (VaultEntireData)` (already exposed by the deployed Instadapp `FluidVaultResolver`, just not declared before in the local interface).

## 2026-06-24 — commit `TBD`

Fluid Vault T1/T2/T3/T4 readers now reject duplicate vault registration inside their contract_index ranges.

- `FluidVaultT1Library.isVaultAllowed` / `T2` / `T3` / `T4` signatures changed from `(IFluidLiquidityResolver, address)` to `(ProtectorV2, IFluidLiquidityResolver, uint8 contract_index, uint8 range_start, uint8 range_length, bytes calldata data)`, mirroring `MorphoMarketLibrary.isMarketAllowed`.
- Each one now requires `bytes32(reader_data)` to be strictly ascending across its slot range (T1: 124..139, T2: 140..147, T3: 148..155, T4: 156..163), preventing the same vault address from being activated under multiple slots.
- Any pre-existing duplicate already stored on-chain would block new writes into the affected Fluid Vault range until the duplicate is cleared by the admin.

## 2026-06-23 — commit `TBD`

Fluid fToken reader now verifies action calldata and rejects deposits/withdrawals routed to a non-protector address.

- `FluidFTokenLibrary.getActionTypeBySelector` now returns `CALLDATA_VERIFICATION_NEEDED` for `deposit`, `withdraw`, `depositNative`, `withdrawNative` instead of `ALLOWED_WITH_BALANCE_DELTA_LIMIT`.
- New `FluidFTokenLibrary.getActionTypeByCalldata(protector, data, contract_index)` reads `reader_data` for the slot, decodes the call, and rejects unless `receiver == protector` (and `owner == protector` for `withdraw` / `withdrawNative`). If the check passes it returns `ALLOWED_WITH_BALANCE_DELTA_LIMIT` so the existing slippage tolerance still applies as defense-in-depth against `minSharesOut` / `maxSharesBurn` MEV.
- `Dev1Reader.getActionTypeByCalldata` now routes the Fluid fToken range to the new library entry point.

## 2026-06-23 — commit `TBD`

Fluid fToken reader now rejects duplicate fToken registration inside its contract_index range.

- `FluidFTokenLibrary.isFTokenAllowed` signature changed from `(ProtectorV2, IFluidLendingResolver, address ftoken)` to `(ProtectorV2, IFluidLendingResolver, uint8 contract_index, uint8 range_start, uint8 range_length, bytes calldata data)`, mirroring `MorphoMarketLibrary.isMarketAllowed`.
- It now requires `bytes32(reader_data)` to be strictly ascending across slots 108..123, preventing the same fToken address from being activated under multiple slots.
- Any pre-existing duplicate already stored on-chain would block new writes into the Fluid fToken range until the duplicate is cleared by the admin.

## 2026-06-23 — commit `TBD`

GMX market reader now rejects duplicate market registration inside its contract_index range.

- `GmxLibrary.isMarketAllowed` signature changed from `(ProtectorV2, IDataStore, IReader, address market)` to `(ProtectorV2, IDataStore, IReader, uint8 contract_index, uint8 range_start, uint8 range_length, bytes calldata data)`, mirroring `MorphoMarketLibrary.isMarketAllowed`.
- It now requires `bytes32(reader_data)` to be strictly ascending across slots 164..179, preventing the same GMX market address from being activated under multiple slots.
- Any pre-existing duplicate already stored on-chain would block new writes into the GMX range until the duplicate is cleared by the admin.

## 2026-06-19 — commit `TBD`

Compound Comet reader now rejects duplicate Comet registration inside its contract_index range (fixes H-01).

- `CompoundCometLibrary.isCometAllowed` signature changed from `(ICompoundConfigurator, address)` to `(ProtectorV2, ICompoundConfigurator, uint8 contract_index, uint8 range_start, uint8 range_length, bytes calldata data)`, mirroring `PendleLibrary.isMarketAllowed`.
- It now requires `bytes32(reader_data)` to be strictly ascending across slots 9..24, preventing the same Comet address from being activated under multiple slots.
- Any pre-existing duplicate already stored on-chain would block new writes into the Compound range until the duplicate is cleared by the admin.

## 2026-06-18 — commit `TBD`

Pendle market reader now rejects duplicate market registration inside its contract_index range.

- `PendleLibrary.isMarketAllowed` requires `bytes32(reader_data)` to be strictly ascending across slots 92..107, mirroring the existing guard in `MorphoMarketLibrary` and `MorphoEarnLibrary`.
- Prevents double-counting of PT balances in `getTokenBalances` when the same Pendle market is accidentally activated under two different contract_index slots.
- Any pre-existing duplicate already stored on-chain would block new writes into the Pendle range until the duplicate is cleared.

## 2026-06-17 — commit `TBD`

Uniswap V3 reader allowlist slot semantics changed, mirroring the Pancake and Aerodrome fixes.

- `UniswapV3PoolLibrary.resolveOwnedTokenId` no longer forward-scans the allowlist starting from the slot's array index. It now maps `contract_index N` to the (N - range_start)-th OWNED tokenId in the allowlist, skipping stale ids (burned or transferred out).
- In normal operation (no holes in the allowlist) the result is unchanged, but any integration that previously relied on the forward-scan to "fall through" a dead leading id onto the next live one will see different behavior.
- Same class of fix applied symmetrically across Pancake, Aerodrome, and now Uniswap V3 NFT-position readers.

## 2026-06-17 — commit `TBD`

Morpho Market reader now also gates activatable markets against a hardcoded per-chain allowlist.

- In addition to all existing structural Morpho Blue checks (market exists, `last_update != 0`, loan and collateral tokens are tracked with price feeds), `isMarketAllowed` now requires the marketId to appear in a curated list embedded in `MorphoMarketLibrary` for the current `block.chainid`.
- Supported chains: Ethereum (43 markets), Base (8 markets), Polygon (1 market), Arbitrum (11 markets), Optimism (5 markets).
- Any market that previously passed the structural checks but is not on this list will now be rejected at activation time.

## 2026-06-17 — commit `TBD`

Morpho Earn reader now also gates activatable vaults against a hardcoded per-chain allowlist.

- In addition to all existing structural Morpho V2 checks (factory, adapter registry, abdicated `setAdapterRegistry`), `isVaultAllowed` now requires the vault address to appear in a curated list embedded in `MorphoEarnLibrary` for the current `block.chainid`.
- Supported chains: Ethereum (16 vaults), Base (3 vaults), Arbitrum (2 vaults). Polygon and Optimism currently have no allowed vaults.
- Any vault that previously passed the structural checks but is not on this list will now be rejected at activation time.

## 2026-06-17 — commit `d3c855a`

Aerodrome reader allowlist slot semantics changed, mirroring the Pancake fix.

- `AerodromeLibrary.resolveOwnedPosition` no longer forward-scans the allowlist starting from the slot's array index. It now maps `contract_index N` to the N-th OWNED tokenId in the allowlist, skipping stale ids (burned or transferred out).
- In normal operation (no holes in the allowlist) the result is unchanged, but any integration that previously relied on the forward-scan to "fall through" a dead leading id onto the next live one will see different behavior.
- Fixes the same class of close-flow reverts that the Pancake change addressed, applied symmetrically to Aerodrome CL positions.

## 2026-06-16 — commit `9aa7e04`

Pancake reader allowlist slot semantics changed.

- `PancakeLibrary.resolveOwnedPosition` no longer forward-scans the allowlist starting from the slot's array index. It now maps `contract_index N` to the N-th OWNED tokenId in the allowlist, skipping stale ids (burned or transferred out).
- In normal operation (no holes in the allowlist) the result is unchanged, but any integration that previously relied on the forward-scan to "fall through" a dead leading id onto the next live one will see different behavior.
- Fixes E_55 reverts on close flows where one position is burned while a sibling stays staked.

## 2026-06-15 — commit `0e0be6c`

Morpho Earn reader no longer accepts MetaMorpho V1.1 vaults. Only Morpho Vault V2 vaults are supported now.

- The `Dev1Reader` constructor no longer takes the `metamorpho_factory_v11` parameter, so it has one less argument than before.
- The `META_MORPHO_FACTORY_V11` immutable was removed from `Dev1Reader`.
- The deployment config no longer carries a `metaMorphoFactoryV11` field.
- Any old integration that still references V1.1 vault addresses will be rejected by `checkReaderData`.

## 2026-06-12 — commit `755865e`

Aerodrome pool and stake readers were merged into one library.

- The two old contract indexes for aerodrome (pool and stake) are now one shared index range.
- The `protocol_data` for aerodrome is also merged into one shared layout.
- Old integrations that sent separate calls/data for aerodrome pool and aerodrome stake must use the new combined index and combined `protocol_data`.

## 2026-06-11 — commit `66583d2`

Pancake pool and stake readers were merged into one library.

- The two old contract indexes for pancake (pool and stake) are now one shared index range.
- The `protocol_data` for pancake is also merged into one shared layout.
- Old integrations that sent separate calls/data for pancake pool and pancake stake must use the new combined index and combined `protocol_data`.
