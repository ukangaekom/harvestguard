# HarvestGuard

A Uniswap v4 hook that keeps tokenized real-world assets (RWAs) trading near their verified value.

HarvestGuard ties a pool to an attested reference price (NAV), charges direction-aware dynamic fees, trips a circuit breaker when that reference goes stale, switches to the issuer's committed price during redemption windows, enforces an allowlist for traders and LPs, and lets the issuer fund actively managed liquidity around the anchor.

---

## 1. Build plan (the steps this repo follows)

| # | Step | Output |
|---|------|--------|
| 1 | **Set up the toolchain.** Install Foundry, `forge init`, install `uniswap/v4-periphery` (which brings `v4-core`, solmate, permit2). Use solc 0.8.26, EVM `cancun` (v4 needs transient storage), `via_ir = true`. | `foundry.toml`, `remappings.txt` |
| 2 | **Define the trust inputs.** A reference-price oracle (`IReferenceOracle`) that the attestor pushes NAV and an attestation hash into, plus an allowlist (`ICompliance`) run by the issuer's compliance officer. | `ReferenceOracle.sol`, `ComplianceRegistry.sol` |
| 3 | **Write a minimal hook base.** v4-periphery no longer ships `BaseHook`, so `BaseHookLite` implements `IHooks`, checks the permission bits encoded in the address, and restricts callbacks to the PoolManager. | `src/base/BaseHookLite.sol` |
| 4 | **Write the price maths.** Convert between `sqrtPriceX96`, 1e18 prices and ticks; deviation in basis points; inversion when the RWA is `currency1`. | `src/libraries/PriceMath.sol` |
| 5 | **Write the hook.** `beforeInitialize` (pool must be registered and use a dynamic fee), `beforeAddLiquidity` (LP compliance), `beforeSwap` (compliance + anchor + fee override). Admin: `registerPool`, `setFeeParams`, `scheduleRedemption` (issuer), `setTrustedRouter`. | `src/HarvestGuardHook.sol` |
| 6 | **Write the issuer liquidity vault.** The issuer deposits both tokens. The vault keeps one concentrated position centred on the hook's anchor, re-centres it through `unlock` → `modifyLiquidity`, and exposes a permissionless keeper `rebalance()` that only acts when the anchor drifts or a redemption window opens or closes. | `src/IssuerLiquidityVault.sol` |
| 7 | **Test.** Unit, integration (real PoolManager and routers) and fuzz tests covering every mechanism. | `test/HarvestGuard.t.sol` (26 tests) |
| 8 | **Write the deploy script.** Mine a CREATE2 salt so the hook address encodes its flags, deploy the full stack, register and initialise the pool at NAV, seed the vault, run a demo swap, and write the addresses to `deployments/<chainId>.json`. | `script/DeployHarvestGuard.s.sol` |
| 9 | **Automate.** Makefile targets for build, test, a local Anvil node, local deploy, and testnet deploys. | `Makefile` |
| 10 | **Before mainnet** (not done here): an audit, a multi-attestor or Chainlink NAV adapter, ERC-3643 token-level transfer checks, a Universal Router integration, and a keeper bot. | — |

---

## 2. How it works

### Fee schedule (in `beforeSwap`)

| Situation | Fee |
|---|---|
| Reference is stale (older than `maxStaleness`) | `maxFee` in both directions (circuit breaker) |
| Pool price within `bandBps` of the anchor | `baseFee` |
| Outside the band, trade moves the price **toward** the anchor | `minFee` (cheap arbitrage restores the peg) |
| Outside the band, trade moves the price **away** from the anchor | `baseFee + (deviation − band) × feeSlope`, capped at `maxFee` |

The fee is returned with `OVERRIDE_FEE_FLAG`, so the pool must be created with `LPFeeLibrary.DYNAMIC_FEE_FLAG`.

### Redemption windows
The issuer calls `scheduleRedemption(poolId, time, price)`. For `redemptionWindow` seconds before `time`, the anchor becomes the committed redemption price and the band narrows to `redemptionBandBps`. Oracle staleness is ignored during that window, because the anchor is the issuer's own commitment.

### Compliance
- A swap or liquidity addition requires `sender` to be allowlisted, or `sender` to be a trusted router and `tx.origin` to be allowlisted.
- **Removing liquidity is never blocked**, so LPs cannot be trapped.
- Using `tx.origin` is a pragmatic choice for EOAs. Smart-wallet users should be allowlisted directly or go through a KYC-enforcing router.

### Issuer liquidity vault
- The range is anchor ± `rangeBps` normally, or ± `redemptionRangeBps` inside a redemption window.
- `rebalance()` is permissionless but reverts unless `needsRebalance()` is true (anchor drift ≥ `rebalanceThresholdBps`, the window state changed, or idle funds with no position). `forceRebalance()` is restricted to the operator or issuer.
- If the anchor is stale, the vault refuses to rebalance.
- `exit()` pulls all liquidity plus fees back into the vault; `withdraw()` sends idle funds to the issuer.

