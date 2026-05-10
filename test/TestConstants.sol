// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

/// @dev Values shared across tests; aligned with typical `Minority` configuration.
library TestConstants {
    uint256 internal constant MAX_BPS = 10_000; // Max Basis Points
    uint256 internal constant PLATFORM_FEE_BPS = 300;
    uint8 internal constant WINNER_VOID = 99;
}
