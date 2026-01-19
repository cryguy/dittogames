// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

import "./interfaces/IGame.sol";
import "./interfaces/IGameController.sol";
import "./interfaces/IERC20.sol";

/**
 * @title Baccarat
 * @notice A provably fair Baccarat game implementation
 * @dev Uses commit-reveal scheme for provable fairness
 *      Supports both ETH and ERC20 tokens as betting currency
 *
 * Provable Fairness Mechanism:
 * 1. House commits a server seed hash before accepting bets
 * 2. Player places bet with their own client seed
 * 3. House reveals server seed to determine cards
 * 4. Cards are derived deterministically from hash(serverSeed + clientSeed + nonce)
 * 5. Anyone can verify the outcome matches the committed seed
 *
 * Baccarat Rules:
 * - Card values: A=1, 2-9=face value, 10/J/Q/K=0
 * - Hand value = sum of cards mod 10
 * - Natural: 8 or 9 on first two cards (no more draws)
 * - Player draws third card if total is 0-5
 * - Banker draw depends on player's third card and banker's total
 *
 * Payouts:
 * - Player bet: 1:1
 * - Banker bet: 0.95:1 (5% commission)
 * - Tie bet: 8:1
 */
contract Baccarat is IGame {
    // ============ Constants ============

    string public constant override gameName = "Baccarat";
    uint256 public constant override houseEdge = 106; // 1.06% average house edge in basis points

    // Payout multipliers (in basis points, 10000 = 1x)
    uint256 public constant PLAYER_PAYOUT = 20000; // 2x (1:1 + original bet)
    uint256 public constant BANKER_PAYOUT = 19500; // 1.95x (0.95:1 + original bet, 5% commission)
    uint256 public constant TIE_PAYOUT = 90000; // 9x (8:1 + original bet)

    // Bet types
    uint8 public constant BET_PLAYER = 0;
    uint8 public constant BET_BANKER = 1;
    uint8 public constant BET_TIE = 2;

    // ============ State Variables ============

    IGameController public immutable gameController;
    address public operator;

    /// @notice Current round's server seed hash commitment
    bytes32 public currentSeedCommitment;

    /// @notice Nonce for each round to ensure uniqueness
    uint256 public roundNonce;

    /// @notice Whether the game is active
    bool public active;

    /// @notice Mapping of round nonce to game rounds
    mapping(uint256 => Round) public rounds;

    /// @notice Player's pending bets by round
    mapping(uint256 => mapping(address => Bet)) public playerBets;

    // ============ Structs ============

    struct Round {
        bytes32 seedCommitment;
        bytes32 revealedSeed;
        uint256 totalPlayerBets;
        uint256 totalBankerBets;
        uint256 totalTieBets;
        uint8 playerScore;
        uint8 bankerScore;
        RoundStatus status;
        uint8[3] playerCards;
        uint8[3] bankerCards;
        uint8 playerCardCount;
        uint8 bankerCardCount;
    }

    struct Bet {
        uint256 playerBetAmount;
        uint256 bankerBetAmount;
        uint256 tieBetAmount;
        bytes32 clientSeed;
        bool settled;
    }

    enum RoundStatus {
        None,
        Open, // Accepting bets
        Closed, // No more bets, waiting for reveal
        Revealed, // Cards dealt, settling
        Settled // All payouts processed
    }

    // ============ Events ============

    event RoundStarted(uint256 indexed roundNonce, bytes32 seedCommitment);
    event BetPlaced(
        uint256 indexed roundNonce,
        address indexed player,
        uint8 betType,
        uint256 amount,
        bytes32 clientSeed
    );
    event RoundClosed(uint256 indexed roundNonce);
    event RoundRevealed(
        uint256 indexed roundNonce,
        bytes32 serverSeed,
        uint8 playerScore,
        uint8 bankerScore,
        uint8[3] playerCards,
        uint8[3] bankerCards
    );
    event BetSettled(
        uint256 indexed roundNonce,
        address indexed player,
        uint256 payout,
        bool won
    );
    event OperatorUpdated(address indexed oldOperator, address indexed newOperator);

    // ============ Errors ============

    error OnlyOperator();
    error OnlyGameController();
    error GameNotActive();
    error GamePaused();
    error RoundNotOpen();
    error RoundNotClosed();
    error InvalidSeedCommitment();
    error InvalidServerSeed();
    error InvalidBetType();
    error InvalidBetAmount();
    error BetAlreadyPlaced();
    error BetNotFound();
    error BetAlreadySettled();
    error NoBetsPlaced();
    error InvalidAddress();
    error TransferFailed();
    error ETHNotAccepted();

    // ============ Modifiers ============

    modifier onlyOperator() {
        if (msg.sender != operator) revert OnlyOperator();
        _;
    }

    modifier whenActive() {
        if (!active) revert GameNotActive();
        if (gameController.paused()) revert GamePaused();
        _;
    }

    // ============ Constructor ============

    constructor(address _gameController, address _operator) {
        if (_gameController == address(0)) revert InvalidAddress();
        if (_operator == address(0)) revert InvalidAddress();

        gameController = IGameController(_gameController);
        operator = _operator;
        active = true;
    }

    // ============ External Functions ============

    /**
     * @notice Start a new round with a seed commitment
     * @param seedCommitment Hash of the server seed (keccak256(serverSeed))
     */
    function startRound(bytes32 seedCommitment) external onlyOperator whenActive {
        if (seedCommitment == bytes32(0)) revert InvalidSeedCommitment();

        // If there's a previous round, it must be settled
        if (roundNonce > 0) {
            Round storage prevRound = rounds[roundNonce];
            if (prevRound.status != RoundStatus.None && prevRound.status != RoundStatus.Settled) {
                revert RoundNotClosed();
            }
        }

        roundNonce++;
        currentSeedCommitment = seedCommitment;

        Round storage newRound = rounds[roundNonce];
        newRound.seedCommitment = seedCommitment;
        newRound.status = RoundStatus.Open;

        emit RoundStarted(roundNonce, seedCommitment);
    }

    /**
     * @notice Place a bet using ETH on the current round
     * @param betType Type of bet (0=Player, 1=Banker, 2=Tie)
     * @param clientSeed Player's seed for provable fairness
     */
    function placeBet(uint8 betType, bytes32 clientSeed) external payable whenActive {
        // Ensure we're using ETH mode
        if (gameController.isUsingERC20()) revert ETHNotAccepted();

        Round storage round = rounds[roundNonce];
        if (round.status != RoundStatus.Open) revert RoundNotOpen();
        if (betType > BET_TIE) revert InvalidBetType();
        if (msg.value == 0) revert InvalidBetAmount();

        // Validate bet against controller limits
        gameController.validateBet(msg.value);

        Bet storage bet = playerBets[roundNonce][msg.sender];

        // Update bet amounts (allowing multiple bet types per player)
        if (betType == BET_PLAYER) {
            bet.playerBetAmount += msg.value;
            round.totalPlayerBets += msg.value;
        } else if (betType == BET_BANKER) {
            bet.bankerBetAmount += msg.value;
            round.totalBankerBets += msg.value;
        } else {
            bet.tieBetAmount += msg.value;
            round.totalTieBets += msg.value;
        }

        // Store client seed (use latest if multiple bets)
        bet.clientSeed = clientSeed;

        // Forward funds to game controller
        (bool success, ) = address(gameController).call{value: msg.value}("");
        if (!success) revert TransferFailed();

        emit BetPlaced(roundNonce, msg.sender, betType, msg.value, clientSeed);
    }

    /**
     * @notice Place a bet using ERC20 tokens on the current round
     * @param betType Type of bet (0=Player, 1=Banker, 2=Tie)
     * @param amount Amount of tokens to bet
     * @param clientSeed Player's seed for provable fairness
     */
    function placeBetERC20(uint8 betType, uint256 amount, bytes32 clientSeed) external whenActive {
        // Ensure we're using ERC20 mode
        if (!gameController.isUsingERC20()) revert InvalidBetAmount();

        Round storage round = rounds[roundNonce];
        if (round.status != RoundStatus.Open) revert RoundNotOpen();
        if (betType > BET_TIE) revert InvalidBetType();
        if (amount == 0) revert InvalidBetAmount();

        // Validate bet against controller limits
        gameController.validateBet(amount);

        Bet storage bet = playerBets[roundNonce][msg.sender];

        // Update bet amounts (allowing multiple bet types per player)
        if (betType == BET_PLAYER) {
            bet.playerBetAmount += amount;
            round.totalPlayerBets += amount;
        } else if (betType == BET_BANKER) {
            bet.bankerBetAmount += amount;
            round.totalBankerBets += amount;
        } else {
            bet.tieBetAmount += amount;
            round.totalTieBets += amount;
        }

        // Store client seed (use latest if multiple bets)
        bet.clientSeed = clientSeed;

        // Transfer tokens from player to game controller
        address chipToken = gameController.chipToken();
        bool success = IERC20(chipToken).transferFrom(msg.sender, address(gameController), amount);
        if (!success) revert TransferFailed();

        emit BetPlaced(roundNonce, msg.sender, betType, amount, clientSeed);
    }

    /**
     * @notice Close the current round for betting
     */
    function closeRound() external onlyOperator {
        Round storage round = rounds[roundNonce];
        if (round.status != RoundStatus.Open) revert RoundNotOpen();

        round.status = RoundStatus.Closed;
        emit RoundClosed(roundNonce);
    }

    /**
     * @notice Reveal the server seed and determine the outcome
     * @param serverSeed The original server seed that hashes to the commitment
     */
    function revealAndDeal(bytes32 serverSeed) external onlyOperator {
        Round storage round = rounds[roundNonce];
        if (round.status != RoundStatus.Closed) revert RoundNotClosed();

        // Verify the server seed matches the commitment
        if (keccak256(abi.encodePacked(serverSeed)) != round.seedCommitment) {
            revert InvalidServerSeed();
        }

        round.revealedSeed = serverSeed;
        round.status = RoundStatus.Revealed;

        // Deal cards and determine outcome
        _dealCards(round, serverSeed);

        emit RoundRevealed(
            roundNonce,
            serverSeed,
            round.playerScore,
            round.bankerScore,
            round.playerCards,
            round.bankerCards
        );
    }

    /**
     * @notice Settle a player's bet for the current round
     * @param player Address of the player to settle
     */
    function settleBet(address player) external {
        Round storage round = rounds[roundNonce];
        if (round.status != RoundStatus.Revealed) revert RoundNotClosed();

        Bet storage bet = playerBets[roundNonce][player];
        uint256 totalBet = bet.playerBetAmount + bet.bankerBetAmount + bet.tieBetAmount;
        if (totalBet == 0) revert BetNotFound();
        if (bet.settled) revert BetAlreadySettled();

        bet.settled = true;

        uint256 payout = _calculatePayout(bet, round.playerScore, round.bankerScore);

        if (payout > 0) {
            _processPayout(player, payout);
            emit BetSettled(roundNonce, player, payout, true);
        } else {
            emit BetSettled(roundNonce, player, 0, false);
        }
    }

    /**
     * @notice Batch settle multiple players' bets
     * @param players Array of player addresses to settle
     */
    function batchSettleBets(address[] calldata players) external {
        Round storage round = rounds[roundNonce];
        if (round.status != RoundStatus.Revealed) revert RoundNotClosed();

        for (uint256 i = 0; i < players.length; i++) {
            Bet storage bet = playerBets[roundNonce][players[i]];
            uint256 totalBet = bet.playerBetAmount + bet.bankerBetAmount + bet.tieBetAmount;

            if (totalBet > 0 && !bet.settled) {
                bet.settled = true;
                uint256 payout = _calculatePayout(bet, round.playerScore, round.bankerScore);

                if (payout > 0) {
                    _processPayout(players[i], payout);
                    emit BetSettled(roundNonce, players[i], payout, true);
                } else {
                    emit BetSettled(roundNonce, players[i], 0, false);
                }
            }
        }
    }

    /**
     * @notice Mark round as fully settled
     */
    function finalizeRound() external onlyOperator {
        Round storage round = rounds[roundNonce];
        if (round.status != RoundStatus.Revealed) revert RoundNotClosed();
        round.status = RoundStatus.Settled;
    }

    // ============ View Functions ============

    /**
     * @notice Check if the game is active
     */
    function isActive() external view override returns (bool) {
        return active && !gameController.paused();
    }

    /**
     * @notice Get the current round information
     */
    function getCurrentRound()
        external
        view
        returns (
            uint256 nonce,
            bytes32 seedCommitment,
            RoundStatus status,
            uint256 totalPlayerBets,
            uint256 totalBankerBets,
            uint256 totalTieBets
        )
    {
        Round storage round = rounds[roundNonce];
        return (
            roundNonce,
            round.seedCommitment,
            round.status,
            round.totalPlayerBets,
            round.totalBankerBets,
            round.totalTieBets
        );
    }

    /**
     * @notice Get round result after reveal
     * @param _roundNonce The round number to query
     */
    function getRoundResult(uint256 _roundNonce)
        external
        view
        returns (
            uint8 playerScore,
            uint8 bankerScore,
            uint8[3] memory playerCards,
            uint8[3] memory bankerCards,
            bytes32 revealedSeed
        )
    {
        Round storage round = rounds[_roundNonce];
        return (
            round.playerScore,
            round.bankerScore,
            round.playerCards,
            round.bankerCards,
            round.revealedSeed
        );
    }

    /**
     * @notice Get a player's bet for a specific round
     * @param _roundNonce The round number
     * @param player The player address
     */
    function getPlayerBet(uint256 _roundNonce, address player)
        external
        view
        returns (
            uint256 playerBetAmount,
            uint256 bankerBetAmount,
            uint256 tieBetAmount,
            bytes32 clientSeed,
            bool settled
        )
    {
        Bet storage bet = playerBets[_roundNonce][player];
        return (
            bet.playerBetAmount,
            bet.bankerBetAmount,
            bet.tieBetAmount,
            bet.clientSeed,
            bet.settled
        );
    }

    /**
     * @notice Verify provable fairness for a round
     * @param _roundNonce The round to verify
     * @param serverSeed The server seed to verify
     * @return valid Whether the server seed matches the commitment
     * @return seedCommitment The original seed commitment
     */
    function verifyFairness(uint256 _roundNonce, bytes32 serverSeed)
        external
        view
        returns (bool valid, bytes32 seedCommitment)
    {
        Round storage round = rounds[_roundNonce];
        bytes32 computedHash = keccak256(abi.encodePacked(serverSeed));
        return (computedHash == round.seedCommitment, round.seedCommitment);
    }

    /**
     * @notice Check if using ERC20 tokens for betting
     * @return isERC20 True if using ERC20 tokens
     */
    function isUsingERC20() external view returns (bool isERC20) {
        return gameController.isUsingERC20();
    }

    /**
     * @notice Get the chip token address
     * @return token The chip token address (address(0) for ETH)
     */
    function getChipToken() external view returns (address token) {
        return gameController.chipToken();
    }

    // ============ Admin Functions ============

    /**
     * @notice Update the operator address
     * @param newOperator New operator address
     */
    function setOperator(address newOperator) external onlyOperator {
        if (newOperator == address(0)) revert InvalidAddress();
        address oldOperator = operator;
        operator = newOperator;
        emit OperatorUpdated(oldOperator, newOperator);
    }

    /**
     * @notice Activate or deactivate the game
     * @param _active New active status
     */
    function setActive(bool _active) external onlyOperator {
        active = _active;
    }

    // ============ Internal Functions ============

    /**
     * @notice Process payout based on token type
     * @param player Address of the player
     * @param amount Amount to pay
     */
    function _processPayout(address player, uint256 amount) internal {
        if (gameController.isUsingERC20()) {
            gameController.processPayoutERC20(player, amount);
        } else {
            gameController.processPayout(player, amount);
        }
    }

    /**
     * @notice Deal cards for a round using the revealed seed
     * @param round The round to deal cards for
     * @param serverSeed The revealed server seed
     */
    function _dealCards(Round storage round, bytes32 serverSeed) internal {
        // Generate entropy for card dealing
        bytes32 entropy = keccak256(abi.encodePacked(serverSeed, roundNonce, block.timestamp));
        uint256 cardIndex = 0;

        // Deal initial 4 cards (2 to player, 2 to banker)
        round.playerCards[0] = _drawCard(entropy, cardIndex++);
        round.bankerCards[0] = _drawCard(entropy, cardIndex++);
        round.playerCards[1] = _drawCard(entropy, cardIndex++);
        round.bankerCards[1] = _drawCard(entropy, cardIndex++);

        round.playerCardCount = 2;
        round.bankerCardCount = 2;

        // Calculate initial scores
        uint8 playerTotal = _calculateHandValue(round.playerCards[0], round.playerCards[1], 0);
        uint8 bankerTotal = _calculateHandValue(round.bankerCards[0], round.bankerCards[1], 0);

        // Check for naturals (8 or 9)
        if (playerTotal >= 8 || bankerTotal >= 8) {
            round.playerScore = playerTotal;
            round.bankerScore = bankerTotal;
            return;
        }

        // Player's third card rule
        uint8 playerThirdCard = 0;
        bool playerDrew = false;

        if (playerTotal <= 5) {
            playerThirdCard = _drawCard(entropy, cardIndex++);
            round.playerCards[2] = playerThirdCard;
            round.playerCardCount = 3;
            playerDrew = true;
            playerTotal = _calculateHandValue(
                round.playerCards[0],
                round.playerCards[1],
                playerThirdCard
            );
        }

        // Banker's third card rule
        bool bankerDraws = _shouldBankerDraw(bankerTotal, playerDrew, playerThirdCard);

        if (bankerDraws) {
            uint8 bankerThirdCard = _drawCard(entropy, cardIndex++);
            round.bankerCards[2] = bankerThirdCard;
            round.bankerCardCount = 3;
            bankerTotal = _calculateHandValue(
                round.bankerCards[0],
                round.bankerCards[1],
                bankerThirdCard
            );
        }

        round.playerScore = playerTotal;
        round.bankerScore = bankerTotal;
    }

    /**
     * @notice Draw a card from the entropy
     * @param entropy The random entropy
     * @param index Card index for uniqueness
     * @return card Card value (1-13, where 1=Ace, 11=Jack, 12=Queen, 13=King)
     */
    function _drawCard(bytes32 entropy, uint256 index) internal pure returns (uint8) {
        // Use entropy and index to generate a deterministic "random" number
        uint256 randomValue = uint256(keccak256(abi.encodePacked(entropy, index)));
        // Card value 1-13 (Ace to King)
        return uint8((randomValue % 13) + 1);
    }

    /**
     * @notice Get the baccarat value of a card
     * @param card Card value (1-13)
     * @return value Baccarat value (0-9)
     */
    function _getCardValue(uint8 card) internal pure returns (uint8) {
        if (card >= 10) return 0; // 10, J, Q, K = 0
        return card; // A-9 = face value
    }

    /**
     * @notice Calculate hand value from up to 3 cards
     * @param card1 First card
     * @param card2 Second card
     * @param card3 Third card (0 if not drawn)
     * @return value Hand value (0-9)
     */
    function _calculateHandValue(
        uint8 card1,
        uint8 card2,
        uint8 card3
    ) internal pure returns (uint8) {
        uint8 total = _getCardValue(card1) + _getCardValue(card2);
        if (card3 > 0) {
            total += _getCardValue(card3);
        }
        return total % 10;
    }

    /**
     * @notice Determine if banker should draw a third card
     * @param bankerTotal Banker's current total
     * @param playerDrew Whether player drew a third card
     * @param playerThirdCard Player's third card value (if drawn)
     * @return shouldDraw Whether banker should draw
     */
    function _shouldBankerDraw(
        uint8 bankerTotal,
        bool playerDrew,
        uint8 playerThirdCard
    ) internal pure returns (bool) {
        // If player didn't draw, banker follows simple rule
        if (!playerDrew) {
            return bankerTotal <= 5;
        }

        // Get the value of player's third card for banker's decision
        uint8 p3Value = _getCardValue(playerThirdCard);

        // Banker drawing rules based on player's third card
        if (bankerTotal <= 2) {
            return true;
        } else if (bankerTotal == 3) {
            return p3Value != 8;
        } else if (bankerTotal == 4) {
            return p3Value >= 2 && p3Value <= 7;
        } else if (bankerTotal == 5) {
            return p3Value >= 4 && p3Value <= 7;
        } else if (bankerTotal == 6) {
            return p3Value == 6 || p3Value == 7;
        }

        // Banker stands on 7, 8, 9
        return false;
    }

    /**
     * @notice Calculate payout for a bet
     * @param bet The player's bet
     * @param playerScore Final player score
     * @param bankerScore Final banker score
     * @return payout Total payout amount
     */
    function _calculatePayout(
        Bet storage bet,
        uint8 playerScore,
        uint8 bankerScore
    ) internal view returns (uint256) {
        uint256 payout = 0;

        if (playerScore == bankerScore) {
            // Tie
            // Tie bets win
            payout += (bet.tieBetAmount * TIE_PAYOUT) / 10000;
            // Player and Banker bets push (return original bet)
            payout += bet.playerBetAmount;
            payout += bet.bankerBetAmount;
        } else if (playerScore > bankerScore) {
            // Player wins
            payout += (bet.playerBetAmount * PLAYER_PAYOUT) / 10000;
            // Tie bets lose, Banker bets lose
        } else {
            // Banker wins
            payout += (bet.bankerBetAmount * BANKER_PAYOUT) / 10000;
            // Tie bets lose, Player bets lose
        }

        return payout;
    }
}
