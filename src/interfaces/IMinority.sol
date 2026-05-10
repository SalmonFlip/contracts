// SPDX-License-Identifier: GPL-3.0-only
pragma solidity ^0.8.25;
import {IExtensions} from "./IExtensions.sol";
import {euint8, euint64} from "@fhenixprotocol/cofhe-contracts/FHE.sol";

/**
 *   ____        _                         _____ _ _
 *  / ___|  __ _| |_ __ ___   ___  _ __   |  ___| (_)_ __
 *  \___ \ / _` | | '_ ` _ \ / _ \| '_ \  | |_  | | | '_ \
 *   ___) | (_| | | | | | | | (_) | | | | |  _| | | | |_) |
 *  |____/ \__,_|_|_| |_| |_|\___/|_| |_| |_|   |_|_| .__/
 *                                                  |_|
 */
interface IMinority is IExtensions {
    // -------------------------------------------------------------------------
    // Periphery
    // -------------------------------------------------------------------------
    function games(uint256 gameId)
        external
        view
        returns (uint64 endTime, GameStatus status, bool revealPending);

    function etiers(uint256 gameId, uint256 tierIndex)
        external
        view
        returns (
            euint64 eTally0,
            euint64 eTally1,
            euint64 eTally2,
            euint64 eFirst0,
            euint64 eFirst1,
            euint64 eFirst2,
            euint8 eOutcome,
            euint64 eWinCount
        );

    function tiers(uint256 gameId, uint256 tierIndex)
        external
        view
        returns (
            uint64 tally0,
            uint64 tally1,
            uint64 tally2,
            uint64 first0,
            uint64 first1,
            uint64 first2,
            uint8 winnerSide,
            uint64 winCount
        );

    function tierPoolWei(uint256 gameId, uint8 tierIdx) external view returns (uint256);

    function tierPoolAfterFeeWei(uint256 gameId, uint8 tierIdx) external view returns (uint256);

    function rewardPerWinnerWei(uint256 gameId, uint8 tierIdx) external view returns (uint256);

    function tierWei(uint8 tierIndex) external pure returns (uint256);

    function betOf(uint256 gameId, uint8 tierIndex, address user)
        external
        view
        returns (uint256 stakeWei, bool settled);

    function gameStatus(uint256 gameId) external view returns (GameStatus);

    function betOfAllTiers(uint256 gameId, address user)
        external
        view
        returns (uint256[4] memory stakesWei, bool[4] memory settled);

    function getGameCardView(uint256 gameId, address user)
        external
        view
        returns (GameCardView memory);

    function revealCiphers(uint256 gameId)
        external
        view
        returns (
            euint8 o0,
            euint8 o1,
            euint8 o2,
            euint8 o3,
            euint64 w0,
            euint64 w1,
            euint64 w2,
            euint64 w3
        );

    function getFeeRecipient() external view returns (address);

    function getAccumulatedRemWei() external view returns (uint256);

    // -------------------------------------------------------------------------
    // Transactions
    // -------------------------------------------------------------------------

    /**
     * @notice Sets the address that receives platform fees.
     * @param next New fee recipient.
     */
    function setFeeRecipient(address next) external;

    /**
     * @notice Sweeps accumulated dust wei (indivisible remainder from splitting winner pools by win count) to the fee recipient.
     */
    function sweep() external;

    /**
     * @notice Opens a new game with bets accepted until `endTime`.
     * @param endTime Unix timestamp after which betting closes.
     * @return gameId Identifier of the created game.
     */
    function createGame(uint64 endTime) external returns (uint256 gameId);

    /**
     * @notice Opens multiple games in one transaction.
     * @param endTimeArr Per-game betting deadlines (same semantics as `createGame`).
     */
    function createGameBatch(uint64[] calldata endTimeArr) external;

    /**
     * @notice Places one encrypted vote on a tier; `msg.value` must equal the tier stake.
     * @param gameId Game to bet on.
     * @param tierIndex Tier index (four tiers per game).
     * @param encryptedOption FHE-encoded `InEuint8` vote (option 0, 1, or 2).
     */
    function bet(uint256 gameId, uint8 tierIndex, bytes calldata encryptedOption) external payable;

    /**
     * @notice After the betting window ends, runs homomorphic tally per tier and requests threshold decrypt (`revealPending`).
     * @param gameId Game to reveal.
     */
    function reveal(uint256 gameId) external;

    /**
     * @notice Verifies threshold-decrypt proofs and finalizes the game: writes plaintext tiers, takes fees, schedules winner payouts.
     * @param gameId Game awaiting decryption after `reveal`.
     * @param tierWinnerSides Plaintext minority winner per tier (`WINNER_VOID` if void).
     * @param tierPlainCounts Plaintext winner count per tier.
     * @param tierTally0 Plaintext tally for side 0 per tier.
     * @param tierTally1 Plaintext tally for side 1 per tier.
     * @param tierTally2 Plaintext tally for side 2 per tier.
     * @param tierFirst0 Plaintext first-bet order for side 0 per tier.
     * @param tierFirst1 Plaintext first-bet order for side 1 per tier.
     * @param tierFirst2 Plaintext first-bet order for side 2 per tier.
     * @param tallyAndFirstSignatures Decrypt signatures for eTally* and eFirst* (six per tier in tier order; unused slots for tiers with no pool).
     * @param outcomeSignatures Decrypt signatures for each tier's `eOutcome` (skipped tiers unused).
     * @param tierCountSignatures Decrypt signatures for each tier's `eWinCount` (skipped tiers unused).
     */
    function completeRevealWithDecryption(
        uint256 gameId,
        uint8[4] calldata tierWinnerSides,
        uint64[4] calldata tierPlainCounts,
        uint64[4] calldata tierTally0,
        uint64[4] calldata tierTally1,
        uint64[4] calldata tierTally2,
        uint64[4] calldata tierFirst0,
        uint64[4] calldata tierFirst1,
        uint64[4] calldata tierFirst2,
        bytes[] calldata tallyAndFirstSignatures,
        bytes[] calldata outcomeSignatures,
        bytes[] calldata tierCountSignatures
    ) external;

    /**
     * @notice Winner claims reward for a tier after proving their decrypted vote matches the public winner side.
     * @param gameId Finished game.
     * @param tierIndex Tier to claim.
     * @param option Declared plaintext vote; must equal that tier's `winnerSide`.
     * @param voteDecryptSignature Threshold decrypt proof for `encryptedOption`.
     */
    function claimReward(
        uint256 gameId,
        uint8 tierIndex,
        uint8 option,
        bytes calldata voteDecryptSignature
    ) external;

    /**
     * @notice Refunds stake when allowed: closed games (full refund per tier), or finished tier with void outcome.
     * @param gameId Game to refund from.
     * @param tierIndex Tier slot.
     */
    function refund(uint256 gameId, uint8 tierIndex) external;

    /**
     * @notice Owner closes an open game so participants can withdraw stakes (`Closed`).
     * @param gameId Game to close.
     */
    function close(uint256 gameId) external;

    /**
     * @notice Owner closes after the betting deadline only if every tier has zero pool (no bets placed).
     * @param gameId Game to close safely.
     */
    function closeSafety(uint256 gameId) external;
}
