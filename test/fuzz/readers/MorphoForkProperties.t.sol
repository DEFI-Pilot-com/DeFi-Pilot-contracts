// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Config, ProtectorV2, ProtectorExtension, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IMorphoStaticTyping, IMorphoBase, Id, MarketParams} from "../../../src/interfaces/morpho/IMorphoMarket.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

/// forge-config: default.fuzz.runs = 12
contract MorphoForkProperties is ProtectorTestBase {
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant WSTETH = 0x5979D7b546E38E414F7E9822514be443A4800529;

    address internal constant WETH_USD_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant USDC_USD_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant WSTETH_USD_FEED = 0xb523AE262D20A936BC152e6023996e46FDC2A95D;

    address internal constant MORPHO_MARKET_ORACLE_WSTETH_USDC = 0x8e02a9b9Cc29d783b2fCB71C3a72651B591cae31;
    address internal constant MORPHO_MARKET_IRM = 0x66F30587FB8D4206918deb78ecA7d5eBbafD06DA;
    uint256 internal constant MORPHO_MARKET_LLTV = 860000000000000000;

    address internal MORPHO_BLUE = ProtocolAddressesConfig.getArbitrumMainnetConfig().morphoMarket;
    address internal MORPHO_VAULT_V2_FACTORY = ProtocolAddressesConfig.getArbitrumMainnetConfig().morphoVaultV2Factory;

    uint8 internal constant MORPHO_MARKET_INDEX = 29;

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
        deal(USDC, holder, 100_000e6);
        vm.prank(holder);
        IERC20Extended(USDC).approve(address(protector), 100_000e6);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(100_000e6, holder, new bytes(0));
        deal(WSTETH, address(protector), 10 ether);

        Id marketId = Id.wrap(
            keccak256(abi.encode(USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV))
        );

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(MORPHO_MARKET_INDEX, abi.encode(Id.unwrap(marketId)));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function testFuzz_PerformMultipleActions_PositionMatchesMorphoAfterAnySequence(uint256 seed) external {
        for (uint256 step = 0; step < 6; step++) {
            uint256 randomWord = uint256(keccak256(abi.encode(seed, step)));
            uint256 operation = randomWord % 6;
            (uint256 collateralBefore, uint256 suppliedBefore, uint256 borrowedBefore) = _getMorphoPosition();

            ProtocolAction[] memory actions = new ProtocolAction[](1);
            if (operation == 0) {
                uint256 walletBalance = IERC20Extended(WSTETH).balanceOf(address(protector));
                uint256 supplyCollateralAmount = bound(randomWord >> 8, 1, walletBalance + 1);
                actions[0] = _morphoSupplyCollateral(
                    MORPHO_MARKET_INDEX,
                    USDC,
                    WSTETH,
                    MORPHO_MARKET_ORACLE_WSTETH_USDC,
                    MORPHO_MARKET_IRM,
                    MORPHO_MARKET_LLTV,
                    supplyCollateralAmount
                );
            } else if (operation == 1) {
                uint256 withdrawCollateralAmount = bound(randomWord >> 8, 1, collateralBefore + 1);
                actions[0] = _morphoWithdrawCollateral(
                    MORPHO_MARKET_INDEX,
                    USDC,
                    WSTETH,
                    MORPHO_MARKET_ORACLE_WSTETH_USDC,
                    MORPHO_MARKET_IRM,
                    MORPHO_MARKET_LLTV,
                    withdrawCollateralAmount
                );
            } else if (operation == 2) {
                uint256 borrowAmount = bound(randomWord >> 8, 1, 5_000e6);
                actions[0] = _morphoBorrow(
                    MORPHO_MARKET_INDEX,
                    USDC,
                    WSTETH,
                    MORPHO_MARKET_ORACLE_WSTETH_USDC,
                    MORPHO_MARKET_IRM,
                    MORPHO_MARKET_LLTV,
                    borrowAmount
                );
            } else if (operation == 3) {
                uint256 repayAmount = bound(randomWord >> 8, 1, borrowedBefore + 1);
                actions[0] = _morphoRepay(
                    MORPHO_MARKET_INDEX,
                    USDC,
                    WSTETH,
                    MORPHO_MARKET_ORACLE_WSTETH_USDC,
                    MORPHO_MARKET_IRM,
                    MORPHO_MARKET_LLTV,
                    repayAmount,
                    0
                );
            } else if (operation == 4) {
                uint256 walletBalance = IERC20Extended(USDC).balanceOf(address(protector));
                uint256 supplyAmount = bound(randomWord >> 8, 1, walletBalance + 1);
                actions[0] = _morphoSupply(
                    MORPHO_MARKET_INDEX,
                    USDC,
                    WSTETH,
                    MORPHO_MARKET_ORACLE_WSTETH_USDC,
                    MORPHO_MARKET_IRM,
                    MORPHO_MARKET_LLTV,
                    supplyAmount
                );
            } else {
                uint256 withdrawAmount = bound(randomWord >> 8, 1, suppliedBefore + 1);
                actions[0] = _morphoWithdraw(
                    MORPHO_MARKET_INDEX,
                    USDC,
                    WSTETH,
                    MORPHO_MARKET_ORACLE_WSTETH_USDC,
                    MORPHO_MARKET_IRM,
                    MORPHO_MARKET_LLTV,
                    withdrawAmount,
                    0
                );
            }

            vm.prank(PILOT);
            (bool success,) =
                address(protector).call(abi.encodeCall(ProtectorV2.performMultipleActions, (actions, new bytes(0))));
            string memory stepLabel = string.concat("step ", vm.toString(step), success ? " (accepted)" : " (refused)");

            (uint256 morphoCollateral, uint256 morphoSupplied, uint256 morphoBorrowed) = _getMorphoPosition();
            (uint256 reportedCollateral,) = _getReportedBalances(WSTETH);
            (uint256 reportedSupplied, uint256 reportedDebt) = _getReportedBalances(USDC);

            assertEq(
                reportedCollateral, morphoCollateral, string.concat("collateral differs from Morpho after ", stepLabel)
            );
            assertApproxEqAbs(
                reportedSupplied, morphoSupplied, 1, string.concat("supplied differs from Morpho after ", stepLabel)
            );
            assertLe(reportedSupplied, morphoSupplied, string.concat("supplied above Morpho after ", stepLabel));
            assertApproxEqAbs(
                reportedDebt, morphoBorrowed, 1, string.concat("debt differs from Morpho after ", stepLabel)
            );
            assertGe(reportedDebt, morphoBorrowed, string.concat("debt below Morpho after ", stepLabel));
            assertEq(
                IERC20Extended(USDC).allowance(address(protector), MORPHO_BLUE),
                0,
                string.concat("USDC allowance left after ", stepLabel)
            );
            assertEq(
                IERC20Extended(WSTETH).allowance(address(protector), MORPHO_BLUE),
                0,
                string.concat("wstETH allowance left after ", stepLabel)
            );

            vm.warp(block.timestamp + bound(randomWord >> 40, 1, 600));
            vm.roll(block.number + 1);
        }
    }

    function test_PerformMultipleActions_MorphoSixOperationsPass() external {
        ProtocolAction[] memory operations = new ProtocolAction[](6);
        operations[0] = _morphoSupplyCollateral(
            MORPHO_MARKET_INDEX,
            USDC,
            WSTETH,
            MORPHO_MARKET_ORACLE_WSTETH_USDC,
            MORPHO_MARKET_IRM,
            MORPHO_MARKET_LLTV,
            5 ether
        );
        operations[1] = _morphoBorrow(
            MORPHO_MARKET_INDEX,
            USDC,
            WSTETH,
            MORPHO_MARKET_ORACLE_WSTETH_USDC,
            MORPHO_MARKET_IRM,
            MORPHO_MARKET_LLTV,
            2_000e6
        );
        operations[2] = _morphoRepay(
            MORPHO_MARKET_INDEX,
            USDC,
            WSTETH,
            MORPHO_MARKET_ORACLE_WSTETH_USDC,
            MORPHO_MARKET_IRM,
            MORPHO_MARKET_LLTV,
            1_000e6,
            0
        );
        operations[3] = _morphoWithdrawCollateral(
            MORPHO_MARKET_INDEX,
            USDC,
            WSTETH,
            MORPHO_MARKET_ORACLE_WSTETH_USDC,
            MORPHO_MARKET_IRM,
            MORPHO_MARKET_LLTV,
            1 ether
        );
        operations[4] = _morphoSupply(
            MORPHO_MARKET_INDEX,
            USDC,
            WSTETH,
            MORPHO_MARKET_ORACLE_WSTETH_USDC,
            MORPHO_MARKET_IRM,
            MORPHO_MARKET_LLTV,
            10_000e6
        );
        operations[5] = _morphoWithdraw(
            MORPHO_MARKET_INDEX,
            USDC,
            WSTETH,
            MORPHO_MARKET_ORACLE_WSTETH_USDC,
            MORPHO_MARKET_IRM,
            MORPHO_MARKET_LLTV,
            5_000e6,
            0
        );

        for (uint256 i = 0; i < 6; i++) {
            ProtocolAction[] memory actions = new ProtocolAction[](1);
            actions[0] = operations[i];
            vm.prank(PILOT);
            protector.performMultipleActions(actions, new bytes(0));

            string memory stepLabel = string.concat("operation ", vm.toString(i));
            (uint256 morphoCollateral, uint256 morphoSupplied, uint256 morphoBorrowed) = _getMorphoPosition();
            (uint256 reportedCollateral,) = _getReportedBalances(WSTETH);
            (uint256 reportedSupplied, uint256 reportedDebt) = _getReportedBalances(USDC);

            assertEq(
                reportedCollateral, morphoCollateral, string.concat("collateral differs from Morpho after ", stepLabel)
            );
            assertApproxEqAbs(
                reportedSupplied, morphoSupplied, 1, string.concat("supplied differs from Morpho after ", stepLabel)
            );
            assertLe(reportedSupplied, morphoSupplied, string.concat("supplied above Morpho after ", stepLabel));
            assertApproxEqAbs(
                reportedDebt, morphoBorrowed, 1, string.concat("debt differs from Morpho after ", stepLabel)
            );
            assertGe(reportedDebt, morphoBorrowed, string.concat("debt below Morpho after ", stepLabel));
            assertEq(
                IERC20Extended(USDC).allowance(address(protector), MORPHO_BLUE),
                0,
                string.concat("USDC allowance left after ", stepLabel)
            );
            assertEq(
                IERC20Extended(WSTETH).allowance(address(protector), MORPHO_BLUE),
                0,
                string.concat("wstETH allowance left after ", stepLabel)
            );
        }
    }

    function test_PerformMultipleActions_MarketWithUnaccountedCollateralReverts() external {
        ProtectorV2 protectorWithoutWsteth = new ProtectorV2(_buildConfigWithoutWsteth());
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protectorWithoutWsteth))).toggleActiveState(new bytes(0));

        Id marketId = Id.wrap(
            keccak256(abi.encode(USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV))
        );

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(MORPHO_MARKET_INDEX, abi.encode(Id.unwrap(marketId)));
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_43"));
        protectorWithoutWsteth.performMultipleActions(actions, new bytes(0));
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(USDC);
        config.tokens = new TokenConfig[](3);
        config.tokens[0] = _buildTokenConfig(WSTETH, WSTETH_USD_FEED);
        config.tokens[1] = _buildTokenConfig(WETH, WETH_USD_FEED);
        config.tokens[2] = _buildTokenConfig(USDC, USDC_USD_FEED);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.aux_reader_index = 0;
    }

    function _buildConfigWithoutWsteth() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(USDC);
        config.tokens = new TokenConfig[](2);
        config.tokens[0] = _buildTokenConfig(WETH, WETH_USD_FEED);
        config.tokens[1] = _buildTokenConfig(USDC, USDC_USD_FEED);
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

    function _getReportedBalances(address token) internal view returns (uint256 assetAmount, uint256 debtAmount) {
        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << MORPHO_MARKET_INDEX));
        for (uint256 i = 0; i < tokens.length; i++) {
            if (address(tokens[i]) != token) continue;
            if (isDebt[i]) debtAmount += amounts[i];
            else assetAmount += amounts[i];
        }
    }

    function _getMorphoPosition() internal returns (uint256 collateral, uint256 supplied, uint256 borrowed) {
        MarketParams memory marketParams = MarketParams({
            loanToken: USDC,
            collateralToken: WSTETH,
            oracle: MORPHO_MARKET_ORACLE_WSTETH_USDC,
            irm: MORPHO_MARKET_IRM,
            lltv: MORPHO_MARKET_LLTV
        });
        Id marketId = Id.wrap(keccak256(abi.encode(marketParams)));

        IMorphoBase(MORPHO_BLUE).accrueInterest(marketParams);
        (uint256 supplyShares, uint128 borrowShares, uint128 collateralAmount) =
            IMorphoStaticTyping(MORPHO_BLUE).position(marketId, address(protector));
        (uint128 totalSupplyAssets, uint128 totalSupplyShares, uint128 totalBorrowAssets, uint128 totalBorrowShares,,) =
            IMorphoStaticTyping(MORPHO_BLUE).market(marketId);

        collateral = collateralAmount;
        supplied = Math.mulDiv(supplyShares, uint256(totalSupplyAssets) + 1, uint256(totalSupplyShares) + 1e6);
        borrowed = Math.mulDiv(
            borrowShares, uint256(totalBorrowAssets) + 1, uint256(totalBorrowShares) + 1e6, Math.Rounding.Ceil
        );
    }

    // --- Morpho Blue actions ---

    function _morphoSupplyCollateral(
        uint8 marketIndex,
        address loanToken,
        address collateralToken,
        address oracle,
        address irm,
        uint256 lltv,
        uint256 assets
    ) internal view returns (ProtocolAction memory) {
        MarketParams memory marketParams =
            MarketParams({loanToken: loanToken, collateralToken: collateralToken, oracle: oracle, irm: irm, lltv: lltv});

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(collateralToken);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = assets;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: marketIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                IMorphoBase.supplyCollateral.selector, marketParams, assets, address(protector), bytes("")
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _morphoBorrow(
        uint8 marketIndex,
        address loanToken,
        address collateralToken,
        address oracle,
        address irm,
        uint256 lltv,
        uint256 assets
    ) internal view returns (ProtocolAction memory) {
        MarketParams memory marketParams =
            MarketParams({loanToken: loanToken, collateralToken: collateralToken, oracle: oracle, irm: irm, lltv: lltv});

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: marketIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                IMorphoBase.borrow.selector, marketParams, assets, uint256(0), address(protector), address(protector)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _morphoRepay(
        uint8 marketIndex,
        address loanToken,
        address collateralToken,
        address oracle,
        address irm,
        uint256 lltv,
        uint256 assets,
        uint256 shares
    ) internal view returns (ProtocolAction memory) {
        MarketParams memory marketParams =
            MarketParams({loanToken: loanToken, collateralToken: collateralToken, oracle: oracle, irm: irm, lltv: lltv});

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(loanToken);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = assets;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: marketIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                IMorphoBase.repay.selector, marketParams, assets, shares, address(protector), bytes("")
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _morphoWithdrawCollateral(
        uint8 marketIndex,
        address loanToken,
        address collateralToken,
        address oracle,
        address irm,
        uint256 lltv,
        uint256 assets
    ) internal view returns (ProtocolAction memory) {
        MarketParams memory marketParams =
            MarketParams({loanToken: loanToken, collateralToken: collateralToken, oracle: oracle, irm: irm, lltv: lltv});

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: marketIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                IMorphoBase.withdrawCollateral.selector, marketParams, assets, address(protector), address(protector)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _morphoSupply(
        uint8 marketIndex,
        address loanToken,
        address collateralToken,
        address oracle,
        address irm,
        uint256 lltv,
        uint256 assets
    ) internal view returns (ProtocolAction memory) {
        MarketParams memory marketParams =
            MarketParams({loanToken: loanToken, collateralToken: collateralToken, oracle: oracle, irm: irm, lltv: lltv});

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(loanToken);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = assets;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: marketIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                IMorphoBase.supply.selector, marketParams, assets, uint256(0), address(protector), bytes("")
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _morphoWithdraw(
        uint8 marketIndex,
        address loanToken,
        address collateralToken,
        address oracle,
        address irm,
        uint256 lltv,
        uint256 assets,
        uint256 shares
    ) internal view returns (ProtocolAction memory) {
        MarketParams memory marketParams =
            MarketParams({loanToken: loanToken, collateralToken: collateralToken, oracle: oracle, irm: irm, lltv: lltv});

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: marketIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                IMorphoBase.withdraw.selector, marketParams, assets, shares, address(protector), address(protector)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
