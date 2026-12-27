// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title IBN254RingVerifier
/// @notice Stateless interface for BN254 G1 Event-Oriented LSAG (Epoch-LSAG) verification.
interface IBN254RingVerifier {
    function isValidPoint(uint256 x, uint256 y) external pure returns (bool);
    function hashToCurve(bytes32 seed) external view returns (uint256 x, uint256 y);
    function verifyRingSignature(
        bytes32 msgHash,
        uint256[2] calldata hPoint,
        uint256[2] calldata keyImage,
        uint256[2][] calldata ring,
        uint256 c0,
        uint256[] calldata s
    ) external view returns (bool);
}

/// @title BN254RingVerifier
/// @notice Pure on-chain BN254 G1 Event-Oriented LSAG verifier (Liu-Wei-Wong 2004).
/// @dev Uses EVM native precompiles: 0x05 (modexp), 0x06 (ecAdd), 0x07 (ecMul).
///      BN254 G1 has prime order Q (cofactor 1) and uses Type-3 asymmetric pairings,
///      so SXDH holds in G1 and no efficient G1 -> G2 map exists to link (P_j, H_e, I_e).
///      Deterministic hashToCurve MUST be called with a protocol-chosen seed so the
///      discrete log of H_e is unknown and provers cannot pick alternate counters.
contract BN254RingVerifier is IBN254RingVerifier {
    /// @notice BN254 base field prime p (p ≡ 3 mod 4).
    uint256 public constant P = 0x30644e72e131a029b85045b68181585d97816a916871ca8d3c208c16d87cfd47;

    /// @notice BN254 scalar field / G1 subgroup order q (cofactor = 1).
    uint256 public constant Q = 0x30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001;

    /// @notice Canonical BN254 G1 generator point G = (1, 2).
    uint256 public constant GX = 1;
    uint256 public constant GY = 2;

    /// @dev (P + 1) / 4 for square root computation modulo P (since P ≡ 3 mod 4).
    uint256 internal constant SQRT_EXP = 0x0c19139cb84c680a6e14116da060561765e05aa45a1c72a34f082305b61f3f52;

    /// @dev Maximum try-and-increment iterations for hashToCurve (~2^-256 failure chance).
    uint256 internal constant MAX_H2C_TRIES = 256;

    error HashToCurveFailed();
    error PrecompileFailed();

    /// @notice Returns true iff (x, y) is a valid non-infinity point on BN254 G1 (y^2 = x^3 + 3 mod P).
    function isValidPoint(uint256 x, uint256 y) public pure override returns (bool) {
        if (x == 0 && y == 0) return false;
        if (x >= P || y >= P) return false;
        uint256 lhs = mulmod(y, y, P);
        uint256 rhs = addmod(mulmod(mulmod(x, x, P), x, P), 3, P);
        return lhs == rhs;
    }

    /// @notice Deterministic try-and-increment hash-to-curve on BN254 G1.
    /// @dev Always starts at counter = 0 and selects the canonical even y-coordinate.
    ///      The discrete logarithm log_G(H) is unknown.
    function hashToCurve(bytes32 seed) public view override returns (uint256 x, uint256 y) {
        for (uint256 counter = 0; counter < MAX_H2C_TRIES; ++counter) {
            x = uint256(keccak256(abi.encodePacked(seed, counter))) % P;
            uint256 rhs = addmod(mulmod(mulmod(x, x, P), x, P), 3, P);
            y = _modExp(rhs, SQRT_EXP, P);
            if (mulmod(y, y, P) == rhs && (x != 0 || y != 0)) {
                if ((y & 1) == 1) {
                    y = P - y;
                }
                return (x, y);
            }
        }
        revert HashToCurveFailed();
    }

    /// @notice Verify an Event-Oriented LSAG ring signature over BN254 G1.
    /// @dev Signing / verification equations:
    ///        ringPubkeysHash = keccak256(abi.encodePacked(P_0.x, P_0.y, ..., P_{m-1}.x, P_{m-1}.y))
    ///        ringHash        = keccak256(abi.encodePacked(msgHash, H.x, H.y, I.x, I.y, ringPubkeysHash))
    ///        L_j             = s_j * G + c_j * P_j
    ///        R_j             = s_j * H + c_j * I
    ///        c_{j+1}         = keccak256(abi.encodePacked(ringHash, L_j.x, L_j.y, R_j.x, R_j.y)) mod Q
    ///      Signature is valid iff c_m == c_0.
    ///      Callers MUST enforce distinct ring members (e.g. strictly increasing indices) and
    ///      compute hPoint deterministically from the protocol event domain.
    function verifyRingSignature(
        bytes32 msgHash,
        uint256[2] calldata hPoint,
        uint256[2] calldata keyImage,
        uint256[2][] calldata ring,
        uint256 c0,
        uint256[] calldata s
    ) external view override returns (bool) {
        uint256 m = ring.length;
        if (m == 0 || m != s.length || c0 >= Q) return false;
        if (!isValidPoint(hPoint[0], hPoint[1])) return false;
        if (!isValidPoint(keyImage[0], keyImage[1])) return false;

        // Validate every ring public key and compute the full-ring binding hash.
        uint256[] memory flatCoords = new uint256[](m * 2);
        for (uint256 j = 0; j < m; ++j) {
            uint256 px = ring[j][0];
            uint256 py = ring[j][1];
            if (!isValidPoint(px, py)) return false;
            flatCoords[j * 2] = px;
            flatCoords[j * 2 + 1] = py;
        }
        bytes32 ringPubkeysHash = keccak256(abi.encodePacked(flatCoords));
        bytes32 ringHash = keccak256(
            abi.encodePacked(msgHash, hPoint[0], hPoint[1], keyImage[0], keyImage[1], ringPubkeysHash)
        );

        uint256 c = c0;
        for (uint256 j = 0; j < m; ++j) {
            uint256 sj = s[j];
            if (sj >= Q) return false;
            bool ok;
            (c, ok) = _nextChallenge(
                ringHash, hPoint, keyImage, flatCoords[j * 2], flatCoords[j * 2 + 1], c, sj
            );
            if (!ok) return false;
        }

        return c == c0;
    }

    function _nextChallenge(
        bytes32 ringHash,
        uint256[2] calldata hPoint,
        uint256[2] calldata keyImage,
        uint256 px,
        uint256 py,
        uint256 c,
        uint256 sj
    ) internal view returns (uint256 nextC, bool ok) {
        (uint256 lx, uint256 ly, bool okL) = _ecMulAdd(GX, GY, sj, px, py, c);
        if (!okL) return (0, false);
        (uint256 rx, uint256 ry, bool okR) = _ecMulAdd(hPoint[0], hPoint[1], sj, keyImage[0], keyImage[1], c);
        if (!okR) return (0, false);
        nextC = uint256(keccak256(abi.encodePacked(ringHash, lx, ly, rx, ry))) % Q;
        return (nextC, true);
    }

    function _ecMulAdd(uint256 ax, uint256 ay, uint256 aScalar, uint256 bx, uint256 by, uint256 bScalar)
        internal
        view
        returns (uint256 x, uint256 y, bool ok)
    {
        (uint256 p1x, uint256 p1y, bool ok1) = _ecMul(ax, ay, aScalar);
        if (!ok1) return (0, 0, false);
        (uint256 p2x, uint256 p2y, bool ok2) = _ecMul(bx, by, bScalar);
        if (!ok2) return (0, 0, false);
        return _ecAdd(p1x, p1y, p2x, p2y);
    }

    function _modExp(uint256 base, uint256 exponent, uint256 modulus) internal view returns (uint256 result) {
        uint256[6] memory input = [uint256(0x20), uint256(0x20), uint256(0x20), base, exponent, modulus];
        uint256[1] memory output;
        bool ok;
        assembly ("memory-safe") {
            ok := staticcall(gas(), 0x05, input, 0xc0, output, 0x20)
        }
        if (!ok) revert PrecompileFailed();
        return output[0];
    }

    function _ecAdd(uint256 x1, uint256 y1, uint256 x2, uint256 y2)
        internal
        view
        returns (uint256 x, uint256 y, bool ok)
    {
        uint256[4] memory input = [x1, y1, x2, y2];
        uint256[2] memory output;
        assembly ("memory-safe") {
            ok := staticcall(gas(), 0x06, input, 0x80, output, 0x40)
        }
        return (output[0], output[1], ok);
    }

    function _ecMul(uint256 x1, uint256 y1, uint256 scalar)
        internal
        view
        returns (uint256 x, uint256 y, bool ok)
    {
        uint256[3] memory input = [x1, y1, scalar];
        uint256[2] memory output;
        assembly ("memory-safe") {
            ok := staticcall(gas(), 0x07, input, 0x60, output, 0x40)
        }
        return (output[0], output[1], ok);
    }
}
