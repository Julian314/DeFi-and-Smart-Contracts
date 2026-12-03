// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "remix_tests.sol";
import "./TestKit.sol";

/// @title Edge case: one second and one unit decide at a repayment deadline
/// @notice The schedule says: by the end of period k, at least k/4 of the debt must be repaid (cumulative).
///         We test it exactly at its edges: one second before the deadline, at the deadline with one unit
///         missing, and with exactly the instalment paid. Finally, a tiny payment does not buy time: unlike a
///         "reset the clock on every payment" rule, the next deadline still asks for half the debt in total.
///         Activity diagram: docs/uml/activity_edge_deadline.mmd
contract EdgeCaseScheduleDeadlineTest is OpenTapWorld {
    uint256 startedAt; // T: the moment the advance was paid out

    function beforeAll() public {
        _deployWorld();
    }

    function setupAdvanceAndFansLeave() public {
        lender.deposit(pool, LENDER_DEPOSIT);
        (uint256 id1, uint256 id2) = _twoFansAndHistory(3_600);
        creator.requestAdvance(pool, 300_000, 306_000); // owed 306,000 = 4 instalments of 76,500
        startedAt = clock.time();
        fan1.cancel(streams, id1); // no more claims: from now on only payments by hand count
        fan2.cancel(streams, id2);
        Assert.equal(_owed(), 306_000, "owed");
    }

    function oneSecondBeforeTheDeadlineNothingIsDue() public {
        clock.warp(PERIOD - 1); // T + 119 s
        Assert.equal(pool.minimumRepaid(address(creator)), 0, "the first instalment is not due yet");
        try pool.markDefault(address(creator)) {
            Assert.ok(false, "should revert");
        } catch Error(string memory reason) {
            Assert.equal(reason, "creator is on schedule", "wrong revert reason");
        }
        creator.repay(pool, 76_499); // one unit less than the first instalment
    }

    function atTheDeadlineOneUnitShortIsBehind() public {
        clock.warp(1); // T + 120 s
        Assert.equal(clock.time(), startedAt + PERIOD, "exactly at the first deadline");
        Assert.equal(pool.minimumRepaid(address(creator)), 76_500, "1/4 of 306,000 is due now");
        Assert.equal(_repaid(), 76_499, "repaid so far");
        Assert.ok(pool.isBehindSchedule(address(creator)), "one unit short = behind schedule");
    }

    function oneMoreUnitIsExactlyOnSchedule() public {
        creator.repay(pool, 1);
        Assert.ok(!pool.isBehindSchedule(address(creator)), "76,500 repaid = exactly on schedule");
        try pool.markDefault(address(creator)) {
            Assert.ok(false, "should revert");
        } catch Error(string memory reason) {
            Assert.equal(reason, "creator is on schedule", "wrong revert reason");
        }
    }

    function tinyPaymentsDoNotBuyTime() public {
        creator.repay(pool, 1); // under a "reset the clock" rule this would have bought a new grace period
        clock.warp(PERIOD);     // T + 240 s: the second deadline
        Assert.equal(pool.minimumRepaid(address(creator)), 153_000, "cumulative: 2/4 of 306,000 is due");
        Assert.ok(pool.isBehindSchedule(address(creator)), "76,501 repaid < 153,000");

        uint256 assetsBefore = pool.totalAssets();
        pool.markDefault(address(creator));
        Assert.ok(_status() == AdvancePool.Status.Defaulted, "defaulted");
        // payments go to principal first: 300,000 - 76,501 = 223,499 of principal is written off
        Assert.equal(assetsBefore - pool.totalAssets(), 223_499, "written-off principal");
        Assert.ok(_booksMatch(), "pool tokens = cash + reserve");
    }
}
