// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "./interfaces/IStableAMM.sol";
import "./StableAMMFactory.sol";

/// @title POLTreasury
/// @notice Protocol Owned Liquidity treasury for Fluid StableSwap pools
/// @dev Holds LP tokens permanently. Admin fees from all pools flow here.
///      Bootstraps and compounds pool liquidity without mercenary capital.
contract POLTreasury is ReentrancyGuard {
    using SafeERC20 for IERC20;

    // ─── State ────────────────────────────────────────────────────────────────
    address public admin;
    address public pendingAdmin;
    StableAMMFactory public immutable factory;

    // pool address → LP token balance held by treasury
    mapping(address => uint256) public lpBalances;
    address[] public activePools;
    mapping(address => bool) private _inActivePools;

    // Emergency time-lock: 24h delay for emergencyWithdraw
    uint256 public constant EMERGENCY_DELAY = 24 hours;
    mapping(bytes32 => uint256) public emergencyRequestTime;

    // ─── Events ───────────────────────────────────────────────────────────────
    event LiquiditySeeded(address indexed pool, uint256[2] amounts, uint256 lpReceived);
    event LiquidityWithdrawn(address indexed pool, uint256 lpBurned, uint256[2] amountsOut);
    event Rebalanced(address indexed fromPool, address indexed toPool, uint256 lpMoved);
    event AdminFeesHarvested(address indexed pool, uint256 amount0, uint256 amount1);
    event EmergencyRequested(bytes32 indexed requestId, address token, uint256 amount, address to);
    event EmergencyExecuted(bytes32 indexed requestId, address token, uint256 amount, address to);
    event AdminTransferInitiated(address indexed newAdmin);
    event AdminTransferred(address indexed oldAdmin, address indexed newAdmin);

    // ─── Modifiers ────────────────────────────────────────────────────────────
    modifier onlyAdmin() {
        require(msg.sender == admin, "POLTreasury: not admin");
        _;
    }

    // ─── Constructor ──────────────────────────────────────────────────────────
    constructor(address _factory, address _admin) {
        require(_factory != address(0) && _admin != address(0), "POLTreasury: zero address");
        factory = StableAMMFactory(_factory);
        admin = _admin;
    }

    // ─── Liquidity management ─────────────────────────────────────────────────

    /// @notice Seed a pool with protocol-owned liquidity
    /// @param pool StableAMM pool address
    /// @param amounts [token0Amount, token1Amount] to deposit
    /// @param minLpOut Minimum LP tokens to receive (slippage guard)
    /// @param deadline Transaction deadline
    function seedLiquidity(
        address pool,
        uint256[2] calldata amounts,
        uint256 minLpOut,
        uint256 deadline
    ) external onlyAdmin nonReentrant returns (uint256 lpReceived) {
        IStableAMM p = IStableAMM(pool);
        address t0 = p.token0();
        address t1 = p.token1();

        // Pull tokens from admin wallet into treasury, then approve pool
        if (amounts[0] > 0) {
            IERC20(t0).safeTransferFrom(msg.sender, address(this), amounts[0]);
            IERC20(t0).approve(pool, amounts[0]);
        }
        if (amounts[1] > 0) {
            IERC20(t1).safeTransferFrom(msg.sender, address(this), amounts[1]);
            IERC20(t1).approve(pool, amounts[1]);
        }

        lpReceived = p.addLiquidity(amounts, minLpOut, address(this), deadline);

        lpBalances[pool] += lpReceived;
        _trackPool(pool);

        emit LiquiditySeeded(pool, amounts, lpReceived);
    }

    /// @notice Withdraw protocol-owned liquidity from a pool (emergency / rebalance)
    /// @param pool StableAMM pool address
    /// @param lpAmount LP tokens to burn (0 = burn all)
    /// @param minAmounts Minimum amounts to receive
    /// @param deadline Transaction deadline
    function withdrawLiquidity(
        address pool,
        uint256 lpAmount,
        uint256[2] calldata minAmounts,
        uint256 deadline
    ) external onlyAdmin nonReentrant returns (uint256[2] memory amounts) {
        uint256 held = lpBalances[pool];
        require(held > 0, "POLTreasury: no LP held");

        uint256 burnAmount = lpAmount == 0 ? held : lpAmount;
        require(burnAmount <= held, "POLTreasury: insufficient LP");

        address lpToken = IStableAMM(pool).getLpTokenAddress();
        IERC20(lpToken).approve(pool, burnAmount);

        amounts = IStableAMM(pool).removeLiquidity(burnAmount, minAmounts, address(this), deadline);
        lpBalances[pool] -= burnAmount;

        emit LiquidityWithdrawn(pool, burnAmount, amounts);
    }

    /// @notice Move liquidity from one pool to another (rebalance capital)
    /// @param fromPool Pool to withdraw from
    /// @param toPool Pool to deposit into
    /// @param lpAmount LP tokens to move from fromPool
    /// @param minAmountsOut Min amounts from fromPool
    /// @param minLpOut Min LP to receive in toPool
    /// @param deadline Transaction deadline
    function rebalance(
        address fromPool,
        address toPool,
        uint256 lpAmount,
        uint256[2] calldata minAmountsOut,
        uint256 minLpOut,
        uint256 deadline
    ) external onlyAdmin nonReentrant {
        require(fromPool != toPool, "POLTreasury: same pool");
        require(lpBalances[fromPool] >= lpAmount, "POLTreasury: insufficient LP");

        // Step 1: Withdraw from fromPool
        address fromLp = IStableAMM(fromPool).getLpTokenAddress();
        IERC20(fromLp).approve(fromPool, lpAmount);
        uint256[2] memory received = IStableAMM(fromPool).removeLiquidity(
            lpAmount, minAmountsOut, address(this), deadline
        );
        lpBalances[fromPool] -= lpAmount;

        // Step 2: Deposit into toPool
        IStableAMM toP = IStableAMM(toPool);
        address t0 = toP.token0();
        address t1 = toP.token1();
        if (received[0] > 0) IERC20(t0).approve(toPool, received[0]);
        if (received[1] > 0) IERC20(t1).approve(toPool, received[1]);

        uint256 newLp = toP.addLiquidity(received, minLpOut, address(this), deadline);
        lpBalances[toPool] += newLp;
        _trackPool(toPool);

        emit Rebalanced(fromPool, toPool, lpAmount);
    }

    /// @notice Harvest admin fees from a pool into the treasury
    function harvestAdminFees(address pool) external onlyAdmin {
        // Fees go directly to this contract (treasury IS the admin of pools)
        IStableAMM(pool).collectAdminFees(address(this));
        // Note: tokens are now in treasury but not in lpBalances (they are raw stables)
        emit AdminFeesHarvested(pool, 0, 0); // amounts emitted by pool event
    }

    /// @notice Harvest fees from all tracked pools in one tx
    function harvestAllAdminFees() external onlyAdmin {
        for (uint256 i = 0; i < activePools.length; ) {
            address pool = activePools[i];
            if (lpBalances[pool] > 0) {
                try IStableAMM(pool).collectAdminFees(address(this)) {} catch {}
            }
            unchecked { ++i; }
        }
    }

    // ─── Emergency (time-locked) ──────────────────────────────────────────────

    /// @notice Request an emergency withdrawal (starts 24h time-lock)
    function requestEmergencyWithdraw(
        address token,
        uint256 amount,
        address to
    ) external onlyAdmin returns (bytes32 requestId) {
        require(to != address(0), "POLTreasury: zero recipient");
        requestId = keccak256(abi.encodePacked(token, amount, to, block.timestamp));
        emergencyRequestTime[requestId] = block.timestamp;
        emit EmergencyRequested(requestId, token, amount, to);
    }

    /// @notice Execute emergency withdrawal after 24h time-lock
    function executeEmergencyWithdraw(
        bytes32 requestId,
        address token,
        uint256 amount,
        address to
    ) external onlyAdmin nonReentrant {
        uint256 requestedAt = emergencyRequestTime[requestId];
        require(requestedAt > 0, "POLTreasury: no request");
        require(block.timestamp >= requestedAt + EMERGENCY_DELAY, "POLTreasury: time-lock");

        emergencyRequestTime[requestId] = 0; // prevent replay
        IERC20(token).safeTransfer(to, amount);
        emit EmergencyExecuted(requestId, token, amount, to);
    }

    // ─── View functions ───────────────────────────────────────────────────────

    /// @notice Get treasury stats across all tracked pools
    function getTreasuryStats() external view returns (
        address[] memory pools,
        uint256[] memory lp,
        uint256 totalActivePools
    ) {
        totalActivePools = activePools.length;
        pools = activePools;
        lp = new uint256[](activePools.length);
        for (uint256 i = 0; i < activePools.length; ) {
            lp[i] = lpBalances[activePools[i]];
            unchecked { ++i; }
        }
    }

    function activePoolsLength() external view returns (uint256) {
        return activePools.length;
    }

    // ─── Admin transfer (2-step) ──────────────────────────────────────────────

    function initiateAdminTransfer(address newAdmin) external onlyAdmin {
        require(newAdmin != address(0), "POLTreasury: zero admin");
        pendingAdmin = newAdmin;
        emit AdminTransferInitiated(newAdmin);
    }

    function acceptAdminTransfer() external {
        require(msg.sender == pendingAdmin, "POLTreasury: not pending admin");
        emit AdminTransferred(admin, pendingAdmin);
        admin = pendingAdmin;
        pendingAdmin = address(0);
    }

    // ─── Internal ─────────────────────────────────────────────────────────────

    function _trackPool(address pool) internal {
        if (!_inActivePools[pool]) {
            _inActivePools[pool] = true;
            activePools.push(pool);
        }
    }
}
