// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IRewardVault} from "../../../src/interfaces/stakeDAO/IRewardVault.sol";
import {MockToken} from "../../helpers/MockToken.sol";

/// @dev Curve NG pool that is its own LP token; gamma() only for cryptoswap, stored_rates() reverts until set.
///      price_scale() is the twocrypto getter, price_scale(k) the tricrypto one for coin k + 1 against coin 0.
contract MockCurvePool is MockToken {
    uint256 public virtualPrice;
    bool public isCryptoswap;
    bool public hasStoredRates;
    uint256 public priceScale;
    uint256 public priceOracle;
    uint256[2] internal tricryptoPriceScales;
    bytes internal storedRatesAnswer;

    constructor(uint256 initialVirtualPrice, bool cryptoswap) MockToken("Curve LP", "crvLP", 18, false) {
        virtualPrice = initialVirtualPrice;
        isCryptoswap = cryptoswap;
    }

    function setVirtualPrice(uint256 newVirtualPrice) external {
        virtualPrice = newVirtualPrice;
    }

    function setCryptoswap(bool cryptoswap) external {
        isCryptoswap = cryptoswap;
    }

    function setStoredRatesAnswer(bytes calldata answer) external {
        hasStoredRates = true;
        storedRatesAnswer = answer;
    }

    function setPrices(uint256 newPriceScale, uint256 newPriceOracle) external {
        priceScale = newPriceScale;
        priceOracle = newPriceOracle;
    }

    function get_virtual_price() external view returns (uint256) {
        return virtualPrice;
    }

    function gamma() external view returns (uint256) {
        require(isCryptoswap, "not cryptoswap");
        return 11809167828997;
    }

    function setTricryptoPriceScales(uint256 secondCoin, uint256 thirdCoin) external {
        tricryptoPriceScales = [secondCoin, thirdCoin];
    }

    function price_scale() external view returns (uint256) {
        return priceScale;
    }

    function price_scale(uint256 k) external view returns (uint256) {
        return tricryptoPriceScales[k];
    }

    function price_oracle() external view returns (uint256) {
        return priceOracle;
    }

    function stored_rates() external view {
        require(hasStoredRates, "no stored rates");
        bytes memory answer = storedRatesAnswer;
        assembly {
            return(add(answer, 32), mload(answer))
        }
    }
}

/// @dev Curve meta registry as MetaRegistry.vy: unknown pool reverts "no registry", unknown LP token maps to zero,
///      underlying coins default to the pool coins.
contract MockCurveMetaRegistry {
    struct PoolData {
        bool registered;
        address lpToken;
        address[8] coins;
        uint256[8] balances;
        bool hasUnderlying;
        address[8] underlyingCoins;
        uint256[8] underlyingBalances;
    }

    mapping(address => PoolData) internal pools;
    mapping(address => address) internal poolOfLpToken;

    function setPool(address pool, address lpToken, address[] memory coins, uint256[] memory balances) external {
        PoolData storage data = pools[pool];
        data.registered = true;
        data.lpToken = lpToken;
        for (uint256 i; i < 8; i++) {
            data.coins[i] = i < coins.length ? coins[i] : address(0);
            data.balances[i] = i < balances.length ? balances[i] : 0;
        }
        poolOfLpToken[lpToken] = pool;
    }

    function setBalances(address pool, uint256[] memory balances) external {
        for (uint256 i; i < 8; i++) {
            pools[pool].balances[i] = i < balances.length ? balances[i] : 0;
        }
    }

    function setUnderlying(address pool, address[] memory coins, uint256[] memory balances) external {
        PoolData storage data = pools[pool];
        data.hasUnderlying = true;
        for (uint256 i; i < 8; i++) {
            data.underlyingCoins[i] = i < coins.length ? coins[i] : address(0);
            data.underlyingBalances[i] = i < balances.length ? balances[i] : 0;
        }
    }

    function get_lp_token(address pool) external view returns (address) {
        require(pools[pool].registered, "no registry");
        return pools[pool].lpToken;
    }

    function get_pool_from_lp_token(address lpToken) external view returns (address) {
        return poolOfLpToken[lpToken];
    }

    function get_coins(address pool) external view returns (address[8] memory) {
        require(pools[pool].registered, "no registry");
        return pools[pool].coins;
    }

    function get_balances(address pool) external view returns (uint256[8] memory) {
        require(pools[pool].registered, "no registry");
        return pools[pool].balances;
    }

    function get_underlying_coins(address pool) external view returns (address[8] memory) {
        require(pools[pool].registered, "no registry");
        return pools[pool].hasUnderlying ? pools[pool].underlyingCoins : pools[pool].coins;
    }

    function get_underlying_balances(address pool) external view returns (uint256[8] memory) {
        require(pools[pool].registered, "no registry");
        return pools[pool].hasUnderlying ? pools[pool].underlyingBalances : pools[pool].balances;
    }
}

