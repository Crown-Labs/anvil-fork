// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// One price board for a forked chain. A pusher writes every asset's USD price (8 decimals) in one transaction;
/// each asset gets a small feed that Aave's oracle reads as its price source.
contract PriceBoard {
    address public immutable pusher;
    uint80 public round;
    uint256 public updatedAt;
    mapping(address asset => int256) public answerOf;
    mapping(address asset => address) public feedOf;

    event PricesPushed(uint80 indexed round, uint256 updatedAt, uint256 count);
    event AnswerUpdated(address indexed asset, int256 answer, uint80 indexed round);

    constructor(address _pusher) {
        pusher = _pusher;
    }

    function createFeeds(address[] calldata _assets) external returns (address[] memory feeds) {
        require(msg.sender == pusher, "pusher");
        feeds = new address[](_assets.length);
        for (uint256 i; i < _assets.length; ++i) {
            if (feedOf[_assets[i]] == address(0)) feedOf[_assets[i]] = address(new SimFeed(this, _assets[i]));
            feeds[i] = feedOf[_assets[i]];
        }
    }

    function push(address[] calldata _assets, int256[] calldata _answers) external {
        require(msg.sender == pusher, "pusher");
        require(_assets.length == _answers.length, "length");
        uint80 r = ++round;
        updatedAt = block.timestamp;
        for (uint256 i; i < _assets.length; ++i) {
            require(_answers[i] > 0, "answer");
            answerOf[_assets[i]] = _answers[i];
            emit AnswerUpdated(_assets[i], _answers[i], r);
        }
        emit PricesPushed(r, block.timestamp, _assets.length);
    }
}

/// The Chainlink-style face of one asset on the board.
contract SimFeed {
    PriceBoard public immutable board;
    address public immutable asset;

    constructor(PriceBoard _board, address _asset) {
        board = _board;
        asset = _asset;
    }

    function decimals() external pure returns (uint8) {
        return 8;
    }

    function description() external pure returns (string memory) {
        return "Simulated USD price";
    }

    function latestAnswer() external view returns (int256) {
        return board.answerOf(asset);
    }

    function latestTimestamp() external view returns (uint256) {
        return board.updatedAt();
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        uint80 r = board.round();
        uint256 t = board.updatedAt();
        return (r, board.answerOf(asset), t, t, r);
    }
}
