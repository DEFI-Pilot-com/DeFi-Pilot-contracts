// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {IFToken} from "../../src/interfaces/fluid/IFToken.sol";
import {ProdReader2} from "../../src/protocolReaders/ProdReader2.sol";
import {ProtectorTestBase} from "../helpers/ProtectorTestBase.sol";

contract FluidFTokenTest is ProtectorTestBase {
    address internal constant WST_ETH = 0x5979D7b546E38E414F7E9822514be443A4800529;
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant WE_ETH = 0x35751007a407ca6FEFfE80b3cB397736D2cf4dbe;
    address internal constant USDT = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;
    address internal constant USDE = 0x5d3a1Ff2b6BAb83b63cd9AD0787074081a52ef34;

    address internal constant WST_ETH_FEED = 0xb523AE262D20A936BC152e6023996e46FDC2A95D;
    address internal constant WETH_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant USDC_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant WE_ETH_FEED = 0xE141425bc1594b8039De6390db1cDaf4397EA22b;
    address internal constant USDT_FEED = 0x3f3f5dF88dC9F13eac63DF89EC16ef6e7E25DdE7;
    address internal constant USDE_FEED = 0x88AC7Bca36567525A866138F03a6F6844868E0Bc;

    address internal FLUID_LENDING_RESOLVER = ProtocolAddressesConfig.getArbitrumMainnetConfig().fluidLendingResolver;
    address internal FLUID_VAULT_RESOLVER = ProtocolAddressesConfig.getArbitrumMainnetConfig().fluidVaultResolver;
    address internal constant FLUID_FTOKEN_USDC = 0x1A996cb54bb95462040408C06122D45D6Cdb6096;
    address internal constant FLUID_FTOKEN_ETH = 0x45Df0656F8aDf017590009d2f1898eeca4F0a205;

    uint8 internal constant WE_ETH_INDEX = 0;
    uint8 internal constant WST_ETH_INDEX = 1;
    uint8 internal constant USDE_INDEX = 2;
    uint8 internal constant WETH_INDEX = 3;
    uint8 internal constant USDC_INDEX = 4;
    uint8 internal constant USDT_INDEX = 5;

    uint8 internal constant FTOKEN_USDC_INDEX = 169;
    uint8 internal constant FTOKEN_ETH_INDEX = 170;

    ProdReader2 internal reader;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"));

        reader = new ProdReader2(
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
            FLUID_LENDING_RESOLVER,
            FLUID_VAULT_RESOLVER,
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

    function test_PerformMultipleActions_FluidFTokenDeposit() external {
        uint256 amountIn = 1000 * 1e6;
        deal(USDC, address(protector), amountIn);

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(FTOKEN_USDC_INDEX, abi.encode(FLUID_FTOKEN_USDC));
        actions[1] = _fluidDeposit(FTOKEN_USDC_INDEX, FLUID_FTOKEN_USDC, amountIn);

        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertGt(IFToken(FLUID_FTOKEN_USDC).balanceOf(address(protector)), 0, "no fToken shares minted");
        assertGt(_getNetReaderBalance(USDC_INDEX), 0, "reader USDC balance missing");
        assertEq(IERC20Extended(USDC).allowance(address(protector), FLUID_FTOKEN_USDC), 0);
    }

    function test_PerformMultipleActions_FluidFTokenWithdraw() external {
        uint256 amountIn = 1000 * 1e6;
        deal(USDC, address(protector), amountIn);

        ProtocolAction[] memory depositActions = new ProtocolAction[](2);
        depositActions[0] = _activateContract(FTOKEN_USDC_INDEX, abi.encode(FLUID_FTOKEN_USDC));
        depositActions[1] = _fluidDeposit(FTOKEN_USDC_INDEX, FLUID_FTOKEN_USDC, amountIn);

        vm.prank(PILOT);
        protector.performMultipleActions(depositActions, new bytes(0));

        uint256 sharesBefore = IFToken(FLUID_FTOKEN_USDC).balanceOf(address(protector));
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _fluidWithdraw(FTOKEN_USDC_INDEX, amountIn / 2);

        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));

        assertLt(IFToken(FLUID_FTOKEN_USDC).balanceOf(address(protector)), sharesBefore, "fToken shares not burned");
        assertGt(IERC20Extended(USDC).balanceOf(address(protector)), usdcBefore, "USDC not received");
        assertGt(_getNetReaderBalance(USDC_INDEX), 0, "reader USDC balance missing");
    }

    function test_PerformMultipleActions_FluidFTokenWithdrawMax() external {
        uint256 amountIn = 1000 * 1e6;
        deal(USDC, address(protector), amountIn);

        ProtocolAction[] memory depositActions = new ProtocolAction[](2);
        depositActions[0] = _activateContract(FTOKEN_USDC_INDEX, abi.encode(FLUID_FTOKEN_USDC));
        depositActions[1] = _fluidDeposit(FTOKEN_USDC_INDEX, FLUID_FTOKEN_USDC, amountIn);

        vm.prank(PILOT);
        protector.performMultipleActions(depositActions, new bytes(0));

        uint256 sharesBefore = IFToken(FLUID_FTOKEN_USDC).balanceOf(address(protector));
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));
        require(sharesBefore > 0, "no shares minted");

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _fluidWithdraw(FTOKEN_USDC_INDEX, type(uint256).max);

        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));

        uint256 sharesAfter = IFToken(FLUID_FTOKEN_USDC).balanceOf(address(protector));

        assertLt(sharesAfter, sharesBefore, "fToken shares not burned");
        assertLe(sharesAfter, 1, "residual shares too high");
        assertGt(IERC20Extended(USDC).balanceOf(address(protector)), usdcBefore, "USDC not received");
        assertEq(_getNetReaderBalance(USDC_INDEX), 0, "reader USDC balance not cleared");
    }

    function test_PerformMultipleActions_FluidFTokenNativeDeposit() external {
        uint256 amountIn = 0.01 ether;
        deal(address(protector), amountIn);

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(FTOKEN_ETH_INDEX, abi.encode(FLUID_FTOKEN_ETH));
        actions[1] = _fluidDepositNative(FTOKEN_ETH_INDEX, amountIn);

        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertGt(IFToken(FLUID_FTOKEN_ETH).balanceOf(address(protector)), 0, "no fToken shares minted");
        assertGt(_getNetReaderBalance(WETH_INDEX), 0, "reader WETH balance missing");
    }

    function test_PerformMultipleActions_FluidFTokenNativeWithdraw() external {
        uint256 amountIn = 0.02 ether;
        deal(address(protector), amountIn);

        ProtocolAction[] memory depositActions = new ProtocolAction[](2);
        depositActions[0] = _activateContract(FTOKEN_ETH_INDEX, abi.encode(FLUID_FTOKEN_ETH));
        depositActions[1] = _fluidDepositNative(FTOKEN_ETH_INDEX, amountIn);

        vm.prank(PILOT);
        protector.performMultipleActions(depositActions, new bytes(0));

        uint256 sharesBefore = IFToken(FLUID_FTOKEN_ETH).balanceOf(address(protector));
        uint256 protectorEthBefore = address(protector).balance;

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _fluidWithdrawNative(FTOKEN_ETH_INDEX, amountIn / 2);

        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));

        assertLt(IFToken(FLUID_FTOKEN_ETH).balanceOf(address(protector)), sharesBefore, "fToken shares not burned");
        assertGt(address(protector).balance, protectorEthBefore, "native not received");
        assertGt(_getNetReaderBalance(WETH_INDEX), 0, "reader WETH balance missing");
    }

    function test_PerformMultipleActions_FluidFTokenNativeWithdrawMax() external {
        uint256 amountIn = 0.02 ether;
        deal(address(protector), amountIn);

        ProtocolAction[] memory depositActions = new ProtocolAction[](2);
        depositActions[0] = _activateContract(FTOKEN_ETH_INDEX, abi.encode(FLUID_FTOKEN_ETH));
        depositActions[1] = _fluidDepositNative(FTOKEN_ETH_INDEX, amountIn);

        vm.prank(PILOT);
        protector.performMultipleActions(depositActions, new bytes(0));

        uint256 sharesBefore = IFToken(FLUID_FTOKEN_ETH).balanceOf(address(protector));
        uint256 protectorEthBefore = address(protector).balance;
        require(sharesBefore > 0, "no shares minted");

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _fluidWithdrawNative(FTOKEN_ETH_INDEX, type(uint256).max);

        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));

        uint256 sharesAfter = IFToken(FLUID_FTOKEN_ETH).balanceOf(address(protector));

        assertLt(sharesAfter, sharesBefore, "fToken shares not burned");
        assertLe(sharesAfter, 1, "residual shares too high");
        assertGt(address(protector).balance, protectorEthBefore, "native not received");
        assertEq(_getNetReaderBalance(WETH_INDEX), 0, "reader WETH balance not cleared");
    }

    function _getNetReaderBalance(uint8 tokenIndex) internal view returns (int256) {
        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        return _getNetProtocolBalance(tokens, amounts, isDebt, tokenIndex);
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(WST_ETH);
        config.action_balance_rounding_limit = 1e15;
        config.action_balance_delta_limit = 1e16;
        config.action_lock_seconds = 1;

        config.tokens = new TokenConfig[](6);
        config.tokens[WST_ETH_INDEX] = TokenConfig({
            token: IERC20Extended(WST_ETH),
            token_decimals: IERC20Extended(WST_ETH).decimals(),
            price_feed: IChainlinkAggregator(WST_ETH_FEED),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(WST_ETH_FEED).decimals(),
            is_usd_denominated: false,
            is_synthetic: false
        });
        config.tokens[WETH_INDEX] = TokenConfig({
            token: IERC20Extended(WETH),
            token_decimals: IERC20Extended(WETH).decimals(),
            price_feed: IChainlinkAggregator(WETH_FEED),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(WETH_FEED).decimals(),
            is_usd_denominated: true,
            is_synthetic: false
        });
        config.tokens[USDC_INDEX] = TokenConfig({
            token: IERC20Extended(USDC),
            token_decimals: IERC20Extended(USDC).decimals(),
            price_feed: IChainlinkAggregator(USDC_FEED),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(USDC_FEED).decimals(),
            is_usd_denominated: true,
            is_synthetic: false
        });
        config.tokens[WE_ETH_INDEX] = TokenConfig({
            token: IERC20Extended(WE_ETH),
            token_decimals: IERC20Extended(WE_ETH).decimals(),
            price_feed: IChainlinkAggregator(WE_ETH_FEED),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(WE_ETH_FEED).decimals(),
            is_usd_denominated: false,
            is_synthetic: false
        });
        config.tokens[USDT_INDEX] = TokenConfig({
            token: IERC20Extended(USDT),
            token_decimals: IERC20Extended(USDT).decimals(),
            price_feed: IChainlinkAggregator(USDT_FEED),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(USDT_FEED).decimals(),
            is_usd_denominated: true,
            is_synthetic: false
        });
        config.tokens[USDE_INDEX] = TokenConfig({
            token: IERC20Extended(USDE),
            token_decimals: IERC20Extended(USDE).decimals(),
            price_feed: IChainlinkAggregator(USDE_FEED),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(USDE_FEED).decimals(),
            is_usd_denominated: true,
            is_synthetic: false
        });

        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[READER_INDEX] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[READER_INDEX] = bytes32(type(uint256).max);
        config.native_wrapper = IERC20Extended(WETH);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(USDC);
    }

    // --- Fluid fToken actions ---

    function _fluidDeposit(uint8 slotIndex, address fToken, uint256 assets) internal view returns (ProtocolAction memory) {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(IFToken(fToken).asset());
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = assets;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature("deposit(uint256,address,uint256)", assets, address(protector), uint256(0)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _fluidWithdraw(uint8 slotIndex, uint256 assets) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "withdraw(uint256,address,address,uint256)",
                assets,
                address(protector),
                address(protector),
                type(uint256).max
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _fluidDepositNative(uint8 slotIndex, uint256 amount) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: amount,
            data: abi.encodeWithSignature("depositNative(address,uint256)", address(protector), uint256(0)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _fluidWithdrawNative(uint8 slotIndex, uint256 assets) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "withdrawNative(uint256,address,address,uint256)",
                assets,
                address(protector),
                address(protector),
                type(uint256).max
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
