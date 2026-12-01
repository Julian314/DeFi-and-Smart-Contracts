// SPDX-License-Identifier: MIT
pragma solidity ^0.8.3;

/// The contracts talk toeach other through these small interfaces.
/// Each contract declares a 'is IAdvancePool' / 'is ITapStreams'. 
/// Compilter checks then that the signatures really match
interface IAdvancePool {
    /// @return the part of '_net' that must go to the pool for '_creator's advance.
    function repaymentDue(address _creator, uint256 _net) external view returns (uint);

    /// @notice TapStreams has just sent '_amount' to the pool for '_creator'.
    function onRepayment(address _creator, uint256 _amount) external;
}

/// @notice what the pool reads from TapStreams.
interface ITapStreams {
    /// @return totalEarned net income ever claimed by '_creator' after the protocol fee
    /// @return firstIncomeAt time of the creator's first income.
    /// 0 means the creator hasn't earned anything.
    function creatorStats(address _creator) external view returns (uint256 totalEarned, uint256 firstIncomeAt);
}