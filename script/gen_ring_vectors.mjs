/**
 * Cross-language BN254 Event-Oriented LSAG test vector generator.
 * Executes the EXACT `ui/prover.ts` module (using Node's native TS stripping
 * and `viem` from the local Flap UI workspace) and writes `test/vectors/ring_vectors.json`.
 */

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const projectRoot = path.resolve(__dirname, "..");
const viemEntry = "C:/Users/Administrator/Downloads/flap-vault-ui-build/node_modules/viem/_esm/index.js";

// Load exact ui/prover.ts with `from "viem"` mapped to local viem ESM entry.
const proverSrc = fs.readFileSync(path.join(projectRoot, "ui", "prover.ts"), "utf8");
const patchedPath = path.join(projectRoot, "script", ".prover.tmp.ts");
const patchedSrc = proverSrc.replace('from "viem"', `from "${pathToFileURL(viemEntry).href}"`);
fs.writeFileSync(patchedPath, patchedSrc, "utf8");

let prover;
try {
  prover = await import(`${pathToFileURL(patchedPath).href}?t=${Date.now()}`);
} finally {
  fs.rmSync(patchedPath, { force: true });
}

const {
  DOMAIN_CLAIM_V1,
  DOMAIN_WITHDRAW_V1,
  BN254_Q,
  computeClaimSeed,
  computeWithdrawSeed,
  computeMsgHash,
  deriveCapsuleKeys,
  hashToCurve,
  signEpochLSAG,
  verifyEpochLSAG,
  encryptCardPack,
  decryptCardPack,
  randomMasterSeedHex,
} = prover;

const chainId = 97n;
const vault = "0x1111111111111111111111111111111111111111";
const recipient1 = "0x2222222222222222222222222222222222222222";
const recipient2 = "0x3333333333333333333333333333333333333333";
const relayer = "0x4444444444444444444444444444444444444444";
const zeroAddr = "0x0000000000000000000000000000000000000000";

const masterSeed = "0xdeadbeef0123456789abcdef0123456789abcdef0123456789abcdef01234567";
const keys = deriveCapsuleKeys(masterSeed, 0, 16);

function makeVector({ name, domain, epoch, ringSize, signerIndex, recipientAddr, relayerAddr, relayerFee, detTag }) {
  const seed =
    domain === DOMAIN_CLAIM_V1 ? computeClaimSeed(chainId, vault, epoch) : computeWithdrawSeed(chainId, vault);
  const hPoint = hashToCurve(seed);
  const msgHash = computeMsgHash(domain, chainId, vault, domain === DOMAIN_CLAIM_V1 ? epoch : 0, recipientAddr, relayerAddr, relayerFee);
  const ring = keys.slice(0, ringSize).map((k) => k.pubkey);
  const sk = keys[signerIndex].sk;
  const detSeed = "0x" + Buffer.from(detTag.padEnd(32, "0").slice(0, 32)).toString("hex");
  const sig = signEpochLSAG(msgHash, hPoint, ring, signerIndex, sk, detSeed);

  if (!verifyEpochLSAG(msgHash, hPoint, ring, sig)) {
    throw new Error(`TS self-verification failed for vector ${name}`);
  }

  return {
    name,
    seed,
    domain,
    epoch,
    ringSize,
    signerIndex,
    recipient: recipientAddr,
    relayer: relayerAddr,
    relayerFee: relayerFee.toString(),
    msgHash,
    hPoint: [hPoint[0].toString(), hPoint[1].toString()],
    keyImage: [sig.keyImage[0].toString(), sig.keyImage[1].toString()],
    ring: ring.map(([x, y]) => [x.toString(), y.toString()]),
    c0: sig.c0.toString(),
    s: sig.s.map((v) => v.toString()),
  };
}

