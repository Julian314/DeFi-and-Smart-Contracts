// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "remix_tests.sol";
import "./TestKit.sol";

/// @title Scenario 2: the fans leave and the advance is never repaid
/// @notice The creator borrows, then both fans cancel. No income arrives and the creator pays nothing by hand.
///         After the first deadline anyone may mark the default. The reserve is still empty (no fee has been
///         earned yet), so the lenders take the whole loss, and the creator cannot borrow again.
///         Activity diagram: docs/uml/activity_s2_default.mmd
contract Scenario2DefaultTest is OpenTapWorld {
    uint256 id1;
    uint256 id2;

    function beforeAll() public {
        _deployWorld();
    }

    function lenderFansAndHistory() public {
        lender.deposit(pool, LENDER_DEPOSIT);
        (id1, id2) = _twoFansAndHistory(3_600);
        Assert.equal(pool.levelOf(address(creator)), 1, "level 1");
        Assert.equal(pool.capOf(address(creator)), 399_000, "cap from 2.66 mUSD average net income per period");
    }

    function creatorTakesAnAdvance() public {
        creator.requestAdvance(pool, 300_000, 306_000);
        Assert.equal(_owed(), 306_000, "owed = 0.3 mUSD + 2% fee");
        Assert.ok(_booksMatch(), "pool tokens = cash + reserve");
    }

    function fansLeaveAndIncomeStops() public {
        uint256 before = usd.balanceOf(address(fan1));
        fan1.cancel(streams, id1);
        fan2.cancel(streams, id2);
        Assert.equal(usd.balanceOf(address(fan1)) - before, 3_180 * RATE, "fan1 gets the 3,180 unused seconds back");
        Assert.ok(!streams.hasAccess(address(fan1), address(creator)), "no more access");
        Assert.equal(streams.claimable(id1) + streams.claimable(id2), 0, "nothing left to claim: no income");
    }

    function nobodyCanDefaultACreatorWhoIsOnSchedule() public {
        try pool.markDefault(address(creator)) {
            Assert.ok(false, "should revert");
        } catch Error(string memory reason) {
            Assert.equal(reason, "creator is on schedule", "nothing is due during the first period");
        }
    }

    function afterOnePeriodTheCreatorIsBehind() public {
        clock.warp(PERIOD);
        Assert.equal(pool.minimumRepaid(address(creator)), 76_500, "1/4 of 306,000 is due after one period");
        Assert.equal(_repaid(), 0, "the creator paid nothing");
        Assert.ok(pool.isBehindSchedule(address(creator)), "behind schedule");
    }

    function anyoneCanMarkTheDefault() public {
        uint256 assetsBefore = pool.totalAssets();
        pool.markDefault(address(creator)); // the test contract plays "anyone"
        Assert.ok(_status() == AdvancePool.Status.Defaulted, "defaulted");
        Assert.equal(assetsBefore - pool.totalAssets(), 300_000, "the reserve was empty: lenders lose the principal");
        Assert.equal(pool.exchangeRate(), 999_700_000_000_000_000, "one share is now worth 0.9997 mUSD");
        Assert.ok(_booksMatch(), "pool tokens = cash + reserve");
    }

    function defaultedCreatorIsLockedOut() public {
        Assert.equal(pool.capOf(address(creator)), 0, "no new credit");
        Assert.equal(_owed(), 306_000, "the debt stays on record: later claims would still repay it");
        try creator.requestAdvance(pool, 1_000, type(uint256).max) {
            Assert.ok(false, "should revert");
        } catch Error(string memory reason) {
            Assert.equal(reason, "address has defaulted", "wrong revert reason");
        }
    }

    function lenderBearsTheLoss() public {
        uint256 got = lender.withdraw(pool, LENDER_DEPOSIT);
        Assert.equal(got, LENDER_DEPOSIT - 300_000, "999.7 mUSD back: the loss is real");
        Assert.equal(pool.totalSupply(), 0, "all shares burned");
        Assert.ok(_booksMatch(), "pool tokens = cash + reserve");
    }
}
