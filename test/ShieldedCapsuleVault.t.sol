// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/token/ERC20/ERC20.sol";
import {BN254RingVerifier} from "src/BN254RingVerifier.sol";
import {ShieldedCapsuleVault} from "src/ShieldedCapsuleVault.sol";
import {ShieldedCapsuleFactory} from "src/ShieldedCapsuleFactory.sol";
import {IPortalTypes} from "src/flap/IPortal.sol";
import {Distribution} from "src/flap/Distribution.sol";
import {LaunchVaultAddresses} from "src/flap/LaunchVaultAddresses.sol";
import {VaultUISchema, VaultDataSchema} from "src/flap/IVaultSchemas.sol";
import {LSAGSigner} from "test/helpers/LSAGSigner.sol";

contract MockToken is ERC20 {
    uint256 public feeBps;

    constructor(string memory name_, string memory symbol_, uint256 feeBps_) ERC20(name_, symbol_) {
        feeBps = feeBps_;
    }

    function mint(address to, uint256 amt) external {
        _mint(to, amt);
    }

    function _transfer(address from, address to, uint256 value) internal override {
        if (feeBps > 0 && from != address(0) && to != address(0)) {
            uint256 fee = (value * feeBps) / 10_000;
            super._transfer(from, address(0xdead), fee);
            super._transfer(from, to, value - fee);
        } else {
            super._transfer(from, to, value);
        }
    }
}

