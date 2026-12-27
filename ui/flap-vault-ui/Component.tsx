"use client";

import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { encodeAbiParameters, encodePacked, isAddress, keccak256, zeroAddress, type Hex } from "viem";
import { AlertTriangle, CheckCircle2, CheckSquare, Eye, EyeOff, Gift, KeyRound, Lock, RefreshCw, Shield, Square, Unlock } from "lucide-react";
import type { VaultComponentProps } from "@/src/sdk";
import {
  erc20Abi,
  formatTokenAmount,
  handleTxError,
  isActionAvailableForPhase,
  readTaxVaultHostContext,
  useFlapSdk,
} from "@/src/sdk";
import {
  AddressLink,
  Alert,
  Button,
  Card,
  CardContent,
  CardHeader,
  CardTitle,
  CopyButton,
  DataRow,
  Input,
  Metric,
  StatusBadge,
  TxButton,
  type TxButtonState,
} from "@/src/ui";
import { vaultAbi } from "./VaultABI";

// ── Pure BigInt BN254 Event-Oriented LSAG (matches BN254RingVerifier.sol) ────

const BN254_P = 0x30644e72e131a029b85045b68181585d97816a916871ca8d3c208c16d87cfd47n;
const BN254_Q = 0x30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001n;
const BN254_SQRT_EXP = 0x0c19139cb84c680a6e14116da060561765e05aa45a1c72a34f082305b61f3f52n;
const BN254_G: AffinePoint = [1n, 2n];
const DOMAIN_CLAIM_V1 = keccak256(encodePacked(["string"], ["SHIELDED_CAPSULE_CLAIM_V1"]));
const DOMAIN_WITHDRAW_V1 = keccak256(encodePacked(["string"], ["SHIELDED_CAPSULE_WITHDRAW_V1"]));
const MAX_RING_DEFAULT = 8;

type AffinePoint = readonly [x: bigint, y: bigint];
type JacobianPoint = readonly [X: bigint, Y: bigint, Z: bigint];
const JACOBIAN_INF: JacobianPoint = [0n, 1n, 0n];

function modP(a: bigint): bigint {
  const r = a % BN254_P;
  return r >= 0n ? r : r + BN254_P;
}

function modQ(a: bigint): bigint {
  const r = a % BN254_Q;
  return r >= 0n ? r : r + BN254_Q;
}

function modPow(base: bigint, exp: bigint, mod: bigint): bigint {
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

function modInv(a: bigint, mod: bigint): bigint {
  const x = ((a % mod) + mod) % mod;
  if (x === 0n) throw new Error("Division by zero");
  return modPow(x, mod - 2n, mod);
}

function isValidCurvePoint(pt: AffinePoint): boolean {
  const [x, y] = pt;
  if (x === 0n && y === 0n) return false;
  if (x < 0n || y < 0n || x >= BN254_P || y >= BN254_P) return false;
  return modP(y * y) === modP(x * x * x + 3n);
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
  const D = modP(3n * X1sq);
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

function ecAdd(p1: AffinePoint, p2: AffinePoint): AffinePoint {
  return toAffine(jacobianAdd(toJacobian(p1), toJacobian(p2)));
}

function ecMul(pt: AffinePoint, scalar: bigint): AffinePoint {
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

function hashToCurve(seed: Hex): AffinePoint {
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
  throw new Error("hashToCurve failed");
}

function randomScalar(): bigint {
  const buf = new Uint8Array(32);
  crypto.getRandomValues(buf);
  let v = 0n;
  for (const b of buf) v = (v << 8n) | BigInt(b);
  return (v % (BN254_Q - 1n)) + 1n;
}

function randomMasterSeedHex(): Hex {
  const buf = new Uint8Array(32);
  crypto.getRandomValues(buf);
  return `0x${Array.from(buf, (b) => b.toString(16).padStart(2, "0")).join("")}` as Hex;
}

interface DerivedKey {
  index: number;
  sk: bigint;
  pubkey: AffinePoint;
}

function deriveCapsuleKeys(masterSeed: Hex, startIndex: number, count: number): DerivedKey[] {
  const out: DerivedKey[] = [];
  for (let i = 0; i < count; i++) {
    const idx = startIndex + i;
    const h = keccak256(encodePacked(["string", "bytes32", "uint256"], ["SHIELDED_CAPSULE_KEY_V1", masterSeed, BigInt(idx)]));
    const sk = (BigInt(h) % (BN254_Q - 1n)) + 1n;
    out.push({ index: idx, sk, pubkey: ecMul(BN254_G, sk) });
  }
  return out;
}

function computeMsgHash(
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

function signEpochLSAG(msgHash: Hex, hPoint: AffinePoint, ring: readonly AffinePoint[], signerIndex: number, sk: bigint) {
  const m = ring.length;
  const keyImage = ecMul(hPoint, sk);
  const flatCoords: bigint[] = [];
  for (const [px, py] of ring) flatCoords.push(px, py);
  const ringPubkeysHash = keccak256(encodePacked(flatCoords.map(() => "uint256" as const), flatCoords));
  const ringHash = keccak256(
    encodePacked(["bytes32", "uint256", "uint256", "uint256", "uint256", "bytes32"], [msgHash, hPoint[0], hPoint[1], keyImage[0], keyImage[1], ringPubkeysHash]),
  );

  const alpha = randomScalar();
  const L0 = ecMul(BN254_G, alpha);
  const R0 = ecMul(hPoint, alpha);

  const c: bigint[] = new Array(m).fill(0n);
  const s: bigint[] = new Array(m).fill(0n);
  const nextIdx = (i: number) => (i + 1) % m;
  let idx = nextIdx(signerIndex);
  c[idx] = BigInt(keccak256(encodePacked(["bytes32", "uint256", "uint256", "uint256", "uint256"], [ringHash, L0[0], L0[1], R0[0], R0[1]]))) % BN254_Q;

  for (let step = 0; step < m - 1; step++) {
    const sj = randomScalar();
    s[idx] = sj;
    const L = ecAdd(ecMul(BN254_G, sj), ecMul(ring[idx], c[idx]));
    const R = ecAdd(ecMul(hPoint, sj), ecMul(keyImage, c[idx]));
    const ni = nextIdx(idx);
    c[ni] = BigInt(keccak256(encodePacked(["bytes32", "uint256", "uint256", "uint256", "uint256"], [ringHash, L[0], L[1], R[0], R[1]]))) % BN254_Q;
    idx = ni;
  }

  s[signerIndex] = modQ(alpha - c[signerIndex] * sk);
  return { keyImage: [keyImage[0], keyImage[1]] as readonly [bigint, bigint], c0: c[0], s };
}

interface CardPackPayload {
  v: 1;
  chainId: number;
  vault: Hex;
  masterSeed: Hex;
  count: number;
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
    { name: "PBKDF2", salt: new Uint8Array(salt), iterations: 100_000, hash: "SHA-256" },
    baseKey,
    { name: "AES-GCM", length: 256 },
    false,
    ["encrypt", "decrypt"],
  );
}

async function encryptCardPack(payload: CardPackPayload, password: string): Promise<string> {
  const salt = new Uint8Array(16);
  const iv = new Uint8Array(12);
  crypto.getRandomValues(salt);
  crypto.getRandomValues(iv);
  const key = await deriveAesKey(password, salt);
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv }, key, new TextEncoder().encode(JSON.stringify(payload))));
  const packed = new Uint8Array(salt.length + iv.length + ct.length);
  packed.set(salt, 0);
  packed.set(iv, salt.length);
  packed.set(ct, salt.length + iv.length);
  return `STC1-${bytesToBase64(packed)}`;
}

async function decryptCardPack(encoded: string, password: string): Promise<CardPackPayload> {
  const trimmed = encoded.trim();
  if (!trimmed.startsWith("STC1-")) throw new Error("Invalid prefix");
  const raw = base64ToBytes(trimmed.slice(5));
  if (raw.length < 44) throw new Error("Payload too short");
  const salt = raw.slice(0, 16);
  const iv = raw.slice(16, 28);
  const ct = raw.slice(28);
  const key = await deriveAesKey(password, salt);
  const pt = await crypto.subtle.decrypt({ name: "AES-GCM", iv }, key, ct);
  const parsed = JSON.parse(new TextDecoder().decode(pt)) as CardPackPayload;
  if (parsed.v !== 1 || !parsed.masterSeed || !parsed.vault || parsed.count <= 0) throw new Error("Invalid payload");
  return parsed;
}

// ── Visual Concept A: Cyber Obsidian Liquid-Glass Energy Capsule Canvas ──────

const SAT_ANGLES = [0, 1, 2, 3, 4, 5, 6, 7].map((i) => (i * Math.PI * 2) / 8 - Math.PI / 2);
const BUBBLE_SEEDS = [
  { x: -24, phase: 0.0, r: 3.2, speed: 0.9 },
  { x: 10, phase: 0.25, r: 4.5, speed: 0.72 },
  { x: -6, phase: 0.52, r: 2.6, speed: 1.1 },
  { x: 22, phase: 0.74, r: 3.6, speed: 0.84 },
  { x: -16, phase: 0.37, r: 2.4, speed: 1.2 },
  { x: 4, phase: 0.88, r: 3.0, speed: 0.96 },
  { x: 28, phase: 0.14, r: 2.2, speed: 1.05 },
  { x: -28, phase: 0.63, r: 2.8, speed: 0.78 },
];

function drawMiniCapsule(ctx: CanvasRenderingContext2D, x: number, y: number, angle: number, lit: boolean, glowBoost: number) {
  ctx.save();
  ctx.translate(x, y);
  ctx.rotate(angle);

  // Outer glow
  const glowR = lit ? 30 + glowBoost * 10 : 16;
  const glow = ctx.createRadialGradient(0, 0, 2, 0, 0, glowR);
  if (lit) {
    glow.addColorStop(0, "rgba(184, 255, 44, 0.52)");
    glow.addColorStop(0.5, "rgba(16, 185, 129, 0.22)");
    glow.addColorStop(1, "rgba(16, 185, 129, 0)");
  } else {
    glow.addColorStop(0, "rgba(52, 211, 153, 0.14)");
    glow.addColorStop(1, "rgba(16, 185, 129, 0)");
  }
  ctx.fillStyle = glow;
  ctx.beginPath();
  ctx.arc(0, 0, glowR, 0, Math.PI * 2);
  ctx.fill();

  const w = 18;
  const h = 42;
  const r = w / 2;

  // Glass pill body
  ctx.beginPath();
  ctx.roundRect(-r, -h / 2, w, h, r);
  const bodyGrad = ctx.createLinearGradient(-r, 0, r, 0);
  if (lit) {
    bodyGrad.addColorStop(0, "rgba(6, 78, 59, 0.92)");
    bodyGrad.addColorStop(0.45, "rgba(52, 211, 153, 0.95)");
    bodyGrad.addColorStop(0.75, "rgba(184, 255, 44, 0.95)");
    bodyGrad.addColorStop(1, "rgba(4, 47, 46, 0.92)");
  } else {
    bodyGrad.addColorStop(0, "rgba(15, 23, 30, 0.85)");
    bodyGrad.addColorStop(0.5, "rgba(30, 58, 52, 0.65)");
    bodyGrad.addColorStop(1, "rgba(10, 18, 22, 0.85)");
  }
  ctx.fillStyle = bodyGrad;
  ctx.fill();

  // Metallic caps
  ctx.save();
  ctx.clip();
  ctx.fillStyle = "#182126";
  ctx.fillRect(-r, -h / 2, w, 9);
  ctx.fillRect(-r, h / 2 - 9, w, 9);
  ctx.fillStyle = lit ? "#B8FF2C" : "rgba(74, 222, 128, 0.35)";
  ctx.fillRect(-r, -h / 2 + 8.5, w, 1.5);
  ctx.fillRect(-r, h / 2 - 10, w, 1.5);
  // Glass specular highlight
  ctx.fillStyle = "rgba(255, 255, 255, 0.42)";
  ctx.fillRect(-r + 3, -h / 2 + 12, 2.2, h - 24);
  ctx.restore();

  ctx.strokeStyle = lit ? "rgba(184, 255, 44, 0.8)" : "rgba(148, 163, 184, 0.32)";
  ctx.lineWidth = 1.2;
  ctx.beginPath();
  ctx.roundRect(-r, -h / 2, w, h, r);
  ctx.stroke();

  ctx.restore();
}

