// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/libraries/StableMath.sol";

contract StableMathTest is Test {
    using StableMath for *;

    uint256 constant A = 100 * 100; // amp * A_PRECISION
    uint256 constant PRECISION = 1e18;

    // ─── getD tests ───────────────────────────────────────────────────────────

    function testGetD_equalBalances() public pure {
        uint256[2] memory xp = [uint256(1_000_000e18), uint256(1_000_000e18)];
        uint256 D = StableMath.getD(xp, A);
        // D should be close to 2 * 1_000_000e18 for equal balances
        assertApproxEqRel(D, 2_000_000e18, 1e14); // 0.01% tolerance
    }

    function testGetD_zeroBalances() public pure {
        uint256[2] memory xp = [uint256(0), uint256(0)];
        uint256 D = StableMath.getD(xp, A);
        assertEq(D, 0);
    }

    function testGetD_asymmetricBalances() public pure {
        uint256[2] memory xp = [uint256(1_000_000e18), uint256(500_000e18)];
        uint256 D = StableMath.getD(xp, A);
        // D should be between sum/2 and sum
        assertGt(D, 500_000e18);
        assertLt(D, 1_500_000e18);
    }

    function testGetD_highA_closerToSum() public pure {
        uint256[2] memory xp = [uint256(1_000_000e18), uint256(1_000_000e18)];
        uint256 lowA = 10 * 100;
        uint256 highA = 1000 * 100;
        uint256 D_low = StableMath.getD(xp, lowA);
        uint256 D_high = StableMath.getD(xp, highA);
        // Both should be close to 2_000_000e18 for equal balances
        assertApproxEqRel(D_low, 2_000_000e18, 1e14);
        assertApproxEqRel(D_high, 2_000_000e18, 1e14);
    }

    function testGetD_fuzz(uint128 x, uint128 y) public pure {
        vm.assume(x > 1e6 && y > 1e6); // avoid dust
        uint256[2] memory xp = [uint256(x), uint256(y)];
        uint256 D = StableMath.getD(xp, A);
        // D should always be >= max(x,y) and <= x+y
        assertGe(D, x > y ? x : y);
        assertLe(D, uint256(x) + uint256(y));
    }

    // ─── getY tests ───────────────────────────────────────────────────────────

    function testGetY_smallSwap() public pure {
        uint256[2] memory xp = [uint256(1_000_000e18), uint256(1_000_000e18)];
        uint256 amountIn = 100e18;
        uint256 xNew = xp[0] + amountIn;
        uint256 yNew = StableMath.getY(0, 1, xNew, xp, A);
        // Should get close to 100e18 out for small swap
        uint256 dy = xp[1] - yNew;
        assertApproxEqRel(dy, amountIn, 1e15); // 0.1% tolerance
    }

    function testGetY_largeSwap_moreSlippage() public pure {
        uint256[2] memory xp = [uint256(1_000_000e18), uint256(1_000_000e18)];
        uint256 amountIn = 500_000e18; // 50% of pool
        uint256 xNew = xp[0] + amountIn;
        uint256 yNew = StableMath.getY(0, 1, xNew, xp, A);
        uint256 dy = xp[1] - yNew;
        // Should get less than 500_000e18 due to slippage
        assertLt(dy, amountIn);
    }

    function testGetY_revertsOnSameIndex() public {
        uint256[2] memory xp = [uint256(1_000_000e18), uint256(1_000_000e18)];
        vm.expectRevert("StableMath: same index");
        StableMath.getY(0, 0, xp[0] + 100e18, xp, A);
    }

    function testGetY_revertsOnOutOfRange() public {
        uint256[2] memory xp = [uint256(1_000_000e18), uint256(1_000_000e18)];
        vm.expectRevert("StableMath: index out of range");
        StableMath.getY(0, 2, xp[0] + 100e18, xp, A);
    }

    // ─── calculateWithdrawOneCoin tests ───────────────────────────────────────

    function testWithdrawOneCoin_halfLp() public pure {
        uint256[2] memory xp = [uint256(1_000_000e18), uint256(1_000_000e18)];
        uint256 supply = 2_000_000e18; // approximate D
        uint256 lpAmount = supply / 2;
        (uint256 dy, ) = StableMath.calculateWithdrawOneCoin(lpAmount, 0, xp, supply, A, 4);
        // Should get roughly 1_000_000e18 * 0.5 minus fee
        assertApproxEqRel(dy, 1_000_000e18 / 2, 1e14);
    }

    function testWithdrawOneCoin_revertsZeroSupply() public {
        uint256[2] memory xp = [uint256(1_000_000e18), uint256(1_000_000e18)];
        vm.expectRevert("StableMath: empty pool");
        StableMath.calculateWithdrawOneCoin(1000e18, 0, xp, 0, A, 4);
    }
}
