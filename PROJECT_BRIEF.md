# 隐私时间胶囊（Shielded Time Capsule V1）

## 1. 项目概览

- **项目名称**：隐私时间胶囊（`Shielded Time Capsule V1`）
- **参赛活动**：BNB Chain Privacy Hackathon — **Flap 赛道（Privacy-Powered Token Launches）**
- **HackQuest 页面**：https://www.hackquest.io/hackathons/BNB-Privacy-Hackathon
- **截止时间**：`2027-01-15 23:59 UTC`（北京时间 `2027-01-16 07:59`）
- **奖金池**：Flap 赛道总计 \$5,000（第 1 名 \$3,000 + 免费 Flap 官方审计 + 主网发射支持；第 2 名 \$1,500；第 3 名 \$500）
- **部署网络**：仅需部署在 **BNB Chain Testnet（Chain ID 97）**，参赛前无需审计
- **底层协议**：**Flap Pool Launch（Direct Launch / `pl-v1`）**，严格遵循官方 `flap-sh/FlapPoolLaunchVaultExample` 规范（`src/flap/` 原样保留、严禁修改）

---

## 2. 核心机制设计（极简单池 · 真隐私闭环）

为最大限度提升匿名集、降低审计面并 100% 适配 Flap 官方 4 文件 UI 模板，V1 聚焦于 **“固定面额隐私存单 + 统一锁期 + 按期匿名领 BNB 分红 + 到期匿名赎回本金”**，砍掉动态分账、自动回购销毁、多档权重与复杂治理。

### 2.1 全场唯一大箱子（最大化匿名集）
- **单一标准面额**：默认 `100,000` 枚代币/颗胶囊（支持单笔批量存入 `1 ~ 10` 颗，前端由主种子派生独立私钥并打包成加密短备份串 `STC1-...`）。
- **统一锁仓期限**：正式默认 `7` 期 × `24 小时` = `7 天`；测试网演示部署支持配置 `3` 期 × `5 分钟` = `15 分钟`。
- **下期起息与按期结算**：第 `e0` 期存入，有效分红期为 `[e0 + 1, e0 + lockEpochs]`（闭区间），彻底防发薪前 1 秒抢跑套利（JIT）。O(1) `pendingAdd` / `pendingSub` 记账，余数滚入下一期防超额支付，历史未领奖励永久保留可补领。
- **防扣税资不抵债**：`deposit` 断言 `balanceAfter - balanceBefore == count * ticketAmount`，严禁 Fee-on-Transfer 扣税缺口。

### 2.2 纯链上 BN254 Event-Oriented LSAG（Epoch-LSAG）+ 0-BNB 中继领奖
- **独立验证合约 `BN254RingVerifier`**：调用 BSC 原生预编译（`0x05` modexp、`0x06` ecAdd、`0x07` ecMul）纯链上验证，不依赖 `.wasm`/`.zkey` 或可信设置。
- **确定性 Hash-to-Curve `H_p`**：按最小 `counter >= 0` 确定性 try-and-increment 计算（`p ≡ 3 (mod 4)`，`y` 取规范偶数）并由合约按期缓存，严禁证明者自选 `counter`。
- **独立域防双花 Nullifier（Key Image）**：
  - 按期领分红：`I_e = sk · H_p("SHIELDED_CAPSULE_CLAIM_V1", chainId, vault, epoch)`（不同期互不关联、同期重复领直接 revert）。
  - 到期赎回本金：`I_w = sk · H_p("SHIELDED_CAPSULE_WITHDRAW_V1", chainId, vault)`（独立域标签，与领奖隔离）。
- **签名强绑定 + 0-BNB 无 Gas 溯源中继**：
  - 环签名消息绑定 `(domain, chainId, vault, epochOrZero, recipient, relayer, relayerFee)`，防 mempool 抢跑篡改地址与手续费。
  - 支持用户直接领或由中继代付 Gas（手续费上限 `10%`），让 **0 BNB 全新空钱包** 直接收分红与本金，彻底切断“老钱包转 Gas 溯源”。
