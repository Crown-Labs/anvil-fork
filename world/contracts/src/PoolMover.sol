// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

interface IPriceOracle {
    function getAssetPrice(address asset) external view returns (uint256);
}

interface IToken {
    function decimals() external view returns (uint8);
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IUniswapV3Pool {
    function token0() external view returns (address);
    function token1() external view returns (address);
    function slot0() external view returns (uint160 sqrtPriceX96, int24, uint16, uint16, uint16, uint8, bool);
    function swap(
        address recipient,
        bool zeroForOne,
        int256 amountSpecified,
        uint160 sqrtPriceLimitX96,
        bytes calldata data
    ) external returns (int256 amount0, int256 amount1);
}

/// @notice Keeps a Uniswap v3 pool of the fork at the fork's own oracle price.
/// @dev A fork has no traders, so its Uniswap pools stay at the price of the fork block while the price board
/// moves. Each round the world account calls sync(), which trades the pool to the price Aave's oracle gives for
/// its two tokens. The tokens it pays with are balances the fork node sets for this contract; it exists on the
/// fork only.
contract PoolMover {
    address public immutable owner;
    IPriceOracle public immutable oracle;
    /// @dev The pool the running swap pays; zero outside sync().
    address private activePool;

    error NotOwner();
    error NotThePool();
    error NoPrice();

    constructor(address _owner, IPriceOracle _oracle) {
        owner = _owner;
        oracle = _oracle;
    }

    /// @notice Trade `_pool` to the oracle price of its two tokens.
    /// @return moved False when the pool was already within half a basis point of it.
    function sync(IUniswapV3Pool _pool) external returns (bool moved) {
        if (msg.sender != owner) revert NotOwner();
        uint160 target = targetSqrtPrice(_pool);
        (uint160 current,,,,,,) = _pool.slot0();
        uint256 gap = target > current ? target - current : current - target;
        // A square-root price within 0.25 bps is a price within 0.5 bps.
        if (gap * 40_000 <= current) return false;
        activePool = address(_pool);
        // More than any pool holds: the swap stops at the price limit, which is the target.
        _pool.swap(address(this), target < current, type(int128).max, target, "");
        activePool = address(0);
        return true;
    }

    /// @notice The square-root price, as Uniswap stores it, at which `_pool` trades at the oracle's prices.
    function targetSqrtPrice(IUniswapV3Pool _pool) public view returns (uint160) {
        address token0 = _pool.token0();
        address token1 = _pool.token1();
        uint256 price0 = oracle.getAssetPrice(token0);
        uint256 price1 = oracle.getAssetPrice(token1);
        if (price0 == 0 || price1 == 0) revert NoPrice();
        // Raw token1 per raw token0.
        uint256 numerator = price0 * 10 ** IToken(token1).decimals();
        uint256 denominator = price1 * 10 ** IToken(token0).decimals();
        // sqrt(ratio * 2^128) * 2^32 is sqrt(ratio) * 2^96, without a 512-bit product.
        return uint160(_sqrt((numerator << 128) / denominator) << 32);
    }

    /// @notice Uniswap v3's payment callback: pay the pool what the swap owes it.
    function uniswapV3SwapCallback(int256 _amount0, int256 _amount1, bytes calldata) external {
        if (msg.sender != activePool) revert NotThePool();
        if (_amount0 > 0) IToken(IUniswapV3Pool(msg.sender).token0()).transfer(msg.sender, uint256(_amount0));
        if (_amount1 > 0) IToken(IUniswapV3Pool(msg.sender).token1()).transfer(msg.sender, uint256(_amount1));
    }

    /// @dev Integer square root, rounded down.
    function _sqrt(uint256 x) private pure returns (uint256 y) {
        if (x == 0) return 0;
        y = x;
        uint256 z = (x >> 1) + 1;
        while (z < y) {
            y = z;
            z = (x / z + z) >> 1;
        }
    }
}