---

## 3. Layout

```
src/
  HarvestGuardHook.sol        the v4 hook
  IssuerLiquidityVault.sol    issuer-funded active liquidity
  ReferenceOracle.sol         attested NAV feed
  ComplianceRegistry.sol      allowlist
  base/BaseHookLite.sol       minimal hook base
  libraries/PriceMath.sol     price / tick maths
  interfaces/                 IReferenceOracle, ICompliance
  mocks/MockToken.sol         mintable ERC-20 for local use
test/HarvestGuard.t.sol       26 tests (incl. fuzz)
script/DeployHarvestGuard.s.sol
Makefile
```

---

## 4. Run it locally

Requirements: Foundry (`curl -L https://foundry.paradigm.xyz | bash && foundryup`), git, make.

```bash
git init            # forge install needs a git repo
make install        # forge-std + uniswap/v4-periphery
make build
make test           # 26 tests
make local          # start Anvil in the background + deploy + demo swap
make anvil-stop
```

Addresses are written to `deployments/31337.json`.

### Operator frontend

After `make local`, start the dependency-light local console from the repository root:

```bash
make frontend
# open http://127.0.0.1:4173/frontend/
```

Connect the first Anvil account (`0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80`) in MetaMask on chain `31337`. The console reads the generated deployment manifest and exposes live anchor/deviation/staleness state, directional fee quotes, NAV publishing, allowlist updates, and vault rebalancing. It intentionally keeps the demo surface operator-focused; production swapping should use a Universal Router and a reviewed wallet flow.

## Configure the deployed Sepolia router

`make deploy-sepolia` deploys the HarvestGuard contracts but intentionally does not deploy a router. To configure the already-deployed Sepolia test router without redeploying the stack:

```bash
HOOK=0x0a24Cb34d221E6671905D8a251c536BD40c16880 \
make configure-sepolia-router
```

The standalone script trusts Uniswap's Sepolia `PoolSwapTest` at `0x9B6b46e2c869aa39918Db7f52f5557FE577B6eEe`. To allow a particular MetaMask wallet at the same time, provide the deployed compliance registry and wallet:

```bash
HOOK=0x0a24Cb34d221E6671905D8a251c536BD40c16880 \
COMPLIANCE=0x314592297cE4a7F43DDBDA2ae61ec2c5e8783536 \
TRADER=0xYourWallet \
make configure-sepolia-router
```

This changes only the existing hook's router allowlist and, when `TRADER` is supplied, the existing compliance allowlist. It does not redeploy or modify the PoolManager, tokens, oracle, vault, or pool.

