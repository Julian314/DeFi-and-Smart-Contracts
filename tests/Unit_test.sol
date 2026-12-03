// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

// "remix_tests.sol" comes with Remix's Solidity Unit Testing plugin. It provides the `Assert` library.
import "remix_tests.sol";
import "./TestKit.sol";

/// @title Unit tests: one behaviour per test, each on a fresh system
/// @notice Remix: Plugin manager -> activate "Solidity Unit Testing" -> choose the folder `tests` -> Run.
///         `beforeEach` deploys new contracts before every test, so no test depends on another one.
///         Amounts are token units: 1 mUSD = 1,000,000 units. The creator's price is 0.01 mUSD per second.
contract UnitTest is OpenTapWorld {
    function beforeEach() public {
        _deployWorld();
    }

    /// 1. Our own ERC-20 (OpenTapERC20), used by MockUSD and by the pool shares
    function tokenHasMetadataFaucetAndAllowances() public {
        Assert.equal(usd.name(), "Mock USD", "name");
        Assert.equal(usd.symbol(), "mUSD", "symbol");
        Assert.equal(uint256(usd.decimals()), 6, "6 decimals, like USDC");

        usd.faucet(); // the test contract gets 10,000 mUSD, after lender, fan1 and fan2
        Assert.equal(usd.balanceOf(address(this)), 10_000 * M, "faucet mints 10,000 mUSD");
        Assert.equal(usd.totalSupply(), 40_000 * M, "minting raises the total supply");

        usd.approve(address(stranger), 50 * M);
        stranger.transferFrom(usd, address(this), address(fan1), 30 * M); // the spender moves our tokens
        Assert.equal(usd.balanceOf(address(fan1)), 10_030 * M, "fan1 received 30 mUSD");
        Assert.equal(usd.allowance(address(this), address(stranger)), 20 * M, "30 of the 50 allowance is used up");

        try stranger.transferFrom(usd, address(this), address(fan1), 21 * M) {
            Assert.ok(false, "spending more than the allowance must revert");
        } catch Error(string memory reason) {
            Assert.equal(reason, "insufficient allowance", "wrong revert reason");
        }
    }

    /// 2. Opening a stream pulls the whole deposit and gives access
    function openPullsTheDepositAndGivesAccess() public {
        uint256 before = usd.balanceOf(address(fan1));
        uint256 id = fan1.open(streams, address(creator), 3_600, false);
        Assert.equal(before - usd.balanceOf(address(fan1)), 3_600 * RATE, "fan prepays one hour = 36 mUSD");
        Assert.equal(usd.balanceOf(address(streams)), 3_600 * RATE, "TapStreams holds the deposit");
        Assert.ok(streams.isActive(id), "stream is active");
        Assert.ok(streams.hasAccess(address(fan1), address(creator)), "the content host sees access");

        try fan1.open(streams, address(creator), 60, false) {
            Assert.ok(false, "a second stream to the same creator must revert");
        } catch Error(string memory reason) {
            Assert.equal(reason, "already subscribed", "wrong revert reason");
        }
    }

    /// 3. A committed stream is 20% cheaper but cannot be cancelled
    function committedStreamIsCheaperButCannotBeCancelled() public {
        uint256 id = fan1.open(streams, address(creator), 3_600, true);
        (, , uint256 rate, , , bool committed) = streams.streams(id);
        Assert.equal(rate, 8_000, "20% discount: 0.008 mUSD per second");
        Assert.ok(committed, "stored as committed");

        try fan1.cancel(streams, id) {
            Assert.ok(false, "cancel must revert");
        } catch Error(string memory reason) {
            Assert.equal(reason, "committed streams cannot be cancelled/refunded", "wrong revert reason");
        }
    }

    /// 4. Guards against dust streams and missing prices
    function dustStreamsAndBadPricesAreRejected() public {
        try fan1.open(streams, address(creator), 5, false) { // 5 s x 0.01 = 0.05 mUSD, below the 0.1 minimum
            Assert.ok(false, "a dust deposit must revert");
        } catch Error(string memory reason) {
            Assert.equal(reason, "deposit below minimum", "wrong revert reason");
        }
        try fan1.open(streams, address(stranger), 3_600, false) { // the stranger never set a price
            Assert.ok(false, "a creator without a price must revert");
        } catch Error(string memory reason) {
            Assert.equal(reason, "creator has no price", "wrong revert reason");
        }
        try creator.setPrice(streams, 0) {
            Assert.ok(false, "price 0 must revert");
        } catch Error(string memory reason) {
            Assert.equal(reason, "price must be greater than 0", "wrong revert reason");
        }
    }

    /// 5. A claim pays the fixed fee first, then the creator. Anyone may call it.
    function claimPaysTheFeeThenTheCreator() public {
        uint256 id = fan1.open(streams, address(creator), 3_600, false);
        clock.warp(600);
        Assert.equal(streams.claimable(id), 600 * RATE, "10 minutes streamed = 6 mUSD");

        streams.claim(id); // the test contract is not the creator, but the money still goes to the creator
        Assert.equal(usd.balanceOf(TREASURY), 300_000, "5% fee to the treasury");
        Assert.equal(usd.balanceOf(address(creator)), 5_700_000, "95% to the creator");
        (uint256 earned, uint256 firstIncomeAt) = streams.creatorStats(address(creator));
        Assert.equal(earned, 5_700_000, "the income history counts net income");
        Assert.equal(firstIncomeAt, clock.time(), "the history starts at the first claim");

        try streams.claim(id) {
            Assert.ok(false, "a second claim in the same second must revert");
        } catch Error(string memory reason) {
            Assert.equal(reason, "nothing to claim", "wrong revert reason");
        }
    }

    /// 6. Cancelling refunds exactly the unused seconds, and only the fan may cancel
    function cancelRefundsOnlyTheUnusedSeconds() public {
        uint256 id = fan1.open(streams, address(creator), 3_600, false);
        clock.warp(1_000);
        try stranger.cancel(streams, id) {
            Assert.ok(false, "a stranger must not cancel");
        } catch Error(string memory reason) {
            Assert.equal(reason, "not your stream", "wrong revert reason");
        }

        uint256 before = usd.balanceOf(address(fan1));
        fan1.cancel(streams, id);
        Assert.equal(usd.balanceOf(address(fan1)) - before, 2_600 * RATE, "refund for the 2,600 unused seconds");
        Assert.ok(!streams.isActive(id), "stream stopped");
        Assert.equal(streams.claimable(id), 1_000 * RATE, "the 1,000 streamed seconds stay with the creator");
    }

    /// 7. The pool is linked once by the deployer; afterwards nobody owns TapStreams
    ///    (guards the fix of a real bug: `renounceOwnership;` without `()` did nothing)
    function poolIsLinkedOnceThenNobodyOwnsTapStreams() public {
        // a fresh TapStreams without a pool: a stranger may not link one
        TapStreamsHarness fresh = _newStreams();
        try stranger.setPool(fresh, pool) {
            Assert.ok(false, "a stranger must not link a pool");
        } catch (bytes memory err) {
            // OpenZeppelin's onlyOwner reverts with a custom error, not a text: compare its 4-byte selector
            Assert.ok(bytes4(err) == Ownable.OwnableUnauthorizedAccount.selector, "onlyOwner stops the stranger");
        }

        // the system from beforeEach: setPool linked the pool and gave up ownership
        Assert.equal(address(streams.pool()), address(pool), "TapStreams routes repayments to this pool");
        Assert.equal(streams.owner(), address(0), "no owner left: nobody can change TapStreams any more");
        try streams.setPool(pool) {
            Assert.ok(false, "even the deployer cannot link a second pool");
        } catch (bytes memory err) {
            Assert.ok(bytes4(err) == Ownable.OwnableUnauthorizedAccount.selector, "the deployer is no longer the owner");
        }
    }

    /// 8. Pool shares (cToken style): the first deposit is 1:1, a withdrawal burns shares
    function poolSharesStartOneToOneAndBurnOnWithdraw() public {
        lender.deposit(pool, 100 * M);
        Assert.equal(pool.balanceOf(address(lender)), 100 * M, "first deposit: 1 share per mUSD");
        Assert.equal(pool.exchangeRate(), 1e18, "exchange rate 1.0 (WAD scale)");

        uint256 got = lender.withdraw(pool, 40 * M);
        Assert.equal(got, 40 * M, "40 shares give back 40 mUSD");
        Assert.equal(pool.balanceOf(address(lender)), 60 * M, "40 shares burned");
        Assert.equal(pool.totalSupply(), 60 * M, "the supply shrinks with the burn");

        try lender.withdraw(pool, 70 * M) {
            Assert.ok(false, "cannot burn more shares than you hold");
        } catch Error(string memory reason) {
            Assert.equal(reason, "not enough shares", "wrong revert reason");
        }
    }

    /// 9. The advance fee follows the two-slope curve of lecture 6.2 (kink at u_opt = 80%)
    function feeFollowsTheTwoSlopeCurve() public {
        Assert.equal(pool.feeBpsAt(0), 200, "2% when the pool is idle");
        Assert.equal(pool.feeBpsAt(4_000), 500, "half way to the kink: 2% + 0.5 x 6%");
        Assert.equal(pool.feeBpsAt(8_000), 800, "8% at the kink");
        Assert.equal(pool.feeBpsAt(9_000), 2_900, "steep slope: 8% + 0.5 x 42%");
        Assert.equal(pool.feeBpsAt(10_000), 5_000, "50% when the pool is fully used");
    }

    /// 10. Only TapStreams may book repayments; nobody can repay a debt that does not exist
    function onlyTapStreamsCanBookRepayments() public {
        try pool.onRepayment(address(creator), 1) { // otherwise anyone could erase a debt without paying
            Assert.ok(false, "must revert");
        } catch Error(string memory reason) {
            Assert.equal(reason, "only TapStreams", "wrong revert reason");
        }
        try stranger.repay(pool, 1) {
            Assert.ok(false, "must revert");
        } catch Error(string memory reason) {
            Assert.equal(reason, "nothing owed", "wrong revert reason");
        }
    }
}
