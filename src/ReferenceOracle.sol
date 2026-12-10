// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IReferenceOracle} from "./interfaces/IReferenceOracle.sol";

/// @title ReferenceOracle
/// @notice Attestor-signed reference price (NAV) feed for a tokenized real-world asset.
/// @dev In production, replace with (or wrap) a Chainlink NAV / Proof-of-Reserve feed or a
///      multi-attestor contract. Here a single attestor pushes updates.
contract ReferenceOracle is IReferenceOracle {
    error NotAttestor();
    error ZeroPrice();

    event ReferenceUpdated(uint256 priceX18, uint256 updatedAt, bytes32 attestationHash);
    event AttestorChanged(address indexed attestor);

    address public attestor;
    uint256 internal _priceX18;
    uint256 internal _updatedAt;
    /// @notice Hash of the off-chain attestation document (audit report, custodian statement).
    bytes32 public lastAttestationHash;

    constructor(address _attestor, uint256 initialPriceX18) {
        if (initialPriceX18 == 0) revert ZeroPrice();
        attestor = _attestor;
        _priceX18 = initialPriceX18;
        _updatedAt = block.timestamp;
        emit ReferenceUpdated(initialPriceX18, block.timestamp, bytes32(0));
    }

    modifier onlyAttestor() {
        if (msg.sender != attestor) revert NotAttestor();
        _;
    }

    function pushReference(uint256 priceX18, bytes32 attestationHash) external onlyAttestor {
        if (priceX18 == 0) revert ZeroPrice();
        _priceX18 = priceX18;
        _updatedAt = block.timestamp;
        lastAttestationHash = attestationHash;
        emit ReferenceUpdated(priceX18, block.timestamp, attestationHash);
    }

    function setAttestor(address newAttestor) external onlyAttestor {
        attestor = newAttestor;
        emit AttestorChanged(newAttestor);
    }

    function latestReference() external view returns (uint256 priceX18, uint256 updatedAt) {
        return (_priceX18, _updatedAt);
    }
}
