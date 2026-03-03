// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @title LPToken
/// @notice ERC-20 LP token minted and burned exclusively by the StableAMM pool
contract LPToken is ERC20 {
    address public immutable pool;

    modifier onlyPool() {
        require(msg.sender == pool, "LPToken: only pool");
        _;
    }

    constructor(string memory name_, string memory symbol_) ERC20(name_, symbol_) {
        pool = msg.sender;
    }

    function mint(address to, uint256 amount) external onlyPool {
        _mint(to, amount);
    }

    function burn(address from, uint256 amount) external onlyPool {
        _burn(from, amount);
    }
}
