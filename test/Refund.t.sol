// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import {CoFheTest} from "../lib/cofhe-mock-contracts/contracts/CoFheTest.sol";
import {TaskManager} from "../lib/cofhe-mock-contracts/contracts/MockTaskManager.sol";
import {Minority} from "../src/Minority.sol";
import {IExtensions} from "../src/interfaces/IExtensions.sol";
import {InEuint8} from "@fhenixprotocol/cofhe-contracts/ICofhe.sol";
import {FHE, euint8, euint64, TASK_MANAGER_ADDRESS} from "@fhenixprotocol/cofhe-contracts/FHE.sol";
import {TestConstants} from "./TestConstants.sol";

/// @dev Against `refund`: allowed only in permitted states, and payout never exceeds `betOf.stakeWei`.
contract RefundTest is CoFheTest {
    Minority internal game;
    address internal fee = address(0xFEE);

    function setUp() public {
        vm.chainId(420105);
        vm.startPrank(TM_ADMIN);
        TaskManager(TASK_MANAGER_ADDRESS).setVerifierSigner(address(0));
        vm.stopPrank();
        game = new Minority(address(this), fee);
    }

    // -------------------------------------------------------------------------
    // 1) Refund only when Closed, or Finished with void tier
    // -------------------------------------------------------------------------

    function test_refund_reverts_in_Open() public {
        address u = address(0x7E01);
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        bytes memory enc = _enc(0, u);
        vm.deal(u, s);
        vm.prank(u);
        game.bet{value: s}(gid, tier, enc);
        vm.prank(u);
        vm.expectRevert(IExtensions.GameNotRefundable.selector);
        game.refund(gid, tier);
    }

    function test_refund_reverts_in_Open_even_when_revealPending() public {
        address u = address(0x7E02);
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        bytes memory enc = _enc(0, u);
        vm.deal(u, s);
        vm.prank(u);
        game.bet{value: s}(gid, tier, enc);
        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);
        assertTrue(game.gameStatus(gid) == IExtensions.GameStatus.Open);

        vm.prank(u);
        vm.expectRevert(IExtensions.GameNotRefundable.selector);
        game.refund(gid, tier);
    }

    function test_refund_reverts_in_Finished_when_tier_is_not_void() public {
        address u1 = address(0x7E10);
        address u2 = address(0x7E11);
        address u3 = address(0x7E12);
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        bytes memory b1 = _enc(1, u1);
        bytes memory a2 = _enc(0, u2);
        bytes memory b3 = _enc(1, u3);
        vm.deal(u1, s);
        vm.deal(u2, s);
        vm.deal(u3, s);

        vm.prank(u1);
        game.bet{value: s}(gid, tier, b1);
        vm.prank(u2);
        game.bet{value: s}(gid, tier, a2);
        vm.prank(u3);
        game.bet{value: s}(gid, tier, b3);

        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);
        (euint8 o0,,,, euint64 w0,,,) = game.revealCiphers(gid);
        assertHashValue(o0, uint8(0));
        assertHashValue(w0, uint64(1));
        uint8 v = TestConstants.WINNER_VOID;
        uint64[4] memory tierPlain = [uint64(1), 0, 0, 0];
        uint8[4] memory tierW = [uint8(0), v, v, v];
        _completeReveal(game, gid, tierW, tierPlain);
        assertEq(uint256(game.gameStatus(gid)), uint256(IExtensions.GameStatus.Finished));

        vm.prank(u1);
        vm.expectRevert(IExtensions.NotVoid.selector);
        game.refund(gid, tier);
    }

    function test_refund_succeeds_in_Closed() public {
        address u = address(0x7E20);
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        bytes memory enc = _enc(0, u);
        vm.deal(u, s);
        vm.prank(u);
        game.bet{value: s}(gid, tier, enc);
        game.close(gid);
        (uint256 stake, bool settledBefore) = game.betOf(gid, tier, u);
        assertEq(stake, s);
        assertFalse(settledBefore);

        uint256 beforeB = u.balance;
        vm.prank(u);
        game.refund(gid, tier);
        assertEq(u.balance - beforeB, s);
        (, bool settledAfter) = game.betOf(gid, tier, u);
        assertTrue(settledAfter);
    }

    function test_refund_succeeds_in_Finished_void_tier() public {
        address u = address(0x7E30);
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        bytes memory enc = _enc(0, u);
        vm.deal(u, s);
        vm.prank(u);
        game.bet{value: s}(gid, tier, enc);

        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);
        uint8 v = TestConstants.WINNER_VOID;
        (euint8 o0,,,,,,,) = game.revealCiphers(gid);
        assertHashValue(o0, v);
        uint64[4] memory tierPlain;
        uint8[4] memory tierW = [v, v, v, v];
        _completeReveal(game, gid, tierW, tierPlain);
        assertEq(uint256(game.gameStatus(gid)), uint256(IExtensions.GameStatus.Finished));

        uint256 beforeB = u.balance;
        vm.prank(u);
        game.refund(gid, tier);
        assertEq(u.balance - beforeB, s);
    }

    // -------------------------------------------------------------------------
    // 2) Refund amount ≤ `betOf.stakeWei`; no double-claim
    // -------------------------------------------------------------------------

    function test_refund_transfer_not_exceed_bet_stake() public {
        address u = address(0x7E40);
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        bytes memory enc = _enc(0, u);
        vm.deal(u, s);
        vm.prank(u);
        game.bet{value: s}(gid, tier, enc);
        (uint256 recordedStake,) = game.betOf(gid, tier, u);
        assertEq(recordedStake, s);

        game.close(gid);

        uint256 beforeB = u.balance;
        vm.prank(u);
        vm.expectEmit(true, true, true, true);
        emit IExtensions.Refunded(gid, tier, u, recordedStake);
        game.refund(gid, tier);
        uint256 delta = u.balance - beforeB;
        assertLe(delta, recordedStake);
        assertEq(delta, recordedStake);
    }

    function test_refund_cannot_payout_second_time_exceeds_one_stake() public {
        address u = address(0x7E41);
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        bytes memory enc = _enc(0, u);
        vm.deal(u, s);
        vm.prank(u);
        game.bet{value: s}(gid, tier, enc);
        game.close(gid);

        uint256 b0 = u.balance;
        vm.prank(u);
        game.refund(gid, tier);
        assertEq(u.balance - b0, s);

        vm.prank(u);
        vm.expectRevert(IExtensions.AlreadySettled.selector);
        game.refund(gid, tier);
        assertEq(u.balance, b0 + s);
    }

    function _enc(uint8 side, address who) internal returns (bytes memory) {
        InEuint8 memory inn = createInEuint8(side, 0, who);
        return abi.encode(inn);
    }

    function _fourEmptySigs() internal pure returns (bytes[] memory s) {
        s = new bytes[](4);
    }

    function _twentyFourEmptySigs() internal pure returns (bytes[] memory s) {
        s = new bytes[](24);
    }

    function _plainU64(euint64 e) internal view returns (uint64) {
        return uint64(mockStorage(uint256(FHE.unwrap(e))));
    }

    function _dropOutcomeWin(euint8, euint64) internal pure {}

    function _tallyAndFirstPlains(Minority g, uint256 gid)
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
            ) = g.etiers(gid, i);
            _dropOutcomeWin(o, wc);
            t0[i] = _plainU64(a0);
            t1[i] = _plainU64(a1);
            t2[i] = _plainU64(a2);
            f0[i] = _plainU64(b0);
            f1[i] = _plainU64(b1);
            f2[i] = _plainU64(b2);
        }
    }

    function _completeReveal(
        Minority g,
        uint256 gid,
        uint8[4] memory tierW,
        uint64[4] memory tierPlain
    ) internal {
        (
            uint64[4] memory t0,
            uint64[4] memory t1,
            uint64[4] memory t2,
            uint64[4] memory f0,
            uint64[4] memory f1,
            uint64[4] memory f2
        ) = _tallyAndFirstPlains(g, gid);
        g.completeRevealWithDecryption(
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
}
