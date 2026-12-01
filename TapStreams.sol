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
        bool committed;         // committed amount by the fan, non-refundable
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
    event PriceSet (address indexed creator, uint256 ratePerSecond); //indexing for faster lookups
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
    function setPool(IAdvancePool _pool) external onlyOwner {
        require(address(_pool) != address(0), "zero address");
        require(address(pool) == address(0), "pool already set");
        pool = _pool;
        emit PoolSet(address(_pool));
        // give up ownership when its not needed
        renounceOwnership; 
    }

    //******************************creator settings******************************************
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


    //



}