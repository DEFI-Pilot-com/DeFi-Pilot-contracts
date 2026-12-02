// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {IAccountant} from "../../src/interfaces/stakeDAO/IAccountant.sol";
import {IRewardVault} from "../../src/interfaces/stakeDAO/IRewardVault.sol";
import {ProdReader2} from "../../src/protocolReaders/ProdReader2.sol";
import {ProtectorTestBase} from "../helpers/ProtectorTestBase.sol";

contract StakeDAOTest is ProtectorTestBase {
    // Arbitrum basket, sorted by address; feeds as in test/integration/CurveTest.t.sol
    address internal constant WE_ETH = 0x35751007a407ca6FEFfE80b3cB397736D2cf4dbe;
    address internal constant WST_ETH = 0x5979D7b546E38E414F7E9822514be443A4800529;
    address internal constant USDE = 0x5d3a1Ff2b6BAb83b63cd9AD0787074081a52ef34;
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant R_ETH = 0xEC70Dcb4A1EFa46b8F2D97C310C9c4790ba5ffA8;
    address internal constant USDT = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;

    address internal constant WE_ETH_FEED = 0xE141425bc1594b8039De6390db1cDaf4397EA22b;
    address internal constant WST_ETH_FEED = 0xb523AE262D20A936BC152e6023996e46FDC2A95D;
    address internal constant USDE_FEED = 0x88AC7Bca36567525A866138F03a6F6844868E0Bc;
    address internal constant WETH_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant USDC_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant R_ETH_FEED = 0xD6aB2298946840262FcC278fF31516D39fF611eF;
    address internal constant USDT_FEED = 0x3f3f5dF88dC9F13eac63DF89EC16ef6e7E25DdE7;

    address internal STAKEDAO_META_REGISTRY = ProtocolAddressesConfig.getArbitrumMainnetConfig().stakeDaoMetaRegistry;
    address internal CURVE_STABLESWAP_NG_FACTORY =
        ProtocolAddressesConfig.getArbitrumMainnetConfig().curveStableswapNgFactory;
    address internal STAKEDAO_ACCOUNTANT = ProtocolAddressesConfig.getArbitrumMainnetConfig().stakeDaoAccountant;
    // Stake DAO v2 vault on the listed StableSwap NG pool USDC/USDT0 (api.stakedao.org/api/strategies/v2/curve/42161.json,
    // as in test/fork/curve/StakeDaoFork.t.sol); its asset() is the pool itself
    address internal constant STAKEDAO_REWARD_VAULT = 0x5E162b4AC251599a218B0C37b4854E33a54fFCa7;
    address internal constant CURVE_POOL = 0x49b720F1Aab26260BEAec93A7BeB5BF2925b2A8F;

    uint8 internal constant USDC_INDEX = 4;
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
    }

    function test_PerformMultipleActions_StakeDAOStake() external {
        uint256 assets = 0.0001 ether;
        address vaultAsset = IRewardVault(STAKEDAO_REWARD_VAULT).asset();
        deal(vaultAsset, address(protector), assets);

        ProtocolAction[] memory activateActions = new ProtocolAction[](2);
        activateActions[0] = _activateContract(CURVE_POOL_INDEX, abi.encode(CURVE_POOL));
        activateActions[1] = _activateContract(STAKEDAO_VAULT_INDEX, abi.encode(STAKEDAO_REWARD_VAULT));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _stakeDaoStake(STAKEDAO_VAULT_INDEX, vaultAsset, assets);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(vaultAsset).balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(vaultAsset).allowance(address(protector), STAKEDAO_REWARD_VAULT), 0);
        assertGt(IRewardVault(STAKEDAO_REWARD_VAULT).balanceOf(address(protector)), 0);

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, _getActiveContractFlags());
        assertGt(_getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX), 0);
    }

    function test_PerformMultipleActions_StakeDAOUnstake() external {
        uint256 assets = 1 ether;
        address vaultAsset = IRewardVault(STAKEDAO_REWARD_VAULT).asset();
        deal(vaultAsset, address(protector), assets);

        ProtocolAction[] memory activateActions = new ProtocolAction[](2);
        activateActions[0] = _activateContract(CURVE_POOL_INDEX, abi.encode(CURVE_POOL));
        activateActions[1] = _activateContract(STAKEDAO_VAULT_INDEX, abi.encode(STAKEDAO_REWARD_VAULT));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory stakeActions = new ProtocolAction[](1);
        stakeActions[0] = _stakeDaoStake(STAKEDAO_VAULT_INDEX, vaultAsset, assets);
        vm.prank(PILOT);
        protector.performMultipleActions(stakeActions, new bytes(0));

        uint256 sharesBefore = IRewardVault(STAKEDAO_REWARD_VAULT).balanceOf(address(protector));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _stakeDaoUnstake(STAKEDAO_VAULT_INDEX, assets / 2);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertLt(IRewardVault(STAKEDAO_REWARD_VAULT).balanceOf(address(protector)), sharesBefore);
        assertGe(IERC20Extended(vaultAsset).balanceOf(address(protector)), assets / 2);
    }

    function test_PerformMultipleActions_StakeDAOClaim() external {
        uint256 assets = 0.0001 ether;
        address vaultAsset = IRewardVault(STAKEDAO_REWARD_VAULT).asset();
        address gauge = IRewardVault(STAKEDAO_REWARD_VAULT).gauge();
        address rewardToken = IAccountant(STAKEDAO_ACCOUNTANT).REWARD_TOKEN();
        deal(vaultAsset, address(protector), assets);

        ProtocolAction[] memory activateActions = new ProtocolAction[](3);
        activateActions[0] = _activateContract(CURVE_POOL_INDEX, abi.encode(CURVE_POOL));
        activateActions[1] = _activateContract(STAKEDAO_VAULT_INDEX, abi.encode(STAKEDAO_REWARD_VAULT));
        activateActions[2] = _activateContract(STAKEDAO_REWARDS_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory stakeActions = new ProtocolAction[](1);
        stakeActions[0] = _stakeDaoStake(STAKEDAO_VAULT_INDEX, vaultAsset, assets);
        vm.prank(PILOT);
        protector.performMultipleActions(stakeActions, new bytes(0));

        vm.warp(block.timestamp + 1 minutes);
        uint256 rewardBefore = IERC20Extended(rewardToken).balanceOf(address(protector));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _stakeDaoClaim(gauge);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertGt(IERC20Extended(rewardToken).balanceOf(address(protector)), rewardBefore);
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.action_lock_seconds = 1;
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(WST_ETH);
        config.tokens = new TokenConfig[](7);
        config.tokens[0] = _buildTokenConfig(WE_ETH, WE_ETH_FEED, false);
        config.tokens[1] = _buildTokenConfig(WST_ETH, WST_ETH_FEED, false);
        config.tokens[2] = _buildTokenConfig(USDE, USDE_FEED, true);
        config.tokens[3] = _buildTokenConfig(WETH, WETH_FEED, true);
        config.tokens[4] = _buildTokenConfig(USDC, USDC_FEED, true);
        config.tokens[5] = _buildTokenConfig(R_ETH, R_ETH_FEED, false);
        config.tokens[6] = _buildTokenConfig(USDT, USDT_FEED, true);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.native_wrapper = IERC20Extended(WETH);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(USDC);
    }

    function _buildTokenConfig(address token, address priceFeed, bool isUsdDenominated)
        internal
        view
        returns (TokenConfig memory)
    {
        return TokenConfig({
            token: IERC20Extended(token),
            token_decimals: IERC20Extended(token).decimals(),
            price_feed: IChainlinkAggregator(priceFeed),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(priceFeed).decimals(),
            is_usd_denominated: isUsdDenominated,
            is_synthetic: false
        });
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
            data: abi.encodeWithSelector(
                IRewardVault.withdraw.selector, amount, address(protector), address(protector)
            ),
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
