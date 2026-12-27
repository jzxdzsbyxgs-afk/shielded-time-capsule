// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test, console2} from "forge-std/Test.sol";
import {stdJson} from "forge-std/StdJson.sol";
import {BN254RingVerifier} from "src/BN254RingVerifier.sol";

contract BN254RingVerifierTest is Test {
    using stdJson for string;

    BN254RingVerifier internal verifier;
    string internal vectorsJson;

    function setUp() public {
        verifier = new BN254RingVerifier();
        vectorsJson = vm.readFile("test/vectors/ring_vectors.json");
    }

    function _loadVector(uint256 idx)
        internal
        view
        returns (
            string memory name,
            bytes32 seed,
            bytes32 msgHash,
            uint256[2] memory hPoint,
            uint256[2] memory keyImage,
            uint256[2][] memory ring,
            uint256 c0,
            uint256[] memory s
        )
    {
        string memory p = string.concat(".vectors[", vm.toString(idx), "]");
        name = vectorsJson.readString(string.concat(p, ".name"));
        seed = vectorsJson.readBytes32(string.concat(p, ".seed"));
        msgHash = vectorsJson.readBytes32(string.concat(p, ".msgHash"));

        uint256[] memory hArr = vectorsJson.readUintArray(string.concat(p, ".hPoint"));
        hPoint = [hArr[0], hArr[1]];

        uint256[] memory kiArr = vectorsJson.readUintArray(string.concat(p, ".keyImage"));
        keyImage = [kiArr[0], kiArr[1]];

        uint256 ringSize = vectorsJson.readUint(string.concat(p, ".ringSize"));
        ring = new uint256[2][](ringSize);
        for (uint256 j = 0; j < ringSize; ++j) {
            uint256[] memory pt = vectorsJson.readUintArray(string.concat(p, ".ring[", vm.toString(j), "]"));
            ring[j] = [pt[0], pt[1]];
        }

        c0 = vectorsJson.readUint(string.concat(p, ".c0"));
        s = vectorsJson.readUintArray(string.concat(p, ".s"));
    }

    function test_crossLanguage_allVectorsMatchAndVerify() public view {
        for (uint256 i = 0; i < 5; ++i) {
            (
                string memory name,
                bytes32 seed,
                bytes32 msgHash,
                uint256[2] memory hPoint,
                uint256[2] memory keyImage,
                uint256[2][] memory ring,
                uint256 c0,
                uint256[] memory s
            ) = _loadVector(i);

            // hashToCurve must match TS byte-for-byte
            (uint256 hx, uint256 hy) = verifier.hashToCurve(seed);
            assertEq(hx, hPoint[0], string.concat(name, ": hx mismatch"));
            assertEq(hy, hPoint[1], string.concat(name, ": hy mismatch"));
            assertEq(hy & 1, 0, string.concat(name, ": y must be canonical even"));

            uint256 gStart = gasleft();
            bool ok = verifier.verifyRingSignature(msgHash, hPoint, keyImage, ring, c0, s);
            uint256 gUsed = gStart - gasleft();
            assertTrue(ok, string.concat(name, ": verification failed"));
            console2.log(name, ring.length, gUsed);
        }
    }

    function test_crossLanguage_doubleSpendKeyImageIdentical() public view {
        uint256[] memory ki1 = vectorsJson.readUintArray(".dupCheck.first");
        uint256[] memory ki2 = vectorsJson.readUintArray(".dupCheck.second");
        assertEq(ki1[0], ki2[0]);
        assertEq(ki1[1], ki2[1]);
    }

    function test_rejectsTamperedInputs() public view {
        (, , bytes32 msgHash, uint256[2] memory hPoint, uint256[2] memory keyImage, uint256[2][] memory ring, uint256 c0, uint256[] memory s) =
            _loadVector(2); // m = 8

        // 1. Tampered msgHash (e.g. frontrunner modifies recipient or relayerFee)
        assertFalse(verifier.verifyRingSignature(bytes32(uint256(msgHash) ^ 1), hPoint, keyImage, ring, c0, s));

        // 2. Tampered c0
        assertFalse(verifier.verifyRingSignature(msgHash, hPoint, keyImage, ring, addmod(c0, 1, verifier.Q()), s));

        // 3. Tampered s[0]
        uint256[] memory badS = new uint256[](s.length);
        for (uint256 j = 0; j < s.length; ++j) badS[j] = s[j];
        badS[0] = addmod(badS[0], 1, verifier.Q());
        assertFalse(verifier.verifyRingSignature(msgHash, hPoint, keyImage, ring, c0, badS));

        // 4. Reordered ring members (breaks ringHash binding)
        uint256[2][] memory badRing = new uint256[2][](ring.length);
        for (uint256 j = 0; j < ring.length; ++j) badRing[j] = ring[j];
        uint256[2] memory tmp = badRing[0];
        badRing[0] = badRing[1];
        badRing[1] = tmp;
        assertFalse(verifier.verifyRingSignature(msgHash, hPoint, keyImage, badRing, c0, s));

        // 5. Wrong H point (e.g. withdraw H used on claim sig)
        (, , , uint256[2] memory withdrawH, , , , ) = _loadVector(4);
        assertFalse(verifier.verifyRingSignature(msgHash, withdrawH, keyImage, ring, c0, s));

        // 6. Scalar >= Q
        assertFalse(verifier.verifyRingSignature(msgHash, hPoint, keyImage, ring, verifier.Q(), s));
        badS[0] = verifier.Q();
        assertFalse(verifier.verifyRingSignature(msgHash, hPoint, keyImage, ring, c0, badS));

        // 7. Invalid points (infinity / off-curve)
        uint256[2] memory inf = [uint256(0), uint256(0)];
        uint256[2] memory offCurve = [uint256(1), uint256(3)];
        assertFalse(verifier.verifyRingSignature(msgHash, inf, keyImage, ring, c0, s));
        assertFalse(verifier.verifyRingSignature(msgHash, offCurve, keyImage, ring, c0, s));
        assertFalse(verifier.verifyRingSignature(msgHash, hPoint, inf, ring, c0, s));
        assertFalse(verifier.verifyRingSignature(msgHash, hPoint, offCurve, ring, c0, s));

        // 8. Empty ring / length mismatch
        uint256[2][] memory emptyRing = new uint256[2][](0);
        uint256[] memory emptyS = new uint256[](0);
        assertFalse(verifier.verifyRingSignature(msgHash, hPoint, keyImage, emptyRing, c0, emptyS));
        uint256[] memory shortS = new uint256[](s.length - 1);
        assertFalse(verifier.verifyRingSignature(msgHash, hPoint, keyImage, ring, c0, shortS));
    }

    function test_isValidPoint() public view {
        assertTrue(verifier.isValidPoint(1, 2));
        assertFalse(verifier.isValidPoint(0, 0));
        assertFalse(verifier.isValidPoint(1, 3));
        assertFalse(verifier.isValidPoint(verifier.P(), 2));
        assertFalse(verifier.isValidPoint(1, verifier.P()));
    }
}
