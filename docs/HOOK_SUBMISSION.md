# HarvestGuard — Hook Submission Brief

## Project summary

HarvestGuard is a Uniswap v4 hook for tokenized real-world asset (RWA) pools. It keeps trading close to an attested reference value such as NAV, makes corrective arbitrage cheaper, makes destabilizing flow more expensive, and pauses normal confidence in the reference when the oracle becomes stale.

The system combines four controls: attested price anchoring, direction-aware dynamic fees, issuer-scheduled redemption windows, and allowlisted participation. An issuer-funded liquidity vault actively maintains concentrated liquidity around the current anchor and re-centres it when NAV moves or a redemption window opens or closes.

## Why it fits the 2026 theme

HarvestGuard directly addresses **Active Management and Curated Liquidity**:

- **Active management:** `IssuerLiquidityVault` permissionlessly rebalances when the anchor drifts beyond a threshold and can switch to a tighter redemption range.
- **Curated liquidity:** the issuer controls who may add liquidity, funds the position, and can remove liquidity without being trapped by compliance checks.
- **Performance and strategy:** dynamic fees create an incentive gradient: corrective flow pays the minimum fee, ordinary flow pays the base fee, and flow that moves away from verified value pays a surcharge.
- **Vault-like behavior:** issuer deposits are deployed into one concentrated position centred on the verified anchor, with exit and withdrawal controls.

## Architecture

| Component | Responsibility |
|---|---|
| `HarvestGuardHook` | Registers approved pools, enforces dynamic fees, compliance, oracle freshness, and redemption pricing. |
| `ReferenceOracle` | Stores an attested reference price and attestation hash. |
| `ComplianceRegistry` | Maintains the issuer-controlled allowlist. |
| `IssuerLiquidityVault` | Holds issuer funds, deploys one concentrated position, and rebalances around the anchor. |
| `PriceMath` | Converts between Uniswap prices/ticks and 1e18 prices and computes deviations. |
| `DeployHarvestGuard.s.sol` | Mines a hook address with the required permission flags, deploys the stack, initializes the pool, and writes deployment addresses. |

## Main user flow

1. The owner registers a pool with its oracle, compliance registry, issuer, fee schedule, and price orientation.
2. The pool is initialized with a dynamic fee.
3. The attestor publishes NAV; the issuer deposits both assets into the vault.
4. The vault centres concentrated liquidity around the anchor.
5. Swaps are checked for compliance and charged a fee based on oracle freshness, deviation, and trade direction.
6. A keeper rebalances after sufficient anchor movement or a redemption-window state change.

## Safety and limitations

This is a prototype and is not audited. Before real funds, it needs an audit, stronger/multi-attestor reference data, token-level ERC-3643 integration where applicable, production router integration, and a keeper service. The current fee direction is evaluated from the pre-swap price, and oracle values must be normalized for token decimals.

## Verification included in the repository

`test/HarvestGuard.t.sol` contains 26 unit, integration, and fuzz tests covering registration, dynamic fees, stale references, redemption windows, currency orientation, compliance, liquidity removal, vault deployment/rebalancing/exit, access control, fee bounds, and price-math round trips.

## Local demonstration

```bash
make install
make build
make test
make local
```

The local deployment writes addresses to `deployments/31337.json`. The repository also includes Sepolia and Unichain Sepolia deployment targets.

For the local operator console, run `make frontend` and open `http://127.0.0.1:4173/frontend/` after deployment. The browser wallet must be connected to Anvil chain `31337`.

Testnet deployment is intentionally separate from the local demo: it requires an existing chain PoolManager and real ERC-20 addresses, normalizes NAV for token decimals, and leaves demo swaps/router deployment disabled. Run a no-broadcast simulation before `make deploy-sepolia` or `make deploy-unichain-sepolia`.