function CapsuleChamberCanvas({ mode, litSatellites }: { mode: "deposit" | "claim" | "withdraw"; litSatellites: number }) {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const ctx = canvas.getContext("2d");
    if (!ctx) return;

    let tick = 0;
    const draw = () => {
      const W = 640;
      const H = 640;
      const cx = W / 2;
      const cy = H / 2;
      const tSec = tick * 0.036;
      const pulse = 0.5 + 0.5 * Math.sin(tSec * 2.1);

      // 1. Obsidian radial backdrop
      const bg = ctx.createRadialGradient(cx, cy, 30, cx, cy, 340);
      if (mode === "withdraw") {
        bg.addColorStop(0, "#102821");
        bg.addColorStop(0.45, "#091513");
        bg.addColorStop(1, "#05080B");
      } else {
        bg.addColorStop(0, "#0E281C");
        bg.addColorStop(0.45, "#081412");
        bg.addColorStop(1, "#05080B");
      }
      ctx.fillStyle = bg;
      ctx.fillRect(0, 0, W, H);

      // 2. Subtle cryptographic grid
      ctx.strokeStyle = "rgba(74, 222, 128, 0.055)";
      ctx.lineWidth = 1;
      for (let g = 40; g < W; g += 40) {
        ctx.beginPath();
        ctx.moveTo(g, 0);
        ctx.lineTo(g, H);
        ctx.stroke();
        ctx.beginPath();
        ctx.moveTo(0, g);
        ctx.lineTo(W, g);
        ctx.stroke();
      }

      // 3. Soft emerald ambient bloom behind central capsule
      const halo = ctx.createRadialGradient(cx, cy, 15, cx, cy, 220 + pulse * 18);
      if (mode === "claim") {
        halo.addColorStop(0, "rgba(184, 255, 44, 0.28)");
        halo.addColorStop(0.45, "rgba(16, 185, 129, 0.16)");
        halo.addColorStop(1, "rgba(16, 185, 129, 0)");
      } else if (mode === "withdraw") {
        halo.addColorStop(0, "rgba(167, 243, 208, 0.28)");
        halo.addColorStop(0.45, "rgba(16, 185, 129, 0.18)");
        halo.addColorStop(1, "rgba(16, 185, 129, 0)");
      } else {
        halo.addColorStop(0, "rgba(74, 222, 128, 0.24)");
        halo.addColorStop(0.48, "rgba(16, 185, 129, 0.14)");
        halo.addColorStop(1, "rgba(16, 185, 129, 0)");
      }
      ctx.fillStyle = halo;
      ctx.beginPath();
      ctx.arc(cx, cy, 240, 0, Math.PI * 2);
      ctx.fill();

      // 4. Concentric containment rings & rotating vernier ticks
      const outerR = 228;
      ctx.strokeStyle = mode === "claim" ? "rgba(184, 255, 44, 0.45)" : "rgba(74, 222, 128, 0.24)";
      ctx.lineWidth = mode === "claim" ? 2 : 1.4;
      ctx.setLineDash(mode === "claim" ? [] : [8, 8]);
      ctx.beginPath();
      ctx.arc(cx, cy, outerR, 0, Math.PI * 2);
      ctx.stroke();
      ctx.setLineDash([]);

      // Rotating inner precision ticks
      ctx.save();
      ctx.translate(cx, cy);
      ctx.rotate(tSec * 0.18);
      for (let i = 0; i < 48; i++) {
        const a = (i * Math.PI * 2) / 48;
        const long = i % 6 === 0;
        const r1 = 172;
        const r2 = long ? 186 : 179;
        ctx.strokeStyle = long ? "rgba(184, 255, 44, 0.58)" : "rgba(74, 222, 128, 0.22)";
        ctx.lineWidth = long ? 2 : 1;
        ctx.beginPath();
        ctx.moveTo(Math.cos(a) * r1, Math.sin(a) * r1);
        ctx.lineTo(Math.cos(a) * r2, Math.sin(a) * r2);
        ctx.stroke();
      }
      ctx.restore();

      // Segmented inner arc
      ctx.save();
      ctx.translate(cx, cy);
      ctx.rotate(-tSec * 0.3);
      ctx.strokeStyle = "rgba(184, 255, 44, 0.32)";
      ctx.lineWidth = 2.5;
      for (let s = 0; s < 3; s++) {
        const start = (s * Math.PI * 2) / 3;
        ctx.beginPath();
        ctx.arc(0, 0, 152, start, start + 1.05);
        ctx.stroke();
      }
      ctx.restore();

      // 5. Satellite positions & optional ring-signature connecting beams
      const orbitOffset = tSec * 0.22;
      const satCoords = SAT_ANGLES.map((baseA, idx) => {
        const a = baseA + orbitOffset;
        return { x: cx + Math.cos(a) * outerR, y: cy + Math.sin(a) * outerR, a, lit: idx < litSatellites };
      });

      if (mode === "claim") {
        ctx.strokeStyle = "rgba(184, 255, 44, 0.26)";
        ctx.lineWidth = 1.2;
        for (let i = 0; i < satCoords.length; i++) {
          const cur = satCoords[i];
          const nxt = satCoords[(i + 1) % satCoords.length];
          ctx.beginPath();
          ctx.moveTo(cur.x, cur.y);
          ctx.lineTo(nxt.x, nxt.y);
          ctx.stroke();
          // Faint link to center
          ctx.strokeStyle = "rgba(52, 211, 153, 0.14)";
          ctx.beginPath();
          ctx.moveTo(cur.x, cur.y);
          ctx.lineTo(cx, cy);
          ctx.stroke();
          ctx.strokeStyle = "rgba(184, 255, 44, 0.26)";
        }
      } else {
        ctx.strokeStyle = "rgba(52, 211, 153, 0.08)";
        ctx.lineWidth = 1;
        for (const sc of satCoords) {
          if (!sc.lit) continue;
          ctx.beginPath();
          ctx.moveTo(sc.x, sc.y);
          ctx.lineTo(cx, cy);
          ctx.stroke();
        }
      }

      // 6. Central tilted 3D Glass & Brushed-Titanium Energy Capsule
      const floatY = Math.sin(tSec * 1.6) * 7;
      ctx.save();
      ctx.translate(cx, cy + floatY);
      ctx.rotate(0.46); // ~26 deg sleek tilt

      const capW = 112;
      const capH = 266;
      const capR = capW / 2;

      // Drop glow aura directly around capsule
      ctx.shadowColor = mode === "withdraw" ? "rgba(167, 243, 208, 0.72)" : "rgba(120, 255, 80, 0.65)";
      ctx.shadowBlur = 46 + pulse * 14;
      ctx.fillStyle = "rgba(16, 185, 129, 0.22)";
      ctx.beginPath();
      ctx.roundRect(-capR, -capH / 2, capW, capH, capR);
      ctx.fill();
      ctx.shadowBlur = 0;

      // Inner dark glass core
      ctx.save();
      ctx.beginPath();
      ctx.roundRect(-capR, -capH / 2, capW, capH, capR);
      ctx.clip();

      const chamberGrad = ctx.createLinearGradient(-capR, 0, capR, 0);
      chamberGrad.addColorStop(0, "#051914");
      chamberGrad.addColorStop(0.28, "#0A3A2E");
      chamberGrad.addColorStop(0.55, "#10B981");
      chamberGrad.addColorStop(0.82, "#07281F");
      chamberGrad.addColorStop(1, "#030D0B");
      ctx.fillStyle = chamberGrad;
      ctx.fillRect(-capR, -capH / 2, capW, capH);

      // Luminous liquid plasma fill
      const fillTop = -48 + Math.sin(tSec * 1.9) * 8;
      const liqGrad = ctx.createLinearGradient(0, fillTop, 0, capH / 2 - 42);
      liqGrad.addColorStop(0, "rgba(184, 255, 44, 0.92)");
      liqGrad.addColorStop(0.35, "rgba(74, 222, 128, 0.88)");
      liqGrad.addColorStop(0.75, "rgba(16, 185, 129, 0.95)");
      liqGrad.addColorStop(1, "rgba(6, 78, 59, 0.95)");
      ctx.fillStyle = liqGrad;
      ctx.beginPath();
      ctx.moveTo(-capR, capH / 2);
      ctx.lineTo(-capR, fillTop);
      for (let x = -capR; x <= capR; x += 4) {
        const wy = fillTop + Math.sin(x * 0.08 + tSec * 3.2) * 5;
        ctx.lineTo(x, wy);
      }
      ctx.lineTo(capR, capH / 2);
      ctx.closePath();
      ctx.fill();

      // Core plasma orb
      const orbGrad = ctx.createRadialGradient(0, 6, 4, 0, 6, 52 + pulse * 10);
      orbGrad.addColorStop(0, "rgba(244, 255, 200, 0.95)");
      orbGrad.addColorStop(0.35, "rgba(184, 255, 44, 0.72)");
      orbGrad.addColorStop(1, "rgba(16, 185, 129, 0)");
      ctx.fillStyle = orbGrad;
      ctx.beginPath();
      ctx.arc(0, 6, 62, 0, Math.PI * 2);
      ctx.fill();

      // Animated rising micro-bubbles inside the energy core
      for (const b of BUBBLE_SEEDS) {
        const progress = (tSec * 0.28 * b.speed + b.phase) % 1;
        const by = 82 - progress * 150;
        const bx = b.x + Math.sin(tSec * 2 + b.phase * 10) * 4;
        ctx.fillStyle = `rgba(236, 255, 210, ${0.75 * (1 - progress * 0.5)})`;
        ctx.beginPath();
        ctx.arc(bx, by, b.r, 0, Math.PI * 2);
        ctx.fill();
      }

      // Faint scanlines across the glass cylinder
      ctx.fillStyle = "rgba(0, 0, 0, 0.14)";
      for (let sy = -capH / 2 + 54; sy < capH / 2 - 54; sy += 6) {
        ctx.fillRect(-capR, sy, capW, 1.5);
      }

      // Top brushed-titanium cap
      const topCap = ctx.createLinearGradient(-capR, 0, capR, 0);
      topCap.addColorStop(0, "#0F1419");
      topCap.addColorStop(0.24, "#3A464E");
      topCap.addColorStop(0.45, "#8FA1A8");
      topCap.addColorStop(0.68, "#273138");
      topCap.addColorStop(1, "#0B1014");
      ctx.fillStyle = topCap;
      ctx.fillRect(-capR, -capH / 2, capW, 56);

      // Bottom brushed-titanium cap
      ctx.fillStyle = topCap;
      ctx.fillRect(-capR, capH / 2 - 56, capW, 56);

      // Glowing collar rings separating caps from glass chamber
      ctx.fillStyle = "#B8FF2C";
      ctx.shadowColor = "#B8FF2C";
      ctx.shadowBlur = 14;
      ctx.fillRect(-capR, -capH / 2 + 54, capW, 4);
      ctx.fillRect(-capR, capH / 2 - 58, capW, 4);
      ctx.shadowBlur = 0;

      // Secondary precision collar lines
      ctx.fillStyle = "rgba(184, 255, 44, 0.45)";
      ctx.fillRect(-capR, -capH / 2 + 46, capW, 1.5);
      ctx.fillRect(-capR, capH / 2 - 47.5, capW, 1.5);

      // Crisp left specular glass highlight streak
      const spec = ctx.createLinearGradient(-capR + 12, 0, -capR + 28, 0);
      spec.addColorStop(0, "rgba(255, 255, 255, 0.05)");
      spec.addColorStop(0.5, "rgba(255, 255, 255, 0.56)");
      spec.addColorStop(1, "rgba(255, 255, 255, 0.04)");
      ctx.fillStyle = spec;
      ctx.fillRect(-capR + 12, -capH / 2 + 64, 15, capH - 128);

      // Right rim bounce reflection
      ctx.fillStyle = "rgba(184, 255, 44, 0.25)";
      ctx.fillRect(capR - 10, -capH / 2 + 66, 4, capH - 132);

      ctx.restore();

      // Outer glass shell rim stroke
      const rim = ctx.createLinearGradient(-capR, -capH / 2, capR, capH / 2);
      rim.addColorStop(0, "rgba(255, 255, 255, 0.6)");
      rim.addColorStop(0.5, "rgba(184, 255, 44, 0.85)");
      rim.addColorStop(1, "rgba(16, 185, 129, 0.5)");
      ctx.strokeStyle = rim;
      ctx.lineWidth = 2.4;
      ctx.beginPath();
      ctx.roundRect(-capR, -capH / 2, capW, capH, capR);
      ctx.stroke();

      ctx.restore();

      // 7. Render the 8 orbiting satellite capsules
      for (const sc of satCoords) {
        drawMiniCapsule(ctx, sc.x, sc.y, sc.a + Math.PI / 2, sc.lit, pulse);
      }

      // 8. Corner calibration brackets
      ctx.strokeStyle = "rgba(184, 255, 44, 0.32)";
      ctx.lineWidth = 2;
      const bLen = 18;
      const pad = 20;
      const corners = [
        [pad, pad, 1, 1],
        [W - pad, pad, -1, 1],
        [pad, H - pad, 1, -1],
        [W - pad, H - pad, -1, -1],
      ];
      for (const [x, y, dx, dy] of corners) {
        ctx.beginPath();
        ctx.moveTo(x + dx * bLen, y);
        ctx.lineTo(x, y);
        ctx.lineTo(x, y + dy * bLen);
        ctx.stroke();
      }

      tick += 1;
    };

    draw();
    const timer = setInterval(draw, 40);
    return () => clearInterval(timer);
  }, [mode, litSatellites]);

  return <canvas ref={canvasRef} width={640} height={640} className="mx-auto block aspect-square w-full max-w-[390px] rounded-[14px]" />;
}

