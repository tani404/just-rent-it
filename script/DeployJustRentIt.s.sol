//SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import {Script} from "forge-std/Script.sol";
import {JustRentIt} from "src/JustRentIt.sol";

contract DeployJustRentIt is Script{
    function run() external returns(JustRentIt){
        vm.startBroadcast();
        JustRentIt justRentIt = new JustRentIt();
        vm.stopBroadcast();
        return justRentIt;
    }
}