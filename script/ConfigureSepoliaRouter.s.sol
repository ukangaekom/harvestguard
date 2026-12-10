// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";

import {HarvestGuardHook} from "../src/HarvestGuardHook.sol";
import {ComplianceRegistry} from "../src/ComplianceRegistry.sol";

/// @notice Configures an existing HarvestGuard deployment to use an existing router.
///
/// This script deliberately does not deploy PoolManager, tokens, the hook, or a new
/// pool. It only changes the hook's trusted-router allowlist and, when requested,
/// the compliance allowlist.
///
/// Required:
///   PRIVATE_KEY  owner/officer key
///   HOOK         deployed HarvestGuardHook address
///
/// Optional:
///   ROUTER       router to trust; defaults to Uniswap's Sepolia PoolSwapTest
///   TRUSTED      true/false; defaults to true
///   COMPLIANCE   deployed ComplianceRegistry address
///   TRADER       wallet to allow in ComplianceRegistry
///   ALLOWED      true/false for TRADER; defaults to true
///
/// The default router is useful for testnet integration with this repository's
/// PoolKey/PoolSwapTest flow. A production frontend should replace it with a
/// reviewed application router and trust that address instead.
contract ConfigureSepoliaRouter is Script {
    address internal constant SEPOLIA_POOL_SWAP_TEST = 0x9B6b46e2c869aa39918Db7f52f5557FE577B6eEe;

    function run() external {
        uint256 privateKey = vm.envUint("PRIVATE_KEY");
        address hookAddress = vm.envAddress("HOOK");
        address router = vm.envOr("ROUTER", SEPOLIA_POOL_SWAP_TEST);
        bool trusted = vm.envOr("TRUSTED", true);
        address complianceAddress = vm.envOr("COMPLIANCE", address(0));
        address trader = vm.envOr("TRADER", address(0));
        bool allowed = vm.envOr("ALLOWED", true);

        require(router.code.length > 0, "router has no code on this chain");

        vm.startBroadcast(privateKey);

        HarvestGuardHook(hookAddress).setTrustedRouter(router, trusted);

        if (trader != address(0)) {
            require(complianceAddress != address(0), "COMPLIANCE required when TRADER is set");
            ComplianceRegistry(complianceAddress).setAllowed(trader, allowed);
        }

        vm.stopBroadcast();

        console2.log("HarvestGuard router configuration complete");
        console2.log("Hook:", hookAddress);
        console2.log("Router:", router);
        console2.log("Trusted:", trusted);
        if (trader != address(0)) {
            console2.log("Trader:", trader);
            console2.log("Allowed:", allowed);
        }
    }
}
