// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;
import {IMinority} from "../../src/interfaces/IMinority.sol";
import {CoFheTest} from "../../lib/cofhe-mock-contracts/contracts/CoFheTest.sol";
import {Minority} from "../../src/Minority.sol";
import {IExtensions} from "../../src/interfaces/IExtensions.sol";
import {InEuint8} from "@fhenixprotocol/cofhe-contracts/ICofhe.sol";
import {TestConstants} from "../TestConstants.sol";

contract GameHandler is CoFheTest {
    IMinority _minority;
    uint256 public constant GAME_COUNT = 5;
    uint256[GAME_COUNT] public gameIds;

    address public specialActor;

    uint256 public specialActorClaimCount;

    mapping(uint256 gameId => uint256 value) public gameTotalValue;
    mapping(uint256 gameId => mapping(uint8 tierIdx => uint256[3])) public plainVotes;
    mapping(uint256 gameId => mapping(uint8 tierIdx => uint256 value)) public accountant;
    mapping(uint256 gameId => uint256 count) public betCount;
    mapping(uint256 gameId => mapping(uint8 tierIdx => mapping(uint8 side => bool))) public
        specialActorBet;

    mapping(uint256 => mapping(uint8 => uint32)) private _tierBetSeq;
    mapping(uint256 => mapping(uint8 => uint64[3])) private _firstBetOrd;

    constructor(address _minority_) {
        specialActor = address(0x976EA74026E726554dB657fA54763abd0C3a0aa9);
        _minority = IMinority(_minority_);
        vm.startPrank(Minority(_minority_).owner());
        for (uint256 i = 0; i < GAME_COUNT; i++) {
            _minority.createGame(uint64(block.timestamp) + 24 hours);
        }
        vm.stopPrank();
    }

    function bet(
        address actor,
        uint8 gameId,
        uint8 tierIdx,
        uint8 side,
        uint8 thresholdSpecialActor
    ) external {
        uint256 g = (gameId % GAME_COUNT) + 1; // 1-20
        (uint64 endTime,,) = _minority.games(g);
        if (block.timestamp >= uint256(endTime)) return;

        uint8 s = side % 3; // 0-2
        uint8 t = tierIdx % 4; // 0-3

        // ~1/20 chance to pin an address so invariants can verify winner payout amounts at end
        if (thresholdSpecialActor % GAME_COUNT == 0) {
            actor = specialActor;
            specialActorBet[g][t][s] = true;
        }

        // Skip addresses that already bet so the test does not abort
        if (_isAlreadyBet(actor, g, t)) return;

        uint256 amt = _minority.tierWei(t);

        vm.deal(actor, amt);

        vm.startPrank(actor);
        _minority.bet{value: amt}(g, t, _enc(s, actor));

        uint32 ord = _tierBetSeq[g][t] + 1;
        _tierBetSeq[g][t] = ord;
        if (plainVotes[g][t][s] == 0) {
            _firstBetOrd[g][t][s] = uint64(ord);
        }

        accountant[g][t] += amt;
        plainVotes[g][t][s]++;
        betCount[g]++;
        gameTotalValue[g] += amt;
    }

    function reveal(address actor, uint8 gameId) external {
        uint256 g = (gameId % GAME_COUNT) + 1; // 1-20
        if (betCount[g] < 10) return;
        if (IExtensions.GameStatus.Open != _minority.gameStatus(g)) return;

        if (_gameRevealPending(gameId)) return;

        vm.warp(block.timestamp + 25 hours);

        vm.startPrank(actor); // anybody can reveal
        _minority.reveal(g);
    }

    function completeRevealWithDecryption(address actor, uint8 gameId) external {
        uint256 g = (gameId % GAME_COUNT) + 1; // 1-20

        if (IExtensions.GameStatus.Open != _minority.gameStatus(g)) return;
        if (!_gameRevealPending(gameId)) return;

        uint8 wVoid = TestConstants.WINNER_VOID;

        uint8[4] memory tierWinnerSides;
        uint64[4] memory tierPlainCounts;
        uint64[4] memory tierTally0;
        uint64[4] memory tierTally1;
        uint64[4] memory tierTally2;
        uint64[4] memory tierFirst0;
        uint64[4] memory tierFirst1;
        uint64[4] memory tierFirst2;

        for (uint8 i = 0; i < 4; i++) {
            if (accountant[g][i] == 0) {
                tierTally0[i] = 0;
                tierTally1[i] = 0;
                tierTally2[i] = 0;
                tierFirst0[i] = 0;
                tierFirst1[i] = 0;
                tierFirst2[i] = 0;
                tierWinnerSides[i] = wVoid;
                tierPlainCounts[i] = 0;
            } else {
                uint64 c0 = uint64(plainVotes[g][i][0]);
                uint64 c1 = uint64(plainVotes[g][i][1]);
                uint64 c2 = uint64(plainVotes[g][i][2]);
                tierTally0[i] = c0;
                tierTally1[i] = c1;
                tierTally2[i] = c2;
                uint64[3] memory f = _firstBetOrd[g][i];
                tierFirst0[i] = f[0];
                tierFirst1[i] = f[1];
                tierFirst2[i] = f[2];
                (tierWinnerSides[i], tierPlainCounts[i]) =
                    _minorityOutcome(c0, c1, c2, f[0], f[1], f[2], wVoid);
            }
        }

        bytes[] memory tallySigs = new bytes[](24);
        bytes[] memory outSigs = new bytes[](4);
        bytes[] memory cntSigs = new bytes[](4);

        vm.startPrank(actor);
        _minority.completeRevealWithDecryption(
            g,
            tierWinnerSides,
            tierPlainCounts,
            tierTally0,
            tierTally1,
            tierTally2,
            tierFirst0,
            tierFirst1,
            tierFirst2,
            tallySigs,
            outSigs,
            cntSigs
        );
    }

    function claim(uint8 gameId, uint8 tierIdx) external {
        uint256 g = (gameId % GAME_COUNT) + 1; // 1-20
        uint8 t = tierIdx % 4; // 0-3

        if (IExtensions.GameStatus.Finished != _minority.gameStatus(g)) return;
        Minority m = Minority(payable(address(_minority)));
        (,,,,,, uint8 winnerSide,) = m.tiers(g, t);

        if (winnerSide == TestConstants.WINNER_VOID) return;
        if (betCount[g] < 100) return;

        address actor = specialActor;
        (, bool settled) = _minority.betOf(g, t, actor);
        if (settled) return;

        vm.startPrank(actor);
        for (uint8 i = 0; i < 3; i++) {
            if (specialActorBet[g][t][i] && i == winnerSide) {
                // CoFheTest mock: empty proof is accepted, same as Minority.t.sol
                _minority.claimReward(g, t, i, "");
                specialActorClaimCount++;
            }
        }
        vm.stopPrank();
    }

    function _minorityOutcome(
        uint64 c0,
        uint64 c1,
        uint64 c2,
        uint64 f0,
        uint64 f1,
        uint64 f2,
        uint8 wVoid
    ) private pure returns (uint8 finalSide, uint64 wc) {
        uint64 u64Max = type(uint64).max;
        uint64 c0Adj = c0 == 0 ? u64Max : c0;
        uint64 c1Adj = c1 == 0 ? u64Max : c1;
        uint64 c2Adj = c2 == 0 ? u64Max : c2;

        bool atMin0 = c0 > 0 && c0Adj <= c1Adj && c0Adj <= c2Adj;
        bool atMin1 = c1 > 0 && c1Adj <= c0Adj && c1Adj <= c2Adj;
        bool atMin2 = c2 > 0 && c2Adj <= c0Adj && c2Adj <= c1Adj;

        uint8 countMins;
        if (atMin0) countMins++;
        if (atMin1) countMins++;
        if (atMin2) countMins++;

        bool uniqueMin = countMins == 1;
        bool hasTwoWayTie = countMins == 2;
        bool hasThreeWayTie = countMins == 3;

        bool isTie01 = atMin0 && atMin1 && hasTwoWayTie;
        bool isTie02 = atMin0 && atMin2 && hasTwoWayTie;
        bool isTie12 = atMin1 && atMin2 && hasTwoWayTie;

        uint8 sideTieBreak;
        if (isTie01) {
            sideTieBreak = f0 < f1 ? uint8(0) : uint8(1);
        } else if (isTie02) {
            sideTieBreak = f0 < f2 ? uint8(0) : uint8(2);
        } else if (isTie12) {
            sideTieBreak = f1 < f2 ? uint8(1) : uint8(2);
        } else {
            sideTieBreak = wVoid;
        }

        uint64 winCountTie;
        if (isTie01) winCountTie = c0;
        else if (isTie02) winCountTie = c0;
        else if (isTie12) winCountTie = c1;
        else winCountTie = 0;

        uint8 sideThreeWay;
        if (f0 < f1 && f0 < f2) {
            sideThreeWay = 0;
        } else if (f1 < f0 && f1 < f2) {
            sideThreeWay = 1;
        } else if (f2 < f0 && f2 < f1) {
            sideThreeWay = 2;
        } else {
            sideThreeWay = wVoid;
        }

        uint8 finalResult;
        uint64 winCount;
        if (uniqueMin) {
            if (atMin0) {
                finalResult = 0;
                winCount = c0;
            } else if (atMin1) {
                finalResult = 1;
                winCount = c1;
            } else {
                finalResult = 2;
                winCount = c2;
            }
        } else if (hasTwoWayTie) {
            finalResult = sideTieBreak;
            winCount = winCountTie;
        } else if (hasThreeWayTie) {
            finalResult = sideThreeWay;
            winCount = c0;
        } else {
            finalResult = wVoid;
            winCount = 0;
        }

        uint8 nWithVotes;
        if (c0 > 0) nWithVotes++;
        if (c1 > 0) nWithVotes++;
        if (c2 > 0) nWithVotes++;
        if (nWithVotes == 1) {
            return (wVoid, 0);
        }

        return (finalResult, winCount);
    }

    function _enc(uint8 side, address who) private returns (bytes memory) {
        InEuint8 memory inn = createInEuint8(side, 0, who);
        return abi.encode(inn);
    }

    function _gameRevealPending(uint256 gameId) private view returns (bool) {
        uint256 g = (gameId % GAME_COUNT) + 1;
        (,, bool revealPending) = Minority(address(_minority)).games(g);
        return revealPending;
    }

    function _isAlreadyBet(address actor, uint256 gameId, uint8 tierIdx)
        private
        view
        returns (bool)
    {
        (uint256 stakeWei,) = _minority.betOf(gameId, tierIdx, actor);
        return stakeWei > 0;
    }
}
