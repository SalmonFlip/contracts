// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;
import {Test} from "forge-std/Test.sol";
import {GameHandler} from "./handlers/GameHandler.sol";
import {IMinority} from "../src/interfaces/IMinority.sol";
import {Minority} from "../src/Minority.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IExtensions} from "../src/interfaces/IExtensions.sol";
import {console} from "forge-std/console.sol";
import {TestConstants} from "./TestConstants.sol";

contract GameInvariant is Test {
    GameHandler handler;
    IMinority minority;

    address owner;
    address fee;

    function setUp() public {
        owner = address(0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC);
        fee = address(0xFEE);
        minority = new Minority(owner, fee);
        handler = new GameHandler(address(minority));

        // GameHandler inherits CoFheTest, so fuzz touches many externals; restrict via targetSelector
        // to only our handler entrypoints
        bytes4[] memory selectors = new bytes4[](4);
        selectors[0] = GameHandler.bet.selector;
        selectors[1] = GameHandler.reveal.selector;
        selectors[2] = GameHandler.completeRevealWithDecryption.selector;
        selectors[3] = GameHandler.claim.selector;

        targetContract(address(handler));
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    function invariant_fee() external view {
        // Fees flow to feeRecipient only when the game is Finished
        // Exclude non-Finished games when tallying fees
        uint256 total = 0;
        Minority m = Minority(address(minority));
        for (uint256 i = 1; i < handler.GAME_COUNT() + 1; i++) {
            if (m.gameStatus(i) == IExtensions.GameStatus.Finished) {
                uint256 amt = handler.gameTotalValue(i);
                total += amt;
            }
        }

        uint256 expectFee =
            Math.mulDiv(total, TestConstants.PLATFORM_FEE_BPS, TestConstants.MAX_BPS);
        uint256 feeBalance = fee.balance;
        console.log("expect Fee: ", expectFee);
        console.log("fee balance: ", feeBalance);
        assertEq(expectFee, feeBalance, "I1: expect fee isn't equal fee balance");
    }

    function invariant_winner_amount() external view {
        address actor = handler.specialActor();
        uint256 expected = 0;
        Minority m = Minority(address(minority));
        uint8 wVoid = TestConstants.WINNER_VOID;
        for (uint256 i = 1; i < handler.GAME_COUNT() + 1; i++) {
            if (m.gameStatus(i) != IExtensions.GameStatus.Finished) continue;
            for (uint8 t = 0; t < 4; t++) {
                (,,,,,, uint8 winnerSide,) = m.tiers(i, t);
                (uint256 stakeWei, bool settled) = m.betOf(i, t, actor);
                if (stakeWei == 0 || !settled) continue;

                if (winnerSide == wVoid) {
                    // Finished + void: principal refunded
                    expected += stakeWei;
                } else if (handler.specialActorBet(i, t, winnerSide)) {
                    // Matches claimReward: rewardPerWinnerWei each (after-fee pool split by winCount)
                    expected += m.rewardPerWinnerWei(i, t);
                }
            }
        }

        console.log("expected amount: ", expected);
        console.log("actor balance: ", actor.balance);
        console.log("actor claim count: ", handler.specialActorClaimCount());

        assertEq(
            expected, actor.balance, "I2: claimed rewards/refunds don't match specialActor balance"
        );
    }

    function invariant_show() external view {
        Minority m = Minority(address(minority));
        uint8 wVoid = TestConstants.WINNER_VOID;

        for (uint256 gid = 1; gid < handler.GAME_COUNT() + 1; gid++) {
            IExtensions.GameStatus st = m.gameStatus(gid);
            (,, bool revealPending) = m.games(gid);

            if (st == IExtensions.GameStatus.Open) {
                console.log("game", gid, "Open revealPending", revealPending);
            } else if (st == IExtensions.GameStatus.Finished) {
                console.log("game", gid, "status Finished");
            } else {
                console.log("game", gid, "status Closed");
            }

            for (uint8 t = 0; t < 4; t++) {
                uint256 c0 = handler.plainVotes(gid, t, 0);
                uint256 c1 = handler.plainVotes(gid, t, 1);
                uint256 c2 = handler.plainVotes(gid, t, 2);
                console.log("  tier", uint256(t));
                console.log("    per-option counts [0][1][2]", c0, c1, c2);

                if (st == IExtensions.GameStatus.Finished) {
                    (,,,,,, uint8 winnerSide,) = m.tiers(gid, t);
                    if (winnerSide == wVoid) {
                        console.log("    winner VOID (99)");
                    } else {
                        console.log("    winner side", uint256(winnerSide));
                    }
                } else {
                    console.log("    winner on-chain n/a until Finished");
                }
            }
        }
    }
}
