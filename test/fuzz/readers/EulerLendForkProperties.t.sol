// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtectorExtension, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IEVC} from "../../../src/interfaces/euler/IEVC.sol";
import {IEVault} from "../../../src/interfaces/euler/IEVault.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

interface IEVaultDebt {
    function debtOf(address account) external view returns (uint256);
}

/// forge-config: default.fuzz.runs = 10
contract EulerLendForkProperties is ProtectorTestBase {
    address internal constant WSTETH = 0x5979D7b546E38E414F7E9822514be443A4800529;
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant USDT = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;

    address internal constant WSTETH_USD_FEED = 0xb523AE262D20A936BC152e6023996e46FDC2A95D;
    address internal constant WETH_USD_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant USDC_USD_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant USDT_USD_FEED = 0x3f3f5dF88dC9F13eac63DF89EC16ef6e7E25DdE7;

    address internal constant EVAULT_USDT = 0xEE074ceB44adA094391B9C71A7Fb8ba6962D492c;
    address internal constant EVAULT_USDC = 0x44C10DA836d2aBe881b77bbB0b3DCE5f85C0C1Cc;

    address internal EULER_EVC = ProtocolAddressesConfig.getArbitrumMainnetConfig().eulerEVC;
    address internal EULER_EVAULT_FACTORY = ProtocolAddressesConfig.getArbitrumMainnetConfig().eulerEVaultFactory;

    uint8 internal constant EULER_USDT_VAULT_INDEX = 209;
    uint8 internal constant EULER_USDC_VAULT_INDEX = 210;

    ProdReader2 internal reader;
    address[2] internal eulerVaults = [EVAULT_USDT, EVAULT_USDC];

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
            address(0),
            address(0),
            EULER_EVC,
            EULER_EVAULT_FACTORY,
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
        deal(USDT, address(protector), 20_000e6);
        deal(USDC, address(protector), 5_000e6);

        ProtocolAction[] memory actions = new ProtocolAction[](4);
        actions[0] = _activateContract(EULER_USDT_VAULT_INDEX, abi.encode(EVAULT_USDT));
        actions[1] = _activateContract(EULER_USDC_VAULT_INDEX, abi.encode(EVAULT_USDC));
        actions[2] = _eulerEnableCollateral(EULER_USDT_VAULT_INDEX, EVAULT_USDT);
        actions[3] = _eulerEnableController(EULER_USDC_VAULT_INDEX, EVAULT_USDC);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function testFuzz_PerformMultipleActions_NavMatchesEulerAfterAnySequence(uint256 seed) external {
        for (uint256 step = 0; step < 6; step++) {
            uint256 randomWord = uint256(keccak256(abi.encode(seed, step)));
            uint256 operation = randomWord % 5;

            ProtocolAction[] memory actions = new ProtocolAction[](1);
            if (operation == 0) {
                uint256 walletBalance = IERC20Extended(USDT).balanceOf(address(protector));
                uint256 depositAmount = bound(randomWord >> 8, 1, walletBalance + 1);
                actions[0] = _eulerDeposit(EULER_USDT_VAULT_INDEX, EVAULT_USDT, depositAmount);
            } else if (operation == 1) {
                uint256 depositedAssets =
                    IEVault(EVAULT_USDT).convertToAssets(IEVault(EVAULT_USDT).balanceOf(address(protector)));
                uint256 withdrawAmount = bound(randomWord >> 8, 1, depositedAssets + 1);
                actions[0] = _eulerWithdraw(EULER_USDT_VAULT_INDEX, EVAULT_USDT, withdrawAmount);
            } else if (operation == 2) {
                uint256 shareBalance = IEVault(EVAULT_USDT).balanceOf(address(protector));
                uint256 redeemShares = bound(randomWord >> 8, 1, shareBalance + 1);
                actions[0] = _eulerRedeem(EULER_USDT_VAULT_INDEX, EVAULT_USDT, redeemShares);
            } else if (operation == 3) {
                uint256 borrowAmount = bound(randomWord >> 8, 1, 5_000e6);
                actions[0] = _eulerBorrow(EULER_USDC_VAULT_INDEX, EVAULT_USDC, borrowAmount);
            } else {
                uint256 debtBalance = IEVaultDebt(EVAULT_USDC).debtOf(address(protector));
                uint256 repayAmount = bound(randomWord >> 8, 1, debtBalance + 1);
                actions[0] = _eulerRepay(EULER_USDC_VAULT_INDEX, EVAULT_USDC, repayAmount);
            }

            vm.prank(PILOT);
            (bool success,) =
                address(protector).call(abi.encodeCall(ProtectorV2.performMultipleActions, (actions, new bytes(0))));
            string memory stepLabel = string.concat("step ", vm.toString(step), success ? " (accepted)" : " (refused)");

            for (uint256 i = 0; i < 2; i++) {
                uint8 slotIndex = i == 0 ? EULER_USDT_VAULT_INDEX : EULER_USDC_VAULT_INDEX;
                address vault = eulerVaults[i];
                (uint256 reportedAssets, uint256 reportedDebt) = _getReportedBalances(slotIndex, IEVault(vault).asset());

                assertEq(
                    reportedAssets,
                    IEVault(vault).convertToAssets(IEVault(vault).balanceOf(address(protector))),
                    string.concat("deposit differs from Euler vault ", vm.toString(vault), " after ", stepLabel)
                );
                assertEq(
                    reportedDebt,
                    IEVaultDebt(vault).debtOf(address(protector)),
                    string.concat("debt differs from Euler vault ", vm.toString(vault), " after ", stepLabel)
                );
                assertEq(
                    IERC20Extended(IEVault(vault).asset()).allowance(address(protector), vault),
                    0,
                    string.concat("allowance left to Euler vault ", vm.toString(vault), " after ", stepLabel)
                );
            }
            assertEq(
                protector.getMainTokenTotalBalance(),
                _getNavFromEuler(),
                string.concat("NAV differs from Euler balances after ", stepLabel)
            );

            vm.warp(block.timestamp + bound(randomWord >> 40, 1, 600));
            vm.roll(block.number + 1);
        }
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.tokens = new TokenConfig[](4);
        config.tokens[0] = _buildTokenConfig(WSTETH, WSTETH_USD_FEED);
        config.tokens[1] = _buildTokenConfig(WETH, WETH_USD_FEED);
        config.tokens[2] = _buildTokenConfig(USDC, USDC_USD_FEED);
        config.tokens[3] = _buildTokenConfig(USDT, USDT_USD_FEED);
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
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(priceFeed).decimals(),
            is_usd_denominated: true,
            is_synthetic: false
        });
    }

    function _getReportedBalances(uint8 slotIndex, address token)
        internal
        view
        returns (uint256 assetAmount, uint256 debtAmount)
    {
        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << slotIndex));
        for (uint256 i = 0; i < tokens.length; i++) {
            if (address(tokens[i]) != token) continue;
            if (isDebt[i]) debtAmount += amounts[i];
            else assetAmount += amounts[i];
        }
    }

    function _getNavFromEuler() internal view returns (int256 nav) {
        for (uint8 i = 0; i < protector.TOKEN_COUNT(); i++) {
            address token = address(protector.getToken(i).token);
            int256 netBalance = int256(IERC20Extended(token).balanceOf(address(protector)));
            if (token == WETH) netBalance += int256(address(protector).balance);
            for (uint256 j = 0; j < 2; j++) {
                if (IEVault(eulerVaults[j]).asset() != token) continue;
                netBalance += int256(
                    IEVault(eulerVaults[j]).convertToAssets(IEVault(eulerVaults[j]).balanceOf(address(protector)))
                );
                netBalance -= int256(IEVaultDebt(eulerVaults[j]).debtOf(address(protector)));
            }
            uint256 value = protector.getMainTokenValue(i, uint256(netBalance >= 0 ? netBalance : -netBalance));
            nav += netBalance >= 0 ? int256(value) : -int256(value);
        }
    }

    // --- Euler actions ---

    function _eulerEnableCollateral(uint8 slotIndex, address vault) internal view returns (ProtocolAction memory) {
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](1);
        items[0] = IEVC.BatchItem({
            targetContract: EULER_EVC,
            onBehalfOfAccount: address(0),
            value: 0,
            data: abi.encodeWithSelector(IEVC.enableCollateral.selector, address(protector), vault)
        });

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IEVC.batch.selector, items),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _eulerEnableController(uint8 slotIndex, address vault) internal view returns (ProtocolAction memory) {
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](1);
        items[0] = IEVC.BatchItem({
            targetContract: EULER_EVC,
            onBehalfOfAccount: address(0),
            value: 0,
            data: abi.encodeWithSelector(IEVC.enableController.selector, address(protector), vault)
        });

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IEVC.batch.selector, items),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _eulerDeposit(uint8 slotIndex, address vault, uint256 assets)
        internal
        view
        returns (ProtocolAction memory)
    {
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](1);
        items[0] = IEVC.BatchItem({
            targetContract: vault,
            onBehalfOfAccount: address(protector),
            value: 0,
            data: abi.encodeWithSelector(IEVault.deposit.selector, assets, address(protector))
        });

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(IEVault(vault).asset());
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = assets;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IEVC.batch.selector, items),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _eulerWithdraw(uint8 slotIndex, address vault, uint256 assets)
        internal
        view
        returns (ProtocolAction memory)
    {
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](1);
        items[0] = IEVC.BatchItem({
            targetContract: vault,
            onBehalfOfAccount: address(protector),
            value: 0,
            data: abi.encodeWithSelector(IEVault.withdraw.selector, assets, address(protector), address(protector))
        });

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IEVC.batch.selector, items),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _eulerRedeem(uint8 slotIndex, address vault, uint256 shares)
        internal
        view
        returns (ProtocolAction memory)
    {
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](1);
        items[0] = IEVC.BatchItem({
            targetContract: vault,
            onBehalfOfAccount: address(protector),
            value: 0,
            data: abi.encodeWithSelector(IEVault.redeem.selector, shares, address(protector), address(protector))
        });

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IEVC.batch.selector, items),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _eulerBorrow(uint8 slotIndex, address vault, uint256 assets)
        internal
        view
        returns (ProtocolAction memory)
    {
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](1);
        items[0] = IEVC.BatchItem({
            targetContract: vault,
            onBehalfOfAccount: address(protector),
            value: 0,
            data: abi.encodeWithSelector(IEVault.borrow.selector, assets, address(protector))
        });

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IEVC.batch.selector, items),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _eulerRepay(uint8 slotIndex, address vault, uint256 assets)
        internal
        view
        returns (ProtocolAction memory)
    {
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](1);
        items[0] = IEVC.BatchItem({
            targetContract: vault,
            onBehalfOfAccount: address(protector),
            value: 0,
            data: abi.encodeWithSelector(IEVault.repay.selector, assets, address(protector))
        });

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(IEVault(vault).asset());
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = assets;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IEVC.batch.selector, items),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
