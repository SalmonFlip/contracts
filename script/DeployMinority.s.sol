// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import {Script} from "forge-std/Script.sol";
import {Minority} from "../src/Minority.sol";

contract DeployMinority is Script {
    function run() external returns (Minority) {
        address owner = vm.envAddress("OWNER");
        address fee = vm.envAddress("FEE_RECIPIENT");

        uint256 tokenPrivKey = vm.envUint("DEPLOYER_PRIV");

        vm.startBroadcast(tokenPrivKey);
        Minority game = new Minority(owner, fee);
        vm.stopBroadcast();
        return game;
    }
}