/// @dev StableSwap NG factory: an unknown pool is not a metapool and has no asset types, as in the factory's storage.
contract MockStableSwapNGFactory {
    mapping(address => bool) public is_meta;
    mapping(address => uint8[]) internal assetTypes;

    function setMeta(address pool, bool meta) external {
        is_meta[pool] = meta;
    }

    function setAssetTypes(address pool, uint8[] memory types) external {
        assetTypes[pool] = types;
    }

    function get_pool_asset_types(address pool) external view returns (uint8[] memory) {
        return assetTypes[pool];
    }
}

/// @dev Convex booster: raw poolInfo per pid (6 words on Ethereum, 5 on sidechains), sidechain platform fee / 10000.
contract MockConvexBooster {
    mapping(uint256 => bytes) internal poolInfoAnswers;
    uint256 public platformFees;

    function setPoolInfoL1(uint256 pid, address lpToken, address rewards, bool shutdown) external {
        poolInfoAnswers[pid] = abi.encode(lpToken, address(0xD1), address(0xD2), rewards, address(0xD3), shutdown);
    }

    function setPoolInfoL2(uint256 pid, address lpToken, address gauge, address rewards, bool shutdown, address factory)
        external
    {
        poolInfoAnswers[pid] = abi.encode(lpToken, gauge, rewards, shutdown, factory);
    }

    function setPoolInfoAnswer(uint256 pid, bytes calldata answer) external {
        poolInfoAnswers[pid] = answer;
    }

    function setPlatformFees(uint256 fees) external {
        platformFees = fees;
    }

    function poolInfo(uint256 pid) external view {
        bytes memory answer = poolInfoAnswers[pid];
        require(answer.length != 0, "unknown pid");
        assembly {
            return(add(answer, 32), mload(answer))
        }
    }

    function calculatePlatformFees(uint256 amount) external view returns (uint256) {
        return amount * platformFees / 10000;
    }
}

/// @dev Ethereum BaseRewardPool view surface: the stake is the ERC-20 balance, earned is set per account.
contract MockBaseRewardPool is MockToken {
    uint256 public pid;
    address public rewardToken;
    address[] public extraRewards;
    mapping(address => uint256) public earned;

    constructor(uint256 poolId, address reward) MockToken("Convex Deposit Reward", "cvxRewards", 18, false) {
        pid = poolId;
        rewardToken = reward;
    }

    function addExtraReward(address extraReward) external {
        extraRewards.push(extraReward);
    }

    function setEarned(address account, uint256 amount) external {
        earned[account] = amount;
    }

    function extraRewardsLength() external view returns (uint256) {
        return extraRewards.length;
    }
}

/// @dev VirtualBalanceRewardPool on Ethereum or ExtraRewardPool hook entry on sidechains.
contract MockExtraRewardPool {
    address public rewardToken;
    mapping(address => uint256) public earned;

    constructor(address reward) {
        rewardToken = reward;
    }

    function setEarned(address account, uint256 amount) external {
        earned[account] = amount;
    }
}

/// @dev Sidechain ConvexRewardPool view surface: stake is the ERC-20 balance, rewards and integrals set by the test.
contract MockConvexRewardPool is MockToken {
    struct RewardType {
        address reward_token;
        uint256 reward_integral;
        uint256 reward_remaining;
    }

    RewardType[] public rewards;
    mapping(address => mapping(address => uint256)) public reward_integral_for;
    mapping(address => mapping(address => uint256)) public claimable_reward;
    uint256 public convexPoolId;
    address public curveGauge;
    address public convexStaker;
    address public rewardHook;
    address public crv;

    constructor(uint256 poolId, address gauge, address staker, address crvToken)
        MockToken("Convex Deposit", "cvxLP", 18, false)
    {
        convexPoolId = poolId;
        curveGauge = gauge;
        convexStaker = staker;
        crv = crvToken;
    }

    function addReward(address token, uint256 integral, uint256 remaining) external {
        rewards.push(RewardType(token, integral, remaining));
    }

    function setAccount(address token, address account, uint256 integral, uint256 claimable) external {
        reward_integral_for[token][account] = integral;
        claimable_reward[token][account] = claimable;
    }

    function setRewardHook(address hook) external {
        rewardHook = hook;
    }

    function rewardLength() external view returns (uint256) {
        return rewards.length;
    }
}

