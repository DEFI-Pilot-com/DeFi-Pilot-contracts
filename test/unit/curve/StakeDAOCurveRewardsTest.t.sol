// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IRewardVault} from "../../../src/interfaces/stakeDAO/IRewardVault.sol";
import {ConvexRewardsLibrary} from "../../../src/protocolReaders/convexRewardsLibrary.sol";
import {CurveReaderTestBase} from "./CurveReaderTestBase.sol";
import {
    MockCurvePool,
    MockChildGauge,
    MockChildGaugeFactory,
    MockMainnetGauge,
    MockCurveMinter,
    MockConvexRewardPool,
    MockBaseRewardPool,
    MockExtraRewardPool,
    MockStashTokenWrapper,
    MockStakeDaoRewardVault,
    MockStakeDaoStrategy,
    MockStakeDaoAllocator,
    MockStakeDaoSidecar
} from "./CurveProtocolMocks.sol";

/// @notice Stake DAO main reward of a Curve vault before the next harvest (1d6a3f86). The accountant's stored integral
///         lags the rewards waiting in the strategy: CRV the gauge owes the locker, rewards of each sidecar (pending on
///         Ethereum, a Convex sidechain stake elsewhere). The reader replays Accountant._harvest: new rewards are what
///         came in above net_credited and the reserved fees, minus the harvest fee on all of it and the protocol fee
///         on the gauge part above fee_subject_amount, spread over the vault supply at SCALING_FACTOR 1e27.
///         Stand: vault supply 1000, the Protector holds 100 of it; harvest fee 10 %, protocol fee 15 %.
contract StakeDAOCurveRewardsTest is CurveReaderTestBase {
    uint256 internal constant SCALE = 1e27;
    uint256 internal constant CONVEX_PID = 7;
    uint256 internal constant CRV_INTEGRAL = 5e20;

    address internal LOCKER = makeAddr("stake dao locker");
    address internal OTHER_STAKERS = makeAddr("other convex stakers");
    address internal VOTER_PROXY = makeAddr("convex voter proxy");

    MockCurvePool internal pool;
    MockChildGauge internal gauge;
    MockChildGaugeFactory internal gaugeFactory;
    MockStakeDaoRewardVault internal vault;
    MockStakeDaoAllocator internal allocator;

    function setUp() public override {
        super.setUp();
        assertEq(CURVE_PROTOCOL_ID, bytes4(keccak256("CURVE")));
        pool = _deployStablePool();
        gauge = new MockChildGauge();
        gaugeFactory = new MockChildGaugeFactory();
        gauge.setFactory(address(gaugeFactory));
        vault = new MockStakeDaoRewardVault(address(pool), address(gauge), accountant);
        allocator = new MockStakeDaoAllocator();
        controller.setStrategyAndAllocator(
            CURVE_PROTOCOL_ID, address(new MockStakeDaoStrategy(LOCKER, address(0))), address(allocator)
        );
        _mockReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(vault)));

        // the gauge owes the locker 100 CRV, 40 of them already minted: 60 CRV waiting
        gauge.setPeriod(3, block.timestamp, 0);
        gauge.setWorkingSupply(1_000e18);
        gauge.setUser(LOCKER, 0, 0, 100e18);
        gaugeFactory.setMinted(LOCKER, address(gauge), 40e18);
        _targets(LOCKER, address(0));

        accountant.setFeePercents(0.1e18, 0.15e18);
        accountant.setVaultData(address(vault), 1_000e18, 0, 0, 0, 0, 0);
        accountant.setAccount(address(vault), address(protector), 100e18, 0, 0);
    }

    /// @dev 60 CRV at the locker, last harvest left fee_subject 20, total 30, net_credited 10 and reserved fees 2 + 3.
    ///      net 60 - 3 - 2 = 55, new 55 - 10 = 45, harvest fee 4.5, protocol fee (60 - 20) * 15 % = 6;
    ///      integral +34.5 per 1000 on top of the stored 1e25 against the Protector's 0.5e25, plus 1 CRV pending.
    function test_GetTokenBalances_LockerRewardsReplayTheNextHarvest() external {
        accountant.setVaultData(address(vault), 1_000e18, 20e18, 30e18, 10e18, 2e18, 3e18);
        accountant.setVaultIntegral(address(vault), 1e25);
        accountant.setAccount(address(vault), address(protector), 100e18, 0.5e25, 1e18);

        uint256 integral = 1e25 + (45e18 - 4.5e18 - 6e18) * SCALE / 1_000e18;
        assertEq(_crvReported(), 1e18 + (integral - 0.5e25) * 100e18 / SCALE);
        assertEq(_crvReported(), 4.95e18);
    }

    /// @dev On a sidechain a sidecar is a Convex stake: its share of the pool's next checkpoint (the numbers of
    ///      ConvexRewardsLibraryTest: 5 stored + 1 behind + 0.8 new = 6.8 CRV) and CRV already sitting on it.
    ///      The protocol fee is charged on the gauge part only.
    function test_GetTokenBalances_SidechainSidecarAddsItsConvexStakeAndBalance() external {
        MockConvexRewardPool convexPool = _convexStand(address(_sidecarPlaceholder()));
        MockStakeDaoSidecar sidecar = new MockStakeDaoSidecar(address(booster), address(convexPool));
        _moveConvexStand(convexPool, address(sidecar));
        crv.mint(address(sidecar), 2e18);
        _targets(LOCKER, address(sidecar));

        assertEq(ConvexRewardsLibrary.getSidechainRewardBalance(
            address(convexPool), address(booster), address(sidecar), address(crv)
        ), 6.8e18);
        uint256 incoming = 60e18 + 6.8e18 + 2e18;
        uint256 newRewards = incoming - incoming / 10 - 60e18 * 15 / 100;
        assertEq(_crvReported(), newRewards * SCALE / 1_000e18 * 100e18 / SCALE);
    }

    /// @dev On Ethereum the minter is the strategy's, and a sidecar reports its pending rewards itself.
    function test_GetTokenBalances_EthereumLockerAndSidecarPendingRewards() external {
        vm.chainId(ETHEREUM_CHAIN_ID);
        MockMainnetGauge mainnetGauge = new MockMainnetGauge();
        MockCurveMinter minter = new MockCurveMinter(address(0));
        mainnetGauge.setPeriod(4, block.timestamp, 0);
        mainnetGauge.setWorkingSupply(1_000e18);
        mainnetGauge.setUser(LOCKER, 0, 0, 80e18);
        minter.setMinted(LOCKER, address(mainnetGauge), 30e18);
        controller.setStrategyAndAllocator(
            CURVE_PROTOCOL_ID, address(new MockStakeDaoStrategy(LOCKER, address(minter))), address(allocator)
        );
        MockStakeDaoRewardVault mainnetVault = new MockStakeDaoRewardVault(address(pool), address(mainnetGauge), accountant);
        MockStakeDaoSidecar sidecar = new MockStakeDaoSidecar(address(0), address(0));
        sidecar.setPendingRewards(7e18);
        address[] memory targets = new address[](2);
        targets[0] = LOCKER;
        targets[1] = address(sidecar);
        allocator.setTargets(address(mainnetGauge), targets);
        accountant.setVaultData(address(mainnetVault), 1_000e18, 0, 0, 0, 0, 0);
        accountant.setAccount(address(mainnetVault), address(protector), 100e18, 0, 0);
        _mockReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(mainnetVault)));

        // 50 CRV at the locker + 7 at the sidecar; harvest fee 5.7, protocol fee 50 * 15 % = 7.5
        assertEq(_crvReported(), 4.38e18);
    }

    /// @dev The sidecar's Convex pool lists CRV after another reward and the sidecar holds no stake: only the stored
    ///      claimable counts. A pool without the reward token adds nothing.
    function test_GetSidechainRewardBalance_FindsTheRewardSlotAndSkipsTheStakeShareWithoutStake() external {
        MockConvexRewardPool convexPool = new MockConvexRewardPool(CONVEX_PID, address(gauge), VOTER_PROXY, address(crv));
        convexPool.addReward(address(usdt), 0, 0);
        convexPool.addReward(address(crv), CRV_INTEGRAL, 0);
        convexPool.mint(OTHER_STAKERS, 1_000e18);
        convexPool.setAccount(address(crv), LOCKER, CRV_INTEGRAL - 1e18, 7e18);

        assertEq(ConvexRewardsLibrary.getSidechainRewardBalance(
            address(convexPool), address(booster), LOCKER, address(crv)
        ), 7e18);
        assertEq(ConvexRewardsLibrary.getSidechainRewardBalance(
            address(convexPool), address(booster), LOCKER, address(dai)
        ), 0);
    }

    /// @dev Everything in the strategy already credited: no new rewards, only the stored integral and pending.
    function test_GetTokenBalances_NothingAboveNetCreditedKeepsTheStoredIntegral() external {
        accountant.setVaultData(address(vault), 1_000e18, 0, 0, 60e18, 0, 0);
        accountant.setVaultIntegral(address(vault), 2e25);
        accountant.setAccount(address(vault), address(protector), 100e18, 1e25, 1e18);

        assertEq(_crvReported(), 2e18);
    }

    function test_GetTokenBalances_CheckpointUsesGrossVaultRewardThreshold() external {
        vm.mockCall(address(vault), abi.encodeCall(IRewardVault.POLICY, ()), abi.encode(IRewardVault.HarvestPolicy.CHECKPOINT));
        accountant.setVaultData(address(vault), 1_000e18, 60e18, 60e18, 45e18, 6e18, 9e18);
        accountant.setVaultIntegral(address(vault), 2e25);
        accountant.setAccount(address(vault), address(protector), 100e18, 1e25, 1e18);

        gauge.setUser(LOCKER, 0, 0, 100.742e18);
        assertEq(_crvReported(), 2e18);

        gauge.setUser(LOCKER, 0, 0, 101e18);
        assertEq(_crvReported(), 2.075e18);

        gauge.setUser(LOCKER, 0, 0, 101.2e18);
        assertEq(_crvReported(), 2.09e18);
    }

    function test_GetTokenBalances_HarvestCountsRewardsBelowCheckpointThreshold() external {
        gauge.setUser(LOCKER, 0, 0, 40.8e18);
        assertEq(_crvReported(), 0.06e18);
    }

    /// @dev The replay runs only for a Curve accountant with a stake and a supply.
    function test_GetTokenBalances_OtherProtocolOrNoStakeNotReplayed() external {
        accountant.setVaultIntegral(address(vault), 2e25);
        accountant.setAccount(address(vault), address(protector), 100e18, 1e25, 1e18);
        accountant.setProtocolId(bytes4(keccak256("BALANCER")));
        assertEq(_crvReported(), 2e18);

        accountant.setProtocolId(CURVE_PROTOCOL_ID);
        accountant.setAccount(address(vault), address(protector), 0, 1e25, 1e18);
        assertEq(_crvReported(), 1e18);
    }

    /// @dev Less in the strategy than the accountant already counted means the replay does not match the accountant:
    ///      the reader reverts instead of reporting a guess.
    function test_GetTokenBalances_StrategyBelowAccountedAmountsReverts() external {
        accountant.setVaultData(address(vault), 1_000e18, 0, 61e18, 0, 0, 0);
        vm.expectRevert("SDAO: pending");
        reader.getTokenBalances(protector, _vaultFlag());

        accountant.setVaultData(address(vault), 1_000e18, 61e18, 0, 0, 0, 0);
        vm.expectRevert("SDAO: pending");
        reader.getTokenBalances(protector, _vaultFlag());

        accountant.setVaultData(address(vault), 1_000e18, 0, 0, 56e18, 2e18, 3e18);
        vm.expectRevert("SDAO: credits");
        reader.getTokenBalances(protector, _vaultFlag());

        accountant.setVaultData(address(vault), 1_000e18, 0, 0, 0, 0, 0);
        gauge.setUser(LOCKER, 0, 0, uint256(type(uint128).max) + 40e18 + 1);
        vm.expectRevert("SDAO: pending");
        reader.getTokenBalances(protector, _vaultFlag());
    }

    /// @dev Convex on Ethereum wraps extra rewards of pid 151 and later in a stash token: the report names the
    ///      wrapped token. Older pids are read as they are, so a wrapper there is not counted; retired extra pools (reward token zero)
    ///      are not unwrapped.
    function test_GetTokenBalances_EthereumStashWrappedExtraRewardsReportedAsTheWrappedToken() external {
        vm.chainId(ETHEREUM_CHAIN_ID);
        _deployStablePool();
        MockStashTokenWrapper wrapper = new MockStashTokenWrapper(address(usdt));
        for (uint256 run; run < 2; run++) {
            uint256 pid = run == 0 ? 151 : 150;
            MockBaseRewardPool baseRewardPool = new MockBaseRewardPool(pid, address(crv));
            booster.setPoolInfoL1(pid, address(1), address(baseRewardPool), false);
            MockExtraRewardPool wrapped = new MockExtraRewardPool(address(wrapper));
            MockExtraRewardPool retired = new MockExtraRewardPool(address(0));
            baseRewardPool.addExtraReward(address(wrapped));
            baseRewardPool.addExtraReward(address(retired));
            wrapped.setEarned(address(protector), 7e6);
            retired.setEarned(address(protector), 1e18);
            uint8 slot = uint8(CONVEX_REWARDS_INDEX + run);
            _mockReaderData(slot, abi.encode(address(baseRewardPool)));

            // pid 150: the wrapper itself is the reported token, it is not accounted and drops out of the report
            (uint256 usdtAmount,) = _reported(slot, address(usdt));
            (uint256 wrapperAmount,) = _reported(slot, address(wrapper));
            assertEq(usdtAmount, run == 0 ? 7e6 : 0);
            assertEq(wrapperAmount, 0);
        }
    }

    function _crvReported() internal view returns (uint256 amount) {
        (amount,) = _reported(STAKEDAO_VAULT_INDEX, address(crv));
    }

    function _vaultFlag() internal pure returns (bytes32) {
        return bytes32(uint256(1) << STAKEDAO_VAULT_INDEX);
    }

    function _targets(address first, address second) internal {
        address[] memory targets = new address[](second == address(0) ? 1 : 2);
        targets[0] = first;
        if (second != address(0)) targets[1] = second;
        allocator.setTargets(address(gauge), targets);
    }

    /// @dev Stand of ConvexRewardsLibraryTest with the stake owned by `holder`: 1000 staked, 100 by the holder; CRV
    ///      slot with 50 accounted and 10 newly arrived; platform fee 20 %; the holder 5 CRV stored and 1e18 behind.
    function _convexStand(address holder) internal returns (MockConvexRewardPool convexPool) {
        MockChildGauge convexGauge = new MockChildGauge();
        MockChildGaugeFactory convexFactory = new MockChildGaugeFactory();
        convexPool = new MockConvexRewardPool(CONVEX_PID, address(convexGauge), VOTER_PROXY, address(crv));
        booster.setPoolInfoL2(
            CONVEX_PID, address(pool), address(convexGauge), address(convexPool), false, address(convexFactory)
        );
        booster.setPlatformFees(2000);
        convexGauge.setPeriod(1, block.timestamp, 0);
        convexPool.addReward(address(crv), CRV_INTEGRAL, 50e18);
        convexPool.addReward(address(usdt), 0, 0);
        convexPool.mint(holder, 100e18);
        convexPool.mint(OTHER_STAKERS, 900e18);
        convexPool.setAccount(address(crv), holder, CRV_INTEGRAL - 1e18, 5e18);
        crv.mint(address(convexPool), 60e18);
    }

    /// @dev The sidecar needs the pool's address and the stand needs the sidecar's: build the stand for a placeholder,
    ///      then move the placeholder's stake and account to the sidecar.
    function _sidecarPlaceholder() internal returns (address) {
        return makeAddr("sidecar placeholder");
    }

    function _moveConvexStand(MockConvexRewardPool convexPool, address sidecar) internal {
        address placeholder = _sidecarPlaceholder();
        vm.prank(placeholder);
        convexPool.transfer(sidecar, 100e18);
        convexPool.setAccount(address(crv), sidecar, CRV_INTEGRAL - 1e18, 5e18);
        convexPool.setAccount(address(crv), placeholder, 0, 0);
    }
}
