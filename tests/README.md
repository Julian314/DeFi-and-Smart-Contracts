# Tests

Remix unit tests for `MockUSD`, `OpenTapERC20`, `TapStreams` and `AdvancePool`:
- 10 unit tests;
- 3 normal scenarios;
- 1 edge case;
- **37 test functions in total, all passing.**

## Run them in Remix
1. Go to **Solidity Compiler** → *Advanced Configurations* and tick **Enable optimization** (200 runs).
   This is required. A test contract deploys the whole system, so it contains the code of every contract it
   creates. Without the optimizer that is 61–67 KB, which is over the 48 KB limit for contract-creation code
   (EIP-3860). With the optimizer it is 34–45 KB.
2. Go to **Plugin manager**, activate **Solidity Unit Testing**, choose the folder `tests`, and click **Run**.

Without Remix, the same engine runs from the command line:
`npx @remix-project/remix-tests -c 0.8.30 -o true -r 200 tests/`
This needs `@openzeppelin/contracts@5.6.1` next to the contracts.

## How the tests work
- **`TestKit.sol`** holds the shared setup. It has no asserts.
  - `TestClock`: Remix has no `vm.warp`, so our contracts read time only through `_now()`.
  - `TapStreamsHarness` and `AdvancePoolHarness` are the real contracts. Their `_now()` reads the `TestClock`,
    so a test can jump forward in time with `clock.warp(seconds)`. All other code is inherited unchanged.
  - `Actor` is a stand-in user. Each Actor has its own address, so one test can play the lender, the creator,
    the fans and a stranger.
  - `OpenTapWorld` deploys a fresh system with the demo parameters, in the real deployment order:
    MockUSD → TapStreams → AdvancePool → `setPool`.
- Remix runs the public functions of a test contract **from top to bottom on the same contracts**.
  - The unit tests use `beforeEach`, so every test starts from a fresh system.
  - Each scenario uses `beforeAll` once. Its steps then tell one story, and every step is one node of the
    matching activity diagram in `docs/uml/`.
- Amounts are in token units: 1 mUSD = 1,000,000. Unless a test says otherwise, it uses:
  - a creator price of 0.01 mUSD per second;
  - a 5% protocol fee and a 20% discount for committed streams;
  - pool periods of 2 minutes, 4 instalments, 2.0× coverage and 3 periods of history per credit level;
  - a fee curve of 2% / 8% / 50% with the kink at 80% utilization.

## What is tested
| File | Test | Checks |
|---|---|---|
| Unit | 1 token | metadata, faucet, allowance spending, "insufficient allowance" |
| Unit | 2 open | the deposit = rate × seconds is pulled; access is given; "already subscribed" |
| Unit | 3 committed | the 20% discount; the stream cannot be cancelled |
| Unit | 4 guards | dust deposit, creator without a price, price 0 |
| Unit | 5 claim | 5% fee to the treasury, 95% to the creator, the income history, "nothing to claim" |
| Unit | 6 cancel | exact refund of the unused seconds; the streamed part stays with the creator; "not your stream" |
| Unit | 7 setPool | only the owner; linked once; then **no owner** (guards the fix of the `renounceOwnership;` bug) |
| Unit | 8 shares | 1:1 first deposit; burn on withdraw; "not enough shares" |
| Unit | 9 fee curve | two slopes of lecture 6.2 at 0, 40, 80, 90 and 100% utilization |
| Unit | 10 access | only TapStreams may book repayments; "nothing owed" |
| Scenario 1 | happy path | deposit → subscribe → history → guarded advance (`maxOwed`, cap) → claims repay → record +1 → lender profit |
| Scenario 2 | default | the fans leave, nothing is repaid → behind schedule → anyone marks the default → lenders lose → creator locked out |
| Scenario 3 | credit ladder | a same-minute repayment builds no record → repaid on time → level 2 → about twice the cap → repaid again |
| Edge case | deadline | at T+119 s nothing is due; at T+120 s, one unit short = behind; exactly on schedule = safe; tiny payments don't buy time |

## Checked
- 37 / 37 tests pass (remix-tests 0.2.91, solc 0.8.30, optimizer on, 200 runs).
- Three deliberate bugs, each in a scratch copy only, made the matching test fail:
  - `renounceOwnership;` without `()` → unit test 7;
  - removing the `only TapStreams` check → unit test 10;
  - a schedule that only ever asks for one instalment → the edge case.