/// @dev Curve ChildGauge view surface used to replay its checkpoint: every getter is set by the test.
contract MockChildGauge {
    uint256 public period;
    mapping(uint256 => uint256) public period_timestamp;
    mapping(uint256 => uint256) public integrate_inv_supply;
    uint256 public working_supply;
    mapping(uint256 => uint256) public inflation_rate;
    mapping(address => uint256) public working_balances;
    mapping(address => uint256) public integrate_inv_supply_of;
    mapping(address => uint256) public integrate_fraction;
    mapping(address => mapping(address => uint256)) public claimable_reward;
    mapping(uint256 => address) public reward_tokens;
    address public factory;

    function setFactory(address gaugeFactory) external {
        factory = gaugeFactory;
    }

    function setRewardToken(uint256 index, address token) external {
        reward_tokens[index] = token;
    }

    function setPeriod(uint256 newPeriod, uint256 timestamp, uint256 invSupply) external {
        period = newPeriod;
        period_timestamp[newPeriod] = timestamp;
        integrate_inv_supply[newPeriod] = invSupply;
    }

    function setWorkingSupply(uint256 supply) external {
        working_supply = supply;
    }

    function setInflationRate(uint256 week, uint256 rate) external {
        inflation_rate[week] = rate;
    }

    function setUser(address user, uint256 workingBalance, uint256 invSupplyOf, uint256 fraction) external {
        working_balances[user] = workingBalance;
        integrate_inv_supply_of[user] = invSupplyOf;
        integrate_fraction[user] = fraction;
    }

    function setClaimableReward(address user, address token, uint256 amount) external {
        claimable_reward[user][token] = amount;
    }
}

/// @dev Curve ChildGaugeFactory minted() getter.
contract MockChildGaugeFactory {
    mapping(address => mapping(address => uint256)) public minted;

    function setMinted(address user, address gauge, uint256 amount) external {
        minted[user][gauge] = amount;
    }
}

/// @dev Convex sidechain PoolRewardHook view surface.
contract MockRewardHook {
    mapping(address => address[]) public poolRewardList;

    function addPoolReward(address pool, address rewardContract) external {
        poolRewardList[pool].push(rewardContract);
    }

    function poolRewardLength(address pool) external view returns (uint256) {
        return poolRewardList[pool].length;
    }
}

/// @dev Stake DAO v2 Accountant view surface; SCALING_FACTOR is the Accountant's 1e27.
contract MockStakeDaoAccountant {
    struct AccountData {
        uint128 balance;
        uint256 integral;
        uint256 pendingRewards;
    }

    address public REWARD_TOKEN;
    address public PROTOCOL_CONTROLLER;
    bytes4 public PROTOCOL_ID;
    uint128 public SCALING_FACTOR = 1e27;
    uint128 public constant MIN_MEANINGFUL_REWARDS = 1e18;
    mapping(address => mapping(address => AccountData)) public accounts;
    mapping(address => uint256) internal vaultIntegrals;

    constructor(address rewardToken, address protocolController, bytes4 protocolId) {
        REWARD_TOKEN = rewardToken;
        PROTOCOL_CONTROLLER = protocolController;
        PROTOCOL_ID = protocolId;
    }

    function setAccount(address vault, address account, uint128 balance, uint256 integral, uint256 pending) external {
        accounts[vault][account] = AccountData(balance, integral, pending);
    }

    function setVaultIntegral(address vault, uint256 integral) external {
        vaultIntegrals[vault] = integral;
    }

    function setScalingFactor(uint128 scalingFactor) external {
        SCALING_FACTOR = scalingFactor;
    }

    function setRewardToken(address rewardToken) external {
        REWARD_TOKEN = rewardToken;
    }

    function setProtocolController(address protocolController) external {
        PROTOCOL_CONTROLLER = protocolController;
    }

    function setProtocolId(bytes4 protocolId) external {
        PROTOCOL_ID = protocolId;
    }

    function balanceOf(address vault, address account) external view returns (uint128) {
        return accounts[vault][account].balance;
    }

    function vaults(address vault)
        external
        view
        returns (uint256, uint128, uint128, uint128, uint128, uint128, uint128)
    {
        VaultData memory data = vaultData[vault];
        return (
            vaultIntegrals[vault],
            data.supply,
            data.feeSubjectAmount,
            data.totalAmount,
            data.netCredited,
            data.reservedHarvestFee,
            data.reservedProtocolFee
        );
    }

    /// @dev Accounting of a vault after its last harvest, as Accountant.vaults() reports it; zero by default.
    struct VaultData {
        uint128 supply;
        uint128 feeSubjectAmount;
        uint128 totalAmount;
        uint128 netCredited;
        uint128 reservedHarvestFee;
        uint128 reservedProtocolFee;
    }

    mapping(address => VaultData) internal vaultData;
    uint128 public getHarvestFeePercent;
    uint128 public getProtocolFeePercent;

    function setVaultData(
        address vault,
        uint128 supply,
        uint128 feeSubjectAmount,
        uint128 totalAmount,
        uint128 netCredited,
        uint128 reservedHarvestFee,
        uint128 reservedProtocolFee
    ) external {
        vaultData[vault] =
            VaultData(supply, feeSubjectAmount, totalAmount, netCredited, reservedHarvestFee, reservedProtocolFee);
    }

    function setFeePercents(uint128 harvestFeePercent, uint128 protocolFeePercent) external {
        getHarvestFeePercent = harvestFeePercent;
        getProtocolFeePercent = protocolFeePercent;
    }
}