contract ShieldedCapsuleVaultTest is Test {
    uint256 internal constant TICKET = 100_000 ether;
    uint32 internal constant EPOCH_DUR = 300; // 5 minutes (testnet demo config)
    uint32 internal constant LOCK_EPOCHS = 3; // 15 minutes

    address internal hub = address(0xBEEF01);
    address internal guardian = address(0xBEEF02);
    address internal weth = address(0xBEEF03);
    address internal creator = address(0xC0DE01);
    address internal depositorA = address(0xA001);
    address internal depositorB = address(0xA002);
    address internal freshB = address(0xB001); // 0 BNB fresh wallet
    address internal freshC = address(0xB002); // 0 BNB fresh wallet
    address internal freshD = address(0xB003); // 0 BNB fresh wallet
    address internal relayer = address(0x9999);

    BN254RingVerifier internal verifier;
    ShieldedCapsuleFactory internal factory;
    MockToken internal taxToken;
    MockToken internal quoteErc20;
    ShieldedCapsuleVault internal vault;

    function setUp() public {
        vm.chainId(97);
        verifier = new BN254RingVerifier();
        factory = new ShieldedCapsuleFactory(weth, address(verifier));
        taxToken = new MockToken("Capsule Tax Token", "CAP", 0);
        quoteErc20 = new MockToken("Mock USDT", "mUSDT", 0);

        // Deploy vault via standalone initializer (proxy tests also covered via factory)
        vault = ShieldedCapsuleVault(payable(_deployVaultViaFactory(address(taxToken), address(0))));

        taxToken.mint(depositorA, 2_000_000 ether);
        taxToken.mint(depositorB, 2_000_000 ether);
        vm.deal(relayer, 1 ether);
    }

    function _deployVaultViaFactory(address token, address quote) internal returns (address deployed) {
        IPortalTypes.FeeConfig[] memory fees = new IPortalTypes.FeeConfig[](1);
        fees[0] = IPortalTypes.FeeConfig({
            feeType: IPortalTypes.FeeSlotType.VAULT,
            bps: 10_000,
            configData: abi.encode(
                IPortalTypes.FeeConfigVault({
                    vaultFactory: address(factory),
                    vaultData: abi.encode(TICKET, EPOCH_DUR, LOCK_EPOCHS)
                })
            )
        });
        IPortalTypes.CreateTaxTokenParams memory p;
        p.totalSupply = 1_000_000_000 ether;
        p.quoteToken = quote;
        p.feeConfigs = fees;
        Distribution memory d;

        vm.prank(LaunchVaultAddresses.hub());
        deployed = factory.newVault(token, creator, uint8(IPortalTypes.LaunchKind.DIRECT_V2_POOL_TAX), abi.encode(p, d));
    }

    function _makeKeys(uint256 seedBase, uint256 count)
        internal
        view
        returns (uint256[] memory sks, uint256[2][] memory pks)
    {
        sks = new uint256[](count);
        pks = new uint256[2][](count);
        for (uint256 i = 0; i < count; ++i) {
            sks[i] = (uint256(keccak256(abi.encodePacked("TEST_SK", seedBase, i))) % (verifier.Q() - 1)) + 1;
            pks[i] = LSAGSigner.pubkeyFromSk(sks[i]);
        }
    }

    function _depositBatch(address user, uint256[2][] memory pks) internal returns (uint256 firstId) {
        vm.startPrank(user);
        taxToken.approve(address(vault), pks.length * TICKET);
        firstId = vault.deposit(pks);
        vm.stopPrank();
    }

    function _buildRing(uint256[] memory indices) internal view returns (uint256[2][] memory ring) {
        ring = new uint256[2][](indices.length);
        for (uint256 i = 0; i < indices.length; ++i) {
            (uint256 px, uint256 py, ) = vault.getCapsule(indices[i]);
            ring[i] = [px, py];
        }
    }

    function _sendBnbTax(uint256 amount) internal {
        vm.deal(address(this), amount);
        (bool ok, ) = address(vault).call{value: amount}("");
        require(ok, "tax send failed");
    }

    // ── Factory & Schema Compliance ─────────────────────────────────────────

    function test_factoryPlV1SpecAndSchemas() public view {
        assertEq(factory.factorySpecVersion(), "pl-v1");
        assertTrue(factory.isQuoteTokenSupported(address(0)));
        assertTrue(factory.isQuoteTokenSupported(address(quoteErc20)));

        VaultDataSchema memory ds = factory.vaultDataSchema();
        assertEq(ds.fields.length, 3);
        assertFalse(ds.isArray);

        VaultUISchema memory us = vault.vaultUISchema();
        assertEq(us.methods.length, 4);
        assertTrue(bytes(vault.description()).length > 0);
        assertEq(vault.version(), "1.1.0");
    }

    function test_factoryRejectsNonHubAndBadVaultData() public {
        IPortalTypes.FeeConfig[] memory fees = new IPortalTypes.FeeConfig[](1);
        fees[0] = IPortalTypes.FeeConfig({
            feeType: IPortalTypes.FeeSlotType.VAULT,
            bps: 10_000,
            configData: abi.encode(
                IPortalTypes.FeeConfigVault({
                    vaultFactory: address(factory),
                    vaultData: abi.encode(TICKET, EPOCH_DUR, LOCK_EPOCHS)
                })
            )
        });
        IPortalTypes.CreateTaxTokenParams memory p;
        p.totalSupply = 1_000_000_000 ether;
        p.feeConfigs = fees;
        Distribution memory d;

        vm.expectRevert();
        factory.newVault(address(0x1234), creator, 0, abi.encode(p, d));

        // Bad padding in vaultData -> NonCanonicalVaultData
        fees[0].configData = abi.encode(
            IPortalTypes.FeeConfigVault({
                vaultFactory: address(factory),
                vaultData: abi.encodePacked(abi.encode(TICKET, EPOCH_DUR, LOCK_EPOCHS), uint256(1))
            })
        );
        p.feeConfigs = fees;
        vm.prank(LaunchVaultAddresses.hub());
        vm.expectRevert(ShieldedCapsuleFactory.NonCanonicalVaultData.selector);
        factory.newVault(address(0x1234), creator, 0, abi.encode(p, d));
    }

    function test_guardianOnlyBeaconUpgrade() public {
        address newImpl = address(new ShieldedCapsuleVault(address(verifier)));
        vm.prank(creator);
        vm.expectRevert();
        factory.upgradeVaultImplementation(newImpl);

        vm.prank(LaunchVaultAddresses.guardian());
        factory.upgradeVaultImplementation(newImpl);
        assertEq(factory.beaconImplementation(), newImpl);
    }

    // ── Core Lifecycle: Deposit -> 0-BNB Relayer Claim -> Replay Revert -> Withdraw ──

    function test_fullPrivacyLifecycle_nativeBnbWithZeroBnbRelayer() public {
        // Epoch 0: Revenue arrives when activeTickets == 0 -> rolls forward into carryForwardQuote
        _sendBnbTax(1 ether);

        // Epoch 0: Depositor A puts 4 capsules, Depositor B puts 4 capsules (8 total anonymity set)
        (uint256[] memory sksA, uint256[2][] memory pksA) = _makeKeys(1, 4);
        (, uint256[2][] memory pksB) = _makeKeys(2, 4);
        _depositBatch(depositorA, pksA);
        _depositBatch(depositorB, pksB);

        // Advance into Epoch 1 (capsules accrue starting Epoch 1!)
        vm.warp(block.timestamp + EPOCH_DUR);
        vault.syncEpochs(10);
        assertEq(vault.currentEpoch(), 1);
        assertEq(vault.totalActiveTickets(), 8);
        assertEq(vault.carryForwardQuote(), 1 ether);

        // Epoch 1: More BNB tax arrives (total pool for Epoch 1 = 1 + 3.000000000000000003 -> remainder 3 wei!)
        _sendBnbTax(3 ether + 3);

        // Advance into Epoch 2 -> Epoch 1 finalized
        vm.warp(block.timestamp + EPOCH_DUR);
        vault.syncEpochs(10);
        assertEq(vault.epochRewardPerTicket(1), 0.5 ether);
        assertEq(vault.carryForwardQuote(), 3); // exact 3 wei dust rolled forward!

        // Build 8-member ring [0..7], signer is capsule 2 (belongs to depositorA)
        uint256[] memory ringIdx = new uint256[](8);
        for (uint256 i = 0; i < 8; ++i) ringIdx[i] = i;
        uint256[2][] memory ring = _buildRing(ringIdx);

        (uint256 hx1, uint256 hy1) = vault.getClaimBasePoint(1);
        uint256 relayerFee = 0.01 ether; // 2%
        bytes32 claimMsg1 = keccak256(
            abi.encode(vault.DOMAIN_CLAIM(), block.chainid, address(vault), uint32(1), freshB, relayer, relayerFee)
        );
        (uint256[2] memory ki1, uint256 c0_1, uint256[] memory s1) =
            LSAGSigner.sign(claimMsg1, [hx1, hy1], ring, 2, sksA[2], keccak256("c1"));

        // Verify freshB starts at strictly 0 BNB
        assertEq(freshB.balance, 0);
        uint256 relayerBefore = relayer.balance;

        vm.prank(relayer);
        vault.claimDividend(1, ringIdx, ki1, c0_1, s1, freshB, relayer, relayerFee);

        assertEq(freshB.balance, 0.49 ether);
        assertEq(relayer.balance - relayerBefore, relayerFee);

        // Double-claim in same epoch MUST revert!
        vm.prank(relayer);
        vm.expectRevert(ShieldedCapsuleVault.KeyImageAlreadyUsed.selector);
        vault.claimDividend(1, ringIdx, ki1, c0_1, s1, freshB, relayer, relayerFee);

        // Frontrun / tampered recipient MUST revert!
        bytes32 fakeMsg = keccak256(
            abi.encode(vault.DOMAIN_CLAIM(), block.chainid, address(vault), uint32(1), freshC, relayer, relayerFee)
        );
        (uint256[2] memory kiOther, uint256 c0O, uint256[] memory sO) =
            LSAGSigner.sign(fakeMsg, [hx1, hy1], ring, 3, sksA[3], keccak256("c2"));
        vm.prank(relayer);
        vm.expectRevert(ShieldedCapsuleVault.InvalidRingSignature.selector);
        vault.claimDividend(1, ringIdx, kiOther, c0O, sO, freshB, relayer, relayerFee); // recipient swapped to freshB!

        // Wrong relayer MUST revert!
        vm.prank(freshC);
        vm.expectRevert(ShieldedCapsuleVault.UnauthorizedRelayer.selector);
        vault.claimDividend(1, ringIdx, kiOther, c0O, sO, freshC, relayer, relayerFee);

        // Excessive relayer fee (>10%) MUST revert!
        vm.prank(relayer);
        vm.expectRevert(ShieldedCapsuleVault.ExcessiveRelayerFee.selector);
        vault.claimDividend(1, ringIdx, kiOther, c0O, sO, freshC, relayer, 0.06 ether);

        // Epoch 2 revenue -> Claim Epoch 2 with same key to freshC (unlinkable key image!)
        _sendBnbTax(0.8 ether);
        vm.warp(block.timestamp + EPOCH_DUR); // Epoch 3
        vault.syncEpochs(10);
        (uint256 hx2, uint256 hy2) = vault.getClaimBasePoint(2);
        bytes32 claimMsg2 = keccak256(
            abi.encode(vault.DOMAIN_CLAIM(), block.chainid, address(vault), uint32(2), freshC, address(0), uint256(0))
        );
        (uint256[2] memory ki2, uint256 c0_2, uint256[] memory s2) =
            LSAGSigner.sign(claimMsg2, [hx2, hy2], ring, 2, sksA[2], keccak256("c3"));
        assertTrue(ki1[0] != ki2[0] || ki1[1] != ki2[1], "different epochs must have different key images");

        vm.prank(freshC);
        vault.claimDividend(2, ringIdx, ki2, c0_2, s2, freshC, address(0), 0);
        assertEq(freshC.balance, 0.1 ether);

        // Early withdraw at Epoch 3 (lockEpochs = 3, matured when currentEpoch > 3) MUST revert!
        (uint256 hwx, uint256 hwy) = vault.getWithdrawBasePoint();
        bytes32 wMsg = keccak256(
            abi.encode(vault.DOMAIN_WITHDRAW(), block.chainid, address(vault), uint32(0), freshD, relayer, uint256(0))
        );
        (uint256[2] memory kiW, uint256 c0W, uint256[] memory sW) =
            LSAGSigner.sign(wMsg, [hwx, hwy], ring, 2, sksA[2], keccak256("w1"));
        vm.prank(relayer);
        vm.expectRevert();
        vault.withdrawPrincipal(ringIdx, kiW, c0W, sW, freshD, relayer, 0);

        // Warp to Epoch 4 (matured!) -> active tickets drop to 0, claim for Epoch 4 impossible, withdraw succeeds!
        vm.warp(block.timestamp + EPOCH_DUR);
        vault.syncEpochs(10);
        assertEq(vault.currentEpoch(), 4);
        assertEq(vault.totalActiveTickets(), 0);

        // Anonymous principal withdrawal to freshD via relayer
        vm.prank(relayer);
        vault.withdrawPrincipal(ringIdx, kiW, c0W, sW, freshD, relayer, 0);
        assertEq(taxToken.balanceOf(freshD), TICKET);
        assertEq(vault.totalWithdrawnTickets(), 1);

        // Duplicate withdraw MUST revert!
        vm.prank(relayer);
        vm.expectRevert(ShieldedCapsuleVault.KeyImageAlreadyUsed.selector);
        vault.withdrawPrincipal(ringIdx, kiW, c0W, sW, freshD, relayer, 0);
    }

    function test_erc20QuoteRevenue_withZeroValueWakePing() public {
        MockToken ercTaxToken = new MockToken("ERC20 Quoted Token", "ECAP", 0);
        ercTaxToken.mint(depositorA, 2_000_000 ether);
        ShieldedCapsuleVault ercVault =
            ShieldedCapsuleVault(payable(_deployVaultViaFactory(address(ercTaxToken), address(quoteErc20))));

        (, uint256[2][] memory pks) = _makeKeys(10, 2);
        vm.startPrank(depositorA);
        ercTaxToken.approve(address(ercVault), 2 * TICKET);
        ercVault.deposit(pks);
        vm.stopPrank();

        vm.warp(block.timestamp + EPOCH_DUR);
        // Simulate Flap TaxProcessor ERC20 payout + zero-value wake ping
        quoteErc20.mint(address(ercVault), 200 ether);
        (bool pingOk, ) = address(ercVault).call{value: 0}("");
        assertTrue(pingOk);

        vm.warp(block.timestamp + EPOCH_DUR);
        ercVault.syncEpochs(10);
        assertEq(ercVault.epochRewardPerTicket(1), 100 ether);
    }

    function test_soloM1ColdStartExitAndDuplicatePubkeyReject() public {
        (uint256[] memory sks, uint256[2][] memory pks) = _makeKeys(77, 1);
        _depositBatch(depositorA, pks);

        // Duplicate pubkey MUST revert
        vm.startPrank(depositorA);
        taxToken.approve(address(vault), TICKET);
        vm.expectRevert(ShieldedCapsuleVault.DuplicatePublicKey.selector);
        vault.deposit(pks);
        vm.stopPrank();

        // Warp past maturity and exit with m = 1 ring (no stranded funds!)
        vm.warp(block.timestamp + EPOCH_DUR * (LOCK_EPOCHS + 1));
        vault.syncEpochs(10);

        uint256[] memory ringIdx = new uint256[](1);
        ringIdx[0] = 0;
        uint256[2][] memory ring = _buildRing(ringIdx);
        (uint256 hwx, uint256 hwy) = vault.getWithdrawBasePoint();
        bytes32 wMsg = keccak256(
            abi.encode(vault.DOMAIN_WITHDRAW(), block.chainid, address(vault), uint32(0), freshD, address(0), uint256(0))
        );
        (uint256[2] memory kiW, uint256 c0W, uint256[] memory sW) =
            LSAGSigner.sign(wMsg, [hwx, hwy], ring, 0, sks[0], keccak256("solo"));

        vm.prank(freshD);
        vault.withdrawPrincipal(ringIdx, kiW, c0W, sW, freshD, address(0), 0);
        assertEq(taxToken.balanceOf(freshD), TICKET);
    }

    function test_feeOnTransferTokenRejected() public {
        MockToken fotToken = new MockToken("FoT", "FOT", 300); // 3% transfer fee
        ShieldedCapsuleVault fotVault =
            ShieldedCapsuleVault(payable(_deployVaultViaFactory(address(fotToken), address(0))));
        fotToken.mint(depositorA, 200_000 ether);
        (, uint256[2][] memory pks) = _makeKeys(55, 1);

        vm.startPrank(depositorA);
        fotToken.approve(address(fotVault), TICKET);
        vm.expectRevert(
            abi.encodeWithSelector(ShieldedCapsuleVault.FeeOnTransferUnsupported.selector, TICKET, 97_000 ether)
        );
        fotVault.deposit(pks);
        vm.stopPrank();
    }

    function test_nonIncreasingRingIndicesRejected() public {
        (uint256[] memory sks, uint256[2][] memory pks) = _makeKeys(88, 2);
        _depositBatch(depositorA, pks);
        vm.warp(block.timestamp + EPOCH_DUR);
        _sendBnbTax(2 ether);
        vm.warp(block.timestamp + EPOCH_DUR);
        vault.syncEpochs(10);

        uint256[] memory dupIdx = new uint256[](2);
        dupIdx[0] = 0;
        dupIdx[1] = 0;
        uint256[2][] memory dummyRing = _buildRing(dupIdx);
        (uint256 hx, uint256 hy) = vault.getClaimBasePoint(1);
        bytes32 msgH = keccak256(
            abi.encode(vault.DOMAIN_CLAIM(), block.chainid, address(vault), uint32(1), freshB, address(0), uint256(0))
        );
        (uint256[2] memory ki, uint256 c0, uint256[] memory s) =
            LSAGSigner.sign(msgH, [hx, hy], dummyRing, 0, sks[0], keccak256("dupIdx"));

        vm.expectRevert(ShieldedCapsuleVault.RingIndicesNotStrictlyIncreasing.selector);
        vault.claimDividend(1, dupIdx, ki, c0, s, freshB, address(0), 0);
    }

    function test_batchDeposit30CapsulesAndReject51() public {
        taxToken.mint(depositorA, 6_000_000 ether);
        (, uint256[2][] memory pks30) = _makeKeys(300, 30);
        _depositBatch(depositorA, pks30);
        assertEq(vault.getCapsuleCount(), 30);
        assertEq(vault.totalDepositedTickets(), 30);

        (, uint256[2][] memory pks51) = _makeKeys(400, 51);
        vm.startPrank(depositorA);
        taxToken.approve(address(vault), 51 * TICKET);
        vm.expectRevert(ShieldedCapsuleVault.InvalidBatchSize.selector);
        vault.deposit(pks51);
        vm.stopPrank();
    }

    function test_longIdleSteppedSyncEpochs() public {
        (, uint256[2][] memory pks) = _makeKeys(99, 2);
        _depositBatch(depositorA, pks);
        _sendBnbTax(1 ether);

        // 200 epochs idle!
        vm.warp(block.timestamp + EPOCH_DUR * 200);
        vault.syncEpochs(64);
        assertEq(vault.lastSyncedEpoch(), 64);

        vault.syncEpochs(64);
        assertEq(vault.lastSyncedEpoch(), 128);

        vault.syncEpochs(100);
        assertEq(vault.lastSyncedEpoch(), 200);
        assertEq(vault.totalActiveTickets(), 0);
        assertEq(vault.epochRewardPerTicket(1), 0.5 ether);
        assertEq(vault.carryForwardQuote(), 0);
    }

    function testFuzz_dustConservationNeverOverpays(uint96 rev1, uint96 rev2, uint8 nCaps) public {
        uint256 count = bound(nCaps, 1, 10);
        uint256 r1 = bound(rev1, 0, 100 ether);
        uint256 r2 = bound(rev2, 0, 100 ether);

        (, uint256[2][] memory pks) = _makeKeys(uint256(keccak256(abi.encode(count, r1, r2))), count);
        taxToken.mint(depositorA, count * TICKET);
        _depositBatch(depositorA, pks);

        vm.warp(block.timestamp + EPOCH_DUR);
        if (r1 > 0) _sendBnbTax(r1);
        vm.warp(block.timestamp + EPOCH_DUR);
        if (r2 > 0) _sendBnbTax(r2);
        vm.warp(block.timestamp + EPOCH_DUR);
        vault.syncEpochs(10);

        uint256 allocated = (vault.epochRewardPerTicket(1) + vault.epochRewardPerTicket(2)) * count;
        assertEq(allocated + vault.carryForwardQuote(), r1 + r2);
        assertLe(allocated, address(vault).balance);
    }

    function test_batchClaimDividend_and_duplicateRejection() public {
        (uint256[] memory sks, uint256[2][] memory pks) = _makeKeys(500, 10);
        _depositBatch(depositorA, pks);

        vm.warp(block.timestamp + EPOCH_DUR);
        _sendBnbTax(100 ether);
        vm.warp(block.timestamp + EPOCH_DUR);
        vault.syncEpochs(10);

        uint256 rewardPerCap = vault.epochRewardPerTicket(1);
        assertEq(rewardPerCap, 10 ether);

        uint256[] memory ringIndices = new uint256[](8);
        for (uint256 j = 0; j < 8; ++j) {
            ringIndices[j] = j;
        }
        uint256[2][] memory ring = _buildRing(ringIndices);
        (uint256 hx, uint256 hy) = vault.getClaimBasePoint(1);
        uint256 feePerCap = rewardPerCap / 100; // 1% relayer fee = 0.1 ether
        bytes32 msgHash = keccak256(
            abi.encode(vault.DOMAIN_CLAIM(), block.chainid, address(vault), uint32(1), freshB, relayer, feePerCap)
        );

        ShieldedCapsuleVault.RingProof[] memory proofs = new ShieldedCapsuleVault.RingProof[](5);
        for (uint256 i = 0; i < 5; ++i) {
            (uint256[2] memory ki, uint256 c0, uint256[] memory s) =
                LSAGSigner.sign(msgHash, [hx, hy], ring, i, sks[i], bytes32(700 + i));
            proofs[i] = ShieldedCapsuleVault.RingProof({ringIndices: ringIndices, keyImage: ki, c0: c0, s: s});
        }

        uint256 relayerBalBefore = relayer.balance;
        vm.prank(relayer);
        vault.claimDividendBatch(1, proofs, freshB, relayer, feePerCap);

        assertEq(freshB.balance, 49.5 ether);
        assertEq(relayer.balance - relayerBalBefore, 0.5 ether);
        assertEq(vault.totalPaidQuote(), 50 ether);

        // Replaying the same batch must revert with KeyImageAlreadyUsed
        vm.prank(relayer);
        vm.expectRevert(ShieldedCapsuleVault.KeyImageAlreadyUsed.selector);
        vault.claimDividendBatch(1, proofs, freshB, relayer, feePerCap);

        // Duplicate key image inside the same batch must revert
        ShieldedCapsuleVault.RingProof[] memory dupProofs = new ShieldedCapsuleVault.RingProof[](2);
        (uint256[2] memory ki5, uint256 c5, uint256[] memory s5) =
            LSAGSigner.sign(msgHash, [hx, hy], ring, 5, sks[5], bytes32(uint256(801)));
        dupProofs[0] = ShieldedCapsuleVault.RingProof({ringIndices: ringIndices, keyImage: ki5, c0: c5, s: s5});
        dupProofs[1] = ShieldedCapsuleVault.RingProof({ringIndices: ringIndices, keyImage: ki5, c0: c5, s: s5});
        vm.prank(relayer);
        vm.expectRevert(ShieldedCapsuleVault.KeyImageAlreadyUsed.selector);
        vault.claimDividendBatch(1, dupProofs, freshB, relayer, feePerCap);

        // > MAX_BATCH_CLAIM (11 proofs) must revert with InvalidBatchSize
        ShieldedCapsuleVault.RingProof[] memory tooMany = new ShieldedCapsuleVault.RingProof[](11);
        vm.expectRevert(ShieldedCapsuleVault.InvalidBatchSize.selector);
        vault.claimDividendBatch(1, tooMany, freshB, address(0), 0);
    }

    function test_batchWithdrawPrincipal_and_duplicateRejection() public {
        (uint256[] memory sks, uint256[2][] memory pks) = _makeKeys(600, 10);
        _depositBatch(depositorA, pks);

        // Warp past lock expiry (epoch > 0 + 3)
        vm.warp(block.timestamp + EPOCH_DUR * (LOCK_EPOCHS + 2));

        uint256[] memory ringIndices = new uint256[](8);
        for (uint256 j = 0; j < 8; ++j) {
            ringIndices[j] = j;
        }
        uint256[2][] memory ring = _buildRing(ringIndices);
        (uint256 hx, uint256 hy) = vault.getWithdrawBasePoint();
        bytes32 msgHash = keccak256(
            abi.encode(vault.DOMAIN_WITHDRAW(), block.chainid, address(vault), uint32(0), freshC, address(0), uint256(0))
        );

        ShieldedCapsuleVault.RingProof[] memory proofs = new ShieldedCapsuleVault.RingProof[](5);
        for (uint256 i = 0; i < 5; ++i) {
            (uint256[2] memory ki, uint256 c0, uint256[] memory s) =
                LSAGSigner.sign(msgHash, [hx, hy], ring, i, sks[i], bytes32(900 + i));
            proofs[i] = ShieldedCapsuleVault.RingProof({ringIndices: ringIndices, keyImage: ki, c0: c0, s: s});
        }

        vault.withdrawPrincipalBatch(proofs, freshC, address(0), 0);
        assertEq(taxToken.balanceOf(freshC), 5 * TICKET);
        assertEq(vault.totalWithdrawnTickets(), 5);

        // Replaying the same batch withdrawal must revert with KeyImageAlreadyUsed
        vm.expectRevert(ShieldedCapsuleVault.KeyImageAlreadyUsed.selector);
        vault.withdrawPrincipalBatch(proofs, freshC, address(0), 0);
    }
}
