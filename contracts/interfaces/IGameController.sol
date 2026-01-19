// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

/**
 * @title IGameController
 * @notice Interface for the GameController contract
 */
interface IGameController {
    /**
     * @notice Process an ETH payout from a game to a player
     * @param player Address of the player to pay
     * @param amount Amount to pay in wei
     */
    function processPayout(address player, uint256 amount) external;

    /**
     * @notice Process an ERC20 payout from a game to a player
     * @param player Address of the player to pay
     * @param amount Amount of tokens to pay
     */
    function processPayoutERC20(address player, uint256 amount) external;

    /**
     * @notice Validate a bet amount against bankroll limits
     * @param betAmount The bet amount to validate
     * @return valid Whether the bet is valid
     */
    function validateBet(uint256 betAmount) external view returns (bool valid);

    /**
     * @notice Get the maximum allowed bet based on current bankroll
     * @return maxBet Maximum bet amount
     */
    function getMaxBet() external view returns (uint256 maxBet);

    /**
     * @notice Get the minimum bet amount
     * @return minBet Minimum bet amount
     */
    function minBetAmount() external view returns (uint256 minBet);

    /**
     * @notice Check if the controller is paused
     * @return isPaused Whether the controller is paused
     */
    function paused() external view returns (bool isPaused);

    /**
     * @notice Get the chip token address (address(0) for ETH)
     * @return token The chip token address
     */
    function chipToken() external view returns (address token);

    /**
     * @notice Check if using ERC20 tokens
     * @return isERC20 True if using ERC20 tokens
     */
    function isUsingERC20() external view returns (bool isERC20);
}
