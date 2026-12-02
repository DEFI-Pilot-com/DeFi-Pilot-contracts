// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtectorExtension, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IMorphoVault} from "../../../src/interfaces/morpho/IMorphoVault.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

/// forge-config: default.fuzz.runs = 10
contract MorphoEarnForkProperties is ProtectorTestBase {
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;

    address internal MORPHO_BLUE = ProtocolAddressesConfig.getArbitrumMainnetConfig().morphoMarket;
    address internal MORPHO_VAULT_V2_FACTORY = ProtocolAddressesConfig.getArbitrumMainnetConfig().morphoVaultV2Factory;

    address internal constant MORPHO_USDC_VAULT_V2 = 0x5837e4189819637853a357aF36650902347F5e73;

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
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState(new bytes(0));

        address holder = makeAddr("holder");
        deal(WETH, holder, 10 ether);
        vm.prank(holder);
        IERC20Extended(WETH).approve(address(protector), 10 ether);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(10 ether, holder, new bytes(0));
        deal(USDC, address(protector), 20_000e6);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(MORPHO_EARN_INDEX, abi.encode(MORPHO_USDC_VAULT_V2));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function testFuzz_PerformMultipleActions_SharesMatchVaultAssetsAfterAnySequence(uint256 seed) external {
        for (uint256 step = 0; step < 6; step++) {
            uint256 randomWord = uint256(keccak256(abi.encode(seed, step)));
            uint256 operation = randomWord % 3;
            uint256 shares = IMorphoVault(MORPHO_USDC_VAULT_V2).balanceOf(address(protector));

            ProtocolAction[] memory actions = new ProtocolAction[](1);
            if (operation == 0) {
                uint256 walletBalance = IERC20Extended(USDC).balanceOf(address(protector));
                uint256 depositAmount = bound(randomWord >> 8, 1, walletBalance + 1);
                actions[0] = _morphoEarnDeposit(MORPHO_EARN_INDEX, MORPHO_USDC_VAULT_V2, depositAmount);
            } else if (operation == 1) {
                uint256 vaultAssets = IMorphoVault(MORPHO_USDC_VAULT_V2).convertToAssets(shares);
                uint256 withdrawAmount = bound(randomWord >> 8, 1, vaultAssets + 1);
                actions[0] = _morphoEarnWithdraw(MORPHO_EARN_INDEX, withdrawAmount);
            } else {
                uint256 redeemShares = bound(randomWord >> 8, 1, shares + 1);
                actions[0] = _morphoEarnRedeem(MORPHO_EARN_INDEX, redeemShares);
            }

            vm.prank(PILOT);
            (bool success,) =
                address(protector).call(abi.encodeCall(ProtectorV2.performMultipleActions, (actions, new bytes(0))));
            string memory stepLabel = string.concat("step ", vm.toString(step), success ? " (accepted)" : " (refused)");

            uint256 vaultAssetsAfter = IMorphoVault(MORPHO_USDC_VAULT_V2).convertToAssets(
                IMorphoVault(MORPHO_USDC_VAULT_V2).balanceOf(address(protector))
            );
            uint256 reportedAssets = _getReportedAmount(USDC);
            assertApproxEqAbs(
                reportedAssets, vaultAssetsAfter, 1, string.concat("assets differ from the vault after ", stepLabel)
            );
            assertLe(reportedAssets, vaultAssetsAfter, string.concat("assets above the vault after ", stepLabel));
            assertEq(
                protector.getMainTokenTotalBalance(),
                _getNavFromVault(),
                string.concat("NAV differs from the vault after ", stepLabel)
            );
            assertEq(
                IERC20Extended(USDC).allowance(address(protector), MORPHO_USDC_VAULT_V2),
                0,
                string.concat("allowance left to the vault after ", stepLabel)
            );

            vm.warp(block.timestamp + bound(randomWord >> 40, 1, 600));
            vm.roll(block.number + 1);
        }
    }

    function testFuzz_GetMainTokenTotalBalance_OutsiderDonationDoesNotLowerNav(
        uint256 depositAmount,
        uint256 donationAmount,
        uint256 elapsed
    ) external {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _morphoEarnDeposit(MORPHO_EARN_INDEX, MORPHO_USDC_VAULT_V2, 10_000e6);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        int256 navBefore = protector.getMainTokenTotalBalance();

        address outsider = makeAddr("outsider");
        uint256 outsiderDeposit = bound(depositAmount, 1, 1_000_000e6);
        deal(USDC, outsider, outsiderDeposit);
        vm.startPrank(outsider);
        IERC20Extended(USDC).approve(MORPHO_USDC_VAULT_V2, outsiderDeposit);
        IMorphoVault(MORPHO_USDC_VAULT_V2).deposit(outsiderDeposit, outsider);
        vm.stopPrank();

        (bool depositNavSuccess,) =
            address(protector).staticcall(abi.encodeCall(ProtectorV2.getMainTokenTotalBalance, ()));
        assertTrue(depositNavSuccess, "outsider deposit stopped NAV");
        int256 navAfterDeposit = protector.getMainTokenTotalBalance();
        assertGe(navAfterDeposit, navBefore, "outsider deposit lowered NAV");

        uint256 outsiderDonation = bound(donationAmount, 1, 1_000_000e6);
        deal(USDC, outsider, outsiderDonation);
        vm.prank(outsider);
        IERC20Extended(USDC).transfer(MORPHO_USDC_VAULT_V2, outsiderDonation);

        (bool donationNavSuccess,) =
            address(protector).staticcall(abi.encodeCall(ProtectorV2.getMainTokenTotalBalance, ()));
        assertTrue(donationNavSuccess, "outsider donation stopped NAV");
        int256 navAfterDonation = protector.getMainTokenTotalBalance();
        assertGe(navAfterDonation, navAfterDeposit, "outsider donation lowered NAV");

        vm.warp(block.timestamp + bound(elapsed, 1, 1 hours));
        vm.roll(block.number + 1);

        (bool warpNavSuccess,) = address(protector).staticcall(abi.encodeCall(ProtectorV2.getMainTokenTotalBalance, ()));
        assertTrue(warpNavSuccess, "NAV stopped after the donation accrued");
        assertGe(protector.getMainTokenTotalBalance(), navAfterDonation, "accrued donation lowered NAV");
        assertEq(
            protector.getMainTokenTotalBalance(), _getNavFromVault(), "NAV differs from the vault after the donation"
        );
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.aux_reader_index = 0;
    }

    function _getReportedAmount(address token) internal view returns (uint256 amount) {
        (IERC20Extended[] memory tokens, uint256[] memory amounts,) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << MORPHO_EARN_INDEX));
        for (uint256 i = 0; i < tokens.length; i++) {
            if (address(tokens[i]) == token) amount += amounts[i];
        }
    }

    function _getNavFromVault() internal view returns (int256 nav) {
        uint256 vaultAssets = IMorphoVault(MORPHO_USDC_VAULT_V2).convertToAssets(
            IMorphoVault(MORPHO_USDC_VAULT_V2).balanceOf(address(protector))
        );
        for (uint8 i = 0; i < protector.TOKEN_COUNT(); i++) {
            address token = address(protector.getToken(i).token);
            uint256 balance = IERC20Extended(token).balanceOf(address(protector));
            if (token == WETH) balance += address(protector).balance;
            if (token == USDC) balance += vaultAssets;
            nav += int256(protector.getMainTokenValue(i, balance));
        }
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
