/**
 * Shielded Time Capsule V1 — Pure TypeScript BigInt BN254 Event-Oriented LSAG Prover
 *
 * Designed for 100% compatibility with Flap's official 4-file Vault UI template:
 *   - Uses ONLY `viem` (keccak256, encodeAbiParameters, encodePacked) and native BigInt + Web Crypto.
 *   - Zero WASM, zero zkey, zero worker, zero third-party crypto npm packages.
 *   - Uses bare `crypto.getRandomValues` / `crypto.subtle` (no `window.` / `globalThis.` prefix).
 *   - Byte-exact match with `src/BN254RingVerifier.sol` (EVM precompiles 0x05/0x06/0x07).
 */

import { encodeAbiParameters, encodePacked, keccak256, type Hex } from "viem";

export const BN254_P = 0x30644e72e131a029b85045b68181585d97816a916871ca8d3c208c16d87cfd47n;
export const BN254_Q = 0x30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001n;
export const BN254_SQRT_EXP = 0x0c19139cb84c680a6e14116da060561765e05aa45a1c72a34f082305b61f3f52n;

export const BN254_G: AffinePoint = [1n, 2n];

export const DOMAIN_CLAIM_V1 = keccak256(encodePacked(["string"], ["SHIELDED_CAPSULE_CLAIM_V1"]));
export const DOMAIN_WITHDRAW_V1 = keccak256(encodePacked(["string"], ["SHIELDED_CAPSULE_WITHDRAW_V1"]));

export type AffinePoint = readonly [x: bigint, y: bigint];
type JacobianPoint = readonly [X: bigint, Y: bigint, Z: bigint];

const JACOBIAN_INF: JacobianPoint = [0n, 1n, 0n];

export function modP(a: bigint): bigint {
  const r = a % BN254_P;
  return r >= 0n ? r : r + BN254_P;
}

export function modQ(a: bigint): bigint {
  const r = a % BN254_Q;
  return r >= 0n ? r : r + BN254_Q;
}

export function modPow(base: bigint, exp: bigint, mod: bigint): bigint {
  let result = 1n;
  let b = ((base % mod) + mod) % mod;
  let e = exp;
  while (e > 0n) {
    if ((e & 1n) === 1n) result = (result * b) % mod;
    e >>= 1n;
    b = (b * b) % mod;
  }
  return result;
}

export function modInv(a: bigint, mod: bigint): bigint {
  const x = ((a % mod) + mod) % mod;
  if (x === 0n) throw new Error("BN254: division by zero");
  return modPow(x, mod - 2n, mod);
}

export function isValidPoint(pt: AffinePoint): boolean {
  const [x, y] = pt;
  if (x === 0n && y === 0n) return false;
  if (x < 0n || y < 0n || x >= BN254_P || y >= BN254_P) return false;
  const lhs = modP(y * y);
  const rhs = modP(x * x * x + 3n);
  return lhs === rhs;
}

function toJacobian(pt: AffinePoint): JacobianPoint {
  if (pt[0] === 0n && pt[1] === 0n) return JACOBIAN_INF;
  return [pt[0], pt[1], 1n];
}

function toAffine(jp: JacobianPoint): AffinePoint {
  const [X, Y, Z] = jp;
  if (Z === 0n) return [0n, 0n];
  const zInv = modInv(Z, BN254_P);
  const zInv2 = modP(zInv * zInv);
  const zInv3 = modP(zInv2 * zInv);
  return [modP(X * zInv2), modP(Y * zInv3)];
}

function jacobianDouble(jp: JacobianPoint): JacobianPoint {
  const [X1, Y1, Z1] = jp;
  if (Z1 === 0n || Y1 === 0n) return JACOBIAN_INF;
  const A = modP(Y1 * Y1);
  const B = modP(4n * X1 * A);
  const C = modP(8n * A * A);
  const X1sq = modP(X1 * X1);
  const D = modP(3n * X1sq); // a = 0 on BN254
  const X3 = modP(D * D - 2n * B);
  const Y3 = modP(D * (B - X3) - C);
  const Z3 = modP(2n * Y1 * Z1);
  return [X3, Y3, Z3];
}

