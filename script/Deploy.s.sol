// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Script.sol";
import "../src/StableAMM.sol";
import "../src/StableAMMFactory.sol";

/// @notice Deploy the USDC/USDT StableSwap pool on Base mainnet
/// @dev Run with:
///   forge script script/Deploy.s.sol \
///     --rpc-url base \
///     --broadcast \
///     --verify \
///     --etherscan-api-key $BASESCAN_API_KEY
contract DeployScript is Script {
    // Base mainnet
    address constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address constant USDT = 0xfde4C96c8593536E31F229EA8f37b2ADa2699bb2;

    uint256 constant AMP_FACTOR = 100;   // A=100
    uint256 constant SWAP_FEE   = 4;     // 0.04%
    uint256 constant ADMIN_FEE  = 5000;  // 50% of swap fee

    function run() external {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);

        console.log("Deploying from:", deployer);
        console.log("Network: Base Mainnet");
        console.log("USDC:", USDC);
        console.log("USDT:", USDT);

        vm.startBroadcast(deployerKey);

        // 1. Deploy StableAMMFactory
        StableAMMFactory factory = new StableAMMFactory();
        console.log("Factory deployed:", address(factory));

        // 2. Deploy USDC/USDT pool via factory (deployer = admin)
        address pool = factory.deployPool(USDC, USDT, AMP_FACTOR, SWAP_FEE);
        console.log("USDC/USDT pool deployed:", pool);
        console.log("LP token:", StableAMM(pool).lpToken());

        vm.stopBroadcast();

        // Summary
        console.log("\n=== Deployment Summary ===");
        console.log("Factory:   ", address(factory));
        console.log("Pool:      ", pool);
        console.log("LP Token:  ", StableAMM(pool).lpToken());
        console.log("Admin:     ", deployer);
        console.log("Amp (A):   ", AMP_FACTOR);
        console.log("Swap Fee:  0.04%");
        console.log("Admin Fee: 50% of swap fee");
        console.log("Basescan:  https://basescan.org/address/", pool);
    }
}