const t0 = performance.now();
const vectors = [
  makeVector({
    name: "claim_m1_solo",
    domain: DOMAIN_CLAIM_V1,
    epoch: 1,
    ringSize: 1,
    signerIndex: 0,
    recipientAddr: recipient1,
    relayerAddr: zeroAddr,
    relayerFee: 0n,
    detTag: "vec_claim_m1_solo",
  }),
  makeVector({
    name: "claim_m4_idx2",
    domain: DOMAIN_CLAIM_V1,
    epoch: 1,
    ringSize: 4,
    signerIndex: 2,
    recipientAddr: recipient1,
    relayerAddr: zeroAddr,
    relayerFee: 0n,
    detTag: "vec_claim_m4_idx2",
  }),
  makeVector({
    name: "claim_m8_relayer_idx5",
    domain: DOMAIN_CLAIM_V1,
    epoch: 2,
    ringSize: 8,
    signerIndex: 5,
    recipientAddr: recipient2,
    relayerAddr: relayer,
    relayerFee: 1000000000000000n,
    detTag: "vec_claim_m8_relayer_idx5",
  }),
  makeVector({
    name: "claim_m16_idx11",
    domain: DOMAIN_CLAIM_V1,
    epoch: 3,
    ringSize: 16,
    signerIndex: 11,
    recipientAddr: recipient1,
    relayerAddr: relayer,
    relayerFee: 500000000000000n,
    detTag: "vec_claim_m16_idx11",
  }),
  makeVector({
    name: "withdraw_m8_idx5",
    domain: DOMAIN_WITHDRAW_V1,
    epoch: 0,
    ringSize: 8,
    signerIndex: 5,
    recipientAddr: recipient2,
    relayerAddr: zeroAddr,
    relayerFee: 0n,
    detTag: "vec_withdraw_m8_idx5",
  }),
];
const elapsedMs = (performance.now() - t0).toFixed(1);

// Verify unlinkability property: same signer key across different epochs yields DIFFERENT keyImages.
if (vectors[2].keyImage[0] === vectors[4].keyImage[0]) {
  throw new Error("Domain separation broken: claim and withdraw share keyImage!");
}

// Also smoke-test same signer claiming same epoch produces IDENTICAL keyImage (double-spend protection).
const dupSig = makeVector({
  name: "claim_m4_idx2_dup",
  domain: DOMAIN_CLAIM_V1,
  epoch: 1,
  ringSize: 4,
  signerIndex: 2,
  recipientAddr: recipient2,
  relayerAddr: zeroAddr,
  relayerFee: 0n,
  detTag: "vec_claim_m4_idx2_dup",
});
if (dupSig.keyImage[0] !== vectors[1].keyImage[0] || dupSig.keyImage[1] !== vectors[1].keyImage[1]) {
  throw new Error("Same signer + same epoch must yield identical keyImage!");
}

// Smoke-test tampered msgHash fails TS verification.
const badVerify = verifyEpochLSAG(
  vectors[2].msgHash.replace(/.$/, (c) => (c === "0" ? "1" : "0")),
  [BigInt(vectors[2].hPoint[0]), BigInt(vectors[2].hPoint[1])],
  vectors[2].ring.map(([x, y]) => [BigInt(x), BigInt(y)]),
  {
    keyImage: [BigInt(vectors[2].keyImage[0]), BigInt(vectors[2].keyImage[1])],
    c0: BigInt(vectors[2].c0),
    s: vectors[2].s.map(BigInt),
  },
);
if (badVerify) throw new Error("Tampered msgHash must fail verification!");

// Smoke-test native Web Crypto encrypted card pack roundtrip.
const packPayload = {
  v: 1,
  chainId: 97,
  vault,
  masterSeed: randomMasterSeedHex(),
  nextIndex: 10,
};
const encrypted = await encryptCardPack(packPayload, "test-pass-1234");
const decrypted = await decryptCardPack(encrypted, "test-pass-1234");
if (decrypted.masterSeed !== packPayload.masterSeed || decrypted.nextIndex !== 10) {
  throw new Error("Encrypted card pack roundtrip mismatch!");
}

// Write output JSON
const outDir = path.join(projectRoot, "test", "vectors");
fs.mkdirSync(outDir, { recursive: true });
const outPath = path.join(outDir, "ring_vectors.json");
fs.writeFileSync(
  outPath,
  JSON.stringify(
    {
      chainId: Number(chainId),
      vault,
      bn254Q: BN254_Q.toString(),
      elapsedMs,
      vectors,
      dupCheck: {
        first: vectors[1].keyImage,
        second: dupSig.keyImage,
      },
      cardPackLength: encrypted.length,
    },
    null,
    2,
  ),
  "utf8",
);

console.log(`OK: Generated ${vectors.length} cross-language vectors in ${elapsedMs}ms -> ${outPath}`);
console.log(`OK: Encrypted card pack length: ${encrypted.length} chars (prefix: ${encrypted.slice(0, 12)}...)`);
console.log(`OK: Claim vs Withdraw domain separation & double-spend keyImage match verified.`);
