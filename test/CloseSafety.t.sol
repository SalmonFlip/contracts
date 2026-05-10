// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import {CoFheTest} from "../lib/cofhe-mock-contracts/contracts/CoFheTest.sol";
import {TaskManager} from "../lib/cofhe-mock-contracts/contracts/MockTaskManager.sol";
import {Minority} from "../src/Minority.sol";
import {IExtensions} from "../src/interfaces/IExtensions.sol";
import {InEuint8} from "@fhenixprotocol/cofhe-contracts/ICofhe.sol";
import {TASK_MANAGER_ADDRESS} from "@fhenixprotocol/cofhe-contracts/FHE.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @dev `closeSafety`: After cutoff, before `reveal`, when every tier pool is zero, admin may close directly to `Closed` without decrypt/settlement.
contract CloseSafetyTest is CoFheTest {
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

    function test_closeSafety_owner_closes_empty_game_emits_GameClosed() public {
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        vm.warp(block.timestamp + 2 days);

        vm.expectEmit(true, true, true, true);
        emit IExtensions.GameClosed(gid);
        game.closeSafety(gid);

        assertEq(uint256(game.gameStatus(gid)), uint256(IExtensions.GameStatus.Closed));

        (, IExtensions.GameStatus st, bool pending) = game.games(gid);
        assertEq(uint256(st), uint256(IExtensions.GameStatus.Closed));
        assertFalse(pending);
    }

    function test_closeSafety_reverts_non_owner() public {
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        vm.warp(block.timestamp + 2 days);
        address attacker = address(0xBAD);
        vm.prank(attacker);
        vm.expectRevert(
            abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker)
        );
        game.closeSafety(gid);
    }

    function test_closeSafety_reverts_before_deadline() public {
        uint256 gid = game.createGame(uint64(block.timestamp + 10 days));
        vm.expectRevert(IExtensions.GameNotEnded.selector);
        game.closeSafety(gid);
    }

    function test_closeSafety_reverts_unknown_game_GameNotOpen() public {
        uint256 unknownId = game.createGame(uint64(block.timestamp + 1 days)) + 1000;
        vm.warp(block.timestamp + 2 days);
        vm.expectRevert(IExtensions.GameNotOpen.selector);
        game.closeSafety(unknownId);
    }

    function test_closeSafety_reverts_any_tier_has_stake() public {
        address user = address(0x701);
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        uint8 tier = 2;
        uint256 s = game.tierWei(tier);
        vm.deal(user, s);
        vm.prank(user);
        game.bet{value: s}(gid, tier, _enc(0, user));

        vm.warp(block.timestamp + 2 days);
        vm.expectRevert(IExtensions.AlreadyVoted.selector);
        game.closeSafety(gid);
    }

    function test_closeSafety_reverts_after_reveal_pending() public {
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        vm.warp(block.timestamp + 2 days);
        game.reveal(gid);

        vm.expectRevert(IExtensions.RevealNotExpected.selector);
        game.closeSafety(gid);
    }

    function test_closeSafety_reverts_second_call_after_closed() public {
        uint256 gid = game.createGame(uint64(block.timestamp + 1 days));
        vm.warp(block.timestamp + 2 days);
        game.closeSafety(gid);
        // Already Closed; `_checkIfNormalEnding` still expects Open → `GameNotOpen` (before `_close`'s `CannotClose`)
        vm.expectRevert(IExtensions.GameNotOpen.selector);
        game.closeSafety(gid);
    }
}
