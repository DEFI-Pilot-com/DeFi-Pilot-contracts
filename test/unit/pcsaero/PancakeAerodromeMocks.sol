// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

// Pancake periphery PoolAddress.POOL_INIT_CODE_HASH (pancake-v3-contracts, v3-periphery/libraries/PoolAddress.sol).
bytes32 constant PANCAKE_POOL_INIT_CODE_HASH = 0x6ce8eb472fa82df5469c6ab6d485f17c3ad13c8cd7af59b3d4a8026c5ce0f7e2;
uint256 constant Q128 = 1 << 128;

/// @notice Position manager of Pancake V3: positions() with the fee tier in the fifth word, ownerOf reverting for a
///         token that does not exist, deployer() used to derive pool addresses.
contract MockPancakeNpm {
    struct Position {
        address token0;
        address token1;
        uint24 fee;
        int24 tickLower;
        int24 tickUpper;
        uint128 liquidity;
        uint256 feeGrowthInside0LastX128;
        uint256 feeGrowthInside1LastX128;
        uint128 tokensOwed0;
        uint128 tokensOwed1;
    }

    address public immutable deployer;
    mapping(uint256 => Position) internal _positions;
    mapping(uint256 => address) internal _owners;

    constructor(address poolDeployer) {
        deployer = poolDeployer;
    }

    function setPosition(uint256 tokenId, Position memory position, address owner) external {
        _positions[tokenId] = position;
        _owners[tokenId] = owner;
    }

    function setOwner(uint256 tokenId, address owner) external {
        _owners[tokenId] = owner;
    }

    function setLiquidityAndOwed(uint256 tokenId, uint128 liquidity, uint128 owed0, uint128 owed1) external {
        _positions[tokenId].liquidity = liquidity;
        _positions[tokenId].tokensOwed0 = owed0;
        _positions[tokenId].tokensOwed1 = owed1;
    }

    function burn(uint256 tokenId) external {
        delete _positions[tokenId];
        delete _owners[tokenId];
    }

    function ownerOf(uint256 tokenId) external view returns (address owner) {
        owner = _owners[tokenId];
        require(owner != address(0), "ERC721: invalid token ID");
    }

    function positions(uint256 tokenId)
        external
        view
        returns (uint96, address, address, address, uint24, int24, int24, uint128, uint256, uint256, uint128, uint128)
    {
        Position memory p = _positions[tokenId];
        require(p.token0 != address(0), "Invalid token ID");
        return (
            0,
            address(0),
            p.token0,
            p.token1,
            p.fee,
            p.tickLower,
            p.tickUpper,
            p.liquidity,
            p.feeGrowthInside0LastX128,
            p.feeGrowthInside1LastX128,
            p.tokensOwed0,
            p.tokensOwed1
        );
    }
}

/// @notice Pancake V3 pool state read by the reader: slot0 with the uint32 feeProtocol, the LM pool, global fee growth
///         and per-tick fee growth outside. Has no constructor so it works when etched at the CREATE2 address.
contract MockPancakePool {
    uint160 internal sqrtPriceX96;
    int24 internal tick;
    address public lmPool;
    uint256 public feeGrowthGlobal0X128;
    uint256 public feeGrowthGlobal1X128;
    mapping(int24 => uint256[2]) internal feeGrowthOutside;

    function setTick(int24 newTick, uint160 newSqrtPriceX96) external {
        tick = newTick;
        sqrtPriceX96 = newSqrtPriceX96;
    }

    function setLmPool(address newLmPool) external {
        lmPool = newLmPool;
    }

    function setFeeGrowthGlobal(uint256 growth0, uint256 growth1) external {
        feeGrowthGlobal0X128 = growth0;
        feeGrowthGlobal1X128 = growth1;
    }

    function setFeeGrowthOutside(int24 atTick, uint256 growth0, uint256 growth1) external {
        feeGrowthOutside[atTick] = [growth0, growth1];
    }

    function slot0() external view returns (uint160, int24, uint16, uint16, uint16, uint32, bool) {
        return (sqrtPriceX96, tick, 0, 1, 1, 209718400, true);
    }

    function ticks(int24 atTick)
        external
        view
        returns (uint128, int128, uint256, uint256, int56, uint160, uint32, bool)
    {
        return (1, 0, feeGrowthOutside[atTick][0], feeGrowthOutside[atTick][1], 0, 0, 0, true);
    }
}

