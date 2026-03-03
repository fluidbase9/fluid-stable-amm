// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/StableAMM.sol";
import "../src/StableAMMFactory.sol";
import "../src/LPToken.sol";

interface IERC20Full {
    function approve(address spender, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function decimals() external view returns (uint8);
}

/// @notice Fork tests — run with: forge test --fork-url $BASE_RPC_URL -vvv
contract StableAMMTest is Test {
    // Base mainnet addresses
    address constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address constant USDT = 0xfde4C96c8593536E31F229EA8f37b2ADa2699bb2;

    // Whale addresses for test funding (Base mainnet)
    address constant USDC_WHALE = 0x3304E22DDaa22bCdC5fCa2269b418046aE7b566A;
    address constant USDT_WHALE = 0x2A62dcFB0B4A5b4806dB235A57D9CD8D9F142B16;

    StableAMM public pool;
    StableAMMFactory public factory;
    address public admin;
    address public alice;
    address public bob;

    uint256 constant INITIAL_LIQUIDITY = 1_000_000e6; // 1M USDC/USDT (6 decimals)

    function setUp() public {
        admin = makeAddr("admin");
        alice = makeAddr("alice");
        bob = makeAddr("bob");

        // Deploy pool (A=100, fee=4bps, adminFee=50%)
        pool = new StableAMM(USDC, USDT, 100, 4, 5000, admin);
        factory = new StableAMMFactory();

        // Fund alice and bob from whales
        vm.startPrank(USDC_WHALE);
        IERC20Full(USDC).transfer(alice, 2_000_000e6);
        IERC20Full(USDC).transfer(bob, 100_000e6);
        vm.stopPrank();

        vm.startPrank(USDT_WHALE);
        IERC20Full(USDT).transfer(alice, 2_000_000e6);
        IERC20Full(USDT).transfer(bob, 100_000e6);
        vm.stopPrank();

        // Alice adds initial liquidity
        vm.startPrank(alice);
        IERC20Full(USDC).approve(address(pool), type(uint256).max);
        IERC20Full(USDT).approve(address(pool), type(uint256).max);
        pool.addLiquidity(
            [INITIAL_LIQUIDITY, INITIAL_LIQUIDITY],
            0,
            alice,
            block.timestamp + 3600
        );
        vm.stopPrank();
    }

    // ─── addLiquidity ─────────────────────────────────────────────────────────

    function testAddLiquidity_initialDeposit() public view {
        uint256 supply = IERC20Full(pool.lpToken()).balanceOf(alice);
        assertGt(supply, 0, "No LP minted");
    }

    function testAddLiquidity_subsequentDeposit() public {
        uint256 supplyBefore = IERC20Full(pool.lpToken()).totalSupply();

        vm.startPrank(alice);
        uint256 lpMinted = pool.addLiquidity(
            [uint256(100_000e6), uint256(100_000e6)],
            0,
            alice,
            block.timestamp + 3600
        );
        vm.stopPrank();

        assertGt(lpMinted, 0, "No LP minted on second deposit");
        assertGt(IERC20Full(pool.lpToken()).totalSupply(), supplyBefore);
    }

    function testAddLiquidity_revertsSlippage() public {
        vm.startPrank(alice);
        vm.expectRevert("StableAMM: slippage");
        pool.addLiquidity(
            [uint256(100_000e6), uint256(100_000e6)],
            type(uint256).max, // impossible minLpOut
            alice,
            block.timestamp + 3600
        );
        vm.stopPrank();
    }

    function testAddLiquidity_revertsDeadline() public {
        vm.startPrank(alice);
        vm.expectRevert("StableAMM: expired");
        pool.addLiquidity(
            [uint256(100_000e6), uint256(100_000e6)],
            0,
            alice,
            block.timestamp - 1
        );
        vm.stopPrank();
    }

    // ─── swap ─────────────────────────────────────────────────────────────────

    function testSwap_usdcForUsdt() public {
        uint256 amountIn = 1_000e6; // 1000 USDC
        uint256 usdtBefore = IERC20Full(USDT).balanceOf(bob);

        vm.startPrank(bob);
        IERC20Full(USDC).approve(address(pool), amountIn);
        uint256 amountOut = pool.swap(0, 1, amountIn, 0, bob, block.timestamp + 3600);
        vm.stopPrank();

        uint256 usdtAfter = IERC20Full(USDT).balanceOf(bob);
        assertEq(usdtAfter - usdtBefore, amountOut);
        // Should get ~999.6 USDT (0.04% fee on 1000)
        assertApproxEqRel(amountOut, 999_6e5, 1e15); // within 0.1%
    }

    function testSwap_usdtForUsdc() public {
        uint256 amountIn = 5_000e6;
        uint256 usdcBefore = IERC20Full(USDC).balanceOf(bob);

        vm.startPrank(bob);
        IERC20Full(USDT).approve(address(pool), amountIn);
        uint256 amountOut = pool.swap(1, 0, amountIn, 0, bob, block.timestamp + 3600);
        vm.stopPrank();

        uint256 usdcAfter = IERC20Full(USDC).balanceOf(bob);
        assertEq(usdcAfter - usdcBefore, amountOut);
        assertApproxEqRel(amountOut, amountIn, 1e15);
    }

    function testSwap_revertsSlippage() public {
        vm.startPrank(bob);
        IERC20Full(USDC).approve(address(pool), 1_000e6);
        vm.expectRevert("StableAMM: slippage");
        pool.swap(0, 1, 1_000e6, type(uint256).max, bob, block.timestamp + 3600);
        vm.stopPrank();
    }

    function testSwap_revertsBadIndices() public {
        vm.startPrank(bob);
        IERC20Full(USDC).approve(address(pool), 1_000e6);
        vm.expectRevert("StableAMM: bad indices");
        pool.swap(0, 0, 1_000e6, 0, bob, block.timestamp + 3600);
        vm.stopPrank();
    }

    // ─── getAmountOut ─────────────────────────────────────────────────────────

    function testGetAmountOut_matchesActual() public {
        uint256 amountIn = 10_000e6;
        uint256 quoted = pool.getAmountOut(0, 1, amountIn);

        vm.startPrank(bob);
        IERC20Full(USDC).approve(address(pool), amountIn);
        uint256 actual = pool.swap(0, 1, amountIn, 0, bob, block.timestamp + 3600);
        vm.stopPrank();

        assertApproxEqRel(quoted, actual, 1e13); // within 0.001%
    }

    // ─── removeLiquidity ──────────────────────────────────────────────────────

    function testRemoveLiquidity_proportional() public {
        uint256 lpBalance = IERC20Full(pool.lpToken()).balanceOf(alice);
        uint256 halfLp = lpBalance / 2;
        uint256 usdcBefore = IERC20Full(USDC).balanceOf(alice);
        uint256 usdtBefore = IERC20Full(USDT).balanceOf(alice);

        vm.startPrank(alice);
        IERC20Full(pool.lpToken()).approve(address(pool), halfLp);
        pool.removeLiquidity([uint256(0), uint256(0)], [uint256(0), uint256(0)], alice, block.timestamp + 3600);
        vm.stopPrank();

        // This will revert because LP not approved - fix:
        vm.startPrank(alice);
        uint256[2] memory amounts = pool.removeLiquidity(halfLp, [uint256(0), uint256(0)], alice, block.timestamp + 3600);
        vm.stopPrank();

        assertGt(IERC20Full(USDC).balanceOf(alice), usdcBefore);
        assertGt(IERC20Full(USDT).balanceOf(alice), usdtBefore);
        assertApproxEqRel(amounts[0], INITIAL_LIQUIDITY / 2, 1e14);
    }

    // ─── removeLiquidityOneCoin ───────────────────────────────────────────────

    function testRemoveLiquidityOneCoin_usdc() public {
        uint256 lpBalance = IERC20Full(pool.lpToken()).balanceOf(alice);
        uint256 quarter = lpBalance / 4;
        uint256 usdcBefore = IERC20Full(USDC).balanceOf(alice);

        vm.startPrank(alice);
        uint256 out = pool.removeLiquidityOneCoin(quarter, 0, 0, alice, block.timestamp + 3600);
        vm.stopPrank();

        assertGt(out, 0);
        assertEq(IERC20Full(USDC).balanceOf(alice), usdcBefore + out);
    }

    // ─── getVirtualPrice ──────────────────────────────────────────────────────

    function testVirtualPrice_closeTo1() public view {
        uint256 vp = pool.getVirtualPrice();
        // Virtual price should be very close to 1e18 for a balanced pool
        assertApproxEqRel(vp, 1e18, 1e15);
    }

    // ─── Admin functions ──────────────────────────────────────────────────────

    function testPause_preventsSwap() public {
        vm.prank(admin);
        pool.pause();

        vm.startPrank(bob);
        IERC20Full(USDC).approve(address(pool), 1_000e6);
        vm.expectRevert("StableAMM: paused");
        pool.swap(0, 1, 1_000e6, 0, bob, block.timestamp + 3600);
        vm.stopPrank();
    }

    function testUnpause_allowsSwap() public {
        vm.prank(admin);
        pool.pause();
        vm.prank(admin);
        pool.unpause();

        vm.startPrank(bob);
        IERC20Full(USDC).approve(address(pool), 1_000e6);
        uint256 out = pool.swap(0, 1, 1_000e6, 0, bob, block.timestamp + 3600);
        vm.stopPrank();
        assertGt(out, 0);
    }

    function testTransferAdmin() public {
        address newAdmin = makeAddr("newAdmin");
        vm.prank(admin);
        pool.transferAdmin(newAdmin);
        assertEq(pool.admin(), newAdmin);
    }

    function testCollectAdminFees() public {
        // Do a swap to generate fees
        vm.startPrank(bob);
        IERC20Full(USDC).approve(address(pool), 100_000e6);
        pool.swap(0, 1, 100_000e6, 0, bob, block.timestamp + 3600);
        vm.stopPrank();

        address treasury = makeAddr("treasury");
        vm.prank(admin);
        pool.collectAdminFees(treasury);

        // Treasury should have received some USDT fees
        assertGt(IERC20Full(USDT).balanceOf(treasury), 0);
    }

    // ─── Factory ─────────────────────────────────────────────────────────────

    function testFactory_deployPool() public {
        address newPool = factory.deployPool(USDC, USDT, 100, 4);
        assertNotEq(newPool, address(0));
        assertEq(factory.getPool(USDC, USDT), newPool);
        assertEq(factory.getPool(USDT, USDC), newPool); // order-insensitive
    }

    function testFactory_revertsOnDuplicate() public {
        factory.deployPool(USDC, USDT, 100, 4);
        vm.expectRevert("Factory: pool exists");
        factory.deployPool(USDC, USDT, 100, 4);
    }
}
