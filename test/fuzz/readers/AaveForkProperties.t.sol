// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtectorExtension, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {IAaveDataProvider} from "../../../src/interfaces/aave/IAaveDataProvider.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

/// forge-config: default.fuzz.runs = 12
contract AaveForkProperties is ProtectorTestBase {
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85;

    address internal constant AAVE_POOL = 0x794a61358D6845594F94dc1DB02A252b5b4814aD;
    address internal constant AAVE_DATA_PROVIDER = 0x243Aa95cAC2a25651eda86e80bEe66114413c43b;
    address internal constant UNIVERSAL_ROUTER = 0x851116D9223fabED8E56C0E6b8Ad0c31d98B3507;
    address internal constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    address internal constant UNISWAP_V3_NFPM = 0xC36442b4a4522E871399CD717aBDD847Ab11FE88;

    uint8 internal constant AAVE_POOL_INDEX = 2;

    ProdReader1 internal reader;
    address[2] internal aaveAssets = [USDC, WETH];
    address[2] internal aaveATokens;
    address[2] internal aaveDebtTokens;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_OP_URL"));

        reader = new ProdReader1(
            AAVE_DATA_PROVIDER,
            AAVE_POOL,
            UNIVERSAL_ROUTER,
            PERMIT2,
            WETH,
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            UNISWAP_V3_NFPM,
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
        actions[0] = _activateContract(AAVE_POOL_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        for (uint256 i = 0; i < 2; i++) {
            (aaveATokens[i],, aaveDebtTokens[i]) =
                IAaveDataProvider(AAVE_DATA_PROVIDER).getReserveTokensAddresses(aaveAssets[i]);
        }
    }

    function testFuzz_PerformMultipleActions_NavMatchesAaveAfterAnySequence(uint256 seed) external {
        for (uint256 step = 0; step < 6; step++) {
            uint256 randomWord = uint256(keccak256(abi.encode(seed, step)));
            uint256 assetIndex = randomWord % 2;
            address asset = aaveAssets[assetIndex];
            uint256 operation = (randomWord >> 8) % 4;

            ProtocolAction[] memory actions = new ProtocolAction[](1);
            if (operation == 0) {
                uint256 walletBalance = IERC20Extended(asset).balanceOf(address(protector));
                uint256 supplyAmount = bound(randomWord >> 16, 1, walletBalance == 0 ? 1 : walletBalance);
                actions[0] = _aaveSupply(asset, supplyAmount);
            } else if (operation == 1) {
                uint256 suppliedBalance = IERC20Extended(aaveATokens[assetIndex]).balanceOf(address(protector));
                uint256 withdrawAmount = bound(randomWord >> 16, 1, suppliedBalance + 1);
                actions[0] = _aaveWithdraw(asset, withdrawAmount);
            } else if (operation == 2) {
                uint256 borrowAmount = bound(randomWord >> 16, 1, assetIndex == 0 ? 2_000e6 : 0.5 ether);
                actions[0] = _aaveBorrow(asset, borrowAmount);
            } else {
                uint256 debtBalance = IERC20Extended(aaveDebtTokens[assetIndex]).balanceOf(address(protector));
                uint256 repayAmount = bound(randomWord >> 16, 1, debtBalance + 1);
                actions[0] = _aaveRepay(asset, repayAmount);
            }

            vm.prank(PILOT);
            (bool success,) =
                address(protector).call(abi.encodeCall(ProtectorV2.performMultipleActions, (actions, new bytes(0))));
            string memory stepLabel = string.concat("step ", vm.toString(step), success ? " (accepted)" : " (refused)");

            assertEq(
                protector.getMainTokenTotalBalance(),
                _getNavFromAave(),
                string.concat("NAV differs from Aave balances after ", stepLabel)
            );
            for (uint256 i = 0; i < 2; i++) {
                assertEq(
                    IERC20Extended(aaveAssets[i]).allowance(address(protector), AAVE_POOL),
                    0,
                    string.concat("allowance left to the Aave pool after ", stepLabel)
                );
            }

            vm.warp(block.timestamp + bound(randomWord >> 32, 1, 300));
            vm.roll(block.number + 1);
        }
    }

    function test_PerformMultipleActions_AaveFourOperationsPass() external {
        // WETH is the collateral and USDC the debt: on 29.10.2026 (Optimism block 158858105) Aave governance
        // set the LTV of USDC and USDT to 0, so a USDC deposit no longer backs a borrow; WETH LTV stays 8000.
        ProtocolAction[] memory supplyActions = new ProtocolAction[](1);
        supplyActions[0] = _aaveSupply(WETH, 1 ether);
        vm.prank(PILOT);
        protector.performMultipleActions(supplyActions, new bytes(0));
        assertEq(protector.getMainTokenTotalBalance(), _getNavFromAave(), "NAV differs from Aave balances after supply");

        ProtocolAction[] memory borrowActions = new ProtocolAction[](1);
        borrowActions[0] = _aaveBorrow(USDC, 500e6);
        vm.prank(PILOT);
        protector.performMultipleActions(borrowActions, new bytes(0));
        assertEq(protector.getMainTokenTotalBalance(), _getNavFromAave(), "NAV differs from Aave balances after borrow");

        ProtocolAction[] memory repayActions = new ProtocolAction[](1);
        repayActions[0] = _aaveRepay(USDC, 250e6);
        vm.prank(PILOT);
        protector.performMultipleActions(repayActions, new bytes(0));
        assertEq(protector.getMainTokenTotalBalance(), _getNavFromAave(), "NAV differs from Aave balances after repay");

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _aaveWithdraw(WETH, 0.1 ether);
        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));
        assertEq(
            protector.getMainTokenTotalBalance(), _getNavFromAave(), "NAV differs from Aave balances after withdraw"
        );
    }

    function test_GetMainTokenTotalBalance_BrokenAaveReadReverts() external {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _aaveSupply(USDC, 10_000e6);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        vm.mockCallRevert(AAVE_DATA_PROVIDER, bytes(""), bytes("aave down"));
        vm.expectRevert(bytes("aave down"));
        protector.getMainTokenTotalBalance();
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getOptimismMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.aux_reader_index = 0;
    }

    function _getNavFromAave() internal view returns (int256 nav) {
        for (uint8 i = 0; i < protector.TOKEN_COUNT(); i++) {
            address token = address(protector.getToken(i).token);
            int256 netBalance = int256(IERC20Extended(token).balanceOf(address(protector)));
            if (token == WETH) netBalance += int256(address(protector).balance);
            for (uint256 j = 0; j < 2; j++) {
                if (aaveAssets[j] != token) continue;
                netBalance += int256(IERC20Extended(aaveATokens[j]).balanceOf(address(protector)));
                netBalance -= int256(IERC20Extended(aaveDebtTokens[j]).balanceOf(address(protector)));
            }
            uint256 value = protector.getMainTokenValue(i, uint256(netBalance >= 0 ? netBalance : -netBalance));
            nav += netBalance >= 0 ? int256(value) : -int256(value);
        }
    }

    // --- Aave actions ---

    function _aaveSupply(address token, uint256 amount) internal view returns (ProtocolAction memory) {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(token);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: AAVE_POOL_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "supply(address,uint256,address,uint16)", token, amount, address(protector), uint16(0)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _aaveBorrow(address token, uint256 amount) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: AAVE_POOL_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "borrow(address,uint256,uint256,uint16,address)", token, amount, uint256(2), uint16(0), address(protector)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _aaveRepay(address token, uint256 amount) internal view returns (ProtocolAction memory) {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(token);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: AAVE_POOL_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "repay(address,uint256,uint256,address)", token, amount, uint256(2), address(protector)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _aaveWithdraw(address token, uint256 amount) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: AAVE_POOL_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature("withdraw(address,uint256,address)", token, amount, address(protector)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