// ── Types & Helpers ──────────────────────────────────────────────────────────

type CapsuleEntry = { id: number; pubKeyX: bigint; pubKeyY: bigint; depositEpoch: number };
type VaultState = {
  quoteToken: `0x${string}`;
  weth: `0x${string}`;
  isNativeQuote: boolean;
  quoteDecimals: number | null;
  quoteSymbol: string;
  tokenDecimals: number;
  tokenSymbol: string;
  ticketAmount: bigint;
  epochDuration: number;
  lockEpochs: number;
  curEpoch: number;
  syncedEpoch: number;
  activeTickets: bigint;
  depositedTickets: bigint;
  withdrawnTickets: bigint;
  receivedQuote: bigint;
  paidQuote: bigint;
  carryQuote: bigint;
  currentEpochRev: bigint;
};
type ClaimOption = {
  key: string;
  capsuleId: number;
  epoch: number;
  sk: bigint;
  reward: bigint;
  ringIndices: number[];
  signerPos: number;
  claimed: boolean;
};
type WithdrawOption = {
  capsuleId: number;
  sk: bigint;
  depositEpoch: number;
  ringIndices: number[];
  signerPos: number;
  matured: boolean;
  withdrawn: boolean;
};

const VALID_ADDR_RE = /^0x[0-9a-fA-F]{40}$/;
const ZERO_ADDR_RE = /^0x0{40}$/i;

function isNonZeroAddr(addr: string | undefined | null): addr is `0x${string}` {
  return Boolean(addr && VALID_ADDR_RE.test(addr) && !ZERO_ADDR_RE.test(addr));
}

function bigIntToSafeCount(val: bigint, maxVal: number): number {
  let out = 0;
  let rem = val;
  while (rem > 0n && out < maxVal) {
    out += 1;
    rem -= 1n;
  }
  return out;
}

function parseFeeBps(raw: string): bigint | null {
  const s = raw.trim();
  if (!s) return 0n;
  if (!/^\d+(\.\d{1,2})?$/.test(s)) return null;
  const [intPart, fracPart = ""] = s.split(".");
  const bps = BigInt(intPart) * 100n + BigInt(fracPart.padEnd(2, "0"));
  return bps <= 1000n ? bps : null;
}

function selectRingIndices(eligible: number[], targetId: number, maxSize = MAX_RING_DEFAULT): number[] {
  const others = eligible.filter((id) => id !== targetId);
  const chosen = [targetId];
  const pool = [...others];
  while (chosen.length < maxSize && pool.length > 0) {
    const buf = new Uint32Array(1);
    crypto.getRandomValues(buf);
    const pick = buf[0] % pool.length;
    chosen.push(pool.splice(pick, 1)[0]);
  }
  return chosen.sort((a, b) => a - b);
}

// ── Component ────────────────────────────────────────────────────────────────