/// @notice PancakeV3LmPool v1 (pancake-v3-contracts, v3-lm-pool): reward growth per unit of LM liquidity, inside a
///         range as LmTick.getRewardGrowthInside, accumulateReward as in the pool. The global growth wraps as in 0.7.6.
contract MockPancakeLmPool {
    uint256 internal constant REWARD_PRECISION = 1e12;

    MockPancakePool public immutable pool;
    MockMasterChefV3 public immutable masterChef;
    uint256 public rewardGrowthGlobalX128;
    uint128 public lmLiquidity;
    uint32 public lastRewardTimestamp;
    mapping(int24 => uint256) public rewardGrowthOutsideX128;

    constructor(MockPancakePool v3Pool, MockMasterChefV3 chef) {
        pool = v3Pool;
        masterChef = chef;
        lastRewardTimestamp = uint32(block.timestamp);
    }

    function setState(uint256 growthGlobal, uint128 liquidity, uint32 lastTimestamp) external {
        rewardGrowthGlobalX128 = growthGlobal;
        lmLiquidity = liquidity;
        lastRewardTimestamp = lastTimestamp;
    }

    function setRewardGrowthOutside(int24 atTick, uint256 growth) external {
        rewardGrowthOutsideX128[atTick] = growth;
    }

    function accumulateReward(uint32 currTimestamp) external {
        if (currTimestamp <= lastRewardTimestamp) return;
        if (lmLiquidity != 0) {
            (uint256 rewardPerSecond, uint256 endTime) = masterChef.getLatestPeriodInfo(address(pool));
            uint32 endTimestamp = uint32(endTime);
            uint32 duration;
            if (endTimestamp > currTimestamp) duration = currTimestamp - lastRewardTimestamp;
            else if (endTimestamp > lastRewardTimestamp) duration = endTimestamp - lastRewardTimestamp;
            if (duration != 0) {
                unchecked {
                    rewardGrowthGlobalX128 += Math.mulDiv(
                        duration, Math.mulDiv(rewardPerSecond, Q128, REWARD_PRECISION), lmLiquidity
                    );
                }
            }
        }
        lastRewardTimestamp = currTimestamp;
    }

    function getRewardGrowthInside(int24 tickLower, int24 tickUpper) external view returns (uint256 inside) {
        (, int24 tickCurrent,,,,,) = pool.slot0();
        uint256 global = rewardGrowthGlobalX128;
        unchecked {
            uint256 below = tickCurrent >= tickLower
                ? rewardGrowthOutsideX128[tickLower]
                : global - rewardGrowthOutsideX128[tickLower];
            uint256 above = tickCurrent < tickUpper
                ? rewardGrowthOutsideX128[tickUpper]
                : global - rewardGrowthOutsideX128[tickUpper];
            inside = global - below - above;
        }
    }
}

