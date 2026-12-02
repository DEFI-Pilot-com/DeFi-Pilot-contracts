// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {IRewardContract} from "../../../src/interfaces/convex/IRewardContract.sol";
import {IStaker} from "../../../src/interfaces/convex/IStaker.sol";
import {IRewardVault} from "../../../src/interfaces/stakeDAO/IRewardVault.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";

contract CurveConvexRoundingForkTest is ProtectorTestBase {
    address internal constant WBTC = 0x2f2a2543B76A4166549F7aaB2e75Bef0aefC5B0f;
    address internal constant CRVUSD = 0x498Bf2B1e120FeD3ad3D42EA2165E9b73f99C1e5;
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant WST_ETH = 0x5979D7b546E38E414F7E9822514be443A4800529;
    address internal constant USDT = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;
    address internal constant USDC_E = 0xFF970A61A04b1cA14834A43f5dE4533eBDDB5CC8;
    address internal constant STABLE_POOL = 0x7f90122BF0700F9E7e1F688fe926940E8839F353;
    address internal constant STABLE_REWARD_POOL = 0x971E732B5c91A59AEa8aa5B0c763E6d648362CF8;
    address internal constant STAKEDAO_POOL = 0xec090cf6DD891D2d014beA6edAda6e05E025D93d;
    address internal constant STAKEDAO_VAULT = 0x62803FD2B4AcA206f7D96c32d0f89897c653357D;
    address internal constant CURVE_POOL = 0x82670f35306253222F8a165869B28c64739ac62e;
    address internal constant REWARD_POOL = 0x5d11C85949C43119B677758D015ace29A3eB9db0;
    uint256 internal constant PID = 20;
    uint8 internal constant CURVE_INDEX = 1;
    uint8 internal constant CONVEX_INDEX = 33;

    function test_PerformMultipleActions_TricryptoNgHalfUnstakePreservesNav() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"), 525_656_344);
        ProtocolAddressesConfig.Dev1ReaderConfig memory endpoints = ProtocolAddressesConfig.getArbitrumMainnetConfig();
        ProdReader2 reader = _deployReader();

        Config memory config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(USDC);
        config.action_lock_seconds = 1;
        config.tokens = new TokenConfig[](4);
        config.tokens[0] = _tokenConfig(WBTC, 0x6ce185860a4963106506C203335A2910413708e9);
        config.tokens[1] = _tokenConfig(CRVUSD, address(new MockPriceFeed(1e8, 8)));
        config.tokens[2] = _tokenConfig(WETH, 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612);
        config.tokens[3] = _tokenConfig(USDC, 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        protector = new ProtectorV2(config);

        uint256 lpAmount = 481_561_964_742_852_216;
        deal(CURVE_POOL, address(protector), lpAmount);
        ProtocolAction[] memory preparation = new ProtocolAction[](2);
        preparation[0] = _activateContract(CURVE_INDEX, abi.encode(CURVE_POOL));
        preparation[1] = _activateContract(CONVEX_INDEX, abi.encode(PID));
        vm.prank(PILOT);
        protector.performMultipleActions(preparation, new bytes(0));

        ProtocolAction[] memory stake = new ProtocolAction[](1);
        stake[0] = _convexStake(CONVEX_INDEX, PID, CURVE_POOL, lpAmount);
        vm.prank(PILOT);
        protector.performMultipleActions(stake, new bytes(0));
        assertEq(IERC20Extended(REWARD_POOL).balanceOf(address(protector)), lpAmount);
        assertEq(IERC20Extended(CURVE_POOL).balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(CURVE_POOL).allowance(address(protector), endpoints.convexBooster), 0);
        int256 navBefore = protector.getMainTokenTotalBalance();
        (, uint256 accumulatedBefore) = protector.accumulated_total_decrease();
        (IERC20Extended[] memory tokensBefore, uint256[] memory amountsBefore, bool[] memory debtsBefore) =
            reader.getTokenBalances(protector, _getActiveContractFlags());

        ProtocolAction[] memory withdrawal = new ProtocolAction[](1);
        withdrawal[0] = _convexUnstake(CONVEX_INDEX, lpAmount / 2);
        vm.prank(PILOT);
        protector.performMultipleActions(withdrawal, new bytes(0));

        assertEq(IERC20Extended(REWARD_POOL).balanceOf(address(protector)), lpAmount / 2);
        assertEq(IERC20Extended(CURVE_POOL).balanceOf(address(protector)), lpAmount / 2);
        assertEq(protector.getMainTokenTotalBalance(), navBefore);
        (, uint256 accumulatedAfter) = protector.accumulated_total_decrease();
        assertEq(accumulatedAfter, accumulatedBefore);
        (IERC20Extended[] memory tokensAfter, uint256[] memory amountsAfter, bool[] memory debtsAfter) =
            reader.getTokenBalances(protector, _getActiveContractFlags());
        assertEq(amountsAfter, amountsBefore);
        assertEq(debtsAfter, debtsBefore);
        assertEq(tokensAfter.length, tokensBefore.length);
        for (uint256 i; i < tokensBefore.length; i++) {
            assertEq(address(tokensAfter[i]), address(tokensBefore[i]));
        }
        assertEq(IERC20Extended(CURVE_POOL).allowance(address(protector), endpoints.convexBooster), 0);
    }

    function test_PerformMultipleActions_StableswapUnstakePreservesNavAndLossBudget() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"), 525_650_000);
        ProdReader2 reader = _deployReader();
        Config memory config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(WST_ETH);
        config.action_lock_seconds = 1;
        config.tokens = new TokenConfig[](5);
        config.tokens[0] = _tokenConfig(WST_ETH, 0xb523AE262D20A936BC152e6023996e46FDC2A95D);
        config.tokens[0].is_usd_denominated = false;
        config.tokens[1] = _tokenConfig(WETH, 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612);
        config.tokens[2] = _tokenConfig(USDC, 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3);
        config.tokens[3] = _tokenConfig(USDT, 0x3f3f5dF88dC9F13eac63DF89EC16ef6e7E25DdE7);
        config.tokens[4] = _tokenConfig(USDC_E, 0x88AC7Bca36567525A866138F03a6F6844868E0Bc);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        protector = new ProtectorV2(config);

        deal(USDC_E, address(protector), 100e6);
        ProtocolAction[] memory preparation = new ProtocolAction[](3);
        preparation[0] = _activateContract(9, abi.encode(STABLE_POOL));
        preparation[1] = _curveAddLiquidityTwo(9, 100e6);
        preparation[2] = _activateContract(41, abi.encode(uint256(7)));
        vm.prank(PILOT);
        protector.performMultipleActions(preparation, new bytes(0));

        uint256 lpAmount = IERC20Extended(STABLE_POOL).balanceOf(address(protector));
        assertGt(lpAmount, 0);
        ProtocolAction[] memory stake = new ProtocolAction[](1);
        stake[0] = _convexStake(41, 7, STABLE_POOL, lpAmount);
        vm.prank(PILOT);
        protector.performMultipleActions(stake, new bytes(0));
        assertEq(IERC20Extended(STABLE_REWARD_POOL).balanceOf(address(protector)), lpAmount);
        assertEq(IERC20Extended(STABLE_POOL).balanceOf(address(protector)), 0);

        int256 navBefore = protector.getMainTokenTotalBalance();
        (, uint256 accumulatedBefore) = protector.accumulated_total_decrease();
        (IERC20Extended[] memory tokensBefore, uint256[] memory amountsBefore, bool[] memory debtsBefore) =
            reader.getTokenBalances(protector, _getActiveContractFlags());
        uint256[3] memory withdrawals = [lpAmount / 2, lpAmount / 3, lpAmount - lpAmount / 2 - lpAmount / 3];
        uint256 withdrawn;
        for (uint256 step; step < withdrawals.length; step++) {
            ProtocolAction[] memory actions = new ProtocolAction[](1);
            actions[0] = _convexUnstake(41, withdrawals[step]);
            vm.prank(PILOT);
            protector.performMultipleActions(actions, new bytes(0));
            withdrawn += withdrawals[step];

            assertEq(IERC20Extended(STABLE_POOL).balanceOf(address(protector)), withdrawn);
            assertEq(IERC20Extended(STABLE_REWARD_POOL).balanceOf(address(protector)), lpAmount - withdrawn);
            assertEq(protector.getMainTokenTotalBalance(), navBefore);
            (, uint256 accumulatedAfter) = protector.accumulated_total_decrease();
            assertEq(accumulatedAfter, accumulatedBefore);
            (IERC20Extended[] memory tokensAfter, uint256[] memory amountsAfter, bool[] memory debtsAfter) =
                reader.getTokenBalances(protector, _getActiveContractFlags());
            assertEq(amountsAfter, amountsBefore);
            assertEq(debtsAfter, debtsBefore);
            assertEq(tokensAfter.length, tokensBefore.length);
            for (uint256 i; i < tokensBefore.length; i++) {
                assertEq(address(tokensAfter[i]), address(tokensBefore[i]));
            }
        }
        assertEq(
            IERC20Extended(STABLE_POOL).allowance(
                address(protector), ProtocolAddressesConfig.getArbitrumMainnetConfig().convexBooster
            ),
            0
        );
    }

    function test_PerformMultipleActions_StakeDaoCurveUnstakePreservesNavAndLossBudget() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"), 525_650_000);
        ProdReader2 reader = _deployReader();
        Config memory config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(USDC);
        config.action_lock_seconds = 1;
        config.tokens = new TokenConfig[](3);
        config.tokens[0] = _tokenConfig(CRVUSD, address(new MockPriceFeed(1e8, 8)));
        config.tokens[1] = _tokenConfig(WETH, 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612);
        config.tokens[2] = _tokenConfig(USDC, 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        protector = new ProtectorV2(config);

        uint256 lpAmount = 100e18;
        deal(STAKEDAO_POOL, address(protector), lpAmount);
        ProtocolAction[] memory preparation = new ProtocolAction[](2);
        preparation[0] = _activateContract(CURVE_INDEX, abi.encode(STAKEDAO_POOL));
        preparation[1] = _activateContract(97, abi.encode(STAKEDAO_VAULT));
        vm.prank(PILOT);
        protector.performMultipleActions(preparation, new bytes(0));

        int256 navBefore = protector.getMainTokenTotalBalance();
        (IERC20Extended[] memory tokensBefore, uint256[] memory amountsBefore, bool[] memory debtsBefore) =
            reader.getTokenBalances(protector, _getActiveContractFlags());
        (, uint256 accumulatedBefore) = protector.accumulated_total_decrease();
        ProtocolAction[] memory stake = new ProtocolAction[](1);
        stake[0] = _stakeDaoDeposit(lpAmount);
        vm.prank(PILOT);
        protector.performMultipleActions(stake, new bytes(0));
        assertEq(
            IRewardVault(STAKEDAO_VAULT).convertToAssets(IRewardVault(STAKEDAO_VAULT).balanceOf(address(protector))),
            lpAmount
        );
        assertEq(IERC20Extended(STAKEDAO_POOL).balanceOf(address(protector)), 0);
        assertEq(protector.getMainTokenTotalBalance(), navBefore);

        ProtocolAction[] memory withdrawal = new ProtocolAction[](1);
        withdrawal[0] = _stakeDaoWithdraw(lpAmount / 2);
        vm.prank(PILOT);
        protector.performMultipleActions(withdrawal, new bytes(0));

        assertEq(
            IRewardVault(STAKEDAO_VAULT).convertToAssets(IRewardVault(STAKEDAO_VAULT).balanceOf(address(protector))),
            lpAmount / 2
        );
        assertEq(IERC20Extended(STAKEDAO_POOL).balanceOf(address(protector)), lpAmount / 2);
        assertEq(protector.getMainTokenTotalBalance(), navBefore);
        (, uint256 accumulatedAfter) = protector.accumulated_total_decrease();
        assertEq(accumulatedAfter, accumulatedBefore);
        (IERC20Extended[] memory tokensAfter, uint256[] memory amountsAfter, bool[] memory debtsAfter) =
            reader.getTokenBalances(protector, _getActiveContractFlags());
        assertEq(amountsAfter, amountsBefore);
        assertEq(debtsAfter, debtsBefore);
        assertEq(tokensAfter.length, tokensBefore.length);
        for (uint256 i; i < tokensBefore.length; i++) {
            assertEq(address(tokensAfter[i]), address(tokensBefore[i]));
        }
        assertEq(IERC20Extended(STAKEDAO_POOL).allowance(address(protector), STAKEDAO_VAULT), 0);
    }

    function _deployReader() internal returns (ProdReader2) {
        ProtocolAddressesConfig.Dev1ReaderConfig memory endpoints = ProtocolAddressesConfig.getArbitrumMainnetConfig();
        return new ProdReader2(
            endpoints.curveMetaRegistry,
            endpoints.curveStableswapNgFactory,
            endpoints.convexMetaRegistry,
            endpoints.convexBooster,
            endpoints.stakeDaoMetaRegistry,
            endpoints.stakeDaoAccountant,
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
    }

    function _tokenConfig(address token, address feed) internal view returns (TokenConfig memory) {
        return TokenConfig({
            token: IERC20Extended(token),
            token_decimals: IERC20Extended(token).decimals(),
            price_feed: IChainlinkAggregator(feed),
            heartbeat_minutes: type(uint16).max,
            feed_decimals: IChainlinkAggregator(feed).decimals(),
            is_usd_denominated: true,
            is_synthetic: false
        });
    }

    // --- Convex actions ---

    function _convexStake(uint8 slotIndex, uint256 pid, address lpToken, uint256 amount)
        internal
        pure
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory tokens = new IERC20Extended[](1);
        tokens[0] = IERC20Extended(lpToken);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = amount;
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: tokens,
            approved_amounts: amounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IStaker.deposit.selector, pid, amount),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _convexUnstake(uint8 slotIndex, uint256 amount) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IRewardContract.withdraw.selector, amount, false),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    // --- Curve actions ---

    function _curveAddLiquidityTwo(uint8 slotIndex, uint256 amount)
        internal
        pure
        returns (ProtocolAction memory action)
    {
        action.reader_index = READER_INDEX;
        action.contract_index = slotIndex;
        action.approved_tokens = new IERC20Extended[](2);
        action.approved_tokens[0] = IERC20Extended(USDC_E);
        action.approved_tokens[1] = IERC20Extended(USDT);
        action.approved_amounts = new uint256[](2);
        action.approved_amounts[0] = amount;
        action.data = abi.encodeWithSignature("add_liquidity(uint256[2],uint256)", [amount, uint256(0)], uint256(0));
    }

    // --- StakeDAO actions ---

    function _stakeDaoDeposit(uint256 amount) internal view returns (ProtocolAction memory action) {
        action.reader_index = READER_INDEX;
        action.contract_index = 97;
        action.approved_tokens = new IERC20Extended[](1);
        action.approved_tokens[0] = IERC20Extended(STAKEDAO_POOL);
        action.approved_amounts = new uint256[](1);
        action.approved_amounts[0] = amount;
        action.data = abi.encodeWithSignature("deposit(uint256,address)", amount, address(protector));
    }

    function _stakeDaoWithdraw(uint256 amount) internal view returns (ProtocolAction memory action) {
        action.reader_index = READER_INDEX;
        action.contract_index = 97;
        action.data =
            abi.encodeWithSignature("withdraw(uint256,address,address)", amount, address(protector), address(protector));
    }
}
