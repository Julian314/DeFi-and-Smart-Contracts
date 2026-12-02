// SPDX-License-Identifier: MIT
pragma solidity ^0.8.3;

import "./OpenTapERC20.sol";

/// @title test stablecoim with 6 decimals
/// @notice only for sepolia and remix vm
contract MockUSD is OpenTapERC20 {
    uint256 public constant FAUCET_AMOUNT = 10_000 * 10 ** 6;

    constructor () OpenTapERC20("Mock USD", "mUSD", 6) {}

    /// @notice anyone gets 10.000 mUSD in test cases
    function faucet() external {
        _mint(msg.sender, FAUCET_AMOUNT);
    }
}