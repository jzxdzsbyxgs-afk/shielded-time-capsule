# HackQuest & X (Twitter) 交卷复制包 — Shielded Time Capsule V1.1

> 截止时间：**`2027-01-16 07:59`（北京时间）** / `2027-01-15 23:59 UTC`  
> 赛道：**BNB Chain Privacy Hackathon — Flap Track（Privacy-Powered Token Launches）**

---

## 一、最后 3 步交卷清单（只需 ~5 分钟）

1. **上传 GitHub 公开仓库**
   - 在 GitHub 新建一个 **Public** 仓库（例如 `shielded-time-capsule`）。
   - 上传 `C:\Users\Administrator\Downloads\Shielded-DCVT-Hackathon\` 下的代码与文档（已配好 `.gitignore`，不会带上缓存或密钥），拿到公开仓库链接。
2. **上传官方 Flap UI 包换取 Workbench 预览链接**（冲第一杀手锏！）
   - 把 [`ui/shielded-time-capsule.zip`](../ui/shielded-time-capsule.zip)（**`38,083 B`**，SHA-256: `b23a60deb0edb488e445e37996927110adb834578242991a67d1087062b76145`）提交到 Flap Artifact Workbench / 黑客松官方提交通道，拿到官方预览 URL。
   - 该包已通过 `vault:check`（`0 blocking / 0 warning / 0 info`）、`vault:e2e --chain 97`（`12/12`）与 `vault:verify-package`。
3. **发推文 ＋ 上传演示视频 ＋ 填 HackQuest 表单**
   - 发布下面的 X (Twitter) 帖子（强烈建议直接附上成品视频 [`docs/Shielded_Time_Capsule_Pitch.mp4`](Shielded_Time_Capsule_Pitch.mp4)，仅 `5.23 MB`、70 秒）。
   - 在 HackQuest 提交页面填好下方英文文案＋4 条必填链接：
     1. GitHub Public Repo URL
     2. Flap Workbench Preview URL
     3. X (Twitter) Post URL
     4. Demo Video（上传 `Shielded_Time_Capsule_Pitch.mp4` 或填 YouTube/X 视频链接）

---

## 二、X (Twitter) 宣发帖文案（直接复制）

### 英文主帖（推荐）
```text
Introducing Shielded Time Capsule V1.1 — a privacy-native, single-pool tax vault built directly on @flapdotsh Pool Launch (pl-v1) for the @BNBCHAIN Privacy Hackathon.

Why it's different:
• Uniform 100k capsules share ONE pool — zero odd-balance fingerprinting
• Pure TS BigInt + native EVM BN254 LSAG ring proofs (0 WASM, 0 servers)
• Dual mode: Solo max-privacy claims to 0-BNB fresh wallets OR 1-click batch claims (up to 10 capsules)
• Separate CLAIM & WITHDRAW domains prevent cross-epoch linking
• Verified Flap 4-file UI package: 0 blocking / 0 warning, 12/12 E2E

Live on BSC Testnet (97):
Vault: 0x3e20Fcd8AC03879b0BdfBB5Afd535AdCb718D52E
Token: 0x32458bFD557b9AC217b214880B9C2Ad2CFFa7777

