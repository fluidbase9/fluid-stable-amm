// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title IStableAMM
/// @notice Interface for the Fluid StableSwap pool — integrators use this
interface IStableAMM {
    // ─── Events ───────────────────────────────────────────────────────────────

    event TokenSwap(
        address indexed buyer,
        uint8 tokenInIndex,
        uint8 tokenOutIndex,
        uint256 amountIn,
        uint256 amountOut
    );

    event AddLiquidity(
        address indexed provider,
        uint256[2] amounts,
        uint256 lpMinted,
        uint256 invariant
    );

    event RemoveLiquidity(
        address indexed provider,
        uint256[2] amounts,
        uint256 lpBurned
    );

    event RemoveLiquidityOneCoin(
        address indexed provider,
        uint256 lpBurned,
        uint8 tokenIndex,
        uint256 amountOut
    );

    event AdminFeesCollected(address indexed to, uint256 amount0, uint256 amount1);
    event AdminTransferred(address indexed oldAdmin, address indexed newAdmin);
    event AmpRamped(uint256 initialA, uint256 futureA, uint256 futureTime);
    event Paused();
    event Unpaused();

    // ─── View ─────────────────────────────────────────────────────────────────

    function token0() external view returns (address);
    function token1() external view returns (address);
    function lpToken() external view returns (address);
    function ampFactor() external view returns (uint256);
    function swapFee() external view returns (uint256);
    function adminFee() external view returns (uint256);
    function paused() external view returns (bool);
    function admin() external view returns (address);

    function getReserves() external view returns (uint256 reserve0, uint256 reserve1);
    function getVirtualPrice() external view returns (uint256);
    function getAmountOut(uint8 i, uint8 j, uint256 amountIn) external view returns (uint256);
    function getLpTokenAddress() external view returns (address);

    // ─── User-facing ──────────────────────────────────────────────────────────

    function addLiquidity(
        uint256[2] calldata amounts,
        uint256 minLpOut,
        address to,
        uint256 deadline
    ) external returns (uint256 lpMinted);

    function removeLiquidity(
        uint256 lpAmount,
        uint256[2] calldata minAmounts,
        address to,
        uint256 deadline
    ) external returns (uint256[2] memory amounts);

    function removeLiquidityOneCoin(
        uint256 lpAmount,
        uint8 i,
        uint256 minOut,
        address to,
        uint256 deadline
    ) external returns (uint256 amountOut);

    function swap(
        uint8 i,
        uint8 j,
        uint256 amountIn,
        uint256 minOut,
        address to,
        uint256 deadline
    ) external returns (uint256 amountOut);

    // ─── Admin ────────────────────────────────────────────────────────────────

    function rampA(uint256 futureA, uint256 futureTime) external;
    function stopRampA() external;
    function collectAdminFees(address to) external;
    function setSwapFee(uint256 newFee) external;
    function setAdminFee(uint256 newAdminFee) external;
    function pause() external;
    function unpause() external;
    function transferAdmin(address newAdmin) external;
}
