// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/token/ERC20/IERC20.sol";
import {ShieldedCapsuleVault} from "src/ShieldedCapsuleVault.sol";

interface IFreeMintUSD is IERC20 {
    function mint(address to, uint256 amount) external;
}

interface IV2Router {
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
}

/// @title FundAndGenerateTax
/// @notice Free-mints Flap test USD, buys demo STCAP tokens into the user's wallet for hands-on
///         capsule deposits, and performs sample buy/sell swaps to generate real USD trading tax
///         into the ShieldedCapsuleVault on BSC Testnet (Chain ID 97).
contract FundAndGenerateTax is Script {
    address internal constant FLAP_TESTNET_USD = 0x190C989D5665a0e404B444b53CAE9AbCfb600157;
    address internal constant V2_ROUTER = 0xc9D63ddCB9549578057EAB6A83a543DdFEE2b8c3;

    function run() external {
        require(block.chainid == 97, "FundAndGenerateTax: expected BSC Testnet (chainId 97)");

        address token = vm.envAddress("TOKEN_ADDRESS");
        address vaultAddr = vm.envAddress("VAULT_ADDRESS");
        address user = vm.envAddress("USER_ADDRESS");
        uint256 deadline = block.timestamp + 1800;

        address[] memory buyPath = new address[](2);
        buyPath[0] = FLAP_TESTNET_USD;
        buyPath[1] = token;

        address[] memory sellPath = new address[](2);
        sellPath[0] = token;
        sellPath[1] = FLAP_TESTNET_USD;

        vm.startBroadcast();
        // 1. Free-mint 5,000 test USD to user's wallet
        IFreeMintUSD(FLAP_TESTNET_USD).mint(user, 5000 ether);
        IERC20(FLAP_TESTNET_USD).approve(V2_ROUTER, 5000 ether);

        // 2. Swap 500 USD -> STCAP (gives user plenty of tokens to deposit 100k capsules manually)
        IV2Router(V2_ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            500 ether, 0, buyPath, user, deadline
        );

        // 3. Swap 1,000 USD -> STCAP and sell 25% back to trigger real Flap trading tax
        IV2Router(V2_ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            1000 ether, 0, buyPath, user, deadline
        );
        uint256 tokenBal = IERC20(token).balanceOf(user);
        uint256 sellAmt = tokenBal / 4;
        if (sellAmt > 0) {
            IERC20(token).approve(V2_ROUTER, sellAmt);
            IV2Router(V2_ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
                sellAmt, 0, sellPath, user, deadline
            );
        }

        // 4. Best-effort dispatch from TaxProcessor + vault.sync()
        (bool okP, bytes memory dataP) = token.staticcall(abi.encodeWithSignature("taxProcessor()"));
        if (okP && dataP.length == 32) {
            address proc = abi.decode(dataP, (address));
            if (proc != address(0)) {
                (bool okD, ) = proc.call(abi.encodeWithSignature("dispatch()"));
                okD;
            }
        }
        ShieldedCapsuleVault(payable(vaultAddr)).sync();
        vm.stopBroadcast();

        ShieldedCapsuleVault v = ShieldedCapsuleVault(payable(vaultAddr));
        console2.log("=== Fund & Tax Generation Complete (BSC Testnet 97) ===");
        console2.log("User STCAP balance (raw):", IERC20(token).balanceOf(user));
        console2.log("User USD balance (raw):  ", IERC20(FLAP_TESTNET_USD).balanceOf(user));
        console2.log("Vault received USD (raw):", v.totalReceivedQuote());
        console2.log("Vault currentEpoch:      ", v.currentEpoch());
    }
}