function jacobianAdd(p1: JacobianPoint, p2: JacobianPoint): JacobianPoint {
  const [X1, Y1, Z1] = p1;
  const [X2, Y2, Z2] = p2;
  if (Z1 === 0n) return p2;
  if (Z2 === 0n) return p1;

  const Z1Z1 = modP(Z1 * Z1);
  const Z2Z2 = modP(Z2 * Z2);
  const U1 = modP(X1 * Z2Z2);
  const U2 = modP(X2 * Z1Z1);
  const S1 = modP(Y1 * Z2 * Z2Z2);
  const S2 = modP(Y2 * Z1 * Z1Z1);

  if (U1 === U2) {
    if (S1 !== S2) return JACOBIAN_INF;
    return jacobianDouble(p1);
  }

  const H = modP(U2 - U1);
  const I = modP(4n * H * H);
  const J = modP(H * I);
  const r = modP(2n * (S2 - S1));
  const V = modP(U1 * I);

  const X3 = modP(r * r - J - 2n * V);
  const Y3 = modP(r * (V - X3) - 2n * S1 * J);
  const Z3 = modP(((Z1 + Z2) * (Z1 + Z2) - Z1Z1 - Z2Z2) * H);
  return [X3, Y3, Z3];
}

export function ecAdd(p1: AffinePoint, p2: AffinePoint): AffinePoint {
  return toAffine(jacobianAdd(toJacobian(p1), toJacobian(p2)));
}

export function ecMul(pt: AffinePoint, scalar: bigint): AffinePoint {
  let k = modQ(scalar);
  if (k === 0n || (pt[0] === 0n && pt[1] === 0n)) return [0n, 0n];
  let acc: JacobianPoint = JACOBIAN_INF;
  let addend: JacobianPoint = toJacobian(pt);
  while (k > 0n) {
    if ((k & 1n) === 1n) acc = jacobianAdd(acc, addend);
    addend = jacobianDouble(addend);
    k >>= 1n;
  }
  return toAffine(acc);
}

/** Deterministic try-and-increment hash-to-curve matching BN254RingVerifier.hashToCurve. */
export function hashToCurve(seed: Hex): AffinePoint {
  for (let counter = 0n; counter < 256n; counter++) {
    const h = keccak256(encodePacked(["bytes32", "uint256"], [seed, counter]));
    const x = BigInt(h) % BN254_P;
    const rhs = modP(x * x * x + 3n);
    let y = modPow(rhs, BN254_SQRT_EXP, BN254_P);
    if (modP(y * y) === rhs && (x !== 0n || y !== 0n)) {
      if ((y & 1n) === 1n) y = BN254_P - y;
      return [x, y];
    }
  }
  throw new Error("BN254: hashToCurve failed");
}

export function computeClaimSeed(chainId: bigint, vault: Hex, epoch: number): Hex {
  return keccak256(
    encodeAbiParameters(
      [{ type: "bytes32" }, { type: "uint256" }, { type: "address" }, { type: "uint32" }],
      [DOMAIN_CLAIM_V1, chainId, vault, epoch],
    ),
  );
}

export function computeWithdrawSeed(chainId: bigint, vault: Hex): Hex {
  return keccak256(
    encodeAbiParameters(
      [{ type: "bytes32" }, { type: "uint256" }, { type: "address" }],
      [DOMAIN_WITHDRAW_V1, chainId, vault],
    ),
  );
}

export function computeMsgHash(
  domain: Hex,
  chainId: bigint,
  vault: Hex,
  epochOrZero: number,
  recipient: Hex,
  relayer: Hex,
  relayerFee: bigint,
): Hex {
  return keccak256(
    encodeAbiParameters(
      [
        { type: "bytes32" },
        { type: "uint256" },
        { type: "address" },
        { type: "uint32" },
        { type: "address" },
        { type: "address" },
        { type: "uint256" },
      ],
      [domain, chainId, vault, epochOrZero, recipient, relayer, relayerFee],
    ),
  );
}

