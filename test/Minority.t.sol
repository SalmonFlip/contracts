// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import {CoFheTest} from "../lib/cofhe-mock-contracts/contracts/CoFheTest.sol";
import {TaskManager} from "../lib/cofhe-mock-contracts/contracts/MockTaskManager.sol";
import {Minority} from "../src/Minority.sol";
import {IExtensions} from "../src/interfaces/IExtensions.sol";
import {InEuint8} from "@fhenixprotocol/cofhe-contracts/ICofhe.sol";
import {FHE, euint8, euint64, TASK_MANAGER_ADDRESS} from "@fhenixprotocol/cofhe-contracts/FHE.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {TestConstants} from "./TestConstants.sol";

contract MinorityTest is CoFheTest {
    Minority internal game;
    address internal fee = address(0xFEE);

    function setUp() public {
        vm.chainId(420105);
        vm.startPrank(TM_ADMIN);
        TaskManager(TASK_MANAGER_ADDRESS).setVerifierSigner(address(0));
        vm.stopPrank();
        game = new Minority(address(this), fee);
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

    /// @dev tier0: B=2, A=1, C=0 → sole minority is A; only user2 who bet A wins and can claim.
    function test_tier0_two_B_one_A_minority_A_wins() public {
        address user1 = address(0x1000);
        address user2 = address(0x1001);
        address user3 = address(0x1002);

        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        vm.deal(user1, s);
        vm.deal(user2, s);
        vm.deal(user3, s);

        bytes memory b1 = _enc(1, user1);
        bytes memory a2 = _enc(0, user2);
        bytes memory b3 = _enc(1, user3);
        vm.prank(user1);
        game.bet{value: s}(gid, tier, b1);
        vm.prank(user2);
        game.bet{value: s}(gid, tier, a2);
        vm.prank(user3);
        game.bet{value: s}(gid, tier, b3);

        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);

        (
            euint8 o0,
            euint8 o1,
            euint8 o2,
            euint8 o3,
            euint64 w0,
            euint64 w1,
            euint64 w2,
            euint64 w3
        ) = game.revealCiphers(gid);
        uint8 voidId = TestConstants.WINNER_VOID;
        assertHashValue(o0, uint8(0));
        assertHashValue(o1, voidId);
        assertHashValue(o2, voidId);
        assertHashValue(o3, voidId);
        assertHashValue(w0, uint64(1));
        assertHashValue(w1, uint64(0));
        assertHashValue(w2, uint64(0));
        assertHashValue(w3, uint64(0));

        uint256 feeBefore = fee.balance;
        uint256 pool = s * 3;
        uint256 expectedFee = (pool * TestConstants.PLATFORM_FEE_BPS) / TestConstants.MAX_BPS;

        uint64[4] memory tierPlain = [uint64(1), 0, 0, 0];
        uint8[4] memory tierW = [uint8(0), voidId, voidId, voidId];
        _completeReveal(game, gid, tierW, tierPlain);

        assertEq(fee.balance - feeBefore, expectedFee);
        assertEq(uint256(game.gameStatus(gid)), uint256(IExtensions.GameStatus.Finished));

        uint256 share = pool - expectedFee;
        uint256 u2Before = user2.balance;
        vm.prank(user2);
        game.claimReward(gid, tier, 0, "");
        assertEq(user2.balance - u2Before, share);
    }

    /// @dev A/B one vote each, C unused → tied fewest counts 0 and 1 → earlier side 0 (Alice) wins.
    function test_tie_two_sides_first_vote_wins_alice_claims() public {
        address alice = address(0x1000);
        address bob = address(0x1001);
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));

        uint8 tier = 1;
        uint256 stake = game.tierWei(tier);
        vm.deal(alice, stake);
        vm.deal(bob, stake);
        bytes memory optA = _enc(0, alice);
        bytes memory optB = _enc(1, bob);
        vm.prank(alice);
        game.bet{value: stake}(gid, tier, optA);
        vm.prank(bob);
        game.bet{value: stake}(gid, tier, optB);

        vm.warp(block.timestamp + 2 days);

        game.reveal(gid);

        (
            euint8 o0,
            euint8 o1,
            euint8 o2,
            euint8 o3,
            euint64 w0,
            euint64 w1,
            euint64 w2,
            euint64 w3
        ) = game.revealCiphers(gid);
        uint8 v = TestConstants.WINNER_VOID;
        assertHashValue(o0, v);
        assertHashValue(o1, uint8(0));
        assertHashValue(o2, v);
        assertHashValue(o3, v);
        assertHashValue(w0, uint64(0));
        assertHashValue(w1, uint64(1));
        assertHashValue(w2, uint64(0));
        assertHashValue(w3, uint64(0));

        uint256 pool = stake * 2;
        uint256 expectedFee = (pool * TestConstants.PLATFORM_FEE_BPS) / TestConstants.MAX_BPS;
        uint64[4] memory tierPlain = [uint64(0), 1, 0, 0];
        uint8[4] memory tierW = [uint8(v), 0, v, v];
        _completeReveal(game, gid, tierW, tierPlain);

        assertEq(uint256(game.gameStatus(gid)), uint256(IExtensions.GameStatus.Finished));

        uint256 share = pool - expectedFee;
        uint256 aliceBefore = alice.balance;
        vm.prank(alice);
        game.claimReward(gid, tier, 0, "");
        assertEq(alice.balance - aliceBefore, share);
    }

    /// @dev Order A→0, B→1, C→2, D→2: fewest counts are 0 and 1 → 0 bet first so side 0 wins.
    function test_two_min_counts_first_vote_order_side0_wins() public {
        address a = address(0x1000);
        address b = address(0x1001);
        address c = address(0x1002);
        address d = address(0x1003);

        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 2;
        uint256 stake = game.tierWei(tier);
        vm.deal(a, stake);
        vm.deal(b, stake);
        vm.deal(c, stake);
        vm.deal(d, stake);

        bytes memory e0 = _enc(0, a);
        bytes memory e1 = _enc(1, b);
        bytes memory e2c = _enc(2, c);
        bytes memory e2d = _enc(2, d);
        vm.prank(a);
        game.bet{value: stake}(gid, tier, e0);
        vm.prank(b);
        game.bet{value: stake}(gid, tier, e1);
        vm.prank(c);
        game.bet{value: stake}(gid, tier, e2c);
        vm.prank(d);
        game.bet{value: stake}(gid, tier, e2d);

        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);

        (
            euint8 o0,
            euint8 o1,
            euint8 o2,
            euint8 o3,
            euint64 w0,
            euint64 w1,
            euint64 w2,
            euint64 w3
        ) = game.revealCiphers(gid);
        uint8 v = TestConstants.WINNER_VOID;
        assertHashValue(o0, v);
        assertHashValue(o1, v);
        assertHashValue(o2, uint8(0));
        assertHashValue(o3, v);
        assertHashValue(w0, uint64(0));
        assertHashValue(w1, uint64(0));
        assertHashValue(w2, uint64(1));
        assertHashValue(w3, uint64(0));

        uint256 pool = stake * 4;
        uint256 expectedFee = (pool * TestConstants.PLATFORM_FEE_BPS) / TestConstants.MAX_BPS;
        uint64[4] memory tierPlain = [uint64(0), 0, 1, 0];
        uint8[4] memory tierW = [v, v, 0, v];
        _completeReveal(game, gid, tierW, tierPlain);

        uint256 share = pool - expectedFee;
        uint256 aBefore = a.balance;
        vm.prank(a);
        game.claimReward(gid, tier, 0, "");
        assertEq(a.balance - aBefore, share);
    }

    /// @dev Three-way tie (1,1,1): first-bet order B→A→C → side 1 wins.
    function test_three_way_equal_counts_first_vote_side1_wins() public {
        address uA = address(0x1000);
        address uB = address(0x1001);
        address uC = address(0x1002);

        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 3;
        uint256 stake = game.tierWei(tier);
        vm.deal(uA, stake);
        vm.deal(uB, stake);
        vm.deal(uC, stake);

        bytes memory bFirst = _enc(1, uB);
        bytes memory aSecond = _enc(0, uA);
        bytes memory cThird = _enc(2, uC);
        vm.prank(uB);
        game.bet{value: stake}(gid, tier, bFirst);
        vm.prank(uA);
        game.bet{value: stake}(gid, tier, aSecond);
        vm.prank(uC);
        game.bet{value: stake}(gid, tier, cThird);

        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);

        (
            euint8 o0,
            euint8 o1,
            euint8 o2,
            euint8 o3,
            euint64 w0,
            euint64 w1,
            euint64 w2,
            euint64 w3
        ) = game.revealCiphers(gid);
        uint8 v = TestConstants.WINNER_VOID;
        assertHashValue(o0, v);
        assertHashValue(o1, v);
        assertHashValue(o2, v);
        assertHashValue(o3, uint8(1));
        assertHashValue(w0, uint64(0));
        assertHashValue(w1, uint64(0));
        assertHashValue(w2, uint64(0));
        assertHashValue(w3, uint64(1));

        uint256 pool = stake * 3;
        uint256 expectedFee = (pool * TestConstants.PLATFORM_FEE_BPS) / TestConstants.MAX_BPS;
        uint64[4] memory tierPlain = [uint64(0), 0, 0, 1];
        uint8[4] memory tierW = [uint8(v), v, v, 1];
        _completeReveal(game, gid, tierW, tierPlain);

        uint256 share = pool - expectedFee;
        uint256 bBefore = uB.balance;
        vm.prank(uB);
        game.claimReward(gid, tier, 1, "");
        assertEq(uB.balance - bBefore, share);
    }

    function test_valid_winner_fee_claim() public {
        address a0 = address(0x1000);
        address a1 = address(0x1001);
        address bob = address(0x2000);
        address c0 = address(0x3000);
        address c1 = address(0x3001);

        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));

        uint8 tier = 1;
        uint256 s = game.tierWei(tier);
        vm.deal(a0, s);
        vm.deal(a1, s);
        vm.deal(bob, s);
        vm.deal(c0, s);
        vm.deal(c1, s);

        bytes memory o0a = _enc(0, a0);
        bytes memory o0b = _enc(0, a1);
        bytes memory optBob = _enc(1, bob);
        bytes memory o2a = _enc(2, c0);
        bytes memory o2b = _enc(2, c1);
        vm.prank(a0);
        game.bet{value: s}(gid, tier, o0a);
        vm.prank(a1);
        game.bet{value: s}(gid, tier, o0b);
        vm.prank(bob);
        game.bet{value: s}(gid, tier, optBob);
        vm.prank(c0);
        game.bet{value: s}(gid, tier, o2a);
        vm.prank(c1);
        game.bet{value: s}(gid, tier, o2b);

        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);

        (
            euint8 o0,
            euint8 o1,
            euint8 o2,
            euint8 o3,
            euint64 w0,
            euint64 w1,
            euint64 w2,
            euint64 w3
        ) = game.revealCiphers(gid);
        uint8 voidId = TestConstants.WINNER_VOID;
        assertHashValue(o0, voidId);
        assertHashValue(o1, uint8(1));
        assertHashValue(o2, voidId);
        assertHashValue(o3, voidId);
        assertHashValue(w0, uint64(0));
        assertHashValue(w1, uint64(1));
        assertHashValue(w2, uint64(0));
        assertHashValue(w3, uint64(0));

        uint256 feeBefore = fee.balance;
        uint256 pool = s * 5;
        uint256 expectedFee = (pool * TestConstants.PLATFORM_FEE_BPS) / TestConstants.MAX_BPS;

        uint64[4] memory tierPlain = [uint64(0), 1, 0, 0];
        uint8[4] memory tierW = [voidId, 1, voidId, voidId];
        _completeReveal(game, gid, tierW, tierPlain);

        assertEq(fee.balance - feeBefore, expectedFee);
        assertEq(uint256(game.gameStatus(gid)), uint256(IExtensions.GameStatus.Finished));

        uint256 afterPool = pool - expectedFee;
        uint256 share = afterPool;

        uint256 uBefore = bob.balance;
        vm.prank(bob);
        game.claimReward(gid, tier, 1, "");
        assertEq(bob.balance - uBefore, share);
    }

    // --- Full minority / first-bet tiebreak matrix (single tier0; Side: A=0, B=1, C=2) ---

    /// No bets on tier → void
    function test_scenario_no_votes_tier_is_void() public {
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);
        (
            euint8 o0,
            euint8 o1,
            euint8 o2,
            euint8 o3,
            euint64 w0,
            euint64 w1,
            euint64 w2,
            euint64 w3
        ) = game.revealCiphers(gid);
        uint8 v = TestConstants.WINNER_VOID;
        assertHashValue(o0, v);
        assertHashValue(o1, v);
        assertHashValue(o2, v);
        assertHashValue(o3, v);
        assertHashValue(w0, uint64(0));
        assertHashValue(w1, uint64(0));
        assertHashValue(w2, uint64(0));
        assertHashValue(w3, uint64(0));
        uint64[4] memory tierPlain;
        uint8[4] memory tierW = [v, v, v, v];
        _completeReveal(game, gid, tierW, tierPlain);
    }

    /// user1,2,3 all bet A → only one side has votes → void
    function test_scenario_all_votes_same_side_void() public {
        address u1 = address(0x5001);
        address u2 = address(0x5002);
        address u3 = address(0x5003);
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        vm.deal(u1, s);
        vm.deal(u2, s);
        vm.deal(u3, s);
        bytes memory a1 = _enc(0, u1);
        bytes memory a2 = _enc(0, u2);
        bytes memory a3 = _enc(0, u3);
        vm.prank(u1);
        game.bet{value: s}(gid, tier, a1);
        vm.prank(u2);
        game.bet{value: s}(gid, tier, a2);
        vm.prank(u3);
        game.bet{value: s}(gid, tier, a3);
        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);
        (
            euint8 o0,
            euint8 o1,
            euint8 o2,
            euint8 o3,
            euint64 w0,
            euint64 w1,
            euint64 w2,
            euint64 w3
        ) = game.revealCiphers(gid);
        uint8 v = TestConstants.WINNER_VOID;
        assertHashValue(o0, v);
        assertHashValue(o1, v);
        assertHashValue(o2, v);
        assertHashValue(o3, v);
        assertHashValue(w0, uint64(0));
        assertHashValue(w1, uint64(0));
        assertHashValue(w2, uint64(0));
        assertHashValue(w3, uint64(0));
        uint64[4] memory tierPlain;
        uint8[4] memory tierW = [v, v, v, v];
        _completeReveal(game, gid, tierW, tierPlain);
    }

    /// Order A → B → C one vote each: three-way tie; earliest bet A(0) wins
    function test_scenario_abc_one_each_order_ABC_winner_A() public {
        address u1 = address(0x6001);
        address u2 = address(0x6002);
        address u3 = address(0x6003);
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        vm.deal(u1, s);
        vm.deal(u2, s);
        vm.deal(u3, s);
        bytes memory eA = _enc(0, u1);
        bytes memory eB = _enc(1, u2);
        bytes memory eC = _enc(2, u3);
        vm.prank(u1);
        game.bet{value: s}(gid, tier, eA);
        vm.prank(u2);
        game.bet{value: s}(gid, tier, eB);
        vm.prank(u3);
        game.bet{value: s}(gid, tier, eC);
        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);
        (
            euint8 o0,
            euint8 o1,
            euint8 o2,
            euint8 o3,
            euint64 w0,
            euint64 w1,
            euint64 w2,
            euint64 w3
        ) = game.revealCiphers(gid);
        uint8 v = TestConstants.WINNER_VOID;
        assertHashValue(o0, uint8(0));
        assertHashValue(o1, v);
        assertHashValue(o2, v);
        assertHashValue(o3, v);
        assertHashValue(w0, uint64(1));
        assertHashValue(w1, uint64(0));
        assertHashValue(w2, uint64(0));
        assertHashValue(w3, uint64(0));
        uint64[4] memory tierPlain;
        uint8[4] memory tierW;
        tierPlain[0] = 1;
        tierW[0] = 0;
        tierW[1] = v;
        tierW[2] = v;
        tierW[3] = v;
        _completeReveal(game, gid, tierW, tierPlain);
    }

    /// 2-2-0, order A A B B: two strongest tied for fewest; first(A) before first(B) → A wins
    function test_scenario_2A_2B_A_first_in_order_wins_A() public {
        address u1 = address(0x7001);
        address u2 = address(0x7002);
        address u3 = address(0x7003);
        address u4 = address(0x7004);
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        vm.deal(u1, s);
        vm.deal(u2, s);
        vm.deal(u3, s);
        vm.deal(u4, s);
        bytes memory a1 = _enc(0, u1);
        bytes memory a2 = _enc(0, u2);
        bytes memory b3 = _enc(1, u3);
        bytes memory b4 = _enc(1, u4);
        vm.prank(u1);
        game.bet{value: s}(gid, tier, a1);
        vm.prank(u2);
        game.bet{value: s}(gid, tier, a2);
        vm.prank(u3);
        game.bet{value: s}(gid, tier, b3);
        vm.prank(u4);
        game.bet{value: s}(gid, tier, b4);
        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);
        (
            euint8 o0,
            euint8 o1,
            euint8 o2,
            euint8 o3,
            euint64 w0,
            euint64 w1,
            euint64 w2,
            euint64 w3
        ) = game.revealCiphers(gid);
        uint8 v = TestConstants.WINNER_VOID;
        assertHashValue(o0, uint8(0));
        assertHashValue(o1, v);
        assertHashValue(o2, v);
        assertHashValue(o3, v);
        assertHashValue(w0, uint64(2));
        assertHashValue(w1, uint64(0));
        assertHashValue(w2, uint64(0));
        assertHashValue(w3, uint64(0));
        uint64[4] memory tierPlain;
        uint8[4] memory tierW;
        tierPlain[0] = 2;
        tierW[0] = 0;
        tierW[1] = v;
        tierW[2] = v;
        tierW[3] = v;
        _completeReveal(game, gid, tierW, tierPlain);
    }

    /// 2-2-2, order A A B B C C: three-way tie; smallest first-bet is A → A wins
    function test_scenario_2A_2B_2C_order_wins_A() public {
        address[6] memory u = [
            address(0x8001),
            address(0x8002),
            address(0x8003),
            address(0x8004),
            address(0x8005),
            address(0x8006)
        ];
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        for (uint256 i; i < 6; i++) {
            vm.deal(u[i], s);
        }
        bytes memory e0 = _enc(0, u[0]);
        bytes memory e1 = _enc(0, u[1]);
        bytes memory e2 = _enc(1, u[2]);
        bytes memory e3 = _enc(1, u[3]);
        bytes memory e4 = _enc(2, u[4]);
        bytes memory e5 = _enc(2, u[5]);
        vm.prank(u[0]);
        game.bet{value: s}(gid, tier, e0);
        vm.prank(u[1]);
        game.bet{value: s}(gid, tier, e1);
        vm.prank(u[2]);
        game.bet{value: s}(gid, tier, e2);
        vm.prank(u[3]);
        game.bet{value: s}(gid, tier, e3);
        vm.prank(u[4]);
        game.bet{value: s}(gid, tier, e4);
        vm.prank(u[5]);
        game.bet{value: s}(gid, tier, e5);
        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);
        (
            euint8 o0,
            euint8 o1,
            euint8 o2,
            euint8 o3,
            euint64 w0,
            euint64 w1,
            euint64 w2,
            euint64 w3
        ) = game.revealCiphers(gid);
        uint8 v = TestConstants.WINNER_VOID;
        assertHashValue(o0, uint8(0));
        assertHashValue(o1, v);
        assertHashValue(o2, v);
        assertHashValue(o3, v);
        assertHashValue(w0, uint64(2));
        assertHashValue(w1, uint64(0));
        assertHashValue(w2, uint64(0));
        assertHashValue(w3, uint64(0));
        uint64[4] memory tierPlain;
        uint8[4] memory tierW;
        tierPlain[0] = 2;
        tierW[0] = 0;
        tierW[1] = v;
        tierW[2] = v;
        tierW[3] = v;
        _completeReveal(game, gid, tierW, tierPlain);
    }

    /// 2-1-0: minority is B(1) → B wins
    function test_scenario_2A_1B_winner_B() public {
        address u1 = address(0x9001);
        address u2 = address(0x9002);
        address u3 = address(0x9003);
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        vm.deal(u1, s);
        vm.deal(u2, s);
        vm.deal(u3, s);
        bytes memory a1 = _enc(0, u1);
        bytes memory a2 = _enc(0, u2);
        bytes memory b3 = _enc(1, u3);
        vm.prank(u1);
        game.bet{value: s}(gid, tier, a1);
        vm.prank(u2);
        game.bet{value: s}(gid, tier, a2);
        vm.prank(u3);
        game.bet{value: s}(gid, tier, b3);
        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);
        (
            euint8 o0,
            euint8 o1,
            euint8 o2,
            euint8 o3,
            euint64 w0,
            euint64 w1,
            euint64 w2,
            euint64 w3
        ) = game.revealCiphers(gid);
        uint8 v = TestConstants.WINNER_VOID;
        assertHashValue(o0, uint8(1));
        assertHashValue(o1, v);
        assertHashValue(o2, v);
        assertHashValue(o3, v);
        assertHashValue(w0, uint64(1));
        assertHashValue(w1, uint64(0));
        assertHashValue(w2, uint64(0));
        assertHashValue(w3, uint64(0));
        uint64[4] memory tierPlain;
        uint8[4] memory tierW;
        tierPlain[0] = 1;
        tierW[0] = 1;
        tierW[1] = v;
        tierW[2] = v;
        tierW[3] = v;
        _completeReveal(game, gid, tierW, tierPlain);
    }

    /// 2-2-1: sole fewest count is C → C wins
    function test_scenario_2A_2B_1C_winner_C() public {
        address[5] memory u =
            [address(0xA001), address(0xA002), address(0xA003), address(0xA004), address(0xA005)];
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        for (uint256 i; i < 5; i++) {
            vm.deal(u[i], s);
        }
        bytes memory a0 = _enc(0, u[0]);
        bytes memory a1 = _enc(0, u[1]);
        bytes memory b2 = _enc(1, u[2]);
        bytes memory b3 = _enc(1, u[3]);
        bytes memory c4 = _enc(2, u[4]);
        vm.prank(u[0]);
        game.bet{value: s}(gid, tier, a0);
        vm.prank(u[1]);
        game.bet{value: s}(gid, tier, a1);
        vm.prank(u[2]);
        game.bet{value: s}(gid, tier, b2);
        vm.prank(u[3]);
        game.bet{value: s}(gid, tier, b3);
        vm.prank(u[4]);
        game.bet{value: s}(gid, tier, c4);
        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);
        (
            euint8 o0,
            euint8 o1,
            euint8 o2,
            euint8 o3,
            euint64 w0,
            euint64 w1,
            euint64 w2,
            euint64 w3
        ) = game.revealCiphers(gid);
        uint8 v = TestConstants.WINNER_VOID;
        assertHashValue(o0, uint8(2));
        assertHashValue(o1, v);
        assertHashValue(o2, v);
        assertHashValue(o3, v);
        assertHashValue(w0, uint64(1));
        assertHashValue(w1, uint64(0));
        assertHashValue(w2, uint64(0));
        assertHashValue(w3, uint64(0));
        uint64[4] memory tierPlain;
        uint8[4] memory tierW;
        tierPlain[0] = 1;
        tierW[0] = 2;
        tierW[1] = v;
        tierW[2] = v;
        tierW[3] = v;
        _completeReveal(game, gid, tierW, tierPlain);
    }

    /// 1-1-3, order A B C C C: weaker pair tied (1,1); earlier bet A(0) wins
    function test_scenario_1A_1B_3C_tiebreak_weaker_AB_A_first_wins() public {
        address[5] memory u =
            [address(0xB001), address(0xB002), address(0xB003), address(0xB004), address(0xB005)];
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        for (uint256 i; i < 5; i++) {
            vm.deal(u[i], s);
        }
        bytes memory e0 = _enc(0, u[0]);
        bytes memory e1 = _enc(1, u[1]);
        bytes memory c2 = _enc(2, u[2]);
        bytes memory c3 = _enc(2, u[3]);
        bytes memory c4 = _enc(2, u[4]);
        vm.prank(u[0]);
        game.bet{value: s}(gid, tier, e0);
        vm.prank(u[1]);
        game.bet{value: s}(gid, tier, e1);
        vm.prank(u[2]);
        game.bet{value: s}(gid, tier, c2);
        vm.prank(u[3]);
        game.bet{value: s}(gid, tier, c3);
        vm.prank(u[4]);
        game.bet{value: s}(gid, tier, c4);
        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);
        (
            euint8 o0,
            euint8 o1,
            euint8 o2,
            euint8 o3,
            euint64 w0,
            euint64 w1,
            euint64 w2,
            euint64 w3
        ) = game.revealCiphers(gid);
        uint8 v = TestConstants.WINNER_VOID;
        assertHashValue(o0, uint8(0));
        assertHashValue(o1, v);
        assertHashValue(o2, v);
        assertHashValue(o3, v);
        assertHashValue(w0, uint64(1));
        assertHashValue(w1, uint64(0));
        assertHashValue(w2, uint64(0));
        assertHashValue(w3, uint64(0));
        uint64[4] memory tierPlain;
        uint8[4] memory tierW;
        tierPlain[0] = 1;
        tierW[0] = 0;
        tierW[1] = v;
        tierW[2] = v;
        tierW[3] = v;
        _completeReveal(game, gid, tierW, tierPlain);
    }

    /// Tied fewest (1,0,1): A and C have bets, B zero → isTie02; earlier bet C(2) wins
    function test_tie02_AC_two_way_min_C_first_wins() public {
        address u1 = address(0xD001);
        address u2 = address(0xD002);
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        vm.deal(u1, s);
        vm.deal(u2, s);
        bytes memory cFirst = _enc(2, u1);
        bytes memory aSecond = _enc(0, u2);
        vm.prank(u1);
        game.bet{value: s}(gid, tier, cFirst);
        vm.prank(u2);
        game.bet{value: s}(gid, tier, aSecond);
        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);
        (
            euint8 o0,
            euint8 o1,
            euint8 o2,
            euint8 o3,
            euint64 w0,
            euint64 w1,
            euint64 w2,
            euint64 w3
        ) = game.revealCiphers(gid);
        uint8 v = TestConstants.WINNER_VOID;
        assertHashValue(o0, uint8(2));
        assertHashValue(o1, v);
        assertHashValue(o2, v);
        assertHashValue(o3, v);
        assertHashValue(w0, uint64(1));
        assertHashValue(w1, uint64(0));
        assertHashValue(w2, uint64(0));
        assertHashValue(w3, uint64(0));
        uint64[4] memory tierPlain;
        uint8[4] memory tierW;
        tierPlain[0] = 1;
        tierW[0] = 2;
        tierW[1] = v;
        tierW[2] = v;
        tierW[3] = v;
        _completeReveal(game, gid, tierW, tierPlain);
    }

    /// Tied fewest (0,1,1): B and C have bets, A zero → isTie12; earlier bet B(1) wins
    function test_tie12_BC_two_way_min_B_first_wins() public {
        address u1 = address(0xD101);
        address u2 = address(0xD102);
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        vm.deal(u1, s);
        vm.deal(u2, s);
        bytes memory bFirst = _enc(1, u1);
        bytes memory cSecond = _enc(2, u2);
        vm.prank(u1);
        game.bet{value: s}(gid, tier, bFirst);
        vm.prank(u2);
        game.bet{value: s}(gid, tier, cSecond);
        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);
        (
            euint8 o0,
            euint8 o1,
            euint8 o2,
            euint8 o3,
            euint64 w0,
            euint64 w1,
            euint64 w2,
            euint64 w3
        ) = game.revealCiphers(gid);
        uint8 v = TestConstants.WINNER_VOID;
        assertHashValue(o0, uint8(1));
        assertHashValue(o1, v);
        assertHashValue(o2, v);
        assertHashValue(o3, v);
        assertHashValue(w0, uint64(1));
        assertHashValue(w1, uint64(0));
        assertHashValue(w2, uint64(0));
        assertHashValue(w3, uint64(0));
        uint64[4] memory tierPlain;
        uint8[4] memory tierW;
        tierPlain[0] = 1;
        tierW[0] = 1;
        tierW[1] = v;
        tierW[2] = v;
        tierW[3] = v;
        _completeReveal(game, gid, tierW, tierPlain);
    }

    /// Three-way 1,1,1 with C first (order C → A → B) → C(2) wins
    function test_three_way_equal_1_1_1_C_first_wins() public {
        address uC = address(0xD201);
        address uA = address(0xD202);
        address uB = address(0xD203);
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        vm.deal(uC, s);
        vm.deal(uA, s);
        vm.deal(uB, s);
        bytes memory eC = _enc(2, uC);
        bytes memory eA = _enc(0, uA);
        bytes memory eB = _enc(1, uB);
        vm.prank(uC);
        game.bet{value: s}(gid, tier, eC);
        vm.prank(uA);
        game.bet{value: s}(gid, tier, eA);
        vm.prank(uB);
        game.bet{value: s}(gid, tier, eB);
        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);
        (
            euint8 o0,
            euint8 o1,
            euint8 o2,
            euint8 o3,
            euint64 w0,
            euint64 w1,
            euint64 w2,
            euint64 w3
        ) = game.revealCiphers(gid);
        uint8 v = TestConstants.WINNER_VOID;
        assertHashValue(o0, uint8(2));
        assertHashValue(o1, v);
        assertHashValue(o2, v);
        assertHashValue(o3, v);
        assertHashValue(w0, uint64(1));
        assertHashValue(w1, uint64(0));
        assertHashValue(w2, uint64(0));
        assertHashValue(w3, uint64(0));
        uint64[4] memory tierPlain;
        uint8[4] memory tierW;
        tierPlain[0] = 1;
        tierW[0] = 2;
        tierW[1] = v;
        tierW[2] = v;
        tierW[3] = v;
        _completeReveal(game, gid, tierW, tierPlain);
    }

    /// 2,2,0 order B B A A: tied fewest 2-2; first(B) before first(A) → B(1) wins
    function test_two_two_zero_BBAA_B_first_wins() public {
        address[4] memory u = [address(0xD301), address(0xD302), address(0xD303), address(0xD304)];
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        for (uint256 i; i < 4; i++) {
            vm.deal(u[i], s);
        }
        bytes memory b0 = _enc(1, u[0]);
        bytes memory b1 = _enc(1, u[1]);
        bytes memory a2 = _enc(0, u[2]);
        bytes memory a3 = _enc(0, u[3]);
        vm.prank(u[0]);
        game.bet{value: s}(gid, tier, b0);
        vm.prank(u[1]);
        game.bet{value: s}(gid, tier, b1);
        vm.prank(u[2]);
        game.bet{value: s}(gid, tier, a2);
        vm.prank(u[3]);
        game.bet{value: s}(gid, tier, a3);
        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);
        (
            euint8 o0,
            euint8 o1,
            euint8 o2,
            euint8 o3,
            euint64 w0,
            euint64 w1,
            euint64 w2,
            euint64 w3
        ) = game.revealCiphers(gid);
        uint8 v = TestConstants.WINNER_VOID;
        assertHashValue(o0, uint8(1));
        assertHashValue(o1, v);
        assertHashValue(o2, v);
        assertHashValue(o3, v);
        assertHashValue(w0, uint64(2));
        assertHashValue(w1, uint64(0));
        assertHashValue(w2, uint64(0));
        assertHashValue(w3, uint64(0));
        uint64[4] memory tierPlain;
        uint8[4] memory tierW;
        tierPlain[0] = 2;
        tierW[0] = 1;
        tierW[1] = v;
        tierW[2] = v;
        tierW[3] = v;
        _completeReveal(game, gid, tierW, tierPlain);
    }

    /// 2,2,2 order B B C C A A: three-way tie; smallest first-bet is B(1) → B(1) wins
    function test_two_two_two_BBC_CAAs_order_B_wins() public {
        address[6] memory u = [
            address(0xD401),
            address(0xD402),
            address(0xD403),
            address(0xD404),
            address(0xD405),
            address(0xD406)
        ];
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        for (uint256 i; i < 6; i++) {
            vm.deal(u[i], s);
        }
        bytes memory e0 = _enc(1, u[0]);
        bytes memory e1 = _enc(1, u[1]);
        bytes memory e2 = _enc(2, u[2]);
        bytes memory e3 = _enc(2, u[3]);
        bytes memory e4 = _enc(0, u[4]);
        bytes memory e5 = _enc(0, u[5]);
        vm.prank(u[0]);
        game.bet{value: s}(gid, tier, e0);
        vm.prank(u[1]);
        game.bet{value: s}(gid, tier, e1);
        vm.prank(u[2]);
        game.bet{value: s}(gid, tier, e2);
        vm.prank(u[3]);
        game.bet{value: s}(gid, tier, e3);
        vm.prank(u[4]);
        game.bet{value: s}(gid, tier, e4);
        vm.prank(u[5]);
        game.bet{value: s}(gid, tier, e5);
        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);
        (
            euint8 o0,
            euint8 o1,
            euint8 o2,
            euint8 o3,
            euint64 w0,
            euint64 w1,
            euint64 w2,
            euint64 w3
        ) = game.revealCiphers(gid);
        uint8 v = TestConstants.WINNER_VOID;
        assertHashValue(o0, uint8(1));
        assertHashValue(o1, v);
        assertHashValue(o2, v);
        assertHashValue(o3, v);
        assertHashValue(w0, uint64(2));
        assertHashValue(w1, uint64(0));
        assertHashValue(w2, uint64(0));
        assertHashValue(w3, uint64(0));
        uint64[4] memory tierPlain;
        uint8[4] memory tierW;
        tierPlain[0] = 2;
        tierW[0] = 1;
        tierW[1] = v;
        tierW[2] = v;
        tierW[3] = v;
        _completeReveal(game, gid, tierW, tierPlain);
    }

    /// Extra: only one bettor on A → tier still void (same rule as all-on-one-side)
    function test_scenario_single_voter_one_side_is_void() public {
        address u1 = address(0xC001);
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        vm.deal(u1, s);
        bytes memory onlyA = _enc(0, u1);
        vm.prank(u1);
        game.bet{value: s}(gid, tier, onlyA);
        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);
        (
            euint8 o0,
            euint8 o1,
            euint8 o2,
            euint8 o3,
            euint64 w0,
            euint64 w1,
            euint64 w2,
            euint64 w3
        ) = game.revealCiphers(gid);
        uint8 v = TestConstants.WINNER_VOID;
        assertHashValue(o0, v);
        assertHashValue(o1, v);
        assertHashValue(o2, v);
        assertHashValue(o3, v);
        assertHashValue(w0, uint64(0));
        assertHashValue(w1, uint64(0));
        assertHashValue(w2, uint64(0));
        assertHashValue(w3, uint64(0));
        uint64[4] memory tierPlain;
        uint8[4] memory tierW = [v, v, v, v];
        _completeReveal(game, gid, tierW, tierPlain);
    }

    // --- close / Closed + refund ---

    function test_close_by_owner_opens_closed_status() public {
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        game.close(gid);
        assertEq(uint256(game.gameStatus(gid)), uint256(IExtensions.GameStatus.Closed));
    }

    function test_close_reverts_non_owner() public {
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        address attacker = address(0xBAD);
        vm.prank(attacker);
        vm.expectRevert(
            abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker)
        );
        game.close(gid);
    }

    function test_close_reverts_not_open() public {
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        game.close(gid);
        vm.expectRevert(IExtensions.CannotClose.selector);
        game.close(gid);
    }

    function test_refund_reverts_while_still_open() public {
        address u1 = address(0xB001);
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        vm.deal(u1, s);
        vm.prank(u1);
        game.bet{value: s}(gid, tier, _enc(0, u1));
        vm.prank(u1);
        vm.expectRevert(IExtensions.GameNotRefundable.selector);
        game.refund(gid, tier);
    }

    function test_close_then_refund_restores_bettors() public {
        address u0 = address(0xC101);
        address u1 = address(0xC102);
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 t0 = 0;
        uint8 t1 = 1;
        uint256 s0 = game.tierWei(t0);
        uint256 s1 = game.tierWei(t1);
        vm.deal(u0, s0);
        vm.deal(u1, s1);
        vm.startPrank(u0);
        game.bet{value: s0}(gid, t0, _enc(0, u0));
        vm.stopPrank();
        vm.startPrank(u1);
        game.bet{value: s1}(gid, t1, _enc(1, u1));
        vm.stopPrank();

        game.close(gid);
        assertEq(uint256(game.gameStatus(gid)), uint256(IExtensions.GameStatus.Closed));

        uint256 aBefore = u0.balance;
        vm.startPrank(u0);
        game.refund(gid, t0);
        vm.stopPrank();
        assertEq(u0.balance - aBefore, s0);

        uint256 bBefore = u1.balance;
        vm.startPrank(u1);
        game.refund(gid, t1);
        vm.stopPrank();
        assertEq(u1.balance - bBefore, s1);
    }

    /// @dev No bets anywhere: `tierPoolWei` all zero; complete can settle without any threshold verify calls.
    function test_completeReveal_all_pools_zero_finishes() public {
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);
        uint8 v = TestConstants.WINNER_VOID;
        uint8[4] memory tierW = [v, v, v, v];
        uint64[4] memory tierPlain;
        _completeReveal(game, gid, tierW, tierPlain);
        assertEq(uint256(game.gameStatus(gid)), uint256(IExtensions.GameStatus.Finished));
    }

    /// @dev Empty tier with non-void / non-zero plaintext counts must revert.
    function test_completeReveal_reverts_invalid_no_stake_tier_plaintext() public {
        address user1 = address(0x1000);
        address user2 = address(0x1001);
        address user3 = address(0x1002);

        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 0;
        uint256 s = game.tierWei(tier);
        vm.deal(user1, s);
        vm.deal(user2, s);
        vm.deal(user3, s);

        bytes memory b1 = _enc(1, user1);
        bytes memory a2 = _enc(0, user2);
        bytes memory b3 = _enc(1, user3);
        vm.prank(user1);
        game.bet{value: s}(gid, tier, b1);
        vm.prank(user2);
        game.bet{value: s}(gid, tier, a2);
        vm.prank(user3);
        game.bet{value: s}(gid, tier, b3);

        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);

        (
            uint64[4] memory t0,
            uint64[4] memory t1,
            uint64[4] memory t2,
            uint64[4] memory f0,
            uint64[4] memory f1,
            uint64[4] memory f2
        ) = _tallyAndFirstPlains(game, gid);

        uint8 voidId = TestConstants.WINNER_VOID;
        uint64[4] memory tierPlain = [uint64(1), 0, 0, 0];
        uint8[4] memory tierW = [uint8(0), uint8(0), voidId, voidId];

        vm.expectRevert(IExtensions.InvalidNoStakeTierPlaintext.selector);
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
}
