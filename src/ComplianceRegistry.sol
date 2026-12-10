// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {ICompliance} from "./interfaces/ICompliance.sol";

/// @title ComplianceRegistry
/// @notice Simple KYC/eligibility allowlist managed by the issuer's compliance officer.
contract ComplianceRegistry is ICompliance {
    error NotOfficer();

    event AllowedSet(address indexed account, bool allowed);
    event OfficerChanged(address indexed officer);

    address public officer;
    mapping(address => bool) public allowed;

    constructor(address _officer) {
        officer = _officer;
    }

    modifier onlyOfficer() {
        if (msg.sender != officer) revert NotOfficer();
        _;
    }

    function setAllowed(address account, bool isAllowed_) external onlyOfficer {
        allowed[account] = isAllowed_;
        emit AllowedSet(account, isAllowed_);
    }

    function setAllowedBatch(address[] calldata accounts, bool isAllowed_) external onlyOfficer {
        for (uint256 i; i < accounts.length; ++i) {
            allowed[accounts[i]] = isAllowed_;
            emit AllowedSet(accounts[i], isAllowed_);
        }
    }

    function setOfficer(address newOfficer) external onlyOfficer {
        officer = newOfficer;
        emit OfficerChanged(newOfficer);
    }

    function isAllowed(address account) external view returns (bool) {
        return allowed[account];
    }
}
