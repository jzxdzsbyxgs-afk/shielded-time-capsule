// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {BN254RingVerifier} from "src/BN254RingVerifier.sol";
import {ShieldedCapsuleFactory} from "src/ShieldedCapsuleFactory.sol";

/// @title DeployTestnet
/// @notice Deploys BN254RingVerifier and ShieldedCapsuleFactory on BSC Testnet (Chain ID 97).
/// @dev Always run with `--interactive` hidden private-key prompt for live broadcasts.
contract DeployTestnet is Script {
    address internal constant WBNB_BSC_TESTNET = 0xae13d989daC2f0dEbFf460aC112a837C89BAa7cd;

    function run() external returns (address verifierAddr, address factoryAddr) {
        require(block.chainid == 97, "DeployTestnet: expected BSC Testnet (chainId 97)");

        vm.startBroadcast();
        BN254RingVerifier verifier = new BN254RingVerifier();
        ShieldedCapsuleFactory factory = new ShieldedCapsuleFactory(WBNB_BSC_TESTNET, address(verifier));
        vm.stopBroadcast();

        verifierAddr = address(verifier);
        factoryAddr = address(factory);

        require(
            keccak256(bytes(factory.factorySpecVersion())) == keccak256("pl-v1"),
            "DeployTestnet: unexpected spec version"
        );

        console2.log("=== Shielded Time Capsule V1 Deployed (BSC Testnet 97) ===");
        console2.log("BN254RingVerifier:     ", verifierAddr);
        console2.log("ShieldedCapsuleFactory:", factoryAddr);
        console2.log("UpgradeableBeacon:     ", factory.beacon());
        console2.log("VaultImplementation:   ", factory.beaconImplementation());
        console2.log("FactorySpecVersion:    ", factory.factorySpecVersion());
    }
}