export function computeRingHash(
  msgHash: Hex,
  hPoint: AffinePoint,
  keyImage: AffinePoint,
  ring: readonly AffinePoint[],
): Hex {
  const flatCoords: bigint[] = [];
  for (const [px, py] of ring) {
    flatCoords.push(px, py);
  }
  const ringPubkeysHash = keccak256(
    encodePacked(flatCoords.map(() => "uint256" as const), flatCoords),
  );
  return keccak256(
    encodePacked(
      ["bytes32", "uint256", "uint256", "uint256", "uint256", "bytes32"],
      [msgHash, hPoint[0], hPoint[1], keyImage[0], keyImage[1], ringPubkeysHash],
    ),
  );
}

function randomScalar(): bigint {
  const buf = new Uint8Array(32);
  crypto.getRandomValues(buf);
  let v = 0n;
  for (const b of buf) v = (v << 8n) | BigInt(b);
  const s = v % (BN254_Q - 1n);
  return s + 1n;
}

export function randomMasterSeedHex(): Hex {
  const buf = new Uint8Array(32);
  crypto.getRandomValues(buf);
  return (`0x${Array.from(buf, (b) => b.toString(16).padStart(2, "0")).join("")}`) as Hex;
}

export interface DerivedCapsuleKey {
  index: number;
  sk: bigint;
  pubkey: AffinePoint;
}

export function deriveCapsuleKeys(masterSeed: Hex, startIndex: number, count: number): DerivedCapsuleKey[] {
  const out: DerivedCapsuleKey[] = [];
  for (let i = 0; i < count; i++) {
    const idx = startIndex + i;
    const h = keccak256(
      encodePacked(["string", "bytes32", "uint256"], ["SHIELDED_CAPSULE_KEY_V1", masterSeed, BigInt(idx)]),
    );
    const sk = (BigInt(h) % (BN254_Q - 1n)) + 1n;
    const pubkey = ecMul(BN254_G, sk);
    out.push({ index: idx, sk, pubkey });
  }
  return out;
}

export interface RingSignature {
  keyImage: AffinePoint;
  c0: bigint;
  s: bigint[];
}

export function signEpochLSAG(
  msgHash: Hex,
  hPoint: AffinePoint,
  ring: readonly AffinePoint[],
  signerIndex: number,
  sk: bigint,
  deterministicSeed?: Hex,
): RingSignature {
  const m = ring.length;
  if (m === 0) throw new Error("LSAG: empty ring");
  if (signerIndex < 0 || signerIndex >= m) throw new Error("LSAG: invalid signerIndex");
  if (!isValidPoint(hPoint)) throw new Error("LSAG: invalid H point");
  for (const p of ring) {
    if (!isValidPoint(p)) throw new Error("LSAG: invalid ring member");
  }

  const keyImage = ecMul(hPoint, sk);
  if (!isValidPoint(keyImage)) throw new Error("LSAG: invalid key image");

  const ringHash = computeRingHash(msgHash, hPoint, keyImage, ring);

  const detScalar = (tag: string, idx: number): bigint => {
    if (!deterministicSeed) return randomScalar();
    const h = keccak256(encodePacked(["string", "bytes32", "uint256"], [tag, deterministicSeed, BigInt(idx)]));
    return (BigInt(h) % (BN254_Q - 1n)) + 1n;
  };

  const alpha = detScalar("LSAG_ALPHA", signerIndex);
  const L0 = ecMul(BN254_G, alpha);
  const R0 = ecMul(hPoint, alpha);

  const c: bigint[] = new Array(m).fill(0n);
  const s: bigint[] = new Array(m).fill(0n);

  const nextIdx = (i: number) => (i + 1) % m;
  let idx = nextIdx(signerIndex);
  c[idx] =
    BigInt(
      keccak256(
        encodePacked(["bytes32", "uint256", "uint256", "uint256", "uint256"], [ringHash, L0[0], L0[1], R0[0], R0[1]]),
      ),
    ) % BN254_Q;

  for (let step = 0; step < m - 1; step++) {
    const sj = detScalar("LSAG_S", idx);
    s[idx] = sj;
    const L = ecAdd(ecMul(BN254_G, sj), ecMul(ring[idx], c[idx]));
    const R = ecAdd(ecMul(hPoint, sj), ecMul(keyImage, c[idx]));
    const ni = nextIdx(idx);
    c[ni] =
      BigInt(
        keccak256(
          encodePacked(["bytes32", "uint256", "uint256", "uint256", "uint256"], [ringHash, L[0], L[1], R[0], R[1]]),
        ),
      ) % BN254_Q;
    idx = ni;
  }

  s[signerIndex] = modQ(alpha - c[signerIndex] * sk);
  return { keyImage, c0: c[0], s };
}

