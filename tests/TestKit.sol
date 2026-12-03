// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

// TEST ONLY. Never deploy these contracts to Sepolia or mainnet.
// Source: TestClock, the two harnesses and Actor are adapted from our reference test kit
//         (contracts/sketches/advanced/tests/TestKit.sol, written with AI help, see admin/AI_USAGE.md).
//         OpenTapWorld is new. The contracts under test are our own files in the folder above.
// This file has no asserts on purpose: only *_test.sol files get "remix_tests.sol" (the Assert library).
import "../MockUSD.sol";
import "../TapStreams.sol";
import "../AdvancePool.sol";

/// @title TestClock: a fake clock that tests move forward by hand
/// @notice Foundry has `vm.warp` to jump in time; Remix has nothing like it. Our contracts read time only through
///         `_now()`. The test versions below read it from this clock instead of from `block.timestamp`.
contract TestClock {
    uint256 public time;

    constructor() {
        time = block.timestamp; // start at the real time
    }

    /// @notice Jump `_seconds` into the future.
    function warp(uint256 _seconds) external {
        time += _seconds;
    }
}

/// @notice TapStreams with the test clock. All other code is inherited unchanged, so we test the real logic.
contract TapStreamsHarness is TapStreams {
    TestClock public immutable clock;

    constructor(
        IERC20 _usd,
        address _treasury,
        uint256 _feeBps,
        uint256 _commitDiscountBps,
        uint256 _minDeposit,
        TestClock _clock
    ) TapStreams(_usd, _treasury, _feeBps, _commitDiscountBps, _minDeposit) {
        clock = _clock;
    }

    function _now() internal view override returns (uint256) {
        return clock.time();
    }
}

/// @notice AdvancePool with the test clock. It must share the clock with TapStreamsHarness, because the pool
///         compares its own time with the income history stored in TapStreams.
contract AdvancePoolHarness is AdvancePool {
    TestClock public immutable clock;

    constructor(IERC20 _usd, address _streams, Config memory _cfg, TestClock _clock) AdvancePool(_usd, _streams, _cfg) {
        clock = _clock;
    }

    function _now() internal view override returns (uint256) {
        return clock.time();
    }
}

/// @title Actor: a stand-in user (fan, creator, lender or stranger)
/// @notice In a Remix test every call comes from the test contract itself. Each Actor is its own address,
///         so one test can play several people at once. Anyone can make an Actor do anything: fine for tests only.
contract Actor {
    // ---- tokens
    function faucet(MockUSD _usd) external {
        _usd.faucet();
    }

    function approve(IERC20 _token, address _spender) external {
        _token.approve(_spender, type(uint256).max);
    }

    function transfer(IERC20 _token, address _to, uint256 _amount) external {
        _token.transfer(_to, _amount);
    }

    function transferFrom(IERC20 _token, address _from, address _to, uint256 _amount) external {
        _token.transferFrom(_from, _to, _amount);
    }

    // ---- TapStreams
    function setPrice(TapStreams _streams, uint256 _ratePerSecond) external {
        _streams.setPrice(_ratePerSecond);
    }

    function setPool(TapStreams _streams, IAdvancePool _pool) external {
        _streams.setPool(_pool);
    }

    function open(TapStreams _streams, address _creator, uint256 _seconds, bool _committed) external returns (uint256) {
        return _streams.open(_creator, _seconds, _committed);
    }

    function cancel(TapStreams _streams, uint256 _id) external {
        _streams.cancel(_id);
    }

    // ---- AdvancePool
    function deposit(AdvancePool _pool, uint256 _amount) external returns (uint256) {
        return _pool.deposit(_amount);
    }

    function withdraw(AdvancePool _pool, uint256 _shares) external returns (uint256) {
        return _pool.withdraw(_shares);
    }

    function requestAdvance(AdvancePool _pool, uint256 _amount, uint256 _maxOwed) external {
        _pool.requestGrowthAdvance(_amount, _maxOwed);
    }

    function repay(AdvancePool _pool, uint256 _amount) external {
        _pool.repay(_amount);
    }
}

