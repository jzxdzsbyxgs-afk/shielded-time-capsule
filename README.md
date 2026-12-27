# Shielded Time Capsule V1.1 (隐私时间胶囊)

**Privacy-native, single-pool tax-dividend & time-locked capsule vault built natively for [Flap Pool Launch (`pl-v1`)](https://flap.sh) on BNB Chain.**

Built for the **BNB Chain Privacy Hackathon — Flap Track (Privacy-Powered Token Launches)**.

> **中文简介**：基于 Flap Pool Launch（`pl-v1`）的单池固定面额隐私锁仓分红金库。全员共混统一 10 万枚胶囊大池消除金额尾数指纹，浏览器本地生成 AES-256-GCM 加密卡包，通过 **纯 TypeScript BigInt ＋ EVM 原生 BN254 预编译环签名（LSAG）** 实现**零 WASM、零外部服务器**的匿名领分红与到期匿名赎回本金。同时支持「单颗极致隐私分领」与「勾选最多 10 颗一键批量领」双模式，已 100% 通过 Flap 官方 UI 合规检查（`0 blocking / 0 warning`）与三端 E2E（`12/12`）。

---

## Why Shielded Time Capsule?

Traditional on-chain staking leaks everything: depositor wallets, odd token balances, and direct mappings from every stake to every reward claim and exit wallet.

Most hackathon entries compete on pre-launch commit-reveal auctions (where identities are revealed right after launch). **Shielded Time Capsule** solves **post-launch privacy** with real, on-chain cryptographic unlinkability:

- **One shared anonymity pool, one fixed denomination** (`100,000` tokens/capsule, batch deposit `1..50` capsules/tx) — eliminates balance-size fingerprinting.
- **Zero WASM, zero `.zkey`, zero external prover servers** — pure TypeScript `BigInt` prover + EVM native BN254 precompiles (`0x05` modexp, `0x06` ecAdd, `0x07` ecMul) pass Flap's strict 4-file UI security sandbox with `0` blocking issues.
- **Separate cryptographic domains (`DOMAIN_CLAIM` / `DOMAIN_WITHDRAW`)** — epoch dividend key images never collide with or link to principal withdrawal key images.
- **Dual claiming modes**:
  - **Solo Max-Privacy Mode**: claim 1 capsule to a fresh `0-BNB` wallet via a signed gasless relayer fee (`<= 10%`, bound inside the ring signature so relayers cannot alter payout or fee).
  - **Batch Convenience Mode (V1.1.0)**: select up to **10 capsules** in one click (`claimDividendBatch` / `withdrawPrincipalBatch`) with a single wallet confirmation.
- **0% protocol fee** — 100% of Flap trading tax revenue synced to the vault is distributed evenly across active capsules with exact dust carry-forward (`totalPaid + carryForward == totalReceived`).

---

## Architecture

```mermaid
flowchart LR
    T["Flap Trading Tax (Buy 3% / Sell 5%)"] -->|"BNB or ERC-20"| V["ShieldedCapsuleVault (BeaconProxy v1.1.0)"]
    U["Depositor Wallet"] -->|"1..50 × 100k STCAP + BN254 pubkeys"| V
    U -.->|"Local AES-256-GCM only"| C["Encrypted STC1-... Card Pack"]
    C -->|"Pure TS BigInt BN254 LSAG (m=8 ring)"| R["Fresh 0-BNB Wallet / Relayer"]
    R -->|"claimDividend / claimDividendBatch"| V
    V -->|"ecAdd/ecMul/modexp verify"| B["BN254RingVerifier"]
    V -->|"Net Quote Dividend"| W1["Fresh Dividend Wallet"]
    V -->|"After lock expiry (DOMAIN_WITHDRAW)"| W2["Fresh Exit Wallet"]
```

### Core Contracts (3 contracts, all well under EIP-170 `24,576 B`)

| Contract | Runtime Size | Role |
|---|---:|---|
| [`src/BN254RingVerifier.sol`](src/BN254RingVerifier.sol) | `2,369 B` | Stateless BN254 Event-Oriented LSAG verifier (`0x05`/`0x06`/`0x07` precompiles) |
| [`src/ShieldedCapsuleVault.sol`](src/ShieldedCapsuleVault.sol) | `19,408 B` | Single-pool vault: O(1) epoch queues, dust carry-forward, solo & batch LSAG claims/withdrawals |
| [`src/ShieldedCapsuleFactory.sol`](src/ShieldedCapsuleFactory.sol) | `6,164 B` | Flap `pl-v1` `DirectLaunchVaultFactoryBase` deploying Guardian-upgradeable BeaconProxies |

---

## Explicit Privacy Boundaries

We do not overclaim:

| Public On-Chain | Cryptographically Hidden |
|---|---|
| Depositor address & batch capsule count | Which deposited capsule key belongs to a given claim |
| Fixed denomination (`100,000` tokens/capsule) | Link between a capsule's deposit and its dividend payout wallet |
| Total pool revenue, total capsules, epoch index | Link between dividend claims across different epochs |
| Recipient addresses & optional relayer fee | Link between dividend claims and matured principal withdrawal |

**Operational notes:**
- **Anonymity set grows with adoption**: in a pool of `N` capsules, each claim mixes 1 real capsule with up to 7 random decoys (`m=8`, max `m=16`).
- **Batching trade-off**: claiming 1 capsule per fresh wallet yields maximum unlinkability; batch-claiming 2–10 capsules links those payouts to the same recipient address in exchange for 1-click convenience.
- **Gas linkability**: submitting via a third-party relayer with a signed relayer fee (`<= 10%`) enables `0-BNB` fresh wallets to receive payouts without ever being funded by the depositor wallet.
- **Non-custodial**: losing the `STC1-...` card pack or password permanently forfeits unclaimed dividends and locked principal.

---

## Live BSC Testnet Deployment & On-Chain Proof (Chain ID 97)

Full structured deployment record: [`deployments/bsc-testnet-97.json`](deployments/bsc-testnet-97.json)

| Component | Address |
|---|---|
| `BN254RingVerifier` | [`0x4c4f1e69241749bdF6734c054308968110479CbB`](https://testnet.bscscan.com/address/0x4c4f1e69241749bdF6734c054308968110479CbB) |
| `ShieldedCapsuleFactory` (`pl-v1`) | [`0x312cfDa3DE1431fa8159461c3436Cf7Ac1Dc9B5E`](https://testnet.bscscan.com/address/0x312cfDa3DE1431fa8159461c3436Cf7Ac1Dc9B5E) |
| `ShieldedCapsuleVault` Impl (`v1.1.0`) | [`0x19341301dfE6B10dd4968d5af40C310Af5265245`](https://testnet.bscscan.com/address/0x19341301dfE6B10dd4968d5af40C310Af5265245) |
| `UpgradeableBeacon` | [`0x445f4d538269743586A3b44bcAD782238326818c`](https://testnet.bscscan.com/address/0x445f4d538269743586A3b44bcAD782238326818c) |
| Launched `7777` Tax Token (`STCAP`) | [`0x32458bFD557b9AC217b214880B9C2Ad2CFFa7777`](https://testnet.bscscan.com/address/0x32458bFD557b9AC217b214880B9C2Ad2CFFa7777) |
| Live `ShieldedCapsuleVault` Proxy | [`0x3e20Fcd8AC03879b0BdfBB5Afd535AdCb718D52E`](https://testnet.bscscan.com/address/0x3e20Fcd8AC03879b0BdfBB5Afd535AdCb718D52E) |
| Quote Token (Flap Testnet `USD`) | [`0x190C989D5665a0e404B444b53CAE9AbCfb600157`](https://testnet.bscscan.com/address/0x190C989D5665a0e404B444b53CAE9AbCfb600157) |

### Verified Transactions (V1.1.0)

| Action | Result | BscScan Proof |
|---|---|---|
| Deploy `BN254RingVerifier` | Live | [`0xa2a3ca85...efadd0`](https://testnet.bscscan.com/tx/0xa2a3ca8528fe35237a984ba93cb4ca28903218b7606e21e7ce51e0dcc2efadd0) |
| Deploy `ShieldedCapsuleFactory` | Live (`pl-v1`) | [`0xab24d9b9...d2b40`](https://testnet.bscscan.com/tx/0xab24d9b945e28c34066241ee45962ad02a2c47a5054a28213f6b12ae7d0d2b40) |
| Launch `STCAP` (`7777`) via Flap Portal | Pool Live | [`0x31ff6fa5...273744`](https://testnet.bscscan.com/tx/0x31ff6fa56e5c99dc799aee4775aa7dc7edbd97ae62ce7179e509c3cb4e273744) |
| Trading Tax Sync | `101.6213 USD` | [`0xb446430f...d38dbd`](https://testnet.bscscan.com/tx/0xb446430fb4db2c6c9c55a7d1234e741eb855ba499bead378d48585f8bcd38dbd) |
| Batch Deposit 10 Capsules | `1,000,000 STCAP` | [`0x5ed1119d...b64573`](https://testnet.bscscan.com/tx/0x5ed1119dddb01e6535fc7f19e3546bb5be9ace35b61076059194b0c142b64573) |
| Solo 1-Capsule Anonymous Claim | `10.1621 USD` | [`0x0c08e6db...81aa`](https://testnet.bscscan.com/tx/0x0c08e6dbb86f115d3f0cc9fb674a3c9cf368bdbf32b9c0fea6e0e6af284581aa) |
| Batch 4-Capsule Claim (1 tx) | `40.6485 USD` | [`0x09ef15bf...f58`](https://testnet.bscscan.com/tx/0x09ef15bf9f92e15107a5e5c265dbd877b674b28e02553f171c612e28bab98f58) |
| Batch 2-Capsule Claim (1 tx) | `20.3242 USD` | [`0x6822c1b0...67b4`](https://testnet.bscscan.com/tx/0x6822c1b0ab04f4a7a1e424ae9c862c28cdea9e81aecab4add65a385c7c5967b4) |
| Batch 3-Capsule Claim (1 tx) | `30.4864 USD` | [`0xa4276447...1feb9`](https://testnet.bscscan.com/tx/0xa4276447893572c3b9012ab58d6541f4e659fca871d147cec72ba85206d1feb9) |
| Prior V1.0.0 Principal Withdrawal | `100,000 STCAP` | [`0x31676afc...f625f`](https://testnet.bscscan.com/tx/0x31676afc6629bf296c0c2deb5e19781621ac5262d0c5bf510706f2cc3daf625f) |

**Accounting conservation check (V1.1.0 on-chain):**
`101621354755140455650` (paid) + `8` (carry-forward dust) = `101621354755140455658` (received) — exact wei parity.

---

## Official Flap UI Package & Demo Video

- **Official Flap 4-file source package**: [`ui/shielded-time-capsule.zip`](ui/shielded-time-capsule.zip) (`38,083 B`, format v6, `@flapsdk/vault-runtime@0.1.56`, SHA-256 `b23a60deb0edb488e445e37996927110adb834578242991a67d1087062b76145`)
  - `vault:check`: **`0 blocking / 0 warning / 0 info`** (`package-ready`)
  - `vault:e2e --chain 97`: **`12/12` pass** across PC, iPad, and Mobile
  - `vault:verify-package`: **PASS**
- **Pitch Video (70s, 1280×720 HD, EN Voiceover + Bilingual EN/ZH Subtitles)**: [`docs/Shielded_Time_Capsule_Pitch.mp4`](docs/Shielded_Time_Capsule_Pitch.mp4) (`5.23 MB`)

---

## Reproduce Locally

```bash
# 1. Build contracts & check EIP-170 runtime sizes
forge build --sizes

# 2. Run all 17 unit & fuzz tests (includes cross-language TS <-> Solidity BN254 LSAG vectors)
forge test --no-match-path "test/*.fork.t.sol" -vv

# 3. Run live BSC Testnet Flap Pool Launch fork tests (2/2)
BSC_TESTNET_RPC_URL="https://bsc-testnet-rpc.publicnode.com" \
  forge test --match-path test/ShieldedCapsule.BSCTest.fork.t.sol -vv
```

Gas benchmarks (`BN254RingVerifier.verifyRingSignature`):
- `m=1`: `35,292 gas` | `m=4`: `123,205 gas` | `m=8`: `240,520 gas` | `m=16`: `475,480 gas`
