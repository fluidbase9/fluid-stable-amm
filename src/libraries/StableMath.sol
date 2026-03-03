// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title StableMath
/// @notice Pure math library implementing the Curve StableSwap invariant (n=2)
/// @dev Invariant: 4·A·(x+y)·D + D³ = 4·A·D³ + 4·x·y·D  (simplified form)
///      Standard form: A·n^n·Σxᵢ + D = A·n^n·D + D^(n+1)/(n^n·Πxᵢ)
library StableMath {
    uint256 internal constant N_COINS = 2;
    uint256 internal constant A_PRECISION = 100;
    uint256 internal constant MAX_ITERATIONS = 255;

    /// @notice Compute the StableSwap invariant D via Newton-Raphson
    /// @param xp Scaled token balances [token0, token1] in 18-decimal units
    /// @param amp Amplification factor (A * A_PRECISION)
    /// @return D The invariant
    function getD(uint256[2] memory xp, uint256 amp) internal pure returns (uint256 D) {
        uint256 S = xp[0] + xp[1];
        if (S == 0) return 0;

        uint256 Dprev;
        D = S;
        // Ann = A * n^n (n=2, so n^n=4); amp is already A*A_PRECISION
        uint256 Ann = amp * N_COINS;

        for (uint256 i = 0; i < MAX_ITERATIONS; ) {
            // D_P = D^3 / (n^n * x0 * x1)
            uint256 D_P = D;
            D_P = D_P * D / (xp[0] * N_COINS + 1);
            D_P = D_P * D / (xp[1] * N_COINS + 1);

            Dprev = D;
            // D = (Ann*S/A_PRECISION + D_P*N_COINS) * D / ((Ann - A_PRECISION)*D/A_PRECISION + (N_COINS+1)*D_P)
            D = (Ann * S / A_PRECISION + D_P * N_COINS) * D
                / ((Ann - A_PRECISION) * D / A_PRECISION + (N_COINS + 1) * D_P);

            if (D > Dprev) {
                if (D - Dprev <= 1) break;
            } else {
                if (Dprev - D <= 1) break;
            }

            unchecked { ++i; }
        }
    }

    /// @notice Compute the new balance of token j after swapping token i in
    /// @param i Index of token in (0 or 1)
    /// @param j Index of token out (0 or 1)
    /// @param x New balance of token i (after adding amountIn)
    /// @param xp Current scaled balances
    /// @param amp Amplification factor
    /// @return y New balance of token j
    function getY(
        uint256 i,
        uint256 j,
        uint256 x,
        uint256[2] memory xp,
        uint256 amp
    ) internal pure returns (uint256 y) {
        require(i != j, "StableMath: same index");
        require(i < N_COINS && j < N_COINS, "StableMath: index out of range");

        uint256 D = getD(xp, amp);
        uint256 Ann = amp * N_COINS;

        // c = D^3 / (n^n * x)   (for the other coin)
        uint256 c = D * D / (x * N_COINS);
        c = c * D / (Ann * N_COINS / A_PRECISION);

        // b = x + D*A_PRECISION/Ann  (using b = S + D/Ann - D)
        uint256 b = x + D * A_PRECISION / Ann;

        uint256 yPrev;
        y = D;

        for (uint256 k = 0; k < MAX_ITERATIONS; ) {
            yPrev = y;
            // y = (y^2 + c) / (2*y + b - D)
            y = (y * y + c) / (2 * y + b - D);

            if (y > yPrev) {
                if (y - yPrev <= 1) break;
            } else {
                if (yPrev - y <= 1) break;
            }

            unchecked { ++k; }
        }
    }

    /// @notice Calculate amount received when withdrawing one coin
    /// @param lpAmount LP tokens to burn
    /// @param i Index of coin to withdraw
    /// @param xp Current scaled balances
    /// @param lpSupply Total LP supply
    /// @param amp Amplification factor
    /// @param fee Swap fee in bps (e.g. 4 = 0.04%)
    /// @return dy Amount of coin i to receive
    /// @return dyFee Fee deducted
    function calculateWithdrawOneCoin(
        uint256 lpAmount,
        uint8 i,
        uint256[2] memory xp,
        uint256 lpSupply,
        uint256 amp,
        uint256 fee
    ) internal pure returns (uint256 dy, uint256 dyFee) {
        require(i < N_COINS, "StableMath: index out of range");
        require(lpSupply > 0, "StableMath: empty pool");

        uint256 D0 = getD(xp, amp);
        uint256 D1 = D0 - D0 * lpAmount / lpSupply;

        // Ideal balance after proportional withdrawal
        uint256[2] memory xpReduced;
        xpReduced[0] = xp[0];
        xpReduced[1] = xp[1];

        // Fee on the imbalance
        for (uint256 k = 0; k < N_COINS; ) {
            uint256 dxExpected;
            if (k == i) {
                dxExpected = xp[k] * D1 / D0 - getY(1 - k, k, xp[1 - k] * D1 / D0, xp, amp);
            } else {
                dxExpected = xp[k] - xp[k] * D1 / D0;
            }
            xpReduced[k] -= fee * dxExpected / 10000 / N_COINS;
            unchecked { ++k; }
        }

        uint256 dy0 = getY(1 - i, i, xpReduced[1 - i], xpReduced, amp);
        dy = xpReduced[i] - dy0 - 1;
        dyFee = xp[i] - dy0 - dy;
    }
}
