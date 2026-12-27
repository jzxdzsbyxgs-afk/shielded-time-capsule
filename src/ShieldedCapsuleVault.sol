// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20} from "@openzeppelin/token/ERC20/IERC20.sol";
import {Initializable} from "@openzeppelin-contracts-upgradeable/proxy/utils/Initializable.sol";
import {Strings} from "@openzeppelin/utils/Strings.sol";
import {ReentrancyGuard} from "solady/utils/ReentrancyGuard.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";

import {DirectLaunchVaultBase} from "src/flap/DirectLaunchVaultBase.sol";
import {VaultUISchema, VaultMethodSchema, FieldDescriptor, ApproveAction} from "src/flap/IVaultSchemas.sol";
import {IBN254RingVerifier} from "src/BN254RingVerifier.sol";

/// @title ShieldedCapsuleVault
/// @notice Flap Pool Launch (`pl-v1`) privacy time-capsule vault powered by BN254 Event-Oriented LSAG.
/// @dev Single fixed denomination + single fixed lock duration + single anonymity pool.
///      Users deposit 1..50 capsules per tx using independent BN254 public keys (only pubkeys touch the chain).
///      Quote-token tax revenue from Flap's TaxProcessor is accounted via balance-delta and distributed
///      per-epoch using O(1) `pendingAdd`/`pendingSub` queues (next-epoch accrual, dust rolled forward).
///      Claiming dividends uses `I_e = sk * H_p(DOMAIN_CLAIM, chainId, vault, epoch)`.
///      Withdrawing principal uses `I_w = sk * H_p(DOMAIN_WITHDRAW, chainId, vault)`.
///      Both bind `(recipient, relayer, relayerFee)` in the ring signature to stop frontrunning and
///      enable 0-BNB gasless fresh-wallet claims via permissionless relayers.
contract ShieldedCapsuleVault is DirectLaunchVaultBase, Initializable, ReentrancyGuard {
    using SafeTransferLib for address;

    // ─────────────────────────────────────────────────────────────────────────
    // Constants
    // ─────────────────────────────────────────────────────────────────────────

    string public constant VERSION = "1.1.0";

    uint256 public constant MAX_BATCH_DEPOSIT = 50;
    uint256 public constant MAX_BATCH_CLAIM = 10;
    uint256 public constant MAX_BATCH_WITHDRAW = 10;
    uint256 public constant MAX_RING_SIZE = 16;
    uint256 public constant MAX_SYNC_STEPS_DEFAULT = 64;
    uint256 public constant MAX_RELAYER_FEE_BPS = 1000; // 10% cap
    uint256 public constant BPS_DENOMINATOR = 10_000;

    uint32 public constant MIN_EPOCH_DURATION = 60; // 1 minute
    uint32 public constant MAX_EPOCH_DURATION = 30 days;
    uint32 public constant MIN_LOCK_EPOCHS = 1;
    uint32 public constant MAX_LOCK_EPOCHS = 365;

    bytes32 public constant DOMAIN_CLAIM = keccak256("SHIELDED_CAPSULE_CLAIM_V1");
    bytes32 public constant DOMAIN_WITHDRAW = keccak256("SHIELDED_CAPSULE_WITHDRAW_V1");

    // ─────────────────────────────────────────────────────────────────────────
    // Immutable implementation config
    // ─────────────────────────────────────────────────────────────────────────

    /// @notice Stateless BN254 Event-Oriented LSAG verifier contract.
    /// @custom:oz-upgrades-unsafe-allow state-variable-immutable
    IBN254RingVerifier public immutable verifier;

    // ─────────────────────────────────────────────────────────────────────────
    // Storage (BeaconProxy layout — append-only on upgrades)
    // ─────────────────────────────────────────────────────────────────────────

    address public taxToken;
    address public quoteToken;
    address public weth;

    uint256 public ticketAmount;
    uint64 public startTime;
    uint32 public epochDuration;
    uint32 public lockEpochs;

    // Revenue & epoch accounting
    uint256 public accountedQuote;
    uint256 public totalReceivedQuote;
    uint256 public totalPaidQuote;
    uint256 public carryForwardQuote;

    uint256 public totalActiveTickets;
    uint256 public totalDepositedTickets;
    uint256 public totalWithdrawnTickets;
    uint32 public lastSyncedEpoch;

    struct Capsule {
        uint256 pubKeyX;
        uint256 pubKeyY;
        uint32 depositEpoch;
    }

    struct RingProof {
        uint256[] ringIndices;
        uint256[2] keyImage;
        uint256 c0;
        uint256[] s;
    }

    Capsule[] internal _capsules;
    mapping(bytes32 => bool) public registeredPubkey;

    // O(1) epoch transition queues
    mapping(uint32 => uint256) public pendingAdd;
    mapping(uint32 => uint256) public pendingSub;

    // Per-epoch accounting
    mapping(uint32 => uint256) public epochRevenue;
    mapping(uint32 => uint256) public epochRewardPerTicket;
    mapping(uint32 => uint256) public epochActiveTickets;

    // Cached deterministic hash-to-curve base points (never prover-chosen)
    mapping(uint32 => uint256[2]) public cachedClaimH;
    uint256[2] public cachedWithdrawH;

    // Spent nullifiers / key images (both claim and withdraw domains use distinct H points)
    mapping(bytes32 => bool) public usedKeyImage;

    // ─────────────────────────────────────────────────────────────────────────
    // Errors & Events
    // ─────────────────────────────────────────────────────────────────────────

    error ZeroAddress();
    error InvalidConfig();
    error InvalidBatchSize();
    error InvalidPublicKey();
    error DuplicatePublicKey();
    error FeeOnTransferUnsupported(uint256 expected, uint256 received);
    error EpochNotSynced(uint32 lastSynced, uint32 current);
    error EpochNotFinalized(uint32 epoch, uint32 lastSynced);
    error NoRewardForEpoch(uint32 epoch);
    error InvalidRingSize();
    error RingIndicesNotStrictlyIncreasing();
    error RingIndexOutOfBounds(uint256 index);
    error CapsuleNotEligibleForEpoch(uint256 index, uint32 depositEpoch, uint32 targetEpoch);
    error CapsuleNotMatured(uint256 index, uint32 depositEpoch, uint32 currentEpoch_);
    error KeyImageAlreadyUsed();
    error InvalidRingSignature();
    error UnauthorizedRelayer();
    error ExcessiveRelayerFee();

    event RevenueReceived(uint32 indexed epoch, uint256 amount);
    event EpochFinalized(uint32 indexed epoch, uint256 activeTickets, uint256 rewardPerTicket, uint256 carryForward);
    event CapsulesDeposited(uint32 indexed epoch, uint256 indexed firstCapsuleId, uint256 count);
    event DividendClaimed(
        uint32 indexed epoch,
        bytes32 indexed keyImageHash,
        address indexed recipient,
        uint256 netAmount,
        address relayerFeeTo,
        uint256 relayerFee
    );
    event PrincipalWithdrawn(
        bytes32 indexed keyImageHash,
        address indexed recipient,
        uint256 netAmount,
        address relayerFeeTo,
        uint256 relayerFee
    );

    // ─────────────────────────────────────────────────────────────────────────
    // Constructor & Initializer
    // ─────────────────────────────────────────────────────────────────────────

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor(address verifier_) {
        if (verifier_ == address(0)) revert ZeroAddress();
        verifier = IBN254RingVerifier(verifier_);
        _disableInitializers();
    }

    function initialize(
        address taxToken_,
        address quoteToken_,
        address weth_,
        uint256 ticketAmount_,
        uint32 epochDuration_,
        uint32 lockEpochs_
    ) external initializer {
        if (taxToken_ == address(0) || quoteToken_ == address(0) || weth_ == address(0)) revert ZeroAddress();
        if (taxToken_ == quoteToken_) revert InvalidConfig();
        if (ticketAmount_ == 0) revert InvalidConfig();
        if (epochDuration_ < MIN_EPOCH_DURATION || epochDuration_ > MAX_EPOCH_DURATION) revert InvalidConfig();
        if (lockEpochs_ < MIN_LOCK_EPOCHS || lockEpochs_ > MAX_LOCK_EPOCHS) revert InvalidConfig();

        taxToken = taxToken_;
        quoteToken = quoteToken_;
        weth = weth_;
        ticketAmount = ticketAmount_;
        epochDuration = epochDuration_;
        lockEpochs = lockEpochs_;
        startTime = uint64(block.timestamp);
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Flap Revenue Intake (O(1), safe for TaxProcessor wake ping)
    // ─────────────────────────────────────────────────────────────────────────

    /// @notice Invoked by native BNB tax payouts AND ERC20 TaxProcessor zero-value wake pings.
    receive() external payable {
        if (quoteToken != address(0)) {
            _syncRevenue();
        }
    }

    /// @notice Recognize incoming quote revenue (no epoch advancement).
    function sync() external {
        _syncRevenue();
    }

    /// @notice Recognize incoming quote revenue and advance up to `maxSteps` epochs.
    function syncEpochs(uint256 maxSteps) external {
        _syncRevenue();
        _advanceEpochs(maxSteps);
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Core User Actions
    // ─────────────────────────────────────────────────────────────────────────

    /// @notice Deposit 1..50 fixed-denomination capsules using independent BN254 public keys.
    /// @dev Enforces exact balance delta (rejects fee-on-transfer deductions on deposit) and
    ///      rejects duplicate public keys so users cannot accidentally lock funds behind a shared key image.
    function deposit(uint256[2][] calldata pubkeys) external nonReentrant returns (uint256 firstCapsuleId) {
        uint256 count = pubkeys.length;
        if (count == 0 || count > MAX_BATCH_DEPOSIT) revert InvalidBatchSize();

        _syncRevenue();
        _advanceEpochs(MAX_SYNC_STEPS_DEFAULT);
        uint32 curEpoch = currentEpoch();
        if (lastSyncedEpoch != curEpoch) revert EpochNotSynced(lastSyncedEpoch, curEpoch);

        uint256 expected = count * ticketAmount;
        uint256 balBefore = IERC20(taxToken).balanceOf(address(this));
        taxToken.safeTransferFrom(msg.sender, address(this), expected);
        uint256 received = IERC20(taxToken).balanceOf(address(this)) - balBefore;
        if (received != expected) revert FeeOnTransferUnsupported(expected, received);

        firstCapsuleId = _capsules.length;
        for (uint256 i = 0; i < count; ++i) {
            uint256 px = pubkeys[i][0];
            uint256 py = pubkeys[i][1];
            if (!verifier.isValidPoint(px, py)) revert InvalidPublicKey();
            bytes32 pkHash = keccak256(abi.encodePacked(px, py));
            if (registeredPubkey[pkHash]) revert DuplicatePublicKey();
            registeredPubkey[pkHash] = true;
            _capsules.push(Capsule({pubKeyX: px, pubKeyY: py, depositEpoch: curEpoch}));
        }

        pendingAdd[curEpoch + 1] += count;
        pendingSub[curEpoch + lockEpochs + 1] += count;
        totalDepositedTickets += count;

        emit CapsulesDeposited(curEpoch, firstCapsuleId, count);
    }

    /// @notice Anonymously claim quote-token dividend for a finalized epoch using BN254 Epoch-LSAG.
    /// @dev `relayer` == address(0) allows any sender to submit; non-zero `relayer` restricts submission.
    ///      `(recipient, relayer, relayerFee)` are bound inside the ring signature `msgHash`.
    function claimDividend(
        uint32 epoch,
        uint256[] calldata ringIndices,
        uint256[2] calldata keyImage,
        uint256 c0,
        uint256[] calldata s,
        address recipient,
        address relayer,
        uint256 relayerFee
    ) external nonReentrant {
        _syncRevenue();
        _advanceEpochs(MAX_SYNC_STEPS_DEFAULT);

        if (epoch >= lastSyncedEpoch) revert EpochNotFinalized(epoch, lastSyncedEpoch);
        if (recipient == address(0)) revert ZeroAddress();

        uint256 reward = epochRewardPerTicket[epoch];
        if (reward == 0) revert NoRewardForEpoch(epoch);

        address feeTo = _validateRelayerAndFee(relayer, relayerFee, reward);

        uint256[2] memory hPoint = _getOrComputeClaimH(epoch);
        bytes32 msgHash = keccak256(abi.encode(DOMAIN_CLAIM, block.chainid, address(this), epoch, recipient, relayer, relayerFee));

        bytes32 kiHash = _verifyAndMarkClaim(epoch, ringIndices, keyImage, c0, s, hPoint, msgHash);

        accountedQuote -= reward;
        totalPaidQuote += reward;

        uint256 netAmount = reward - relayerFee;
        _sendQuote(recipient, netAmount);
        if (relayerFee > 0) {
            _sendQuote(feeTo, relayerFee);
        }

        emit DividendClaimed(epoch, kiHash, recipient, netAmount, feeTo, relayerFee);
    }

    /// @notice Anonymously claim quote-token dividends for 1..10 capsules in the same finalized epoch in one transaction.
    /// @dev Each capsule still provides an independent BN254 Epoch-LSAG proof and key image, preventing double-spends
    ///      within or across batches. Trade-off: batching links those payouts to the same recipient address for convenience.
    function claimDividendBatch(
        uint32 epoch,
        RingProof[] calldata proofs,
        address recipient,
        address relayer,
        uint256 relayerFeePerCapsule
    ) external nonReentrant {
        uint256 n = proofs.length;
        if (n == 0 || n > MAX_BATCH_CLAIM) revert InvalidBatchSize();

        _syncRevenue();
        _advanceEpochs(MAX_SYNC_STEPS_DEFAULT);

        if (epoch >= lastSyncedEpoch) revert EpochNotFinalized(epoch, lastSyncedEpoch);
        if (recipient == address(0)) revert ZeroAddress();

        uint256 reward = epochRewardPerTicket[epoch];
        if (reward == 0) revert NoRewardForEpoch(epoch);

        address feeTo = _validateRelayerAndFee(relayer, relayerFeePerCapsule, reward);
        uint256[2] memory hPoint = _getOrComputeClaimH(epoch);
        bytes32 msgHash =
            keccak256(abi.encode(DOMAIN_CLAIM, block.chainid, address(this), epoch, recipient, relayer, relayerFeePerCapsule));

        uint256 netPerCapsule = reward - relayerFeePerCapsule;
        for (uint256 i = 0; i < n; ++i) {
            RingProof calldata p = proofs[i];
            bytes32 kiHash = _verifyAndMarkClaim(epoch, p.ringIndices, p.keyImage, p.c0, p.s, hPoint, msgHash);
            emit DividendClaimed(epoch, kiHash, recipient, netPerCapsule, feeTo, relayerFeePerCapsule);
        }

        uint256 totalReward = reward * n;
        accountedQuote -= totalReward;
        totalPaidQuote += totalReward;

        _sendQuote(recipient, netPerCapsule * n);
        if (relayerFeePerCapsule > 0) {
            _sendQuote(feeTo, relayerFeePerCapsule * n);
        }
    }

    /// @notice Anonymously withdraw principal tokens for a matured capsule using BN254 Epoch-LSAG.
    /// @dev Uses an independent `DOMAIN_WITHDRAW` base point so withdrawals never collide with dividend claims.
    function withdrawPrincipal(
        uint256[] calldata ringIndices,
        uint256[2] calldata keyImage,
        uint256 c0,
        uint256[] calldata s,
        address recipient,
        address relayer,
        uint256 relayerFeeToken
    ) external nonReentrant {
        _syncRevenue();
        _advanceEpochs(MAX_SYNC_STEPS_DEFAULT);

        if (recipient == address(0)) revert ZeroAddress();
        address feeTo = _validateRelayerAndFee(relayer, relayerFeeToken, ticketAmount);

        uint32 curEpoch = currentEpoch();
        uint256[2] memory hPoint = _getOrComputeWithdrawH();
        bytes32 msgHash = keccak256(
            abi.encode(DOMAIN_WITHDRAW, block.chainid, address(this), uint32(0), recipient, relayer, relayerFeeToken)
        );

        bytes32 kiHash = _verifyAndMarkWithdraw(curEpoch, ringIndices, keyImage, c0, s, hPoint, msgHash);
        totalWithdrawnTickets += 1;

        uint256 netAmount = ticketAmount - relayerFeeToken;
        taxToken.safeTransfer(recipient, netAmount);
        if (relayerFeeToken > 0) {
            taxToken.safeTransfer(feeTo, relayerFeeToken);
        }

        emit PrincipalWithdrawn(kiHash, recipient, netAmount, feeTo, relayerFeeToken);
    }

    /// @notice Anonymously withdraw principal tokens for 1..10 matured capsules in one transaction.
    /// @dev Each capsule still provides an independent withdrawal-domain BN254 LSAG proof and key image.
    function withdrawPrincipalBatch(
        RingProof[] calldata proofs,
        address recipient,
        address relayer,
        uint256 relayerFeeTokenPerCapsule
    ) external nonReentrant {
        uint256 n = proofs.length;
        if (n == 0 || n > MAX_BATCH_WITHDRAW) revert InvalidBatchSize();

        _syncRevenue();
        _advanceEpochs(MAX_SYNC_STEPS_DEFAULT);

        if (recipient == address(0)) revert ZeroAddress();
        address feeTo = _validateRelayerAndFee(relayer, relayerFeeTokenPerCapsule, ticketAmount);

        uint32 curEpoch = currentEpoch();
        uint256[2] memory hPoint = _getOrComputeWithdrawH();
        bytes32 msgHash = keccak256(
            abi.encode(DOMAIN_WITHDRAW, block.chainid, address(this), uint32(0), recipient, relayer, relayerFeeTokenPerCapsule)
        );

        uint256 netPerCapsule = ticketAmount - relayerFeeTokenPerCapsule;
        for (uint256 i = 0; i < n; ++i) {
            RingProof calldata p = proofs[i];
            bytes32 kiHash = _verifyAndMarkWithdraw(curEpoch, p.ringIndices, p.keyImage, p.c0, p.s, hPoint, msgHash);
            emit PrincipalWithdrawn(kiHash, recipient, netPerCapsule, feeTo, relayerFeeTokenPerCapsule);
        }

        totalWithdrawnTickets += n;

        taxToken.safeTransfer(recipient, netPerCapsule * n);
        if (relayerFeeTokenPerCapsule > 0) {
            taxToken.safeTransfer(feeTo, relayerFeeTokenPerCapsule * n);
        }
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Views
    // ─────────────────────────────────────────────────────────────────────────

    function version() external pure returns (string memory) {
        return VERSION;
    }

    function currentEpoch() public view returns (uint32) {
        if (startTime == 0 || block.timestamp <= startTime) return 0;
        return uint32((block.timestamp - startTime) / epochDuration);
    }

    function getCapsuleCount() external view returns (uint256) {
        return _capsules.length;
    }

    function getCapsule(uint256 index) external view returns (uint256 pubKeyX, uint256 pubKeyY, uint32 depositEpoch) {
        Capsule storage c = _capsules[index];
        return (c.pubKeyX, c.pubKeyY, c.depositEpoch);
    }

    function getCapsulesRange(uint256 start, uint256 count)
        external
        view
        returns (uint256[] memory pubKeyX, uint256[] memory pubKeyY, uint32[] memory depositEpochs)
    {
        uint256 len = _capsules.length;
        if (start >= len) {
            return (new uint256[](0), new uint256[](0), new uint32[](0));
        }
        uint256 end = start + count;
        if (end > len) end = len;
        uint256 n = end - start;
        pubKeyX = new uint256[](n);
        pubKeyY = new uint256[](n);
        depositEpochs = new uint32[](n);
        for (uint256 i = 0; i < n; ++i) {
            Capsule storage c = _capsules[start + i];
            pubKeyX[i] = c.pubKeyX;
            pubKeyY[i] = c.pubKeyY;
            depositEpochs[i] = c.depositEpoch;
        }
    }

    function getVaultSummary()
        external
        view
        returns (
            uint32 curEpoch,
            uint32 syncedEpoch,
            uint256 activeTickets,
            uint256 depositedTickets,
            uint256 withdrawnTickets,
            uint256 receivedQuote,
            uint256 paidQuote,
            uint256 carryQuote,
            uint256 currentEpochRev
        )
    {
        curEpoch = currentEpoch();
        return (
            curEpoch,
            lastSyncedEpoch,
            totalActiveTickets,
            totalDepositedTickets,
            totalWithdrawnTickets,
            totalReceivedQuote,
            totalPaidQuote,
            carryForwardQuote,
            epochRevenue[curEpoch]
        );
    }

    function getEpochSummary(uint32 epoch)
        external
        view
        returns (uint256 revenue, uint256 activeTickets, uint256 rewardPerTicket, bool finalized)
    {
        return (epochRevenue[epoch], epochActiveTickets[epoch], epochRewardPerTicket[epoch], epoch < lastSyncedEpoch);
    }

    function getClaimBasePoint(uint32 epoch) external view returns (uint256 x, uint256 y) {
        uint256[2] memory cached = cachedClaimH[epoch];
        if (cached[0] != 0 || cached[1] != 0) return (cached[0], cached[1]);
        bytes32 seed = keccak256(abi.encode(DOMAIN_CLAIM, block.chainid, address(this), epoch));
        return verifier.hashToCurve(seed);
    }

    function getWithdrawBasePoint() external view returns (uint256 x, uint256 y) {
        if (cachedWithdrawH[0] != 0 || cachedWithdrawH[1] != 0) return (cachedWithdrawH[0], cachedWithdrawH[1]);
        bytes32 seed = keccak256(abi.encode(DOMAIN_WITHDRAW, block.chainid, address(this)));
        return verifier.hashToCurve(seed);
    }

    function isKeyImageUsed(uint256 x, uint256 y) external view returns (bool) {
        return usedKeyImage[keccak256(abi.encodePacked(x, y))];
    }

    // ─────────────────────────────────────────────────────────────────────────
    // IDirectLaunchVault
    // ─────────────────────────────────────────────────────────────────────────

    /// @inheritdoc DirectLaunchVaultBase
    function description() public view override returns (string memory) {
        string memory asset = quoteToken == weth ? "native BNB" : Strings.toHexString(quoteToken);
        return string.concat(
            "Shielded Time Capsule Vault v",
            VERSION,
            ": 100% of tax revenue received in ",
            asset,
            " is distributed pro-rata per epoch across fixed-denomination anonymous capsules (",
            Strings.toString(ticketAmount),
            " raw tokens/capsule, locked ",
            Strings.toString(lockEpochs),
            " epochs x ",
            Strings.toString(epochDuration),
            "s). Protocol fee: 0%. Optional user-signed relayer fee: up to 10% for gasless claims. ",
            "Active capsules: ",
            Strings.toString(totalActiveTickets),
            " / total deposited: ",
            Strings.toString(totalDepositedTickets),
            ". Total revenue recognized: ",
            Strings.toString(totalReceivedQuote),
            " wei."
        );
    }

    /// @inheritdoc DirectLaunchVaultBase
    function vaultUISchema() public pure override returns (VaultUISchema memory schema) {
        schema.vaultType = "ShieldedTimeCapsuleVault";
        schema.description =
            "Single-pool privacy time capsule vault using BN254 Event-Oriented LSAG for anonymous per-epoch dividend claims and matured principal withdrawals.";
        schema.methods = new VaultMethodSchema[](4);

        // 0: deposit
        schema.methods[0].name = "deposit";
        schema.methods[0].description = "Deposit 1..50 fixed-denomination capsules using BN254 public keys.";
        schema.methods[0].inputs = new FieldDescriptor[](1);
        schema.methods[0].inputs[0] = FieldDescriptor("pubkeys", "uint256[2][]", "Array of BN254 public keys", 0);
        schema.methods[0].approvals = new ApproveAction[](1);
        schema.methods[0].approvals[0] = ApproveAction("taxToken", "pubkeys");
        schema.methods[0].isWriteMethod = true;

        // 1: claimDividend
        schema.methods[1].name = "claimDividend";
        schema.methods[1].description = "Anonymously claim quote-token dividend for a finalized epoch.";
        schema.methods[1].inputs = new FieldDescriptor[](8);
        schema.methods[1].inputs[0] = FieldDescriptor("epoch", "uint32", "Finalized epoch index", 0);
        schema.methods[1].inputs[1] = FieldDescriptor("ringIndices", "uint256[]", "Strictly increasing capsule IDs", 0);
        schema.methods[1].inputs[2] = FieldDescriptor("keyImage", "uint256[2]", "Epoch-scoped LSAG key image", 0);
        schema.methods[1].inputs[3] = FieldDescriptor("c0", "uint256", "Initial LSAG challenge", 0);
        schema.methods[1].inputs[4] = FieldDescriptor("s", "uint256[]", "LSAG response scalars", 0);
        schema.methods[1].inputs[5] = FieldDescriptor("recipient", "address", "Fresh payout address", 0);
        schema.methods[1].inputs[6] = FieldDescriptor("relayer", "address", "Optional relayer (0x0 = any)", 0);
        schema.methods[1].inputs[7] = FieldDescriptor("relayerFee", "uint256", "Signed fee paid to relayer (<=10%)", 0);
        schema.methods[1].isWriteMethod = true;

        // 2: withdrawPrincipal
        schema.methods[2].name = "withdrawPrincipal";
        schema.methods[2].description = "Anonymously withdraw principal tokens after lock expiry.";
        schema.methods[2].inputs = new FieldDescriptor[](7);
        schema.methods[2].inputs[0] = FieldDescriptor("ringIndices", "uint256[]", "Strictly increasing capsule IDs", 0);
        schema.methods[2].inputs[1] = FieldDescriptor("keyImage", "uint256[2]", "Withdraw-domain LSAG key image", 0);
        schema.methods[2].inputs[2] = FieldDescriptor("c0", "uint256", "Initial LSAG challenge", 0);
        schema.methods[2].inputs[3] = FieldDescriptor("s", "uint256[]", "LSAG response scalars", 0);
        schema.methods[2].inputs[4] = FieldDescriptor("recipient", "address", "Fresh token recipient address", 0);
        schema.methods[2].inputs[5] = FieldDescriptor("relayer", "address", "Optional relayer (0x0 = any)", 0);
        schema.methods[2].inputs[6] = FieldDescriptor("relayerFeeToken", "uint256", "Signed token fee to relayer (<=10%)", 0);
        schema.methods[2].isWriteMethod = true;

        // 3: syncEpochs
        schema.methods[3].name = "syncEpochs";
        schema.methods[3].description = "Sync incoming revenue and finalize up to maxSteps pending epochs.";
        schema.methods[3].inputs = new FieldDescriptor[](1);
        schema.methods[3].inputs[0] = FieldDescriptor("maxSteps", "uint256", "Max epochs to finalize", 0);
        schema.methods[3].isWriteMethod = true;
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Internal Helpers
    // ─────────────────────────────────────────────────────────────────────────

    function _syncRevenue() internal {
        uint256 bal = quoteToken == weth ? address(this).balance : IERC20(quoteToken).balanceOf(address(this));
        if (bal <= accountedQuote) return;
        uint256 delta = bal - accountedQuote;
        accountedQuote = bal;
        totalReceivedQuote += delta;
        uint32 curEpoch = currentEpoch();
        epochRevenue[curEpoch] += delta;
        emit RevenueReceived(curEpoch, delta);
    }

    function _advanceEpochs(uint256 maxSteps) internal {
        uint32 curEpoch = currentEpoch();
        uint32 synced = lastSyncedEpoch;
        uint256 steps = 0;

        while (synced < curEpoch && steps < maxSteps) {
            uint256 active = totalActiveTickets;
            epochActiveTickets[synced] = active;

            uint256 pool = epochRevenue[synced] + carryForwardQuote;
            uint256 perTicket = 0;
            if (pool > 0) {
                if (active > 0) {
                    perTicket = pool / active;
                    epochRewardPerTicket[synced] = perTicket;
                    carryForwardQuote = pool - perTicket * active;
                } else {
                    carryForwardQuote = pool;
                }
            }

            uint32 next = synced + 1;
            uint256 nextActive = active + pendingAdd[next] - pendingSub[next];
            totalActiveTickets = nextActive;
            emit EpochFinalized(synced, active, perTicket, carryForwardQuote);

            synced = next;
            unchecked {
                ++steps;
            }
        }

        lastSyncedEpoch = synced;
    }

    function _getOrComputeClaimH(uint32 epoch) internal returns (uint256[2] memory hPoint) {
        hPoint = cachedClaimH[epoch];
        if (hPoint[0] != 0 || hPoint[1] != 0) return hPoint;
        bytes32 seed = keccak256(abi.encode(DOMAIN_CLAIM, block.chainid, address(this), epoch));
        (uint256 hx, uint256 hy) = verifier.hashToCurve(seed);
        hPoint = [hx, hy];
        cachedClaimH[epoch] = hPoint;
    }

    function _getOrComputeWithdrawH() internal returns (uint256[2] memory hPoint) {
        hPoint = cachedWithdrawH;
        if (hPoint[0] != 0 || hPoint[1] != 0) return hPoint;
        bytes32 seed = keccak256(abi.encode(DOMAIN_WITHDRAW, block.chainid, address(this)));
        (uint256 hx, uint256 hy) = verifier.hashToCurve(seed);
        hPoint = [hx, hy];
        cachedWithdrawH = hPoint;
    }

    function _validateRelayerAndFee(address relayer, uint256 fee, uint256 grossAmount)
        internal
        view
        returns (address feeTo)
    {
        if (relayer != address(0) && msg.sender != relayer) revert UnauthorizedRelayer();
        uint256 maxFee = (grossAmount * MAX_RELAYER_FEE_BPS) / BPS_DENOMINATOR;
        if (fee > maxFee || fee >= grossAmount) revert ExcessiveRelayerFee();
        feeTo = relayer != address(0) ? relayer : msg.sender;
    }

    function _verifyAndMarkClaim(
        uint32 epoch,
        uint256[] calldata ringIndices,
        uint256[2] calldata keyImage,
        uint256 c0,
        uint256[] calldata s,
        uint256[2] memory hPoint,
        bytes32 msgHash
    ) internal returns (bytes32 kiHash) {
        uint256 m = ringIndices.length;
        if (m == 0 || m > MAX_RING_SIZE || m != s.length) revert InvalidRingSize();

        uint256 totalCaps = _capsules.length;
        uint256[2][] memory ring = new uint256[2][](m);
        uint256 prevIdx;
        for (uint256 j = 0; j < m; ++j) {
            uint256 idx = ringIndices[j];
            if (j > 0 && idx <= prevIdx) revert RingIndicesNotStrictlyIncreasing();
            if (idx >= totalCaps) revert RingIndexOutOfBounds(idx);
            prevIdx = idx;

            Capsule storage cap = _capsules[idx];
            if (epoch <= cap.depositEpoch || epoch > cap.depositEpoch + lockEpochs) {
                revert CapsuleNotEligibleForEpoch(idx, cap.depositEpoch, epoch);
            }
            ring[j] = [cap.pubKeyX, cap.pubKeyY];
        }

        kiHash = keccak256(abi.encodePacked(keyImage[0], keyImage[1]));
        if (usedKeyImage[kiHash]) revert KeyImageAlreadyUsed();
        if (!verifier.verifyRingSignature(msgHash, hPoint, keyImage, ring, c0, s)) revert InvalidRingSignature();
        usedKeyImage[kiHash] = true;
    }

    function _verifyAndMarkWithdraw(
        uint32 curEpoch,
        uint256[] calldata ringIndices,
        uint256[2] calldata keyImage,
        uint256 c0,
        uint256[] calldata s,
        uint256[2] memory hPoint,
        bytes32 msgHash
    ) internal returns (bytes32 kiHash) {
        uint256 m = ringIndices.length;
        if (m == 0 || m > MAX_RING_SIZE || m != s.length) revert InvalidRingSize();

        uint256 totalCaps = _capsules.length;
        uint256[2][] memory ring = new uint256[2][](m);
        uint256 prevIdx;
        for (uint256 j = 0; j < m; ++j) {
            uint256 idx = ringIndices[j];
            if (j > 0 && idx <= prevIdx) revert RingIndicesNotStrictlyIncreasing();
            if (idx >= totalCaps) revert RingIndexOutOfBounds(idx);
            prevIdx = idx;

            Capsule storage cap = _capsules[idx];
            if (curEpoch <= cap.depositEpoch + lockEpochs) {
                revert CapsuleNotMatured(idx, cap.depositEpoch, curEpoch);
            }
            ring[j] = [cap.pubKeyX, cap.pubKeyY];
        }

        kiHash = keccak256(abi.encodePacked(keyImage[0], keyImage[1]));
        if (usedKeyImage[kiHash]) revert KeyImageAlreadyUsed();
        if (!verifier.verifyRingSignature(msgHash, hPoint, keyImage, ring, c0, s)) revert InvalidRingSignature();
        usedKeyImage[kiHash] = true;
    }

    function _sendQuote(address to, uint256 amount) internal {
        if (quoteToken == weth) {
            to.safeTransferETH(amount);
        } else {
            quoteToken.safeTransfer(to, amount);
        }
    }
}