/// @notice MasterChefV3 (pancake-v3-contracts, masterchef-v3) reduced to what the reader reads and to harvest:
///         pendingCake and harvestOperation as in the farm, payout capped at the farm's CAKE balance.
contract MockMasterChefV3 {
    struct UserPositionInfo {
        uint128 liquidity;
        uint128 boostLiquidity;
        int24 tickLower;
        int24 tickUpper;
        uint256 rewardGrowthInside;
        uint256 reward;
        address user;
        uint256 pid;
        uint256 boostMultiplier;
    }

    struct PoolInfo {
        uint256 allocPoint;
        address v3Pool;
        address token0;
        address token1;
        uint24 fee;
        uint256 totalLiquidity;
        uint256 totalBoostLiquidity;
    }

    IERC20 public immutable CAKE;
    bool public emergency;
    uint256 public totalAllocPoint;
    uint256 public latestPeriodCakePerSecond;
    uint256 public latestPeriodEndTime;
    mapping(uint256 => PoolInfo) public poolInfo;
    mapping(address => uint256) public v3PoolAddressPid;
    mapping(uint256 => UserPositionInfo) public userPositionInfos;

    constructor(IERC20 cake) {
        CAKE = cake;
    }

    function setEmergency(bool isEmergency) external {
        emergency = isEmergency;
    }

    function setFarm(uint256 pid, address v3Pool, uint256 allocPoint, uint256 totalAlloc) external {
        poolInfo[pid].v3Pool = v3Pool;
        poolInfo[pid].allocPoint = allocPoint;
        v3PoolAddressPid[v3Pool] = pid;
        totalAllocPoint = totalAlloc;
    }

    function setPeriod(uint256 cakePerSecond, uint256 endTime) external {
        latestPeriodCakePerSecond = cakePerSecond;
        latestPeriodEndTime = endTime;
    }

    function setUserPosition(uint256 tokenId, UserPositionInfo memory info) external {
        userPositionInfos[tokenId] = info;
    }

    function getLatestPeriodInfoByPid(uint256 pid) public view returns (uint256 cakePerSecond, uint256 endTime) {
        if (totalAllocPoint > 0) {
            cakePerSecond = (latestPeriodCakePerSecond * poolInfo[pid].allocPoint) / totalAllocPoint;
        }
        endTime = latestPeriodEndTime;
    }

    function getLatestPeriodInfo(address v3Pool) public view returns (uint256 cakePerSecond, uint256 endTime) {
        return getLatestPeriodInfoByPid(v3PoolAddressPid[v3Pool]);
    }

    function pendingCake(uint256 tokenId) external view returns (uint256 reward) {
        UserPositionInfo memory positionInfo = userPositionInfos[tokenId];
        if (positionInfo.pid != 0) {
            MockPancakeLmPool lmPool = MockPancakeLmPool(MockPancakePool(poolInfo[positionInfo.pid].v3Pool).lmPool());
            if (address(lmPool) != address(0)) {
                uint256 inside = lmPool.getRewardGrowthInside(positionInfo.tickLower, positionInfo.tickUpper);
                uint256 delta;
                unchecked {
                    delta = inside - positionInfo.rewardGrowthInside;
                }
                reward = (delta * positionInfo.boostLiquidity) / Q128;
            }
            reward += positionInfo.reward;
        }
    }

    function harvest(uint256 tokenId, address to) external returns (uint256 reward) {
        UserPositionInfo storage positionInfo = userPositionInfos[tokenId];
        require(positionInfo.user == msg.sender, "NotOwner");
        require(positionInfo.liquidity != 0 || positionInfo.reward != 0, "NoLiquidity");
        MockPancakeLmPool lmPool = MockPancakeLmPool(MockPancakePool(poolInfo[positionInfo.pid].v3Pool).lmPool());
        if (address(lmPool) != address(0) && !emergency) {
            lmPool.accumulateReward(uint32(block.timestamp));
            uint256 inside = lmPool.getRewardGrowthInside(positionInfo.tickLower, positionInfo.tickUpper);
            uint256 delta;
            unchecked {
                delta = inside - positionInfo.rewardGrowthInside;
            }
            reward = (delta * positionInfo.boostLiquidity) / Q128;
            positionInfo.rewardGrowthInside = inside;
        }
        reward += positionInfo.reward;
        positionInfo.reward = 0;
        uint256 balance = CAKE.balanceOf(address(this));
        CAKE.transfer(to, reward < balance ? reward : balance);
    }
}

/// @notice Slipstream position manager: positions() with tickSpacing in the fifth word, positions() and ownerOf
///         reverting for a token that does not exist, factory() used to derive pool addresses.
contract MockAerodromeNpm {
    struct Position {
        address token0;
        address token1;
        int24 tickSpacing;
        int24 tickLower;
        int24 tickUpper;
        uint128 liquidity;
        uint256 feeGrowthInside0LastX128;
        uint256 feeGrowthInside1LastX128;
        uint128 tokensOwed0;
        uint128 tokensOwed1;
    }

    address public immutable factory;
    mapping(uint256 => Position) internal _positions;
    mapping(uint256 => address) internal _owners;

    constructor(address clFactory) {
        factory = clFactory;
    }

    function setPosition(uint256 tokenId, Position memory position, address owner) external {
        _positions[tokenId] = position;
        _owners[tokenId] = owner;
    }

    function setOwner(uint256 tokenId, address owner) external {
        _owners[tokenId] = owner;
    }

    function setLiquidityAndOwed(uint256 tokenId, uint128 liquidity, uint128 owed0, uint128 owed1) external {
        _positions[tokenId].liquidity = liquidity;
        _positions[tokenId].tokensOwed0 = owed0;
        _positions[tokenId].tokensOwed1 = owed1;
    }

    function burn(uint256 tokenId) external {
        delete _positions[tokenId];
        delete _owners[tokenId];
    }

    function ownerOf(uint256 tokenId) external view returns (address owner) {
        owner = _owners[tokenId];
        require(owner != address(0), "ERC721: invalid token ID");
    }

    function positions(uint256 tokenId)
        external
        view
        returns (uint96, address, address, address, int24, int24, int24, uint128, uint256, uint256, uint128, uint128)
    {
        Position memory p = _positions[tokenId];
        require(p.token0 != address(0), "ID");
        return (
            0,
            address(0),
            p.token0,
            p.token1,
            p.tickSpacing,
            p.tickLower,
            p.tickUpper,
            p.liquidity,
            p.feeGrowthInside0LastX128,
            p.feeGrowthInside1LastX128,
            p.tokensOwed0,
            p.tokensOwed1
        );
    }
}

