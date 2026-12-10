// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {FullMath} from "v4-core/libraries/FullMath.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";
import {FixedPointMathLib} from "solmate/src/utils/FixedPointMathLib.sol";

/// @title PriceMath
/// @notice Conversions between 1e18-scaled prices, Q64.96 sqrt prices and ticks.
/// @dev All prices are "currency1 per currency0" in raw token units, scaled by 1e18.
library PriceMath {
    uint256 internal constant Q96 = 2 ** 96;
    uint256 internal constant Q192 = 2 ** 192;
    uint256 internal constant ONE = 1e18;
    uint256 internal constant BPS = 10_000;

    /// @notice price(currency1/currency0) * 1e18 from a pool sqrtPriceX96
    function sqrtPriceToPriceX18(uint160 sqrtPriceX96) internal pure returns (uint256) {
        uint256 p = FullMath.mulDiv(sqrtPriceX96, sqrtPriceX96, Q96); // price * 2^96
        return FullMath.mulDiv(p, ONE, Q96);
    }

    /// @notice sqrtPriceX96 from a 1e18-scaled price, clamped to the valid tick range
    function priceX18ToSqrtPrice(uint256 priceX18) internal pure returns (uint160) {
        uint256 ratioX192 = FullMath.mulDiv(priceX18, Q192, ONE);
        uint256 s = FixedPointMathLib.sqrt(ratioX192);
        if (s < TickMath.MIN_SQRT_PRICE) return TickMath.MIN_SQRT_PRICE;
        if (s >= TickMath.MAX_SQRT_PRICE) return TickMath.MAX_SQRT_PRICE - 1;
        return uint160(s);
    }

    /// @notice tick for a price, rounded down to a multiple of tickSpacing
    function priceX18ToTick(uint256 priceX18, int24 tickSpacing) internal pure returns (int24) {
        int24 t = TickMath.getTickAtSqrtPrice(priceX18ToSqrtPrice(priceX18));
        int24 compressed = t / tickSpacing;
        if (t < 0 && t % tickSpacing != 0) compressed--;
        int24 rounded = compressed * tickSpacing;
        int24 minTick = (TickMath.MIN_TICK / tickSpacing) * tickSpacing;
        if (rounded < minTick) rounded = minTick + tickSpacing;
        return rounded;
    }

    /// @notice |a - b| / b in basis points
    function deviationBps(uint256 a, uint256 b) internal pure returns (uint256) {
        uint256 diff = a > b ? a - b : b - a;
        return FullMath.mulDiv(diff, BPS, b);
    }

    /// @notice 1 / priceX18, kept in 1e18 scale
    function invert(uint256 priceX18) internal pure returns (uint256) {
        return FullMath.mulDiv(ONE, ONE, priceX18);
    }
}
