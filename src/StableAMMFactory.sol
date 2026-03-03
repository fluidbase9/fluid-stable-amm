// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "./StableAMM.sol";

/// @title StableAMMFactory
/// @notice Deploys and tracks StableAMM pools for any ERC-20 token pair
contract StableAMMFactory {
    // ─── State ────────────────────────────────────────────────────────────────
    address public owner;
    uint256 public defaultAmpFactor = 100;
    uint256 public defaultSwapFee = 4;    // 0.04%
    uint256 public defaultAdminFee = 5000; // 50% of swap fee

    // Canonical pool lookup: canonicalKey(a, b) => pool
    mapping(bytes32 => address) private _pools;
    address[] public allPools;

    // ─── Events ───────────────────────────────────────────────────────────────
    event PoolCreated(
        address indexed token0,
        address indexed token1,
        address pool,
        uint256 ampFactor,
        uint256 swapFee
    );
    event OwnerTransferred(address indexed oldOwner, address indexed newOwner);

    // ─── Constructor ──────────────────────────────────────────────────────────
    constructor() {
        owner = msg.sender;
    }

    // ─── View ─────────────────────────────────────────────────────────────────

    /// @notice Get the pool address for a token pair (order-insensitive)
    function getPool(address tokenA, address tokenB) external view returns (address) {
        return _pools[_key(tokenA, tokenB)];
    }

    function allPoolsLength() external view returns (uint256) {
        return allPools.length;
    }

    // ─── Factory ──────────────────────────────────────────────────────────────

    /// @notice Deploy a new StableAMM pool for a token pair
    /// @param tokenA First token address
    /// @param tokenB Second token address
    /// @param ampFactor Amplification factor (A), e.g. 100
    /// @param swapFee Fee in bps, e.g. 4 = 0.04%
    /// @return pool Deployed pool address
    function deployPool(
        address tokenA,
        address tokenB,
        uint256 ampFactor,
        uint256 swapFee
    ) external returns (address pool) {
        require(tokenA != tokenB, "Factory: identical tokens");
        require(tokenA != address(0) && tokenB != address(0), "Factory: zero address");

        bytes32 key = _key(tokenA, tokenB);
        require(_pools[key] == address(0), "Factory: pool exists");

        // Deploy with sorted token addresses
        (address t0, address t1) = tokenA < tokenB ? (tokenA, tokenB) : (tokenB, tokenA);

        pool = address(new StableAMM(
            t0,
            t1,
            ampFactor,
            swapFee,
            defaultAdminFee,
            msg.sender        // deployer becomes admin of their pool
        ));

        _pools[key] = pool;
        allPools.push(pool);

        emit PoolCreated(t0, t1, pool, ampFactor, swapFee);
    }

    /// @notice Deploy using protocol defaults
    function deployDefaultPool(address tokenA, address tokenB) external returns (address) {
        require(tokenA != tokenB, "Factory: identical tokens");
        require(tokenA != address(0) && tokenB != address(0), "Factory: zero address");

        bytes32 key = _key(tokenA, tokenB);
        require(_pools[key] == address(0), "Factory: pool exists");

        (address t0, address t1) = tokenA < tokenB ? (tokenA, tokenB) : (tokenB, tokenA);

        address pool = address(new StableAMM(
            t0,
            t1,
            defaultAmpFactor,
            defaultSwapFee,
            defaultAdminFee,
            msg.sender
        ));

        _pools[key] = pool;
        allPools.push(pool);

        emit PoolCreated(t0, t1, pool, defaultAmpFactor, defaultSwapFee);
        return pool;
    }

    // ─── Owner functions ──────────────────────────────────────────────────────

    function setDefaults(uint256 ampFactor, uint256 swapFee, uint256 adminFee) external {
        require(msg.sender == owner, "Factory: not owner");
        defaultAmpFactor = ampFactor;
        defaultSwapFee = swapFee;
        defaultAdminFee = adminFee;
    }

    function transferOwnership(address newOwner) external {
        require(msg.sender == owner, "Factory: not owner");
        require(newOwner != address(0), "Factory: zero address");
        emit OwnerTransferred(owner, newOwner);
        owner = newOwner;
    }

    // ─── Internal ─────────────────────────────────────────────────────────────

    function _key(address a, address b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }
}
