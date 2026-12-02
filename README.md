# defi-pilot

defi-pilot is a protocol for non-custodial DeFi asset management. Users deposit the vault's main token and receive LP tokens representing their share of the vault. The Pilot and Platform manage the strategy through configured protocol integrations and within the vault's balance and loss limits.

## Table of Contents

- [About the Project](#about-the-project)
- [Core Concepts](#core-concepts)
- [Architecture and Integrations](#architecture-and-integrations)
- [Key Functions](#key-functions)
- [Security](#security)
- [Audit Scope](#audit-scope)
- [Supported Networks](#supported-networks)
- [Compatibility](#compatibility)
- [Getting Started](#getting-started)
- [Testing](#testing)
- [License](#license)

## About the Project

Each strategy is a separate deployment of `ProtectorV2` with its own assets, LP token, roles, and settings. A strategy can lend, borrow, swap, provide liquidity, and collect rewards through its enabled integrations. The vault calculates net asset value (NAV) by adding its tracked balances and protocol assets and subtracting reported debt. It expresses NAV in the same main token users deposit and withdraw. A WETH strategy, for example, can hold positions in other assets and value them in WETH.

## Core Concepts

- **Strategy configuration.** The constructor sets the main token, token basket, reader addresses and permissions, fees, deposit TVL cap, and risk limits. Each strategy has a dedicated Pilot and Platform.
- **LP tokens.** Each strategy deploys its own LP token with the same decimals as the main token. Holders cannot transfer or burn their shares. `getDiscountFactor()` returns NAV per LP token, scaled by `1e27`. It returns `1e27` when LP supply is zero and zero when there is LP supply and NAV is nonpositive.
- **High-water mark (HWM).** Each holder has a recorded position value in main-token units. Deposits add the value of the net LP tokens minted to the holder, and exits reduce the mark in proportion to the LP tokens redeemed. Where the performance fee applies, the vault calculates it on the entire position's gain above the mark before redeeming any shares. The per-user cooldown applies to regular fee charges.

### Roles

| Role | Responsibilities |
| --- | --- |
| User | Grants a main-token allowance for entry, holds LP tokens, and requests withdrawals. Withdrawal proceeds are paid to the holder. |
| Pilot | Executes permitted strategy actions, processes user entries and exits, and can charge regular HWM fees. |
| Platform | Can perform the same regular vault operations as the Pilot. The two roles confirm each other's operations where a second authorization is required. The production operating model uses a dedicated 2-of-3 multisig for the Platform. |

For entry, the user approves the vault to spend the main token. The Pilot or Platform submits the deposit sized in LP tokens. The vault applies the deposit TVL cap and, when enabled, the user allowlist. A deposit into a vault with positive NAV and zero LP supply requires the other role's confirmation.

### Fees

- **Entry fee.** The vault allocates a share of the gross LP amount to the Pilot and Platform. The Platform is exempt on its own deposits.
- **Performance fee.** The vault charges the fee in LP tokens on gains above the holder's HWM and distributes it to the Pilot and Platform. Both roles are exempt on their own balances.
- **Exit fee.** The vault deducts the fee from the LP amount used to calculate the payout and mints the corresponding LP amount to the Platform. The Platform is exempt on its own withdrawals.

### Withdrawals

An LP holder can exit directly from an active, unlocked vault by requesting their full LP balance when the vault's main-token balance equals its NAV. A successful request that does not execute immediately emits `DecreaseRequested` for off-chain processing. The Pilot or Platform can redeem a holder's shares from an active, unlocked vault with sufficient main-token liquidity. The vault always pays the holder.

## Architecture and Integrations

| Component | Responsibility |
| --- | --- |
| [`ProtectorV2` and `ProtectorExtension`](src/ProtectorV2.sol) | The vault manages user liquidity, NAV, fees, and action execution. Its fallback delegates administrative and Circle CCTP V2 migration calls to the extension deployed by its constructor. |
| [`LpToken`](src/LpToken.sol) | ERC-20 share accounting. The vault controls minting and burning. |
| [`ProdReader1`](src/protocolReaders/ProdReader1.sol) and [`ProdReader2`](src/protocolReaders/ProdReader2.sol) | Route contract indexes to protocol libraries that validate actions and report balances. The vault stores the position data associated with each active reader slot. |
| [`AuxRateReader`](src/protocolReaders/AuxRateReader.sol) | Optional shared registry that tracks active auxiliary assets outside the strategy's token basket and supplies their valuation rates. |
| [`Viewer`](src/Viewer.sol) | Read-only balance and position reporting through protocol-specific modules and a [bridge to the vault](src/libraries/protector-viewer/ProtectorBridge.sol). |

**Protocol integrations.** Each reader exposes its contract-index map through `getLibraryInfo()`. The integrations available in a strategy depend on the reader's configured network endpoints, permissions, and active slots.

| Reader | Integrations |
| --- | --- |
| `ProdReader1` | Aave V3, Compound III, Morpho markets and vaults, Uniswap V2/V3/V4 pools, PancakeSwap V3 and Aerodrome Slipstream positions, supported swap routers, same-chain LI.FI swaps, Permit2, Merkl rewards, and wrapping or unwrapping the network's native asset. |
| `ProdReader2` | Curve, Convex, Stake DAO, Pendle PT, Fluid fTokens and T1 Vaults, Euler Earn and Lend, and GMX V2 markets. |

**Price oracles.** The vault uses configured Chainlink feeds to convert balances to the main token. Readers use protocol-specific valuation where required. For example, the Pendle reader values PT positions using a 15-minute time-weighted price.

**Cross-chain migration.** Where Circle CCTP V2 is configured, the extension can transfer TVL held in USDC and recreate the LP balances and HWM records on the destination vault. A full migration requires vaults at the same address on both chains, both vaults paused, and confirmation by both strategy roles.

## Key Functions

| Function | What it does |
| --- | --- |
| `increaseUserLiquidity(uint256 lp_amount, address user, bytes signature)` | The Pilot or Platform pulls the required main-token amount from the user's allowance and mints LP tokens. `lp_amount` is the gross LP amount before the entry fee. |
| `requestUserLiquidityDecrease(uint256 lp_amount_points)` | A holder requests withdrawal of a fraction of their LP balance. `1e18` represents 100%. The call completes an eligible direct exit or emits `DecreaseRequested`. |
| `decreaseUserLiquidity(uint256 lp_amount_points, address user)` | The Pilot or Platform redeems the specified fraction of the holder's LP balance and pays main tokens to that holder. |
| `performMultipleActions(ProtocolAction[] actions, bytes signature)` | The Pilot or Platform executes an ordered batch. Pass empty bytes for a regular batch. A valid signature from the other role authorizes emergency mode. |
| `chargeRegularHWMFees(address[] user_addresses)` | The Pilot or Platform calculates and distributes regular performance fees for users whose cooldown has elapsed. |
| `toggleActiveState(bytes signature)` | The Pilot or Platform pauses or activates the vault. Activation with outstanding LP tokens requires the other role's signature. |
| `toggleWhitelisted(address user, bytes signature)` | The Pilot or Platform changes the user's allowlist status with the other role's signature. |
| `liftActionLock()` | The counterpart of the role that submitted the last batch can release the action lock early. |
| `getMainTokenTotalBalance()` | Returns the strategy's signed NAV in main-token base units. |
| `getDiscountFactor()` | Returns the scaled main-token value per LP token. |

Call `toggleActiveState`, `toggleWhitelisted`, and `liftActionLock` at the vault address using the `ProtectorExtension` ABI from the Foundry build output.

## Security

- **Per-action and cumulative limits.** A regular batch takes an initial balance snapshot and rechecks tracked value and, where the action type requires it, debt after every action. Each net loss contributes to the cumulative limit as a share of NAV. A violation reverts the entire batch. The next regular batch starts with a fresh loss budget after the configured idle period.
- **Reader and token permissions.** A protocol call must target a permitted, active reader slot. The reader determines the protocol target and approval recipient, and validates the selector and calldata as required. The vault clears the token allowances it grants for a protocol call after the call completes.
- **Price and sequencer checks.** Required Chainlink basket prices must be positive and within their configured heartbeat. A regular batch checks the L2 sequencer's status when an uptime feed is configured. Failure to read a required valuation dependency can cause NAV-dependent calls to revert.
- **Action lock and reentrancy.** Every successful action batch starts a lock on entries, exit execution, and regular HWM charges. The operator who did not send the last batch can lift the lock early. Key state-changing entry points use OpenZeppelin's `ReentrancyGuardTransient`.
- **Emergency operations.** A batch signed by the other role skips vault-level balance checks, cumulative loss accounting, and the sequencer check. Reader permissions and calldata checks still apply. Either role can pause the strategy. While LP tokens are outstanding, both roles must authorize reactivation.

The Pilot and Platform are jointly trusted for emergency operations. If the strategy includes the production maintenance reader, a separate maintenance admin authorizes its calls for execution in a confirmed emergency batch. [Accepted security findings and operating assumptions](accepted-findings.md)

## Audit Scope

The following source paths define the proposed scope for a review of the vault and its protocol integrations.

| Path | Review area |
| --- | --- |
| [`src/ProtectorV2.sol`](src/ProtectorV2.sol) | Vault accounting, withdrawals, fees, action validation, and extension logic for authorization and migration. |
| [`src/LpToken.sol`](src/LpToken.sol) | Share ownership, transfer restrictions, minting, and burning. |
| [`src/protocolReaders/`](src/protocolReaders/) | Production readers, all protocol integration libraries and their [supporting libraries](src/protocolReaders/libraries/), auxiliary pricing, and maintenance-reader logic, including [`maintenanceReaderProd`](src/protocolReaders/maintenanceReaderProd.sol). |
| [`src/interfaces/`](src/interfaces/) | External interfaces and types used by the vault and readers. |

For deployment review, see the [vault deployment script](script/deploy/DeployProtectorV2Enhanced.s.sol), [network presets](script/deploy/DeploymentConfigV2.sol), and [reader endpoint configuration](script/deploy/ProtocolAddressesConfig.sol). [ABI and behavior changes](BREAKING_CHANGES.md)

## Supported Networks

Vault deployment presets are available for **Ethereum Mainnet** (`1`), **Arbitrum One** (`42161`), **Base** (`8453`), **OP Mainnet** (`10`), **Polygon PoS** (`137`), **BNB Smart Chain** (`56`), and **Robinhood Chain** (`4663`). The script selects the preset by the RPC chain ID. CCTP V2 migration is enabled in the Ethereum, Arbitrum, Base, Optimism, and Polygon presets. [Network presets](script/deploy/DeploymentConfigV2.sol)

The reader registry lists `ProdReader1` addresses on all seven networks and `ProdReader2` addresses on six networks, excluding BNB Smart Chain. [Reader addresses](public/v2/reader-addresses.json)

## Compatibility

- **Solidity.** `0.8.30`, with `via_ir = true` and 10 optimizer runs in [`foundry.toml`](foundry.toml).
- **EVM.** The vault uses transient storage for action execution and reentrancy protection. The target network must support EIP-1153. [EIP-1153](https://eips.ethereum.org/EIPS/eip-1153)
- **Foundry.** The build and local test example were verified with Forge `1.3.5-stable`.
- **Dependencies.** Git submodules pin OpenZeppelin Contracts `5.6.1`, Forge Std, Uniswap V3 Core, Uniswap V4 Core, and Uniswap V4 Periphery. See [`.gitmodules`](.gitmodules) for the upstream repositories.

## Getting Started

### Requirements

Install Git, Make, and Foundry. Run the installer below, then open a new terminal and run `foundryup`. [Foundry installation](https://www.getfoundry.sh/introduction/installation/)

```sh
curl -L https://foundry.paradigm.xyz | bash
```

### Installation

Replace `REPOSITORY_URL` with the repository's clone URL. The recursive clone checks out the dependency revisions recorded by the project.

```sh
git clone --recurse-submodules REPOSITORY_URL defi-pilot
cd defi-pilot
make build
```

For a checkout you already have, initialize the dependencies with `git submodule update --init --recursive`.

## Testing

Run the local entry and exit tests without a network RPC.

```sh
forge test --match-path test/unit/money/ProtectorEntryExitTest.t.sol
```

For the full suite, set `ALCHEMY_ETHEREUM_URL`, `ALCHEMY_ARBITRUM_URL`, `ALCHEMY_BASE_URL`, `ALCHEMY_OP_URL`, and `ALCHEMY_POLYGON_URL` in `.env` and run `forge test`. The LI.FI integration test also uses `curl` and `python3` to fetch a live quote. [LI.FI test](test/integration/LiFiTest.t.sol)

To run only the Aave integration suite, set `ALCHEMY_OP_URL` and run the command below.

```sh
forge test --match-path test/integration/AaveTest.t.sol
```
The [`test/`](test/) directory includes unit, fork, integration, fuzz, and invariant suites.

## License

The Business Source License 1.1 covers Pilot Technologies Ltd.'s project source files marked `BUSL-1.1` and the bytecode compiled from them. The license specifies the terms for non-production use, the Additional Use Grant, and the transition to GPL-2.0-or-later. Third-party components are governed by their upstream licenses, including components with the same SPDX identifier. [Full license](LICENSE)
