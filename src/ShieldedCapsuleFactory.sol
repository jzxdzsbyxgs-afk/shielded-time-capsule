// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {LibClone} from "solady/utils/LibClone.sol";
import {UpgradeableBeacon} from "solady/utils/UpgradeableBeacon.sol";

import {IPortalTypes} from "src/flap/IPortal.sol";
import {DirectLaunchVaultFactoryBase} from "src/flap/DirectLaunchVaultFactoryBase.sol";
import {Distribution} from "src/flap/Distribution.sol";
import {VaultDataSchema, FieldDescriptor, FactoryPolicy} from "src/flap/IVaultSchemas.sol";
import {ShieldedCapsuleVault} from "src/ShieldedCapsuleVault.sol";

/// @title ShieldedCapsuleFactory
/// @notice Flap Pool Launch (`pl-v1`) vault factory deploying one deterministic `ShieldedCapsuleVault`
///         ERC-1967 beacon proxy per launch.
/// @dev Follows `SplitVaultFactory` reference pattern verbatim:
///      - Immutable factory, shared `UpgradeableBeacon` owned by this factory, Guardian-only upgrades.
///      - `newVault` gated by `onlyHub`, validates launch params & canonical 96-byte `vaultData`,
///        normalizes native quote (`address(0)`) to `weth`, and never calls the undeployed `token`.
contract ShieldedCapsuleFactory is DirectLaunchVaultFactoryBase {
    address public immutable beacon;
    address public immutable weth;
    address public immutable verifier;

    uint32 public constant MIN_EPOCH_DURATION = 60;
    uint32 public constant MAX_EPOCH_DURATION = 30 days;
    uint32 public constant MIN_LOCK_EPOCHS = 1;
    uint32 public constant MAX_LOCK_EPOCHS = 365;

    error NonCanonicalVaultData();
    error InvalidTicketAmount(uint256 ticketAmount, uint256 maxAllowed);
    error InvalidEpochDuration(uint32 epochDuration);
    error InvalidLockEpochs(uint32 lockEpochs);
    error TokenEqualsQuote();

    event ShieldedCapsuleVaultCreated(
        address indexed token,
        address indexed vault,
        address indexed quoteToken,
        uint256 ticketAmount,
        uint32 epochDuration,
        uint32 lockEpochs
    );
    event FlapVaultImplementationUpgraded(address implementation);

    constructor(address weth_, address verifier_) {
        if (weth_ == address(0) || verifier_ == address(0)) revert ZeroAddress();
        weth = weth_;
        verifier = verifier_;
        ShieldedCapsuleVault impl = new ShieldedCapsuleVault(verifier_);
        beacon = address(new UpgradeableBeacon(address(this), address(impl)));
    }

    /// @inheritdoc DirectLaunchVaultFactoryBase
    /// @dev `vaultData` must be canonical `abi.encode(uint256 ticketAmount, uint32 epochDuration, uint32 lockEpochs)`.
    function newVault(address token, address creator, uint8 launchKind, bytes calldata launchParams)
        external
        override
        onlyHub
        returns (address vault)
    {
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d, bytes memory vaultData) =
            _validateLaunch(token, creator, launchKind, launchParams);
        _requireNoReserveDistribution(d);

        (uint256 ticketAmount, uint32 epochDuration, uint32 lockEpochs) = _decodeVaultData(vaultData);

        uint256 maxTicket = p.totalSupply / 10;
        if (ticketAmount == 0 || ticketAmount > maxTicket) {
            revert InvalidTicketAmount(ticketAmount, maxTicket);
        }
        if (epochDuration < MIN_EPOCH_DURATION || epochDuration > MAX_EPOCH_DURATION) {
            revert InvalidEpochDuration(epochDuration);
        }
        if (lockEpochs < MIN_LOCK_EPOCHS || lockEpochs > MAX_LOCK_EPOCHS) {
            revert InvalidLockEpochs(lockEpochs);
        }

        address quoteToken = p.quoteToken == address(0) ? weth : p.quoteToken;
        if (quoteToken == token) revert TokenEqualsQuote();

        bytes32 salt = bytes32(uint256(uint160(token)));
        vault = LibClone.deployDeterministicERC1967BeaconProxy(beacon, salt);
        ShieldedCapsuleVault(payable(vault)).initialize(
            token, quoteToken, weth, ticketAmount, epochDuration, lockEpochs
        );

        emit ShieldedCapsuleVaultCreated(token, vault, quoteToken, ticketAmount, epochDuration, lockEpochs);
    }

    /// @inheritdoc DirectLaunchVaultFactoryBase
    function vaultDataSchema() public pure override returns (VaultDataSchema memory schema) {
        schema.description =
            "Single-pool privacy time capsule config: fixed token ticket size, epoch length (seconds), and lock duration (epochs).";
        schema.fields = new FieldDescriptor[](3);
        schema.fields[0] = FieldDescriptor(
            "ticketAmount",
            "uint256",
            "Fixed raw token amount per capsule (1..10% of totalSupply, e.g. 100000 * 1e18)",
            0
        );
        schema.fields[1] = FieldDescriptor(
            "epochDuration",
            "uint32",
            "Dividend epoch length in seconds (60..2592000; mainnet default 86400, testnet demo 300)",
            0
        );
        schema.fields[2] = FieldDescriptor(
            "lockEpochs",
            "uint32",
            "Lock duration in epochs (1..365; mainnet default 7, testnet demo 3)",
            0
        );
        schema.isArray = false;
    }

    /// @inheritdoc DirectLaunchVaultFactoryBase
    function isQuoteTokenSupported(address) public pure override returns (bool) {
        return true;
    }

    /// @inheritdoc DirectLaunchVaultFactoryBase
    function factorySpecVersion() public pure override returns (string memory) {
        return "pl-v1";
    }

    /// @inheritdoc DirectLaunchVaultFactoryBase
    function tokenCreationPolicies() public pure override returns (FactoryPolicy[] memory) {
        return new FactoryPolicy[](0);
    }

    /// @inheritdoc DirectLaunchVaultFactoryBase
    function upgradeVaultImplementation(address newImplementation) external override onlyGuardian {
        if (newImplementation == address(0)) revert ZeroAddress();
        UpgradeableBeacon(beacon).upgradeTo(newImplementation);
        emit FlapVaultImplementationUpgraded(newImplementation);
    }

    function beaconImplementation() external view returns (address) {
        return UpgradeableBeacon(beacon).implementation();
    }

    function _decodeVaultData(bytes memory vaultData)
        internal
        pure
        returns (uint256 ticketAmount, uint32 epochDuration, uint32 lockEpochs)
    {
        if (vaultData.length != 96) revert NonCanonicalVaultData();
        (ticketAmount, epochDuration, lockEpochs) = abi.decode(vaultData, (uint256, uint32, uint32));
        if (keccak256(abi.encode(ticketAmount, epochDuration, lockEpochs)) != keccak256(vaultData)) {
            revert NonCanonicalVaultData();
        }
    }
}
