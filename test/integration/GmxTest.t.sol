// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {ProdReader2} from "../../src/protocolReaders/ProdReader2.sol";
import {IDataStore} from "../../src/interfaces/gmx/IDataStore.sol";
import {IReader} from "../../src/interfaces/gmx/IReader.sol";
import {Market} from "../../src/interfaces/gmx/libraries/Market.sol";
import {MarketUtils} from "../../src/interfaces/gmx/libraries/MarketUtils.sol";
import {Price} from "../../src/interfaces/gmx/libraries/Price.sol";
import {ProtectorTestBase} from "../helpers/ProtectorTestBase.sol";
import {IExchangeRouter} from "./IGmxIntegrationExchangeRouter.sol";

interface IWETH {
    function withdraw(uint256 wad) external;
}

contract GmxTest is ProtectorTestBase {
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;

    address internal GMX_DATA_STORE = ProtocolAddressesConfig.getArbitrumMainnetConfig().gmxDataStore;
    address internal GMX_READER = ProtocolAddressesConfig.getArbitrumMainnetConfig().gmxReader;
    address internal GMX_ROUTER = ProtocolAddressesConfig.getArbitrumMainnetConfig().gmxRouter;
    address internal GMX_APPROVAL_ROUTER = ProtocolAddressesConfig.getArbitrumMainnetConfig().gmxApprovalRouter;
    address internal constant GMX_ORDER_VAULT = 0xF89e77e8Dc11691C9e8757e84aaFbCD8A67d7A55;
    address internal constant GMX_WITHDRAWAL_VAULT = 0x0628D46b5D145f183AdB6Ef1f2c97eD1C4701C55;
    address internal constant GMX_ETH_USD_MARKET = 0x70d95587d40A2caf56bd97485aB3Eec10Bee6336;

    uint8 internal constant GMX_ETH_USD_MARKET_INDEX = 225;
    uint256 internal constant GMX_FEE_FACTOR_PRECISION = 1e30;
    uint8 internal constant GMX_SWAP_PRICING_DEPOSIT = 3;
    uint8 internal constant GMX_SWAP_PRICING_WITHDRAWAL = 4;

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
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            GMX_DATA_STORE,
            GMX_READER,
            GMX_ROUTER,
            GMX_APPROVAL_ROUTER
        );

        protector = new ProtectorV2(_buildConfigWithReader());
    }

    function test_PerformMultipleActions_GmxBuyGm() external {
        uint256 amountInUSDC = 100 * 1e6;
        uint256 executionFee = 0.001 ether;
        deal(USDC, address(protector), amountInUSDC);
        deal(WETH, address(protector), executionFee);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](2);
        prepareActions[0] = _activateContract(GMX_ETH_USD_MARKET_INDEX, abi.encode(GMX_ETH_USD_MARKET));
        prepareActions[1] = _gmxUnwrapWeth(GMX_ETH_USD_MARKET_INDEX, executionFee);
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        deal(WETH, PILOT, executionFee);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), executionFee);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] =
            _gmxBuyGm(GMX_ETH_USD_MARKET_INDEX, GMX_ETH_USD_MARKET, WETH, USDC, amountInUSDC, executionFee);
        actions[0].donation_mt_amount = executionFee;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, _getActiveContractFlags());
        int256 pendingUsdc = _getNetProtocolBalance(tokens, amounts, isDebt, protector.USDC_INDEX());
        uint256 amountMinusFees = _pendingDepositAmount(GMX_ETH_USD_MARKET, amountInUSDC);
        assertLe(pendingUsdc, int256(amountMinusFees));
        assertApproxEqRel(pendingUsdc, int256(amountMinusFees), 1e16);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(USDC).allowance(address(protector), GMX_APPROVAL_ROUTER), 0);
    }

    function test_PerformMultipleActions_GmxSellGm() external {
        uint256 gmTokensToSell = 10 * 1e18;
        uint256 executionFee = 0.001 ether;
        deal(GMX_ETH_USD_MARKET, address(protector), gmTokensToSell);
        deal(WETH, address(protector), executionFee);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](2);
        prepareActions[0] = _activateContract(GMX_ETH_USD_MARKET_INDEX, abi.encode(GMX_ETH_USD_MARKET));
        prepareActions[1] = _gmxUnwrapWeth(GMX_ETH_USD_MARKET_INDEX, executionFee);
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        deal(WETH, PILOT, executionFee);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), executionFee);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _gmxSellGm(GMX_ETH_USD_MARKET_INDEX, GMX_ETH_USD_MARKET, gmTokensToSell, executionFee);
        actions[0].donation_mt_amount = executionFee;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, _getActiveContractFlags());
        assertGt(_getNetProtocolBalance(tokens, amounts, isDebt, protector.NATIVE_INDEX()), 0);
        assertEq(IERC20Extended(GMX_ETH_USD_MARKET).balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(GMX_ETH_USD_MARKET).allowance(address(protector), GMX_APPROVAL_ROUTER), 0);
    }

    function test_PerformMultipleActions_GmxCancelDeposit() external {
        uint256 amountInUSDC = 100 * 1e6;
        uint256 executionFee = 0.001 ether;
        deal(USDC, address(protector), amountInUSDC);
        deal(WETH, address(protector), executionFee);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](2);
        prepareActions[0] = _activateContract(GMX_ETH_USD_MARKET_INDEX, abi.encode(GMX_ETH_USD_MARKET));
        prepareActions[1] = _gmxUnwrapWeth(GMX_ETH_USD_MARKET_INDEX, executionFee);
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        deal(WETH, PILOT, executionFee);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), executionFee);

        ProtocolAction[] memory buyActions = new ProtocolAction[](1);
        buyActions[0] =
            _gmxBuyGm(GMX_ETH_USD_MARKET_INDEX, GMX_ETH_USD_MARKET, WETH, USDC, amountInUSDC, executionFee);
        buyActions[0].donation_mt_amount = executionFee;
        vm.prank(PILOT);
        protector.performMultipleActions(buyActions, new bytes(0));

        bytes32 depositListKey = keccak256(abi.encode(keccak256(abi.encode("ACCOUNT_DEPOSIT_LIST")), address(protector)));
        bytes32 depositKey = IDataStore(GMX_DATA_STORE).getBytes32ValuesAt(depositListKey, 0, 1)[0];
        vm.warp(block.timestamp + 301);

        ProtocolAction[] memory cancelActions = new ProtocolAction[](1);
        cancelActions[0] = _gmxCancelDeposit(GMX_ETH_USD_MARKET_INDEX, depositKey);
        vm.prank(PILOT);
        protector.performMultipleActions(cancelActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, _getActiveContractFlags());
        assertEq(_getNetProtocolBalance(tokens, amounts, isDebt, protector.USDC_INDEX()), 0);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), amountInUSDC);
        assertEq(IDataStore(GMX_DATA_STORE).getBytes32ValuesAt(depositListKey, 0, 1).length, 0);
    }

    function test_PerformMultipleActions_GmxCancelWithdrawal() external {
        uint256 gmTokensToSell = 10 * 1e18;
        uint256 executionFee = 0.001 ether;
        deal(GMX_ETH_USD_MARKET, address(protector), gmTokensToSell);
        deal(WETH, address(protector), executionFee);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](2);
        prepareActions[0] = _activateContract(GMX_ETH_USD_MARKET_INDEX, abi.encode(GMX_ETH_USD_MARKET));
        prepareActions[1] = _gmxUnwrapWeth(GMX_ETH_USD_MARKET_INDEX, executionFee);
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        deal(WETH, PILOT, executionFee);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), executionFee);

        ProtocolAction[] memory sellActions = new ProtocolAction[](1);
        sellActions[0] = _gmxSellGm(GMX_ETH_USD_MARKET_INDEX, GMX_ETH_USD_MARKET, gmTokensToSell, executionFee);
        sellActions[0].donation_mt_amount = executionFee;
        vm.prank(PILOT);
        protector.performMultipleActions(sellActions, new bytes(0));

        bytes32 withdrawalListKey =
            keccak256(abi.encode(keccak256(abi.encode("ACCOUNT_WITHDRAWAL_LIST")), address(protector)));
        bytes32 withdrawalKey = IDataStore(GMX_DATA_STORE).getBytes32ValuesAt(withdrawalListKey, 0, 1)[0];
        vm.warp(block.timestamp + 301);

        ProtocolAction[] memory cancelActions = new ProtocolAction[](1);
        cancelActions[0] = _gmxCancelWithdrawal(GMX_ETH_USD_MARKET_INDEX, withdrawalKey);
        vm.prank(PILOT);
        protector.performMultipleActions(cancelActions, new bytes(0));

        assertEq(IERC20Extended(GMX_ETH_USD_MARKET).balanceOf(address(protector)), gmTokensToSell);
        assertEq(IDataStore(GMX_DATA_STORE).getBytes32ValuesAt(withdrawalListKey, 0, 1).length, 0);
    }

    function test_PerformMultipleActions_GmxUnwrapWeth() external {
        uint256 amount = 0.001 ether;
        deal(WETH, address(protector), amount);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(GMX_ETH_USD_MARKET_INDEX, abi.encode(GMX_ETH_USD_MARKET));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        uint256 ethBefore = address(protector).balance;

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _gmxUnwrapWeth(GMX_ETH_USD_MARKET_INDEX, amount);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore - amount);
        assertEq(address(protector).balance, ethBefore + amount);
    }

    function _pendingDepositAmount(address market, uint256 amount) internal view returns (uint256) {
        uint256 depositFeeFactor = IDataStore(GMX_DATA_STORE).getUint(
            keccak256(abi.encode(keccak256(abi.encode("DEPOSIT_FEE_FACTOR")), market, false))
        );
        uint256 withdrawalFeeFactor = IDataStore(GMX_DATA_STORE).getUint(
            keccak256(abi.encode(keccak256(abi.encode("WITHDRAWAL_FEE_FACTOR")), market, false))
        );
        uint256 netFactor = (GMX_FEE_FACTOR_PRECISION - depositFeeFactor)
            * (GMX_FEE_FACTOR_PRECISION - withdrawalFeeFactor) / GMX_FEE_FACTOR_PRECISION;
        return amount * netFactor / GMX_FEE_FACTOR_PRECISION;
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
    }

    function _gmxMarketPrices(address market)
        internal
        view
        returns (Market.Props memory marketProps, MarketUtils.MarketPrices memory prices)
    {
        marketProps = IReader(GMX_READER).getMarket(GMX_DATA_STORE, market);
        (IERC20Extended[] memory tokens, uint256[] memory feedPrices, TokenConfig[] memory configs) =
            protector.getTokensInfo(true, true, false);
        for (uint256 i = 0; i < tokens.length; i++) {
            uint256 price = feedPrices[i] * 10 ** (30 - configs[i].feed_decimals - configs[i].token_decimals);
            if (address(tokens[i]) == marketProps.indexToken) prices.indexTokenPrice = Price.Props(price, price);
            if (address(tokens[i]) == marketProps.longToken) prices.longTokenPrice = Price.Props(price, price);
            if (address(tokens[i]) == marketProps.shortToken) prices.shortTokenPrice = Price.Props(price, price);
        }
    }

    // --- GMX actions ---

    function _gmxBuyGm(
        uint8 slotIndex,
        address market,
        address longToken,
        address shortToken,
        uint256 amountInShortToken,
        uint256 executionFee
    ) internal view returns (ProtocolAction memory) {
        (Market.Props memory marketProps, MarketUtils.MarketPrices memory prices) = _gmxMarketPrices(market);
        uint256 minMarketTokens = IReader(GMX_READER).getDepositAmountOut(
            GMX_DATA_STORE, marketProps, prices, 0, amountInShortToken, address(0), GMX_SWAP_PRICING_DEPOSIT, true
        ) * 995 / 1000;

        IExchangeRouter.CreateDepositParams memory params = IExchangeRouter.CreateDepositParams({
            addresses: IExchangeRouter.DepositAddresses({
                receiver: address(protector),
                callbackContract: address(0),
                uiFeeReceiver: address(0),
                market: market,
                initialLongToken: longToken,
                initialShortToken: shortToken,
                longTokenSwapPath: new address[](0),
                shortTokenSwapPath: new address[](0)
            }),
            minMarketTokens: minMarketTokens,
            shouldUnwrapNativeToken: false,
            executionFee: executionFee,
            callbackGasLimit: 0,
            dataList: new bytes32[](0)
        });

        bytes[] memory calls = new bytes[](3);
        calls[0] = abi.encodeWithSelector(IExchangeRouter.sendWnt.selector, GMX_ORDER_VAULT, executionFee);
        calls[1] =
            abi.encodeWithSelector(IExchangeRouter.sendTokens.selector, shortToken, GMX_ORDER_VAULT, amountInShortToken);
        calls[2] = abi.encodeWithSelector(IExchangeRouter.createDeposit.selector, params);

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(shortToken);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amountInShortToken;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: executionFee,
            data: abi.encodeWithSelector(IExchangeRouter.multicall.selector, calls),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _gmxSellGm(uint8 slotIndex, address market, uint256 gmAmount, uint256 executionFee)
        internal
        view
        returns (ProtocolAction memory)
    {
        (Market.Props memory marketProps, MarketUtils.MarketPrices memory prices) = _gmxMarketPrices(market);
        (uint256 longOut, uint256 shortOut) = IReader(GMX_READER).getWithdrawalAmountOut(
            GMX_DATA_STORE, marketProps, prices, gmAmount, address(0), GMX_SWAP_PRICING_WITHDRAWAL
        );

        IExchangeRouter.CreateWithdrawalParams memory params = IExchangeRouter.CreateWithdrawalParams({
            addresses: IExchangeRouter.WithdrawalAddresses({
                receiver: address(protector),
                callbackContract: address(0),
                uiFeeReceiver: address(0),
                market: market,
                longTokenSwapPath: new address[](0),
                shortTokenSwapPath: new address[](0)
            }),
            minLongTokenAmount: longOut * 995 / 1000,
            minShortTokenAmount: shortOut * 995 / 1000,
            shouldUnwrapNativeToken: false,
            executionFee: executionFee,
            callbackGasLimit: 0,
            dataList: new bytes32[](0)
        });

        bytes[] memory calls = new bytes[](3);
        calls[0] = abi.encodeWithSelector(IExchangeRouter.sendWnt.selector, GMX_WITHDRAWAL_VAULT, executionFee);
        calls[1] = abi.encodeWithSelector(IExchangeRouter.sendTokens.selector, market, GMX_WITHDRAWAL_VAULT, gmAmount);
        calls[2] = abi.encodeWithSelector(IExchangeRouter.createWithdrawal.selector, params);

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(market);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = gmAmount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: executionFee,
            data: abi.encodeWithSelector(IExchangeRouter.multicall.selector, calls),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _gmxUnwrapWeth(uint8 slotIndex, uint256 amount) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IWETH.withdraw.selector, amount),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _gmxCancelDeposit(uint8 slotIndex, bytes32 key) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IExchangeRouter.cancelDeposit.selector, key),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _gmxCancelWithdrawal(uint8 slotIndex, bytes32 key) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IExchangeRouter.cancelWithdrawal.selector, key),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