/// @notice Slipstream CL pool state read by the reader: slot0 without feeProtocol, ticks with staked liquidity and
///         reward growth words, global fee growth and the gauge. Deployed as a clone by MockClFactory.
contract MockClPool {
    uint160 internal sqrtPriceX96;
    int24 internal tick;
    address public gauge;
    uint256 public feeGrowthGlobal0X128;
    uint256 public feeGrowthGlobal1X128;
    mapping(int24 => uint256[2]) internal feeGrowthOutside;

    function setTick(int24 newTick, uint160 newSqrtPriceX96) external {
        tick = newTick;
        sqrtPriceX96 = newSqrtPriceX96;
    }

    function setGauge(address newGauge) external {
        gauge = newGauge;
    }

    function setFeeGrowthGlobal(uint256 growth0, uint256 growth1) external {
        feeGrowthGlobal0X128 = growth0;
        feeGrowthGlobal1X128 = growth1;
    }

    function setFeeGrowthOutside(int24 atTick, uint256 growth0, uint256 growth1) external {
        feeGrowthOutside[atTick] = [growth0, growth1];
    }

    function slot0() external view returns (uint160, int24, uint16, uint16, uint16, bool) {
        return (sqrtPriceX96, tick, 0, 1, 1, true);
    }

    function ticks(int24 atTick)
        external
        view
        returns (uint128, int128, int128, uint256, uint256, uint256, int56, uint160, uint32, bool)
    {
        return (1, 0, 0, feeGrowthOutside[atTick][0], feeGrowthOutside[atTick][1], 0, 0, 0, 0, true);
    }
}

/// @notice CLFactory.createPool as in Slipstream: a clone of the pool implementation at the salt
///         keccak256(abi.encode(token0, token1, tickSpacing)), registered under both token orders.
contract MockClFactory {
    address public immutable poolImplementation;
    mapping(address => mapping(address => mapping(int24 => address))) public getPool;

    constructor() {
        poolImplementation = address(new MockClPool());
    }

    function createPool(address tokenA, address tokenB, int24 tickSpacing) external returns (MockClPool pool) {
        (address token0, address token1) = tokenA < tokenB ? (tokenA, tokenB) : (tokenB, tokenA);
        pool = MockClPool(
            Clones.cloneDeterministic(poolImplementation, keccak256(abi.encode(token0, token1, tickSpacing)))
        );
        getPool[token0][token1][tickSpacing] = address(pool);
        getPool[token1][token0][tickSpacing] = address(pool);
    }
}

/// @notice CLGauge views read by the reader: the reward token, the per-depositor stake set and earned(), which
///         reverts "NA" for a position the account has not staked, as in Slipstream.
contract MockClGauge {
    address public rewardToken;
    mapping(address => mapping(uint256 => bool)) public stakedContains;
    mapping(uint256 => uint256) internal earnedOf;

    constructor(address reward) {
        rewardToken = reward;
    }

    function setRewardToken(address reward) external {
        rewardToken = reward;
    }

    function setStake(address depositor, uint256 tokenId, bool isStaked) external {
        stakedContains[depositor][tokenId] = isStaked;
    }

    function setEarned(uint256 tokenId, uint256 amount) external {
        earnedOf[tokenId] = amount;
    }

    function earned(address account, uint256 tokenId) external view returns (uint256) {
        require(stakedContains[account][tokenId], "NA");
        return earnedOf[tokenId];
    }
}
