// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IMorphoVault} from "../../src/interfaces/morpho/IMorphoVault.sol";
import {ProdReader1} from "../../src/protocolReaders/ProdReader1.sol";
import {ProtectorTestBase} from "../helpers/ProtectorTestBase.sol";

contract MorphoEarnTest is ProtectorTestBase {
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant WSTETH = 0x5979D7b546E38E414F7E9822514be443A4800529;

    address internal constant WETH_USD_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant USDC_USD_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant WSTETH_USD_FEED = 0xb523AE262D20A936BC152e6023996e46FDC2A95D;

    address internal MORPHO_BLUE = ProtocolAddressesConfig.getArbitrumMainnetConfig().morphoMarket;
    address internal MORPHO_VAULT_V2_FACTORY =
        ProtocolAddressesConfig.getArbitrumMainnetConfig().morphoVaultV2Factory;

    address internal constant MORPHO_USDC_VAULT_V2 = 0x5837e4189819637853a357aF36650902347F5e73;

    uint8 internal constant USDC_INDEX = 2;
    uint8 internal constant MORPHO_EARN_INDEX = 45;

    ProdReader1 internal reader;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"));

        reader = new ProdReader1(
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            MORPHO_BLUE,
            MORPHO_VAULT_V2_FACTORY,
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
            address(0),
            address(0),
            address(0)
        );

        protector = new ProtectorV2(_buildConfigWithReader());
    }

    function test_PerformMultipleActions_MorphoEarnV2Deposit() external {
        uint256 depositAmount = 100 * 1e6;
        deal(USDC, address(protector), depositAmount);

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(MORPHO_EARN_INDEX, abi.encode(MORPHO_USDC_VAULT_V2));
        actions[1] = _morphoEarnDeposit(MORPHO_EARN_INDEX, MORPHO_USDC_VAULT_V2, depositAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertApproxEqAbs(uint256(usdcBalance), depositAmount, 1);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(USDC).allowance(address(protector), MORPHO_USDC_VAULT_V2), 0);
        assertGt(IERC20Extended(MORPHO_USDC_VAULT_V2).balanceOf(address(protector)), 0);
    }

    function test_PerformMultipleActions_MorphoEarnV2Withdraw() external {
        uint256 depositAmount = 100 * 1e6;
        uint256 withdrawAmount = 50 * 1e6;
        deal(USDC, address(protector), depositAmount);

        ProtocolAction[] memory depositActions = new ProtocolAction[](2);
        depositActions[0] = _activateContract(MORPHO_EARN_INDEX, abi.encode(MORPHO_USDC_VAULT_V2));
        depositActions[1] = _morphoEarnDeposit(MORPHO_EARN_INDEX, MORPHO_USDC_VAULT_V2, depositAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(depositActions, new bytes(0));

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _morphoEarnWithdraw(MORPHO_EARN_INDEX, withdrawAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), withdrawAmount);
        assertApproxEqAbs(uint256(usdcBalance), depositAmount - withdrawAmount, 1);
        assertGt(IERC20Extended(MORPHO_USDC_VAULT_V2).balanceOf(address(protector)), 0);
    }

    function test_PerformMultipleActions_MorphoEarnV2RedeemMax() external {
        uint256 depositAmount = 100 * 1e6;
        deal(USDC, address(protector), depositAmount);

        ProtocolAction[] memory depositActions = new ProtocolAction[](2);
        depositActions[0] = _activateContract(MORPHO_EARN_INDEX, abi.encode(MORPHO_USDC_VAULT_V2));
        depositActions[1] = _morphoEarnDeposit(MORPHO_EARN_INDEX, MORPHO_USDC_VAULT_V2, depositAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(depositActions, new bytes(0));

        uint256 shares = IERC20Extended(MORPHO_USDC_VAULT_V2).balanceOf(address(protector));

        ProtocolAction[] memory redeemActions = new ProtocolAction[](1);
        redeemActions[0] = _morphoEarnRedeem(MORPHO_EARN_INDEX, shares);

        vm.prank(PILOT);
        protector.performMultipleActions(redeemActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertEq(IERC20Extended(MORPHO_USDC_VAULT_V2).balanceOf(address(protector)), 0);
        assertEq(usdcBalance, 0);
        assertApproxEqAbs(IERC20Extended(USDC).balanceOf(address(protector)), depositAmount, 1);
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;

        config.tokens = new TokenConfig[](3);
        config.tokens[0] = TokenConfig({
            token: IERC20Extended(WSTETH),
            token_decimals: IERC20Extended(WSTETH).decimals(),
            price_feed: IChainlinkAggregator(WSTETH_USD_FEED),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(WSTETH_USD_FEED).decimals(),
            is_usd_denominated: true,
            is_synthetic: false
        });
        config.tokens[1] = TokenConfig({
            token: IERC20Extended(WETH),
            token_decimals: IERC20Extended(WETH).decimals(),
            price_feed: IChainlinkAggregator(WETH_USD_FEED),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(WETH_USD_FEED).decimals(),
            is_usd_denominated: true,
            is_synthetic: false
        });
        config.tokens[2] = TokenConfig({
            token: IERC20Extended(USDC),
            token_decimals: IERC20Extended(USDC).decimals(),
            price_feed: IChainlinkAggregator(USDC_USD_FEED),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(USDC_USD_FEED).decimals(),
            is_usd_denominated: true,
            is_synthetic: false
        });

        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
    }

    // --- Morpho Earn actions ---

    function _morphoEarnDeposit(uint8 vaultIndex, address vault, uint256 assets)
        internal
        view
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(IMorphoVault(vault).asset());
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = assets;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: vaultIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IMorphoVault.deposit.selector, assets, address(protector)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _morphoEarnWithdraw(uint8 vaultIndex, uint256 assets) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: vaultIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IMorphoVault.withdraw.selector, assets, address(protector), address(protector)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _morphoEarnRedeem(uint8 vaultIndex, uint256 shares) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: vaultIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IMorphoVault.redeem.selector, shares, address(protector), address(protector)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
