// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtectorExtension, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IDataStore} from "../../../src/interfaces/gmx/IDataStore.sol";
import {IReader} from "../../../src/interfaces/gmx/IReader.sol";
import {Market} from "../../../src/interfaces/gmx/libraries/Market.sol";
import {Price} from "../../../src/interfaces/gmx/libraries/Price.sol";
import {Deposit} from "../../../src/interfaces/gmx/libraries/Deposit.sol";
import {DepositUtils} from "../../../src/interfaces/gmx/libraries/DepositUtils.sol";
import {WithdrawalUtils} from "../../../src/interfaces/gmx/libraries/WithdrawalUtils.sol";
import {GmxTestBase, IGmxExchangeRouter, IWeth} from "./GmxTestBase.sol";
import {IGmxAmountOutReader} from "./IGmxAmountOutReader.sol";

/// @notice Arbitrum fork at a pinned block: ProtectorV2 with the WETH/USDC basket of DeploymentConfigV2, 10 WETH of
///         LP and 20 000 USDC, ProdReader2 with the GMX router active at the fork block and slot 225 on the live
///         ETH/USD market; 0.01 ETH is unwrapped for execution fees.
contract GmxLibraryForkTest is GmxTestBase {
    uint256 internal constant FORK_BLOCK = 518_500_000;

    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant GMX_ETH_USD_MARKET = 0x70d95587d40A2caf56bd97485aB3Eec10Bee6336;

    uint8 internal constant SWAP_PRICING_DEPOSIT = 3;
    uint8 internal constant SWAP_PRICING_WITHDRAWAL = 4;
    uint256 internal constant EXECUTION_FEE = 0.001 ether;

    address internal GMX_DATA_STORE = ProtocolAddressesConfig.getArbitrumMainnetConfig().gmxDataStore;
    address internal GMX_READER = ProtocolAddressesConfig.getArbitrumMainnetConfig().gmxReader;

    function setUp() public override {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"), FORK_BLOCK);
        GMX_ROUTER = 0x7dE39FF2e232A2203196788d37e234cF8F1b83f1;
        GMX_APPROVAL_ROUTER = ProtocolAddressesConfig.getArbitrumMainnetConfig().gmxApprovalRouter;

        reader = _deployReader(GMX_DATA_STORE, GMX_READER, GMX_ROUTER, GMX_APPROVAL_ROUTER);

        Config memory config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);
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
        actions[0] = _activateContract(ETH_SLOT, abi.encode(GMX_ETH_USD_MARKET));
        actions[1] = _action(abi.encodeCall(IWeth.withdraw, (0.01 ether)), address(0), 0, 0);
        _perform(actions);
    }

    function test_GetTokenBalances_GmValuedAsGmxWithdrawalPays() external {
        uint256 gmAmount = 100_000e18;
        deal(GMX_ETH_USD_MARKET, address(protector), gmAmount);
        IGmxAmountOutReader.MarketPrices memory prices = _protectorPrices();
        Market.Props memory market = IReader(GMX_READER).getMarket(GMX_DATA_STORE, GMX_ETH_USD_MARKET);

        (uint256 wethOut, uint256 usdcOut) = IGmxAmountOutReader(GMX_READER)
            .getWithdrawalAmountOut(GMX_DATA_STORE, market, prices, gmAmount, address(0), SWAP_PRICING_WITHDRAWAL);
        uint256 paidInWeth = wethOut + protector.getMainTokenValue(protector.USDC_INDEX(), usdcOut);
        uint256 oneUsdcUnitInWeth = protector.getMainTokenValue(protector.USDC_INDEX(), 1);

        assertGt(wethOut, 0, "GMX pays the long token");
        assertGt(usdcOut, 0, "GMX pays the short token");
        assertApproxEqAbs(_reported(WETH), paidInWeth, 2 * oneUsdcUnitInWeth, "GM valued at what GMX pays out");
    }

    /// @dev BREAKING_CHANGES 30.10: a pending deposit is worth at most the amounts less the deposit fee, and at most
    ///      what the GM GMX mints for it pays out on a withdrawal (0.033% less on the pinned block).
    function test_PerformMultipleActions_DepositRequestReportedNetOfFees() external {
        assertEq(_feeFactor(DEPOSIT_FEE_FACTOR), 7e26, "live deposit fee factor at the pinned block: 0.07%");
        assertEq(_feeFactor(WITHDRAWAL_FEE_FACTOR), 0, "live withdrawal fee factor at the pinned block: 0");

        _perform(_depositAction(WETH, USDC, 1000e6, EXECUTION_FEE, EXECUTION_FEE));

        bytes32[] memory keys = IDataStore(GMX_DATA_STORE)
            .getBytes32ValuesAt(keccak256(abi.encode(ACCOUNT_DEPOSIT_LIST, address(protector))), 0, 10);
        Deposit.Props memory request = IReader(GMX_READER).getDeposit(GMX_DATA_STORE, keys[0]);
        assertEq(keys.length, 1, "one request of the Protector");
        assertEq(request.addresses.account, address(protector), "request account");
        assertEq(request.addresses.market, GMX_ETH_USD_MARKET, "request market");
        assertEq(request.numbers.initialShortTokenAmount, 1000e6, "GMX recorded the whole USDC leg");
        assertLe(_reported(USDC), 999.3e6, "not above 1000 USDC less the 0.07% deposit fee");
        assertApproxEqAbs(
            protector.getMainTokenValue(protector.USDC_INDEX(), _reported(USDC)),
            _paidForDeposit(1000e6),
            2 * protector.getMainTokenValue(protector.USDC_INDEX(), 1),
            "valued at what the GM it mints pays out"
        );
        assertEq(IERC20Extended(USDC).allowance(address(protector), GMX_APPROVAL_ROUTER), 0, "allowance reset");
    }

    function test_PerformMultipleActions_WithdrawalRequestKeepsGmValue() external {
        uint256 gmAmount = 1000e18;
        deal(GMX_ETH_USD_MARKET, address(protector), gmAmount, true);
        uint256 gmValueBefore = _reported(WETH);

        _perform(_withdrawalAction(gmAmount, EXECUTION_FEE, EXECUTION_FEE));

        assertEq(IERC20Extended(GMX_ETH_USD_MARKET).balanceOf(address(protector)), 0, "GM moved to the vault");
        assertGt(gmValueBefore, 0, "GM had value");
        assertEq(_reported(WETH), gmValueBefore, "pending withdrawal worth the GM it locks");
    }

    /// @dev The guard sees the execution fee and what entering costs: 1000 USDC less what the GM minted for them pays.
    function test_PerformMultipleActions_ExecutionFeeWithinActionLimitAllowed() external {
        int256 navBefore = protector.getMainTokenTotalBalance();
        uint256 entryCost = protector.getMainTokenValue(protector.USDC_INDEX(), 1000e6) - _paidForDeposit(1000e6);

        _perform(_depositAction(WETH, USDC, 1000e6, EXECUTION_FEE, 0));

        uint256 lost = uint256(navBefore - protector.getMainTokenTotalBalance());
        uint256 oneUsdcUnitInWeth = protector.getMainTokenValue(protector.USDC_INDEX(), 1);
        assertGt(entryCost, protector.getMainTokenValue(protector.USDC_INDEX(), 0.7e6), "at least the 0.07% fee");
        assertApproxEqAbs(lost, EXECUTION_FEE + entryCost, 2 * oneUsdcUnitInWeth, "the execution fee and the entry");
    }

    function test_PerformMultipleActions_ExecutionFeeBeyondActionLimitRefused() external {
        ProtocolAction memory action = _depositAction(WETH, USDC, 1000e6, 0.01 ether, 0);

        vm.expectRevert(bytes("E_56"));
        _perform(action);
    }

    /// @dev R-GMX-1 (H9), red on 9e5f2fed, closed by 70c4a18b: a one-sided deposit loses the GMX price impact in the
    ///      keeper transaction, outside both loss limits, unless the pending request is valued at what it mints.
    function test_GetTokenBalances_OneSidedDepositNotCreditedAboveWhatGmxMints() external {
        uint256 usdcAmount = 20_000_000e6;
        deal(USDC, address(protector), usdcAmount);
        _perform(_depositAction(WETH, USDC, usdcAmount, EXECUTION_FEE, EXECUTION_FEE));

        uint256 credited = _reported(WETH) + protector.getMainTokenValue(protector.USDC_INDEX(), _reported(USDC));

        assertLe(credited, _paidForDeposit(usdcAmount), "pending deposit credited above the GM it mints");
    }

    function _depositAction(
        address longToken,
        address shortToken,
        uint256 shortAmount,
        uint256 executionFee,
        uint256 donation
    ) internal returns (ProtocolAction memory) {
        DepositUtils.CreateDepositParams memory params;
        params.addresses.receiver = address(protector);
        params.addresses.market = GMX_ETH_USD_MARKET;
        params.addresses.initialLongToken = longToken;
        params.addresses.initialShortToken = shortToken;
        params.addresses.longTokenSwapPath = new address[](0);
        params.addresses.shortTokenSwapPath = new address[](0);
        params.executionFee = executionFee;
        params.dataList = new bytes32[](0);

        params.minMarketTokens = _withinLimit(
            IGmxAmountOutReader(GMX_READER)
                .getDepositAmountOut(
                    GMX_DATA_STORE,
                    IReader(GMX_READER).getMarket(GMX_DATA_STORE, GMX_ETH_USD_MARKET),
                    _protectorPrices(),
                    0,
                    shortAmount,
                    address(0),
                    SWAP_PRICING_DEPOSIT,
                    true
                )
        );

        bytes[] memory calls = new bytes[](3);
        calls[0] = abi.encodeCall(IGmxExchangeRouter.sendWnt, (DEPOSIT_VAULT, executionFee));
        calls[1] = abi.encodeCall(IGmxExchangeRouter.sendTokens, (shortToken, DEPOSIT_VAULT, shortAmount));
        calls[2] = abi.encodeCall(IGmxExchangeRouter.createDeposit, (params));

        ProtocolAction memory action =
            _action(abi.encodeCall(IGmxExchangeRouter.multicall, (calls)), shortToken, shortAmount, executionFee);
        action.donation_mt_amount = donation;
        if (donation > 0) {
            deal(WETH, PILOT, donation);
            vm.prank(PILOT);
            IERC20Extended(WETH).approve(address(protector), donation);
        }
        return action;
    }

    function _withdrawalAction(uint256 gmAmount, uint256 executionFee, uint256 donation)
        internal
        returns (ProtocolAction memory)
    {
        WithdrawalUtils.CreateWithdrawalParams memory params;
        params.addresses.receiver = address(protector);
        params.addresses.market = GMX_ETH_USD_MARKET;
        params.addresses.longTokenSwapPath = new address[](0);
        params.addresses.shortTokenSwapPath = new address[](0);
        params.executionFee = executionFee;
        params.dataList = new bytes32[](0);
        (uint256 wethOut, uint256 usdcOut) = IGmxAmountOutReader(GMX_READER)
            .getWithdrawalAmountOut(
                GMX_DATA_STORE,
                IReader(GMX_READER).getMarket(GMX_DATA_STORE, GMX_ETH_USD_MARKET),
                _protectorPrices(),
                gmAmount,
                address(0),
                SWAP_PRICING_WITHDRAWAL
            );
        params.minLongTokenAmount = _withinLimit(wethOut);
        params.minShortTokenAmount = _withinLimit(usdcOut);

        bytes[] memory calls = new bytes[](3);
        calls[0] = abi.encodeCall(IGmxExchangeRouter.sendWnt, (WITHDRAWAL_VAULT, executionFee));
        calls[1] = abi.encodeCall(IGmxExchangeRouter.sendTokens, (GMX_ETH_USD_MARKET, WITHDRAWAL_VAULT, gmAmount));
        calls[2] = abi.encodeCall(IGmxExchangeRouter.createWithdrawal, (params));

        ProtocolAction memory action =
            _action(abi.encodeCall(IGmxExchangeRouter.multicall, (calls)), GMX_ETH_USD_MARKET, gmAmount, executionFee);
        action.donation_mt_amount = donation;
        if (donation > 0) {
            deal(WETH, PILOT, donation);
            vm.prank(PILOT);
            IERC20Extended(WETH).approve(address(protector), donation);
        }
        return action;
    }

    /// @dev approvedToken zero means the action approves nothing.
    function _action(bytes memory data, address approvedToken, uint256 approvedAmount, uint256 nativeValue)
        internal
        view
        returns (ProtocolAction memory action)
    {
        action = _gmxAction(ETH_SLOT, data);
        action.native_value = nativeValue;
        if (approvedToken != address(0)) {
            action.approved_tokens = new IERC20Extended[](1);
            action.approved_tokens[0] = IERC20Extended(approvedToken);
            action.approved_amounts = new uint256[](1);
            action.approved_amounts[0] = approvedAmount;
        }
    }

    /// @dev What a USDC deposit into ETH/USD is worth, in WETH: the GM the GMX Reader quotes for it, and what that GM
    ///      pays out on a withdrawal, both at the Protector's prices with the keeper's pricing types.
    function _paidForDeposit(uint256 usdcAmount) internal view returns (uint256) {
        IGmxAmountOutReader.MarketPrices memory prices = _protectorPrices();
        Market.Props memory market = IReader(GMX_READER).getMarket(GMX_DATA_STORE, GMX_ETH_USD_MARKET);
        uint256 gmMinted = IGmxAmountOutReader(GMX_READER)
            .getDepositAmountOut(GMX_DATA_STORE, market, prices, 0, usdcAmount, address(0), SWAP_PRICING_DEPOSIT, true);
        (uint256 wethOut, uint256 usdcOut) = IGmxAmountOutReader(GMX_READER)
            .getWithdrawalAmountOut(GMX_DATA_STORE, market, prices, gmMinted, address(0), SWAP_PRICING_WITHDRAWAL);
        return wethOut + protector.getMainTokenValue(protector.USDC_INDEX(), usdcOut);
    }

    /// @dev The lowest minimum output the reader takes (BREAKING_CHANGES 30.10): the quote less
    ///      ACTION_BALANCE_DELTA_LIMIT.
    function _withinLimit(uint256 quote) internal view returns (uint256) {
        return quote - quote * protector.ACTION_BALANCE_DELTA_LIMIT() / 1e18;
    }

    function _feeFactor(bytes32 feeKind) internal view returns (uint256) {
        return IDataStore(GMX_DATA_STORE).getUint(keccak256(abi.encode(feeKind, GMX_ETH_USD_MARKET, false)));
    }

    /// @dev Protector's Chainlink prices per smallest token unit with 30 decimals, min == max, as GMX takes prices.
    function _protectorPrices() internal view returns (IGmxAmountOutReader.MarketPrices memory prices) {
        uint256 wethPrice = _priceE30(protector.WETH_INDEX());
        uint256 usdcPrice = _priceE30(protector.USDC_INDEX());
        prices.indexTokenPrice = Price.Props({min: wethPrice, max: wethPrice});
        prices.longTokenPrice = Price.Props({min: wethPrice, max: wethPrice});
        prices.shortTokenPrice = Price.Props({min: usdcPrice, max: usdcPrice});
    }

    function _priceE30(uint8 tokenIndex) internal view returns (uint256) {
        TokenConfig memory config = protector.getToken(tokenIndex);
        (, int256 price,,,) = config.price_feed.latestRoundData();
        return uint256(price) * 10 ** (30 - uint256(config.feed_decimals) - uint256(config.token_decimals));
    }
}