- **冷启动防卡死与重复公钥保护**：
  - `registeredPubkey` 禁止重复登记同一公钥；
  - 环索引严格递增（`1 <= m <= 16`，链上允许 `m = 1` 保证冷启动可退出，前端默认拉满最多 8~16 个掩护并展示隐私健康度提示）。

### 2.3 隐私边界说明
- **公开信息**：存入钱包地址、固定面额、金库总锁仓/总收益/总胶囊数。
- **隐藏信息**：**存入地址 ↔ 各期分红领取地址 ↔ 到期赎回地址** 之间的链上映射关系。
- **非托管原则**：秘密凭证丢失不可找回（无破坏隐私的找回后门）。

---

## 3. 三合约极简架构 + 官方 4 文件 UI

| 模块 | 职责 |
| :--- | :--- |
| `src/BN254RingVerifier.sol` | 独立无状态 BN254 $G_1$ Event-Oriented LSAG 验证合约（预编译 `0x05`/`0x06`/`0x07`） |
| `src/ShieldedCapsuleVault.sol` | Flap Pool Launch `pl-v1` 隐私时间胶囊金库（余额差值收税、O(1) 分期账本、匿名分红/中继、匿名到期赎回） |
| `src/ShieldedCapsuleFactory.sol` | Flap Pool Launch `pl-v1` VaultFactory（`UpgradeableBeacon` 确定性代理部署，Guardian 专属升级） |
| `ui/prover.ts` & 官方 4 文件 UI | 纯 TS `BigInt` 证明器（无 `.wasm`/`.zkey`/违禁包），严格适配 `flap-vault-ui-build` 沙盒并过 `vault:check` / `vault:e2e` / `vault:package` |

---

## 4. 目录与参考资源

- **本项目目录**：`C:\Users\Administrator\Downloads\Shielded-DCVT-Hackathon`
- **Flap Pool Launch 官方规范来源**：`https://github.com/flap-sh/FlapPoolLaunchVaultExample`（`src/flap/` 原样复制，严禁修改）
- **Flap 官方 UI 模板工作区**：`C:\Users\Administrator\Downloads\flap-vault-ui-build`
- **只读历史参考（严禁修改）**：`C:\Users\Administrator\Downloads\DCVT-v02-preaudit-v2`
- **BSC Testnet（Chain ID 97）官方地址**：
  - Pool Launch Portal (Hub)：`0x000042108465206185A077Edc3F3fd2b49060000`
  - Guardian：`0x00004d58290854c5E9880F4b5B1993c6Ad8b0000`
  - WBNB：`0xae13d989daC2f0dEbFf460aC112a837C89BAa7cd`
  - PancakeSwap V2 Router：`0xc9D63ddCB9549578057EAB6A83a543DdFEE2b8c3`

---

## 5. HackQuest 提交清单

1. **GitHub 代码仓库链接**
2. **官方 Flap UI 预览链接**（按官方模板打包后通过公开开发者渠道提交生成 Workbench 预览链接）
3. **介绍产品的 X 推文链接**（具体推文 URL）
4. **60–90 秒视频演示（Video pitch）**
5. **BSC Testnet（Chain ID 97）链上证据**：全部合约地址 + 真实交易哈希（Pool Launch 发币建池、存入胶囊、0-BNB 中继匿名领分红、重复凭证被合约 revert 拦截反例、到期匿名赎回本金）

---

## 6. 协作方式

- 用户（Alan）无编程基础，全程使用通俗简体中文沟通；代码、测试、UI 打包、脚本与文案全部由 AI 推进。
- 不联系上一个项目的私人对接人（Benny），所有官方规范与测试网信息均基于公开文档/仓库及公开开发者渠道。
- 涉及签名/部署一律走本地交互或浏览器钱包，严禁在聊天中索要私钥或助记词。
