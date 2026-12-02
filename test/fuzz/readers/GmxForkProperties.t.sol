// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtectorExtension, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {IDataStore} from "../../../src/interfaces/gmx/IDataStore.sol";
import {IReader} from "../../../src/interfaces/gmx/IReader.sol";
import {Market} from "../../../src/interfaces/gmx/libraries/Market.sol";
import {MarketUtils} from "../../../src/interfaces/gmx/libraries/MarketUtils.sol";
import {Price} from "../../../src/interfaces/gmx/libraries/Price.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";
import {IExchangeRouter} from "./IGmxFuzzExchangeRouter.sol";

interface IWETH {
    function withdraw(uint256 wad) external;
}

/// forge-config: default.fuzz.runs = 10
contract GmxForkProperties is ProtectorTestBase {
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
    uint256 internal constant EXECUTION_FEE = 0.001 ether;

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
        actions[0] = _activateContract(GMX_ETH_USD_MARKET_INDEX, abi.encode(GMX_ETH_USD_MARKET));
        actions[1] = _gmxUnwrapWeth(GMX_ETH_USD_MARKET_INDEX, EXECUTION_FEE);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        deal(WETH, PILOT, EXECUTION_FEE);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), EXECUTION_FEE);
    }

    function testFuzz_PerformMultipleActions_PendingDepositNotAboveAmountMinusFees(uint256 amount) external {
        // From 1 USDC: on dust deposits (tens of units) GMX itself loses about one unit to rounding,
        // which is a few percent of the amount and is rightly refused by the balance guard (E_56).
        uint256 amountInUsdc = bound(amount, 1e6, IERC20Extended(USDC).balanceOf(address(protector)));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _gmxBuyGm(GMX_ETH_USD_MARKET_INDEX, GMX_ETH_USD_MARKET, WETH, USDC, amountInUsdc, EXECUTION_FEE);
        actions[0].donation_mt_amount = EXECUTION_FEE;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertLe(
            _getReportedAmount(USDC),
            _pendingDepositAmount(GMX_ETH_USD_MARKET, amountInUsdc),
            "pending deposit above the amount minus fees"
        );
        assertEq(
            IERC20Extended(USDC).allowance(address(protector), GMX_APPROVAL_ROUTER),
            0,
            "USDC allowance left to the approval router"
        );
    }

    function testFuzz_PerformMultipleActions_PendingWithdrawalKeepsNavWithinFees(uint256 gmAmount) external {
        uint256 gmToSell = bound(gmAmount, 1e15, 10_000e18);
        deal(GMX_ETH_USD_MARKET, address(protector), gmToSell, true);

        uint256 gmValueBefore = _getReportedAmount(WETH);
        int256 navBefore = protector.getMainTokenTotalBalance();
        uint256 withdrawalFeeFactor = IDataStore(GMX_DATA_STORE).getUint(
            keccak256(abi.encode(keccak256(abi.encode("WITHDRAWAL_FEE_FACTOR")), GMX_ETH_USD_MARKET, false))
        );

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _gmxSellGm(GMX_ETH_USD_MARKET_INDEX, GMX_ETH_USD_MARKET, gmToSell, EXECUTION_FEE);
        actions[0].donation_mt_amount = EXECUTION_FEE;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        int256 navAfter = protector.getMainTokenTotalBalance();
        uint256 withdrawalFee = gmValueBefore * withdrawalFeeFactor / (GMX_FEE_FACTOR_PRECISION - withdrawalFeeFactor);

        assertEq(IERC20Extended(GMX_ETH_USD_MARKET).balanceOf(address(protector)), 0, "GM left after the sale");
        assertGt(_getReportedAmount(WETH), 0, "no pending withdrawal reported");
        assertLe(navBefore - navAfter, int256(withdrawalFee + 1), "NAV dropped by more than the fees");
        assertEq(
            IERC20Extended(GMX_ETH_USD_MARKET).allowance(address(protector), GMX_APPROVAL_ROUTER),
            0,
            "GM allowance left to the approval router"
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
            reader.getTokenBalances(protector, bytes32(uint256(1) << GMX_ETH_USD_MARKET_INDEX));
        for (uint256 i = 0; i < tokens.length; i++) {
            if (address(tokens[i]) == token) amount += amounts[i];
        }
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
}