/// @title OpenTapWorld: the shared setup of every test file
/// @notice Deploys a fresh copy of the whole system with the parameters of our Remix demo, in the same order as
///         the real deployment: MockUSD -> TapStreams -> AdvancePool -> TapStreams.setPool(pool).
///         Every test contract inherits it, so the setup lives in one place.
abstract contract OpenTapWorld {
    uint256 internal constant M = 1_000_000;              // 1 mUSD in token units (6 decimals)
    uint256 internal constant RATE = 10_000;              // creator's price: 0.01 mUSD per second
    uint256 internal constant PERIOD = 120;               // one instalment period: 2 minutes
    uint256 internal constant LENDER_DEPOSIT = 1_000 * M; // 1,000 mUSD
    address internal constant TREASURY = address(0xFEE);  // receives the protocol fee

    TestClock internal clock;
    MockUSD internal usd;
    TapStreamsHarness internal streams;
    AdvancePoolHarness internal pool;
    Actor internal lender;
    Actor internal creator;
    Actor internal fan1;
    Actor internal fan2;
    Actor internal stranger; // owns nothing and has no rights

    /// @dev The pool rules of the Remix demo. Durations are in minutes, so a demo runs in minutes (lecture 3.4).
    function _config() internal pure returns (AdvancePool.Config memory) {
        return AdvancePool.Config({
            repayShareBps: 3_000,  // 30% of every net claim repays the advance
            periodMinutes: 2,      // one instalment period = 2 minutes
            termPeriods: 4,        // by the end of period k, at least k/4 of the debt is repaid
            coverageBps: 20_000,   // the repayment share of the income must cover each instalment 2x
            seasoningPeriods: 3,   // 3 periods of income history per credit level
            reserveBps: 1_000,     // 10% of every fee goes to the first-loss reserve
            uOptBps: 8_000,        // kink of the fee curve at 80% utilization
            feeMinBps: 200,        // fee 2% when the pool is idle
            feeOptBps: 800,        // fee 8% at the kink
            feeMaxBps: 5_000       // fee 50% when the pool is fully used
        });
    }

    /// @dev A new TapStreams: 5% protocol fee, 20% discount for committed streams, 0.1 mUSD minimum deposit.
    ///      Keep this the only `new TapStreamsHarness` in the tests: every `new` copies the whole contract's code
    ///      into the test contract, and test contracts must stay below the 48 KB init-code limit (EIP-3860).
    function _newStreams() internal returns (TapStreamsHarness) {
        return new TapStreamsHarness(usd, TREASURY, 500, 2_000, 100_000, clock);
    }

    /// @dev Fresh contracts and fresh users with test money.
    function _deployWorld() internal {
        clock = new TestClock();
        usd = new MockUSD();
        streams = _newStreams();
        pool = new AdvancePoolHarness(usd, address(streams), _config(), clock);
        streams.setPool(pool); // links the two contracts and gives up ownership

        lender = new Actor();
        creator = new Actor();
        fan1 = new Actor();
        fan2 = new Actor();
        stranger = new Actor();
        lender.faucet(usd); // 10,000 mUSD each
        fan1.faucet(usd);
        fan2.faucet(usd);
        lender.approve(usd, address(pool));
        creator.approve(usd, address(pool)); // needed to repay by hand
        fan1.approve(usd, address(streams));
        fan2.approve(usd, address(streams));
        creator.setPrice(streams, RATE);
    }

    /// @dev Pays out both streams in one call. Anyone may claim; here the test contract does it.
    function _claimBoth(uint256 _id1, uint256 _id2) internal {
        uint256[] memory ids = new uint256[](2);
        ids[0] = _id1;
        ids[1] = _id2;
        streams.claimMany(ids);
    }

    /// @dev Two fans open flexible streams of `_seconds`. Claims after 60 s (the history starts) and after
    ///      3 more periods (one seasoning block) give the creator credit level 1.
    function _twoFansAndHistory(uint256 _seconds) internal returns (uint256 id1, uint256 id2) {
        id1 = fan1.open(streams, address(creator), _seconds, false);
        id2 = fan2.open(streams, address(creator), _seconds, false);
        clock.warp(60);
        _claimBoth(id1, id2); // first income: the history starts here
        clock.warp(3 * PERIOD);
        _claimBoth(id1, id2); // 360 s of history = one seasoning block
    }

    /// @dev Readers for the creator's advance (the public getter returns all six struct fields).
    function _owed() internal view returns (uint256 owed) {
        (, owed, , , , ) = pool.advances(address(creator));
    }

    function _repaid() internal view returns (uint256 repaid) {
        (, , , repaid, , ) = pool.advances(address(creator));
    }

    function _status() internal view returns (AdvancePool.Status status) {
        (, , , , , status) = pool.advances(address(creator));
    }

    /// @dev Invariant: the pool's token balance always equals its books (lender cash + reserve).
    ///      Money that is lent out is not in the pool. If this ever fails, the bookkeeping has a bug.
    function _booksMatch() internal view returns (bool) {
        return usd.balanceOf(address(pool)) == pool.cash() + pool.reserve();
    }
}
