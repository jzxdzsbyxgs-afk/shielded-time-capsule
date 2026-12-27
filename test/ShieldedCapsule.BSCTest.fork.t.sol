// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20} from "@openzeppelin/token/ERC20/IERC20.sol";
import {LibClone} from "solady/utils/LibClone.sol";
import {Strings} from "@openzeppelin/utils/Strings.sol";

import {IPortalTypes} from "src/flap/IPortal.sol";
import {Distribution} from "src/flap/Distribution.sol";
import {BN254RingVerifier} from "src/BN254RingVerifier.sol";
import {ShieldedCapsuleVault} from "src/ShieldedCapsuleVault.sol";
import {ShieldedCapsuleFactory} from "src/ShieldedCapsuleFactory.sol";
import {ForkBase} from "test/ForkBase.sol";
import {ForkAddresses} from "test/ForkAddresses.sol";
import {LSAGSigner} from "test/helpers/LSAGSigner.sol";

/// @notice End-to-end live BSC Testnet (Chain ID 97) fork test against the real Flap Pool Launch Portal.
///         Skips automatically if `BSC_TESTNET_RPC_URL` is not set.
contract ShieldedCapsuleBSCTestForkTest is ForkBase {
    uint256 internal constant TICKET = 100_000 ether;
    uint32 internal constant EPOCH_DUR = 300; // 5m demo epoch
    uint32 internal constant LOCK_EPOCHS = 3; // 15m demo lock

    address internal freshB = address(uint160(0xB00B0001));
    address internal freshD = address(uint160(0xB00B0002));
    address internal relayer = address(uint160(0xC0DE9999));

    function _addrs() internal pure override returns (ForkAddresses.Addrs memory) {
        return ForkAddresses.bscTest();
    }

    function test_endToEnd_flapPoolLaunchWithShieldedCapsule() public {
        // Test directly against live BSC Testnet Portal (NO admin prank / NO factory whitelist)!
        // Note: ForkBase.setUp() paused the Portal on our local fork, so unpause to restore live Testnet open state.
        _unpause();

        BN254RingVerifier verifier = new BN254RingVerifier();
        ShieldedCapsuleFactory factory = new ShieldedCapsuleFactory(wbnb, address(verifier));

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
        p.name = "Shielded Time Capsule Demo";
        p.symbol = "STCDEMO";
        p.meta = "bafkreig4y5nwb4izyilbbmiydumvkld446d4k7j4ohg3x3q2lfel3fo4yq";
        p.totalSupply = 1_000_000_000 ether;
        p.salt = _mineSalt("shielded-time-capsule-v1");
        p.poolQuote = 10 ether;
        p.poolToken = 1_000_000_000 ether;
        p.buyTaxRate = 300;
        p.sellTaxRate = 500;
        p.taxDuration = 30 days;
        p.antiFarmerDuration = 1 days;
        p.feeConfigs = fees;
        Distribution memory d;
        IPortalTypes.CreatorBuyParams memory noBuy;

        vm.prank(creator);
        (address token, ) = portal.launchTaxTokenV2{value: 10 ether}(p, d, noBuy);

        (address vaultAddr, address vaultFactoryAddr) = portal.getLaunchVault(token);
        assertEq(vaultFactoryAddr, address(factory), "factory recorded by live Portal");
        assertEq(
            vaultAddr,
            LibClone.predictDeterministicAddressERC1967BeaconProxy(
                factory.beacon(), bytes32(uint256(uint160(token))), address(factory)
            ),
            "deterministic beacon proxy address"
        );

        ShieldedCapsuleVault vault = ShieldedCapsuleVault(payable(vaultAddr));

        // Move past the anti-farmer window first (Epoch 0 stays clean for deposit).
        vm.warp(vm.getBlockTimestamp() + 601);
        vault.syncEpochs(10);
        uint32 depEpoch = vault.currentEpoch();

        // 1. Alice buys tokens on real PancakeSwap V2 to obtain >= 4 capsules
        _buyWithFreshDeadline(token, alice, 1 ether);
        assertGe(IERC20(token).balanceOf(alice), 4 * TICKET, "alice holds at least 4 capsules");

        // 2. Deposit 4 capsules in `depEpoch` using independent BN254 keys
        uint256[] memory sks = new uint256[](4);
        uint256[2][] memory pks = new uint256[2][](4);
        for (uint256 i = 0; i < 4; ++i) {
            sks[i] = (uint256(keccak256(abi.encodePacked("FORK_SK", i))) % (verifier.Q() - 1)) + 1;
            pks[i] = LSAGSigner.pubkeyFromSk(sks[i]);
        }
        vm.startPrank(alice);
        IERC20(token).approve(vaultAddr, 4 * TICKET);
        vault.deposit(pks);
        vm.stopPrank();
        assertEq(vault.getCapsuleCount(), 4, "4 capsules registered");

        // 3. Move to `depEpoch + 1` and generate real PancakeSwap V2 trading tax -> dispatched to vault
        vm.warp(vm.getBlockTimestamp() + EPOCH_DUR);
        vault.syncEpochs(10);
        uint32 taxEpoch = depEpoch + 1;
        assertEq(vault.currentEpoch(), taxEpoch, "now in tax epoch");
        _generateTaxNoWarp(token);
        assertGt(vault.totalReceivedQuote(), 0, "live Flap TaxProcessor routed BNB to vault");

        // 4. Finalize `taxEpoch` -> move to `taxEpoch + 1`
        vm.warp(vm.getBlockTimestamp() + EPOCH_DUR);
        vault.syncEpochs(10);
        uint256 reward = vault.epochRewardPerTicket(taxEpoch);
        assertGt(reward, 0, "tax epoch dividend calculated");

        // 5. Claim `taxEpoch` anonymously to strictly 0-BNB freshB via relayer
        uint256[] memory ringIdx = new uint256[](4);
        uint256[2][] memory ring = new uint256[2][](4);
        for (uint256 i = 0; i < 4; ++i) {
            ringIdx[i] = i;
            ring[i] = pks[i];
        }
        (uint256 hx, uint256 hy) = vault.getClaimBasePoint(taxEpoch);
        uint256 relayerFee = reward / 50; // 2%
        bytes32 claimMsg = keccak256(
            abi.encode(vault.DOMAIN_CLAIM(), block.chainid, vaultAddr, taxEpoch, freshB, relayer, relayerFee)
        );
        (uint256[2] memory ki, uint256 c0, uint256[] memory s) =
            LSAGSigner.sign(claimMsg, [hx, hy], ring, 1, sks[1], keccak256("fork-claim"));

        vm.deal(relayer, 1 ether);
        assertEq(freshB.balance, 0);
        vm.prank(relayer);
        vault.claimDividend(taxEpoch, ringIdx, ki, c0, s, freshB, relayer, relayerFee);
        assertEq(freshB.balance, reward - relayerFee, "0-BNB freshB received net BNB dividend");

        // 6. Duplicate claim MUST revert
        vm.prank(relayer);
        vm.expectRevert(ShieldedCapsuleVault.KeyImageAlreadyUsed.selector);
        vault.claimDividend(taxEpoch, ringIdx, ki, c0, s, freshB, relayer, relayerFee);

        // 7. Warp past lock maturity and withdraw principal anonymously to freshD via relayer
        vm.warp(vm.getBlockTimestamp() + EPOCH_DUR * LOCK_EPOCHS);
        vault.syncEpochs(10);
        (uint256 hwx, uint256 hwy) = vault.getWithdrawBasePoint();
        bytes32 wMsg = keccak256(
            abi.encode(vault.DOMAIN_WITHDRAW(), block.chainid, vaultAddr, uint32(0), freshD, relayer, uint256(0))
        );
        (uint256[2] memory kiW, uint256 c0W, uint256[] memory sW) =
            LSAGSigner.sign(wMsg, [hwx, hwy], ring, 1, sks[1], keccak256("fork-withdraw"));

        vm.prank(relayer);
        vault.withdrawPrincipal(ringIdx, kiW, c0W, sW, freshD, relayer, 0);
        assertEq(IERC20(token).balanceOf(freshD), TICKET, "freshD received exact principal");
    }

    function test_endToEnd_flapPoolLaunchWithFreeTestUsd_01tBnbBudget() public {
        _unpause();
        address testUsd = 0x190C989D5665a0e404B444b53CAE9AbCfb600157;
        address lowGasCreator = address(uint160(0xC0DE0099));
        vm.deal(lowGasCreator, 0.1 ether); // exact Alan budget: only 0.1 tBNB!

        BN254RingVerifier verifier = new BN254RingVerifier();
        ShieldedCapsuleFactory factory = new ShieldedCapsuleFactory(wbnb, address(verifier));

        uint256 poolQuote = 1000 ether; // free-mint test USD
        vm.startPrank(lowGasCreator);
        (bool okMint, ) = testUsd.call(abi.encodeWithSignature("mint(address,uint256)", lowGasCreator, 50_000 ether));
        require(okMint, "free USD mint failed");
        IERC20(testUsd).approve(portalAddr, poolQuote);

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
        p.name = "Shielded Time Capsule USD Demo";
        p.symbol = "STCU";
        p.meta = "bafkreig4y5nwb4izyilbbmiydumvkld446d4k7j4ohg3x3q2lfel3fo4yq";
        p.totalSupply = 1_000_000_000 ether;
        p.salt = _mineSalt("shielded-time-capsule-usd-v1");
        p.quoteToken = testUsd;
        p.poolQuote = poolQuote;
        p.poolToken = 1_000_000_000 ether;
        p.buyTaxRate = 300;
        p.sellTaxRate = 500;
        p.taxDuration = 30 days;
        p.antiFarmerDuration = 1 days;
        p.feeConfigs = fees;
        Distribution memory d;
        IPortalTypes.CreatorBuyParams memory noBuy;

        (address token, ) = portal.launchTaxTokenV2{value: 0}(p, d, noBuy);
        vm.stopPrank();

        assertEq(uint16(uint160(token)), 0x7777, "token ends with 7777");
        (address vaultAddr, address vaultFactoryAddr) = portal.getLaunchVault(token);
        assertEq(vaultFactoryAddr, address(factory), "live Portal bound our factory");
        ShieldedCapsuleVault vault = ShieldedCapsuleVault(payable(vaultAddr));
        assertEq(vault.quoteToken(), testUsd, "vault tracks free-mint USD");

        // Advance past anti-farmer window
        vm.warp(vm.getBlockTimestamp() + 601);
        vault.syncEpochs(10);
        uint32 depEpoch = vault.currentEpoch();

        // Buy >= 400,000 tokens using free-mint USD on real PancakeSwap V2
        _swapUsdForTokens(testUsd, token, lowGasCreator, 200 ether);
        assertGe(IERC20(token).balanceOf(lowGasCreator), 4 * TICKET, "creator holds >= 4 capsules");

        // Deposit 4 capsules
        uint256[] memory sks = new uint256[](4);
        uint256[2][] memory pks = new uint256[2][](4);
        for (uint256 i = 0; i < 4; ++i) {
            sks[i] = (uint256(keccak256(abi.encodePacked("USD_FORK_SK", i))) % (verifier.Q() - 1)) + 1;
            pks[i] = LSAGSigner.pubkeyFromSk(sks[i]);
        }
        vm.startPrank(lowGasCreator);
        IERC20(token).approve(vaultAddr, 4 * TICKET);
        vault.deposit(pks);
        vm.stopPrank();

        // Next epoch: generate real USD trading tax -> TaxProcessor.dispatch() -> vault wake ping
        vm.warp(vm.getBlockTimestamp() + EPOCH_DUR);
        vault.syncEpochs(10);
        uint32 taxEpoch = depEpoch + 1;
        _generateUsdTaxNoWarp(testUsd, token, lowGasCreator);
        assertGt(vault.totalReceivedQuote(), 0, "real USD tax routed to vault");

        // Finalize & claim anonymously to strictly 0-BNB freshB via relayer
        vm.warp(vm.getBlockTimestamp() + EPOCH_DUR);
        vault.syncEpochs(10);
        uint256 reward = vault.epochRewardPerTicket(taxEpoch);
        assertGt(reward, 0, "USD epoch dividend > 0");

        uint256[] memory ringIdx = new uint256[](4);
        uint256[2][] memory ring = new uint256[2][](4);
        for (uint256 i = 0; i < 4; ++i) {
            ringIdx[i] = i;
            ring[i] = pks[i];
        }
        (uint256 hx, uint256 hy) = vault.getClaimBasePoint(taxEpoch);
        uint256 relayerFee = reward / 50;
        bytes32 claimMsg = keccak256(
            abi.encode(vault.DOMAIN_CLAIM(), block.chainid, vaultAddr, taxEpoch, freshB, relayer, relayerFee)
        );
        (uint256[2] memory ki, uint256 c0, uint256[] memory s) =
            LSAGSigner.sign(claimMsg, [hx, hy], ring, 2, sks[2], keccak256("usd-fork-claim"));

        vm.deal(relayer, 0.1 ether);
        assertEq(freshB.balance, 0);
        assertEq(IERC20(testUsd).balanceOf(freshB), 0);
        vm.prank(relayer);
        vault.claimDividend(taxEpoch, ringIdx, ki, c0, s, freshB, relayer, relayerFee);
        assertEq(IERC20(testUsd).balanceOf(freshB), reward - relayerFee, "0-BNB freshB received net USD dividend");

        // Duplicate claim MUST revert
        vm.prank(relayer);
        vm.expectRevert(ShieldedCapsuleVault.KeyImageAlreadyUsed.selector);
        vault.claimDividend(taxEpoch, ringIdx, ki, c0, s, freshB, relayer, relayerFee);

        // Mature & withdraw principal to freshD
        vm.warp(vm.getBlockTimestamp() + EPOCH_DUR * LOCK_EPOCHS);
        vault.syncEpochs(10);
        (uint256 hwx, uint256 hwy) = vault.getWithdrawBasePoint();
        bytes32 wMsg = keccak256(
            abi.encode(vault.DOMAIN_WITHDRAW(), block.chainid, vaultAddr, uint32(0), freshD, relayer, uint256(0))
        );
        (uint256[2] memory kiW, uint256 c0W, uint256[] memory sW) =
            LSAGSigner.sign(wMsg, [hwx, hwy], ring, 2, sks[2], keccak256("usd-fork-withdraw"));
        vm.prank(relayer);
        vault.withdrawPrincipal(ringIdx, kiW, c0W, sW, freshD, relayer, 0);
        assertEq(IERC20(token).balanceOf(freshD), TICKET, "freshD received principal");
    }

    function _swapUsdForTokens(address usd, address token, address user, uint256 amountIn) internal {
        vm.startPrank(user);
        IERC20(usd).approve(v2Router, amountIn);
        address[] memory path = new address[](2);
        path[0] = usd;
        path[1] = token;
        (bool ok, ) = v2Router.call(
            abi.encodeWithSignature(
                "swapExactTokensForTokensSupportingFeeOnTransferTokens(uint256,uint256,address[],address,uint256)",
                amountIn,
                0,
                path,
                user,
                vm.getBlockTimestamp() + 600
            )
        );
        vm.stopPrank();
        require(ok, "usd->token swap failed");
    }

    function _swapTokensForUsd(address usd, address token, address user, uint256 amountIn) internal {
        vm.startPrank(user);
        IERC20(token).approve(v2Router, amountIn);
        address[] memory path = new address[](2);
        path[0] = token;
        path[1] = usd;
        (bool ok, ) = v2Router.call(
            abi.encodeWithSignature(
                "swapExactTokensForTokensSupportingFeeOnTransferTokens(uint256,uint256,address[],address,uint256)",
                amountIn,
                0,
                path,
                user,
                vm.getBlockTimestamp() + 600
            )
        );
        vm.stopPrank();
        require(ok, "token->usd swap failed");
    }

    function _generateUsdTaxNoWarp(address usd, address token, address user) internal {
        (bool okP, bytes memory dataP) = token.staticcall(abi.encodeWithSignature("taxProcessor()"));
        require(okP, "no taxProcessor");
        address proc = abi.decode(dataP, (address));

        _swapUsdForTokens(usd, token, user, 4000 ether);
        for (uint256 i; i < 60; ++i) {
            if (_taxLiquidated(proc)) break;
            uint256 sellAmt = IERC20(token).balanceOf(user) * 25 / 100;
            if (sellAmt == 0) break;
            uint256 before_ = IERC20(usd).balanceOf(user);
            _swapTokensForUsd(usd, token, user, sellAmt);
            uint256 proceeds = IERC20(usd).balanceOf(user) - before_;
            if (proceeds > 0) _swapUsdForTokens(usd, token, user, proceeds * 90 / 100);
        }
        assertTrue(_taxLiquidated(proc), "USD tax never liquidated");
        (bool okD, ) = proc.call(abi.encodeWithSignature("dispatch()"));
        require(okD, "dispatch failed");
    }

    function _buyWithFreshDeadline(address token, address buyer, uint256 bnb) internal {
        address[] memory path = new address[](2);
        path[0] = wbnb;
        path[1] = token;
        vm.prank(buyer);
        (bool ok, ) = v2Router.call{value: bnb}(
            abi.encodeWithSignature(
                "swapExactETHForTokensSupportingFeeOnTransferTokens(uint256,address[],address,uint256)",
                0,
                path,
                buyer,
                vm.getBlockTimestamp() + 600
            )
        );
        require(ok, "buy failed");
    }

    function _sellWithFreshDeadline(address token, address seller, uint256 amount) internal {
        vm.prank(seller);
        IERC20(token).approve(v2Router, amount);
        address[] memory path = new address[](2);
        path[0] = token;
        path[1] = wbnb;
        vm.prank(seller);
        (bool ok, ) = v2Router.call(
            abi.encodeWithSignature(
                "swapExactTokensForETHSupportingFeeOnTransferTokens(uint256,uint256,address[],address,uint256)",
                amount,
                0,
                path,
                seller,
                vm.getBlockTimestamp() + 600
            )
        );
        require(ok, "sell failed");
    }

    function _generateTaxNoWarp(address token) internal {
        (bool okP, bytes memory dataP) = token.staticcall(abi.encodeWithSignature("taxProcessor()"));
        require(okP, "no taxProcessor");
        address proc = abi.decode(dataP, (address));

        _buyWithFreshDeadline(token, trader, 40 ether);
        for (uint256 i; i < 80; ++i) {
            if (_taxLiquidated(proc)) break;
            uint256 sellAmt = IERC20(token).balanceOf(trader) * 30 / 100;
            if (sellAmt == 0) break;
            uint256 before_ = trader.balance;
            _sellWithFreshDeadline(token, trader, sellAmt);
            uint256 proceeds = trader.balance - before_;
            if (proceeds > 0) _buyWithFreshDeadline(token, trader, proceeds * 90 / 100);
        }
        assertTrue(_taxLiquidated(proc), "tax never liquidated within round budget");
        (bool okD, ) = proc.call(abi.encodeWithSignature("dispatch()"));
        require(okD, "dispatch failed");
    }
}
