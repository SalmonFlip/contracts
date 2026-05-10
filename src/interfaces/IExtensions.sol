// SPDX-License-Identifier: GPL-3.0-only
pragma solidity ^0.8.25;
import {euint8, euint64} from "@fhenixprotocol/cofhe-contracts/FHE.sol";

/**
 *   ____        _                         _____ _ _
 *  / ___|  __ _| |_ __ ___   ___  _ __   |  ___| (_)_ __
 *  \___ \ / _` | | '_ ` _ \ / _ \| '_ \  | |_  | | | '_ \
 *   ___) | (_| | | | | | | | (_) | | | | |  _| | | | |_) |
 *  |____/ \__,_|_|_| |_| |_|\___/|_| |_| |_|   |_|_| .__/
 *                                                  |_|
 */
interface IExtensions {
    enum GameStatus {
        Open,
        Finished,
        Closed
    }

    enum Side {
        A,
        B,
        C
    }

    struct GameCardTierView {
        uint256 tierStakeWei;
        uint256 poolWei;
        uint256 userStakeWei;
        bool userSettled;
        uint64 tally0;
        uint64 tally1;
        uint64 tally2;
        uint8 winnerSide;
        uint64 winCount;
        uint256 rewardEachWei;
    }

    struct GameCardView {
        uint64 endTime;
        uint8 status;
        bool revealPending;
        uint8 winnerVoid;
        GameCardTierView[4] tiers;
    }

    struct EncryptionTier {
        euint64 eTally0;
        euint64 eTally1;
        euint64 eTally2;
        euint64 eFirst0;
        euint64 eFirst1;
        euint64 eFirst2;
        euint8 eOutcome;
        euint64 eWinCount;
    }

    struct Tier {
        uint64 tally0;
        uint64 tally1;
        uint64 tally2;
        uint64 first0;
        uint64 first1;
        uint64 first2;
        uint8 winnerSide;
        uint64 winCount;
    }

    struct Game {
        uint64 endTime;
        GameStatus status;
        bool revealPending;
    }

    struct Bet {
        euint8 encryptedOption;
        uint256 stakeWei;
        bool settled;
    }

    event GameCreated(uint256 indexed gameId, uint64 endTime, address indexed creator);
    event BetPlaced(
        uint256 indexed gameId, uint8 indexed tierIndex, address indexed bettor, uint256 stakeWei
    );
    event RevealRequested(uint256 indexed gameId);
    event OutcomeDecrypted(
        uint256 indexed gameId,
        uint8 w0,
        uint8 w1,
        uint8 w2,
        uint8 w3,
        uint64 n0,
        uint64 n1,
        uint64 n2,
        uint64 n3
    );
    event GameClosed(uint256 indexed gameId);
    event Sweep(uint256 amount, address indexed to);
    event FeeRecipientUpdated(address indexed previous, address indexed next);
    event FeePaid(uint256 indexed gameId, uint256 amount, address indexed to);
    event Refunded(
        uint256 indexed gameId, uint8 indexed tierIndex, address indexed user, uint256 amount
    );
    event RewardClaimed(
        uint256 indexed gameId, uint8 indexed tierIndex, address indexed user, uint256 amount
    );

    error NotVoid();
    error NotAWinner();
    error CannotClose();
    error ClaimFailed();
    error InvalidTier();
    error GameNotOpen();
    error RefundFailed();
    error AlreadyVoted();
    error GameNotEnded();
    error UnderOverFlow();
    error AlreadySettled();
    error NotParticipant();
    error InvalidWinnerId();
    error NothingToRefund();
    error GameNotFinished();
    error BetWindowClosed();
    error WrongStakeAmount();
    error TransferFeeFailed();
    error RevealNotExpected();
    error GameNotRefundable();
    error AlreadyBetThisTier();
    error RevealAlreadyPending();
    error InvalidTierOutcomeSet();
    error InvalidTierDecryptSet();
    error InvalidThresholdDecrypt();
    error InvalidTallyFirstDecryptSet();
    error InvalidNoStakeTierPlaintext();
}