export default function ShieldedTimeCapsuleVault(_props: VaultComponentProps) {
  const sdk = useFlapSdk();
  const { context, i18n, wallet } = sdk;
  const t = i18n.t;
  const host = readTaxVaultHostContext(context.host);
  const riskLevel = host.vaultInfo?.riskLevel ?? host.taxInfo?.vaultInfo?.riskLevel ?? null;
  const riskLabel =
    riskLevel === 1
      ? t("risk.low")
      : riskLevel === 2
        ? t("risk.lowMedium")
        : riskLevel === 3
          ? t("risk.medium")
          : riskLevel === 4
            ? t("risk.high")
            : riskLevel === 0
              ? t("risk.unverified")
              : t("risk.missing");
  const riskTone =
    riskLevel === null || riskLevel === 0 || riskLevel >= 4 ? "danger" : riskLevel >= 3 ? "warning" : "success";
  const stageAvailable = isActionAvailableForPhase("both", host.marketPhase);
  const validVault = isNonZeroAddr(context.vaultAddress);

  const [tab, setTab] = useState<"deposit" | "claim" | "withdraw">("deposit");
  const [vaultState, setVaultState] = useState<VaultState | null>(null);
  const [capsules, setCapsules] = useState<CapsuleEntry[]>([]);
  const [tokenBalance, setTokenBalance] = useState<bigint | null>(null);
  const [tokenAllowance, setTokenAllowance] = useState<bigint>(0n);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [quoteDecimalsErr, setQuoteDecimalsErr] = useState(false);
  const [notice, setNotice] = useState<string | null>(null);
  const [txState, setTxState] = useState<TxButtonState>("idle");

  // Deposit state
  const [depositCountRaw, setDepositCountRaw] = useState("1");
  const [depositPassword, setDepositPassword] = useState("");
  const [depositPasswordConfirm, setDepositPasswordConfirm] = useState("");
  const [showDepositPassword, setShowDepositPassword] = useState(false);
  const [showConfirmPassword, setShowConfirmPassword] = useState(false);
  const [generatedPack, setGeneratedPack] = useState<{ encoded: string; pubkeys: Array<readonly [bigint, bigint]>; count: number } | null>(null);
  const [backupConfirmed, setBackupConfirmed] = useState(false);

  // Unlock / Claim / Withdraw state (kept strictly in React memory — no browser storage)
  const [packInput, setPackInput] = useState("");
  const [unlockPassword, setUnlockPassword] = useState("");
  const [showUnlockPassword, setShowUnlockPassword] = useState(false);
  const [unlockedKeys, setUnlockedKeys] = useState<DerivedKey[]>([]);
  const [claimOptions, setClaimOptions] = useState<ClaimOption[]>([]);
  const [withdrawOptions, setWithdrawOptions] = useState<WithdrawOption[]>([]);
  const [selectedClaimKeys, setSelectedClaimKeys] = useState<string[]>([]);
  const [selectedWithdrawIds, setSelectedWithdrawIds] = useState<number[]>([]);
  const [recipientInput, setRecipientInput] = useState("");
  const [feeRaw, setFeeRaw] = useState("0");
  const [unlockBusy, setUnlockBusy] = useState(false);
  const [unlockError, setUnlockError] = useState<string | null>(null);

  const readRev = useRef(0);
  const txLock = useRef(false);
  const txBusy = txState === "validating" || txState === "approving" || txState === "approval_confirming" || txState === "simulating" || txState === "writing" || txState === "confirming";

  const txErrorMessages = useMemo(
    () => ({
      userRejected: t("errors.userRejected"),
      walletDisconnected: t("errors.walletDisconnected"),
      insufficientFunds: t("errors.insufficientFunds"),
      simulationFailed: t("errors.simulationFailed"),
      reverted: t("errors.reverted"),
      unknown: t("errors.transaction"),
    }),
    [t],
  );

  const loadData = useCallback(async () => {
    const rev = ++readRev.current;
    if (!validVault) {
      setVaultState(null);
      setCapsules([]);
      setTokenBalance(null);
      setTokenAllowance(0n);
      setLoading(false);
      setError(t("notices.bindingError"));
      return;
    }

    try {
      const [taxToken, quoteToken, weth, ticketAmount, epochDuration, lockEpochs, summary, totalCaps] = await Promise.all([
        sdk.readContract<`0x${string}`>({ contract: "vault", address: context.vaultAddress, abi: vaultAbi, functionName: "taxToken" }),
        sdk.readContract<`0x${string}`>({ contract: "vault", address: context.vaultAddress, abi: vaultAbi, functionName: "quoteToken" }),
        sdk.readContract<`0x${string}`>({ contract: "vault", address: context.vaultAddress, abi: vaultAbi, functionName: "weth" }),
        sdk.readContract<bigint>({ contract: "vault", address: context.vaultAddress, abi: vaultAbi, functionName: "ticketAmount" }),
        sdk.readContract<number>({ contract: "vault", address: context.vaultAddress, abi: vaultAbi, functionName: "epochDuration" }),
        sdk.readContract<number>({ contract: "vault", address: context.vaultAddress, abi: vaultAbi, functionName: "lockEpochs" }),
        sdk.readContract<readonly [number, number, bigint, bigint, bigint, bigint, bigint, bigint, bigint]>({
          contract: "vault",
          address: context.vaultAddress,
          abi: vaultAbi,
          functionName: "getVaultSummary",
        }),
        sdk.readContract<bigint>({ contract: "vault", address: context.vaultAddress, abi: vaultAbi, functionName: "getCapsuleCount" }),
      ]);
      if (rev !== readRev.current) return;

      if (taxToken.toLowerCase() !== context.tokenAddress.toLowerCase() || ticketAmount <= 0n) {
        setVaultState(null);
        setCapsules([]);
        setError(t("notices.bindingError"));
        setLoading(false);
        return;
      }

      const [tokenDecimals, tokenSymbol] = await Promise.all([
        sdk.readContract<number>({ contract: "token", address: context.tokenAddress, abi: erc20Abi, functionName: "decimals" }),
        sdk.readContract<string>({ contract: "token", address: context.tokenAddress, abi: erc20Abi, functionName: "symbol" }),
      ]);
      if (rev !== readRev.current) return;

      const isNativeQuote = quoteToken.toLowerCase() === weth.toLowerCase();
      let quoteDecimals: number | null = 18;
      let quoteSymbol = t("disclosures.nativeAsset");
      let qDecErr = false;

      if (!isNativeQuote) {
        try {
          const quoteTokenAddress = quoteToken;
          const [qd, qs] = await Promise.all([
            sdk.readContract<number>({ contract: "token", address: quoteTokenAddress, abi: erc20Abi, functionName: "decimals" }),
            sdk.readContract<string>({ contract: "token", address: quoteTokenAddress, abi: erc20Abi, functionName: "symbol" }),
          ]);
          if (typeof qd === "number" && qd >= 0 && qd <= 36) {
            quoteDecimals = qd;
            quoteSymbol = qs;
          } else {
            quoteDecimals = null;
            qDecErr = true;
          }
        } catch {
          quoteDecimals = null;
          qDecErr = true;
        }
      }
      if (rev !== readRev.current) return;

      // Read all capsules in chunks (for typical pool sizes; bounded to 512 entries per scan)
      const capLimit = totalCaps > 512n ? 512 : Number(totalCaps);
      const parsedCaps: CapsuleEntry[] = [];
      for (let start = 0; start < capLimit; start += 64) {
        const take = Math.min(64, capLimit - start);
        const [pxs, pys, deps] = await sdk.readContract<readonly [readonly bigint[], readonly bigint[], readonly number[]]>({
          contract: "vault",
          address: context.vaultAddress,
          abi: vaultAbi,
          functionName: "getCapsulesRange",
          args: [BigInt(start), BigInt(take)],
        });
        for (let i = 0; i < pxs.length; i++) {
          parsedCaps.push({ id: start + i, pubKeyX: pxs[i], pubKeyY: pys[i], depositEpoch: Number(deps[i]) });
        }
      }
      if (rev !== readRev.current) return;

      setCapsules(parsedCaps);
      setQuoteDecimalsErr(qDecErr);
      setVaultState({
        quoteToken,
        weth,
        isNativeQuote,
        quoteDecimals,
        quoteSymbol,
        tokenDecimals,
        tokenSymbol,
        ticketAmount,
        epochDuration: Number(epochDuration),
        lockEpochs: Number(lockEpochs),
        curEpoch: Number(summary[0]),
        syncedEpoch: Number(summary[1]),
        activeTickets: summary[2],
        depositedTickets: summary[3],
        withdrawnTickets: summary[4],
        receivedQuote: summary[5],
        paidQuote: summary[6],
        carryQuote: summary[7],
        currentEpochRev: summary[8],
      });

      if (context.userAddress && !wallet.isWrongNetwork) {
        const [bal, allow] = await Promise.all([
          sdk.readContract<bigint>({ contract: "token", address: context.tokenAddress, abi: erc20Abi, functionName: "balanceOf", args: [context.userAddress] }),
          sdk.readContract<bigint>({ contract: "token", address: context.tokenAddress, abi: erc20Abi, functionName: "allowance", args: [context.userAddress, context.vaultAddress] }),
        ]);
        if (rev !== readRev.current) return;
        setTokenBalance(bal);
        setTokenAllowance(allow);
      } else {
        setTokenBalance(null);
        setTokenAllowance(0n);
      }
      setError(null);
    } catch {
      if (rev === readRev.current) {
        setVaultState(null);
        setCapsules([]);
        setError(t("notices.readError"));
      }
    } finally {
      if (rev === readRev.current) setLoading(false);
    }
  }, [context.tokenAddress, context.userAddress, context.vaultAddress, sdk, t, validVault, wallet.isWrongNetwork]);

  useEffect(() => {
    setLoading(true);
    setVaultState(null);
    setCapsules([]);
    setUnlockedKeys([]);
    setClaimOptions([]);
    setWithdrawOptions([]);
    setSelectedClaimKeys([]);
    setSelectedWithdrawIds([]);
    setGeneratedPack(null);
    setBackupConfirmed(false);
    setNotice(null);
    void loadData();
    const timer = setInterval(() => void loadData(), 15000);
    return () => {
      clearInterval(timer);
      readRev.current += 1;
    };
  }, [loadData, context.userAddress, sdk.refetchNonce]);

  const parsedDepositCount = /^\d+$/.test(depositCountRaw.trim()) ? BigInt(depositCountRaw.trim()) : null;
  const validDepositCount = parsedDepositCount !== null && parsedDepositCount >= 1n && parsedDepositCount <= 50n ? parsedDepositCount : null;
  const passwordMismatch = depositPasswordConfirm.length > 0 && depositPasswordConfirm !== depositPassword;
  const depositPasswordsReady = depositPassword.length >= 4 && depositPasswordConfirm === depositPassword;
  const feeBps = parseFeeBps(feeRaw);
  const validRecipient = recipientInput.trim() && isAddress(recipientInput.trim()) && !ZERO_ADDR_RE.test(recipientInput.trim()) ? (recipientInput.trim() as `0x${string}`) : null;

  const writesDisabled = !validVault || !wallet.isConnected || !context.userAddress || wallet.isWrongNetwork || !stageAvailable || loading || !vaultState;
  const privacyTone = !vaultState ? "neutral" : vaultState.activeTickets >= 16n ? "success" : vaultState.activeTickets >= 4n ? "warning" : "danger";
  const privacyText = !vaultState ? "—" : vaultState.activeTickets >= 16n ? t("metrics.privacyHigh") : vaultState.activeTickets >= 4n ? t("metrics.privacyMedium") : t("metrics.privacyLow");

  async function handleGeneratePack() {
    if (!vaultState || validDepositCount === null || !depositPasswordsReady) return;
    setError(null);
    setNotice(null);
    try {
      const masterSeed = randomMasterSeedHex();
      const countNum = bigIntToSafeCount(validDepositCount, 50);
      const derived = deriveCapsuleKeys(masterSeed, 0, countNum);
      const encoded = await encryptCardPack(
        { v: 1, chainId: context.chainId, vault: context.vaultAddress, masterSeed, count: countNum },
        depositPassword,
      );
      setGeneratedPack({ encoded, pubkeys: derived.map((d) => d.pubkey), count: countNum });
      setBackupConfirmed(false);
    } catch {
      setError(t("errors.proofFailed"));
    }
  }

  async function handleDeposit() {
    if (writesDisabled || txBusy || txLock.current || !vaultState || !generatedPack || !backupConfirmed) return;
    txLock.current = true;
    setError(null);
    setNotice(null);
    try {
      const totalCost = BigInt(generatedPack.count) * vaultState.ticketAmount;
      if (tokenAllowance < totalCost) {
        setTxState("approving");
        const approveSim = await sdk.simulateContract({
          contract: "token",
          address: context.tokenAddress,
          abi: erc20Abi,
          functionName: "approve",
          args: [context.vaultAddress, totalCost],
        });
        const approveHash = await sdk.writeContract(approveSim.request);
        setTxState("approval_confirming");
        const approveReceipt = await sdk.waitForTx(approveHash);
        if (approveReceipt.status !== "success") {
          setTxState("failed");
          setError(t("errors.reverted"));
          return;
        }
      }
      setTxState("simulating");
      const pubkeyArgs = generatedPack.pubkeys.map(([x, y]) => [x, y] as readonly [bigint, bigint]);
      const sim = await sdk.simulateContract({
        contract: "vault",
        address: context.vaultAddress,
        abi: vaultAbi,
        functionName: "deposit",
        args: [pubkeyArgs],
      });
      setTxState("writing");
      const hash = await sdk.writeContract(sim.request);
      setTxState("confirming");
      const receipt = await sdk.waitForTx(hash);
      if (receipt.status !== "success") {
        setTxState("failed");
        setError(t("errors.reverted"));
        return;
      }
      setTxState("success");
      setNotice(t("deposit.success"));
      sdk.notify.success(t("deposit.success"));
      await sdk.refetch();
    } catch (nextErr) {
      setTxState("failed");
      setError(handleTxError(nextErr, txErrorMessages));
    } finally {
      txLock.current = false;
    }
  }

  async function scanCapsulesWithState(targetState: VaultState, targetCaps: CapsuleEntry[]) {
    const payload = await decryptCardPack(packInput, unlockPassword);
    if (payload.vault.toLowerCase() !== context.vaultAddress.toLowerCase() || payload.chainId !== context.chainId) {
      setUnlockError(t("claim.unlockFailed"));
      return;
    }
    const derived = deriveCapsuleKeys(payload.masterSeed, 0, Math.min(payload.count, 50));
    setUnlockedKeys(derived);

    const matchedCaps: Array<{ cap: CapsuleEntry; key: DerivedKey }> = [];
    for (const dk of derived) {
      const hit = targetCaps.find((c) => c.pubKeyX === dk.pubkey[0] && c.pubKeyY === dk.pubkey[1]);
      if (hit) matchedCaps.push({ cap: hit, key: dk });
    }

    const nextClaims: ClaimOption[] = [];
    const nextWithdraws: WithdrawOption[] = [];
    const withdrawH = hashToCurve(
      keccak256(encodeAbiParameters([{ type: "bytes32" }, { type: "uint256" }, { type: "address" }], [DOMAIN_WITHDRAW_V1, BigInt(context.chainId), context.vaultAddress])),
    );

    for (const { cap, key } of matchedCaps) {
      const matured = targetState.curEpoch > cap.depositEpoch + targetState.lockEpochs;
      const kiW = ecMul(withdrawH, key.sk);
      const usedW = await sdk.readContract<boolean>({
        contract: "vault",
        address: context.vaultAddress,
        abi: vaultAbi,
        functionName: "isKeyImageUsed",
        args: [kiW[0], kiW[1]],
      });
      const maturedIds = targetCaps.filter((c) => targetState.curEpoch > c.depositEpoch + targetState.lockEpochs).map((c) => c.id);
      const wRing = selectRingIndices(matured ? maturedIds : [cap.id], cap.id);
      nextWithdraws.push({
        capsuleId: cap.id,
        sk: key.sk,
        depositEpoch: cap.depositEpoch,
        ringIndices: wRing,
        signerPos: wRing.indexOf(cap.id),
        matured,
        withdrawn: usedW,
      });

      const startE = cap.depositEpoch + 1;
      const endE = Math.min(cap.depositEpoch + targetState.lockEpochs, targetState.syncedEpoch - 1);
      for (let e = startE; e <= endE; e++) {
        const [, , reward, finalized] = await sdk.readContract<readonly [bigint, bigint, bigint, boolean]>({
          contract: "vault",
          address: context.vaultAddress,
          abi: vaultAbi,
          functionName: "getEpochSummary",
          args: [e],
        });
        if (!finalized || reward <= 0n) continue;
        const claimH = await sdk.readContract<readonly [bigint, bigint]>({
          contract: "vault",
          address: context.vaultAddress,
          abi: vaultAbi,
          functionName: "getClaimBasePoint",
          args: [e],
        });
        const kiE = ecMul(claimH, key.sk);
        const usedE = await sdk.readContract<boolean>({
          contract: "vault",
          address: context.vaultAddress,
          abi: vaultAbi,
          functionName: "isKeyImageUsed",
          args: [kiE[0], kiE[1]],
        });
        const eligibleIds = targetCaps.filter((c) => e > c.depositEpoch && e <= c.depositEpoch + targetState.lockEpochs).map((c) => c.id);
        const ringIds = selectRingIndices(eligibleIds, cap.id);
        nextClaims.push({
          key: `${cap.id}:${e}`,
          capsuleId: cap.id,
          epoch: e,
          sk: key.sk,
          reward,
          ringIndices: ringIds,
          signerPos: ringIds.indexOf(cap.id),
          claimed: usedE,
        });
      }
    }

    setClaimOptions(nextClaims);
    setWithdrawOptions(nextWithdraws);
    const firstReadyClaim = nextClaims.find((c) => !c.claimed);
    setSelectedClaimKeys(firstReadyClaim ? [firstReadyClaim.key] : []);
    const firstReadyW = nextWithdraws.find((w) => w.matured && !w.withdrawn);
    setSelectedWithdrawIds(firstReadyW ? [firstReadyW.capsuleId] : []);
  }

  async function handleUnlock() {
    if (!vaultState || !packInput.trim() || !unlockPassword) return;
    setUnlockBusy(true);
    setUnlockError(null);
    try {
      await scanCapsulesWithState(vaultState, capsules);
    } catch {
      setUnlockError(t("claim.unlockFailed"));
    } finally {
      setUnlockBusy(false);
    }
  }

  function toggleClaimSelection(opt: ClaimOption) {
    if (opt.claimed) return;
    setSelectedClaimKeys((prev) => {
      if (prev.includes(opt.key)) {
        return prev.filter((k) => k !== opt.key);
      }
      const prevEpoch = prev.length > 0 ? claimOptions.find((c) => c.key === prev[0])?.epoch : undefined;
      if (prevEpoch !== undefined && prevEpoch !== opt.epoch) {
        return [opt.key];
      }
      if (prev.length >= 10) return prev;
      return [...prev, opt.key];
    });
  }

  function selectBatchClaims() {
    const unclaimed = claimOptions.filter((c) => !c.claimed);
    if (unclaimed.length === 0) return;
    const activeEpoch = selectedClaims.length > 0 ? selectedClaims[0].epoch : unclaimed[0].epoch;
    const picked = unclaimed.filter((c) => c.epoch === activeEpoch).slice(0, 10).map((c) => c.key);
    setSelectedClaimKeys(picked);
  }

  function toggleWithdrawSelection(opt: WithdrawOption) {
    if (!opt.matured || opt.withdrawn) return;
    setSelectedWithdrawIds((prev) => {
      if (prev.includes(opt.capsuleId)) {
        return prev.filter((id) => id !== opt.capsuleId);
      }
      if (prev.length >= 10) return prev;
      return [...prev, opt.capsuleId];
    });
  }

  function selectBatchWithdraws() {
    const ready = withdrawOptions.filter((w) => w.matured && !w.withdrawn).slice(0, 10).map((w) => w.capsuleId);
    setSelectedWithdrawIds(ready);
  }

  async function handleClaim() {
    if (writesDisabled || txBusy || txLock.current || !vaultState || !validRecipient || feeBps === null) return;
    const chosen = claimOptions.filter((c) => selectedClaimKeys.includes(c.key) && !c.claimed).slice(0, 10);
    if (chosen.length === 0) return;
    const targetEpoch = chosen[0].epoch;
    if (chosen.some((c) => c.epoch !== targetEpoch)) return;
    txLock.current = true;
    setError(null);
    setNotice(null);
    try {
      setTxState("validating");
      const hPoint = await sdk.readContract<readonly [bigint, bigint]>({
        contract: "vault",
        address: context.vaultAddress,
        abi: vaultAbi,
        functionName: "getClaimBasePoint",
        args: [targetEpoch],
      });
      const relayerFeePerCap = (chosen[0].reward * feeBps) / 10_000n;
      const msgHash = computeMsgHash(DOMAIN_CLAIM_V1, BigInt(context.chainId), context.vaultAddress, targetEpoch, validRecipient, zeroAddress, relayerFeePerCap);

      const proofs = chosen.map((opt) => {
        const ring: AffinePoint[] = opt.ringIndices.map((id) => {
          const cap = capsules.find((c) => c.id === id);
          if (!cap) throw new Error("Missing capsule");
          return [cap.pubKeyX, cap.pubKeyY] as const;
        });
        const sig = signEpochLSAG(msgHash, hPoint, ring, opt.signerPos, opt.sk);
        return {
          ringIndices: opt.ringIndices.map(BigInt),
          keyImage: sig.keyImage,
          c0: sig.c0,
          s: sig.s,
        };
      });

      setTxState("simulating");
      const sim =
        proofs.length === 1
          ? await sdk.simulateContract({
              contract: "vault",
              address: context.vaultAddress,
              abi: vaultAbi,
              functionName: "claimDividend",
              args: [targetEpoch, proofs[0].ringIndices, proofs[0].keyImage, proofs[0].c0, proofs[0].s, validRecipient, zeroAddress, relayerFeePerCap],
            })
          : await sdk.simulateContract({
              contract: "vault",
              address: context.vaultAddress,
              abi: vaultAbi,
              functionName: "claimDividendBatch",
              args: [targetEpoch, proofs, validRecipient, zeroAddress, relayerFeePerCap],
            });
      setTxState("writing");
      const hash = await sdk.writeContract(sim.request);
      setTxState("confirming");
      const receipt = await sdk.waitForTx(hash);
      if (receipt.status !== "success") {
        setTxState("failed");
        setError(t("errors.reverted"));
        return;
      }
      setTxState("success");
      setNotice(t("claim.success"));
      sdk.notify.success(t("claim.success"));
      const claimedSet = new Set(chosen.map((c) => c.key));
      setClaimOptions((prev) => prev.map((item) => (claimedSet.has(item.key) ? { ...item, claimed: true } : item)));
      setSelectedClaimKeys([]);
      await sdk.refetch();
    } catch (nextErr) {
      setTxState("failed");
      setError(handleTxError(nextErr, txErrorMessages));
    } finally {
      txLock.current = false;
    }
  }

  async function handleWithdraw() {
    if (writesDisabled || txBusy || txLock.current || !vaultState || !validRecipient || feeBps === null) return;
    const chosen = withdrawOptions.filter((w) => selectedWithdrawIds.includes(w.capsuleId) && w.matured && !w.withdrawn).slice(0, 10);
    if (chosen.length === 0) return;
    txLock.current = true;
    setError(null);
    setNotice(null);
    try {
      setTxState("validating");
      const hPoint = await sdk.readContract<readonly [bigint, bigint]>({
        contract: "vault",
        address: context.vaultAddress,
        abi: vaultAbi,
        functionName: "getWithdrawBasePoint",
      });
      const relayerFeeTokenPerCap = (vaultState.ticketAmount * feeBps) / 10_000n;
      const msgHash = computeMsgHash(DOMAIN_WITHDRAW_V1, BigInt(context.chainId), context.vaultAddress, 0, validRecipient, zeroAddress, relayerFeeTokenPerCap);

      const proofs = chosen.map((opt) => {
        const ring: AffinePoint[] = opt.ringIndices.map((id) => {
          const cap = capsules.find((c) => c.id === id);
          if (!cap) throw new Error("Missing capsule");
          return [cap.pubKeyX, cap.pubKeyY] as const;
        });
        const sig = signEpochLSAG(msgHash, hPoint, ring, opt.signerPos, opt.sk);
        return {
          ringIndices: opt.ringIndices.map(BigInt),
          keyImage: sig.keyImage,
          c0: sig.c0,
          s: sig.s,
        };
      });

      setTxState("simulating");
      const sim =
        proofs.length === 1
          ? await sdk.simulateContract({
              contract: "vault",
              address: context.vaultAddress,
              abi: vaultAbi,
              functionName: "withdrawPrincipal",
              args: [proofs[0].ringIndices, proofs[0].keyImage, proofs[0].c0, proofs[0].s, validRecipient, zeroAddress, relayerFeeTokenPerCap],
            })
          : await sdk.simulateContract({
              contract: "vault",
              address: context.vaultAddress,
              abi: vaultAbi,
              functionName: "withdrawPrincipalBatch",
              args: [proofs, validRecipient, zeroAddress, relayerFeeTokenPerCap],
            });
      setTxState("writing");
      const hash = await sdk.writeContract(sim.request);
      setTxState("confirming");
      const receipt = await sdk.waitForTx(hash);
      if (receipt.status !== "success") {
        setTxState("failed");
        setError(t("errors.reverted"));
        return;
      }
      setTxState("success");
      setNotice(t("withdraw.success"));
      sdk.notify.success(t("withdraw.success"));
      const withdrawnSet = new Set(chosen.map((c) => c.capsuleId));
      setWithdrawOptions((prev) => prev.map((item) => (withdrawnSet.has(item.capsuleId) ? { ...item, withdrawn: true } : item)));
      setSelectedWithdrawIds([]);
      await sdk.refetch();
    } catch (nextErr) {
      setTxState("failed");
      setError(handleTxError(nextErr, txErrorMessages));
    } finally {
      txLock.current = false;
    }
  }

  async function handleSyncEpochs() {
    if (writesDisabled || txBusy || txLock.current) return;
    txLock.current = true;
    setError(null);
    setNotice(null);
    try {
      setTxState("simulating");
      const sim = await sdk.simulateContract({
        contract: "vault",
        address: context.vaultAddress,
        abi: vaultAbi,
        functionName: "syncEpochs",
        args: [64n],
      });
      setTxState("writing");
      const hash = await sdk.writeContract(sim.request);
      setTxState("confirming");
      const receipt = await sdk.waitForTx(hash);
      if (receipt.status !== "success") {
        setTxState("failed");
        setError(t("errors.reverted"));
        return;
      }
      setTxState("success");
      setNotice(t("disclosures.syncSuccess"));
      if (vaultState && packInput.trim() && unlockPassword && unlockedKeys.length > 0) {
        const freshSummary = await sdk.readContract<readonly [number, number, bigint, bigint, bigint, bigint, bigint, bigint, bigint]>({
          contract: "vault",
          address: context.vaultAddress,
          abi: vaultAbi,
          functionName: "getVaultSummary",
        });
        const nextState: VaultState = {
          ...vaultState,
          curEpoch: Number(freshSummary[0]),
          syncedEpoch: Number(freshSummary[1]),
          activeTickets: freshSummary[2],
          depositedTickets: freshSummary[3],
          withdrawnTickets: freshSummary[4],
          receivedQuote: freshSummary[5],
          paidQuote: freshSummary[6],
          carryQuote: freshSummary[7],
          currentEpochRev: freshSummary[8],
        };
        setVaultState(nextState);
        await scanCapsulesWithState(nextState, capsules);
      }
      await sdk.refetch();
    } catch (nextErr) {
      setTxState("failed");
      setError(handleTxError(nextErr, txErrorMessages));
    } finally {
      txLock.current = false;
    }
  }

  const selectedClaims = claimOptions.filter((c) => selectedClaimKeys.includes(c.key) && !c.claimed);
  const totalClaimReward = selectedClaims.reduce((acc, item) => acc + item.reward, 0n);
  const selectedWithdraws = withdrawOptions.filter((w) => selectedWithdrawIds.includes(w.capsuleId) && w.matured && !w.withdrawn);
  const totalWithdrawPrincipal = vaultState ? BigInt(selectedWithdraws.length) * vaultState.ticketAmount : 0n;
  const poolTotalCapsules = vaultState ? vaultState.depositedTickets - vaultState.withdrawnTickets : null;
  const needsApproval = Boolean(vaultState && generatedPack && tokenAllowance < BigInt(generatedPack.count) * vaultState.ticketAmount);
  const depositTotalDisplay = vaultState && validDepositCount !== null ? `${formatTokenAmount(validDepositCount * vaultState.ticketAmount, vaultState.tokenDecimals)} ${vaultState.tokenSymbol}` : "—";
  const revenueDisplay = vaultState && vaultState.quoteDecimals !== null ? formatTokenAmount(vaultState.receivedQuote, vaultState.quoteDecimals) : "—";
  const paidDisplay = vaultState && vaultState.quoteDecimals !== null ? `${formatTokenAmount(vaultState.paidQuote, vaultState.quoteDecimals)} ${vaultState.quoteSymbol}` : "—";
  const carryDisplay = vaultState && vaultState.quoteDecimals !== null ? `${formatTokenAmount(vaultState.carryQuote, vaultState.quoteDecimals)} ${vaultState.quoteSymbol}` : "—";

  const litSatellites = !vaultState
    ? 8
    : vaultState.activeTickets >= 8n
      ? 8
      : vaultState.activeTickets === 7n
        ? 7
        : vaultState.activeTickets === 6n
          ? 6
          : vaultState.activeTickets === 5n
            ? 5
            : vaultState.activeTickets === 4n
              ? 4
              : vaultState.activeTickets === 3n
                ? 3
                : vaultState.activeTickets === 2n
                  ? 2
                  : vaultState.activeTickets === 1n
                    ? 1
                    : 0;
  const chamberModeLabel =
    tab === "claim" ? t("chamber.modeClaim") : tab === "withdraw" ? t("chamber.modeWithdraw") : t("chamber.modeDeposit");
  const denomHeroValue = vaultState ? formatTokenAmount(vaultState.ticketAmount, vaultState.tokenDecimals) : "—";

  return (
    <div className="w-full min-w-0 space-y-4">
      <Card className="overflow-hidden rounded-[20px] border-emerald-500/20 bg-[#070B0E] shadow-[0_0_50px_rgba(16,185,129,0.08)]">
        <CardHeader className="space-y-3 border-b border-white/5 p-4 pb-3 sm:p-5 sm:pb-4">
          <div className="flex flex-wrap items-center justify-between gap-3">
            <div className="flex items-center gap-2.5">
              <div className="flex h-8 w-8 shrink-0 items-center justify-center rounded-lg border border-emerald-400/30 bg-emerald-500/10">
                <Shield className="h-4 w-4 text-[#B8FF2C]" aria-hidden="true" />
              </div>
              <CardTitle className="tracking-tight">{t("title")}</CardTitle>
            </div>
            <div className="flex flex-wrap items-center gap-2">
              <StatusBadge tone="success">{t("chamber.zeroFee")}</StatusBadge>
              <StatusBadge tone={riskTone}>{riskLabel}</StatusBadge>
            </div>
          </div>
          {riskLevel === null ? <Alert tone="danger">{t("notices.riskMissing")}</Alert> : riskLevel === 0 || riskLevel >= 4 ? <Alert tone="warning">{t("notices.review")}</Alert> : null}
          <p className="text-sm leading-6 text-white/60">{t("subtitle")}</p>
        </CardHeader>

        <CardContent className="space-y-4 p-4 pt-4 sm:p-5 sm:pt-4">
          {quoteDecimalsErr ? (
            <Alert tone="danger">
              <div className="flex flex-wrap items-center justify-between gap-2">
                <span>{t("notices.quoteDecimalsError")}</span>
                <Button variant="outline" size="sm" type="button" onClick={() => void loadData()}>{t("actions.retry")}</Button>
              </div>
            </Alert>
          ) : null}

          <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
            <Metric label={t("metrics.activeCapsules")} value={vaultState ? vaultState.activeTickets.toString() : "—"} hint={vaultState ? `${t("metrics.totalCapsulesHint")}: ${vaultState.depositedTickets.toString()}` : "—"} />
            <Metric label={t("metrics.totalRevenue")} value={revenueDisplay} hint={vaultState ? vaultState.quoteSymbol : "—"} />
            <Metric label={t("metrics.epoch")} value={vaultState ? vaultState.curEpoch.toString() : "—"} hint={vaultState ? `${t("metrics.syncedHint")}: ${vaultState.syncedEpoch.toString()}` : "—"} />
            <Metric label={t("metrics.privacyLevel")} value={privacyText} hint={vaultState ? `${t("metrics.denomination")}: ${denomHeroValue}` : "—"} />
          </div>

          {vaultState && vaultState.activeTickets < 4n ? (
            <Alert tone="warning">
              <div className="flex items-start gap-2">
                <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
                <span>{t("notices.coldStartWarning")}</span>
              </div>
            </Alert>
          ) : null}

          {wallet.isWrongNetwork ? (
            <Alert tone="warning">
              <div className="flex flex-wrap items-center justify-between gap-2">
                <span>{t("notices.wrongNetwork")}</span>
                <Button variant="outline" size="sm" type="button" onClick={() => void wallet.switchChain()}>{t("actions.switchChain")}</Button>
              </div>
            </Alert>
          ) : !wallet.isConnected || !context.userAddress ? (
            <Alert tone="warning">{t("notices.connectWallet")}</Alert>
          ) : !stageAvailable ? (
            <Alert tone="warning">{t("notices.phaseUnavailable")}</Alert>
          ) : null}

          {/* ── Concept A Showcase: Energy Capsule Chamber + Full-Width Control Console ── */}
          <div className="space-y-4">
            {/* Top: Cyber Obsidian Energy Capsule Chamber */}
            <section className="overflow-hidden rounded-[16px] border border-emerald-400/20 bg-[#05080B] p-3 sm:p-4">
              <div className="mb-2 flex flex-wrap items-center justify-between gap-2">
                <span className="inline-flex items-center gap-1.5 rounded-full border border-emerald-400/25 bg-emerald-500/10 px-2.5 py-1 text-[11px] font-medium tracking-wide text-[#B8FF2C]">
                  <span className="h-1.5 w-1.5 rounded-full bg-[#B8FF2C]" />
                  {t("chamber.poolBadge")}
                </span>
                <StatusBadge tone={privacyTone}>{chamberModeLabel}</StatusBadge>
              </div>

              <div className="grid items-center gap-4 md:grid-cols-[1fr_auto]">
                <CapsuleChamberCanvas mode={tab} litSatellites={litSatellites} />
                <div className="grid gap-2.5 sm:grid-cols-3 md:w-[210px] md:grid-cols-1">
                  <div className="rounded-[12px] border border-emerald-500/20 bg-black/45 p-3">
                    <p className="text-[11px] text-white/50">{t("metrics.denomination")}</p>
                    <p className="mt-1 break-words text-lg font-bold tracking-tight text-white">
                      {denomHeroValue}{" "}
                      <span className="text-xs font-medium text-[#B8FF2C]">
                        {vaultState ? vaultState.tokenSymbol : ""}
                      </span>
                    </p>
                    <p className="mt-0.5 text-[11px] text-white/45">{t("chamber.perCapsuleUnit")}</p>
                  </div>
                  <div className="rounded-[12px] border border-white/10 bg-black/35 p-3">
                    <p className="text-[11px] text-white/50">{t("chamber.poolTotalLabel")}</p>
                    <p className="mt-1 text-base font-bold text-emerald-300">
                      {poolTotalCapsules !== null ? `${poolTotalCapsules.toString()} ${t("chamber.capsulesUnit")}` : "—"}
                    </p>
                    <p className="mt-1 text-[10px] leading-4 text-white/45">{t("chamber.poolTotalSub")}</p>
                  </div>
                  <div className="rounded-[12px] border border-white/10 bg-black/35 p-3">
                    <p className="text-[11px] text-white/50">{t("chamber.ringExplainLabel")}</p>
                    <p className="mt-1 text-sm font-semibold text-[#B8FF2C]">{t("chamber.ringExplainValue")}</p>
                    <p className="mt-1 text-[10px] leading-4 text-white/45">{t("chamber.ringExplainSub")}</p>
                  </div>
                </div>
              </div>
            </section>

            {/* Bottom: Sleek Full-Width Dark-Glass Control Console */}
            <div className="min-w-0 space-y-3 rounded-[16px] border border-white/10 bg-[#0B1016]/90 p-3 sm:p-4">
              {/* Glowing segmented 3-tab bar */}
              <div className="grid grid-cols-3 gap-1.5 rounded-[12px] border border-white/10 bg-black/45 p-1">
                <Button
                  type="button"
                  size="sm"
                  variant="ghost"
                  className={`min-w-0 gap-1 rounded-[9px] px-2 text-[11px] sm:gap-1.5 sm:px-3 sm:text-xs transition ${
                    tab === "deposit" ? "border border-emerald-400/40 bg-emerald-500/15 text-[#B8FF2C] shadow-[0_0_16px_rgba(16,185,129,0.2)]" : "text-white/65 hover:text-white"
                  }`}
                  onClick={() => setTab("deposit")}
                >
                  <Lock className="hidden h-3.5 w-3.5 shrink-0 sm:inline" aria-hidden="true" />
                  <span className="whitespace-nowrap">{t("tabs.deposit")}</span>
                </Button>
                <Button
                  type="button"
                  size="sm"
                  variant="ghost"
                  className={`min-w-0 gap-1 rounded-[9px] px-2 text-[11px] sm:gap-1.5 sm:px-3 sm:text-xs transition ${
                    tab === "claim" ? "border border-emerald-400/40 bg-emerald-500/15 text-[#B8FF2C] shadow-[0_0_16px_rgba(16,185,129,0.2)]" : "text-white/65 hover:text-white"
                  }`}
                  onClick={() => setTab("claim")}
                >
                  <Gift className="hidden h-3.5 w-3.5 shrink-0 sm:inline" aria-hidden="true" />
                  <span className="whitespace-nowrap">{t("tabs.claim")}</span>
                </Button>
                <Button
                  type="button"
                  size="sm"
                  variant="ghost"
                  className={`min-w-0 gap-1 rounded-[9px] px-2 text-[11px] sm:gap-1.5 sm:px-3 sm:text-xs transition ${
                    tab === "withdraw" ? "border border-emerald-400/40 bg-emerald-500/15 text-[#B8FF2C] shadow-[0_0_16px_rgba(16,185,129,0.2)]" : "text-white/65 hover:text-white"
                  }`}
                  onClick={() => setTab("withdraw")}
                >
                  <Unlock className="hidden h-3.5 w-3.5 shrink-0 sm:inline" aria-hidden="true" />
                  <span className="whitespace-nowrap">{t("tabs.withdraw")}</span>
                </Button>
              </div>

              {/* ── Deposit Tab ── */}
              {tab === "deposit" ? (
                <section className="space-y-3">
                  <p className="text-xs leading-5 text-white/60">{t("chamber.denominationSub")}</p>

                  <Alert tone="warning">{t("notices.backupWarning")}</Alert>

                  <div className="space-y-3">
                    <div className="space-y-1">
                      <label className="block text-xs text-white/70">{t("deposit.countLabel")}</label>
                      <Input
                        value={depositCountRaw}
                        onChange={(e) => {
                          setDepositCountRaw(e.target.value);
                          setGeneratedPack(null);
                          setBackupConfirmed(false);
                        }}
                        placeholder="1"
                      />
                      {validDepositCount === null ? (
                        <p className="text-xs text-rose-400">{t("deposit.countInvalid")}</p>
                      ) : (
                        <p className="text-[11px] text-white/45">{t("deposit.moreHint")}</p>
                      )}
                    </div>
                    <div className="grid gap-3 sm:grid-cols-2">
                      <div className="space-y-1">
                        <label className="block text-xs text-white/70">{t("deposit.passwordLabel")}</label>
                        <div className="relative">
                          <Input
                            type={showDepositPassword ? "text" : "password"}
                            className="pr-10"
                            value={depositPassword}
                            onChange={(e) => {
                              setDepositPassword(e.target.value);
                              setGeneratedPack(null);
                              setBackupConfirmed(false);
                            }}
                            placeholder={t("deposit.passwordPlaceholder")}
                          />
                          <button
                            type="button"
                            aria-label={showDepositPassword ? t("actions.hidePassword") : t("actions.showPassword")}
                            onClick={() => setShowDepositPassword((prev) => !prev)}
                            className="absolute right-2.5 top-1/2 -translate-y-1/2 text-white/55 transition hover:text-[#B8FF2C]"
                          >
                            {showDepositPassword ? <EyeOff className="h-4 w-4" aria-hidden="true" /> : <Eye className="h-4 w-4" aria-hidden="true" />}
                          </button>
                        </div>
                        {depositPassword.length > 0 && depositPassword.length < 4 ? <p className="text-xs text-rose-400">{t("deposit.passwordInvalid")}</p> : null}
                      </div>
                      <div className="space-y-1">
                        <label className="block text-xs text-white/70">{t("deposit.confirmPasswordLabel")}</label>
                        <div className="relative">
                          <Input
                            type={showConfirmPassword ? "text" : "password"}
                            className="pr-10"
                            value={depositPasswordConfirm}
                            onChange={(e) => {
                              setDepositPasswordConfirm(e.target.value);
                              setGeneratedPack(null);
                              setBackupConfirmed(false);
                            }}
                            placeholder={t("deposit.confirmPasswordPlaceholder")}
                          />
                          <button
                            type="button"
                            aria-label={showConfirmPassword ? t("actions.hidePassword") : t("actions.showPassword")}
                            onClick={() => setShowConfirmPassword((prev) => !prev)}
                            className="absolute right-2.5 top-1/2 -translate-y-1/2 text-white/55 transition hover:text-[#B8FF2C]"
                          >
                            {showConfirmPassword ? <EyeOff className="h-4 w-4" aria-hidden="true" /> : <Eye className="h-4 w-4" aria-hidden="true" />}
                          </button>
                        </div>
                        {passwordMismatch ? <p className="text-xs text-rose-400">{t("deposit.passwordMismatch")}</p> : null}
                      </div>
                    </div>
                  </div>

                  <div className="grid gap-2 text-xs sm:grid-cols-2">
                    <DataRow label={t("deposit.totalCost")} value={depositTotalDisplay} />
                    <DataRow label={t("deposit.walletBalance")} value={vaultState && tokenBalance !== null ? `${formatTokenAmount(tokenBalance, vaultState.tokenDecimals)} ${vaultState.tokenSymbol}` : "—"} />
                  </div>

                  <Button
                    type="button"
                    variant="outline"
                    className="w-full gap-2 border-emerald-400/30 text-emerald-200 hover:bg-emerald-500/10"
                    disabled={!vaultState || validDepositCount === null || !depositPasswordsReady || txBusy}
                    onClick={() => void handleGeneratePack()}
                  >
                    <KeyRound className="h-4 w-4 shrink-0" aria-hidden="true" />
                    <span>{t("deposit.generateAction")}</span>
                  </Button>

                  {generatedPack ? (
                    <div className="space-y-3 rounded-[12px] border border-emerald-500/30 bg-emerald-500/5 p-3">
                      <div className="flex flex-wrap items-center justify-between gap-2">
                        <span className="text-xs font-medium text-emerald-300">{t("deposit.cardPackLabel")}</span>
                        <CopyButton value={generatedPack.encoded} label={t("deposit.copyPack")} />
                      </div>
                      <p className="break-all rounded-lg bg-black/40 p-2 font-mono text-[11px] text-white/80">{generatedPack.encoded}</p>
                      <label className="flex cursor-pointer items-start gap-2 text-xs leading-5 text-white/80">
                        <input
                          type="checkbox"
                          className="mt-1 h-4 w-4 shrink-0"
                          checked={backupConfirmed}
                          onChange={(e) => setBackupConfirmed(e.target.checked)}
                        />
                        <span>{t("deposit.backupConfirm")}</span>
                      </label>
                    </div>
                  ) : (
                    <p className="text-xs text-white/45">{t("deposit.regenerateNote")}</p>
                  )}

                  <TxButton
                    type="button"
                    className="w-full border-0 bg-gradient-to-r from-[#B8FF2C] via-[#4ADE80] to-[#10B981] font-semibold text-[#041008] hover:brightness-105"
                    state={txState}
                    idleLabel={needsApproval ? t("deposit.approveAndDeposit") : t("deposit.depositOnly")}
                    disabled={writesDisabled || txBusy || !generatedPack || !backupConfirmed}
                    onClick={() => void handleDeposit()}
                  />
                </section>
              ) : null}

              {/* ── Claim Tab ── */}
              {tab === "claim" ? (
                <section className="space-y-3">
                  <h3 className="text-sm font-semibold text-white">{t("claim.heading")}</h3>
                  <p className="text-xs leading-5 text-white/60">{t("claim.desc")}</p>
                  {vaultState && vaultState.curEpoch > vaultState.syncedEpoch ? (
                    <div className="flex flex-wrap items-center justify-between gap-2 rounded-[12px] border border-emerald-400/40 bg-emerald-500/10 p-3">
                      <span className="text-xs leading-5 text-[#D8FF8A]">{t("claim.syncPendingNotice")}</span>
                      <TxButton
                        type="button"
                        size="sm"
                        className="border-0 bg-gradient-to-r from-[#B8FF2C] via-[#4ADE80] to-[#10B981] font-semibold text-[#041008] hover:brightness-105"
                        state={txState}
                        idleLabel={t("claim.syncNowAction")}
                        disabled={writesDisabled || txBusy}
                        onClick={() => void handleSyncEpochs()}
                      />
                    </div>
                  ) : null}
                  <Alert tone="warning">{t("notices.reuseWarning")}</Alert>

                  <div className="space-y-2">
                    <label className="block text-xs text-white/70">{t("claim.packLabel")}</label>
                    <Input value={packInput} onChange={(e) => setPackInput(e.target.value)} placeholder={t("claim.packPlaceholder")} />
                    <label className="block text-xs text-white/70">{t("claim.passwordLabel")}</label>
                    <div className="relative">
                      <Input
                        type={showUnlockPassword ? "text" : "password"}
                        className="pr-10"
                        value={unlockPassword}
                        onChange={(e) => setUnlockPassword(e.target.value)}
                        placeholder={t("claim.passwordPlaceholder")}
                      />
                      <button
                        type="button"
                        aria-label={showUnlockPassword ? t("actions.hidePassword") : t("actions.showPassword")}
                        onClick={() => setShowUnlockPassword((prev) => !prev)}
                        className="absolute right-2.5 top-1/2 -translate-y-1/2 text-white/55 transition hover:text-[#B8FF2C]"
                      >
                        {showUnlockPassword ? <EyeOff className="h-4 w-4" aria-hidden="true" /> : <Eye className="h-4 w-4" aria-hidden="true" />}
                      </button>
                    </div>
                    <Button type="button" variant="outline" className="w-full gap-2 border-emerald-400/30 text-emerald-200 hover:bg-emerald-500/10" disabled={!vaultState || !packInput.trim() || !unlockPassword || unlockBusy} onClick={() => void handleUnlock()}>
                      <KeyRound className="h-4 w-4 shrink-0" aria-hidden="true" />
                      <span>{unlockBusy ? t("actions.confirming") : t("claim.unlockAction")}</span>
                    </Button>
                    {unlockError ? <Alert tone="danger">{unlockError}</Alert> : null}
                  </div>

                  {unlockedKeys.length > 0 ? (
                    <div className="space-y-3 border-t border-white/10 pt-3">
                      <DataRow label={t("claim.unlockedSummary")} value={withdrawOptions.length.toString()} />
                      {withdrawOptions.length === 0 ? (
                        <p className="text-xs text-white/55">{t("claim.noneFound")}</p>
                      ) : claimOptions.length === 0 ? (
                        <p className="text-xs text-white/55">{t("claim.noClaimable")}</p>
                      ) : (
                        <div className="space-y-2">
                          <div className="flex flex-wrap items-center justify-between gap-2">
                            <p className="text-xs text-white/70">{t("claim.epochGroupHint")}</p>
                            <div className="flex items-center gap-1.5">
                              <Button type="button" variant="outline" size="sm" onClick={selectBatchClaims}>
                                {t("claim.selectAllBatch")}
                              </Button>
                              {selectedClaims.length > 0 ? (
                                <Button type="button" variant="ghost" size="sm" onClick={() => setSelectedClaimKeys([])}>
                                  {t("claim.clearSelection")}
                                </Button>
                              ) : null}
                            </div>
                          </div>
                          <div className="space-y-2">
                            {claimOptions.map((item) => {
                              const checked = selectedClaimKeys.includes(item.key);
                              return (
                                <button
                                  key={item.key}
                                  type="button"
                                  disabled={item.claimed}
                                  onClick={() => toggleClaimSelection(item)}
                                  className={`flex w-full items-center justify-between gap-2 rounded-[10px] border px-3 py-2 text-left text-xs transition ${
                                    checked ? "border-emerald-400 bg-emerald-500/15" : "border-white/10 bg-black/25"
                                  } ${item.claimed ? "opacity-50" : "hover:border-emerald-400/50"}`}
                                >
                                  <span className="flex items-center gap-2">
                                    {checked ? (
                                      <CheckSquare className="h-4 w-4 shrink-0 text-[#B8FF2C]" aria-hidden="true" />
                                    ) : (
                                      <Square className="h-4 w-4 shrink-0 text-white/40" aria-hidden="true" />
                                    )}
                                    <span>{t("claim.capsuleLabel")} #{item.capsuleId} · {t("claim.epochLabel")} {item.epoch}</span>
                                  </span>
                                  <span className="flex items-center gap-2">
                                    <span>{vaultState && vaultState.quoteDecimals !== null ? `${formatTokenAmount(item.reward, vaultState.quoteDecimals)} ${vaultState.quoteSymbol}` : "—"}</span>
                                    <StatusBadge tone={item.claimed ? "neutral" : "success"}>{item.claimed ? t("claim.alreadyClaimed") : t("claim.claimable")}</StatusBadge>
                                  </span>
                                </button>
                              );
                            })}
                          </div>
                        </div>
                      )}

                      {selectedClaims.length > 0 ? (
                        <div className="space-y-3 rounded-[12px] border border-white/10 bg-black/25 p-3">
                          <div className="grid gap-2 text-xs sm:grid-cols-2">
                            <DataRow label={t("claim.selectedCountLabel")} value={`${selectedClaims.length} / 10`} />
                            <DataRow label={t("claim.totalRewardLabel")} value={vaultState && vaultState.quoteDecimals !== null ? `${formatTokenAmount(totalClaimReward, vaultState.quoteDecimals)} ${vaultState.quoteSymbol}` : "—"} />
                            <DataRow label={t("claim.rewardLabel")} value={vaultState && vaultState.quoteDecimals !== null ? `${formatTokenAmount(selectedClaims[0].reward, vaultState.quoteDecimals)} ${vaultState.quoteSymbol}` : "—"} />
                            <DataRow label={t("claim.ringLabel")} value={selectedClaims[0].ringIndices.length.toString()} />
                          </div>
                          {selectedClaims.length > 1 ? <Alert tone="warning">{t("notices.batchPrivacyNote")}</Alert> : null}
                          <div className="space-y-1">
                            <label className="block text-xs text-white/70">{t("claim.recipientLabel")}</label>
                            <Input value={recipientInput} onChange={(e) => setRecipientInput(e.target.value)} placeholder={t("claim.recipientPlaceholder")} />
                            {recipientInput.trim() && !validRecipient ? <p className="text-xs text-rose-400">{t("claim.recipientInvalid")}</p> : null}
                          </div>
                          <div className="space-y-1">
                            <label className="block text-xs text-white/70">{t("claim.feeBpsLabel")}</label>
                            <Input value={feeRaw} onChange={(e) => setFeeRaw(e.target.value)} placeholder="0" />
                            <p className="text-[11px] text-white/45">{t("claim.feeBpsHint")}</p>
                            {feeBps === null ? <p className="text-xs text-rose-400">{t("claim.feeInvalid")}</p> : null}
                          </div>
                          <p className="text-[11px] leading-5 text-white/55">{t("notices.gasLinkTip")}</p>
                          <TxButton
                            type="button"
                            className="w-full border-0 bg-gradient-to-r from-[#B8FF2C] via-[#4ADE80] to-[#10B981] font-semibold text-[#041008] hover:brightness-105"
                            state={txState}
                            idleLabel={selectedClaims.length > 1 ? `${t("claim.batchClaimAction")} (${selectedClaims.length})` : t("claim.claimAction")}
                            disabled={writesDisabled || txBusy || !validRecipient || feeBps === null}
                            onClick={() => void handleClaim()}
                          />
                        </div>
                      ) : null}
                    </div>
                  ) : null}
                </section>
              ) : null}

              {/* ── Withdraw Tab ── */}
              {tab === "withdraw" ? (
                <section className="space-y-3">
                  <h3 className="text-sm font-semibold text-white">{t("withdraw.heading")}</h3>
                  <p className="text-xs leading-5 text-white/60">{t("withdraw.desc")}</p>
                  {unlockedKeys.length === 0 ? (
                    <div className="space-y-2">
                      <Alert tone="warning">{t("withdraw.unlockHint")}</Alert>
                      <Button type="button" variant="outline" size="sm" onClick={() => setTab("claim")}>{t("tabs.claim")}</Button>
                    </div>
                  ) : withdrawOptions.length === 0 ? (
                    <p className="text-xs text-white/55">{t("withdraw.noMatured")}</p>
                  ) : (
                    <div className="space-y-3">
                      <div className="flex flex-wrap items-center justify-end gap-1.5">
                        <Button type="button" variant="outline" size="sm" onClick={selectBatchWithdraws}>
                          {t("withdraw.selectAllBatch")}
                        </Button>
                        {selectedWithdraws.length > 0 ? (
                          <Button type="button" variant="ghost" size="sm" onClick={() => setSelectedWithdrawIds([])}>
                            {t("claim.clearSelection")}
                          </Button>
                        ) : null}
                      </div>
                      <div className="space-y-2">
                        {withdrawOptions.map((item) => {
                          const checked = selectedWithdrawIds.includes(item.capsuleId);
                          const lockTarget = item.depositEpoch + (vaultState?.lockEpochs ?? 0);
                          const unlockEpoch = lockTarget + 1;
                          const remEpochs = vaultState ? Math.max(1, unlockEpoch - vaultState.curEpoch) : 1;
                          const remMin = vaultState ? Math.max(1, Math.ceil((remEpochs * vaultState.epochDuration) / 60)) : 1;
                          return (
                            <button
                              key={item.capsuleId}
                              type="button"
                              disabled={!item.matured || item.withdrawn}
                              onClick={() => toggleWithdrawSelection(item)}
                              className={`flex w-full items-center justify-between gap-2 rounded-[10px] border px-3 py-2 text-left text-xs transition ${
                                checked ? "border-emerald-400 bg-emerald-500/15" : "border-white/10 bg-black/25"
                              } ${!item.matured || item.withdrawn ? "opacity-50" : "hover:border-emerald-400/50"}`}
                            >
                              <span className="flex items-center gap-2">
                                {checked ? (
                                  <CheckSquare className="h-4 w-4 shrink-0 text-[#B8FF2C]" aria-hidden="true" />
                                ) : (
                                  <Square className="h-4 w-4 shrink-0 text-white/40" aria-hidden="true" />
                                )}
                                <span>{t("claim.capsuleLabel")} #{item.capsuleId}</span>
                              </span>
                              <span className="flex items-center gap-2">
                                <span>
                                  {item.withdrawn
                                    ? t("claim.alreadyClaimed")
                                    : item.matured
                                      ? t("withdraw.maturedStatus")
                                      : `${t("withdraw.lockedUntil")} ${lockTarget} (${t("withdraw.unlockCountdownPrefix")}${remMin}${t("withdraw.unlockCountdownSuffix")})`}
                                </span>
                                <StatusBadge tone={item.withdrawn ? "neutral" : item.matured ? "success" : "warning"}>
                                  {item.withdrawn ? t("claim.alreadyClaimed") : item.matured ? t("withdraw.maturedStatus") : `${t("withdraw.unlockCountdownPrefix")}${remMin}m`}
                                </StatusBadge>
                              </span>
                            </button>
                          );
                        })}
                      </div>

                      {selectedWithdraws.length > 0 ? (
                        <div className="space-y-3 rounded-[12px] border border-white/10 bg-black/25 p-3">
                          <div className="grid gap-2 text-xs sm:grid-cols-2">
                            <DataRow label={t("claim.selectedCountLabel")} value={`${selectedWithdraws.length} / 10`} />
                            <DataRow label={t("withdraw.totalPrincipalLabel")} value={vaultState ? `${formatTokenAmount(totalWithdrawPrincipal, vaultState.tokenDecimals)} ${vaultState.tokenSymbol}` : "—"} />
                            <DataRow label={t("withdraw.principalLabel")} value={vaultState ? `${formatTokenAmount(vaultState.ticketAmount, vaultState.tokenDecimals)} ${vaultState.tokenSymbol}` : "—"} />
                            <DataRow label={t("claim.ringLabel")} value={selectedWithdraws[0].ringIndices.length.toString()} />
                          </div>
                          {selectedWithdraws.length > 1 ? <Alert tone="warning">{t("notices.batchPrivacyNote")}</Alert> : null}
                          <div className="space-y-1">
                            <label className="block text-xs text-white/70">{t("withdraw.recipientLabel")}</label>
                            <Input value={recipientInput} onChange={(e) => setRecipientInput(e.target.value)} placeholder={t("withdraw.recipientPlaceholder")} />
                            {recipientInput.trim() && !validRecipient ? <p className="text-xs text-rose-400">{t("claim.recipientInvalid")}</p> : null}
                          </div>
                          <div className="space-y-1">
                            <label className="block text-xs text-white/70">{t("withdraw.feeBpsLabel")}</label>
                            <Input value={feeRaw} onChange={(e) => setFeeRaw(e.target.value)} placeholder="0" />
                            {feeBps === null ? <p className="text-xs text-rose-400">{t("withdraw.feeInvalid")}</p> : null}
                          </div>
                          <TxButton
                            type="button"
                            className="w-full border-0 bg-gradient-to-r from-[#B8FF2C] via-[#4ADE80] to-[#10B981] font-semibold text-[#041008] hover:brightness-105"
                            state={txState}
                            idleLabel={selectedWithdraws.length > 1 ? `${t("withdraw.batchWithdrawAction")} (${selectedWithdraws.length})` : t("withdraw.withdrawAction")}
                            disabled={writesDisabled || txBusy || !validRecipient || feeBps === null}
                            onClick={() => void handleWithdraw()}
                          />
                        </div>
                      ) : null}
                    </div>
                  )}
                </section>
              ) : null}
            </div>
          </div>

          {notice ? (
            <Alert tone="success">
              <div className="flex items-start gap-2">
                <CheckCircle2 className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
                <span>{notice}</span>
              </div>
            </Alert>
          ) : null}
          {error ? <Alert tone="danger">{error}</Alert> : null}

          <div className="flex flex-wrap gap-2">
            <Button variant="outline" size="sm" type="button" disabled={loading || txBusy} className="gap-1.5" onClick={() => { setLoading(true); void loadData(); }}>
              <RefreshCw className="h-3.5 w-3.5 shrink-0" aria-hidden="true" />
              <span>{t("actions.refresh")}</span>
            </Button>
            <TxButton variant="outline" size="sm" type="button" state={txState} idleLabel={t("actions.syncEpochs")} disabled={writesDisabled || txBusy || !vaultState || vaultState.syncedEpoch >= vaultState.curEpoch} onClick={() => void handleSyncEpochs()} />
          </div>

          <details className="border-t border-white/10 pt-3">
            <summary className="cursor-pointer text-sm text-white/75">{t("disclosures.summary")}</summary>
            <div className="mt-3 space-y-3 text-xs leading-6 text-white/60">
              <div>
                <p className="font-semibold text-white/85">{t("disclosures.rule1Title")}</p>
                <p>{t("disclosures.rule1Body")}</p>
              </div>
              <div>
                <p className="font-semibold text-white/85">{t("disclosures.rule2Title")}</p>
                <p>{t("disclosures.rule2Body")}</p>
              </div>
              <div>
                <p className="font-semibold text-white/85">{t("disclosures.rule3Title")}</p>
                <p>{t("disclosures.rule3Body")}</p>
              </div>
              <div>
                <p className="font-semibold text-white/85">{t("disclosures.rule4Title")}</p>
                <p>{t("disclosures.rule4Body")}</p>
              </div>
              <div>
                <p className="font-semibold text-white/85">{t("disclosures.rule5Title")}</p>
                <p>{t("disclosures.rule5Body")}</p>
              </div>
              <div className="space-y-2 border-t border-white/10 pt-3">
                <DataRow label={t("disclosures.labelQuote")} value={vaultState ? vaultState.quoteSymbol : "—"} />
                <DataRow label={t("disclosures.labelLock")} value={vaultState ? `${vaultState.lockEpochs} ${t("disclosures.epochsUnit")}` : "—"} />
                <DataRow label={t("disclosures.labelEpochLen")} value={vaultState ? `${vaultState.epochDuration} ${t("disclosures.secondsUnit")}` : "—"} />
                <DataRow label={t("disclosures.labelPaid")} value={paidDisplay} />
                <DataRow label={t("disclosures.labelCarry")} value={carryDisplay} />
                <DataRow label={t("disclosures.labelVault")} value={validVault ? <AddressLink address={context.vaultAddress} explorerBaseUrl={context.explorerBaseUrl} /> : "—"} />
                <DataRow label={t("disclosures.labelToken")} value={isNonZeroAddr(context.tokenAddress) ? <AddressLink address={context.tokenAddress} explorerBaseUrl={context.explorerBaseUrl} /> : "—"} />
                <DataRow label={t("disclosures.labelFactory")} value={isNonZeroAddr(context.factoryAddress) ? <AddressLink address={context.factoryAddress} explorerBaseUrl={context.explorerBaseUrl} /> : "—"} />
              </div>
            </div>
          </details>
        </CardContent>
      </Card>
    </div>
  );
}