Try it against the running node (the private key is Anvil's public test key #0):

```bash
HOOK=$(jq -r .hook deployments/31337.json)
POOL=$(jq -r .poolId deployments/31337.json)
ORACLE=$(jq -r .referenceOracle deployments/31337.json)
PK=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80

cast call $HOOK "quoteFee(bytes32,bool)(uint24,bool)" $POOL true
cast send --private-key $PK $ORACLE "pushReference(uint256,bytes32)" 1020000000000000000 0x$(printf '0%.0s' {1..64})
cast call $HOOK "quoteFee(bytes32,bool)(uint24,bool)" $POOL true
cast call $HOOK "quoteFee(bytes32,bool)(uint24,bool)" $POOL false
```

### Testnet
Copy `.env.example` to `.env`, then set the deployer key, the official v4 `POOL_MANAGER` for the target chain, the RPC URL, and existing ERC-20 `RWA_TOKEN` / `QUOTE_TOKEN` addresses. The script refuses to create a fresh PoolManager off local Anvil, refuses to use mock tokens on the testnet Make targets, and does not deploy the `PoolSwapTest` router or run a demo.

`NAV_X18` is the human-unit price (quote tokens per RWA token, 18-decimal scale). The script reads both token `decimals()` values and converts the NAV into the raw-unit price required by the hook. Confirm that the deployer is the attestor, compliance officer, hook owner, and issuer for the initial test deployment.

Before broadcasting:

```bash
cp .env.example .env
# fill PRIVATE_KEY, *_RPC_URL, POOL_MANAGER, RWA_TOKEN, QUOTE_TOKEN
forge build
forge script script/DeployHarvestGuard.s.sol:DeployHarvestGuard \
  --rpc-url "$SEPOLIA_RPC_URL" --private-key "$PRIVATE_KEY" -vvvv
```

The final command is a simulation because it omits `--broadcast`. If it succeeds, broadcast with `make deploy-sepolia` (and provide `ETHERSCAN_API_KEY` for verification). Then inspect `deployments/<chainId>.json` and verify the following calls against the target RPC: `hook.owner()`, `oracle.attestor()`, `compliance.officer()`, `hook.getAnchor(poolId)`, and `hook.quoteFee(poolId,true/false)`.

For Unichain Sepolia use the corresponding `UNICHAIN_SEPOLIA_RPC_URL` and `make deploy-unichain-sepolia`; use the official Unichain explorer verification flow if automatic verification is unavailable.

### GitHub Pages frontend deployment

The workflow at `.github/workflows/deploy-frontend.yml` publishes the dependency-light console at:

```text
https://<github-user>.github.io/<repository>/frontend/
```

In the repository settings, enable **Pages → GitHub Actions**, then create:

- Optional repository variable `DEPLOYMENT_CHAIN_ID`, such as `43113` for Avalanche Fuji. It defaults to Avalanche Fuji when omitted.
- Repository secret `DEPLOYMENT_MANIFEST_JSON`, containing the JSON generated at `deployments/<chainId>.json` after deployment.

The manifest must contain `hook`, `referenceOracle`, `compliance`, `issuerVault`, and `poolId`. The workflow validates these fields before publishing. The hosted page does not provide an RPC itself; users connect MetaMask to the configured chain, and the frontend reads the connected network ID before loading the matching manifest.

For local Anvil, keep using `make local` and `make frontend`; a public GitHub Pages site cannot reach a user's `127.0.0.1:8545` node.

Avalanche Fuji deployment details: chain ID `43113`, RPC `https://api.avax-test.network/ext/bc/C/rpc`, currency `AVAX`, and explorer `https://explorer-test.avax.network/c-chain`. Add `AVALANCHE_FUJI_RPC_URL` to `.env`, use the official Uniswap v4 PoolManager address for Fuji if one is available for the target deployment, and provide real Fuji ERC-20 addresses for `RWA_TOKEN` and `QUOTE_TOKEN`. The repository's `make deploy-avalanche-fuji` target does not deploy mock tokens or a test router.

---

## 5. Known limitations

- The deviation is measured **before** the swap. A large swap that crosses the anchor is priced as "toward" for its whole size. Mitigation: cap trade size per block or price in `afterSwap`.
- A single attestor is a trust point. Use a multi-sig attestor, Chainlink NAV or Proof-of-Reserve, or quorum signatures.
- Token decimals: the oracle price is in raw units. For 6-decimal stablecoins against an 18-decimal RWA, scale the NAV before pushing it.
- The vault can only deploy one side of its funds when the pool price is outside the target range. The rest stays idle until arbitrage pulls the price back into range, which the `minFee` is designed to encourage.
- ERC-3643 or other transfer-restricted tokens additionally need the PoolManager, routers and vault allowlisted at the token level.
- Not audited. Don't use with real funds.



### Contract Details


```
Test hTBILL token:
0x1bF10964aC0dA732ea12ec79250d6BC35F75E4e2
```

```
Sepolia USDC:
0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238
```

```

Hook: 0x0a24Cb34d221E6671905D8a251c536BD40c16880
Vault: 0x4aF12DbE2B9AA0FA5d9A5939D77e5F90b919dDF1
Oracle: 0x059e8F5199406090C12de1Df431AC30a02d3da16
Compliance: 0xc63175D89cB5F05E5898f661672337FD18D31f37

```

```

PoolManager:
0xE03A1074c86CFeDd5C142C4F04F1a1536e203543

RWA hTBILL:
0x1bF10964aC0dA732ea12ec79250d6BC35F75E4e2

Quote USDC:
0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238

ReferenceOracle:
0x0B810111685841183950f4Ea42b8b1BBEAe9544F

ComplianceRegistry:
0x314592297cE4a7F43DDBDA2ae61ec2c5e8783536

HarvestGuardHook:
0x0a24Cb34d221E6671905D8a251c536BD40c16880

IssuerLiquidityVault:
0x6Bba25f19Cf36391caE98aF9751c51193561701A

Pool ID:
0xe2d8bc1b4c8ed5533490864398ee7966b8b4a4ef7ecdc6abc8920b6725ae1b64
```


### Links

1. **Hooks:** https://sepolia.etherscan.io/address/0x0a24Cb34d221E6671905D8a251c536BD40c16880

2. **Oracle:** https://sepolia.etherscan.io/address/0x0B810111685841183950f4Ea42b8b1BBEAe9544F

3. **Compliances:** https://sepolia.etherscan.io/address/0x314592297cE4a7F43DDBDA2ae61ec2c5e8783536

4. **Vault:** https://sepolia.etherscan.io/address/0x6Bba25f19Cf36391caE98aF9751c51193561701A

5. **hTBILL token:** https://sepolia.etherscan.io/address/0x1bF10964aC0dA732ea12ec79250d6BC35F75E4e2
