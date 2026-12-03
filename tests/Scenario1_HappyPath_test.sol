// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "remix_tests.sol";
import "./TestKit.sol";

/// @title Scenario 1: everything works
/// @notice A lender funds the pool, two fans subscribe, the creator builds an income history and takes a growth
///         advance, and the fans' payments repay it automatically. The lender leaves with a profit.
///         The steps run from top to bottom on the same contracts: Remix keeps the state between them.
///         Activity diagram: docs/uml/activity_s1_happy_path.mmd
contract Scenario1HappyPathTest is OpenTapWorld {
    uint256 flexId;      // fan1: flexible stream at 0.01 mUSD per second
    uint256 committedId; // fan2: committed stream at 0.008 mUSD per second (20% discount)

    function beforeAll() public {
        _deployWorld();
    }

    function lenderFundsThePool() public {
        uint256 shares = lender.deposit(pool, LENDER_DEPOSIT);
        Assert.equal(shares, LENDER_DEPOSIT, "1,000 shares for 1,000 mUSD");
        Assert.equal(pool.exchangeRate(), 1e18, "one share = 1 mUSD");
        Assert.ok(_booksMatch(), "pool tokens = cash + reserve");
    }

    function fansSubscribe() public {
        flexId = fan1.open(streams, address(creator), 3_600, false);
        committedId = fan2.open(streams, address(creator), 3_600, true);
        Assert.equal(usd.balanceOf(address(streams)), 36 * M + 28_800_000, "deposits: 36 + 28.8 mUSD");
        Assert.ok(streams.hasAccess(address(fan1), address(creator)), "fan1 may watch");
        Assert.ok(streams.hasAccess(address(fan2), address(creator)), "fan2 may watch");
    }

    function noAdvanceBeforeTheHistoryIsSeasoned() public {
        clock.warp(60);
        _claimBoth(flexId, committedId); // first income: the history starts now
        Assert.equal(usd.balanceOf(TREASURY), 54_000, "5% fee on 1.08 mUSD of streamed money");
        try creator.requestAdvance(pool, 300_000, type(uint256).max) {
            Assert.ok(false, "should revert");
        } catch Error(string memory reason) {
            Assert.equal(reason, "not enough income history yet", "wrong revert reason");
        }
    }

    function threePeriodsOfIncomeUnlockLevelOne() public {
        clock.warp(3 * PERIOD);
        _claimBoth(flexId, committedId);
        // net income so far: 1.026 + 6.156 = 7.182 mUSD, history 360 s = 3 periods
        Assert.equal(pool.averageIncomePerPeriod(address(creator)), 2_394_000, "7.182 mUSD / 3 periods");
        Assert.equal(pool.levelOf(address(creator)), 1, "level 1: seasoned, but no track record yet");
        // limit = 2.394 x 30% x 4 periods / 2.0 coverage = 1.4364 mUSD; level 1 may use 1/4 of it
        Assert.equal(pool.capOf(address(creator)), 359_100, "cap = 1/4 of the limit");
    }

    function creatorTakesAGuardedAdvance() public {
        try creator.requestAdvance(pool, 300_000, 305_999) { // the 2% fee makes owed 306,000
            Assert.ok(false, "should revert");
        } catch Error(string memory reason) {
            Assert.equal(reason, "fee moved: owed above your limit", "maxOwed protects the creator");
        }
        try creator.requestAdvance(pool, 360_000, type(uint256).max) { // owed 367,200 > cap 359,100
            Assert.ok(false, "should revert");
        } catch Error(string memory reason) {
            Assert.equal(reason, "above your cap", "wrong revert reason");
        }

        uint256 before = usd.balanceOf(address(creator));
        creator.requestAdvance(pool, 300_000, 306_000);
        Assert.equal(usd.balanceOf(address(creator)) - before, 300_000, "the creator gets 0.3 mUSD now");
        Assert.equal(_owed(), 306_000, "owed = 0.3 mUSD + 2% fee (the pool is almost idle)");
        Assert.equal(pool.totalPrincipalLeft(), 300_000, "lent out");
        Assert.ok(_booksMatch(), "pool tokens = cash + reserve");
    }

    function everyClaimRepaysAShare() public {
        clock.warp(30);
        streams.claim(committedId); // anyone may claim: 30 s x 0.008 = 0.24 gross, 0.228 net, 30% = 0.0684
        Assert.equal(_owed(), 306_000 - 68_400, "30% of the net claim went to the pool");
        Assert.ok(_booksMatch(), "pool tokens = cash + reserve");
    }

    function advanceIsRepaidAndBuildsARecord() public {
        clock.warp(90); // now exactly one period after the advance
        _claimBoth(flexId, committedId);
        Assert.equal(_owed(), 0, "fully repaid by the fans' payments");
        Assert.ok(_status() == AdvancePool.Status.None, "advance closed");
        Assert.equal(pool.completedAdvances(address(creator)), 1, "it ran one period: counts for the record");
        Assert.equal(pool.reserve(), 600, "10% of the 6,000 fee goes to the reserve");
        Assert.equal(pool.exchangeRate(), 1_000_005_400_000_000_000, "one share is now worth 1.0000054 mUSD");
        Assert.ok(_booksMatch(), "pool tokens = cash + reserve");
    }

    function lenderWithdrawsWithProfit() public {
        uint256 got = lender.withdraw(pool, LENDER_DEPOSIT);
        Assert.equal(got, LENDER_DEPOSIT + 5_400, "1,000 mUSD back plus the fee minus the reserve share");
        Assert.equal(pool.totalSupply(), 0, "all shares burned");
        Assert.equal(usd.balanceOf(address(pool)), 600, "only the reserve stays in the pool");
        Assert.ok(_booksMatch(), "pool tokens = cash + reserve");
    }
}
