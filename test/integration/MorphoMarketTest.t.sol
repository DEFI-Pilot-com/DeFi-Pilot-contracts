// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IMorphoStaticTyping, IMorphoBase, Id, MarketParams} from "../../src/interfaces/morpho/IMorphoMarket.sol";
import {ProdReader1} from "../../src/protocolReaders/ProdReader1.sol";
import {ProtectorTestBase} from "../helpers/ProtectorTestBase.sol";

contract MorphoMarketTest is ProtectorTestBase {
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
    address internal MORPHO_VAULT_V2_FACTORY =
        ProtocolAddressesConfig.getArbitrumMainnetConfig().morphoVaultV2Factory;

    uint8 internal constant WSTETH_INDEX = 0;
    uint8 internal constant USDC_INDEX = 2;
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
    }

    function test_PerformMultipleActions_MorphoMarketSupplyCollateral() external {
        uint256 depositAmount = 0.1 ether;
        deal(WSTETH, address(protector), depositAmount);

        Id marketId = Id.wrap(
            keccak256(abi.encode(USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV))
        );

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(MORPHO_MARKET_INDEX, abi.encode(Id.unwrap(marketId)));
        actions[1] = _morphoSupplyCollateral(
            MORPHO_MARKET_INDEX, USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV, depositAmount
        );

        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 wstethBalance = _getNetProtocolBalance(tokens, amounts, isDebt, WSTETH_INDEX);
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertEq(uint256(wstethBalance), depositAmount);
        assertEq(usdcBalance, 0);
        assertEq(IERC20Extended(WSTETH).balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(WSTETH).allowance(address(protector), MORPHO_BLUE), 0);
    }

    function test_PerformMultipleActions_MorphoMarketBorrow() external {
        uint256 depositAmount = 0.1 ether;
        uint256 borrowAmount = 50 * 1e6;
        deal(WSTETH, address(protector), depositAmount);

        Id marketId = Id.wrap(
            keccak256(abi.encode(USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV))
        );

        ProtocolAction[] memory supplyActions = new ProtocolAction[](2);
        supplyActions[0] = _activateContract(MORPHO_MARKET_INDEX, abi.encode(Id.unwrap(marketId)));
        supplyActions[1] = _morphoSupplyCollateral(
            MORPHO_MARKET_INDEX, USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV, depositAmount
        );

        vm.prank(PILOT);
        protector.performMultipleActions(supplyActions, new bytes(0));

        ProtocolAction[] memory borrowActions = new ProtocolAction[](1);
        borrowActions[0] = _morphoBorrow(
            MORPHO_MARKET_INDEX, USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV, borrowAmount
        );

        vm.prank(PILOT);
        protector.performMultipleActions(borrowActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 wstethBalance = _getNetProtocolBalance(tokens, amounts, isDebt, WSTETH_INDEX);
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertEq(uint256(wstethBalance), depositAmount);
        assertLt(usdcBalance, 0);
        assertApproxEqAbs(uint256(-usdcBalance), borrowAmount, 1);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), borrowAmount);
    }

    function test_PerformMultipleActions_MorphoMarketRepay() external {
        uint256 depositAmount = 0.1 ether;
        uint256 borrowAmount = 50 * 1e6;
        uint256 repayAmount = 25 * 1e6;
        deal(WSTETH, address(protector), depositAmount);

        Id marketId = Id.wrap(
            keccak256(abi.encode(USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV))
        );

        ProtocolAction[] memory supplyActions = new ProtocolAction[](2);
        supplyActions[0] = _activateContract(MORPHO_MARKET_INDEX, abi.encode(Id.unwrap(marketId)));
        supplyActions[1] = _morphoSupplyCollateral(
            MORPHO_MARKET_INDEX, USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV, depositAmount
        );

        vm.prank(PILOT);
        protector.performMultipleActions(supplyActions, new bytes(0));

        ProtocolAction[] memory borrowActions = new ProtocolAction[](1);
        borrowActions[0] = _morphoBorrow(
            MORPHO_MARKET_INDEX, USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV, borrowAmount
        );

        vm.prank(PILOT);
        protector.performMultipleActions(borrowActions, new bytes(0));

        ProtocolAction[] memory repayActions = new ProtocolAction[](1);
        repayActions[0] = _morphoRepay(
            MORPHO_MARKET_INDEX, USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV, repayAmount, 0
        );

        vm.prank(PILOT);
        protector.performMultipleActions(repayActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 wstethBalance = _getNetProtocolBalance(tokens, amounts, isDebt, WSTETH_INDEX);
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertEq(uint256(wstethBalance), depositAmount);
        assertLt(usdcBalance, 0);
        assertApproxEqAbs(uint256(-usdcBalance), borrowAmount - repayAmount, 1);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), borrowAmount - repayAmount);
        assertEq(IERC20Extended(USDC).allowance(address(protector), MORPHO_BLUE), 0);
    }

    function test_PerformMultipleActions_MorphoMarketRepayMax() external {
        uint256 depositAmount = 0.1 ether;
        uint256 borrowAmount = 50 * 1e6;
        deal(WSTETH, address(protector), depositAmount);
        deal(USDC, address(protector), borrowAmount);

        Id marketId = Id.wrap(
            keccak256(abi.encode(USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV))
        );

        ProtocolAction[] memory supplyActions = new ProtocolAction[](2);
        supplyActions[0] = _activateContract(MORPHO_MARKET_INDEX, abi.encode(Id.unwrap(marketId)));
        supplyActions[1] = _morphoSupplyCollateral(
            MORPHO_MARKET_INDEX, USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV, depositAmount
        );

        vm.prank(PILOT);
        protector.performMultipleActions(supplyActions, new bytes(0));

        ProtocolAction[] memory borrowActions = new ProtocolAction[](1);
        borrowActions[0] = _morphoBorrow(
            MORPHO_MARKET_INDEX, USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV, borrowAmount
        );

        vm.prank(PILOT);
        protector.performMultipleActions(borrowActions, new bytes(0));

        IMorphoStaticTyping morpho = IMorphoStaticTyping(MORPHO_BLUE);
        (, uint128 borrowShares,) = morpho.position(marketId, address(protector));

        ProtocolAction[] memory repayActions = new ProtocolAction[](1);
        repayActions[0] = _morphoRepay(
            MORPHO_MARKET_INDEX, USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV, 0, uint256(borrowShares)
        );
        repayActions[0].approved_amounts[0] = type(uint256).max;

        vm.prank(PILOT);
        protector.performMultipleActions(repayActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 wstethBalance = _getNetProtocolBalance(tokens, amounts, isDebt, WSTETH_INDEX);
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        (, uint128 borrowSharesAfter,) = morpho.position(marketId, address(protector));
        assertEq(borrowSharesAfter, 0);
        assertEq(usdcBalance, 0);
        assertEq(uint256(wstethBalance), depositAmount);
        assertEq(IERC20Extended(USDC).allowance(address(protector), MORPHO_BLUE), 0);
    }

    function test_PerformMultipleActions_MorphoMarketWithdrawCollateral() external {
        uint256 depositAmount = 0.1 ether;
        uint256 withdrawAmount = 0.05 ether;
        deal(WSTETH, address(protector), depositAmount);

        Id marketId = Id.wrap(
            keccak256(abi.encode(USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV))
        );

        ProtocolAction[] memory supplyActions = new ProtocolAction[](2);
        supplyActions[0] = _activateContract(MORPHO_MARKET_INDEX, abi.encode(Id.unwrap(marketId)));
        supplyActions[1] = _morphoSupplyCollateral(
            MORPHO_MARKET_INDEX, USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV, depositAmount
        );

        vm.prank(PILOT);
        protector.performMultipleActions(supplyActions, new bytes(0));

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _morphoWithdrawCollateral(
            MORPHO_MARKET_INDEX, USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV, withdrawAmount
        );

        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 wstethBalance = _getNetProtocolBalance(tokens, amounts, isDebt, WSTETH_INDEX);

        assertEq(uint256(wstethBalance), depositAmount - withdrawAmount);
        assertEq(IERC20Extended(WSTETH).balanceOf(address(protector)), withdrawAmount);
    }

    function test_PerformMultipleActions_MorphoMarketWithdrawCollateralMax() external {
        uint256 depositAmount = 0.1 ether;
        deal(WSTETH, address(protector), depositAmount);

        Id marketId = Id.wrap(
            keccak256(abi.encode(USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV))
        );

        ProtocolAction[] memory supplyActions = new ProtocolAction[](2);
        supplyActions[0] = _activateContract(MORPHO_MARKET_INDEX, abi.encode(Id.unwrap(marketId)));
        supplyActions[1] = _morphoSupplyCollateral(
            MORPHO_MARKET_INDEX, USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV, depositAmount
        );

        vm.prank(PILOT);
        protector.performMultipleActions(supplyActions, new bytes(0));

        IMorphoStaticTyping morpho = IMorphoStaticTyping(MORPHO_BLUE);
        (,, uint128 collateral) = morpho.position(marketId, address(protector));
        uint256 withdrawAmount = uint256(collateral);

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _morphoWithdrawCollateral(
            MORPHO_MARKET_INDEX, USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV, withdrawAmount
        );

        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 wstethBalance = _getNetProtocolBalance(tokens, amounts, isDebt, WSTETH_INDEX);

        assertEq(wstethBalance, 0);
        assertEq(IERC20Extended(WSTETH).balanceOf(address(protector)), depositAmount);
        (,, uint128 collateralAfter) = morpho.position(marketId, address(protector));
        assertEq(collateralAfter, 0);
    }

    function test_PerformMultipleActions_MorphoMarketSupply() external {
        uint256 supplyAmount = 1000 * 1e6;
        deal(USDC, address(protector), supplyAmount);

        Id marketId = Id.wrap(
            keccak256(abi.encode(USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV))
        );

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(MORPHO_MARKET_INDEX, abi.encode(Id.unwrap(marketId)));
        actions[1] = _morphoSupply(
            MORPHO_MARKET_INDEX, USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV, supplyAmount
        );

        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertApproxEqAbs(uint256(usdcBalance), supplyAmount, 1);
        assertLe(uint256(usdcBalance), supplyAmount);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(USDC).allowance(address(protector), MORPHO_BLUE), 0);
    }

    function test_PerformMultipleActions_MorphoMarketWithdraw() external {
        uint256 supplyAmount = 1000 * 1e6;
        uint256 withdrawAmount = 400 * 1e6;
        deal(USDC, address(protector), supplyAmount);

        Id marketId = Id.wrap(
            keccak256(abi.encode(USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV))
        );

        ProtocolAction[] memory supplyActions = new ProtocolAction[](2);
        supplyActions[0] = _activateContract(MORPHO_MARKET_INDEX, abi.encode(Id.unwrap(marketId)));
        supplyActions[1] = _morphoSupply(
            MORPHO_MARKET_INDEX, USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV, supplyAmount
        );

        vm.prank(PILOT);
        protector.performMultipleActions(supplyActions, new bytes(0));

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _morphoWithdraw(
            MORPHO_MARKET_INDEX, USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV, withdrawAmount, 0
        );

        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertApproxEqAbs(uint256(usdcBalance), supplyAmount - withdrawAmount, 2);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), withdrawAmount);
    }

    function test_PerformMultipleActions_MorphoMarketWithdrawMax() external {
        uint256 supplyAmount = 1000 * 1e6;
        deal(USDC, address(protector), supplyAmount);

        Id marketId = Id.wrap(
            keccak256(abi.encode(USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV))
        );

        ProtocolAction[] memory supplyActions = new ProtocolAction[](2);
        supplyActions[0] = _activateContract(MORPHO_MARKET_INDEX, abi.encode(Id.unwrap(marketId)));
        supplyActions[1] = _morphoSupply(
            MORPHO_MARKET_INDEX, USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV, supplyAmount
        );

        vm.prank(PILOT);
        protector.performMultipleActions(supplyActions, new bytes(0));

        IMorphoStaticTyping morpho = IMorphoStaticTyping(MORPHO_BLUE);
        (uint256 supplyShares,,) = morpho.position(marketId, address(protector));

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _morphoWithdraw(
            MORPHO_MARKET_INDEX, USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV, 0, supplyShares
        );

        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertEq(usdcBalance, 0);
        assertApproxEqAbs(IERC20Extended(USDC).balanceOf(address(protector)), supplyAmount, 1);
        (uint256 supplySharesAfter,,) = morpho.position(marketId, address(protector));
        assertEq(supplySharesAfter, 0);
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.action_lock_seconds = 1;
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
