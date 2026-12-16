// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {TokenStreams} from "../src/TokenStreams.sol";

/// forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast --account <keystore>
contract Deploy is Script {
    function run() external returns (TokenStreams streams) {
        vm.startBroadcast();
        streams = new TokenStreams();
        vm.stopBroadcast();
        console2.log("TokenStreams deployed at", address(streams));
    }
}
