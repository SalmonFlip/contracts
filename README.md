# SalmonFlip Contracts

Smart contracts for SalmonFlip. The centerpiece is the **Minority** game: players bet across multiple **tiers**, and settlement uses **Fhenix CoFHE** fully homomorphic encryption types (`euint8`, `euint64`, etc.) to protect sensitive intermediate state related to bets and tallies on-chain. Public views, refunds, and fees are handled with Solidity and OpenZeppelin primitives.

## Stack

| Component | Notes |
|-----------|--------|
| [Foundry](https://book.getfoundry.sh/) | `forge` build & tests; `cast` / `anvil` for chain tooling |
| Solidity | `solc_version = "0.8.26"` in `foundry.toml`; sources use `pragma ^0.8.25` |
| [OpenZeppelin Contracts](https://docs.openzeppelin.com/contracts) | `Ownable`, `ReentrancyGuardTransient`, `SafeERC`, `Math`, etc. |
| [Fhenix CoFHE](https://github.com/fhenixprotocol) (`@fhenixprotocol/cofhe-contracts`) | `FHE`, `ICofhe`, and related ciphertext APIs |
| [cofhe-mock-contracts](https://github.com/fhenixprotocol) (vendored under `lib/`) | Tests use `CoFheTest`, `MockTaskManager`, etc. |

## Repository layout

```
contracts/
├── src/
│   ├── Minority.sol           # Core game contract
│   └── interfaces/
│       ├── IMinority.sol
│       └── IExtensions.sol
├── script/
│   └── DeployMinority.s.sol   # Deploy script
├── test/
│   ├── Minority.t.sol         # Unit / scenario tests
│   ├── Refund.t.sol
│   ├── CloseSafety.t.sol
│   ├── FullFlowE2E.t.sol
│   ├── GameInvariant.t.sol    # Invariant tests (see foundry.toml [invariant])
│   └── TestConstants.sol
├── lib/                       # Dependencies (submodules or manual install; see below)
├── foundry.toml
└── remappings.txt
```

## Prerequisites

- [Foundry](https://book.getfoundry.sh/getting-started/installation) (`forge`, `cast`, `anvil`)
- Git (submodules and extra deps)

## Dependencies

Initialize configured Git submodules (see `.gitmodules`):

```bash
git submodule update --init --recursive
```

This repo also expects **`lib/cofhe-contracts`** (remapped to `@fhenixprotocol/cofhe-contracts`) and **`lib/cofhe-mock-contracts`** for tests. If either folder is missing after clone, follow the [Fhenix / CoFHE](https://github.com/fhenixprotocol) docs to vendor them under `lib/`, or add them as submodules so paths match `remappings.txt`.

Current remappings:

- `@openzeppelin/contracts/` → `lib/openzeppelin-contracts/contracts/`
- `@fhenixprotocol/cofhe-contracts/` → `lib/cofhe-contracts/contracts/`
- `forge-std/` → `lib/forge-std/src/`

## Common commands

### Build

```bash
forge build
```

### Test

```bash
forge test
```

Match a contract or increase verbosity:

```bash
forge test --match-contract MinorityTest -vv
```

### Format

Solidity formatting goes through Foundry (line length aligns with `foundry.toml` `[fmt]`). The repo includes `.prettierrc` for editors and other file types.

```bash
forge fmt
```

### Gas snapshots

```bash
forge snapshot
```

### Local node (optional)

```bash
anvil
```

## Deployment

Script: `script/DeployMinority.s.sol`. The constructor takes **owner** and **feeRecipient**.

Before `--broadcast` to a live network, set environment variables (e.g. `--env-file` for a local file). **Never commit private keys to Git.**

| Variable | Purpose |
|----------|---------|
| `OWNER` | Initial `Ownable` owner |
| `FEE_RECIPIENT` | Platform fee recipient |
| `DEPLOYER_PRIV` | Deployer private key as uint (`vm.envUint`) |

Example (substitute RPC and secret handling):

```bash
forge script script/DeployMinority.s.sol:DeployMinority \
  --rpc-url "$RPC_URL" \
  --broadcast \
  --env-file .env
```

Broadcast artifacts default to `broadcast/`; some paths may be gitignored—adjust per team policy.

## Testing notes

- CoFHE Mock-based bases configure the Task Manager and related mocks; some tests pin `chainId` (e.g. `420105`) for the mock environment.
- **Invariant tests**: `foundry.toml` `[invariant]` sets runs and depth; tune locally or in CI as needed.

## References

- Foundry Book: https://book.getfoundry.sh/
- OpenZeppelin: https://docs.openzeppelin.com/contracts

## License

Files under `src/` are **GPL-3.0-only** (copyleft); other paths use **MIT** where stated in SPDX headers. See `COPYING`.
