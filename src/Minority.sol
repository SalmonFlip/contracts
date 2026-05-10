// SPDX-License-Identifier: GPL-3.0-only
pragma solidity ^0.8.25;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IMinority} from "./interfaces/IMinority.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {InEuint8} from "@fhenixprotocol/cofhe-contracts/ICofhe.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {FHE, euint8, euint64, ebool} from "@fhenixprotocol/cofhe-contracts/FHE.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";

/**
 *   ____        _                         _____ _ _
 *  / ___|  __ _| |_ __ ___   ___  _ __   |  ___| (_)_ __
 *  \___ \ / _` | | '_ ` _ \ / _ \| '_ \  | |_  | | | '_ \
 *   ___) | (_| | | | | | | | (_) | | | | |  _| | | | |_) |
 *  |____/ \__,_|_|_| |_| |_|\___/|_| |_| |_|   |_|_| .__/
 *                                                  |_|
 */
contract Minority is Ownable, ReentrancyGuardTransient, IMinority {
    uint8 constant TIER_COUNT = 4;
    uint8 constant WINNER_VOID = 99;
    uint256 constant MAX_BPS = 10_000; // Max Basis Points
    uint256 constant PLATFORM_FEE_BPS = 300;

    uint256 private _nextGameId;
    address private _feeRecipient;
    uint256 private _accumulatedRemWei;

    mapping(uint256 gameId => Game) private _games;
    mapping(uint256 gameId => Tier[TIER_COUNT]) private _tiers;
    mapping(uint256 gameId => EncryptionTier[TIER_COUNT]) private _etiers;
    mapping(uint256 gameId => mapping(uint8 tierIdx => uint256)) private _tierPoolWei;
    mapping(uint256 gameId => mapping(uint8 tierIdx => uint256)) private _tierPoolAfterFeeWei;
    mapping(uint256 gameId => mapping(uint8 tierIdx => uint256)) private _rewardPerWinnerWei;
    mapping(uint256 gameId => mapping(uint8 tierIdx => uint32)) private _tierBetOrderSeq;
    mapping(uint256 gameId => mapping(uint8 tierIdx => mapping(address => Bet))) private _bets;

    constructor(address initialOwner, address _feeRecipient_) Ownable(initialOwner) {
        _feeRecipient = _feeRecipient_;
    }

    // -------------------------------------------------------------------------
    // Periphery
    // -------------------------------------------------------------------------

    function tierWei(uint8 tierIndex) external pure returns (uint256) {
        return _tierWei(tierIndex);
    }

    function betOf(uint256 gameId, uint8 tierIndex, address user)
        external
        view
        returns (uint256 stakeWei, bool settled)
    {
        Bet storage b = _bets[gameId][tierIndex][user];
        return (b.stakeWei, b.settled);
    }

    function gameStatus(uint256 gameId) external view returns (GameStatus) {
        return _games[gameId].status;
    }

    function games(uint256 gameId)
        external
        view
        returns (uint64 endTime, GameStatus status, bool revealPending)
    {
        Game storage g = _games[gameId];
        return (g.endTime, g.status, g.revealPending);
    }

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
        )
    {
        if (tierIndex >= uint256(TIER_COUNT)) revert InvalidTier();
        uint8 ti = SafeCast.toUint8(tierIndex);
        EncryptionTier storage e = _etiers[gameId][ti];
        return
            (
                e.eTally0,
                e.eTally1,
                e.eTally2,
                e.eFirst0,
                e.eFirst1,
                e.eFirst2,
                e.eOutcome,
                e.eWinCount
            );
    }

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
        )
    {
        if (tierIndex >= uint256(TIER_COUNT)) revert InvalidTier();
        uint8 ti = SafeCast.toUint8(tierIndex);
        Tier storage t = _tiers[gameId][ti];
        return
            (t.tally0, t.tally1, t.tally2, t.first0, t.first1, t.first2, t.winnerSide, t.winCount);
    }

    function tierPoolWei(uint256 gameId, uint8 tierIdx) external view returns (uint256) {
        return _tierPoolWei[gameId][tierIdx];
    }

    function tierPoolAfterFeeWei(uint256 gameId, uint8 tierIdx) external view returns (uint256) {
        return _tierPoolAfterFeeWei[gameId][tierIdx];
    }

    function rewardPerWinnerWei(uint256 gameId, uint8 tierIdx) external view returns (uint256) {
        return _rewardPerWinnerWei[gameId][tierIdx];
    }

    function betOfAllTiers(uint256 gameId, address user)
        external
        view
        returns (uint256[4] memory, bool[4] memory)
    {
        uint256[4] memory stakesWei;
        bool[4] memory settled;
        for (uint8 i = 0; i < TIER_COUNT; ++i) {
            Bet storage b = _bets[gameId][i][user];
            stakesWei[i] = b.stakeWei;
            settled[i] = b.settled;
        }
        return (stakesWei, settled);
    }

    function getGameCardView(uint256 gameId, address user)
        external
        view
        returns (GameCardView memory out)
    {
        Game storage g = _games[gameId];
        out.endTime = g.endTime;
        out.status = uint8(g.status);
        out.revealPending = g.revealPending;
        out.winnerVoid = WINNER_VOID;

        for (uint8 i = 0; i < TIER_COUNT; ++i) {
            GameCardTierView memory t;
            t.tierStakeWei = _tierWei(i);
            t.poolWei = _tierPoolWei[gameId][i];
            if (user != address(0)) {
                Bet storage b = _bets[gameId][i][user];
                t.userStakeWei = b.stakeWei;
                t.userSettled = b.settled;
            }
            Tier storage ti = _tiers[gameId][i];
            t.tally0 = ti.tally0;
            t.tally1 = ti.tally1;
            t.tally2 = ti.tally2;
            t.winnerSide = ti.winnerSide;
            t.winCount = ti.winCount;
            t.rewardEachWei = _rewardPerWinnerWei[gameId][i];
            out.tiers[i] = t;
        }
    }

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
        )
    {
        EncryptionTier[TIER_COUNT] storage tr = _etiers[gameId];
        o0 = tr[0].eOutcome;
        o1 = tr[1].eOutcome;
        o2 = tr[2].eOutcome;
        o3 = tr[3].eOutcome;
        w0 = tr[0].eWinCount;
        w1 = tr[1].eWinCount;
        w2 = tr[2].eWinCount;
        w3 = tr[3].eWinCount;
    }

    function getFeeRecipient() external view returns (address) {
        return _feeRecipient;
    }

    function getAccumulatedRemWei() external view returns (uint256) {
        return _accumulatedRemWei;
    }

    // -------------------------------------------------------------------------
    // Transactions
    // -------------------------------------------------------------------------

    function sweep() external onlyOwner nonReentrant {
        uint256 amt = _accumulatedRemWei;
        if (amt == 0) return;
        if (address(this).balance < amt) revert UnderOverFlow();
        _accumulatedRemWei = 0;
        (bool ok,) = _feeRecipient.call{value: amt}("");
        if (!ok) revert TransferFeeFailed();
        emit Sweep(amt, _feeRecipient);
    }

    function setFeeRecipient(address next) external onlyOwner {
        emit FeeRecipientUpdated(_feeRecipient, next);
        _feeRecipient = next;
    }

    function createGame(uint64 endTime) external onlyOwner returns (uint256 gameId) {
        gameId = _create(endTime);
        emit GameCreated(gameId, endTime, msg.sender);
    }

    function createGameBatch(uint64[] calldata endTimeArr) external onlyOwner {
        uint256 len = endTimeArr.length;
        for (uint256 i = 0; i < len; i++) {
            _create(endTimeArr[i]);
        }
    }

    function bet(uint256 gameId, uint8 tierIndex, bytes calldata encryptedOption)
        external
        payable
        nonReentrant
    {
        Game storage g = _games[gameId];
        if (g.endTime == 0) revert GameNotOpen();
        if (g.status != GameStatus.Open) revert GameNotOpen();
        if (block.timestamp >= g.endTime) revert BetWindowClosed();

        uint256 expected = _tierWei(tierIndex);
        if (msg.value != expected) revert WrongStakeAmount();

        Bet storage b = _bets[gameId][tierIndex][msg.sender];
        if (b.stakeWei != 0) revert AlreadyBetThisTier();

        InEuint8 memory input = abi.decode(encryptedOption, (InEuint8));
        euint8 vote = FHE.asEuint8(input);
        FHE.allowThis(vote);
        FHE.allowSender(vote);

        _applyEncryptedVoteToTier(gameId, tierIndex, vote);

        b.encryptedOption = vote;
        b.stakeWei = expected;
        (bool poolAddOk, uint256 newPool) = Math.tryAdd(_tierPoolWei[gameId][tierIndex], expected);
        if (!poolAddOk) revert UnderOverFlow();
        _tierPoolWei[gameId][tierIndex] = newPool;

        emit BetPlaced(gameId, tierIndex, msg.sender, expected);
    }

    function reveal(uint256 gameId) external {
        Game storage g = _games[gameId];
        _checkIfNormalEnding(g);

        EncryptionTier[TIER_COUNT] storage tr = _etiers[gameId];
        for (uint8 i = 0; i < TIER_COUNT; i++) {
            if (_tierPoolWei[gameId][i] == 0) {
                _revealOneTierNoVoted(tr[i]);
            } else {
                _revealOneTier(tr[i]);
            }
        }

        g.revealPending = true;
        emit RevealRequested(gameId);
    }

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
    ) external nonReentrant {
        Game storage g = _games[gameId];
        if (g.endTime == 0) revert GameNotOpen();
        if (!g.revealPending) revert RevealNotExpected();
        if (g.status != GameStatus.Open) revert GameNotOpen();
        if (tallyAndFirstSignatures.length != uint256(6) * TIER_COUNT) {
            revert InvalidTallyFirstDecryptSet();
        }
        if (outcomeSignatures.length != TIER_COUNT) revert InvalidTierOutcomeSet();
        if (tierCountSignatures.length != TIER_COUNT) revert InvalidTierDecryptSet();

        EncryptionTier[TIER_COUNT] storage tr = _etiers[gameId];

        uint256 tallyFirstN;
        for (uint8 j = 0; j < TIER_COUNT; j++) {
            if (_tierPoolWei[gameId][j] > 0) tallyFirstN += 6;
        }
        euint64[] memory batchTallyFirst = new euint64[](tallyFirstN);
        uint64[] memory memTallyFirst = new uint64[](tallyFirstN);
        bytes[] memory tallyFirstSigsMem = new bytes[](tallyFirstN);
        uint256 tf;
        for (uint8 i = 0; i < TIER_COUNT; i++) {
            uint256 b = i * 6;
            if (_tierPoolWei[gameId][i] == 0) {
                _requireNoStakeTierPlaintext(
                    tierTally0[i],
                    tierTally1[i],
                    tierTally2[i],
                    tierFirst0[i],
                    tierFirst1[i],
                    tierFirst2[i],
                    tierWinnerSides[i],
                    tierPlainCounts[i]
                );
            } else {
                batchTallyFirst[tf] = tr[i].eTally0;
                memTallyFirst[tf] = tierTally0[i];
                tallyFirstSigsMem[tf] = tallyAndFirstSignatures[b];
                tf++;
                batchTallyFirst[tf] = tr[i].eTally1;
                memTallyFirst[tf] = tierTally1[i];
                tallyFirstSigsMem[tf] = tallyAndFirstSignatures[b + 1];
                tf++;
                batchTallyFirst[tf] = tr[i].eTally2;
                memTallyFirst[tf] = tierTally2[i];
                tallyFirstSigsMem[tf] = tallyAndFirstSignatures[b + 2];
                tf++;
                batchTallyFirst[tf] = tr[i].eFirst0;
                memTallyFirst[tf] = tierFirst0[i];
                tallyFirstSigsMem[tf] = tallyAndFirstSignatures[b + 3];
                tf++;
                batchTallyFirst[tf] = tr[i].eFirst1;
                memTallyFirst[tf] = tierFirst1[i];
                tallyFirstSigsMem[tf] = tallyAndFirstSignatures[b + 4];
                tf++;
                batchTallyFirst[tf] = tr[i].eFirst2;
                memTallyFirst[tf] = tierFirst2[i];
                tallyFirstSigsMem[tf] = tallyAndFirstSignatures[b + 5];
                tf++;
            }
        }
        if (tallyFirstN > 0) {
            if (!FHE.verifyDecryptResultBatch(batchTallyFirst, memTallyFirst, tallyFirstSigsMem)) {
                revert InvalidThresholdDecrypt();
            }
        }

        uint256 outN;
        for (uint8 j = 0; j < TIER_COUNT; j++) {
            if (_tierPoolWei[gameId][j] > 0) outN++;
        }
        euint8[] memory batchOutcomes = new euint8[](outN);
        uint8[] memory winnerSidesMem = new uint8[](outN);
        bytes[] memory outcomeSigsMem = new bytes[](outN);
        uint256 oi;
        for (uint8 i = 0; i < TIER_COUNT; i++) {
            uint8 winnerSide = tierWinnerSides[i];
            if (winnerSide != WINNER_VOID && winnerSide > uint8(Side.C)) revert InvalidWinnerId();
            if (_tierPoolWei[gameId][i] > 0) {
                batchOutcomes[oi] = tr[i].eOutcome;
                winnerSidesMem[oi] = winnerSide;
                outcomeSigsMem[oi] = outcomeSignatures[i];
                oi++;
            }
        }
        if (outN > 0) {
            if (!FHE.verifyDecryptResultBatch(batchOutcomes, winnerSidesMem, outcomeSigsMem)) {
                revert InvalidThresholdDecrypt();
            }
        }

        uint256 wcN;
        for (uint8 j = 0; j < TIER_COUNT; j++) {
            if (_tierPoolWei[gameId][j] > 0) wcN++;
        }
        euint64[] memory batchWinCounts = new euint64[](wcN);
        uint64[] memory tierCountsMem = new uint64[](wcN);
        bytes[] memory tierSigsMem = new bytes[](wcN);
        uint256 wi;
        for (uint8 i = 0; i < TIER_COUNT; i++) {
            if (_tierPoolWei[gameId][i] > 0) {
                batchWinCounts[wi] = tr[i].eWinCount;
                tierCountsMem[wi] = tierPlainCounts[i];
                tierSigsMem[wi] = tierCountSignatures[i];
                wi++;
            }
        }
        if (wcN > 0) {
            if (!FHE.verifyDecryptResultBatch(batchWinCounts, tierCountsMem, tierSigsMem)) {
                revert InvalidThresholdDecrypt();
            }
        }

        g.revealPending = false;
        g.status = GameStatus.Finished;

        for (uint256 i = 0; i < TIER_COUNT; i++) {
            _tiers[gameId][i] = Tier({
                tally0: tierTally0[i],
                tally1: tierTally1[i],
                tally2: tierTally2[i],
                first0: tierFirst0[i],
                first1: tierFirst1[i],
                first2: tierFirst2[i],
                winnerSide: tierWinnerSides[i],
                winCount: tierPlainCounts[i]
            });
        }

        _collectPlatformFees(gameId);
        _scheduleWinnerShares(gameId);

        emit OutcomeDecrypted(
            gameId,
            _tiers[gameId][0].winnerSide,
            _tiers[gameId][1].winnerSide,
            _tiers[gameId][2].winnerSide,
            _tiers[gameId][3].winnerSide,
            _tiers[gameId][0].winCount,
            _tiers[gameId][1].winCount,
            _tiers[gameId][2].winCount,
            _tiers[gameId][3].winCount
        );
    }

    function claimReward(
        uint256 gameId,
        uint8 tierIndex,
        uint8 option,
        bytes calldata voteDecryptSignature
    ) external nonReentrant {
        Game storage g = _games[gameId];
        if (g.status != GameStatus.Finished) revert GameNotFinished();
        if (tierIndex >= TIER_COUNT) revert InvalidTier();

        uint8 w = _tiers[gameId][tierIndex].winnerSide;
        if (w == WINNER_VOID) revert NotAWinner();

        Bet storage b = _bets[gameId][tierIndex][msg.sender];
        if (b.stakeWei == 0) revert NotParticipant();
        if (b.settled) revert AlreadySettled();

        if (!FHE.verifyDecryptResult(b.encryptedOption, option, voteDecryptSignature)) {
            revert InvalidThresholdDecrypt();
        }
        if (option != w) revert NotAWinner();

        uint256 each = _rewardPerWinnerWei[gameId][tierIndex];
        if (each == 0) revert NotAWinner();

        b.settled = true;

        (bool ok,) = msg.sender.call{value: each}("");
        if (!ok) revert ClaimFailed();
        emit RewardClaimed(gameId, tierIndex, msg.sender, each);
    }

    function refund(uint256 gameId, uint8 tierIndex) external nonReentrant {
        Game storage g = _games[gameId];
        if (tierIndex >= TIER_COUNT) revert InvalidTier();
        if (g.status == GameStatus.Open) revert GameNotRefundable();
        if (g.status == GameStatus.Finished) {
            if (_tiers[gameId][tierIndex].winnerSide != WINNER_VOID) revert NotVoid();
        }

        Bet storage b = _bets[gameId][tierIndex][msg.sender];
        uint256 amt = b.stakeWei;
        if (amt == 0) revert NothingToRefund();
        if (b.settled) revert AlreadySettled();

        b.settled = true;

        (bool ok,) = msg.sender.call{value: amt}("");
        if (!ok) revert RefundFailed();
        emit Refunded(gameId, tierIndex, msg.sender, amt);
    }

    function close(uint256 gameId) external onlyOwner {
        _close(gameId);
    }

    function closeSafety(uint256 gameId) external onlyOwner {
        Game storage g = _games[gameId];
        _checkIfNormalEnding(g);
        for (uint8 i = 0; i < TIER_COUNT; i++) {
            if (_tierPoolWei[gameId][i] > 0) {
                revert AlreadyVoted();
            }
        }
        _close(gameId);
    }

    function _create(uint64 endTime) private returns (uint256 gameId) {
        if (endTime <= block.timestamp) revert BetWindowClosed();
        gameId = ++_nextGameId;
        _games[gameId] = Game({endTime: endTime, status: GameStatus.Open, revealPending: false});
        for (uint8 i = 0; i < TIER_COUNT; i++) {
            _etiers[gameId][i] = EncryptionTier({
                eTally0: _freshZero64(),
                eTally1: _freshZero64(),
                eTally2: _freshZero64(),
                eFirst0: _freshZero64(),
                eFirst1: _freshZero64(),
                eFirst2: _freshZero64(),
                eOutcome: _freshZero8(),
                eWinCount: _freshZero64()
            });
        }
    }

    function _close(uint256 gameId) private {
        Game storage g = _games[gameId];
        if (g.endTime == 0) revert GameNotOpen();
        if (g.status != GameStatus.Open) revert CannotClose();
        g.status = GameStatus.Closed;
        emit GameClosed(gameId);
    }

    function _collectPlatformFees(uint256 gameId) internal {
        uint256 totalFee;
        for (uint8 t = 0; t < TIER_COUNT; t++) {
            uint256 pool = _tierPoolWei[gameId][t];
            if (pool == 0) continue;

            if (_tiers[gameId][t].winnerSide == WINNER_VOID) {
                _tierPoolAfterFeeWei[gameId][t] = pool;
                continue;
            }

            uint256 fee = Math.mulDiv(pool, PLATFORM_FEE_BPS, MAX_BPS);
            uint256 afterFee = pool - fee;
            _tierPoolAfterFeeWei[gameId][t] = afterFee;
            totalFee += fee;
        }

        if (totalFee > 0) {
            (bool ok,) = _feeRecipient.call{value: totalFee}("");
            if (!ok) revert TransferFeeFailed();
            emit FeePaid(gameId, totalFee, _feeRecipient);
        }
    }

    function _revealOneTier(EncryptionTier storage tier) private {
        // IRevealManager.Excute(tier);
    }

    function _requireNoStakeTierPlaintext(
        uint64 tally0,
        uint64 tally1,
        uint64 tally2,
        uint64 first0,
        uint64 first1,
        uint64 first2,
        uint8 winnerSide,
        uint64 winCount
    ) private pure {
        if (tally0 != 0 || tally1 != 0 || tally2 != 0 || first0 != 0 || first1 != 0 || first2 != 0)
        {
            revert InvalidNoStakeTierPlaintext();
        }
        if (winnerSide != WINNER_VOID) revert InvalidNoStakeTierPlaintext();
        if (winCount != 0) revert InvalidNoStakeTierPlaintext();
    }

    function _revealOneTierNoVoted(EncryptionTier storage tier) private {
        tier.eTally0 = _trivialU64ForPublicDecrypt();
        tier.eTally1 = _trivialU64ForPublicDecrypt();
        tier.eTally2 = _trivialU64ForPublicDecrypt();
        tier.eFirst0 = _trivialU64ForPublicDecrypt();
        tier.eFirst1 = _trivialU64ForPublicDecrypt();
        tier.eFirst2 = _trivialU64ForPublicDecrypt();
        tier.eOutcome = FHE.asEuint8(WINNER_VOID);
        tier.eWinCount = FHE.asEuint64(0);
        FHE.allowPublic(tier.eOutcome);
        FHE.allowPublic(tier.eWinCount);
    }

    function _scheduleWinnerShares(uint256 gameId) internal {
        for (uint8 t = 0; t < TIER_COUNT; t++) {
            uint256 pool = _tierPoolAfterFeeWei[gameId][t];
            if (pool == 0 || _tiers[gameId][t].winnerSide == WINNER_VOID) {
                _rewardPerWinnerWei[gameId][t] = 0;
                continue;
            }
            uint64 n = _tiers[gameId][t].winCount;
            if (n == 0) {
                _rewardPerWinnerWei[gameId][t] = 0;
                _tierPoolAfterFeeWei[gameId][t] = 0;
                (bool ok,) = _feeRecipient.call{value: pool}("");
                if (!ok) revert TransferFeeFailed();
                emit FeePaid(gameId, pool, _feeRecipient);
                continue;
            }
            uint256 each = pool / uint256(n);
            uint256 rem = pool - each * uint256(n);
            _rewardPerWinnerWei[gameId][t] = each;
            if (rem > 0) {
                _accumulatedRemWei += rem;
            }
        }
    }

    function _freshZero64() private returns (euint64 v) {
        v = FHE.asEuint64(0);
        FHE.allowThis(v);
    }

    function _freshZero8() private returns (euint8 v) {
        v = FHE.asEuint8(0);
        FHE.allowThis(v);
    }

    function _trivialU64ForPublicDecrypt() private returns (euint64 v) {
        v = FHE.asEuint64(0);
        FHE.allowPublic(v);
    }

    function _applyEncryptedVoteToTier(uint256 gameId, uint8 tierIndex, euint8 vote) private {
        euint64 one = FHE.asEuint64(1);
        euint64 zero = FHE.asEuint64(0);
        euint64 inc0 = FHE.select(FHE.eq(vote, FHE.asEuint8(0)), one, zero);
        euint64 inc1 = FHE.select(FHE.eq(vote, FHE.asEuint8(1)), one, zero);
        euint64 inc2 = FHE.select(FHE.eq(vote, FHE.asEuint8(2)), one, zero);

        if (tierIndex >= TIER_COUNT) revert InvalidTier();
        EncryptionTier storage tier = _etiers[gameId][tierIndex];
        tier.eTally0 = FHE.add(tier.eTally0, inc0);
        tier.eTally1 = FHE.add(tier.eTally1, inc1);
        tier.eTally2 = FHE.add(tier.eTally2, inc2);
        FHE.allowThis(tier.eTally0);
        FHE.allowThis(tier.eTally1);
        FHE.allowThis(tier.eTally2);

        uint32 betOrd = ++_tierBetOrderSeq[gameId][tierIndex];
        euint64 eOrd = FHE.asEuint64(uint256(betOrd));
        FHE.allowThis(eOrd);
        euint64 z64 = FHE.asEuint64(0);
        euint8 u8Zero = FHE.asEuint8(0);
        euint8 u8One = FHE.asEuint8(1);
        euint8 u8Two = FHE.asEuint8(2);
        ebool v0 = FHE.eq(vote, u8Zero);
        ebool v1 = FHE.eq(vote, u8One);
        ebool v2 = FHE.eq(vote, u8Two);
        tier.eFirst0 =
            FHE.select(v0, FHE.select(FHE.eq(tier.eFirst0, z64), eOrd, tier.eFirst0), tier.eFirst0);
        tier.eFirst1 =
            FHE.select(v1, FHE.select(FHE.eq(tier.eFirst1, z64), eOrd, tier.eFirst1), tier.eFirst1);
        tier.eFirst2 =
            FHE.select(v2, FHE.select(FHE.eq(tier.eFirst2, z64), eOrd, tier.eFirst2), tier.eFirst2);
        FHE.allowThis(tier.eFirst0);
        FHE.allowThis(tier.eFirst1);
        FHE.allowThis(tier.eFirst2);
    }

    function _tierWei(uint8 tierIndex) private pure returns (uint256) {
        if (tierIndex == 0) return 0.001 ether;
        if (tierIndex == 1) return 0.01 ether;
        if (tierIndex == 2) return 0.1 ether;
        if (tierIndex == TIER_COUNT - 1) return 1 ether;
        revert InvalidTier();
    }

    function _checkIfNormalEnding(Game storage g) private view {
        if (g.endTime == 0) revert GameNotOpen();
        if (block.timestamp <= g.endTime) revert GameNotEnded();
        if (g.status != GameStatus.Open) revert GameNotOpen();
        if (g.revealPending) revert RevealNotExpected();
    }
}
