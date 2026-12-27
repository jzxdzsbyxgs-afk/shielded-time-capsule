import { parseAbi } from "viem";

// Minimal ABI fragments for ShieldedCapsuleVault (Flap Pool Launch pl-v1).
// Standard ERC20 ABI is imported from @/src/sdk (`erc20Abi`) and never duplicated here.
export const vaultAbi = parseAbi([
  "function taxToken() view returns (address)",
  "function quoteToken() view returns (address)",
  "function weth() view returns (address)",
  "function ticketAmount() view returns (uint256)",
  "function epochDuration() view returns (uint32)",
  "function lockEpochs() view returns (uint32)",
  "function startTime() view returns (uint64)",
  "function getVaultSummary() view returns (uint32 curEpoch, uint32 syncedEpoch, uint256 activeTickets, uint256 depositedTickets, uint256 withdrawnTickets, uint256 receivedQuote, uint256 paidQuote, uint256 carryQuote, uint256 currentEpochRev)",
  "function getCapsuleCount() view returns (uint256)",
  "function getCapsulesRange(uint256 start, uint256 count) view returns (uint256[] pubKeyX, uint256[] pubKeyY, uint32[] depositEpochs)",
  "function getEpochSummary(uint32 epoch) view returns (uint256 revenue, uint256 activeTickets, uint256 rewardPerTicket, bool finalized)",
  "function getClaimBasePoint(uint32 epoch) view returns (uint256 x, uint256 y)",
  "function getWithdrawBasePoint() view returns (uint256 x, uint256 y)",
  "function isKeyImageUsed(uint256 x, uint256 y) view returns (bool)",
  "function deposit(uint256[2][] pubkeys) returns (uint256 firstCapsuleId)",
  "function claimDividend(uint32 epoch, uint256[] ringIndices, uint256[2] keyImage, uint256 c0, uint256[] s, address recipient, address relayer, uint256 relayerFee)",
  "function claimDividendBatch(uint32 epoch, (uint256[] ringIndices, uint256[2] keyImage, uint256 c0, uint256[] s)[] proofs, address recipient, address relayer, uint256 relayerFeePerCapsule)",
  "function withdrawPrincipal(uint256[] ringIndices, uint256[2] keyImage, uint256 c0, uint256[] s, address recipient, address relayer, uint256 relayerFeeToken)",
  "function withdrawPrincipalBatch((uint256[] ringIndices, uint256[2] keyImage, uint256 c0, uint256[] s)[] proofs, address recipient, address relayer, uint256 relayerFeeTokenPerCapsule)",
  "function syncEpochs(uint256 maxSteps)",
]);
