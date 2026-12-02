// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {ICurveMetaRegistry} from "../../../src/interfaces/curve/ICurveMetaRegistry.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {CurveReaderTestBase} from "./CurveReaderTestBase.sol";
import {MockCurvePool, MockCurveMetaRegistry, MockStakeDaoRewardVault} from "./CurveProtocolMocks.sol";

/// @notice ProdReader2 adds up the LP of one Curve pool held free in a Curve slot, staked in a Convex slot and
///         deposited in a Stake DAO vault, and values the sum once (c2f5ca84). Before that every slot was valued on
///         its own, every coin was rounded down in every slot, and a partial unstake showed a loss the balance guard
///         refused (E_56).
contract CurveLpAggregationTest is CurveReaderTestBase {
    uint256 internal constant PID = 7;
    uint256 internal constant OTHER_PID = 8;
    uint8 internal constant SECOND_CURVE_INDEX = CURVE_INDEX + 1;
    uint8 internal constant SECOND_CONVEX_INDEX = CONVEX_DEPOSIT_INDEX + 1;

    MockCurvePool internal pool;
    MockToken internal rewardPool;
    MockStakeDaoRewardVault internal vault;
    address internal GAUGE = makeAddr("gauge");
    address internal GAUGE_FACTORY = makeAddr("gauge factory");
    address internal SD_GAUGE = makeAddr("stake dao gauge");

    function setUp() public override {
        super.setUp();
        pool = _deployStablePool();
        rewardPool = new MockToken("Curve.fi Convex Deposit", "cvx3crv", 18, false);
        booster.setPoolInfoL2(PID, address(pool), GAUGE, address(rewardPool), false, GAUGE_FACTORY);
        vault = new MockStakeDaoRewardVault(address(pool), SD_GAUGE, accountant);
        controller.setGauge(SD_GAUGE, address(vault), address(pool), CURVE_PROTOCOL_ID, false);
    }

    /// @dev The property the aggregation exists for: LP split between the Curve, Convex and Stake DAO slots is worth
    ///      exactly what the same LP is worth in one slot, coin by coin and in NAV. Amounts are odd on purpose, so
    ///      separate valuation of the three parts would round every coin down three times.
    function testFuzz_GetTokenBalances_SplitLpWorthTheSameAsLpInOneSlot(uint256 free, uint256 staked, uint256 deposited)
        external
    {
        free = bound(free, 0, 100_000e18);
        staked = bound(staked, 0, 100_000e18);
        deposited = bound(deposited, 0, 100_000e18);
        uint256 total = free + staked + deposited;
        vm.assume(total != 0);

        _activate(CURVE_INDEX, abi.encode(address(pool)));
        _activate(CONVEX_DEPOSIT_INDEX, abi.encode(PID));
        _activate(STAKEDAO_VAULT_INDEX, abi.encode(address(vault)));
        bytes32 flags = _lpSlotFlags();

        _moveLp(pool, address(protector), total);
        int256 navInOneSlot = protector.getMainTokenTotalBalance();
        uint256[3] memory coinsInOneSlot = _coinAmounts(reader, flags);

        vm.prank(address(protector));
        pool.transfer(LP_HOLDER, staked + deposited);
        rewardPool.mint(address(protector), staked);
        accountant.setAccount(address(vault), address(protector), uint128(deposited), 0, 0);

        assertEq(pool.balanceOf(address(protector)), free);
        assertEq(protector.getMainTokenTotalBalance(), navInOneSlot);
        uint256[3] memory coinsSplit = _coinAmounts(reader, flags);
        for (uint256 i; i < 3; i++) {
            assertEq(coinsSplit[i], coinsInOneSlot[i]);
        }
    }

    /// @dev 1/3 of the 2.5M supply in odd wei, split in three: one valuation of the sum gives each coin once.
    function test_GetTokenBalances_LpInThreeSlotsReportedAsOneEntryPerCoin() external {
        _activate(CURVE_INDEX, abi.encode(address(pool)));
        _activate(CONVEX_DEPOSIT_INDEX, abi.encode(PID));
        _activate(STAKEDAO_VAULT_INDEX, abi.encode(address(vault)));
        _moveLp(pool, address(protector), 8_333_333333333333333333);
        rewardPool.mint(address(protector), 8_333_333333333333333333);
        accountant.setAccount(address(vault), address(protector), 8_333_333333333333333334, 0, 0);

        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, _lpSlotFlags());
        uint256 usdcEntries;
        for (uint256 i; i < tokens.length; i++) {
            if (address(tokens[i]) == address(usdc)) usdcEntries++;
        }
        uint256[3] memory coins = _coinAmounts(reader, _lpSlotFlags());

        assertEq(usdcEntries, 1);
        // 25000 LP = 1 % of the pool: 10000 of each coin
        assertEq(coins[0], 10_000e18);
        assertEq(coins[1], 10_000e6);
        assertEq(coins[2], 10_000e6);
        assertEq(protector.getMainTokenTotalBalance(), 30_000e6);
    }

    /// @dev Another pool next to the split one is valued on its own; its LP is not added to the first pool's LP.
    ///      Slot order Curve A, Curve B, Convex A: B is checked against an already merged A.
    function test_GetTokenBalances_OtherPoolNotMergedIntoSplitPool() external {
        MockCurvePool otherPool = _deployStablePool();
        _activate(CURVE_INDEX, abi.encode(address(pool)));
        _activate(SECOND_CURVE_INDEX, abi.encode(address(otherPool)));
        _activate(CONVEX_DEPOSIT_INDEX, abi.encode(PID));
        _moveLp(pool, address(protector), 5_000e18);
        _moveLp(otherPool, address(protector), 25_000e18);
        rewardPool.mint(address(protector), 20_000e18);

        bytes32 flags = _lpSlotFlags() | bytes32(uint256(1) << SECOND_CURVE_INDEX);
        uint256[3] memory coins = _coinAmounts(reader, flags);

        // 25000 LP of each pool, 1 % of each: 20000 of every coin
        assertEq(coins[1], 20_000e6);
        assertEq(protector.getMainTokenTotalBalance(), 60_000e6);
    }

    /// @dev Two Convex slots naming the same pid hold one stake: the reward pool balance is counted once.
    function test_GetTokenBalances_SameStakeInTwoSlotsCountedOnce() external {
        _activate(CONVEX_DEPOSIT_INDEX, abi.encode(PID));
        _mockReaderData(SECOND_CONVEX_INDEX, abi.encode(PID));
        rewardPool.mint(address(protector), 25_000e18);

        uint256[3] memory once = _coinAmounts(reader, bytes32(uint256(1) << CONVEX_DEPOSIT_INDEX));
        uint256[3] memory twice = _coinAmounts(
            reader, bytes32((uint256(1) << CONVEX_DEPOSIT_INDEX) | (uint256(1) << SECOND_CONVEX_INDEX))
        );

        assertEq(once[1], 10_000e6);
        for (uint256 i; i < 3; i++) {
            assertEq(twice[i], once[i]);
        }
    }

    /// @dev Two slots reporting one balance token as LP of different pools can not both be right: the reader reverts
    ///      instead of choosing one.
    function test_GetTokenBalances_SameBalanceTokenAsLpOfAnotherPoolReverts() external {
        MockCurvePool otherPool = _deployStablePool();
        booster.setPoolInfoL2(OTHER_PID, address(otherPool), GAUGE, address(rewardPool), false, GAUGE_FACTORY);
        _activate(CONVEX_DEPOSIT_INDEX, abi.encode(PID));
        _mockReaderData(SECOND_CONVEX_INDEX, abi.encode(OTHER_PID));
        rewardPool.mint(address(protector), 25_000e18);

        vm.expectRevert("CRV: position");
        reader.getTokenBalances(
            protector, bytes32((uint256(1) << CONVEX_DEPOSIT_INDEX) | (uint256(1) << SECOND_CONVEX_INDEX))
        );
    }

    /// @dev One LP token resolved to different pools by the Curve and the Convex slot: the sum has no single pool to
    ///      be valued in, the reader reverts.
    function test_GetTokenBalances_SameLpOfDifferentPoolsReverts() external {
        MockCurvePool otherPool = _deployStablePool();
        _activate(CURVE_INDEX, abi.encode(address(pool)));
        _activate(CONVEX_DEPOSIT_INDEX, abi.encode(PID));
        _moveLp(pool, address(protector), 5_000e18);
        rewardPool.mint(address(protector), 20_000e18);
        vm.mockCall(
            address(registry),
            abi.encodeCall(ICurveMetaRegistry.get_pool_from_lp_token, (address(pool))),
            abi.encode(address(otherPool))
        );

        vm.expectRevert("CRV: context");
        reader.getTokenBalances(
            protector, bytes32((uint256(1) << CURVE_INDEX) | (uint256(1) << CONVEX_DEPOSIT_INDEX))
        );
        vm.expectRevert("CRV: context");
        protector.getMainTokenTotalBalance();
    }

    /// @dev One LP token seen through different meta registries (a reader deployed with a Convex registry other than
    ///      the Curve one): the reader reverts. Every deployment config uses one registry for the three, so a live
    ///      reader never gets here; a misconfigured one freezes every strategy holding a split position.
    function test_GetTokenBalances_SameLpThroughDifferentRegistriesReverts() external {
        MockCurveMetaRegistry otherRegistry = new MockCurveMetaRegistry();
        ProdReader2 splitReader = new ProdReader2(
            address(registry),
            address(ngFactory),
            address(otherRegistry),
            address(booster),
            address(registry),
            address(accountant),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0)
        );
        _mockReaderDataOf(splitReader, CURVE_INDEX, abi.encode(address(pool)));
        _mockReaderDataOf(splitReader, CONVEX_DEPOSIT_INDEX, abi.encode(PID));
        _moveLp(pool, address(protector), 5_000e18);
        rewardPool.mint(address(protector), 20_000e18);

        vm.expectRevert("CRV: context");
        splitReader.getTokenBalances(
            protector, bytes32((uint256(1) << CURVE_INDEX) | (uint256(1) << CONVEX_DEPOSIT_INDEX))
        );
    }

    function _lpSlotFlags() internal pure returns (bytes32) {
        return bytes32(
            (uint256(1) << CURVE_INDEX) | (uint256(1) << CONVEX_DEPOSIT_INDEX) | (uint256(1) << STAKEDAO_VAULT_INDEX)
        );
    }

    /// @dev DAI, USDC and USDT the reader reports for `flags`, asset entries summed.
    function _coinAmounts(ProdReader2 from, bytes32 flags) internal view returns (uint256[3] memory amounts) {
        (IERC20Extended[] memory tokens, uint256[] memory reported, bool[] memory isDebt) =
            from.getTokenBalances(protector, flags);
        address[3] memory coins = [address(dai), address(usdc), address(usdt)];
        for (uint256 i; i < tokens.length; i++) {
            if (isDebt[i]) continue;
            for (uint256 j; j < 3; j++) {
                if (address(tokens[i]) == coins[j]) amounts[j] += reported[i];
            }
        }
    }

    function _mockReaderDataOf(ProdReader2 target, uint8 contractIndex, bytes memory readerData) internal {
        vm.mockCall(
            address(protector),
            abi.encodeCall(protector.reader_data, (IProtocolReaderV2(address(target)), contractIndex)),
            abi.encode(readerData)
        );
    }
}
