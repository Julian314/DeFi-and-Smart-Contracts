// SPDX-License-Identifier: MIT
pragma solidity ^0.8.3;

//Load OpenZeppelin Contracts
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "./Interfaces.sol";
import "./OpenTapERC20.sol";

/// @title AdvancePool, lenders pool mUSD, creators take advances repaid
///    their stream income
/// @notice lenders get transferable pool shares based on our own ERC-20
///   OpenTapERC20 contract is the share token. Creators borrow against their on-chain income history and
///   a fixed share of every claim repays the advance automatically.
contract AdvancePool is OpenTapERC20, IAdvancePool, ReentrancyGuard {
    using SafeERC20 for IERC20;

    enum Status{
        None, // no open advance
        Active, //advance running, scheduling applies
        Defaulted // behind schedule, loss is bookedclaims still repay
    }

    struct Advance {
        uint256 principalLeft;  //principal not <et paid
        uint256 owed;           // everything still to repay. Principal + fee
        uint256 totalDue;       //principal + fee at beginning
        uint256 repaid;         //everything repaid so far
        uint256 startedAt;      // start of schedule
        Status status;
    }

    struct Config{
        uint256 repayShareBps;      //share of eveyr net claim that repays the advance
        uint256 periodMinutes;      //one instalment period
        uint256 termPeriods;        //advance must be repaid within termPeriods
        uint256 coverageBps;        //debt-service coverage. 20000=>income must cover each instalment 2x
        uint256 seasoningPeriods;   //periods of income history needed for each credit level
        uint256 reserveBps;         //share of fee that foes into reserve
        uint256 uOptBps;            //two slope fee curve
        uint256 feeMinBps;          //fee at 0% utilization
        uint256 feeOptBps;          //the fee at the kink
        uint256 feeMaxBps;          //fee at 100% utili
    }

    uint256 public constant BPS = 10_000;
    uint256 public constant WAD = 1e18;
    uint256 public constant MAX_LEVEL = 4; //1:level determines how much of limit can be used

    IERC20 public immutable usd;
    address public immutable streams; //only contract who can call onRepayment
    uint256 public immutable repayShareBps;
    uint256 public immutable period; //in seconds
    uint256 public immutable termPeriods;
    uint256 public immutable coverageBps;
    uint256 public immutable seasoning; //amount of seconds of history per credit level
    uint256 public immutable reserveBps;
    uint256 public immutable uOptBps;
    uint256 public immutable feeMinBps;
    uint256 public immutable feeOptBps;
    uint256 public immutable feeMaxBps;

    uint256 public cash;                //lender money in the pool
    uint256 public totalPrincipalLeft;  //lent out and not repaid
    uint256 public reserve;             //reserve filled from fees
    mapping(address => Advance) public advances; 
    mapping(address => uint256) public completedAdvances; //repaid svances that ran at least one period

    event Deposited(address indexed lender, uint256 amount, uint256 shares); //indexed for faster log search
    event Withdrawn(address indexed lender, uint256 amount, uint256 shares);
    event AdvanceOpened(address indexed creator, uint256 amount, uint256 fee, uint256 owed);
    event Repaid(address indexed creator, uint256 amount, uint256 owedLeft);
    event AdvanceClosed(address indexed creator, bool countsForLevel);
    event Defaulted(address indexed creator, uint256 loss, uint256 coveredByReserve, uint256 stillOwed);
    event Recovered(address indexed creator, uint256 amount, uint256 stillOwed);


    constructor(IERC20 _usd, address _streams, Config memory _cfg) OpenTapERC20("OpenTap Pool Share", "otPS", 6) {
        // BEST PRACTICE: validate constructor inputs. A wrong immutable value can never be fixed later.
        require(address(_usd) != address(0) && _streams != address(0), "zero address");
        require(_cfg.repayShareBps > 0 && _cfg.repayShareBps <= BPS, "bad repay share");
        require(_cfg.periodMinutes > 0 && _cfg.termPeriods > 0 && _cfg.seasoningPeriods > 0, "zero duration");
        require(_cfg.coverageBps >= BPS, "coverage below 1x");
        require(_cfg.reserveBps <= BPS, "bad reserve share");
        require(_cfg.uOptBps > 0 && _cfg.uOptBps < BPS, "u_opt must be in (0, 100%)");
        require(_cfg.feeMinBps <= _cfg.feeOptBps && _cfg.feeOptBps <= _cfg.feeMaxBps, "curve must rise");

        usd = _usd;
        streams = _streams;
        repayShareBps = _cfg.repayShareBps;
        period = _cfg.periodMinutes * 1 minutes; // durations in minutes so demos run in minutes (lecture 3.4)
        termPeriods = _cfg.termPeriods;
        coverageBps = _cfg.coverageBps;
        seasoning = _cfg.seasoningPeriods * period;
        reserveBps = _cfg.reserveBps;
        uOptBps = _cfg.uOptBps;
        feeMinBps = _cfg.feeMinBps;
        feeOptBps = _cfg.feeOptBps;
        feeMaxBps = _cfg.feeMaxBps;
    }

    //**********************lenders****************************************************

    /// @notice Fees count only once they are paid, so a new lender cannot get fees that are not earned yet
    function totalAssets() public view returns (uint256) {
        return cash + totalPrincipalLeft;
    }

    /// @notice Value of one share in mUSD scaled by WAD
    ///    for display only
    function exchangeRate() public view returns (uint256) {
        if (totalSupply == 0) return WAD;
        return (totalAssets() * WAD) / totalSupply;
    }

    /// @notice deposit mUSD and receive shares at the current exchange rate
    function deposit(uint256 _amount) external nonReentrant returns (uint256 shares) {
        require(_amount > 0, "amount must be > 0");
        uint256 supply = totalSupply;
        if (supply == 0) {
            shares = _amount; // first lender: 1 share = 1 mUSD
        } else {
            uint256 assets = totalAssets();
            require(assets > 0, "pool is wiped out");
            // Rounding down here means the pool never gives out more value than it received, so tiny rounding errors cannot be farmed.
            shares = (_amount * supply) / assets;
        }
        require(shares > 0, "deposit too small");

        cash += _amount;
        _mint(msg.sender, shares);
        emit Deposited(msg.sender, _amount, shares);
        usd.safeTransferFrom(msg.sender, address(this), _amount);
    }

    /// @notice Burn shares and receive mUSD. Only possible while the pool has enough cash that is not lent out.
    function withdraw(uint256 _shares) external nonReentrant returns (uint256 amount) {
        require(_shares > 0, "shares must be > 0");
        require(_shares <= balanceOf(msg.sender), "not enough shares");
        amount = (_shares * totalAssets()) / totalSupply; // rounds down: against the withdrawer
        require(amount <= cash, "not enough cash: wait for repayments");

        cash -= amount;
        _burn(msg.sender, _shares);
        emit Withdrawn(msg.sender, amount, _shares);
        usd.safeTransfer(msg.sender, amount);
    }

    //*******************************pricing**************************************************

    /// @notice utilization after lending `_extra` more: u = lent / (cash + lent), in bps
    function utilizationAfter(uint256 _extra) public view returns (uint256) {
        uint256 assets = totalAssets();
        if (assets == 0) return 0;
        return ((totalPrincipalLeft + _extra) * BPS) / assets;
    }

    /// @notice Two-slope curve used as a one-off fee in bps of the advance
    function feeBpsAt(uint256 _u) public view returns (uint256) {
        if (_u <= uOptBps) {
            return feeMinBps + (_u * (feeOptBps - feeMinBps)) / uOptBps;
        }
        return feeOptBps + ((_u - uOptBps) * (feeMaxBps - feeOptBps)) / (BPS - uOptBps);
    }

    //********************************************credit limit****************************************************

    /// @notice average net income per period since the creator's first income
    function averageIncomePerPeriod(address _creator) public view returns (uint256) {
        (uint256 totalEarned, uint256 firstIncomeAt) = ITapStreams(streams).creatorStats(_creator);
        if (firstIncomeAt == 0) return 0;
        uint256 age = _now() - firstIncomeAt;
        if (age == 0) return 0;
        return (totalEarned * period) / age; //early division throws away division
    }

    /// @notice credit level 0..4. A level needs a track record and enough history
    ///         - one level per `seasoning` of income history (0 = too new to borrow)
    ///         - one level more than the number of completed advances
    ///         The smaller of the two counts capped at MAX_LEVEL.
    function levelOf(address _creator) public view returns (uint256) {
        (, uint256 firstIncomeAt) = ITapStreams(streams).creatorStats(_creator);
        if (firstIncomeAt == 0) return 0;
        uint256 byHistory = (_now() - firstIncomeAt) / seasoning;
        uint256 byRecord = completedAdvances[_creator] + 1;
        uint256 level = byHistory < byRecord ? byHistory : byRecord;
        return level < MAX_LEVEL ? level : MAX_LEVEL;
    }

    /// @notice largest `owed` (principal + fee) this creator may take on right now
    ///         debt-service coverage: the repayment share of the average income must pay
    function capOf(address _creator) public view returns (uint256) {
        if (advances[_creator].status == Status.Defaulted) return 0;
        uint256 level = levelOf(_creator);
        if (level == 0) return 0;
        uint256 limit = (averageIncomePerPeriod(_creator) * repayShareBps * termPeriods) / coverageBps;
        return (limit * level) / MAX_LEVEL;
    }

    //****************************************repayment schedule********************************************

    /// @notice how much must be repaid by now
    function minimumRepaid(address _creator) public view returns (uint256) {
        Advance storage a = advances[_creator];
        if (a.status != Status.Active) return 0;
        uint256 periodsPassed = (_now() - a.startedAt) / period;
        if (periodsPassed > termPeriods) periodsPassed = termPeriods;
        return (a.totalDue * periodsPassed) / termPeriods;
    }

    /// @notice True when the creator has repaid less than the schedule requires.
    ///         The requirement is cumulative, so a tiny payment cannot "reset a clock". Paying ahead is fine.
    function isBehindSchedule(address _creator) public view returns (bool) {
        Advance storage a = advances[_creator];
        return a.status == Status.Active && a.repaid < minimumRepaid(_creator);
    }

    //*****************************************creators*************************************************

    /// @notice take an advance. 
    ///    `_maxOwed` protects against the fee moving before the transaction is mined
    function requestGrowthAdvance(uint256 _amount, uint256 _maxOwed) external nonReentrant {
        Advance storage a = advances[msg.sender];

        require(a.status != Status.Active, "repay the open advance first");
        require(a.status != Status.Defaulted, "address has defaulted");
        require(_amount > 0, "amount must be > 0");
        require(_amount <= cash, "pool has not enough cash");
        require(levelOf(msg.sender) > 0, "not enough income history yet");

        uint256 fee = (_amount * feeBpsAt(utilizationAfter(_amount))) / BPS;
        uint256 owed = _amount + fee;
        require(owed <= _maxOwed, "fee moved: owed above your limit");
        require(owed <= capOf(msg.sender), "above your cap");

        advances[msg.sender] = Advance({
            principalLeft: _amount,
            owed: owed,
            totalDue: owed,
            repaid: 0,
            startedAt: _now(),
            status: Status.Active
        });
        cash -= _amount;
        totalPrincipalLeft += _amount;
        emit AdvanceOpened(msg.sender, _amount, fee, owed);

        usd.safeTransfer(msg.sender, _amount);
    }

    /// @notice repay directly, e.g. to catch up with the schedule or to close the advance early
    ///    also works after a default. it then counts as a recovery.
    function repay(uint256 _amount) external nonReentrant {
        Advance storage a = advances[msg.sender];
        require(a.status != Status.None && a.owed > 0, "nothing owed");
        require(_amount > 0, "amount must be > 0");

        if (_amount > a.owed) _amount = a.owed;

        /// effects first and then only pull the money.
        //  If the transfer fails, the whole transaction including bookkeeping is reverted, so the books can never show money that did not arrive.
        _applyRepayment(msg.sender, _amount);
        usd.safeTransferFrom(msg.sender, address(this), _amount);
    }

    //****************************** called by TapStreams*******************************************************

    /// @inheritdoc IAdvancePool
    /// @dev active advances and defaulted ones (recovery) both collect the repayment share
    function repaymentDue(address _creator, uint256 _net) external view returns (uint256) {
        Advance storage a = advances[_creator];
        if (a.status == Status.None || a.owed == 0) return 0;
        uint256 due = (_net * repayShareBps) / BPS;
        return due < a.owed ? due : a.owed;
    }

    /// @inheritdoc IAdvancePool
    function onRepayment(address _creator, uint256 _amount) external nonReentrant {
        // access control on every function that changes the books.
        // only TapStreams may report repayments since it has already sent the tokens.
        require(msg.sender == streams, "only TapStreams");
        _applyRepayment(_creator, _amount);
    }

    /// @dev Books a repayment. Active advance: principal first, then fee. Defaulted: recovery for the lenders.
    function _applyRepayment(address _creator, uint256 _amount) internal {
        Advance storage a = advances[_creator];
        require(a.status != Status.None, "no advance");
        require(_amount <= a.owed, "more than owed");
        a.owed -= _amount;
        a.repaid += _amount;

        if (a.status == Status.Defaulted) {
            // Recovery: the principal was already written off, so every unit is new money for the lenders.
            // if no lender is left, it goes to the reserve otherwise the next depositor would get it for free.
            if (totalSupply == 0) reserve += _amount;
            else cash += _amount;
            emit Recovered(_creator, _amount, a.owed);
            return;
        }

        uint256 toPrincipal = _amount < a.principalLeft ? _amount : a.principalLeft;
        uint256 toFee = _amount - toPrincipal;
        uint256 toReserve = (toFee * reserveBps) / BPS;

        a.principalLeft -= toPrincipal;
        totalPrincipalLeft -= toPrincipal;
        cash += _amount - toReserve; // principal returns to cash, the fee (minus reserve) raises the share price
        reserve += toReserve;
        emit Repaid(_creator, _amount, a.owed);

        if (a.owed == 0) {
            a.status = Status.None;
            // a repaid advance only builds a track record if it ran for at least one period
            // borrowing and repaying in the same minute proves nothing about the creator
            bool counts = _now() >= a.startedAt + period;
            if (counts) completedAdvances[_creator] += 1;
            emit AdvanceClosed(_creator, counts);
        }
    }
    // ================================================================ default

    /// @notice anyone may write off an advance that is behind schedule.
    ///         the reserve takes the first loss, the lenders the rest and the share price falls
    ///         the debt itself stays and future claims keep repaying it
    function markDefault(address _creator) external nonReentrant {
        Advance storage a = advances[_creator];
        require(a.status == Status.Active, "no open advance");
        require(isBehindSchedule(_creator), "creator is on schedule");

        uint256 loss = a.principalLeft;
        uint256 covered = loss < reserve ? loss : reserve;

        // Only bookkeeping, no token moves. the money already sits in this contract
        reserve -= covered;
        cash += covered;            //reserve refills the lenders' cash
        totalPrincipalLeft -= loss; // lost principal leaves the books
        a.principalLeft = 0;
        a.status = Status.Defaulted; // public on-chain record viewable by every host and fan
        emit Defaulted(_creator, loss, covered, a.owed);
    }

    /// @dev time goes through this function so test cases can override it
    function _now() internal view virtual returns (uint256) {
        return block.timestamp;
    }
}