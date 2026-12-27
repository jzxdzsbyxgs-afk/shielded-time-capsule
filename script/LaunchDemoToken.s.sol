// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/token/ERC20/IERC20.sol";
import {ClonesUpgradeable} from "@openzeppelin-contracts-upgradeable/proxy/ClonesUpgradeable.sol";
import {IPortal, IPortalTypes} from "src/flap/IPortal.sol";
import {Distribution} from "src/flap/Distribution.sol";

interface IFreeMintERC20 is IERC20 {
    function mint(address to, uint256 amount) external;
}

/// @title LaunchDemoToken
/// @notice Launches a demo 7777-suffix tax token directly on Flap Pool Launch (BSC Testnet 97)
///         bound to our deployed ShieldedCapsuleFactory.
/// @dev Defaults to Flap's free-mint BSC Testnet USD quote token (`0x190c989d5665a0e404b444b53cae9abcfb600157`)
///      so only ~0.01 tBNB gas is required (well within a 0.1 tBNB faucet drip!).
///      Required env: FACTORY_ADDRESS (and DEPLOYER_ADDRESS when using free-mint USD mode)
///      Optional env: QUOTE_TOKEN (defaults to FLAP_TESTNET_USD; set to 0x0 for native tBNB),
///                    POOL_QUOTE_WEI (defaults to 1000e18 for USD, 1.5e18 for native tBNB),
///                    TICKET_AMOUNT (default 100_000e18), EPOCH_DURATION (default 300), LOCK_EPOCHS (default 3).
contract LaunchDemoToken is Script {
    address internal constant PORTAL = 0x000042108465206185A077Edc3F3fd2b49060000;
    address internal constant TOKEN_IMPL = 0x7777c57ff7dc441c1715b2e36fa581c48B782222;
    address internal constant FLAP_TESTNET_USD = 0x190C989D5665a0e404B444b53CAE9AbCfb600157;

    function run() external returns (address token, address vault) {
        require(block.chainid == 97, "LaunchDemoToken: expected BSC Testnet (chainId 97)");

        address factoryAddr = vm.envAddress("FACTORY_ADDRESS");
        address quoteToken = vm.envOr("QUOTE_TOKEN", FLAP_TESTNET_USD);
        uint256 defaultQuoteAmt = quoteToken == address(0) ? 1.5 ether : 1000 ether;
        uint256 poolQuote = vm.envOr("POOL_QUOTE_WEI", defaultQuoteAmt);
        uint256 ticketAmount = vm.envOr("TICKET_AMOUNT", uint256(100_000 ether));
        uint32 epochDuration = uint32(vm.envOr("EPOCH_DURATION", uint256(300)));
        uint32 lockEpochs = uint32(vm.envOr("LOCK_EPOCHS", uint256(3)));
        string memory name_ = vm.envOr("TOKEN_NAME", string("Shielded Time Capsule"));
        string memory symbol_ = vm.envOr("TOKEN_SYMBOL", string("STCAP"));
        string memory meta_ = vm.envOr(
            "TOKEN_META", string("bafkreig4y5nwb4izyilbbmiydumvkld446d4k7j4ohg3x3q2lfel3fo4yq")
        );
        bytes32 saltSeed = keccak256(bytes(vm.envOr("SALT_SEED", string("shielded-time-capsule-testnet-usd-v1"))));

        bytes32 salt = _mineSalt(saltSeed);

        IPortalTypes.FeeConfig[] memory fees = new IPortalTypes.FeeConfig[](1);
        fees[0] = IPortalTypes.FeeConfig({
            feeType: IPortalTypes.FeeSlotType.VAULT,
            bps: 10_000,
            configData: abi.encode(
                IPortalTypes.FeeConfigVault({
                    vaultFactory: factoryAddr,
                    vaultData: abi.encode(ticketAmount, epochDuration, lockEpochs)
                })
            )
        });

        IPortalTypes.CreateTaxTokenParams memory p;
        p.name = name_;
        p.symbol = symbol_;
        p.meta = meta_;
        p.totalSupply = 1_000_000_000 ether;
        p.salt = salt;
        p.quoteToken = quoteToken;
        p.poolQuote = poolQuote;
        p.poolToken = 1_000_000_000 ether;
        p.buyTaxRate = 300;
        p.sellTaxRate = 500;
        p.taxDuration = 30 days;
        p.antiFarmerDuration = 1 days;
        p.feeConfigs = fees;

        Distribution memory d;
        IPortalTypes.CreatorBuyParams memory noBuy;

        vm.startBroadcast();
        if (quoteToken == address(0)) {
            (token, ) = IPortal(PORTAL).launchTaxTokenV2{value: poolQuote}(p, d, noBuy);
        } else {
            address deployer = vm.envOr("DEPLOYER_ADDRESS", msg.sender);
            if (quoteToken == FLAP_TESTNET_USD && IFreeMintERC20(quoteToken).balanceOf(deployer) < poolQuote) {
                uint256 shortfall = poolQuote - IFreeMintERC20(quoteToken).balanceOf(deployer);
                IFreeMintERC20(quoteToken).mint(deployer, shortfall);
            }
            IERC20(quoteToken).approve(PORTAL, poolQuote);
            (token, ) = IPortal(PORTAL).launchTaxTokenV2{value: 0}(p, d, noBuy);
        }
        vm.stopBroadcast();

        (vault, ) = IPortal(PORTAL).getLaunchVault(token);

        console2.log("=== Shielded Time Capsule Demo Token Launched (BSC Testnet 97) ===");
        console2.log("Token (7777):          ", token);
        console2.log("Vault (BeaconProxy):   ", vault);
        console2.log("Factory:               ", factoryAddr);
        console2.log("QuoteToken:            ", quoteToken);
        console2.log("PoolQuote (wei):       ", poolQuote);
        console2.log("TicketAmount (raw):    ", ticketAmount);
        console2.log("EpochDuration (s):     ", epochDuration);
        console2.log("LockEpochs:            ", lockEpochs);
    }

    function _mineSalt(bytes32 seed) internal pure returns (bytes32 salt) {
        for (uint256 i = 1;; ++i) {
            assembly ("memory-safe") {
                mstore(0x00, seed)
                mstore(0x20, i)
                salt := keccak256(0x00, 0x40)
            }
            if (uint16(uint160(ClonesUpgradeable.predictDeterministicAddress(TOKEN_IMPL, salt, PORTAL))) == 0x7777) {
                return salt;
            }
        }
    }
}