/// @dev Stake DAO v2 ProtocolController registry getters.
contract MockStakeDaoProtocolController {
    struct Gauge {
        address vault;
        address asset;
        address rewardReceiver;
        bytes4 protocolId;
        bool isShutdown;
    }

    mapping(address => Gauge) public gauge;
    mapping(bytes4 => address) public accountant;

    function setGauge(address gaugeAddress, address vault, address asset, bytes4 protocolId, bool isShutdown) external {
        gauge[gaugeAddress] = Gauge(vault, asset, address(0), protocolId, isShutdown);
    }

    function setAccountant(bytes4 protocolId, address accountantAddress) external {
        accountant[protocolId] = accountantAddress;
    }

    mapping(bytes4 => address) public strategy;
    mapping(bytes4 => address) public allocator;

    function setStrategyAndAllocator(bytes4 protocolId, address strategyAddress, address allocatorAddress) external {
        strategy[protocolId] = strategyAddress;
        allocator[protocolId] = allocatorAddress;
    }
}

/// @dev Stake DAO v2 RewardVault: shares are the Accountant balance, 1:1 to assets as in RewardVault.sol.
contract MockStakeDaoRewardVault {
    IRewardVault.HarvestPolicy public constant POLICY = IRewardVault.HarvestPolicy.HARVEST;
    address public asset;
    address public gauge;
    MockStakeDaoAccountant public immutable ACCOUNTANT;

    constructor(address vaultAsset, address vaultGauge, MockStakeDaoAccountant vaultAccountant) {
        asset = vaultAsset;
        gauge = vaultGauge;
        ACCOUNTANT = vaultAccountant;
    }

    function balanceOf(address account) external view returns (uint256) {
        return ACCOUNTANT.balanceOf(address(this), account);
    }

    function convertToAssets(uint256 shares) external pure returns (uint256) {
        return shares;
    }

    address[] internal rewardTokens;
    mapping(address => mapping(address => uint128)) internal earnedOf;

    /// @dev Extra reward tokens of the vault and what an account has earned in each, as RewardVault.getRewardTokens()
    ///      and RewardVault.earned(account, token) report them; none by default.
    function addExtraReward(address token, address account, uint128 amount) external {
        rewardTokens.push(token);
        earnedOf[account][token] = amount;
    }

    function getRewardTokens() external view returns (address[] memory) {
        return rewardTokens;
    }

    function earned(address account, address token) external view returns (uint128) {
        return earnedOf[account][token];
    }
}

/// @dev Stake DAO Curve strategy: the locker that holds gauge stakes and, on Ethereum, the CRV minter.
contract MockStakeDaoStrategy {
    address public LOCKER;
    address public MINTER;

    constructor(address locker, address minter) {
        LOCKER = locker;
        MINTER = minter;
    }
}

