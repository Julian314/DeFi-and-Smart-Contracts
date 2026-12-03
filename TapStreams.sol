// SPDX-License-Identifier: MIT
pragma solidity ^0.8.3;

//Load OpenZeppelin Contracts
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "./Interfaces.sol";

/// @title TapStreams: pay-per-second subscriptions with flexible and committed streams
/// @notice Holds the fans' deposits. Every claim pays a fixed protocol fee, then routes the repayment
///    share to the AdvancePool while the creator owes money, then pays the creator.
/// @dev Income history is stored net ouf of the fee, which repaysthe advances.
///    The contract declares '_is ITabStreams', and 'setPool' gives up ownership.
contract TapStreams is ITapStreams, ReentrancyGuard, Ownable {
    using SafeERC20 for IERC20;

    // How is each stream identified?
    struct Stream {
        address fan;            
        address creator;
        uint256 ratePerSecond;  // mUSD units per seconds
        uint256 paidUntil;      // creator has been paid until this moment
        uint256 stop;           // the fan cancelled or the deposit runs out at this moment
        bool committed;         // committed amount by the fan?, non-refundable
    }
    
    struct CreatorStats {
        uint256 totalEarned;    // net income ever earned by the creator
        uint256 firstIncomeAt;  // time of the first income. 0 if never earned anything
        }

    uint256 public constant BPS = 10_000;

    //variables are set to immutable, so creators and fans can rely on them
    IERC20 public immutable usd;
    address public immutable treasury;          // receives the protocol fee
    uint256 public immutable feeBps;            // protocol fee on every claim in Bps
    uint256 public immutable commitDiscountBps; // discount for committed streams
    uint256 public immutable minDeposit;        // smallest allowed deposit

    IAdvancePool public pool; // set once by setPool

    uint256 public nextId = 1; //first stream gets ID 1
    mapping(uint256 => Stream) public streams;
    mapping(address => uint256) public price;                               // price per second set by the creator
    mapping(address => string) public creatorURI;                           // where the content lives (off-chain)
    mapping(address => mapping(address => uint256)) public latestStream;    //latest stream id
    mapping(address => CreatorStats) internal stats;

    // emit an event for state changes
    event PoolSet(address pool);
    event PriceSet (address indexed creator, uint256 ratePerSecond); // `indexed` lets apps filter logs by creator
    event CreatorURISet(address indexed creator, string uri);
    event Opened(uint256 indexed id, address indexed fan, address indexed creator, uint256 deposit, uint256 stop, bool committed);
    event Claimed(uint256 indexed id, uint256 fee, uint256 toPool, uint256 toCreator);
    event Cancelled(uint256 indexed id, uint256 refund);

    constructor(IERC20 _usd, address _treasury, uint256 _feeBps, uint256 _commitDiscountBps, uint256 _minDeposit)
    Ownable(msg.sender)
    {
        require(address(_usd) != address(0) && _treasury != address(0), "zero address");
        require(_feeBps <= 1_000, "fee above 10%");
        require(_commitDiscountBps < BPS, "discount too high");
        usd = _usd;
        treasury = _treasury;
        feeBps = _feeBps;
        commitDiscountBps = _commitDiscountBps;
        minDeposit = _minDeposit;
    }

    /// @notice one-time link to the pool
    /// only owner can set a pool, ownership renounced after function
    function setPool(IAdvancePool _pool) external onlyOwner {
        require(address(_pool) != address(0), "zero address");
        require(address(pool) == address(0), "pool already set");
        pool = _pool;
        emit PoolSet(address(_pool));
        // give up ownership when its not needed
        renounceOwnership();
    }

    //******************************creator settings******************************************
    // should we require the msg.sender to be the creator of the contract instead of anyone?
    function setPrice(uint256 _ratePerSecond) external {
        require(_ratePerSecond > 0, "price must be greater than 0");
        price[msg.sender] = _ratePerSecond;
        emit PriceSet(msg.sender, _ratePerSecond); //Make sure the price cannot be changed? I smell something fishy here
    }

    //******************************link to creator profile/website****************************
    function setCreatorURI(string calldata _uri) external {
        creatorURI[msg.sender] = _uri;
        emit CreatorURISet(msg.sender, _uri);
    }


    //******************************fan***********************


    // @notice prepay '_seconds' of access. Committed streams get a discount but cant be cancelled
    // first needs to be approved by usd.approve(TabStream, deposit).
    // one stream per creator, fan pair
    function open(address _creator, uint256 _seconds, bool _committed) external nonReentrant returns (uint256 id) {
        require(price[_creator] > 0, "creator has no price");
        require(_seconds > 0, "duration must be > 0");
        require(!hasAccess(msg.sender, _creator), "already subscribed"); //only unsubscribed fans can enter this function

        uint256 rate = _committed ? (price[_creator] * (BPS - commitDiscountBps)) / BPS : price[_creator];
        require(rate > 0, "rate rounds to 0");
        uint256 deposit = rate * _seconds;
        require(deposit >= minDeposit, "deposit below minimum"); //explain why required!

        //update our storage
        id = nextId++;
        streams[id] = Stream(msg.sender, _creator, rate, _now(), _now() + _seconds, _committed);
        latestStream[msg.sender][_creator] = id;       
        emit Opened(id, msg.sender, _creator, deposit, _now() + _seconds, _committed);

        usd.safeTransferFrom(msg.sender, address(this), deposit); //this?
    }

    /// @notice Stop a flexible stream and get the unused rest back. 
    function cancel(uint256 _id) external nonReentrant {
        Stream storage s = streams[_id];
        require(msg.sender == s.fan, "not your stream");
        require(!s.committed, "committed streams cannot be cancelled/refunded");
        require(_now() < s.stop, "stream already over");

        uint256 refund = (s.stop - _now()) * s.ratePerSecond; //rounding issues?
        // update storage before transaction for security reasons.
        // prevent cancellation of transaction after transfer before storage update
        s.stop = _now();
        emit Cancelled(_id, refund);
        usd.safeTransfer(s.fan, refund);
    }

    //*************************creator*******************************3

    /// @notice money that has been streamed but not claimed.
    function claimable(uint256 _id) public view returns (uint256) {
        Stream storage s = streams[_id];
        // stop counting after pay time is over
        uint256 end = _now() < s.stop ? _now() : s.stop;
        if (end <= s.paidUntil) return 0;
        return (end - s.paidUntil) * s.ratePerSecond;
    }

    /// @notice Pay out one stream. Anyone can call it but money always goes to treasury/pool/creator
    ///   whoever wants the money moved triggers the function
    ///   implementation complete?
    function claim(uint256 _id) external nonReentrant {
        require(_claim(_id) > 0, "nothing to claim");
    }

    function claimMany(uint256 [] calldata _ids) external nonReentrant {
        for (uint i = 0; i < _ids.length; i++){
            _claim(_ids[i]);
        }
    }

    /// @dev shared by claim and claimMany
    /// returns the gross amount claimed
    function _claim(uint256 _id) internal returns (uint256 amount){
        Stream storage s = streams[_id];
        amount = claimable(_id);
        if (amount == 0) return 0;

        s.paidUntil = _now() < s.stop ? _now() : s.stop;
        // rounds down, residual goes to creator
        uint256 fee = (amount * feeBps) / BPS;
        uint256 net = amount - fee;
        CreatorStats storage st = stats[s.creator];
        if (st.firstIncomeAt == 0) st.firstIncomeAt = _now();
        st.totalEarned += net;

        uint256 toPool = address(pool) == address(0) ? 0 : pool.repaymentDue(s.creator, net);
        uint256 toCreator = net - toPool;
        emit Claimed(_id, fee, toPool, toCreator);

        // again for security, move tokens last
        if (fee > 0) usd.safeTransfer(treasury, fee);
        if (toPool > 0) {
            // send first, then book it
            usd.safeTransfer(address(pool), toPool);
            pool.onRepayment(s.creator, toPool);
        }
        usd.safeTransfer(s.creator, toCreator);
    }

    //**********************public read function********************

    /// @notice Content hosts call this after fan signs in with their wallet
    function isActive(uint256 _id) public view returns (bool) {
        return _now() < streams[_id].stop;
    }

    /// @notice same check by addresses so host doesnt need stream ID
    function hasAccess(address _fan, address _creator) public view returns (bool) {
        uint256 id = latestStream[_fan][_creator];
        return id != 0 && isActive(id);
    }

    /// @inheritdoc ITapStreams
    function creatorStats(address _creator) external view returns (uint256 totalEarned, uint256 firstIncomeAt){
        CreatorStats storage st = stats[_creator];
        return (st.totalEarned, st.firstIncomeAt);
    }

    /// @dev time reads go through this function
    ///    for ease of testing
    function _now() internal view virtual returns (uint256){
        return block.timestamp;
    }
}