// SPDX-License-Identifier: MIT
pragma solidity ^0.8.3;

// Import OpenZeppelin IERC20 interface
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @notice this contract is used by the test stablecoin MockUSD and by the AdvancePool shares
///   every balance change goes through the function _update only
///   reason is that totalSupply = sum of all balances can be easily checked
abstract contract OpenTapERC20 is IERC20 {
    mapping(address => uint256) private balances;
    mapping(address => mapping(address => uint256)) private allowed; //owner, spender, amount

    uint256 public totalSupply;
    string public name;
    string public symbol;
    uint8 public immutable decimals; //6 for MockUSD and pool shares

    constructor(string memory _name, string memory _symbol, uint8 _decimals){
        require(bytes(_name).length > 0 && bytes(_symbol).length > 0, "empty name or symbol");
        name = _name;
        symbol = _symbol;
        decimals = _decimals;
    }

    //************************************read functions**********************************

    function balanceOf(address _owner) public view returns (uint256){
        return balances[_owner];
    }

    function allowance(address _owner, address _spender) public view returns (uint256) {
        return allowed[_owner][_spender];
    }

    //************************ERC-20 functionality*********************************

    /// @notice send _value of own token to _to
    function transfer(address _to, uint256 _value) public returns (bool) {
        _transfer(msg.sender, _to, _value);
        return true;
    }

    /// @notice wtf?
    function approve(address _spender, uint256 _value) public returns (bool){
        _approve(msg.sender, _spender, _value);
        return true;
    }

    function transferFrom(address _from, address _to, uint256 _value) public returns (bool){
        _spendAllowance(_from, msg.sender, _value);
        _transfer(_from, _to, _value);
        return true;
    }

    //*******************building blocks*****************************************

    /// @dev move tokens between accounts
    function _transfer(address _from, address _to, uint256 _value) internal {
        //refuse o address so tokens cannot be burned by accident
        require(_from != address(0), "transfer from the zero address");
        require(_to != address(0), "transfer to the zero address");
        _update(_from, _to, _value);
    }

    /// @dev create new tokens
    function _mint(address _to, uint256 _value) internal {
        require(_to != address(0), "mint to the zero address");
        _update(address(0), _to, _value);
    }

    /// @dev destroy tokens
    function _burn(address _from, uint256 _value) internal {
        require(_from != address(0), "burn from the zero address");
        _update(_from, address(0), _value);
    }

    /// @dev set an allowance and announce it
    function _approve(address _owner, address _spender, uint256 _value) internal {
        require(_spender != address(0), "approve to the zero address");
        allowed[_owner][_spender] = _value;
        emit Approval(_owner, _spender, _value);
    }

    /// @dev use part of an allowance
    function _spendAllowance(address _owner, address _spender, uint256 _value) internal{
        uint256 current = allowed[_owner][_spender];
        if (current == type(uint256).max) return;
        require(current >= _value, "insufficient allowance");
        allowed[_owner][_spender] = current - _value;
    }

    /// @dev only function that changes balances or the total supply
    function _update(address _from, address _to, uint256 _value) internal virtual {
        if (_from == address(0)){
            totalSupply += _value;
        }
        else{
            require(balances[_from] >= _value, " insufficient balance");
            balances[_from] -= _value;
        }

        if (_to == address(0)){
            totalSupply -= _value;
        }
        else{
            balances[_to] += _value;
        }

        emit Transfer(_from, _to, _value);
    }
}