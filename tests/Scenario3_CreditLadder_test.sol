// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "remix_tests.sol";
import "./TestKit.sol";

/// @title Scenario 3: an honest creator climbs the credit ladder
/// @notice Repaying on time pays off: after one advance that ran a full period and more income history, the creator
///         reaches level 2 and may borrow about twice as much. Borrowing and repaying in the same minute builds
///         no record, so the ladder cannot be climbed for free.
///         Activity diagram: docs/uml/activity_s3_credit_ladder.mmd
contract Scenario3CreditLadderTest is OpenTapWorld {
    uint256 id1;
    uint256 id2;

    function beforeAll() public {
        _deployWorld();
    }

    function honestCreatorStartsAtLevelOne() public {
        lender.deposit(pool, LENDER_DEPOSIT);
        (id1, id2) = _twoFansAndHistory(3 * 3_600); // two 3-hour subscriptions
        Assert.equal(pool.levelOf(address(creator)), 1, "level 1");
        Assert.equal(pool.capOf(address(creator)), 399_000, "level-1 cap");
    }

    function sameMinuteRepaymentBuildsNoRecord() public {
        creator.requestAdvance(pool, 100_000, type(uint256).max); // owed 102,000
        creator.repay(pool, 102_000);                             // repaid in the same second
        Assert.ok(_status() == AdvancePool.Status.None, "closed");
        Assert.equal(pool.completedAdvances(address(creator)), 0, "a record needs at least one period");
        Assert.equal(pool.reserve(), 200, "the 2,000 fee was still paid: 10% to the reserve");
    }

    function firstAdvanceIsRepaidByClaims() public {
        creator.requestAdvance(pool, 380_000, type(uint256).max);
        Assert.equal(_owed(), 387_600, "380,000 + 2% fee");
        clock.warp(PERIOD);
        _claimBoth(id1, id2); // 1.14 mUSD net per fan, 30% each = 0.684 mUSD > 0.3876 owed
        Assert.equal(_owed(), 0, "repaid by the fans' payments");
        Assert.equal(pool.completedAdvances(address(creator)), 1, "ran one full period: counts");
        Assert.equal(pool.levelOf(address(creator)), 1, "still level 1: 480 s of history, level 2 needs 720 s");
        Assert.ok(_booksMatch(), "pool tokens = cash + reserve");
    }

    function moreHistoryUnlocksLevelTwo() public {
        clock.warp(2 * PERIOD); // the history is now 720 s = two seasoning blocks
        _claimBoth(id1, id2);
        Assert.equal(pool.levelOf(address(creator)), 2, "level 2: two blocks of history and one repaid advance");
        Assert.equal(pool.averageIncomePerPeriod(address(creator)), 2_470_000, "average net income per period");
        Assert.equal(pool.capOf(address(creator)), 741_000, "level 2 may use 2/4 of the limit");
    }

    function biggerAdvanceIsRepaidToo() public {
        creator.requestAdvance(pool, 700_000, type(uint256).max);
        Assert.equal(_owed(), 714_000, "700,000 + 2% fee");
        clock.warp(PERIOD);
        _claimBoth(id1, id2); // repays 2 x 342,000 = 684,000
        Assert.equal(_owed(), 30_000, "30,000 still owed");
        clock.warp(30);
        _claimBoth(id1, id2);
        Assert.equal(_owed(), 0, "repaid");
        Assert.equal(pool.completedAdvances(address(creator)), 2, "the second advance counts too");
    }

    function lendersEarnedTheFees() public {
        // fees 2,000 + 7,600 + 14,000 = 23,600: 10% (2,360) to the reserve, the rest raises the share price
        Assert.equal(pool.reserve(), 2_360, "reserve");
        Assert.equal(pool.totalAssets(), LENDER_DEPOSIT + 21_240, "lenders gained 21,240 units");
        Assert.equal(pool.exchangeRate(), 1_000_021_240_000_000_000, "one share = 1.00002124 mUSD");
        Assert.ok(_booksMatch(), "pool tokens = cash + reserve");
    }
}