Repo: <PASTE_GITHUB_URL>
#BNBChain #Privacy #Flap
```

### 中文补充（可发在评论区）
```text
我们为 BNB Chain Privacy Hackathon（Flap 赛道）打造了《隐私时间胶囊 V1.1》：
1. 固定 10 万枚面额、唯一大池共混，消除尾数金额指纹
2. 纯前端 BigInt + BN254 原生预编译环签名，零 WASM、零外部服务器
3. 支持“单颗极致隐私领到全新空钱包”和“勾选最多 10 颗一键批量领”双模式
4. 17/17 单元与模糊测试 + 2/2 测试网分叉 + Flap 官方 UI 0 阻塞/12/12 E2E 全绿，已在 BSC 测试网真链跑通！
```

---

## 三、HackQuest 提交表单逐栏文案（英文直接粘贴）

- **Project Name**: `Shielded Time Capsule`
- **One-Line Tagline**: `Single-pool, fixed-denomination privacy tax vault for Flap Pool Launch (pl-v1) using pure on-chain BN254 LSAG ring signatures — zero WASM, zero servers.`
- **Track**: `Flap — Privacy-Powered Token Launches`
- **Chain**: `BNB Smart Chain Testnet (Chain ID 97)`
- **Problem**:
  Traditional on-chain staking and tax-dividend vaults leak depositor wallets, odd token balances, and deterministic links between stakes, recurring dividend claims, and exit wallets. While pre-launch commit-reveal auctions only hide bids until reveal, token holders need lasting post-launch privacy for rewards and principal redemptions.
- **Solution**:
  Shielded Time Capsule V1.1 plugs directly into Flap Pool Launch (`pl-v1`, Direct Launch) with 3 minimal contracts (`BN254RingVerifier`, `ShieldedCapsuleFactory`, `ShieldedCapsuleVault`) and a verified Flap 4-file UI package. Users deposit 1..50 identical 100,000-token capsules into one shared anonymity pool, keep locally encrypted `STC1-...` AES-256-GCM card packs, and claim epoch dividends or matured principal using BN254 Event-Oriented LSAG ring signatures verified by EVM native precompiles (`0x05`/`0x06`/`0x07`). Separate cryptographic domains isolate dividends from principal withdrawals, and users can choose solo max-privacy claims (supporting 0-BNB fresh wallets via signed gasless relayers) or 1-click batch claims/withdrawals (up to 10 capsules per tx).
- **Privacy Boundaries**:
  Public: deposit wallet address, fixed ticket amount, pool totals, payout destination addresses.
  Hidden: which deposited capsule key maps to any dividend claim or principal withdrawal, cross-epoch linkage, and claim-to-withdrawal linkage.
- **Live BSC Testnet Contracts (Chain ID 97)**:
  - `BN254RingVerifier`: `0x4c4f1e69241749bdF6734c054308968110479CbB`
  - `ShieldedCapsuleFactory` (`pl-v1`): `0x312cfDa3DE1431fa8159461c3436Cf7Ac1Dc9B5E`
  - `ShieldedCapsuleVault` Impl (`v1.1.0`): `0x19341301dfE6B10dd4968d5af40C310Af5265245`
  - `UpgradeableBeacon`: `0x445f4d538269743586A3b44bcAD782238326818c`
  - `STCAP` Demo Token (`7777`): `0x32458bFD557b9AC217b214880B9C2Ad2CFFa7777`
  - `ShieldedCapsuleVault` Proxy: `0x3e20Fcd8AC03879b0BdfBB5Afd535AdCb718D52E`
- **Live On-Chain Proof Links (BscScan Testnet)**:
  - Launch `STCAP` (`7777`): `https://testnet.bscscan.com/tx/0x31ff6fa56e5c99dc799aee4775aa7dc7edbd97ae62ce7179e509c3cb4e273744`
  - Trading Tax Sync (`101.6213 USD`): `https://testnet.bscscan.com/tx/0xb446430fb4db2c6c9c55a7d1234e741eb855ba499bead378d48585f8bcd38dbd`
  - Batch Deposit 10 Capsules: `https://testnet.bscscan.com/tx/0x5ed1119dddb01e6535fc7f19e3546bb5be9ace35b61076059194b0c142b64573`
  - Solo 1-Capsule Claim (`10.1621 USD`): `https://testnet.bscscan.com/tx/0x0c08e6dbb86f115d3f0cc9fb674a3c9cf368bdbf32b9c0fea6e0e6af284581aa`
  - Batch 4-Capsule Claim (`40.6485 USD`): `https://testnet.bscscan.com/tx/0x09ef15bf9f92e15107a5e5c265dbd877b674b28e02553f171c612e28bab98f58`
  - Batch 2-Capsule Claim (`20.3242 USD`): `https://testnet.bscscan.com/tx/0x6822c1b0ab04f4a7a1e424ae9c862c28cdea9e81aecab4add65a385c7c5967b4`
  - Batch 3-Capsule Claim (`30.4864 USD`): `https://testnet.bscscan.com/tx/0xa4276447893572c3b9012ab58d6541f4e659fca871d147cec72ba85206d1feb9`
  - Prior V1.0.0 Principal Withdrawal (`100,000 STCAP`): `https://testnet.bscscan.com/tx/0x31676afc6629bf296c0c2deb5e19781621ac5262d0c5bf510706f2cc3daf625f`
- **Verification Summary**:
  - `17/17` Foundry unit & fuzz tests (256-run dust conservation, cross-language TS↔Solidity BN254 LSAG, batch claim/withdraw & intra-batch duplicate key image rejection)
  - `2/2` live BSC Testnet Flap Pool Launch fork E2E tests
  - Flap UI Workbench check: `0 blocking / 0 warning / 0 info`, `12/12` PC/iPad/H5 E2E pass
  - Verified source package: `ui/shielded-time-capsule.zip` (`38,083 B`, SHA-256 `b23a60deb0edb488e445e37996927110adb834578242991a67d1087062b76145`)
