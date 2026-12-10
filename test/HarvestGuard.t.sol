// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Deployers} from "@uniswap/v4-core/test/utils/Deployers.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {LPFeeLibrary} from "v4-core/libraries/LPFeeLibrary.sol";
import {StateLibrary} from "v4-core/libraries/StateLibrary.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/types/PoolId.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {BalanceDelta} from "v4-core/types/BalanceDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "v4-core/types/PoolOperation.sol";
import {PoolSwapTest} from "v4-core/test/PoolSwapTest.sol";

import {HarvestGuardHook} from "../src/HarvestGuardHook.sol";
import {IssuerLiquidityVault} from "../src/IssuerLiquidityVault.sol";
import {ReferenceOracle} from "../src/ReferenceOracle.sol";
import {ComplianceRegistry} from "../src/ComplianceRegistry.sol";
import {IReferenceOracle} from "../src/interfaces/IReferenceOracle.sol";
import {ICompliance} from "../src/interfaces/ICompliance.sol";
import {PriceMath} from "../src/libraries/PriceMath.sol";

contract HarvestGuardTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for *;

    HarvestGuardHook hook;
    ReferenceOracle oracle;
    ComplianceRegistry compliance;
    PoolId poolId;

    address issuer = makeAddr("issuer");
    address alice = makeAddr("alice");
    address keeper = makeAddr("keeper");

    uint24 constant MIN_FEE = 100; // 0.01%
    uint24 constant BASE_FEE = 500; // 0.05%
    uint24 constant MAX_FEE = 10_000; // 1.00%
    uint24 constant SLOPE = 20; // +0.002% per bps outside band
    uint16 constant BAND = 50; // 0.50%
    uint16 constant R_BAND = 10; // 0.10%
    uint32 constant STALENESS = 1 days;
    uint32 constant R_WINDOW = 3 days;

    function setUp() public {
        deployFreshManagerAndRouters();
        deployMintAndApprove2Currencies(); // currency0 = RWA, currency1 = quote stablecoin

        oracle = new ReferenceOracle(address(this), 1e18);
        compliance = new ComplianceRegistry(address(this));

        address flags = address(
            uint160(Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG)
                ^ (0x4444 << 144)
        );
        deployCodeTo("HarvestGuardHook.sol:HarvestGuardHook", abi.encode(manager, address(this)), flags);
        hook = HarvestGuardHook(flags);

        hook.setTrustedRouter(address(swapRouter), true);
        hook.setTrustedRouter(address(modifyLiquidityRouter), true);
        compliance.setAllowed(tx.origin, true);

        key = PoolKey(currency0, currency1, LPFeeLibrary.DYNAMIC_FEE_FLAG, 10, IHooks(address(hook)));
        poolId = key.toId();
        hook.registerPool(key, _cfg());
        manager.initialize(key, SQRT_PRICE_1_1);

        modifyLiquidityRouter.modifyLiquidity(
            key, ModifyLiquidityParams({tickLower: -600, tickUpper: 600, liquidityDelta: 100e18, salt: 0}), ZERO_BYTES
        );
    }

    function _cfg() internal view returns (HarvestGuardHook.PoolConfig memory c) {
        c.oracle = IReferenceOracle(address(oracle));
        c.compliance = ICompliance(address(compliance));
        c.issuer = issuer;
        c.rwaIsCurrency0 = true;
        c.minFee = MIN_FEE;
        c.baseFee = BASE_FEE;
        c.maxFee = MAX_FEE;
        c.feeSlope = SLOPE;
        c.bandBps = BAND;
        c.redemptionBandBps = R_BAND;
        c.maxStaleness = STALENESS;
        c.redemptionWindow = R_WINDOW;
    }

    // ------------------------------------------------------------------ setup / registration

    function test_unregisteredPoolCannotInitialize() public {
        PoolKey memory k2 = PoolKey(currency0, currency1, LPFeeLibrary.DYNAMIC_FEE_FLAG, 60, IHooks(address(hook)));
        vm.expectRevert();
        manager.initialize(k2, SQRT_PRICE_1_1);
    }

    function test_staticFeePoolRejected() public {
        PoolKey memory k2 = PoolKey(currency0, currency1, 3000, 60, IHooks(address(hook)));
        hook.registerPool(k2, _cfg());
        vm.expectRevert();
        manager.initialize(k2, SQRT_PRICE_1_1);
    }

    function test_onlyOwnerRegisters() public {
        PoolKey memory k2 = PoolKey(currency0, currency1, LPFeeLibrary.DYNAMIC_FEE_FLAG, 60, IHooks(address(hook)));
        HarvestGuardHook.PoolConfig memory c = _cfg();
        vm.prank(alice);
        vm.expectRevert(HarvestGuardHook.NotOwner.selector);
        hook.registerPool(k2, c);
    }

    function test_invalidConfigRejected() public {
        PoolKey memory k2 = PoolKey(currency0, currency1, LPFeeLibrary.DYNAMIC_FEE_FLAG, 60, IHooks(address(hook)));
        HarvestGuardHook.PoolConfig memory c = _cfg();
        c.minFee = 1000; // > baseFee
        vm.expectRevert(HarvestGuardHook.InvalidConfig.selector);
        hook.registerPool(k2, c);
    }

    // ------------------------------------------------------------------ dynamic fees

    function test_baseFeeInsideBand() public view {
        (uint24 f0,) = hook.quoteFee(poolId, true);
        (uint24 f1,) = hook.quoteFee(poolId, false);
        assertEq(f0, BASE_FEE);
        assertEq(f1, BASE_FEE);
    }

    function test_directionalFeesOutsideBand() public {
        // NAV rises 2% -> pool (1.00) now trades at a ~1.96% discount to the anchor.
        oracle.pushReference(1.02e18, keccak256("audit-2"));
        HarvestGuardHook.Anchor memory a = hook.getAnchor(poolId);
        assertGt(a.deviationBps, BAND);

        // Selling RWA (zeroForOne) pushes price further below NAV -> surcharge.
        (uint24 away, bool towardA) = hook.quoteFee(poolId, true);
        assertFalse(towardA);
        uint256 expected = BASE_FEE + (a.deviationBps - BAND) * SLOPE;
        assertEq(away, expected > MAX_FEE ? MAX_FEE : expected);

        // Buying RWA restores the peg -> minimum fee.
        (uint24 toward, bool towardB) = hook.quoteFee(poolId, false);
        assertTrue(towardB);
        assertEq(toward, MIN_FEE);
    }

    function test_surchargeIsCappedAtMaxFee() public {
        oracle.pushReference(1.5e18, bytes32(0));
        (uint24 away,) = hook.quoteFee(poolId, true);
        assertEq(away, MAX_FEE);
    }

    function test_feesAreActuallyChargedOnSwaps() public {
        oracle.pushReference(1.02e18, bytes32(0));
        int256 amountIn = -1e18;

        uint256 snap = vm.snapshotState();
        BalanceDelta awayDelta = swap(key, true, amountIn, ZERO_BYTES); // sells RWA: away from NAV
        vm.revertToState(snap);

        // Mirror trade in the other direction, from the same starting state
        BalanceDelta towardDelta = swap(key, false, amountIn, ZERO_BYTES); // buys RWA: toward NAV

        uint256 outAway = uint256(int256(awayDelta.amount1()));
        uint256 outToward = uint256(int256(towardDelta.amount0()));
        // Pool is symmetric around price 1.0, so the gap is the fee difference.
        assertGt(outToward, outAway);
        uint256 gapBps = (outToward - outAway) * 10_000 / outToward;
        assertGt(gapBps, 20); // surcharge is several tenths of a percent
    }

    function test_staleOracleTripsCircuitBreaker() public {
        vm.warp(block.timestamp + STALENESS + 1);
        HarvestGuardHook.Anchor memory a = hook.getAnchor(poolId);
        assertTrue(a.stale);
        (uint24 f0,) = hook.quoteFee(poolId, true);
        (uint24 f1,) = hook.quoteFee(poolId, false);
        assertEq(f0, MAX_FEE);
        assertEq(f1, MAX_FEE);

        // Fresh attestation restores normal fees
        oracle.pushReference(1e18, bytes32(0));
        (f0,) = hook.quoteFee(poolId, true);
        assertEq(f0, BASE_FEE);
    }

    // ------------------------------------------------------------------ redemption windows

    function test_redemptionWindowAnchorsToRedemptionPrice() public {
        oracle.pushReference(1.02e18, bytes32(0)); // market NAV drifts
        uint64 rt = uint64(block.timestamp + 5 days);
        vm.prank(issuer);
        hook.scheduleRedemption(poolId, rt, 1e18); // issuer commits to redeem at 1.00

        // Before the window: anchor is NAV (1.02)
        HarvestGuardHook.Anchor memory a = hook.getAnchor(poolId);
        assertFalse(a.inRedemptionWindow);
        assertEq(a.anchorPriceX18, 1.02e18);

        // Inside the window: anchor = redemption price, tighter band, oracle staleness ignored
        vm.warp(rt - 1 days);
        a = hook.getAnchor(poolId);
        assertTrue(a.inRedemptionWindow);
        assertFalse(a.stale);
        assertEq(a.anchorPriceX18, 1e18);
        assertEq(a.bandBps, R_BAND);
        (uint24 f,) = hook.quoteFee(poolId, true);
        assertEq(f, BASE_FEE);

        // After the redemption date: back to the (now stale) oracle
        vm.warp(rt + 1);
        a = hook.getAnchor(poolId);
        assertFalse(a.inRedemptionWindow);
        assertTrue(a.stale);
    }

    function test_onlyIssuerSchedulesRedemption() public {
        vm.expectRevert(HarvestGuardHook.NotIssuer.selector);
        hook.scheduleRedemption(poolId, uint64(block.timestamp + 1 days), 1e18);
    }

    function test_rwaAsCurrency1InvertsAnchor() public {
        PoolKey memory k2 = PoolKey(currency0, currency1, LPFeeLibrary.DYNAMIC_FEE_FLAG, 60, IHooks(address(hook)));
        HarvestGuardHook.PoolConfig memory c = _cfg();
        c.rwaIsCurrency0 = false;
        hook.registerPool(k2, c);
        oracle.pushReference(2e18, bytes32(0)); // 1 RWA (currency1) = 2 quote (currency0)
        manager.initialize(k2, SQRT_PRICE_1_1);
        HarvestGuardHook.Anchor memory a = hook.getAnchor(k2.toId());
        assertEq(a.anchorPriceX18, 0.5e18); // currency1 per currency0
    }

    // ------------------------------------------------------------------ compliance

    function _fundAlice() internal {
        MockERC20(Currency.unwrap(currency0)).mint(alice, 10e18);
        MockERC20(Currency.unwrap(currency1)).mint(alice, 10e18);
        vm.startPrank(alice);
        MockERC20(Currency.unwrap(currency0)).approve(address(swapRouter), type(uint256).max);
        MockERC20(Currency.unwrap(currency0)).approve(address(modifyLiquidityRouter), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(modifyLiquidityRouter), type(uint256).max);
        vm.stopPrank();
    }

    function test_nonAllowlistedSwapperBlocked() public {
        _fundAlice(); // funded + approved, so only the compliance check can block her
        vm.prank(alice, alice); // msg.sender and tx.origin
        vm.expectRevert();
        swapRouter.swap(
            key,
            _swapParams(true, -1e15),
            _settings(),
            ZERO_BYTES
        );
    }

    function test_allowlistedSwapperPasses() public {
        _fundAlice();
        compliance.setAllowed(alice, true);
        vm.prank(alice, alice);
        swapRouter.swap(key, _swapParams(true, -1e15), _settings(), ZERO_BYTES);
    }

    function test_allowlistedLPPasses() public {
        _fundAlice();
        compliance.setAllowed(alice, true);
        vm.prank(alice, alice);
        modifyLiquidityRouter.modifyLiquidity(
            key, ModifyLiquidityParams({tickLower: -60, tickUpper: 60, liquidityDelta: 1e18, salt: 0}), ZERO_BYTES
        );
    }

    function test_nonAllowlistedLPBlocked() public {
        _fundAlice();
        vm.prank(alice, alice);
        vm.expectRevert();
        modifyLiquidityRouter.modifyLiquidity(
            key, ModifyLiquidityParams({tickLower: -60, tickUpper: 60, liquidityDelta: 1e18, salt: 0}), ZERO_BYTES
        );
    }

    function test_liquidityRemovalNeverBlocked() public {
        compliance.setAllowed(tx.origin, false); // LP loses eligibility
        modifyLiquidityRouter.modifyLiquidity(
            key, ModifyLiquidityParams({tickLower: -600, tickUpper: 600, liquidityDelta: -100e18, salt: 0}), ZERO_BYTES
        );
        assertEq(manager.getLiquidity(poolId), 0);
    }

    // ------------------------------------------------------------------ issuer vault

    function _deployVault() internal returns (IssuerLiquidityVault vault) {
        vault = new IssuerLiquidityVault(manager, hook, key, issuer, keeper, 100, 20, 50);
        compliance.setAllowed(address(vault), true);
        MockERC20(Currency.unwrap(currency0)).mint(issuer, 1_000e18);
        MockERC20(Currency.unwrap(currency1)).mint(issuer, 1_000e18);
        vm.startPrank(issuer);
        MockERC20(Currency.unwrap(currency0)).approve(address(vault), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(vault), type(uint256).max);
        vault.deposit(1_000e18, 1_000e18);
        vm.stopPrank();
    }

    function test_vaultDeploysLiquidityAroundAnchor() public {
        IssuerLiquidityVault vault = _deployVault();
        assertTrue(vault.needsRebalance());

        vm.prank(keeper);
        vault.rebalance();

        assertGt(vault.liquidity(), 0);
        (, int24 tick,,) = manager.getSlot0(poolId);
        assertLe(vault.tickLower(), tick);
        assertGt(vault.tickUpper(), tick);
        assertFalse(vault.needsRebalance());

        vm.expectRevert(IssuerLiquidityVault.RebalanceNotNeeded.selector);
        vault.rebalance();
    }

    function test_vaultReducesPriceImpact() public {
        uint256 snap = vm.snapshotState();
        swap(key, true, -50e18, ZERO_BYTES);
        (uint160 sqrtNoVault,,,) = manager.getSlot0(poolId);
        vm.revertToState(snap);

        IssuerLiquidityVault vault = _deployVault();
        vault.rebalance();
        swap(key, true, -50e18, ZERO_BYTES);
        (uint160 sqrtWithVault,,,) = manager.getSlot0(poolId);

        // Same sell moves the price less when issuer support liquidity is present
        assertGt(sqrtWithVault, sqrtNoVault);
    }

    function test_vaultRecentresWhenNavMoves() public {
        IssuerLiquidityVault vault = _deployVault();
        vault.rebalance();
        int24 oldLower = vault.tickLower();

        oracle.pushReference(1.01e18, bytes32(0)); // +1% NAV, above 0.5% threshold
        assertTrue(vault.needsRebalance());
        vm.prank(alice); // permissionless keeper call
        vault.rebalance();

        assertGt(vault.tickLower(), oldLower);
        assertEq(vault.centerPriceX18(), 1.01e18);
    }

    function test_vaultSwitchesToRedemptionRange() public {
        IssuerLiquidityVault vault = _deployVault();
        vault.rebalance();
        int24 wideWidth = vault.tickUpper() - vault.tickLower();

        uint64 rt = uint64(block.timestamp + 2 days);
        vm.prank(issuer);
        hook.scheduleRedemption(poolId, rt, 1e18);
        assertTrue(vault.needsRebalance()); // window opened
        vault.rebalance();
        assertLt(vault.tickUpper() - vault.tickLower(), wideWidth);
        assertTrue(vault.centeredInRedemptionMode());
    }

    function test_vaultRefusesStaleAnchor() public {
        IssuerLiquidityVault vault = _deployVault();
        vm.warp(block.timestamp + STALENESS + 1);
        assertFalse(vault.needsRebalance());
        vm.prank(keeper);
        vm.expectRevert(IssuerLiquidityVault.AnchorStale.selector);
        vault.forceRebalance();
    }

    function test_vaultExitReturnsFunds() public {
        IssuerLiquidityVault vault = _deployVault();
        vault.rebalance();
        swap(key, true, -5e18, ZERO_BYTES); // earn some fees

        vm.prank(issuer);
        vault.exit();
        assertEq(vault.liquidity(), 0);

        uint256 b0 = MockERC20(Currency.unwrap(currency0)).balanceOf(address(vault));
        uint256 b1 = MockERC20(Currency.unwrap(currency1)).balanceOf(address(vault));
        assertGt(b0 + b1, 1_999e18); // principal (minus rounding) plus fees

        vm.prank(issuer);
        vault.withdraw(issuer, b0, b1);
        assertEq(MockERC20(Currency.unwrap(currency0)).balanceOf(issuer), b0);
    }

    function test_onlyIssuerManagesVault() public {
        IssuerLiquidityVault vault = _deployVault();
        vm.prank(alice);
        vm.expectRevert(IssuerLiquidityVault.NotIssuer.selector);
        vault.withdraw(alice, 1, 1);
        vm.prank(alice);
        vm.expectRevert(IssuerLiquidityVault.NotOperator.selector);
        vault.forceRebalance();
    }

    // ------------------------------------------------------------------ fuzz

    function testFuzz_feeAlwaysWithinBounds(uint256 navX18, bool zeroForOne) public {
        navX18 = bound(navX18, 0.5e18, 2e18);
        oracle.pushReference(navX18, bytes32(0));
        (uint24 fee, bool toward) = hook.quoteFee(poolId, zeroForOne);
        assertGe(fee, MIN_FEE);
        assertLe(fee, MAX_FEE);
        HarvestGuardHook.Anchor memory a = hook.getAnchor(poolId);
        if (a.deviationBps > BAND && toward) assertEq(fee, MIN_FEE);
    }

    function testFuzz_priceMathRoundTrip(uint256 priceX18) public pure {
        priceX18 = bound(priceX18, 1e12, 1e24);
        uint160 s = PriceMath.priceX18ToSqrtPrice(priceX18);
        uint256 back = PriceMath.sqrtPriceToPriceX18(s);
        assertApproxEqRel(back, priceX18, 1e12); // 0.0001%
    }

    // ------------------------------------------------------------------ helpers

    function _swapParams(bool zeroForOne, int256 amount)
        internal
        pure
        returns (SwapParams memory)
    {
        return SwapParams({
            zeroForOne: zeroForOne,
            amountSpecified: amount,
            sqrtPriceLimitX96: zeroForOne ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT
        });
    }

    function _settings() internal pure returns (PoolSwapTest.TestSettings memory) {
        return PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false});
    }
}
