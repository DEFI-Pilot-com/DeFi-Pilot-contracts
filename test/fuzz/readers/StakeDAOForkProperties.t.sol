// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Config, ProtectorV2, ProtectorExtension, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ICurvePool} from "../../../src/interfaces/curve/ICurvePool.sol";
import {IAccountant} from "../../../src/interfaces/stakeDAO/IAccountant.sol";
import {IRewardVault} from "../../../src/interfaces/stakeDAO/IRewardVault.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

interface ICurveNgPool {
    function add_liquidity(uint256[] calldata amounts, uint256 min_mint_amount) external returns (uint256);
}

/// forge-config: default.fuzz.runs = 10
contract StakeDAOForkProperties is ProtectorTestBase {
    // Arbitrum; feeds as in test/integration/CurveTest.t.sol, CRV as in test/fork/curve/CurveForkBase.sol
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant USDT = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;
    address internal constant CRV = 0x11cDb42B0EB46D95f990BeDD4695A6e3fA034978;

    address internal constant WETH_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant USDC_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant USDT_FEED = 0x3f3f5dF88dC9F13eac63DF89EC16ef6e7E25DdE7;

    address internal STAKEDAO_META_REGISTRY = ProtocolAddressesConfig.getArbitrumMainnetConfig().stakeDaoMetaRegistry;
    address internal CURVE_STABLESWAP_NG_FACTORY =
        ProtocolAddressesConfig.getArbitrumMainnetConfig().curveStableswapNgFactory;
    address internal STAKEDAO_ACCOUNTANT = ProtocolAddressesConfig.getArbitrumMainnetConfig().stakeDaoAccountant;
    // Stake DAO v2 vault on the listed StableSwap NG pool USDC/USDT0 (api.stakedao.org/api/strategies/v2/curve/42161.json,
    // as in test/fork/curve/StakeDaoFork.t.sol); the pool is its own LP token and the vault's asset()
    address internal constant STAKEDAO_REWARD_VAULT = 0x5E162b4AC251599a218B0C37b4854E33a54fFCa7;
    address internal constant CURVE_POOL = 0x49b720F1Aab26260BEAec93A7BeB5BF2925b2A8F;
    uint256 internal constant POOL_COINS = 2;

    uint8 internal constant CURVE_POOL_INDEX = 11;
    uint8 internal constant STAKEDAO_VAULT_INDEX = 105;
    uint8 internal constant STAKEDAO_REWARDS_INDEX = 0;

    ProdReader2 internal reader;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"));

        reader = new ProdReader2(
            STAKEDAO_META_REGISTRY,
            CURVE_STABLESWAP_NG_FACTORY,
            address(0),
            address(0),
            STAKEDAO_META_REGISTRY,
            STAKEDAO_ACCOUNTANT,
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

        protector = new ProtectorV2(_buildConfigWithReader());
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState(new bytes(0));

        address holder = makeAddr("holder");
        deal(WETH, holder, 10 ether);
        vm.prank(holder);
        IERC20Extended(WETH).approve(address(protector), 10 ether);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(10 ether, holder, new bytes(0));

        address liquidityProvider = makeAddr("liquidityProvider");
        deal(USDC, liquidityProvider, 10_000e6);
        vm.startPrank(liquidityProvider);
        IERC20Extended(USDC).approve(CURVE_POOL, 10_000e6);
        uint256[] memory amounts = new uint256[](POOL_COINS);
        amounts[0] = 10_000e6;
        uint256 mintedLp = ICurveNgPool(CURVE_POOL).add_liquidity(amounts, 0);
        IERC20Extended(CURVE_POOL).transfer(address(protector), mintedLp);
        vm.stopPrank();

        ProtocolAction[] memory actions = new ProtocolAction[](3);
        actions[0] = _activateContract(CURVE_POOL_INDEX, abi.encode(CURVE_POOL));
        actions[1] = _activateContract(STAKEDAO_VAULT_INDEX, abi.encode(STAKEDAO_REWARD_VAULT));
        actions[2] = _activateContract(STAKEDAO_REWARDS_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function testFuzz_PerformMultipleActions_VaultSharesMatchPoolCoinsAfterAnySequence(uint256 seed) external {
        for (uint256 step = 0; step < 6; step++) {
            uint256 randomWord = uint256(keccak256(abi.encode(seed, step)));

            ProtocolAction[] memory actions = new ProtocolAction[](1);
            if (randomWord % 2 == 0) {
                uint256 walletLp = IERC20Extended(CURVE_POOL).balanceOf(address(protector));
                actions[0] = _stakeDaoStake(STAKEDAO_VAULT_INDEX, CURVE_POOL, bound(randomWord >> 8, 1, walletLp + 1));
            } else {
                uint256 stakedLp = IRewardVault(STAKEDAO_REWARD_VAULT).convertToAssets(
                    IRewardVault(STAKEDAO_REWARD_VAULT).balanceOf(address(protector))
                );
                actions[0] = _stakeDaoUnstake(STAKEDAO_VAULT_INDEX, bound(randomWord >> 8, 1, stakedLp + 1));
            }

            vm.prank(PILOT);
            (bool success,) =
                address(protector).call(abi.encodeCall(ProtectorV2.performMultipleActions, (actions, new bytes(0))));
            string memory stepLabel = string.concat("step ", vm.toString(step), success ? " (accepted)" : " (refused)");

            (address[POOL_COINS] memory coins,
                uint256[POOL_COINS] memory expectedAmounts,
                uint256[POOL_COINS] memory proRataAmounts) = _getVaultPoolShare();
            for (uint256 i = 0; i < POOL_COINS; i++) {
                uint256 reportedAmount = _getReportedAmount(coins[i]);
                assertApproxEqAbs(
                    reportedAmount,
                    expectedAmounts[i],
                    1,
                    string.concat("coin ", vm.toString(i), " differs from the pool share after ", stepLabel)
                );
                assertLe(
                    reportedAmount,
                    proRataAmounts[i],
                    string.concat("coin ", vm.toString(i), " above the pro-rata pool balance after ", stepLabel)
                );
            }
            assertEq(
                IERC20Extended(CURVE_POOL).allowance(address(protector), STAKEDAO_REWARD_VAULT),
                0,
                string.concat("allowance left to the vault after ", stepLabel)
            );

            vm.warp(block.timestamp + bound(randomWord >> 40, 1, 600));
            vm.roll(block.number + 1);
        }
    }

    function testFuzz_PerformMultipleActions_RewardsClaimNeverLowersNav(uint256 elapsed) external {
        uint256 walletLp = IERC20Extended(CURVE_POOL).balanceOf(address(protector));
        ProtocolAction[] memory stakeActions = new ProtocolAction[](1);
        stakeActions[0] = _stakeDaoStake(STAKEDAO_VAULT_INDEX, CURVE_POOL, walletLp);
        vm.prank(PILOT);
        protector.performMultipleActions(stakeActions, new bytes(0));

        vm.warp(block.timestamp + bound(elapsed, 1 hours, 30 days));
        vm.roll(block.number + 1);

        int256 navBefore = protector.getMainTokenTotalBalance();
        uint256 sharesBefore = IRewardVault(STAKEDAO_REWARD_VAULT).balanceOf(address(protector));
        uint256 crvBefore = IERC20Extended(CRV).balanceOf(address(protector));

        ProtocolAction[] memory claimActions = new ProtocolAction[](1);
        claimActions[0] = _stakeDaoClaim(IRewardVault(STAKEDAO_REWARD_VAULT).gauge());
        vm.prank(PILOT);
        protector.performMultipleActions(claimActions, new bytes(0));

        assertGt(IERC20Extended(CRV).balanceOf(address(protector)), crvBefore, "claim brought no CRV");
        assertGe(protector.getMainTokenTotalBalance(), navBefore, "claim lowered NAV");
        assertEq(
            IRewardVault(STAKEDAO_REWARD_VAULT).balanceOf(address(protector)),
            sharesBefore,
            "claim changed vault shares"
        );
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.action_lock_seconds = 1;
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.tokens = new TokenConfig[](3);
        config.tokens[0] = _buildTokenConfig(WETH, WETH_FEED);
        config.tokens[1] = _buildTokenConfig(USDC, USDC_FEED);
        config.tokens[2] = _buildTokenConfig(USDT, USDT_FEED);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.aux_reader_index = 0;
    }

    function _buildTokenConfig(address token, address priceFeed) internal view returns (TokenConfig memory) {
        return TokenConfig({
            token: IERC20Extended(token),
            token_decimals: IERC20Extended(token).decimals(),
            price_feed: IChainlinkAggregator(priceFeed),
            heartbeat_minutes: type(uint16).max,
            feed_decimals: IChainlinkAggregator(priceFeed).decimals(),
            is_usd_denominated: true,
            is_synthetic: false
        });
    }

    function _getReportedAmount(address token) internal view returns (uint256 amount) {
        (IERC20Extended[] memory tokens, uint256[] memory amounts,) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << STAKEDAO_VAULT_INDEX));
        for (uint256 i = 0; i < tokens.length; i++) {
            if (address(tokens[i]) == token) amount += amounts[i];
        }
    }

    /// @notice Feed the basket prices a pool coin with.
    function _feedOf(address coin) internal pure returns (address) {
        if (coin == USDC) return USDC_FEED;
        if (coin == USDT) return USDT_FEED;
        revert("no feed for pool coin");
    }

    function _getVaultPoolShare()
        internal
        view
        returns (
            address[POOL_COINS] memory coins,
            uint256[POOL_COINS] memory expectedAmounts,
            uint256[POOL_COINS] memory proRataAmounts
        )
    {
        uint256 stakedLp = IRewardVault(STAKEDAO_REWARD_VAULT).convertToAssets(
            IRewardVault(STAKEDAO_REWARD_VAULT).balanceOf(address(protector))
        );
        uint256 lpTotalSupply = IERC20Extended(CURVE_POOL).totalSupply();
        uint256 lpInvariantShare = Math.mulDiv(stakedLp, ICurvePool(CURVE_POOL).get_virtual_price(), 1e18);

        uint256 lpValue;
        uint256 proRataValue;
        for (uint256 i = 0; i < POOL_COINS; i++) {
            coins[i] = ICurvePool(CURVE_POOL).coins(i);
            address priceFeed = _feedOf(coins[i]);
            (, int256 usdPrice,,,) = IChainlinkAggregator(priceFeed).latestRoundData();
            uint256 coinDecimals = IERC20Extended(coins[i]).decimals();
            uint256 priceScale = 10 ** (IChainlinkAggregator(priceFeed).decimals() + coinDecimals);

            uint256 invariantShareInCoin = Math.mulDiv(lpInvariantShare, 1e18, 10 ** (36 - coinDecimals));
            uint256 invariantShareValue = Math.mulDiv(invariantShareInCoin * 1e18, uint256(usdPrice), priceScale);
            if (i == 0 || invariantShareValue < lpValue) lpValue = invariantShareValue;

            proRataAmounts[i] = Math.mulDiv(ICurvePool(CURVE_POOL).balances(i), stakedLp, lpTotalSupply);
            proRataValue += Math.mulDiv(proRataAmounts[i] * 1e18, uint256(usdPrice), priceScale);
        }

        if (proRataValue == 0) return (coins, expectedAmounts, proRataAmounts);
        for (uint256 i = 0; i < POOL_COINS; i++) {
            expectedAmounts[i] = Math.mulDiv(proRataAmounts[i], lpValue, proRataValue);
        }
    }

    // --- StakeDAO actions ---

    function _stakeDaoStake(uint8 slotIndex, address asset, uint256 amount)
        internal
        view
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(asset);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IRewardVault.deposit.selector, amount, address(protector)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _stakeDaoUnstake(uint8 slotIndex, uint256 amount) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IRewardVault.withdraw.selector, amount, address(protector), address(protector)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _stakeDaoClaim(address gauge) internal pure returns (ProtocolAction memory) {
        address[] memory gauges = new address[](1);
        gauges[0] = gauge;
        bytes[] memory harvestData = new bytes[](1);
        harvestData[0] = new bytes(0);

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: STAKEDAO_REWARDS_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IAccountant.claim.selector, gauges, harvestData),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
