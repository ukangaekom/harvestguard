// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {HookMiner} from "@uniswap/v4-periphery/test/shared/HookMiner.sol";

import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {PoolManager} from "v4-core/PoolManager.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {LPFeeLibrary} from "v4-core/libraries/LPFeeLibrary.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";
import {StateLibrary} from "v4-core/libraries/StateLibrary.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/types/PoolId.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {SwapParams} from "v4-core/types/PoolOperation.sol";
import {PoolSwapTest} from "v4-core/test/PoolSwapTest.sol";

import {HarvestGuardHook} from "../src/HarvestGuardHook.sol";
import {IssuerLiquidityVault} from "../src/IssuerLiquidityVault.sol";
import {ReferenceOracle} from "../src/ReferenceOracle.sol";
import {ComplianceRegistry} from "../src/ComplianceRegistry.sol";
import {IReferenceOracle} from "../src/interfaces/IReferenceOracle.sol";
import {ICompliance} from "../src/interfaces/ICompliance.sol";
import {PriceMath} from "../src/libraries/PriceMath.sol";
import {MockToken} from "../src/mocks/MockToken.sol";

interface IERC20MetadataMinimal {
    function decimals() external view returns (uint8);
}

/// @notice Deploys the full HarvestGuard stack.
///
/// Env vars (all optional):
///   PRIVATE_KEY    deployer key (defaults to Anvil account #0)
///   POOL_MANAGER   existing Uniswap v4 PoolManager; if unset a fresh one is deployed (local only)
///   NAV_X18        initial reference price, quote per RWA, 1e18 scale (default 1e18)
///   USE_MOCK_TOKENS "true" to deploy local mintable tokens (default true; false requires RWA_TOKEN + QUOTE_TOKEN)
///   DEPLOY_TEST_ROUTER "true" to deploy PoolSwapTest (local-only demo; default false)
///   RUN_DEMO       "true" to seed issuer liquidity and run a demo swap (default false)
contract DeployHarvestGuard is Script {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    address constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    uint256 constant ANVIL_KEY_0 = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;

    struct Deployed {
        address poolManager;
        address rwa;
        address quote;
        address oracle;
        address compliance;
        address hook;
        address vault;
        address swapRouter;
        bytes32 poolId;
    }

    function run() external returns (Deployed memory d) {
        uint256 pk = vm.envOr("PRIVATE_KEY", ANVIL_KEY_0);
        address deployer = vm.addr(pk);
        uint256 nav = vm.envOr("NAV_X18", uint256(1e18));
        bool useMockTokens = vm.envOr("USE_MOCK_TOKENS", true);
        bool deployTestRouter = vm.envOr("DEPLOY_TEST_ROUTER", false);
        bool runDemo = vm.envOr("RUN_DEMO", false);

        vm.startBroadcast(pk);

        // 1. PoolManager
        address pm = vm.envOr("POOL_MANAGER", address(0));
        if (pm == address(0)) {
            require(block.chainid == 31337, "POOL_MANAGER required off local chain");
            pm = address(new PoolManager(deployer));
        }
        IPoolManager manager = IPoolManager(pm);
        d.poolManager = pm;

        // 2. Tokens. Testnet mode must use explicitly supplied ERC-20s.
        address rwaAddress;
        address quoteAddress;
        MockToken rwa;
        MockToken quote;
        if (useMockTokens) {
            rwa = new MockToken("Harvest Tokenized T-Bill", "hTBILL", 18);
            quote = new MockToken("Mock USD", "mUSD", 18);
            rwaAddress = address(rwa);
            quoteAddress = address(quote);
        } else {
            rwaAddress = vm.envAddress("RWA_TOKEN");
            quoteAddress = vm.envAddress("QUOTE_TOKEN");
            require(rwaAddress != address(0) && quoteAddress != address(0) && rwaAddress != quoteAddress, "invalid token addresses");
        }
        d.rwa = rwaAddress;
        d.quote = quoteAddress;
        uint8 rwaDecimals = IERC20MetadataMinimal(rwaAddress).decimals();
        uint8 quoteDecimals = IERC20MetadataMinimal(quoteAddress).decimals();
        require(rwaDecimals <= 36 && quoteDecimals <= 36, "unsupported token decimals");
        // NAV_X18 is human units (quote tokens per RWA token). The hook stores
        // currency1-per-currency0 in raw units, so normalize for token decimals.
        uint256 navRaw = nav * (10 ** quoteDecimals) / (10 ** rwaDecimals);
        require(navRaw > 0, "NAV rounds to zero");

        // 3. Oracle and compliance
        ReferenceOracle oracle = new ReferenceOracle(deployer, navRaw);
        ComplianceRegistry compliance = new ComplianceRegistry(deployer);
        d.oracle = address(oracle);
        d.compliance = address(compliance);

        // 4. Hook: mine a CREATE2 salt so the address encodes the permission flags
        require(CREATE2_DEPLOYER.code.length > 0, "CREATE2 deployer unavailable on this chain");
        uint160 flags = uint160(Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG);
        bytes memory args = abi.encode(manager, deployer);
        (address predicted, bytes32 salt) =
            HookMiner.find(CREATE2_DEPLOYER, flags, type(HarvestGuardHook).creationCode, args);
        HarvestGuardHook hook = new HarvestGuardHook{salt: salt}(manager, deployer);
        require(address(hook) == predicted, "hook address mismatch");
        d.hook = address(hook);

        // 5. Pool key (currencies must be sorted)
        bool rwaIs0 = rwaAddress < quoteAddress;
        PoolKey memory key = PoolKey({
            currency0: Currency.wrap(rwaIs0 ? rwaAddress : quoteAddress),
            currency1: Currency.wrap(rwaIs0 ? quoteAddress : rwaAddress),
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 10,
            hooks: IHooks(address(hook))
        });
        d.poolId = PoolId.unwrap(key.toId());

        HarvestGuardHook.PoolConfig memory cfg;
        cfg.oracle = IReferenceOracle(address(oracle));
        cfg.compliance = ICompliance(address(compliance));
        cfg.issuer = deployer;
        cfg.rwaIsCurrency0 = rwaIs0;
        cfg.minFee = 100; // 0.01%
        cfg.baseFee = 500; // 0.05%
        cfg.maxFee = 10_000; // 1.00%
        cfg.feeSlope = 20;
        cfg.bandBps = 50;
        cfg.redemptionBandBps = 10;
        cfg.maxStaleness = 1 days;
        cfg.redemptionWindow = 3 days;
        hook.registerPool(key, cfg);

        // 6. Initialise at the anchor price
        uint256 anchor = rwaIs0 ? navRaw : PriceMath.invert(navRaw);
        manager.initialize(key, PriceMath.priceX18ToSqrtPrice(anchor));

        // 7. Issuer liquidity vault (issuer = deployer, operator = deployer)
        IssuerLiquidityVault vault = new IssuerLiquidityVault(manager, hook, key, deployer, deployer, 100, 20, 50);
        d.vault = address(vault);
        compliance.setAllowed(address(vault), true);
        compliance.setAllowed(deployer, true);

        // 8. Optional local-only router. Production integrations should use a reviewed
        // Universal Router / application router and explicitly trust that address.
        PoolSwapTest swapRouter;
        if (deployTestRouter) {
            swapRouter = new PoolSwapTest(manager);
            d.swapRouter = address(swapRouter);
            hook.setTrustedRouter(address(swapRouter), true);
        }

        require(!runDemo || (useMockTokens && deployTestRouter), "demo requires mock tokens and test router");
        if (runDemo) _demo(manager, hook, vault, swapRouter, key, rwa, quote, deployer);

        vm.stopBroadcast();

        _log(d, hook);
        _write(d);
    }

    function _demo(
        IPoolManager manager,
        HarvestGuardHook hook,
        IssuerLiquidityVault vault,
        PoolSwapTest swapRouter,
        PoolKey memory key,
        MockToken rwa,
        MockToken quote,
        address deployer
    ) internal {
        rwa.mint(deployer, 1_000_000e18);
        quote.mint(deployer, 1_000_000e18);
        rwa.approve(address(vault), type(uint256).max);
        quote.approve(address(vault), type(uint256).max);
        vault.deposit(100_000e18, 100_000e18);
        vault.rebalance();

        rwa.approve(address(swapRouter), type(uint256).max);
        quote.approve(address(swapRouter), type(uint256).max);
        bool sellRwa = Currency.unwrap(key.currency0) == address(rwa);
        swapRouter.swap(
            key,
            SwapParams({
                zeroForOne: sellRwa,
                amountSpecified: -1_000e18,
                sqrtPriceLimitX96: sellRwa ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );

        HarvestGuardHook.Anchor memory a = hook.getAnchor(key.toId());
        (, int24 tick,,) = manager.getSlot0(key.toId());
        console2.log("Demo: sold 1,000 hTBILL into the pool");
        console2.log("  pool tick after swap      :", int256(tick));
        console2.log("  deviation from NAV (bps)  :", a.deviationBps);
        console2.log("  vault liquidity           :", uint256(vault.liquidity()));
    }

    function _log(Deployed memory d, HarvestGuardHook hook) internal pure {
        console2.log("==== HarvestGuard deployment ====");
        console2.log("PoolManager      :", d.poolManager);
        console2.log("RWA token        :", d.rwa);
        console2.log("Quote token      :", d.quote);
        console2.log("ReferenceOracle  :", d.oracle);
        console2.log("Compliance       :", d.compliance);
        console2.log("HarvestGuardHook :", d.hook);
        console2.log("IssuerVault      :", d.vault);
        console2.log("SwapRouter (test):", d.swapRouter);
        console2.logBytes32(d.poolId);
        hook; // silence
    }

    function _write(Deployed memory d) internal {
        string memory o = "deployment";
        vm.serializeAddress(o, "poolManager", d.poolManager);
        vm.serializeAddress(o, "rwaToken", d.rwa);
        vm.serializeAddress(o, "quoteToken", d.quote);
        vm.serializeAddress(o, "referenceOracle", d.oracle);
        vm.serializeAddress(o, "compliance", d.compliance);
        vm.serializeAddress(o, "hook", d.hook);
        vm.serializeAddress(o, "issuerVault", d.vault);
        vm.serializeAddress(o, "swapRouter", d.swapRouter);
        string memory json = vm.serializeBytes32(o, "poolId", d.poolId);
        vm.writeJson(json, string.concat("./deployments/", vm.toString(block.chainid), ".json"));
    }
}
