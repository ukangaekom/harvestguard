// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @notice A verified reference value (for example NAV) for a tokenized real-world asset.
/// @dev `priceX18` is the value of 1 raw unit of the RWA token expressed in raw units of the
///      quote token, scaled by 1e18. If both tokens have 18 decimals this is simply "quote per RWA".
interface IReferenceOracle {
    function latestReference() external view returns (uint256 priceX18, uint256 updatedAt);
}
