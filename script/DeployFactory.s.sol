// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Script.sol";
import "../src/StableAMMFactory.sol";

/// @notice Deploy only the factory (then use deployPool to add pairs)
contract DeployFactoryScript is Script {
    function run() external {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);

        console.log("Deploying factory from:", deployer);

        vm.startBroadcast(deployerKey);
        StableAMMFactory factory = new StableAMMFactory();
        vm.stopBroadcast();

        console.log("Factory deployed:", address(factory));
        console.log("Basescan: https://basescan.org/address/", address(factory));
    }
}