export function verifyEpochLSAG(
  msgHash: Hex,
  hPoint: AffinePoint,
  ring: readonly AffinePoint[],
  sig: RingSignature,
): boolean {
  const m = ring.length;
  if (m === 0 || sig.s.length !== m || sig.c0 < 0n || sig.c0 >= BN254_Q) return false;
  if (!isValidPoint(hPoint) || !isValidPoint(sig.keyImage)) return false;
  for (const p of ring) {
    if (!isValidPoint(p)) return false;
  }
  const ringHash = computeRingHash(msgHash, hPoint, sig.keyImage, ring);
  let c = sig.c0;
  for (let j = 0; j < m; j++) {
    const sj = sig.s[j];
    if (sj < 0n || sj >= BN254_Q) return false;
    const L = ecAdd(ecMul(BN254_G, sj), ecMul(ring[j], c));
    const R = ecAdd(ecMul(hPoint, sj), ecMul(sig.keyImage, c));
    c =
      BigInt(
        keccak256(
          encodePacked(["bytes32", "uint256", "uint256", "uint256", "uint256"], [ringHash, L[0], L[1], R[0], R[1]]),
        ),
      ) % BN254_Q;
  }
  return c === sig.c0;
}

// ── Encrypted Privacy Card Pack (STC1-<base64>) via native Web Crypto ──────

export interface CardPackPayload {
  v: 1;
  chainId: number;
  vault: Hex;
  masterSeed: Hex;
  nextIndex: number;
  note?: string;
}

function bytesToBase64(bytes: Uint8Array): string {
  let bin = "";
  for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
  return btoa(bin);
}

function base64ToBytes(b64: string): Uint8Array {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

async function deriveAesKey(password: string, salt: Uint8Array): Promise<CryptoKey> {
  const enc = new TextEncoder();
  const baseKey = await crypto.subtle.importKey("raw", enc.encode(password), "PBKDF2", false, ["deriveKey"]);
  return crypto.subtle.deriveKey(
    { name: "PBKDF2", salt, iterations: 100_000, hash: "SHA-256" },
    baseKey,
    { name: "AES-GCM", length: 256 },
    false,
    ["encrypt", "decrypt"],
  );
}

export async function encryptCardPack(payload: CardPackPayload, password: string): Promise<string> {
  if (!password || password.length < 4) throw new Error("Password must be at least 4 characters");
  const salt = new Uint8Array(16);
  const iv = new Uint8Array(12);
  crypto.getRandomValues(salt);
  crypto.getRandomValues(iv);
  const key = await deriveAesKey(password, salt);
  const enc = new TextEncoder();
  const ct = new Uint8Array(
    await crypto.subtle.encrypt({ name: "AES-GCM", iv }, key, enc.encode(JSON.stringify(payload))),
  );
  const packed = new Uint8Array(salt.length + iv.length + ct.length);
  packed.set(salt, 0);
  packed.set(iv, salt.length);
  packed.set(ct, salt.length + iv.length);
  return `STC1-${bytesToBase64(packed)}`;
}

export async function decryptCardPack(encoded: string, password: string): Promise<CardPackPayload> {
  const trimmed = encoded.trim();
  if (!trimmed.startsWith("STC1-")) throw new Error("Invalid card pack prefix");
  const raw = base64ToBytes(trimmed.slice(5));
  if (raw.length < 16 + 12 + 16) throw new Error("Card pack payload too short");
  const salt = raw.slice(0, 16);
  const iv = raw.slice(16, 28);
  const ct = raw.slice(28);
  const key = await deriveAesKey(password, salt);
  const pt = await crypto.subtle.decrypt({ name: "AES-GCM", iv }, key, ct);
  const parsed = JSON.parse(new TextDecoder().decode(pt)) as CardPackPayload;
  if (parsed.v !== 1 || !parsed.masterSeed || !parsed.vault) throw new Error("Invalid card pack content");
  return parsed;
}
