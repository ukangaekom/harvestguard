// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @notice Minimal identity/allowlist check, compatible in spirit with ERC-3643 identity registries.
interface ICompliance {
    function isAllowed(address account) external view returns (bool);
}