/// @dev Stake DAO allocator: where the deposits of a gauge are, the locker and sidecars.
contract MockStakeDaoAllocator {
    mapping(address => address[]) internal targets;

    function setTargets(address gauge, address[] memory gaugeTargets) external {
        targets[gauge] = gaugeTargets;
    }

    function getAllocationTargets(address gauge) external view returns (address[] memory) {
        return targets[gauge];
    }
}

/// @dev Stake DAO sidecar: on Ethereum it reports its pending rewards, on sidechains it stakes in a Convex pool.
contract MockStakeDaoSidecar {
    uint256 public getPendingRewards;
    address public BOOSTER;
    address public baseRewardPool;

    constructor(address booster, address rewardPool) {
        BOOSTER = booster;
        baseRewardPool = rewardPool;
    }

    function setPendingRewards(uint256 amount) external {
        getPendingRewards = amount;
    }
}

/// @dev Convex stash token wrapper of an Ethereum extra reward (pid 151 and later): token() is the real reward.
contract MockStashTokenWrapper {
    address public token;

    constructor(address wrapped) {
        token = wrapped;
    }
}

/// @dev Ethereum LiquidityGauge view surface. Both the uint256 and the int128 period getters exist, so a test
///      emulates an older gauge by making the uint256 ones revert with vm.mockCallRevert; inflation_params() likewise.
contract MockMainnetGauge {
    uint256 public period;
    mapping(uint256 => uint256) internal periodTimestamps;
    mapping(uint256 => uint256) internal invSupplies;
    uint256 public working_supply;
    mapping(address => uint256) public working_balances;
    mapping(address => uint256) public integrate_inv_supply_of;
    mapping(address => uint256) public integrate_fraction;
    uint256 public inflation_rate;
    uint256 public future_epoch_time;
    bool public is_killed;

    function setPeriod(uint256 newPeriod, uint256 timestamp, uint256 invSupply) external {
        period = newPeriod;
        periodTimestamps[newPeriod] = timestamp;
        invSupplies[newPeriod] = invSupply;
    }

    function setWorkingSupply(uint256 supply) external {
        working_supply = supply;
    }

    function setUser(address user, uint256 workingBalance, uint256 invSupplyOf, uint256 fraction) external {
        working_balances[user] = workingBalance;
        integrate_inv_supply_of[user] = invSupplyOf;
        integrate_fraction[user] = fraction;
    }

    function setInflation(uint256 rate, uint256 futureEpochTime) external {
        inflation_rate = rate;
        future_epoch_time = futureEpochTime;
    }

    function setKilled(bool killed) external {
        is_killed = killed;
    }

    function period_timestamp(uint256 p) external view returns (uint256) {
        return periodTimestamps[p];
    }

    function integrate_inv_supply(uint256 p) external view returns (uint256) {
        return invSupplies[p];
    }

    function period_timestamp(int128 p) external view returns (uint256) {
        return periodTimestamps[uint256(uint128(p))];
    }

    function integrate_inv_supply(int128 p) external view returns (uint256) {
        return invSupplies[uint256(uint128(p))];
    }

    /// @dev LiquidityGaugeV6 packing: rate in the low 216 bits, future epoch time above.
    function inflation_params() external view returns (uint256) {
        return inflation_rate | (future_epoch_time << 216);
    }
}

/// @dev CRV token emission getters.
contract MockCurveEmissionToken {
    uint256 public rate;
    uint256 public start_epoch_time;

    function setEmission(uint256 newRate, uint256 startEpochTime) external {
        rate = newRate;
        start_epoch_time = startEpochTime;
    }
}

/// @dev Curve Minter: CRV already minted per account and gauge, and the gauge controller.
contract MockCurveMinter {
    address public controller;
    mapping(address => mapping(address => uint256)) public minted;

    constructor(address gaugeController) {
        controller = gaugeController;
    }

    function setMinted(address account, address gauge, uint256 amount) external {
        minted[account][gauge] = amount;
    }
}

/// @dev Curve GaugeController: checkpointed weights per week.
contract MockGaugeController {
    uint256 public time_total;
    mapping(address => uint256) public time_weight;
    mapping(address => mapping(uint256 => uint256)) internal weights;

    function setCheckpoints(address gauge, uint256 totalTime, uint256 gaugeTime) external {
        time_total = totalTime;
        time_weight[gauge] = gaugeTime;
    }

    function setWeight(address gauge, uint256 week, uint256 weight) external {
        weights[gauge][week] = weight;
    }

    function gauge_relative_weight(address gauge, uint256 time) external view returns (uint256) {
        return weights[gauge][time];
    }
}
