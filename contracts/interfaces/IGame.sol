// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

/**
 * @title IGame
 * @notice Interface for game contracts to implement
 */
interface IGame {
    /**
     * @notice Get the name of the game
     * @return name Game name string
     */
    function gameName() external view returns (string memory name);

    /**
     * @notice Get the house edge in basis points (100 = 1%)
     * @return edge House edge in basis points
     */
    function houseEdge() external view returns (uint256 edge);

    /**
     * @notice Check if the game is currently active/accepting bets
     * @return active Whether the game is active
     */
    function isActive() external view returns (bool active);
}
