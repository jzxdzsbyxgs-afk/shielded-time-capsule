// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BN254RingVerifier} from "src/BN254RingVerifier.sol";

/// @notice Test-only BN254 Event-Oriented LSAG signer using EVM precompiles 0x06/0x07.
/// @dev Mirrors `ui/prover.ts` `signEpochLSAG` byte-for-byte for fast Foundry tests & fuzzing.
library LSAGSigner {
    uint256 internal constant Q = 0x30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001;
    uint256 internal constant GX = 1;
    uint256 internal constant GY = 2;

    function pubkeyFromSk(uint256 sk) internal view returns (uint256[2] memory pk) {
        (pk[0], pk[1]) = _ecMul(GX, GY, sk % Q);
    }

    function sign(
        bytes32 msgHash,
        uint256[2] memory hPoint,
        uint256[2][] memory ring,
        uint256 signerIndex,
        uint256 sk,
        bytes32 detSeed
    ) internal view returns (uint256[2] memory keyImage, uint256 c0, uint256[] memory s) {
        uint256 m = ring.length;
        require(m > 0 && signerIndex < m, "bad signer");

        (keyImage[0], keyImage[1]) = _ecMul(hPoint[0], hPoint[1], sk % Q);
        bytes32 ringHash = _computeRingHash(msgHash, hPoint, keyImage, ring);

        uint256[] memory c = new uint256[](m);
        s = new uint256[](m);

        uint256 alpha = (uint256(keccak256(abi.encodePacked("LSAG_ALPHA", detSeed, signerIndex))) % (Q - 1)) + 1;
        uint256 idx = (signerIndex + 1) % m;
        c[idx] = _stepChallenge(ringHash, alpha, hPoint);

        for (uint256 step = 0; step < m - 1; ++step) {
            uint256 sj = (uint256(keccak256(abi.encodePacked("LSAG_S", detSeed, idx))) % (Q - 1)) + 1;
            s[idx] = sj;
            uint256 nextIdx = (idx + 1) % m;
            c[nextIdx] = _linkChallenge(ringHash, hPoint, keyImage, ring[idx], c[idx], sj);
            idx = nextIdx;
        }

        uint256 prod = mulmod(c[signerIndex], sk % Q, Q);
        s[signerIndex] = addmod(alpha, Q - prod, Q);
        c0 = c[0];
    }

    function _computeRingHash(
        bytes32 msgHash,
        uint256[2] memory hPoint,
        uint256[2] memory keyImage,
        uint256[2][] memory ring
    ) private pure returns (bytes32) {
        uint256 m = ring.length;
        uint256[] memory flat = new uint256[](m * 2);
        for (uint256 j = 0; j < m; ++j) {
            flat[j * 2] = ring[j][0];
            flat[j * 2 + 1] = ring[j][1];
        }
        bytes32 pubHash = keccak256(abi.encodePacked(flat));
        return keccak256(abi.encodePacked(msgHash, hPoint[0], hPoint[1], keyImage[0], keyImage[1], pubHash));
    }

    function _stepChallenge(bytes32 ringHash, uint256 alpha, uint256[2] memory hPoint) private view returns (uint256) {
        (uint256 lx, uint256 ly) = _ecMul(GX, GY, alpha);
        (uint256 rx, uint256 ry) = _ecMul(hPoint[0], hPoint[1], alpha);
        return uint256(keccak256(abi.encodePacked(ringHash, lx, ly, rx, ry))) % Q;
    }

    function _linkChallenge(
        bytes32 ringHash,
        uint256[2] memory hPoint,
        uint256[2] memory keyImage,
        uint256[2] memory pk,
        uint256 cj,
        uint256 sj
    ) private view returns (uint256) {
        (uint256 lx, uint256 ly) = _ecMulAdd(GX, GY, sj, pk[0], pk[1], cj);
        (uint256 rx, uint256 ry) = _ecMulAdd(hPoint[0], hPoint[1], sj, keyImage[0], keyImage[1], cj);
        return uint256(keccak256(abi.encodePacked(ringHash, lx, ly, rx, ry))) % Q;
    }

    function _ecMulAdd(uint256 ax, uint256 ay, uint256 aS, uint256 bx, uint256 by, uint256 bS)
        private
        view
        returns (uint256 x, uint256 y)
    {
        (uint256 p1x, uint256 p1y) = _ecMul(ax, ay, aS);
        (uint256 p2x, uint256 p2y) = _ecMul(bx, by, bS);
        return _ecAdd(p1x, p1y, p2x, p2y);
    }

    function _ecAdd(uint256 x1, uint256 y1, uint256 x2, uint256 y2) private view returns (uint256 x, uint256 y) {
        uint256[4] memory input = [x1, y1, x2, y2];
        uint256[2] memory output;
        bool ok;
        assembly ("memory-safe") {
            ok := staticcall(gas(), 0x06, input, 0x80, output, 0x40)
        }
        require(ok, "ecAdd failed");
        return (output[0], output[1]);
    }

    function _ecMul(uint256 x1, uint256 y1, uint256 scalar) private view returns (uint256 x, uint256 y) {
        uint256[3] memory input = [x1, y1, scalar];
        uint256[2] memory output;
        bool ok;
        assembly ("memory-safe") {
            ok := staticcall(gas(), 0x07, input, 0x60, output, 0x40)
        }
        require(ok, "ecMul failed");
        return (output[0], output[1]);
    }
}
