// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

import "./interfaces/IGame.sol";
import "./interfaces/IERC20.sol";

/**
 * @title GameController
 * @notice Central controller for managing casino games, bankroll, and house operations
 * @dev Handles game registration, bankroll management, and administrative functions
 *      Supports both native ETH and ERC20 tokens as betting currency
 */
contract GameController {
    // ============ State Variables ============

    address public owner;
    address public pendingOwner;

    /// @notice The ERC20 token used as chips (address(0) for native ETH)
    address public chipToken;

    /// @notice Mapping of registered game contracts
    mapping(address => bool) public registeredGames;

    /// @notice List of all registered game addresses
    address[] public gameList;

    /// @notice Whether the controller is paused
    bool public paused;

    /// @notice Maximum bet as a percentage of bankroll (in basis points, 100 = 1%)
    uint256 public maxBetBasisPoints;

    /// @notice Minimum bet amount
    uint256 public minBetAmount;

    // ============ Events ============

    event GameRegistered(address indexed game, string name);
    event GameUnregistered(address indexed game);
    event BankrollDeposited(address indexed depositor, uint256 amount, address token);
    event BankrollWithdrawn(address indexed recipient, uint256 amount, address token);
    event GamePayout(address indexed game, address indexed player, uint256 amount, address token);
    event OwnershipTransferInitiated(address indexed currentOwner, address indexed pendingOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event Paused(address indexed by);
    event Unpaused(address indexed by);
    event MaxBetUpdated(uint256 newMaxBetBasisPoints);
    event MinBetUpdated(uint256 newMinBetAmount);
    event ChipTokenUpdated(address indexed oldToken, address indexed newToken);

    // ============ Errors ============

    error OnlyOwner();
    error OnlyPendingOwner();
    error OnlyRegisteredGame();
    error GameAlreadyRegistered();
    error GameNotRegistered();
    error ContractPaused();
    error InsufficientBankroll();
    error InvalidAddress();
    error InvalidAmount();
    error TransferFailed();
    error BetTooLow();
    error BetTooHigh();
    error UseERC20Functions();
    error UseETHFunctions();

    // ============ Modifiers ============

    modifier onlyOwner() {
        if (msg.sender != owner) revert OnlyOwner();
        _;
    }

    modifier onlyRegisteredGame() {
        if (!registeredGames[msg.sender]) revert OnlyRegisteredGame();
        _;
    }

    modifier whenNotPaused() {
        if (paused) revert ContractPaused();
        _;
    }

    // ============ Constructor ============

    /**
     * @notice Initialize the GameController
     * @param _chipToken ERC20 token to use as chips (address(0) for native ETH)
     */
    constructor(address _chipToken) {
        owner = msg.sender;
        chipToken = _chipToken;
        maxBetBasisPoints = 100; // 1% of bankroll
        minBetAmount = _chipToken == address(0) ? 0.001 ether : 1e18; // 1 token or 0.001 ETH
    }

    // ============ External Functions ============

    /**
     * @notice Check if using ERC20 tokens
     * @return isERC20 True if using ERC20 tokens
     */
    function isUsingERC20() external view returns (bool isERC20) {
        return chipToken != address(0);
    }

    /**
     * @notice Register a new game contract
     * @param game Address of the game contract
     */
    function registerGame(address game) external onlyOwner {
        if (game == address(0)) revert InvalidAddress();
        if (registeredGames[game]) revert GameAlreadyRegistered();

        registeredGames[game] = true;
        gameList.push(game);

        string memory gameName = IGame(game).gameName();
        emit GameRegistered(game, gameName);
    }

    /**
     * @notice Unregister a game contract
     * @param game Address of the game contract to remove
     */
    function unregisterGame(address game) external onlyOwner {
        if (!registeredGames[game]) revert GameNotRegistered();

        registeredGames[game] = false;

        // Remove from gameList array
        for (uint256 i = 0; i < gameList.length; i++) {
            if (gameList[i] == game) {
                gameList[i] = gameList[gameList.length - 1];
                gameList.pop();
                break;
            }
        }

        emit GameUnregistered(game);
    }

    /**
     * @notice Deposit ETH to the bankroll (only when chipToken is address(0))
     */
    function depositBankroll() external payable onlyOwner {
        if (chipToken != address(0)) revert UseERC20Functions();
        if (msg.value == 0) revert InvalidAmount();
        emit BankrollDeposited(msg.sender, msg.value, address(0));
    }

    /**
     * @notice Deposit ERC20 tokens to the bankroll
     * @param amount Amount of tokens to deposit
     */
    function depositBankrollERC20(uint256 amount) external onlyOwner {
        if (chipToken == address(0)) revert UseETHFunctions();
        if (amount == 0) revert InvalidAmount();

        bool success = IERC20(chipToken).transferFrom(msg.sender, address(this), amount);
        if (!success) revert TransferFailed();

        emit BankrollDeposited(msg.sender, amount, chipToken);
    }

    /**
     * @notice Withdraw ETH from the bankroll
     * @param amount Amount to withdraw in wei
     */
    function withdrawBankroll(uint256 amount) external onlyOwner {
        if (chipToken != address(0)) revert UseERC20Functions();
        if (amount == 0) revert InvalidAmount();
        if (amount > address(this).balance) revert InsufficientBankroll();

        (bool success, ) = owner.call{value: amount}("");
        if (!success) revert TransferFailed();

        emit BankrollWithdrawn(owner, amount, address(0));
    }

    /**
     * @notice Withdraw ERC20 tokens from the bankroll
     * @param amount Amount of tokens to withdraw
     */
    function withdrawBankrollERC20(uint256 amount) external onlyOwner {
        if (chipToken == address(0)) revert UseETHFunctions();
        if (amount == 0) revert InvalidAmount();

        uint256 balance = IERC20(chipToken).balanceOf(address(this));
        if (amount > balance) revert InsufficientBankroll();

        bool success = IERC20(chipToken).transfer(owner, amount);
        if (!success) revert TransferFailed();

        emit BankrollWithdrawn(owner, amount, chipToken);
    }

    /**
     * @notice Process an ETH payout from a game to a player
     * @param player Address of the player to pay
     * @param amount Amount to pay in wei
     */
    function processPayout(address player, uint256 amount) external onlyRegisteredGame whenNotPaused {
        if (chipToken != address(0)) revert UseERC20Functions();
        if (player == address(0)) revert InvalidAddress();
        if (amount == 0) revert InvalidAmount();
        if (amount > address(this).balance) revert InsufficientBankroll();

        (bool success, ) = player.call{value: amount}("");
        if (!success) revert TransferFailed();

        emit GamePayout(msg.sender, player, amount, address(0));
    }

    /**
     * @notice Process an ERC20 payout from a game to a player
     * @param player Address of the player to pay
     * @param amount Amount of tokens to pay
     */
    function processPayoutERC20(address player, uint256 amount) external onlyRegisteredGame whenNotPaused {
        if (chipToken == address(0)) revert UseETHFunctions();
        if (player == address(0)) revert InvalidAddress();
        if (amount == 0) revert InvalidAmount();

        uint256 balance = IERC20(chipToken).balanceOf(address(this));
        if (amount > balance) revert InsufficientBankroll();

        bool success = IERC20(chipToken).transfer(player, amount);
        if (!success) revert TransferFailed();

        emit GamePayout(msg.sender, player, amount, chipToken);
    }

    /**
     * @notice Validate a bet amount against bankroll limits
     * @param betAmount The bet amount to validate
     * @return valid Whether the bet is valid
     */
    function validateBet(uint256 betAmount) external view returns (bool valid) {
        if (betAmount < minBetAmount) revert BetTooLow();

        uint256 bankroll = getBankroll();
        uint256 maxBet = (bankroll * maxBetBasisPoints) / 10000;
        if (betAmount > maxBet) revert BetTooHigh();

        return true;
    }

    /**
     * @notice Get the maximum allowed bet based on current bankroll
     * @return maxBet Maximum bet amount
     */
    function getMaxBet() external view returns (uint256 maxBet) {
        uint256 bankroll = getBankroll();
        return (bankroll * maxBetBasisPoints) / 10000;
    }

    /**
     * @notice Get the current bankroll balance
     * @return balance Current bankroll
     */
    function getBankroll() public view returns (uint256 balance) {
        if (chipToken == address(0)) {
            return address(this).balance;
        } else {
            return IERC20(chipToken).balanceOf(address(this));
        }
    }

    /**
     * @notice Get all registered games
     * @return games Array of registered game addresses
     */
    function getRegisteredGames() external view returns (address[] memory games) {
        return gameList;
    }

    // ============ Admin Functions ============

    /**
     * @notice Update the chip token (only when no active bankroll)
     * @param newChipToken New chip token address (address(0) for ETH)
     */
    function setChipToken(address newChipToken) external onlyOwner {
        // Safety check: ensure bankroll is empty before changing token
        if (getBankroll() > 0) revert InvalidAmount();

        address oldToken = chipToken;
        chipToken = newChipToken;

        // Update default min bet for new token type
        if (newChipToken == address(0)) {
            minBetAmount = 0.001 ether;
        } else {
            minBetAmount = 1e18;
        }

        emit ChipTokenUpdated(oldToken, newChipToken);
    }

    /**
     * @notice Update the maximum bet basis points
     * @param newMaxBetBasisPoints New max bet in basis points (100 = 1%)
     */
    function setMaxBetBasisPoints(uint256 newMaxBetBasisPoints) external onlyOwner {
        if (newMaxBetBasisPoints == 0 || newMaxBetBasisPoints > 1000) revert InvalidAmount();
        maxBetBasisPoints = newMaxBetBasisPoints;
        emit MaxBetUpdated(newMaxBetBasisPoints);
    }

    /**
     * @notice Update the minimum bet amount
     * @param newMinBetAmount New minimum bet
     */
    function setMinBetAmount(uint256 newMinBetAmount) external onlyOwner {
        if (newMinBetAmount == 0) revert InvalidAmount();
        minBetAmount = newMinBetAmount;
        emit MinBetUpdated(newMinBetAmount);
    }

    /**
     * @notice Pause all game operations
     */
    function pause() external onlyOwner {
        paused = true;
        emit Paused(msg.sender);
    }

    /**
     * @notice Unpause game operations
     */
    function unpause() external onlyOwner {
        paused = false;
        emit Unpaused(msg.sender);
    }

    /**
     * @notice Initiate ownership transfer
     * @param newOwner Address of the new owner
     */
    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert InvalidAddress();
        pendingOwner = newOwner;
        emit OwnershipTransferInitiated(owner, newOwner);
    }

    /**
     * @notice Accept ownership transfer
     */
    function acceptOwnership() external {
        if (msg.sender != pendingOwner) revert OnlyPendingOwner();

        address oldOwner = owner;
        owner = pendingOwner;
        pendingOwner = address(0);

        emit OwnershipTransferred(oldOwner, owner);
    }

    // ============ Receive Function ============

    /**
     * @notice Allow contract to receive ETH from games (only when using ETH)
     */
    receive() external payable {
        if (chipToken != address(0)) revert UseERC20Functions();
        emit BankrollDeposited(msg.sender, msg.value, address(0));
    }
}
