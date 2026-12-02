// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtectorExtension, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IComet} from "../../../src/interfaces/compound/IComet.sol";
import {ICometRewards} from "../../../src/interfaces/compound/ICometRewards.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

/// forge-config: default.fuzz.runs = 10
contract CompoundCometForkProperties is ProtectorTestBase {
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;

    address internal constant COMPOUND_COMET = 0x9c4ec768c28520B50860ea7a15bd7213a9fF58bf;
    address internal COMPOUND_CONFIGURATOR = ProtocolAddressesConfig.getArbitrumMainnetConfig().compoundConfigurator;
    address internal COMPOUND_REWARDS = ProtocolAddressesConfig.getArbitrumMainnetConfig().compoundRewards;

    uint8 internal constant COMPOUND_COMET_INDEX = 21;
    uint8 internal constant COMPOUND_REWARDS_INDEX = 4;

    ProdReader1 internal reader;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"));

        reader = new ProdReader1(
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            COMPOUND_CONFIGURATOR,
            COMPOUND_REWARDS,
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

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(COMPOUND_COMET_INDEX, abi.encode(COMPOUND_COMET));
        actions[1] = _activateContract(COMPOUND_REWARDS_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function testFuzz_PerformMultipleActions_NavMatchesCometAfterAnySequence(uint256 seed) external {
        for (uint256 step = 0; step < 6; step++) {
            uint256 randomWord = uint256(keccak256(abi.encode(seed, step)));
            uint256 operation = randomWord % 6;

            ProtocolAction[] memory actions = new ProtocolAction[](1);
            if (operation == 0) {
                uint256 walletBalance = IERC20Extended(USDC).balanceOf(address(protector));
                uint256 supplyAmount = bound(randomWord >> 8, 1, walletBalance + 1);
                actions[0] = _cometSupply(COMPOUND_COMET_INDEX, USDC, supplyAmount);
            } else if (operation == 1) {
                uint256 suppliedBalance = IComet(COMPOUND_COMET).balanceOf(address(protector));
                uint256 withdrawAmount = bound(randomWord >> 8, 1, suppliedBalance + 1);
                actions[0] = _cometWithdraw(COMPOUND_COMET_INDEX, USDC, withdrawAmount);
            } else if (operation == 2) {
                uint256 walletBalance = IERC20Extended(WETH).balanceOf(address(protector));
                uint256 supplyCollateralAmount = bound(randomWord >> 8, 1, walletBalance + 1);
                actions[0] = _cometSupply(COMPOUND_COMET_INDEX, WETH, supplyCollateralAmount);
            } else if (operation == 3) {
                uint256 collateralBalance = IComet(COMPOUND_COMET).collateralBalanceOf(address(protector), WETH);
                uint256 withdrawCollateralAmount = bound(randomWord >> 8, 1, collateralBalance + 1);
                actions[0] = _cometWithdraw(COMPOUND_COMET_INDEX, WETH, withdrawCollateralAmount);
            } else if (operation == 4) {
                uint256 borrowAmount = bound(randomWord >> 8, 1, 5_000e6);
                actions[0] = _cometWithdraw(COMPOUND_COMET_INDEX, USDC, borrowAmount);
            } else {
                uint256 debtBalance = IComet(COMPOUND_COMET).borrowBalanceOf(address(protector));
                uint256 repayAmount = bound(randomWord >> 8, 1, debtBalance + 1);
                actions[0] = _cometSupply(COMPOUND_COMET_INDEX, USDC, repayAmount);
            }

            vm.prank(PILOT);
            (bool success,) =
                address(protector).call(abi.encodeCall(ProtectorV2.performMultipleActions, (actions, new bytes(0))));
            string memory stepLabel = string.concat("step ", vm.toString(step), success ? " (accepted)" : " (refused)");

            assertEq(
                protector.getMainTokenTotalBalance(),
                _getNavFromComet(),
                string.concat("NAV differs from Comet balances after ", stepLabel)
            );
            assertEq(
                IERC20Extended(USDC).allowance(address(protector), COMPOUND_COMET),
                0,
                string.concat("USDC allowance left to the Comet after ", stepLabel)
            );
            assertEq(
                IERC20Extended(WETH).allowance(address(protector), COMPOUND_COMET),
                0,
                string.concat("WETH allowance left to the Comet after ", stepLabel)
            );

            vm.warp(block.timestamp + bound(randomWord >> 40, 1, 600));
            vm.roll(block.number + 1);
        }
    }

    function testFuzz_PerformMultipleActions_CompoundRewardsClaimNeverLowersNav(
        address otherSrc,
        bool claimForProtector,
        bool shouldAccrue,
        uint256 warpSeconds
    ) external {
        ProtocolAction[] memory supplyActions = new ProtocolAction[](1);
        supplyActions[0] = _cometSupply(COMPOUND_COMET_INDEX, USDC, 10_000e6);
        vm.prank(PILOT);
        protector.performMultipleActions(supplyActions, new bytes(0));

        vm.warp(block.timestamp + bound(warpSeconds, 1, 1800));
        vm.roll(block.number + 1);

        address src = claimForProtector ? address(protector) : otherSrc;
        int256 navBefore = protector.getMainTokenTotalBalance();

        ProtocolAction[] memory claimActions = new ProtocolAction[](1);
        claimActions[0] = _cometRewardsClaim(COMPOUND_COMET, src, shouldAccrue);
        vm.prank(PILOT);
        (bool success,) =
            address(protector).call(abi.encodeCall(ProtectorV2.performMultipleActions, (claimActions, new bytes(0))));
        string memory claimLabel = string.concat("claim for ", vm.toString(src), success ? " (accepted)" : " (refused)");

        assertGe(protector.getMainTokenTotalBalance(), navBefore, string.concat("NAV lowered by rewards ", claimLabel));
        assertEq(
            protector.getMainTokenTotalBalance(),
            _getNavFromComet(),
            string.concat("NAV differs from Comet balances after rewards ", claimLabel)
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

    function _getNavFromComet() internal view returns (int256 nav) {
        address baseToken = IComet(COMPOUND_COMET).baseToken();
        for (uint8 i = 0; i < protector.TOKEN_COUNT(); i++) {
            address token = address(protector.getToken(i).token);
            int256 netBalance = int256(IERC20Extended(token).balanceOf(address(protector)));
            if (token == WETH) netBalance += int256(address(protector).balance);
            netBalance += int256(IComet(COMPOUND_COMET).collateralBalanceOf(address(protector), token));
            if (token == baseToken) {
                netBalance += int256(IComet(COMPOUND_COMET).balanceOf(address(protector)));
                netBalance -= int256(IComet(COMPOUND_COMET).borrowBalanceOf(address(protector)));
            }
            uint256 value = protector.getMainTokenValue(i, uint256(netBalance >= 0 ? netBalance : -netBalance));
            nav += netBalance >= 0 ? int256(value) : -int256(value);
        }
    }

    // --- Compound actions ---

    function _cometSupply(uint8 cometIndex, address token, uint256 amount)
        internal
        pure
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(token);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: cometIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IComet.supply.selector, token, amount),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _cometWithdraw(uint8 cometIndex, address token, uint256 amount)
        internal
        pure
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: cometIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IComet.withdraw.selector, token, amount),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _cometRewardsClaim(address comet, address src, bool shouldAccrue)
        internal
        pure
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: COMPOUND_REWARDS_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(ICometRewards.claim.selector, comet, src, shouldAccrue),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
