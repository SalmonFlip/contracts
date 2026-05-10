// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import {CoFheTest} from "../lib/cofhe-mock-contracts/contracts/CoFheTest.sol";
import {TaskManager} from "../lib/cofhe-mock-contracts/contracts/MockTaskManager.sol";
import {Minority} from "../src/Minority.sol";
import {IExtensions} from "../src/interfaces/IExtensions.sol";
import {InEuint8} from "@fhenixprotocol/cofhe-contracts/ICofhe.sol";
import {FHE, euint8, euint64, TASK_MANAGER_ADDRESS} from "@fhenixprotocol/cofhe-contracts/FHE.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {console} from "forge-std/console.sol";
import {TestConstants} from "./TestConstants.sol";

/// @notice End-to-end: 10 games, 200 addresses, up to 100 vote attempts per address (one bet per tier per game),
///         reveal and completeReveal, claims by top voters; asserts fees and payouts.
contract FullFlowE2E is CoFheTest {
    Minority internal game;
    address internal fee = address(0xFEE);

    /// @dev Records successful bet sides (no plaintext FHE choice view on-chain).
    mapping(uint256 => mapping(uint8 => mapping(address => uint8))) private _votedOption;

    uint8 internal constant GAME_COUNT = 10;
    uint8 internal constant ADDR_COUNT = 200;
    uint8 internal constant VOTE_TRIES = 100;

    /// @dev Lowers `test_e2e` stack depth.
    uint64[4][10] private _e2ePv0;
    uint64[4][10] private _e2ePv1;
    uint64[4][10] private _e2ePv2;
    uint32[4][10] private _e2eTierSeq;
    uint64[3][4][10] private _e2eFirstOn;
    uint256[ADDR_COUNT] private _e2eVoteTally;

    function setUp() public {
        vm.chainId(420105);
        vm.startPrank(TM_ADMIN);
        TaskManager(TASK_MANAGER_ADDRESS).setVerifierSigner(address(0));
        vm.stopPrank();
        game = new Minority(address(this), fee);
    }

    function test_e2e_ten_games_votes_fees_and_top_claimer() public {
        uint8 wVoid = TestConstants.WINNER_VOID;

        uint64 endTime = uint64(block.timestamp + 1 days);
        for (uint8 i; i < GAME_COUNT; i++) {
            uint256 gid = game.createGame(endTime);
            assertEq(gid, uint256(i) + 1);
        }

        vm.pauseGasMetering();
        for (uint256 u; u < uint256(ADDR_COUNT); u++) {
            address actor = address(SafeCast.toUint160(uint256(0x100_0000) + u));
            for (uint256 k; k < uint256(VOTE_TRIES); k++) {
                uint256 h = uint256(keccak256(abi.encode("vote", u, k)));
                uint8 gIdx = uint8((h % 10)); // 0..9 maps to games 1..10
                uint256 gid = uint256(gIdx) + 1;
                uint8 t = uint8((h >> 8) % 4);
                uint8 s = uint8((h >> 16) % 3);

                (uint256 staked,) = game.betOf(gid, t, actor);
                if (staked > 0) continue;

                uint256 amt = game.tierWei(t);
                vm.deal(actor, actor.balance + amt);
                bytes memory ev = _enc(s, actor);
                vm.startPrank(actor);
                try game.bet{value: amt}(gid, t, ev) {
                    _votedOption[gid][t][actor] = s;
                    _e2eVoteTally[u]++;
                    uint8 gi = gIdx;
                    uint32 ord = ++_e2eTierSeq[gi][t];
                    if (s == 0) {
                        if (_e2ePv0[gi][t] == 0) _e2eFirstOn[gi][t][0] = uint64(ord);
                        _e2ePv0[gi][t]++;
                    } else if (s == 1) {
                        if (_e2ePv1[gi][t] == 0) _e2eFirstOn[gi][t][1] = uint64(ord);
                        _e2ePv1[gi][t]++;
                    } else {
                        if (_e2ePv2[gi][t] == 0) _e2eFirstOn[gi][t][2] = uint64(ord);
                        _e2ePv2[gi][t]++;
                    }
                } catch (bytes memory) {
                    // AlreadyBet etc.: ignore
                }
                vm.stopPrank();
            }
        }
        vm.resumeGasMetering();

        uint256 bestIdx;
        for (uint256 u = 1; u < uint256(ADDR_COUNT); u++) {
            if (_e2eVoteTally[u] > _e2eVoteTally[bestIdx]) {
                bestIdx = u;
            }
        }
        address topVoter = address(SafeCast.toUint160(uint256(0x100_0000) + bestIdx));
        // Leave gas budget for claim
        vm.deal(topVoter, 5 ether);
        uint256 topBefore = topVoter.balance;

        uint256 feeBefore = fee.balance;

        vm.warp(uint256(endTime) + 1);

        for (uint8 gi = 0; gi < GAME_COUNT; ++gi) {
            uint256 gid = uint256(gi) + 1;
            assertEq(uint256(game.gameStatus(gid)), uint256(IExtensions.GameStatus.Open));
            game.reveal(gid);

            uint8[4] memory tierW;
            uint64[4] memory tierPlain;
            for (uint8 t = 0; t < 4; t++) {
                uint64 c0 = _e2ePv0[gi][t];
                uint64 c1 = _e2ePv1[gi][t];
                uint64 c2 = _e2ePv2[gi][t];
                if (c0 + c1 + c2 == 0) {
                    tierW[t] = wVoid;
                    tierPlain[t] = 0;
                } else {
                    (tierW[t], tierPlain[t]) = _minorityOutcome(
                        c0,
                        c1,
                        c2,
                        _e2eFirstOn[gi][t][0],
                        _e2eFirstOn[gi][t][1],
                        _e2eFirstOn[gi][t][2],
                        wVoid
                    );
                }
            }
            _completeReveal(gid, tierW, tierPlain);
        }
        game.sweep();

        uint256 expectedFeeDelta = _expectedFeeRecipientGain(1, uint256(GAME_COUNT));
        assertEq(
            fee.balance - feeBefore,
            expectedFeeDelta,
            "feeRecipient gain should match platform + remainder + n==0 tail"
        );

        // 3% of settled-tier pools (same as platform fee alone); actual fee also includes per-winner remainder splits, odd tiers, etc.
        uint256 sum3Only = _sumPlatformFeeBpsOnNonVoidTiers(1, uint256(GAME_COUNT));
        assertLe(
            sum3Only, expectedFeeDelta, "platform 3% component should be lte total fee to recipient"
        );

        uint256 expectedWinnings;
        uint256 topVoterWinningMinoritySum;
        uint256 topVoterWinningBetCount;
        for (uint256 gid = 1; gid <= uint256(GAME_COUNT); gid++) {
            for (uint8 t = 0; t < 4; t++) {
                (,,,,,, uint8 w, uint64 winN) = game.tiers(gid, t);
                if (w == wVoid) continue;
                (uint256 st,) = game.betOf(gid, t, topVoter);
                if (st == 0) continue;
                if (_votedOption[gid][t][topVoter] != w) continue;
                topVoterWinningBetCount++;
                topVoterWinningMinoritySum += uint256(winN);
                expectedWinnings += game.rewardPerWinnerWei(gid, t);
            }
        }

        vm.startPrank(topVoter);
        for (uint256 gid = 1; gid <= uint256(GAME_COUNT); gid++) {
            for (uint8 t = 0; t < 4; t++) {
                (,,,,,, uint8 w,) = game.tiers(gid, t);
                if (w == wVoid) continue;
                (uint256 st,) = game.betOf(gid, t, topVoter);
                if (st == 0) continue;
                if (_votedOption[gid][t][topVoter] != w) continue;
                game.claimReward(gid, t, w, "");
            }
        }
        vm.stopPrank();

        // On-chain payout matching expected 97% pool / winners: aligns with `rewardPerWinnerWei` (split after 3% fee, remainder to fee)
        assertEq(
            topVoter.balance - topBefore,
            expectedWinnings,
            "top voter: balance = sum of rewardPerWinnerWei on winning tiers"
        );

        console.log("--- E2E summary ---");
        console.log("1 actual fee balance: ", fee.balance - feeBefore);
        console.log("1 expected fee: ", expectedFeeDelta);
        console.log(" ");
        console.log("2 topVoter total bets (successful): ", _e2eVoteTally[bestIdx]);
        console.log("2 winning bets: ", topVoterWinningBetCount);
        console.log("2 winning bets total: ", topVoterWinningMinoritySum);
        console.log("2 topVoter's balance: ", topVoter.balance - topBefore);
        console.log("2 topVoter winning amount: ", expectedWinnings);
    }

    function _enc(uint8 side, address who) internal returns (bytes memory) {
        InEuint8 memory inn = createInEuint8(side, 0, who);
        return abi.encode(inn);
    }

    function _plainU64(euint64 e) internal view returns (uint64) {
        return uint64(mockStorage(uint256(FHE.unwrap(e))));
    }

    function _tallyAndFirstPlains(uint256 gid)
        internal
        view
        returns (
            uint64[4] memory t0,
            uint64[4] memory t1,
            uint64[4] memory t2,
            uint64[4] memory f0,
            uint64[4] memory f1,
            uint64[4] memory f2
        )
    {
        for (uint256 i; i < 4; i++) {
            (
                euint64 a0,
                euint64 a1,
                euint64 a2,
                euint64 b0,
                euint64 b1,
                euint64 b2,
                euint8 o,
                euint64 wc
            ) = game.etiers(gid, i);
            o;
            wc;
            t0[i] = _plainU64(a0);
            t1[i] = _plainU64(a1);
            t2[i] = _plainU64(a2);
            f0[i] = _plainU64(b0);
            f1[i] = _plainU64(b1);
            f2[i] = _plainU64(b2);
        }
    }

    function _twentyFourEmptySigs() internal pure returns (bytes[] memory s) {
        s = new bytes[](24);
    }

    function _fourEmptySigs() internal pure returns (bytes[] memory s) {
        s = new bytes[](4);
    }

    /// @dev Matches plaintext outcome of `Minority._revealOneTier` / `GameHandler._minorityOutcome`.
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

    function _completeReveal(uint256 gid, uint8[4] memory tierW, uint64[4] memory tierPlain)
        internal
    {
        (
            uint64[4] memory t0,
            uint64[4] memory t1,
            uint64[4] memory t2,
            uint64[4] memory f0,
            uint64[4] memory f1,
            uint64[4] memory f2
        ) = _tallyAndFirstPlains(gid);
        game.completeRevealWithDecryption(
            gid,
            tierW,
            tierPlain,
            t0,
            t1,
            t2,
            f0,
            f1,
            f2,
            _twentyFourEmptySigs(),
            _fourEmptySigs(),
            _fourEmptySigs()
        );
    }

    /// @dev Matches on-chain `FeePaid`: 3% platform fee + remainder splits, whole after-fee tier when winCount==0, etc.
    function _expectedFeeRecipientGain(uint256 gFrom, uint256 gTo) internal view returns (uint256) {
        uint8 wVoid = TestConstants.WINNER_VOID;
        uint256 total;
        for (uint256 g = gFrom; g <= gTo; g++) {
            if (game.gameStatus(g) != IExtensions.GameStatus.Finished) continue;
            for (uint8 t = 0; t < 4; t++) {
                uint256 pool = game.tierPoolWei(g, t);
                if (pool == 0) continue;
                (,,,,,, uint8 w, uint64 n) = game.tiers(g, t);
                if (w == wVoid) continue;

                uint256 fee1 =
                    Math.mulDiv(pool, TestConstants.PLATFORM_FEE_BPS, TestConstants.MAX_BPS);
                uint256 afterFee = pool - fee1;
                if (n == 0) {
                    total += afterFee;
                    continue;
                }
                uint256 each = afterFee / uint256(n);
                uint256 rem = afterFee - each * uint256(n);
                total += fee1 + rem;
            }
        }
        return total;
    }

    /// @dev Sum of 3% from non-void tiers with bets (excludes remainder-split portions, etc.).
    function _sumPlatformFeeBpsOnNonVoidTiers(uint256 gFrom, uint256 gTo)
        internal
        view
        returns (uint256)
    {
        uint8 wVoid = TestConstants.WINNER_VOID;
        uint256 sum3;
        for (uint256 g = gFrom; g <= gTo; g++) {
            if (game.gameStatus(g) != IExtensions.GameStatus.Finished) continue;
            for (uint8 t = 0; t < 4; t++) {
                uint256 pool = game.tierPoolWei(g, t);
                if (pool == 0) continue;
                (,,,,,, uint8 w,) = game.tiers(g, t);
                if (w == wVoid) continue;
                sum3 += Math.mulDiv(pool, TestConstants.PLATFORM_FEE_BPS, TestConstants.MAX_BPS);
            }
        }
        return sum3;
    }
}
