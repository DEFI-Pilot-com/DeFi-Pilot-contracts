// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {IAccountant} from "../../../src/interfaces/stakeDAO/IAccountant.sol";
import {IRewardVault} from "../../../src/interfaces/stakeDAO/IRewardVault.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";

interface IStakeDAOHarvest {
    function harvest(address[] calldata gauges, bytes[] calldata data, address receiver) external;
}

contract StakeDAORewardAssetRegistry {
    function get_pool_from_lp_token(address) external pure returns (address) {
        return address(0);
    }

    function get_coins(address) external pure returns (address[8] memory coins) {}

    function get_balances(address) external pure returns (uint256[8] memory balances) {}
}

contract StakeDAORewardsForkProperties is ProtectorTestBase {
    address internal constant ACCOUNTANT = 0x93b4B9bd266fFA8AF68e39EDFa8cFe2A62011Ce0;
    address internal constant ETH_VAULT = 0x82940570631CD4022652d0fDf8ac91DF8f83E3Cc;
    address internal constant ARB_VAULT = 0x62803FD2B4AcA206f7D96c32d0f89897c653357D;
    uint256 internal constant ETH_BLOCK = 26_450_000;
    uint256 internal constant ARB_BLOCK = 525_650_000;
    uint8 internal constant VAULT_INDEX = 97;
    address internal constant SIDECAR = 0xa343D1b3337d33F5ce6AB621F3397608bd97E685;

    ProdReader2 internal reader;
    IRewardVault internal vault;
    IERC20Extended internal asset;
    IERC20Extended internal crv;

    function test_MainRewardsBeforeHarvestEthereum() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ETHEREUM_URL"), ETH_BLOCK);
        _setupProtector(
            ETH_VAULT, 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2, 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48
        );
        vm.warp(block.timestamp + 1 days);

        (uint128 balance, uint256 integral, uint256 stored) =
            IAccountant(ACCOUNTANT).accounts(address(vault), address(protector));
        (uint256 vaultIntegral,,,,,,) = IAccountant(ACCOUNTANT).vaults(address(vault));
        uint256 storedClaimable =
            stored + (vaultIntegral - integral) * balance / IAccountant(ACCOUNTANT).SCALING_FACTOR();
        uint256 beforeHarvest = _reportedBalance(address(crv));
        assertGt(beforeHarvest, storedClaimable);
        int256 navBefore = protector.getMainTokenTotalBalance();

        address[] memory gauges = new address[](1);
        gauges[0] = vault.gauge();
        IStakeDAOHarvest(ACCOUNTANT).harvest(gauges, new bytes[](1), makeAddr("harvester"));
        uint256 afterHarvest = _reportedBalance(address(crv));
        assertApproxEqAbs(afterHarvest, beforeHarvest, 2);

        uint256 walletBefore = crv.balanceOf(address(protector));
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _stakeDaoClaimMain(gauges);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(crv.balanceOf(address(protector)) - walletBefore, afterHarvest);
        assertEq(_reportedBalance(address(crv)), 0);
        assertApproxEqAbs(uint256(protector.getMainTokenTotalBalance()), uint256(navBefore), 1);
    }

    function test_MainRewardsBeforeHarvestArbitrum() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"), ARB_BLOCK);
        _setupProtector(
            ARB_VAULT, 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1, 0xaf88d065e77c8cC2239327C5EDb3A432268e5831
        );
        vm.warp(block.timestamp + 1 days);

        (uint128 balance, uint256 integral, uint256 stored) =
            IAccountant(ACCOUNTANT).accounts(address(vault), address(protector));
        (uint256 vaultIntegral,,,,,,) = IAccountant(ACCOUNTANT).vaults(address(vault));
        uint256 storedClaimable =
            stored + (vaultIntegral - integral) * balance / IAccountant(ACCOUNTANT).SCALING_FACTOR();
        uint256 beforeHarvest = _reportedBalance(address(crv));
        assertGt(beforeHarvest, storedClaimable);
        int256 navBefore = protector.getMainTokenTotalBalance();

        address[] memory gauges = new address[](1);
        gauges[0] = vault.gauge();
        IStakeDAOHarvest(ACCOUNTANT).harvest(gauges, new bytes[](1), makeAddr("harvester"));
        uint256 afterHarvest = _reportedBalance(address(crv));
        assertApproxEqAbs(afterHarvest, beforeHarvest, 2);

        uint256 walletBefore = crv.balanceOf(address(protector));
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _stakeDaoClaimMain(gauges);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(crv.balanceOf(address(protector)) - walletBefore, afterHarvest);
        assertEq(_reportedBalance(address(crv)), 0);
        assertApproxEqAbs(uint256(protector.getMainTokenTotalBalance()), uint256(navBefore), 1);
    }

    function test_ExtraRewardsClaimAfterFullWithdrawalEthereum() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ETHEREUM_URL"), ETH_BLOCK);
        _setupProtector(
            ETH_VAULT, 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2, 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48
        );
        address[] memory rewards = vault.getRewardTokens();
        assertGt(rewards.length, 0);
        IERC20Extended reward = IERC20Extended(rewards[rewards.length - 1]);
        address distributor = vault.getRewardsDistributor(address(reward));
        uint256 funding = 1_000_000 * 10 ** reward.decimals();
        deal(address(reward), distributor, reward.balanceOf(distributor) + funding);
        vm.startPrank(distributor);
        reward.approve(address(vault), funding);
        vault.depositRewards(address(reward), uint128(funding));
        vm.stopPrank();
        vm.warp(block.timestamp + 1 days);

        uint256 expected = vault.earned(address(protector), address(reward));
        assertGt(expected, 0);
        assertEq(_reportedBalance(address(reward)), expected);

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _stakeDaoWithdraw(vault.convertToAssets(vault.balanceOf(address(protector))));
        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));
        assertEq(vault.balanceOf(address(protector)), 0);
        assertEq(_reportedBalance(address(reward)), expected);

        uint256 walletBefore = reward.balanceOf(address(protector));
        int256 navBefore = protector.getMainTokenTotalBalance();
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _stakeDaoClaimExtra(rewards, address(protector));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(reward.balanceOf(address(protector)) - walletBefore, expected);
        assertEq(vault.earned(address(protector), address(reward)), 0);
        assertEq(_reportedBalance(address(reward)), 0);
        assertApproxEqAbs(uint256(protector.getMainTokenTotalBalance()), uint256(navBefore), 1);
        assertEq(reward.allowance(address(protector), address(vault)), 0);
    }

    function test_ExtraRewardsClaimEthereum() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ETHEREUM_URL"), ETH_BLOCK);
        _setupProtector(
            ETH_VAULT, 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2, 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48
        );
        address[] memory rewards = vault.getRewardTokens();
        IERC20Extended reward = IERC20Extended(rewards[rewards.length - 1]);
        address distributor = vault.getRewardsDistributor(address(reward));
        uint256 funding = 1_000_000 * 10 ** reward.decimals();
        deal(address(reward), distributor, reward.balanceOf(distributor) + funding);
        vm.startPrank(distributor);
        reward.approve(address(vault), funding);
        vault.depositRewards(address(reward), uint128(funding));
        vm.stopPrank();
        vm.warp(block.timestamp + 1 days);

        uint256 expected = vault.earned(address(protector), address(reward));
        assertGt(expected, 0);
        uint256 walletBefore = reward.balanceOf(address(protector));
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _stakeDaoClaimExtra(rewards, address(protector));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(reward.balanceOf(address(protector)) - walletBefore, expected);
        assertEq(vault.earned(address(protector), address(reward)), 0);
        assertEq(vault.balanceOf(address(protector)), 1_000 * 10 ** asset.decimals());
    }

    function test_MainRewardsAfterSoftCreditEthereum() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ETHEREUM_URL"), ETH_BLOCK);
        _setupProtector(
            ETH_VAULT, 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2, 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48
        );
        vm.warp(block.timestamp + 1 days);
        address donor = makeAddr("sidecarRewardDonor");
        deal(address(crv), donor, 100 ether);
        vm.prank(donor);
        crv.transfer(SIDECAR, 100 ether);

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _stakeDaoWithdraw(vault.convertToAssets(vault.balanceOf(address(protector))) / 10);
        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));
        (,,, uint128 total, uint128 netCredited, uint128 harvestFee, uint128 protocolFee) =
            IAccountant(ACCOUNTANT).vaults(address(vault));
        assertGt(total, 0);
        assertGt(netCredited, 0);
        assertGt(uint256(harvestFee) + protocolFee, 0);
        vm.warp(block.timestamp + 1 days);

        uint256 beforeHarvest = _reportedBalance(address(crv));
        address[] memory gauges = new address[](1);
        gauges[0] = vault.gauge();
        IStakeDAOHarvest(ACCOUNTANT).harvest(gauges, new bytes[](1), makeAddr("harvester"));
        assertApproxEqAbs(_reportedBalance(address(crv)), beforeHarvest, 2);
    }

    function test_ExtraRewardsClaimRejectsExternalReceiver() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ETHEREUM_URL"), ETH_BLOCK);
        _setupProtector(
            ETH_VAULT, 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2, 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48
        );
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _stakeDaoClaimExtra(vault.getRewardTokens(), makeAddr("externalReceiver"));
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_41"));
        protector.performMultipleActions(actions, new bytes(0));
    }

    function _setupProtector(address rewardVault, address weth, address usdc) internal {
        vault = IRewardVault(rewardVault);
        asset = IERC20Extended(vault.asset());
        crv = IERC20Extended(IAccountant(ACCOUNTANT).REWARD_TOKEN());
        StakeDAORewardAssetRegistry registry = new StakeDAORewardAssetRegistry();
        reader = new ProdReader2(
            address(0),
            address(0),
            address(0),
            address(0),
            address(registry),
            ACCOUNTANT,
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
        address[] memory extras = vault.getRewardTokens();
        address[] memory candidates = new address[](4 + extras.length);
        candidates[0] = weth;
        candidates[1] = usdc;
        candidates[2] = address(asset);
        candidates[3] = address(crv);
        for (uint256 i; i < extras.length; i++) {
            candidates[4 + i] = extras[i];
        }
        uint256 tokenCount;
        address[] memory tokens = new address[](candidates.length);
        for (uint256 i; i < candidates.length; i++) {
            bool duplicate;
            for (uint256 j; j < tokenCount; j++) {
                if (tokens[j] == candidates[i]) duplicate = true;
            }
            if (!duplicate) tokens[tokenCount++] = candidates[i];
        }
        for (uint256 i = 1; i < tokenCount; i++) {
            for (uint256 j = i; j > 0 && tokens[j] < tokens[j - 1]; j--) {
                (tokens[j], tokens[j - 1]) = (tokens[j - 1], tokens[j]);
            }
        }
        Config memory config;
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(usdc);
        config.native_wrapper = IERC20Extended(weth);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(usdc);
        config.action_lock_seconds = 1;
        config.accumulated_decrease_limit = 5e16;
        config.accumulated_decrease_expiry_seconds = 1 days;
        config.action_balance_delta_limit = 1e16;
        config.action_balance_rounding_limit = 1e15;
        config.max_mt_total_tvl = type(uint128).max;
        config.tokens = new TokenConfig[](tokenCount);
        MockPriceFeed price = new MockPriceFeed(1e8, 8);
        for (uint256 i; i < tokenCount; i++) {
            config.tokens[i] = TokenConfig({
                token: IERC20Extended(tokens[i]),
                token_decimals: IERC20Extended(tokens[i]).decimals(),
                price_feed: IChainlinkAggregator(address(price)),
                heartbeat_minutes: type(uint16).max,
                feed_decimals: 8,
                is_usd_denominated: true,
                is_synthetic: false
            });
        }
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        protector = new ProtectorV2(config);
        uint256 assets = 1_000 * 10 ** asset.decimals();
        deal(address(asset), address(protector), assets);
        ProtocolAction[] memory actions = new ProtocolAction[](3);
        actions[0] = _activateContract(VAULT_INDEX, abi.encode(address(vault)));
        actions[1] = _activateContract(0, hex"00");
        actions[2] = _stakeDaoDeposit(assets);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        assertEq(asset.allowance(address(protector), address(vault)), 0);
    }

    function _reportedBalance(address token) internal view returns (uint256 amount) {
        (IERC20Extended[] memory tokens, uint256[] memory amounts,) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << VAULT_INDEX));
        for (uint256 i; i < tokens.length; i++) {
            if (address(tokens[i]) == token) amount += amounts[i];
        }
    }

    // --- StakeDAO actions ---

    function _stakeDaoDeposit(uint256 amount) internal view returns (ProtocolAction memory action) {
        action.reader_index = READER_INDEX;
        action.contract_index = VAULT_INDEX;
        action.approved_tokens = new IERC20Extended[](1);
        action.approved_tokens[0] = asset;
        action.approved_amounts = new uint256[](1);
        action.approved_amounts[0] = amount;
        action.data = abi.encodeWithSignature("deposit(uint256,address)", amount, address(protector));
    }

    function _stakeDaoWithdraw(uint256 amount) internal view returns (ProtocolAction memory action) {
        action.reader_index = READER_INDEX;
        action.contract_index = VAULT_INDEX;
        action.data =
            abi.encodeWithSignature("withdraw(uint256,address,address)", amount, address(protector), address(protector));
    }

    function _stakeDaoClaimMain(address[] memory gauges) internal pure returns (ProtocolAction memory action) {
        action.reader_index = READER_INDEX;
        action.contract_index = 0;
        action.data = abi.encodeWithSelector(IAccountant.claim.selector, gauges, new bytes[](0));
    }

    function _stakeDaoClaimExtra(address[] memory rewards, address receiver)
        internal
        pure
        returns (ProtocolAction memory action)
    {
        action.reader_index = READER_INDEX;
        action.contract_index = VAULT_INDEX;
        action.data = abi.encodeWithSignature("claim(address[],address)", rewards, receiver);
    }
}
