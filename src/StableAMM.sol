// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "./LPToken.sol";
import "./libraries/StableMath.sol";
import "./interfaces/IStableAMM.sol";

/// @title StableAMM
/// @notice Production-grade USDC/USDT StableSwap pool on Base (Curve invariant, n=2)
/// @dev Amplification factor A=100, swap fee=4bps, admin fee=50% of swap fee
contract StableAMM is IStableAMM, ReentrancyGuard {
    using SafeERC20 for IERC20;
    using StableMath for *;

    // ─── Constants ────────────────────────────────────────────────────────────
    uint256 public constant MAX_FEE = 500;          // 5% hard cap
    uint256 public constant MAX_ADMIN_FEE = 10000;  // 100% of swap fee
    uint256 public constant A_PRECISION = 100;
    uint256 public constant MIN_RAMP_TIME = 1 days;
    uint256 public constant MAX_A = 1_000_000;

    // ─── Immutables ───────────────────────────────────────────────────────────
    address public immutable override token0;
    address public immutable override token1;
    address public immutable override lpToken;

    uint8 private immutable decimals0;
    uint8 private immutable decimals1;

    // ─── State ────────────────────────────────────────────────────────────────
    address public override admin;
    uint256 public override swapFee;      // in bps (e.g. 4 = 0.04%)
    uint256 public override adminFee;     // % of swap fee (e.g. 5000 = 50%)
    bool public override paused;

    uint256 private reserve0;
    uint256 private reserve1;
    uint256 private adminFeeBalance0;
    uint256 private adminFeeBalance1;

    // Amplification ramping
    uint256 private initialA;
    uint256 private futureA;
    uint256 private initialATime;
    uint256 private futureATime;

    // ─── Modifiers ────────────────────────────────────────────────────────────
    modifier onlyAdmin() {
        require(msg.sender == admin, "StableAMM: not admin");
        _;
    }

    modifier notPaused() {
        require(!paused, "StableAMM: paused");
        _;
    }

    modifier checkDeadline(uint256 deadline) {
        require(block.timestamp <= deadline, "StableAMM: expired");
        _;
    }

    // ─── Constructor ──────────────────────────────────────────────────────────
    constructor(
        address _token0,
        address _token1,
        uint256 _ampFactor,
        uint256 _swapFee,
        uint256 _adminFee,
        address _admin
    ) {
        require(_token0 != address(0) && _token1 != address(0), "StableAMM: zero address");
        require(_token0 != _token1, "StableAMM: identical tokens");
        require(_ampFactor > 0 && _ampFactor <= MAX_A, "StableAMM: A out of range");
        require(_swapFee <= MAX_FEE, "StableAMM: fee too high");
        require(_adminFee <= MAX_ADMIN_FEE, "StableAMM: admin fee too high");
        require(_admin != address(0), "StableAMM: zero admin");

        token0 = _token0;
        token1 = _token1;
        admin = _admin;
        swapFee = _swapFee;
        adminFee = _adminFee;

        // Store A as A * A_PRECISION
        uint256 amp = _ampFactor * A_PRECISION;
        initialA = amp;
        futureA = amp;
        initialATime = block.timestamp;
        futureATime = block.timestamp;

        // Detect decimals for scaling
        decimals0 = _getDecimals(_token0);
        decimals1 = _getDecimals(_token1);

        // Deploy LP token
        lpToken = address(new LPToken("Fluid StableSwap LP", "FLUID-LP"));
    }

    // ─── View functions ───────────────────────────────────────────────────────

    function ampFactor() public view override returns (uint256) {
        return _A();
    }

    function getReserves() external view override returns (uint256, uint256) {
        return (reserve0, reserve1);
    }

    function getLpTokenAddress() external view override returns (address) {
        return lpToken;
    }

    /// @notice Virtual price = D / lpSupply (in 18 decimals)
    function getVirtualPrice() external view override returns (uint256) {
        uint256 supply = IERC20(lpToken).totalSupply();
        if (supply == 0) return 1e18;
        uint256[2] memory xp = _xp();
        uint256 D = StableMath.getD(xp, _A());
        return D * 1e18 / supply;
    }

    /// @notice Get output amount for a swap (view, no state change)
    function getAmountOut(uint8 i, uint8 j, uint256 amountIn) external view override returns (uint256) {
        require(i != j && i < 2 && j < 2, "StableAMM: bad indices");
        uint256[2] memory xp = _xp();
        uint256 scaledIn = _scale(amountIn, i == 0 ? decimals0 : decimals1);
        uint256 xNew = xp[i] + scaledIn;
        uint256 yNew = StableMath.getY(i, j, xNew, xp, _A());
        uint256 dy = xp[j] - yNew - 1;
        uint256 fee = dy * swapFee / 10000;
        uint256 net = dy - fee;
        return _unscale(net, j == 0 ? decimals0 : decimals1);
    }

    // ─── User-facing state-changing functions ─────────────────────────────────

    /// @notice Add liquidity to the pool
    function addLiquidity(
        uint256[2] calldata amounts,
        uint256 minLpOut,
        address to,
        uint256 deadline
    ) external override nonReentrant notPaused checkDeadline(deadline) returns (uint256 lpMinted) {
        require(amounts[0] > 0 || amounts[1] > 0, "StableAMM: zero amounts");
        require(to != address(0), "StableAMM: zero recipient");

        uint256 supply = IERC20(lpToken).totalSupply();
        uint256[2] memory xp = _xp();
        uint256 D0 = supply > 0 ? StableMath.getD(xp, _A()) : 0;

        // Transfer tokens in
        if (amounts[0] > 0) IERC20(token0).safeTransferFrom(msg.sender, address(this), amounts[0]);
        if (amounts[1] > 0) IERC20(token1).safeTransferFrom(msg.sender, address(this), amounts[1]);

        // Update reserves
        uint256 new0 = reserve0 + amounts[0];
        uint256 new1 = reserve1 + amounts[1];
        uint256[2] memory xpNew = [_scale(new0, decimals0), _scale(new1, decimals1)];
        uint256 D1 = StableMath.getD(xpNew, _A());
        require(D1 > D0, "StableAMM: D not increasing");

        // Mint LP tokens
        if (supply == 0) {
            lpMinted = D1;
        } else {
            lpMinted = supply * (D1 - D0) / D0;
        }

        require(lpMinted >= minLpOut, "StableAMM: slippage");
        reserve0 = new0;
        reserve1 = new1;
        LPToken(lpToken).mint(to, lpMinted);

        emit AddLiquidity(to, amounts, lpMinted, D1);
    }

    /// @notice Remove liquidity proportionally
    function removeLiquidity(
        uint256 lpAmount,
        uint256[2] calldata minAmounts,
        address to,
        uint256 deadline
    ) external override nonReentrant notPaused checkDeadline(deadline) returns (uint256[2] memory amounts) {
        require(lpAmount > 0, "StableAMM: zero lp");
        require(to != address(0), "StableAMM: zero recipient");

        uint256 supply = IERC20(lpToken).totalSupply();
        amounts[0] = reserve0 * lpAmount / supply;
        amounts[1] = reserve1 * lpAmount / supply;

        require(amounts[0] >= minAmounts[0] && amounts[1] >= minAmounts[1], "StableAMM: slippage");

        LPToken(lpToken).burn(msg.sender, lpAmount);
        reserve0 -= amounts[0];
        reserve1 -= amounts[1];

        IERC20(token0).safeTransfer(to, amounts[0]);
        IERC20(token1).safeTransfer(to, amounts[1]);

        emit RemoveLiquidity(to, amounts, lpAmount);
    }

    /// @notice Remove liquidity as a single token
    function removeLiquidityOneCoin(
        uint256 lpAmount,
        uint8 i,
        uint256 minOut,
        address to,
        uint256 deadline
    ) external override nonReentrant notPaused checkDeadline(deadline) returns (uint256 amountOut) {
        require(lpAmount > 0, "StableAMM: zero lp");
        require(i < 2, "StableAMM: bad index");
        require(to != address(0), "StableAMM: zero recipient");

        uint256 supply = IERC20(lpToken).totalSupply();
        uint256[2] memory xp = _xp();

        (uint256 dy, uint256 dyFee) = StableMath.calculateWithdrawOneCoin(
            lpAmount, i, xp, supply, _A(), swapFee
        );

        uint256 adminFeeAmt = dyFee * adminFee / 10000;
        amountOut = _unscale(dy, i == 0 ? decimals0 : decimals1);
        require(amountOut >= minOut, "StableAMM: slippage");

        LPToken(lpToken).burn(msg.sender, lpAmount);

        if (i == 0) {
            adminFeeBalance0 += _unscale(adminFeeAmt, decimals0);
            reserve0 -= amountOut + _unscale(adminFeeAmt, decimals0);
            IERC20(token0).safeTransfer(to, amountOut);
        } else {
            adminFeeBalance1 += _unscale(adminFeeAmt, decimals1);
            reserve1 -= amountOut + _unscale(adminFeeAmt, decimals1);
            IERC20(token1).safeTransfer(to, amountOut);
        }

        emit RemoveLiquidityOneCoin(to, lpAmount, i, amountOut);
    }

    /// @notice Swap tokens
    /// @param i Token index in (0=token0, 1=token1)
    /// @param j Token index out
    /// @param amountIn Exact amount of token i to send
    /// @param minOut Minimum token j to receive (slippage guard)
    /// @param to Recipient address
    /// @param deadline Block timestamp after which tx reverts
    function swap(
        uint8 i,
        uint8 j,
        uint256 amountIn,
        uint256 minOut,
        address to,
        uint256 deadline
    ) external override nonReentrant notPaused checkDeadline(deadline) returns (uint256 amountOut) {
        require(i != j && i < 2 && j < 2, "StableAMM: bad indices");
        require(amountIn > 0, "StableAMM: zero in");
        require(to != address(0), "StableAMM: zero recipient");

        address tokenIn = i == 0 ? token0 : token1;
        address tokenOut = j == 0 ? token0 : token1;
        uint8 decIn = i == 0 ? decimals0 : decimals1;
        uint8 decOut = j == 0 ? decimals0 : decimals1;

        IERC20(tokenIn).safeTransferFrom(msg.sender, address(this), amountIn);

        uint256[2] memory xp = _xp();
        uint256 scaledIn = _scale(amountIn, decIn);
        uint256 xNew = xp[i] + scaledIn;
        uint256 yNew = StableMath.getY(i, j, xNew, xp, _A());

        uint256 dy = xp[j] - yNew - 1;        // raw scaled output
        uint256 fee = dy * swapFee / 10000;
        uint256 net = dy - fee;

        uint256 adminFeeAmt = fee * adminFee / 10000;

        amountOut = _unscale(net, decOut);
        require(amountOut >= minOut, "StableAMM: slippage");

        // Update reserves and admin fee balances
        if (i == 0) {
            reserve0 += amountIn;
            reserve1 -= amountOut + _unscale(adminFeeAmt, decOut);
            adminFeeBalance1 += _unscale(adminFeeAmt, decOut);
        } else {
            reserve1 += amountIn;
            reserve0 -= amountOut + _unscale(adminFeeAmt, decOut);
            adminFeeBalance0 += _unscale(adminFeeAmt, decOut);
        }

        IERC20(tokenOut).safeTransfer(to, amountOut);

        emit TokenSwap(msg.sender, i, j, amountIn, amountOut);
    }

    // ─── Admin functions ──────────────────────────────────────────────────────

    /// @notice Gradually ramp A to futureA_ over futureTime_ seconds
    function rampA(uint256 futureA_, uint256 futureTime_) external override onlyAdmin {
        require(block.timestamp >= initialATime + MIN_RAMP_TIME, "StableAMM: ramp too soon");
        require(futureTime_ >= block.timestamp + MIN_RAMP_TIME, "StableAMM: future time too short");
        require(futureA_ > 0 && futureA_ <= MAX_A * A_PRECISION, "StableAMM: A out of range");

        uint256 curA = _A();
        require(
            (futureA_ >= curA && futureA_ <= curA * 10) ||
            (futureA_ < curA && futureA_ * 10 >= curA),
            "StableAMM: A change too large"
        );

        initialA = curA;
        futureA = futureA_;
        initialATime = block.timestamp;
        futureATime = futureTime_;

        emit AmpRamped(curA, futureA_, futureTime_);
    }

    /// @notice Stop ramping A immediately
    function stopRampA() external override onlyAdmin {
        uint256 curA = _A();
        initialA = curA;
        futureA = curA;
        initialATime = block.timestamp;
        futureATime = block.timestamp;
    }

    /// @notice Collect accumulated admin fees
    function collectAdminFees(address to) external override onlyAdmin {
        require(to != address(0), "StableAMM: zero recipient");
        uint256 amt0 = adminFeeBalance0;
        uint256 amt1 = adminFeeBalance1;
        adminFeeBalance0 = 0;
        adminFeeBalance1 = 0;
        if (amt0 > 0) IERC20(token0).safeTransfer(to, amt0);
        if (amt1 > 0) IERC20(token1).safeTransfer(to, amt1);
        emit AdminFeesCollected(to, amt0, amt1);
    }

    function setSwapFee(uint256 newFee) external override onlyAdmin {
        require(newFee <= MAX_FEE, "StableAMM: fee too high");
        swapFee = newFee;
    }

    function setAdminFee(uint256 newAdminFee) external override onlyAdmin {
        require(newAdminFee <= MAX_ADMIN_FEE, "StableAMM: admin fee too high");
        adminFee = newAdminFee;
    }

    function pause() external override onlyAdmin {
        paused = true;
        emit Paused();
    }

    function unpause() external override onlyAdmin {
        paused = false;
        emit Unpaused();
    }

    function transferAdmin(address newAdmin) external override onlyAdmin {
        require(newAdmin != address(0), "StableAMM: zero admin");
        emit AdminTransferred(admin, newAdmin);
        admin = newAdmin;
    }

    // ─── Internal helpers ─────────────────────────────────────────────────────

    /// @dev Current amplification factor (supports linear ramping)
    function _A() internal view returns (uint256) {
        uint256 t1 = futureATime;
        uint256 A1 = futureA;
        if (block.timestamp < t1) {
            uint256 A0 = initialA;
            uint256 t0 = initialATime;
            if (A1 > A0) {
                return A0 + (A1 - A0) * (block.timestamp - t0) / (t1 - t0);
            } else {
                return A0 - (A0 - A1) * (block.timestamp - t0) / (t1 - t0);
            }
        }
        return A1;
    }

    /// @dev Scaled balances (normalized to 18 decimals)
    function _xp() internal view returns (uint256[2] memory xp) {
        xp[0] = _scale(reserve0, decimals0);
        xp[1] = _scale(reserve1, decimals1);
    }

    /// @dev Scale token amount to 18 decimals
    function _scale(uint256 amount, uint8 dec) internal pure returns (uint256) {
        if (dec == 18) return amount;
        return amount * 10 ** (18 - dec);
    }

    /// @dev Unscale 18-decimal amount back to token decimals
    function _unscale(uint256 amount, uint8 dec) internal pure returns (uint256) {
        if (dec == 18) return amount;
        return amount / 10 ** (18 - dec);
    }

    /// @dev Try to read decimals(); fallback to 18
    function _getDecimals(address token) internal view returns (uint8) {
        try IERC20Metadata(token).decimals() returns (uint8 d) {
            return d;
        } catch {
            return 18;
        }
    }
}

interface IERC20Metadata is IERC20 {
    function decimals() external view returns (uint8);
}
