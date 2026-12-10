// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {HarvestGuardHook} from "./HarvestGuardHook.sol";
import {PriceMath} from "./libraries/PriceMath.sol";

import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "v4-core/interfaces/callback/IUnlockCallback.sol";
import {StateLibrary} from "v4-core/libraries/StateLibrary.sol";
import {TransientStateLibrary} from "v4-core/libraries/TransientStateLibrary.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/types/PoolId.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {ModifyLiquidityParams} from "v4-core/types/PoolOperation.sol";
import {LiquidityAmounts} from "v4-periphery/libraries/LiquidityAmounts.sol";
import {ERC20} from "solmate/src/tokens/ERC20.sol";
import {SafeTransferLib} from "solmate/src/utils/SafeTransferLib.sol";

/// @title IssuerLiquidityVault
/// @notice Issuer-funded, actively managed liquidity for a HarvestGuard pool.
/// @dev The issuer deposits both tokens. The vault keeps one concentrated position centred
///      on the hook's anchor (NAV, or the redemption price inside a redemption window).
///      Deep liquidity around the anchor makes it expensive to push the price away from
///      verified value. When the anchor drifts past `rebalanceThresholdBps`, or the
///      redemption window opens or closes, anyone (for example a keeper bot) may call
///      `rebalance()`; the operator may force one at any time.
///      Only ERC-20 currencies are supported (no native ETH).
contract IssuerLiquidityVault is IUnlockCallback {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using TransientStateLibrary for IPoolManager;
    using SafeTransferLib for ERC20;

    error NotIssuer();
    error NotOperator();
    error NotPoolManager();
    error AnchorStale();
    error RebalanceNotNeeded();
    error InvalidRange();

    event Deposited(uint256 amount0, uint256 amount1);
    event Withdrawn(address indexed to, uint256 amount0, uint256 amount1);
    event Rebalanced(int24 tickLower, int24 tickUpper, uint128 liquidity, uint256 anchorPriceX18, bool redemptionMode);
    event Exited(uint256 idle0, uint256 idle1);
    event RangeUpdated(uint16 rangeBps, uint16 redemptionRangeBps, uint16 rebalanceThresholdBps);

    enum Action {
        Rebalance,
        Exit
    }

    IPoolManager public immutable poolManager;
    HarvestGuardHook public immutable hook;
    address public immutable issuer;

    Currency public immutable currency0;
    Currency public immutable currency1;
    uint24 public immutable fee;
    int24 public immutable tickSpacing;
    PoolId public immutable poolId;

    address public operator;
    uint16 public rangeBps; // half-width of the support range in normal mode
    uint16 public redemptionRangeBps; // half-width during a redemption window
    uint16 public rebalanceThresholdBps; // anchor drift that allows a permissionless rebalance

    int24 public tickLower;
    int24 public tickUpper;
    uint128 public liquidity;
    uint256 public centerPriceX18;
    bool public centeredInRedemptionMode;

    /// @dev small amount kept back so rounding never makes settle exceed the balance
    uint256 internal constant DUST = 1_000;

    constructor(
        IPoolManager _poolManager,
        HarvestGuardHook _hook,
        PoolKey memory key,
        address _issuer,
        address _operator,
        uint16 _rangeBps,
        uint16 _redemptionRangeBps,
        uint16 _rebalanceThresholdBps
    ) {
        poolManager = _poolManager;
        hook = _hook;
        issuer = _issuer;
        operator = _operator;
        currency0 = key.currency0;
        currency1 = key.currency1;
        fee = key.fee;
        tickSpacing = key.tickSpacing;
        poolId = key.toId();
        _setRange(_rangeBps, _redemptionRangeBps, _rebalanceThresholdBps);
    }

    modifier onlyIssuer() {
        if (msg.sender != issuer) revert NotIssuer();
        _;
    }

    modifier onlyOperator() {
        if (msg.sender != operator && msg.sender != issuer) revert NotOperator();
        _;
    }

    // =====================================================================
    // Issuer actions
    // =====================================================================

    function deposit(uint256 amount0, uint256 amount1) external onlyIssuer {
        if (amount0 > 0) ERC20(Currency.unwrap(currency0)).safeTransferFrom(msg.sender, address(this), amount0);
        if (amount1 > 0) ERC20(Currency.unwrap(currency1)).safeTransferFrom(msg.sender, address(this), amount1);
        emit Deposited(amount0, amount1);
    }

    /// @notice Withdraw idle (not deployed) balances.
    function withdraw(address to, uint256 amount0, uint256 amount1) external onlyIssuer {
        if (amount0 > 0) ERC20(Currency.unwrap(currency0)).safeTransfer(to, amount0);
        if (amount1 > 0) ERC20(Currency.unwrap(currency1)).safeTransfer(to, amount1);
        emit Withdrawn(to, amount0, amount1);
    }

    /// @notice Pull all liquidity out of the pool (funds return to the vault as idle balance).
    function exit() external onlyIssuer {
        poolManager.unlock(abi.encode(Action.Exit, int24(0), int24(0)));
        emit Exited(_balance(currency0), _balance(currency1));
    }

    function setOperator(address newOperator) external onlyIssuer {
        operator = newOperator;
    }

    function setRange(uint16 _rangeBps, uint16 _redemptionRangeBps, uint16 _rebalanceThresholdBps)
        external
        onlyIssuer
    {
        _setRange(_rangeBps, _redemptionRangeBps, _rebalanceThresholdBps);
    }

    // =====================================================================
    // Active management
    // =====================================================================

    /// @notice True when the position should be re-centred on the current anchor.
    function needsRebalance() public view returns (bool) {
        HarvestGuardHook.Anchor memory a = hook.getAnchor(poolId);
        if (a.stale) return false;
        if (liquidity == 0) return _balance(currency0) > DUST || _balance(currency1) > DUST;
        if (a.inRedemptionWindow != centeredInRedemptionMode) return true;
        return PriceMath.deviationBps(a.anchorPriceX18, centerPriceX18) >= rebalanceThresholdBps;
    }

    /// @notice Permissionless keeper entrypoint; only acts when `needsRebalance()` is true.
    function rebalance() external {
        if (!needsRebalance()) revert RebalanceNotNeeded();
        _rebalance();
    }

    /// @notice Operator override (e.g. after a large deposit).
    function forceRebalance() external onlyOperator {
        _rebalance();
    }

    /// @notice The range the vault would use for the current anchor.
    function targetRange() public view returns (int24 lower, int24 upper, HarvestGuardHook.Anchor memory a) {
        a = hook.getAnchor(poolId);
        if (a.stale) revert AnchorStale();
        uint256 half = a.inRedemptionWindow ? redemptionRangeBps : rangeBps;
        uint256 lowP = a.anchorPriceX18 * (PriceMath.BPS - half) / PriceMath.BPS;
        uint256 highP = a.anchorPriceX18 * (PriceMath.BPS + half) / PriceMath.BPS;
        lower = PriceMath.priceX18ToTick(lowP, tickSpacing);
        upper = PriceMath.priceX18ToTick(highP, tickSpacing);
        if (upper <= lower) upper = lower + tickSpacing;
        int24 maxTick = (TickMath.MAX_TICK / tickSpacing) * tickSpacing;
        if (upper > maxTick) upper = maxTick;
    }

    function _rebalance() internal {
        (int24 lower, int24 upper, HarvestGuardHook.Anchor memory a) = targetRange();
        poolManager.unlock(abi.encode(Action.Rebalance, lower, upper));
        centerPriceX18 = a.anchorPriceX18;
        centeredInRedemptionMode = a.inRedemptionWindow;
        emit Rebalanced(lower, upper, liquidity, a.anchorPriceX18, a.inRedemptionWindow);
    }

    // =====================================================================
    // Pool manager callback
    // =====================================================================

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert NotPoolManager();
        (Action action, int24 newLower, int24 newUpper) = abi.decode(data, (Action, int24, int24));
        PoolKey memory key = poolKey();

        // 1. Remove the existing position (principal + accrued fees come back to the vault).
        if (liquidity > 0) {
            poolManager.modifyLiquidity(
                key,
                ModifyLiquidityParams({
                    tickLower: tickLower,
                    tickUpper: tickUpper,
                    liquidityDelta: -int256(uint256(liquidity)),
                    salt: bytes32(0)
                }),
                ""
            );
            liquidity = 0;
            _takeOwed(currency0);
            _takeOwed(currency1);
        }

        // 2. Re-deploy everything around the new anchor.
        if (action == Action.Rebalance) {
            uint256 b0 = _balance(currency0);
            uint256 b1 = _balance(currency1);
            b0 = b0 > DUST ? b0 - DUST : 0;
            b1 = b1 > DUST ? b1 - DUST : 0;

            (uint160 sqrtPriceX96,,,) = poolManager.getSlot0(poolId);
            uint128 newLiquidity = LiquidityAmounts.getLiquidityForAmounts(
                sqrtPriceX96, TickMath.getSqrtPriceAtTick(newLower), TickMath.getSqrtPriceAtTick(newUpper), b0, b1
            );

            if (newLiquidity > 0) {
                poolManager.modifyLiquidity(
                    key,
                    ModifyLiquidityParams({
                        tickLower: newLower,
                        tickUpper: newUpper,
                        liquidityDelta: int256(uint256(newLiquidity)),
                        salt: bytes32(0)
                    }),
                    ""
                );
                _settleOwed(currency0);
                _settleOwed(currency1);
            }
            tickLower = newLower;
            tickUpper = newUpper;
            liquidity = newLiquidity;
        }
        return "";
    }

    // =====================================================================
    // Helpers
    // =====================================================================

    function poolKey() public view returns (PoolKey memory) {
        return PoolKey({
            currency0: currency0,
            currency1: currency1,
            fee: fee,
            tickSpacing: tickSpacing,
            hooks: hook
        });
    }

    function _takeOwed(Currency c) internal {
        int256 d = poolManager.currencyDelta(address(this), c);
        if (d > 0) poolManager.take(c, address(this), uint256(d));
    }

    function _settleOwed(Currency c) internal {
        int256 d = poolManager.currencyDelta(address(this), c);
        if (d < 0) {
            poolManager.sync(c);
            ERC20(Currency.unwrap(c)).safeTransfer(address(poolManager), uint256(-d));
            poolManager.settle();
        } else if (d > 0) {
            poolManager.take(c, address(this), uint256(d));
        }
    }

    function _balance(Currency c) internal view returns (uint256) {
        return ERC20(Currency.unwrap(c)).balanceOf(address(this));
    }

    function _setRange(uint16 r, uint16 rr, uint16 t) internal {
        if (r == 0 || r >= PriceMath.BPS || rr == 0 || rr > r || t == 0) revert InvalidRange();
        rangeBps = r;
        redemptionRangeBps = rr;
        rebalanceThresholdBps = t;
        emit RangeUpdated(r, rr, t);
    }
}
