// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtectorExtension, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {
    IFluidLiquidityResolver,
    UserPosition,
    VaultEntireData
} from "../../../src/interfaces/fluid/IFluidLiquidityResolver.sol";
import {IFToken} from "../../../src/interfaces/fluid/IFToken.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

/// forge-config: default.fuzz.runs = 10
contract FluidForkProperties is ProtectorTestBase {
    address internal constant WST_ETH = 0x5979D7b546E38E414F7E9822514be443A4800529;
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;

    address internal constant WST_ETH_FEED = 0xb523AE262D20A936BC152e6023996e46FDC2A95D;
    address internal constant WETH_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant USDC_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;

    address internal FLUID_LENDING_RESOLVER = ProtocolAddressesConfig.getArbitrumMainnetConfig().fluidLendingResolver;
    address internal FLUID_VAULT_RESOLVER = ProtocolAddressesConfig.getArbitrumMainnetConfig().fluidVaultResolver;
    address internal constant FLUID_T1_WSTETH_USDC_VAULT = 0xA0F83Fc5885cEBc0420ce7C7b139Adc80c4F4D91;
    address internal constant FLUID_FTOKEN_USDC = 0x1A996cb54bb95462040408C06122D45D6Cdb6096;

    uint8 internal constant WST_ETH_INDEX = 0;
    uint8 internal constant WETH_INDEX = 1;
    uint8 internal constant USDC_INDEX = 2;

    uint8 internal constant FTOKEN_USDC_INDEX = 169;
    uint8 internal constant T1_WSTETH_USDC_INDEX = 185;

    ProdReader2 internal reader;
    uint256 internal nftId;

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
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState(new bytes(0));

        address holder = makeAddr("holder");
        deal(WST_ETH, holder, 10 ether);
        vm.prank(holder);
        IERC20Extended(WST_ETH).approve(address(protector), 10 ether);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(10 ether, holder, new bytes(0));
        deal(USDC, address(protector), 20_000e6);

        ProtocolAction[] memory activateActions = new ProtocolAction[](2);
        activateActions[0] = _activateContract(FTOKEN_USDC_INDEX, abi.encode(FLUID_FTOKEN_USDC));
        activateActions[1] = _activateContract(T1_WSTETH_USDC_INDEX, abi.encode(FLUID_T1_WSTETH_USDC_VAULT, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory openActions = new ProtocolAction[](1);
        openActions[0] = _fluidT1Supply(T1_WSTETH_USDC_INDEX, 0, 1 ether);
        uint256 snapshot = vm.snapshotState();
        int256 navBeforeOpen = protector.getMainTokenTotalBalance();
        vm.startPrank(address(protector));
        IERC20Extended(WST_ETH).approve(FLUID_T1_WSTETH_USDC_VAULT, 1 ether);
        (bool probeSuccess,) = FLUID_T1_WSTETH_USDC_VAULT.call(openActions[0].data);
        vm.stopPrank();
        require(probeSuccess, "fluid t1 donation probe failed");
        int256 navAfterOpen = protector.getMainTokenTotalBalance();
        vm.revertToState(snapshot);

        openActions[0].donation_mt_amount = uint256(navBeforeOpen - navAfterOpen);
        deal(WST_ETH, PILOT, openActions[0].donation_mt_amount);
        vm.prank(PILOT);
        IERC20Extended(WST_ETH).approve(address(protector), openActions[0].donation_mt_amount);
        vm.prank(PILOT);
        protector.performMultipleActions(openActions, new bytes(0));

        uint256[] memory nftIds = IFluidLiquidityResolver(FLUID_VAULT_RESOLVER).positionsNftIdOfUser(address(protector));
        for (uint256 i = 0; i < nftIds.length; i++) {
            (, VaultEntireData memory vaultData) =
                IFluidLiquidityResolver(FLUID_VAULT_RESOLVER).positionByNftId(nftIds[i]);
            if (vaultData.vault == FLUID_T1_WSTETH_USDC_VAULT) nftId = nftIds[i];
        }
        require(nftId != 0, "no fluid position");

        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(T1_WSTETH_USDC_INDEX, abi.encode(FLUID_T1_WSTETH_USDC_VAULT, nftId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));
    }

    function testFuzz_PerformMultipleActions_PositionMatchesFluidT1AfterAnySequence(uint256 seed) external {
        for (uint256 step = 0; step < 6; step++) {
            uint256 randomWord = uint256(keccak256(abi.encode(seed, step)));
            uint256 operation = randomWord % 4;
            (UserPosition memory positionBefore,) = IFluidLiquidityResolver(FLUID_VAULT_RESOLVER).positionByNftId(nftId);

            ProtocolAction[] memory actions = new ProtocolAction[](1);
            if (operation == 0) {
                uint256 walletBalance = IERC20Extended(WST_ETH).balanceOf(address(protector));
                uint256 supplyAmount = bound(randomWord >> 8, 1, walletBalance + 1);
                actions[0] = _fluidT1Supply(T1_WSTETH_USDC_INDEX, nftId, supplyAmount);
            } else if (operation == 1) {
                uint256 withdrawAmount = bound(randomWord >> 8, 1, positionBefore.supply + 1);
                actions[0] = _fluidT1Withdraw(T1_WSTETH_USDC_INDEX, nftId, withdrawAmount);
            } else if (operation == 2) {
                uint256 borrowAmount = bound(randomWord >> 8, 1, 2_000e6);
                actions[0] = _fluidT1Borrow(T1_WSTETH_USDC_INDEX, nftId, borrowAmount);
            } else {
                uint256 paybackAmount = bound(randomWord >> 8, 1, positionBefore.borrow + 1);
                actions[0] = _fluidT1Payback(T1_WSTETH_USDC_INDEX, nftId, paybackAmount);
            }

            vm.prank(PILOT);
            (bool success,) =
                address(protector).call(abi.encodeCall(ProtectorV2.performMultipleActions, (actions, new bytes(0))));
            string memory stepLabel = string.concat("step ", vm.toString(step), success ? " (accepted)" : " (refused)");

            (UserPosition memory position,) = IFluidLiquidityResolver(FLUID_VAULT_RESOLVER).positionByNftId(nftId);
            (uint256 reportedCollateral,) = _getReportedBalances(T1_WSTETH_USDC_INDEX, WST_ETH);
            (, uint256 reportedDebt) = _getReportedBalances(T1_WSTETH_USDC_INDEX, USDC);

            assertEq(
                reportedCollateral, position.supply, string.concat("collateral differs from Fluid after ", stepLabel)
            );
            assertEq(reportedDebt, position.borrow, string.concat("debt differs from Fluid after ", stepLabel));
            assertEq(
                protector.getMainTokenTotalBalance(),
                _getNavFromFluid(),
                string.concat("NAV differs from Fluid balances after ", stepLabel)
            );
            assertEq(
                IERC20Extended(WST_ETH).allowance(address(protector), FLUID_T1_WSTETH_USDC_VAULT),
                0,
                string.concat("wstETH allowance left to the T1 vault after ", stepLabel)
            );
            assertEq(
                IERC20Extended(USDC).allowance(address(protector), FLUID_T1_WSTETH_USDC_VAULT),
                0,
                string.concat("USDC allowance left to the T1 vault after ", stepLabel)
            );

            vm.warp(block.timestamp + bound(randomWord >> 40, 1, 600));
            vm.roll(block.number + 1);
        }
    }

    function testFuzz_PerformMultipleActions_FTokenSharesMatchAssetsAfterAnySequence(uint256 seed) external {
        for (uint256 step = 0; step < 6; step++) {
            uint256 randomWord = uint256(keccak256(abi.encode(seed, step)));
            uint256 operation = randomWord % 3;
            uint256 shareBalance = IFToken(FLUID_FTOKEN_USDC).balanceOf(address(protector));

            ProtocolAction[] memory actions = new ProtocolAction[](1);
            if (operation == 0) {
                uint256 walletBalance = IERC20Extended(USDC).balanceOf(address(protector));
                uint256 depositAmount = bound(randomWord >> 8, 1, walletBalance + 1);
                actions[0] = _fluidDeposit(FTOKEN_USDC_INDEX, FLUID_FTOKEN_USDC, depositAmount);
            } else if (operation == 1) {
                uint256 depositedAssets = IFToken(FLUID_FTOKEN_USDC).convertToAssets(shareBalance);
                uint256 withdrawAmount = bound(randomWord >> 8, 1, depositedAssets + 1);
                actions[0] = _fluidWithdraw(FTOKEN_USDC_INDEX, withdrawAmount);
            } else {
                uint256 redeemShares = bound(randomWord >> 8, 1, shareBalance + 1);
                actions[0] = _fluidRedeem(FTOKEN_USDC_INDEX, redeemShares);
            }

            vm.prank(PILOT);
            (bool success,) =
                address(protector).call(abi.encodeCall(ProtectorV2.performMultipleActions, (actions, new bytes(0))));
            string memory stepLabel = string.concat("step ", vm.toString(step), success ? " (accepted)" : " (refused)");

            (uint256 reportedAssets,) = _getReportedBalances(FTOKEN_USDC_INDEX, USDC);

            assertEq(
                reportedAssets,
                IFToken(FLUID_FTOKEN_USDC).convertToAssets(IFToken(FLUID_FTOKEN_USDC).balanceOf(address(protector))),
                string.concat("fToken assets differ from Fluid after ", stepLabel)
            );
            assertEq(
                protector.getMainTokenTotalBalance(),
                _getNavFromFluid(),
                string.concat("NAV differs from Fluid balances after ", stepLabel)
            );
            assertEq(
                IERC20Extended(USDC).allowance(address(protector), FLUID_FTOKEN_USDC),
                0,
                string.concat("USDC allowance left to the fToken after ", stepLabel)
            );

            vm.warp(block.timestamp + bound(randomWord >> 40, 1, 600));
            vm.roll(block.number + 1);
        }
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(WST_ETH);
        config.action_balance_rounding_limit = 1e17;
        config.action_balance_delta_limit = 2e16;
        config.tokens = new TokenConfig[](3);
        config.tokens[WST_ETH_INDEX] = _buildTokenConfig(WST_ETH, WST_ETH_FEED, false);
        config.tokens[WETH_INDEX] = _buildTokenConfig(WETH, WETH_FEED, true);
        config.tokens[USDC_INDEX] = _buildTokenConfig(USDC, USDC_FEED, true);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.aux_reader_index = 0;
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

    function _getNavFromFluid() internal view returns (int256 nav) {
        (UserPosition memory position,) = IFluidLiquidityResolver(FLUID_VAULT_RESOLVER).positionByNftId(nftId);
        for (uint8 i = 0; i < protector.TOKEN_COUNT(); i++) {
            address token = address(protector.getToken(i).token);
            int256 netBalance = int256(IERC20Extended(token).balanceOf(address(protector)));
            if (token == WETH) netBalance += int256(address(protector).balance);
            if (token == WST_ETH) netBalance += int256(position.supply);
            if (token == USDC) {
                netBalance -= int256(position.borrow);
                netBalance += int256(
                    IFToken(FLUID_FTOKEN_USDC).convertToAssets(IFToken(FLUID_FTOKEN_USDC).balanceOf(address(protector)))
                );
            }
            uint256 value = protector.getMainTokenValue(i, uint256(netBalance >= 0 ? netBalance : -netBalance));
            nav += netBalance >= 0 ? int256(value) : -int256(value);
        }
    }

    // --- Fluid T1 actions ---

    function _fluidT1Supply(uint8 slotIndex, uint256 positionNftId, uint256 amount)
        internal
        view
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(WST_ETH);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "operate(uint256,int256,int256,address)", positionNftId, int256(amount), int256(0), address(protector)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _fluidT1Withdraw(uint8 slotIndex, uint256 positionNftId, uint256 amount)
        internal
        view
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "operate(uint256,int256,int256,address)", positionNftId, -int256(amount), int256(0), address(protector)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _fluidT1Borrow(uint8 slotIndex, uint256 positionNftId, uint256 amount)
        internal
        view
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "operate(uint256,int256,int256,address)", positionNftId, int256(0), int256(amount), address(protector)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _fluidT1Payback(uint8 slotIndex, uint256 positionNftId, uint256 amount)
        internal
        view
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(USDC);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "operate(uint256,int256,int256,address)", positionNftId, int256(0), -int256(amount), address(protector)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    // --- Fluid fToken actions ---

    function _fluidDeposit(uint8 slotIndex, address fToken, uint256 assets)
        internal
        view
        returns (ProtocolAction memory)
    {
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

    function _fluidRedeem(uint8 slotIndex, uint256 shares) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "redeem(uint256,address,address,uint256)", shares, address(protector), address(protector), uint256(0)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
