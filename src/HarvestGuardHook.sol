// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BaseHookLite} from "./base/BaseHookLite.sol";
import {IReferenceOracle} from "./interfaces/IReferenceOracle.sol";
import {ICompliance} from "./interfaces/ICompliance.sol";
import {PriceMath} from "./libraries/PriceMath.sol";

import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {LPFeeLibrary} from "v4-core/libraries/LPFeeLibrary.sol";
import {StateLibrary} from "v4-core/libraries/StateLibrary.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/types/PoolId.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "v4-core/types/BeforeSwapDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "v4-core/types/PoolOperation.sol";

/// @title HarvestGuardHook
/// @notice Uniswap v4 hook that keeps tokenized real-world assets (RWAs) trading near
///         their verified reference value.
///
///  Mechanisms
///  1. Reference anchoring  - each pool is tied to an attested reference oracle (e.g. NAV).
///  2. Directional dynamic fees - inside the tolerance band, trades pay `baseFee`.
///     Outside it, trades that push price back toward the anchor pay `minFee`
///     (cheap arbitrage restores the peg), and trades that push it further away pay
///     a surcharge that grows with the deviation, capped at `maxFee`.
///  3. Stale-data circuit breaker - if the reference is older than `maxStaleness`
///     (e.g. a market-closed weekend), every swap pays `maxFee`.
///  4. Redemption windows - during the window before an issuer redemption date, the anchor
///     switches to the committed redemption price and the band narrows.
///  5. Compliance - swaps and liquidity additions require an allowlisted participant.
///     Removing liquidity is never blocked, so LP funds cannot be trapped.
///
///  Issuer-funded liquidity support lives in `IssuerLiquidityVault`, which reads the anchor
///  from `getAnchor()` and re-centres concentrated liquidity around it.
contract HarvestGuardHook is BaseHookLite {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    // ------------------------------------------------------------------ errors
    error NotOwner();
    error NotIssuer();
    error PoolNotRegistered();
    error PoolAlreadyRegistered();
    error MustUseDynamicFee();
    error InvalidConfig();
    error NotCompliant(address account);

    // ------------------------------------------------------------------ events
    event PoolRegistered(PoolId indexed poolId, address indexed issuer, address oracle, bool rwaIsCurrency0);
    event FeeParamsUpdated(PoolId indexed poolId, uint24 minFee, uint24 baseFee, uint24 maxFee, uint24 slope);
    event RedemptionScheduled(PoolId indexed poolId, uint64 redemptionTime, uint256 redemptionPriceX18);
    event SwapFeeApplied(PoolId indexed poolId, uint256 deviationBps, uint24 fee, bool towardAnchor, bool stale);
    event TrustedRouterSet(address indexed router, bool trusted);
    event OwnerChanged(address indexed owner);

    // ------------------------------------------------------------------ types
    struct PoolConfig {
        IReferenceOracle oracle; // verified reference (quote per RWA, 1e18)
        ICompliance compliance; // allowlist; address(0) disables checks
        address issuer; // may update redemption schedule
        bool rwaIsCurrency0; // orientation of the oracle price
        uint24 minFee; // pips (1e-6), fee for trades restoring the anchor
        uint24 baseFee; // pips, fee inside the band
        uint24 maxFee; // pips, cap and circuit-breaker fee
        uint24 feeSlope; // pips added per bps of deviation outside the band
        uint16 bandBps; // normal tolerance band
        uint16 redemptionBandBps; // tighter band during a redemption window
        uint32 maxStaleness; // seconds before oracle data is stale
        uint32 redemptionWindow; // seconds before redemptionTime when window opens
        uint64 redemptionTime; // next redemption timestamp (0 = none)
        uint256 redemptionPriceX18; // committed redemption price (quote per RWA)
        bool registered;
    }

    struct Anchor {
        uint256 anchorPriceX18; // currency1 per currency0, 1e18
        uint256 poolPriceX18; // current pool price, same units
        uint256 deviationBps;
        uint16 bandBps;
        bool stale;
        bool inRedemptionWindow;
    }

    // ------------------------------------------------------------------ storage
    address public owner;
    mapping(PoolId => PoolConfig) public poolConfig;
    /// @notice routers that forward on behalf of end users (checked via tx.origin)
    mapping(address => bool) public trustedRouter;

    constructor(IPoolManager _poolManager, address _owner) BaseHookLite(_poolManager) {
        owner = _owner;
        emit OwnerChanged(_owner);
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    function getHookPermissions() public pure override returns (Hooks.Permissions memory) {
        return Hooks.Permissions({
            beforeInitialize: true,
            afterInitialize: false,
            beforeAddLiquidity: true,
            afterAddLiquidity: false,
            beforeRemoveLiquidity: false,
            afterRemoveLiquidity: false,
            beforeSwap: true,
            afterSwap: false,
            beforeDonate: false,
            afterDonate: false,
            beforeSwapReturnDelta: false,
            afterSwapReturnDelta: false,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: false
        });
    }

    // =====================================================================
    // Admin
    // =====================================================================

    /// @notice Register a pool before it is initialized. Only the protocol owner can do this,
    ///         so an attacker cannot attach a fake oracle to a look-alike pool.
    function registerPool(PoolKey calldata key, PoolConfig calldata cfg) external onlyOwner {
        PoolId id = key.toId();
        if (poolConfig[id].registered) revert PoolAlreadyRegistered();
        _validate(cfg);
        PoolConfig storage s = poolConfig[id];
        s.oracle = cfg.oracle;
        s.compliance = cfg.compliance;
        s.issuer = cfg.issuer;
        s.rwaIsCurrency0 = cfg.rwaIsCurrency0;
        s.minFee = cfg.minFee;
        s.baseFee = cfg.baseFee;
        s.maxFee = cfg.maxFee;
        s.feeSlope = cfg.feeSlope;
        s.bandBps = cfg.bandBps;
        s.redemptionBandBps = cfg.redemptionBandBps;
        s.maxStaleness = cfg.maxStaleness;
        s.redemptionWindow = cfg.redemptionWindow;
        s.redemptionTime = cfg.redemptionTime;
        s.redemptionPriceX18 = cfg.redemptionPriceX18;
        s.registered = true;
        emit PoolRegistered(id, cfg.issuer, address(cfg.oracle), cfg.rwaIsCurrency0);
    }

    function setFeeParams(PoolId id, uint24 minFee, uint24 baseFee, uint24 maxFee, uint24 feeSlope)
        external
        onlyOwner
    {
        PoolConfig storage s = poolConfig[id];
        if (!s.registered) revert PoolNotRegistered();
        if (!(minFee <= baseFee && baseFee <= maxFee && maxFee <= LPFeeLibrary.MAX_LP_FEE)) revert InvalidConfig();
        s.minFee = minFee;
        s.baseFee = baseFee;
        s.maxFee = maxFee;
        s.feeSlope = feeSlope;
        emit FeeParamsUpdated(id, minFee, baseFee, maxFee, feeSlope);
    }

    /// @notice The issuer commits to the next redemption date and price.
    function scheduleRedemption(PoolId id, uint64 redemptionTime, uint256 redemptionPriceX18) external {
        PoolConfig storage s = poolConfig[id];
        if (!s.registered) revert PoolNotRegistered();
        if (msg.sender != s.issuer) revert NotIssuer();
        if (redemptionTime != 0 && redemptionPriceX18 == 0) revert InvalidConfig();
        s.redemptionTime = redemptionTime;
        s.redemptionPriceX18 = redemptionPriceX18;
        emit RedemptionScheduled(id, redemptionTime, redemptionPriceX18);
    }

    function setTrustedRouter(address router, bool trusted) external onlyOwner {
        trustedRouter[router] = trusted;
        emit TrustedRouterSet(router, trusted);
    }

    function setOwner(address newOwner) external onlyOwner {
        owner = newOwner;
        emit OwnerChanged(newOwner);
    }

    // =====================================================================
    // Hook callbacks
    // =====================================================================

    function beforeInitialize(address, PoolKey calldata key, uint160)
        external
        view
        override
        onlyPoolManager
        returns (bytes4)
    {
        if (!poolConfig[key.toId()].registered) revert PoolNotRegistered();
        if (!LPFeeLibrary.isDynamicFee(key.fee)) revert MustUseDynamicFee();
        return this.beforeInitialize.selector;
    }

    function beforeAddLiquidity(address sender, PoolKey calldata key, ModifyLiquidityParams calldata, bytes calldata)
        external
        view
        override
        onlyPoolManager
        returns (bytes4)
    {
        _checkCompliance(poolConfig[key.toId()].compliance, sender);
        return this.beforeAddLiquidity.selector;
    }

    function beforeSwap(address sender, PoolKey calldata key, SwapParams calldata params, bytes calldata)
        external
        override
        onlyPoolManager
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        PoolId id = key.toId();
        PoolConfig storage cfg = poolConfig[id];
        _checkCompliance(cfg.compliance, sender);

        Anchor memory a = _anchor(id, cfg);
        (uint24 fee, bool toward) = _computeFee(cfg, a, params.zeroForOne);

        emit SwapFeeApplied(id, a.deviationBps, fee, toward, a.stale);
        return (this.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, fee | LPFeeLibrary.OVERRIDE_FEE_FLAG);
    }

    // =====================================================================
    // Views
    // =====================================================================

    /// @notice Current anchor, pool price and deviation. Used by the issuer vault and keepers.
    function getAnchor(PoolId id) external view returns (Anchor memory) {
        PoolConfig storage cfg = poolConfig[id];
        if (!cfg.registered) revert PoolNotRegistered();
        return _anchor(id, cfg);
    }

    /// @notice Fee a swap in the given direction would pay right now.
    function quoteFee(PoolId id, bool zeroForOne) external view returns (uint24 fee, bool towardAnchor) {
        PoolConfig storage cfg = poolConfig[id];
        if (!cfg.registered) revert PoolNotRegistered();
        return _computeFee(cfg, _anchor(id, cfg), zeroForOne);
    }

    // =====================================================================
    // Internal
    // =====================================================================

    function _anchor(PoolId id, PoolConfig storage cfg) internal view returns (Anchor memory a) {
        (uint160 sqrtPriceX96,,,) = poolManager.getSlot0(id);
        a.poolPriceX18 = PriceMath.sqrtPriceToPriceX18(sqrtPriceX96);

        uint256 refQuotePerRwa;
        uint64 rt = cfg.redemptionTime;
        if (rt != 0 && block.timestamp <= rt && block.timestamp + cfg.redemptionWindow >= rt) {
            // Inside the redemption window the issuer's committed price is the anchor.
            a.inRedemptionWindow = true;
            refQuotePerRwa = cfg.redemptionPriceX18;
            a.bandBps = cfg.redemptionBandBps;
        } else {
            (uint256 p, uint256 updatedAt) = cfg.oracle.latestReference();
            refQuotePerRwa = p;
            a.bandBps = cfg.bandBps;
            a.stale = p == 0 || block.timestamp > updatedAt + cfg.maxStaleness;
        }

        if (refQuotePerRwa == 0) {
            a.stale = true;
            return a;
        }

        a.anchorPriceX18 = cfg.rwaIsCurrency0 ? refQuotePerRwa : PriceMath.invert(refQuotePerRwa);
        a.deviationBps = PriceMath.deviationBps(a.poolPriceX18, a.anchorPriceX18);
    }

    function _computeFee(PoolConfig storage cfg, Anchor memory a, bool zeroForOne)
        internal
        view
        returns (uint24 fee, bool toward)
    {
        if (a.stale) return (cfg.maxFee, false);

        // zeroForOne sells currency0, so the price (currency1/currency0) goes down.
        toward = (a.poolPriceX18 > a.anchorPriceX18 && zeroForOne) || (a.poolPriceX18 < a.anchorPriceX18 && !zeroForOne);

        if (a.deviationBps <= a.bandBps) return (cfg.baseFee, toward);
        if (toward) return (cfg.minFee, true);

        uint256 surcharge = (a.deviationBps - a.bandBps) * cfg.feeSlope;
        uint256 f = uint256(cfg.baseFee) + surcharge;
        fee = f > cfg.maxFee ? cfg.maxFee : uint24(f);
    }

    function _checkCompliance(ICompliance compliance, address sender) internal view {
        if (address(compliance) == address(0)) return;
        if (compliance.isAllowed(sender)) return;
        // Routers act for end users. tx.origin is used as the beneficiary identity; this
        // is a pragmatic choice for EOAs. Smart-wallet users should be allowlisted directly
        // or use a router that is itself allowlisted and enforces KYC.
        if (trustedRouter[sender] && compliance.isAllowed(tx.origin)) return;
        revert NotCompliant(trustedRouter[sender] ? tx.origin : sender);
    }

    function _validate(PoolConfig calldata cfg) internal pure {
        if (address(cfg.oracle) == address(0)) revert InvalidConfig();
        if (!(cfg.minFee <= cfg.baseFee && cfg.baseFee <= cfg.maxFee)) revert InvalidConfig();
        if (cfg.maxFee > LPFeeLibrary.MAX_LP_FEE) revert InvalidConfig();
        if (cfg.bandBps == 0 || cfg.bandBps > 5_000) revert InvalidConfig();
        if (cfg.redemptionBandBps > cfg.bandBps) revert InvalidConfig();
        if (cfg.maxStaleness == 0) revert InvalidConfig();
        if (cfg.redemptionTime != 0 && cfg.redemptionPriceX18 == 0) revert InvalidConfig();
    }
}
