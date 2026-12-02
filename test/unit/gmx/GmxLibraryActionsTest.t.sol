// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {stdError} from "forge-std/StdError.sol";
import {ActionType, ProtectorV2, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {Market} from "../../../src/interfaces/gmx/libraries/Market.sol";
import {DepositUtils} from "../../../src/interfaces/gmx/libraries/DepositUtils.sol";
import {WithdrawalUtils} from "../../../src/interfaces/gmx/libraries/WithdrawalUtils.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {MockGmxReader} from "./GmxMocks.sol";
import {GmxTestBase, IGmxExchangeRouter, IWeth} from "./GmxTestBase.sol";

contract GmxLibraryActionsTest is GmxTestBase {
    uint8 internal constant FREE_SLOT = 230;

    function test_GetActionTypeBySelector_MulticallGoesToCalldataCheck() external view {
        (ActionType actionType, address callee, address approvalReceiver) =
            reader.getActionTypeBySelector(protector, ETH_SLOT, IGmxExchangeRouter.multicall.selector);

        assertEq(uint8(actionType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED), "multicall type");
        assertEq(callee, GMX_ROUTER, "callee is the ExchangeRouter");
        assertEq(approvalReceiver, GMX_APPROVAL_ROUTER, "approvals go to the GMX Router");
    }

    function test_GetActionTypeBySelector_WethUnwrapAllowedWithoutBalanceChange() external view {
        (ActionType actionType, address callee, address approvalReceiver) =
            reader.getActionTypeBySelector(protector, BTC_SLOT, IWeth.withdraw.selector);

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE), "withdraw type");
        assertEq(callee, address(weth), "callee is WETH");
        assertEq(approvalReceiver, address(weth), "approval receiver is WETH");
    }

    function test_GetActionTypeBySelector_CancelsGoToCalldataCheck() external view {
        (ActionType depositCancel, address depositCallee, address depositApproval) =
            reader.getActionTypeBySelector(protector, ETH_SLOT, IGmxExchangeRouter.cancelDeposit.selector);
        (ActionType withdrawalCancel, address withdrawalCallee,) =
            reader.getActionTypeBySelector(protector, ETH_SLOT, IGmxExchangeRouter.cancelWithdrawal.selector);

        assertEq(uint8(depositCancel), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED), "cancelDeposit type");
        assertEq(uint8(withdrawalCancel), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED), "cancelWithdrawal type");
        assertEq(depositCallee, GMX_ROUTER, "cancelDeposit callee is the ExchangeRouter");
        assertEq(withdrawalCallee, GMX_ROUTER, "cancelWithdrawal callee is the ExchangeRouter");
        assertEq(depositApproval, GMX_APPROVAL_ROUTER, "selector stage names the GMX Router");
    }

    function test_GetActionTypeBySelector_DirectRouterCallsRefused() external view {
        bytes4[7] memory selectors = [
            IGmxExchangeRouter.sendNativeToken.selector,
            IGmxExchangeRouter.sendWnt.selector,
            IGmxExchangeRouter.sendTokens.selector,
            IGmxExchangeRouter.createDeposit.selector,
            IGmxExchangeRouter.createWithdrawal.selector,
            bytes4(keccak256("approve(address,uint256)")),
            bytes4(keccak256("transfer(address,uint256)"))
        ];
        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee, address approvalReceiver) =
                reader.getActionTypeBySelector(protector, ETH_SLOT, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), "selector refused");
            assertEq(callee, address(0), "no callee");
            assertEq(approvalReceiver, address(0), "no approval receiver");
        }
    }

    function test_GetActionTypeBySelector_SlotWithoutMarketRefused() external {
        _perform(_activate(readerIndex, FREE_SLOT, hex"00"));

        (ActionType activeWithoutData,,) =
            reader.getActionTypeBySelector(protector, FREE_SLOT, IGmxExchangeRouter.multicall.selector);
        (ActionType neverActivated,,) =
            reader.getActionTypeBySelector(protector, FREE_SLOT + 1, IGmxExchangeRouter.multicall.selector);
        (ActionType unwrapNoData,,) = reader.getActionTypeBySelector(protector, FREE_SLOT, IWeth.withdraw.selector);

        assertEq(uint8(activeWithoutData), uint8(ActionType.NOT_ALLOWED), "slot activated without a market");
        assertEq(uint8(neverActivated), uint8(ActionType.NOT_ALLOWED), "slot never activated");
        assertEq(uint8(unwrapNoData), uint8(ActionType.NOT_ALLOWED), "unwrap needs a market in the slot");
    }

    function test_GetActionTypeBySelector_ZeroMarketInSlotRefused() external {
        vm.mockCall(
            address(protector),
            abi.encodeCall(protector.reader_data, (IProtocolReaderV2(address(reader)), ETH_SLOT)),
            abi.encode(abi.encode(address(0)))
        );

        (ActionType multicallType,,) =
            reader.getActionTypeBySelector(protector, ETH_SLOT, IGmxExchangeRouter.multicall.selector);
        (ActionType unwrapType,,) = reader.getActionTypeBySelector(protector, ETH_SLOT, IWeth.withdraw.selector);

        assertEq(uint8(multicallType), uint8(ActionType.NOT_ALLOWED), "multicall");
        assertEq(uint8(unwrapType), uint8(ActionType.NOT_ALLOWED), "unwrap");
    }

    function test_GetActionTypeBySelector_ReaderWithoutRouterRefusesMulticall() external {
        ProdReader2 withoutRouter =
            _deployReader(address(dataStore), address(gmxReader), address(0), GMX_APPROVAL_ROUTER);
        ProdReader2 withoutApprovalRouter =
            _deployReader(address(dataStore), address(gmxReader), GMX_ROUTER, address(0));
        vm.mockCall(
            address(protector),
            abi.encodeCall(protector.reader_data, (IProtocolReaderV2(address(withoutRouter)), ETH_SLOT)),
            abi.encode(abi.encode(address(gmEth)))
        );
        vm.mockCall(
            address(protector),
            abi.encodeCall(protector.reader_data, (IProtocolReaderV2(address(withoutApprovalRouter)), ETH_SLOT)),
            abi.encode(abi.encode(address(gmEth)))
        );

        (ActionType noRouter,,) =
            withoutRouter.getActionTypeBySelector(protector, ETH_SLOT, IGmxExchangeRouter.multicall.selector);
        (ActionType noApprovalRouter,,) =
            withoutApprovalRouter.getActionTypeBySelector(protector, ETH_SLOT, IGmxExchangeRouter.multicall.selector);
        (ActionType cancelNoRouter,,) =
            withoutRouter.getActionTypeBySelector(protector, ETH_SLOT, IGmxExchangeRouter.cancelDeposit.selector);
        (ActionType cancelNoApprovalRouter,,) = withoutApprovalRouter.getActionTypeBySelector(
            protector, ETH_SLOT, IGmxExchangeRouter.cancelWithdrawal.selector
        );
        (ActionType unwrap,,) = withoutRouter.getActionTypeBySelector(protector, ETH_SLOT, IWeth.withdraw.selector);

        assertEq(uint8(noRouter), uint8(ActionType.NOT_ALLOWED), "no ExchangeRouter");
        assertEq(uint8(noApprovalRouter), uint8(ActionType.NOT_ALLOWED), "no GMX Router");
        assertEq(uint8(cancelNoRouter), uint8(ActionType.NOT_ALLOWED), "cancel without ExchangeRouter");
        assertEq(uint8(cancelNoApprovalRouter), uint8(ActionType.NOT_ALLOWED), "cancel without GMX Router");
        assertEq(uint8(unwrap), uint8(ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE), "unwrap does not need the router");
    }

    /// @dev 3000 USDC into ETH/USD at 1 USD per GM quotes 3000 GM; the WNT of sendWnt only pays the execution fee.
    function test_GetActionTypeByCalldata_DepositMulticallAllowed() external view {
        DepositUtils.CreateDepositParams memory params = _depositParams(address(gmEth), address(weth), address(usdc));
        params.minMarketTokens = 2970e18;
        bytes[] memory calls = new bytes[](3);
        calls[0] = _sendWntCall(DEPOSIT_VAULT);
        calls[1] = _sendTokensCall(address(usdc), DEPOSIT_VAULT, 3000e6);
        calls[2] = _createDepositCall(params);
        bytes memory data = abi.encodeCall(IGmxExchangeRouter.multicall, (calls));

        (ActionType actionType, address callee, address approvalReceiver) =
            reader.getActionTypeByCalldata(protector, ETH_SLOT, data);

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT), "deposit type");
        assertEq(callee, GMX_ROUTER, "callee is the ExchangeRouter");
        assertEq(approvalReceiver, GMX_APPROVAL_ROUTER, "approvals go to the GMX Router");
    }

    /// @dev 3000 GM of ETH/USD are 3000 USD, paid half in WETH (0.5) and half in USDC (1500) as the pool holds them.
    function test_GetActionTypeByCalldata_WithdrawalMulticallAllowed() external view {
        WithdrawalUtils.CreateWithdrawalParams memory params = _withdrawalParams(address(gmEth));
        params.minLongTokenAmount = 0.495e18;
        params.minShortTokenAmount = 1485e6;
        bytes[] memory calls = new bytes[](3);
        calls[0] = _sendWntCall(WITHDRAWAL_VAULT);
        calls[1] = _sendTokensCall(address(gmEth), WITHDRAWAL_VAULT, 3000e18);
        calls[2] = _createWithdrawalCall(params);
        bytes memory data = abi.encodeCall(IGmxExchangeRouter.multicall, (calls));

        (ActionType actionType, address callee, address approvalReceiver) =
            reader.getActionTypeByCalldata(protector, ETH_SLOT, data);

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT), "withdrawal type");
        assertEq(callee, GMX_ROUTER, "callee is the ExchangeRouter");
        assertEq(approvalReceiver, GMX_APPROVAL_ROUTER, "approvals go to the GMX Router");
    }

    /// @dev A withdrawal of nothing quotes nothing and passes; GMX itself refuses it (EmptyWithdrawalAmount). A
    ///      WETH-long deposit without WNT cannot pay its execution fee. A deposit of nothing at a zero fee cannot be
    ///      quoted: the GMX Reader splits the price impact by the deposit's USD value and divides by zero
    ///      (ReaderDepositUtils.getDepositAmountOut), and GMX refuses it too (EmptyDepositAmounts).
    function test_GetActionTypeByCalldata_CreateCallWithoutPreFund() external {
        DepositUtils.CreateDepositParams memory params = _depositParams(address(gmEth), address(weth), address(usdc));

        _assertAllowed(ETH_SLOT, _multicall(_createWithdrawalCall(_withdrawalParams(address(gmEth)))));
        _assertRefused(ETH_SLOT, _multicall(_createDepositCall(params)));

        params.executionFee = 0;
        bytes memory emptyDeposit = _multicall(_createDepositCall(params));
        vm.expectRevert(stdError.divisionError);
        reader.getActionTypeByCalldata(protector, ETH_SLOT, emptyDeposit);
    }

    /// @dev BTC/USD holds 300 000 USD of tokens less 60 000 USD of the BTC impact pool for 600 000 GM, 0.9 USD each:
    ///      1 WETH quotes 3000 / 0.9 GM, and 1 GM pays 0.45 USD in each of WETH and USDC.
    function test_GetActionTypeByCalldata_SyntheticAuxIndexMarketAllowed() external view {
        DepositUtils.CreateDepositParams memory deposit = _depositParams(address(gmBtc), address(weth), address(usdc));
        deposit.minMarketTokens = 3300e18;
        WithdrawalUtils.CreateWithdrawalParams memory withdrawal = _withdrawalParams(address(gmBtc));
        withdrawal.minLongTokenAmount = 1.485e14;
        withdrawal.minShortTokenAmount = 445_500;

        _assertAllowed(
            BTC_SLOT, _multicall(_sendTokensCall(address(weth), DEPOSIT_VAULT, 1e18), _createDepositCall(deposit))
        );
        _assertAllowed(
            BTC_SLOT,
            _multicall(_sendTokensCall(address(gmBtc), WITHDRAWAL_VAULT, 1e18), _createWithdrawalCall(withdrawal))
        );
    }

    /// @dev BREAKING_CHANGES 30.10: with empty swap paths GMX executes only the market's own long and short tokens.
    function test_GetActionTypeByCalldata_DepositOfTokenOtherThanMarketTokensRefused() external view {
        _assertRefused(
            ETH_SLOT,
            _multicall(
                _sendTokensCall(address(arb), DEPOSIT_VAULT, 1e18),
                _createDepositCall(_depositParams(address(gmEth), address(arb), address(usdc)))
            )
        );
        _assertRefused(
            ETH_SLOT,
            _multicall(
                _sendTokensCall(address(usdc), DEPOSIT_VAULT, 3000e6),
                _createDepositCall(_depositParams(address(gmEth), address(usdc), address(weth)))
            )
        );
        _assertRefused(
            ETH_SLOT,
            _multicall(
                _sendTokensCall(address(weth), DEPOSIT_VAULT, 1e18),
                _createDepositCall(_depositParams(address(gmEth), address(weth), address(weth)))
            )
        );
    }

    function test_GetActionTypeByCalldata_DepositNotPayingProtectorOrWithHooksRefused() external view {
        DepositUtils.CreateDepositParams[8] memory variants;
        for (uint256 i; i < variants.length; i++) {
            variants[i] = _depositParams(address(gmEth), address(weth), address(usdc));
        }
        variants[0].addresses.receiver = STRANGER;
        variants[1].addresses.callbackContract = STRANGER;
        variants[2].addresses.uiFeeReceiver = STRANGER;
        variants[3].addresses.longTokenSwapPath = _path(address(gmBtc));
        variants[4].addresses.shortTokenSwapPath = _path(address(gmBtc));
        variants[5].shouldUnwrapNativeToken = true;
        variants[6].dataList = new bytes32[](1);
        variants[7].addresses.market = address(gmBtc);

        for (uint256 i; i < variants.length; i++) {
            _assertRefused(ETH_SLOT, _multicall(_createDepositCall(variants[i])));
        }
    }

    function test_GetActionTypeByCalldata_WithdrawalNotPayingProtectorOrWithHooksRefused() external view {
        WithdrawalUtils.CreateWithdrawalParams[8] memory variants;
        for (uint256 i; i < variants.length; i++) {
            variants[i] = _withdrawalParams(address(gmEth));
        }
        variants[0].addresses.receiver = STRANGER;
        variants[1].addresses.callbackContract = STRANGER;
        variants[2].addresses.uiFeeReceiver = STRANGER;
        variants[3].addresses.longTokenSwapPath = _path(address(gmBtc));
        variants[4].addresses.shortTokenSwapPath = _path(address(gmBtc));
        variants[5].shouldUnwrapNativeToken = true;
        variants[6].dataList = new bytes32[](1);
        variants[7].addresses.market = address(gmBtc);

        for (uint256 i; i < variants.length; i++) {
            _assertRefused(ETH_SLOT, _multicall(_createWithdrawalCall(variants[i])));
        }
    }

    function test_GetActionTypeByCalldata_DepositOfUnpricedTokenRefused() external view {
        address[4] memory badTokens = [address(unpriced), address(gmEth), STRANGER, address(0)];
        for (uint256 i; i < badTokens.length; i++) {
            _assertRefused(
                ETH_SLOT, _multicall(_createDepositCall(_depositParams(address(gmEth), badTokens[i], address(usdc))))
            );
            _assertRefused(
                ETH_SLOT, _multicall(_createDepositCall(_depositParams(address(gmEth), address(weth), badTokens[i])))
            );
        }
    }

    /// @dev GMX swap-only markets have a zero index token. Such a market is refused at activation, so a zero index
    ///      is only seen if the reader's market answer changes later; address(0) is then neither a basket nor an aux
    ///      token and a request in the market is refused.
    function test_GetActionTypeByCalldata_MarketWithZeroIndexTokenRefused() external {
        gmxReader.setMarketProps(address(gmEth), Market.Props(address(gmEth), address(0), address(weth), address(usdc)));

        _assertRefused(
            ETH_SLOT, _multicall(_createDepositCall(_depositParams(address(gmEth), address(weth), address(usdc))))
        );
    }

    function test_GetActionTypeByCalldata_MarketWithUnpricedIndexRefused() external {
        _perform(_activate(readerIndex, FREE_SLOT, abi.encode(address(gmUnpriced))));

        _assertRefused(
            FREE_SLOT, _multicall(_createDepositCall(_depositParams(address(gmUnpriced), address(weth), address(usdc))))
        );
        _assertRefused(FREE_SLOT, _multicall(_createWithdrawalCall(_withdrawalParams(address(gmUnpriced)))));
    }

    function test_GetActionTypeByCalldata_MarketWithUnpricedLongOrShortTokenRefused() external {
        address market =
            address(_deployMarket("GM unpriced long", address(weth), address(unpriced), address(usdc), 0, 0, 0, 1e18));
        address otherMarket =
            address(_deployMarket("GM unpriced short", address(weth), address(weth), address(unpriced), 0, 0, 0, 1e18));
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activate(readerIndex, FREE_SLOT, abi.encode(market));
        actions[1] = _activate(readerIndex, FREE_SLOT + 1, abi.encode(otherMarket));
        _perform(actions);

        _assertRefused(FREE_SLOT, _multicall(_createDepositCall(_depositParams(market, address(weth), address(usdc)))));
        _assertRefused(
            FREE_SLOT + 1, _multicall(_createDepositCall(_depositParams(otherMarket, address(weth), address(usdc))))
        );
    }

    function test_GetActionTypeByCalldata_PreFundToWrongVaultRefused() external view {
        bytes memory createDeposit = _createDepositCall(_depositParams(address(gmEth), address(weth), address(usdc)));
        bytes memory createWithdrawal = _createWithdrawalCall(_withdrawalParams(address(gmEth)));

        _assertRefused(ETH_SLOT, _multicall(_sendWntCall(WITHDRAWAL_VAULT), createDeposit));
        _assertRefused(ETH_SLOT, _multicall(_sendWntCall(STRANGER), createDeposit));
        _assertRefused(ETH_SLOT, _multicall(_sendTokensCall(address(usdc), WITHDRAWAL_VAULT, 1e6), createDeposit));
        _assertRefused(ETH_SLOT, _multicall(_sendTokensCall(address(usdc), STRANGER, 1e6), createDeposit));
        _assertRefused(ETH_SLOT, _multicall(_sendWntCall(DEPOSIT_VAULT), createWithdrawal));
        _assertRefused(ETH_SLOT, _multicall(_sendTokensCall(address(gmEth), DEPOSIT_VAULT, 1e18), createWithdrawal));
        _assertRefused(ETH_SLOT, _multicall(_sendTokensCall(address(gmEth), STRANGER, 1e18), createWithdrawal));
    }

    function test_GetActionTypeByCalldata_WithdrawalPreFundOfOtherTokenRefused() external view {
        bytes memory createWithdrawal = _createWithdrawalCall(_withdrawalParams(address(gmEth)));

        _assertRefused(ETH_SLOT, _multicall(_sendTokensCall(address(usdc), WITHDRAWAL_VAULT, 1e6), createWithdrawal));
        _assertRefused(ETH_SLOT, _multicall(_sendTokensCall(address(gmBtc), WITHDRAWAL_VAULT, 1e18), createWithdrawal));
    }

    function test_GetActionTypeByCalldata_DepositPreFundOfUnpricedTokenRefused() external view {
        bytes memory createDeposit = _createDepositCall(_depositParams(address(gmEth), address(weth), address(usdc)));

        _assertRefused(ETH_SLOT, _multicall(_sendTokensCall(address(unpriced), DEPOSIT_VAULT, 1e18), createDeposit));
        _assertRefused(ETH_SLOT, _multicall(_sendTokensCall(address(gmEth), DEPOSIT_VAULT, 1e18), createDeposit));
    }

    /// @dev R-GMX-2 (M9): a pre-funded token the deposit does not record stays in the vault for the next depositor to
    ///      take. The same request without it passes.
    function test_GetActionTypeByCalldata_DepositPreFundOfTokenOutsideRequestRefused() external view {
        DepositUtils.CreateDepositParams memory params = _depositParams(address(gmEth), address(weth), address(usdc));
        params.minMarketTokens = 2970e18;
        bytes memory createDeposit = _createDepositCall(params);
        bytes memory sendUsdc = _sendTokensCall(address(usdc), DEPOSIT_VAULT, 3000e6);

        _assertAllowed(ETH_SLOT, _multicall(_sendWntCall(DEPOSIT_VAULT), sendUsdc, createDeposit));
        _assertRefused(
            ETH_SLOT, _multicall(sendUsdc, _sendTokensCall(address(steth), DEPOSIT_VAULT, 1e18), createDeposit)
        );
        _assertRefused(
            ETH_SLOT, _multicall(sendUsdc, _sendTokensCall(address(arb), DEPOSIT_VAULT, 1e18), createDeposit)
        );
    }

    function test_GetActionTypeByCalldata_MalformedPreFundCallRefused() external view {
        bytes memory createDeposit = _createDepositCall(_depositParams(address(gmEth), address(weth), address(usdc)));

        _assertRefused(ETH_SLOT, _multicall(bytes.concat(_sendWntCall(DEPOSIT_VAULT), bytes1(0)), createDeposit));
        _assertRefused(
            ETH_SLOT,
            _multicall(abi.encodeWithSelector(IGmxExchangeRouter.sendWnt.selector, DEPOSIT_VAULT), createDeposit)
        );
        _assertRefused(
            ETH_SLOT,
            _multicall(bytes.concat(_sendTokensCall(address(usdc), DEPOSIT_VAULT, 1e6), bytes1(0)), createDeposit)
        );
        _assertRefused(ETH_SLOT, _multicall(hex"7d39aa", createDeposit));
        _assertRefused(
            ETH_SLOT,
            _multicall(abi.encodeCall(IGmxExchangeRouter.sendNativeToken, (DEPOSIT_VAULT, 1e18)), createDeposit)
        );
    }

    function test_GetActionTypeByCalldata_CancelOfOwnRequestInSlotMarketAllowed() external {
        _addDeposit(keccak256("deposit"), address(gmEth), address(weth), address(usdc), 1e18, 3000e6);
        _addWithdrawal(keccak256("withdrawal"), address(gmEth), 3000e18);

        (ActionType depositType, address depositCallee, address depositApproval) = reader.getActionTypeByCalldata(
            protector, ETH_SLOT, abi.encodeCall(IGmxExchangeRouter.cancelDeposit, (keccak256("deposit")))
        );
        bytes memory cancelWithdrawal = abi.encodeCall(IGmxExchangeRouter.cancelWithdrawal, (keccak256("withdrawal")));
        (ActionType withdrawalType, address withdrawalCallee, address withdrawalApproval) =
            reader.getActionTypeByCalldata(protector, ETH_SLOT, cancelWithdrawal);

        assertEq(uint8(depositType), uint8(ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE), "cancelDeposit type");
        assertEq(uint8(withdrawalType), uint8(ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE), "cancelWithdrawal type");
        assertEq(depositCallee, GMX_ROUTER, "cancelDeposit callee");
        assertEq(withdrawalCallee, GMX_ROUTER, "cancelWithdrawal callee");
        assertEq(depositApproval, address(0), "cancelDeposit approves nothing");
        assertEq(withdrawalApproval, address(0), "cancelWithdrawal approves nothing");
    }

    function test_GetActionTypeByCalldata_CancelOfRequestNotOfProtectorOrSlotMarketRefused() external {
        _addDeposit(keccak256("btc deposit"), address(gmBtc), address(weth), address(usdc), 1e18, 0);
        _addWithdrawal(keccak256("btc withdrawal"), address(gmBtc), 3000e18);
        gmxReader.setDeposit(
            keccak256("stranger deposit"),
            MockGmxReader.PendingDeposit(STRANGER, address(gmEth), address(weth), address(usdc), 1e18, 0)
        );
        gmxReader.setWithdrawal(
            keccak256("stranger withdrawal"), MockGmxReader.PendingWithdrawal(STRANGER, address(gmEth), 3000e18)
        );

        _assertRefused(ETH_SLOT, abi.encodeCall(IGmxExchangeRouter.cancelDeposit, (keccak256("btc deposit"))));
        _assertRefused(ETH_SLOT, abi.encodeCall(IGmxExchangeRouter.cancelWithdrawal, (keccak256("btc withdrawal"))));
        _assertRefused(ETH_SLOT, abi.encodeCall(IGmxExchangeRouter.cancelDeposit, (keccak256("stranger deposit"))));
        _assertRefused(
            ETH_SLOT, abi.encodeCall(IGmxExchangeRouter.cancelWithdrawal, (keccak256("stranger withdrawal")))
        );
        _assertRefused(ETH_SLOT, abi.encodeCall(IGmxExchangeRouter.cancelDeposit, (keccak256("unknown"))));
    }

    function test_GetActionTypeByCalldata_CancelOfOtherKindOrMalformedRefused() external {
        bytes32 depositKey = keccak256("deposit");
        bytes32 withdrawalKey = keccak256("withdrawal");
        _addDeposit(depositKey, address(gmEth), address(weth), address(usdc), 1e18, 0);
        _addWithdrawal(withdrawalKey, address(gmEth), 3000e18);
        bytes memory cancelDeposit = abi.encodeCall(IGmxExchangeRouter.cancelDeposit, (depositKey));

        _assertRefused(ETH_SLOT, abi.encodeCall(IGmxExchangeRouter.cancelDeposit, (withdrawalKey)));
        _assertRefused(ETH_SLOT, abi.encodeCall(IGmxExchangeRouter.cancelWithdrawal, (depositKey)));
        _assertRefused(ETH_SLOT, bytes.concat(cancelDeposit, bytes1(0)));
        _assertRefused(ETH_SLOT, abi.encodePacked(IGmxExchangeRouter.cancelDeposit.selector, bytes31(depositKey)));
        _assertRefused(ETH_SLOT, _multicall(cancelDeposit));
        _assertRefused(
            ETH_SLOT,
            _multicall(cancelDeposit, _createDepositCall(_depositParams(address(gmEth), address(weth), address(usdc))))
        );
    }

    function test_GetActionTypeByCalldata_CancelInSlotWithoutMarketOrReaderWithoutRouterRefused() external {
        bytes32 key = keccak256("deposit");
        _addDeposit(key, address(gmEth), address(weth), address(usdc), 1e18, 0);
        bytes memory cancelDeposit = abi.encodeCall(IGmxExchangeRouter.cancelDeposit, (key));
        _perform(_activate(readerIndex, FREE_SLOT, hex"00"));
        ProdReader2 withoutApprovalRouter =
            _deployReader(address(dataStore), address(gmxReader), GMX_ROUTER, address(0));

        _assertRefused(FREE_SLOT, cancelDeposit);
        (ActionType noApprovalRouter,,) =
            withoutApprovalRouter.getActionTypeByCalldata(protector, ETH_SLOT, cancelDeposit);
        assertEq(uint8(noApprovalRouter), uint8(ActionType.NOT_ALLOWED), "no GMX Router");
    }

    function test_GetActionTypeByCalldata_NotMulticallOrEmptyMulticallRefused() external view {
        bytes memory createDeposit = _createDepositCall(_depositParams(address(gmEth), address(weth), address(usdc)));

        _assertRefused(ETH_SLOT, createDeposit);
        _assertRefused(ETH_SLOT, hex"ac9650");
        _assertRefused(ETH_SLOT, _multicall(_sendWntCall(DEPOSIT_VAULT)));
        _assertRefused(ETH_SLOT, abi.encodeCall(IGmxExchangeRouter.multicall, (new bytes[](0))));
        _assertRefused(ETH_SLOT, _multicall(hex"c82aa4"));
        _assertRefused(ETH_SLOT, _multicall(createDeposit, hex""));
    }

    function test_GetActionTypeByCalldata_SlotWithoutMarketRefused() external {
        DepositUtils.CreateDepositParams memory params = _depositParams(address(gmEth), address(weth), address(usdc));
        bytes memory data = _multicall(_createDepositCall(params));
        _perform(_activate(readerIndex, FREE_SLOT, hex"00"));

        _assertRefused(FREE_SLOT, data);

        vm.mockCall(
            address(protector),
            abi.encodeCall(protector.reader_data, (IProtocolReaderV2(address(reader)), ETH_SLOT)),
            abi.encode(abi.encode(address(0)))
        );
        _assertRefused(ETH_SLOT, data);
    }

    function test_GetActionTypeByCalldata_ReaderWithoutRouterRefuses() external {
        DepositUtils.CreateDepositParams memory params = _depositParams(address(gmEth), address(weth), address(usdc));
        bytes memory data = _multicall(_createDepositCall(params));
        ProdReader2 withoutRouter =
            _deployReader(address(dataStore), address(gmxReader), address(0), GMX_APPROVAL_ROUTER);
        ProdReader2 withoutApprovalRouter =
            _deployReader(address(dataStore), address(gmxReader), GMX_ROUTER, address(0));

        (ActionType noRouter, address callee,) = withoutRouter.getActionTypeByCalldata(protector, ETH_SLOT, data);
        (ActionType noApprovalRouter,,) = withoutApprovalRouter.getActionTypeByCalldata(protector, ETH_SLOT, data);

        assertEq(uint8(noRouter), uint8(ActionType.NOT_ALLOWED), "no ExchangeRouter");
        assertEq(callee, address(0), "no callee");
        assertEq(uint8(noApprovalRouter), uint8(ActionType.NOT_ALLOWED), "no GMX Router");
    }

    function test_GetActionTypeByCalldata_OutsideArbitrumOnlyCreateCallPasses() external {
        vm.chainId(1);
        bytes memory createDeposit = _createDepositCall(_depositParams(address(gmEth), address(weth), address(usdc)));
        bytes memory createWithdrawal = _createWithdrawalCall(_withdrawalParams(address(gmEth)));

        _assertAllowed(ETH_SLOT, _multicall(createWithdrawal));
        _assertRefused(ETH_SLOT, _multicall(_sendWntCall(DEPOSIT_VAULT), createDeposit));
        _assertRefused(ETH_SLOT, _multicall(_sendTokensCall(address(usdc), DEPOSIT_VAULT, 1e6), createDeposit));
        _assertRefused(ETH_SLOT, _multicall(_sendTokensCall(address(gmEth), WITHDRAWAL_VAULT, 1e18), createWithdrawal));
    }

    /// @dev BREAKING_CHANGES 30.10: minMarketTokens may be at most ACTION_BALANCE_DELTA_LIMIT (1%) below the GMX
    ///      quote. 3000 USDC quote 3000 GM: 2970 GM passes, a wei less does not.
    function test_GetActionTypeByCalldata_DepositMinOutputAtDeltaLimit() external view {
        DepositUtils.CreateDepositParams memory params = _depositParams(address(gmEth), address(weth), address(usdc));
        bytes memory sendUsdc = _sendTokensCall(address(usdc), DEPOSIT_VAULT, 3000e6);
        params.minMarketTokens = 2970e18;
        bytes memory atLimit = _multicall(_sendWntCall(DEPOSIT_VAULT), sendUsdc, _createDepositCall(params));
        params.minMarketTokens = 2970e18 - 1;
        bytes memory belowLimit = _multicall(_sendWntCall(DEPOSIT_VAULT), sendUsdc, _createDepositCall(params));
        params.minMarketTokens = 0;
        bytes memory zero = _multicall(_sendWntCall(DEPOSIT_VAULT), sendUsdc, _createDepositCall(params));

        _assertAllowed(ETH_SLOT, atLimit);
        _assertRefused(ETH_SLOT, belowLimit);
        _assertRefused(ETH_SLOT, zero);
    }

    /// @dev The quote is the keeper's: deposit pricing type with the 0.1% deposit fee and a -1% price impact, not the
    ///      0.5% swap fee. 3000 USDC: 2997 after the fee, 2967 after 30 USD of impact; the floor is 2937.33 GM.
    function test_GetActionTypeByCalldata_DepositMinOutputQuotedWithDepositFeeAndImpact() external {
        _setFeeFactors(address(gmEth), 1e27, 0);
        dataStore.setUint(keccak256(abi.encode(keccak256(abi.encode("SWAP_FEE_FACTOR")), address(gmEth), false)), 5e27);
        gmxReader.setDepositImpactFactor(address(gmEth), -1e28);
        DepositUtils.CreateDepositParams memory params = _depositParams(address(gmEth), address(weth), address(usdc));
        bytes memory sendUsdc = _sendTokensCall(address(usdc), DEPOSIT_VAULT, 3000e6);
        params.minMarketTokens = 2937.33e18;
        bytes memory atLimit = _multicall(_sendWntCall(DEPOSIT_VAULT), sendUsdc, _createDepositCall(params));
        params.minMarketTokens = 2937.33e18 - 1;
        bytes memory belowLimit = _multicall(_sendWntCall(DEPOSIT_VAULT), sendUsdc, _createDepositCall(params));

        _assertAllowed(ETH_SLOT, atLimit);
        _assertRefused(ETH_SLOT, belowLimit);
    }

    /// @dev Every sendTokens of a request token counts: two sends of 1500 USDC quote 3000 GM.
    function test_GetActionTypeByCalldata_DepositMinOutputCountsEverySend() external view {
        DepositUtils.CreateDepositParams memory params = _depositParams(address(gmEth), address(weth), address(usdc));
        params.executionFee = 0;
        bytes memory sendHalf = _sendTokensCall(address(usdc), DEPOSIT_VAULT, 1500e6);
        params.minMarketTokens = 2970e18;
        bytes memory atLimit = _multicall(sendHalf, sendHalf, _createDepositCall(params));
        params.minMarketTokens = 2970e18 - 1;
        bytes memory belowLimit = _multicall(sendHalf, sendHalf, _createDepositCall(params));

        _assertAllowed(ETH_SLOT, atLimit);
        _assertRefused(ETH_SLOT, belowLimit);
    }

    /// @dev WETH is the long token of ETH/USD: GMX adds the WNT of sendWnt and the WETH of sendTokens to the long
    ///      amount and takes the execution fee from it (DepositUtils.createDeposit). 0.6 + 0.401 WETH less 0.001 is
    ///      1 WETH, 3000 GM.
    function test_GetActionTypeByCalldata_DepositWntAddedToWethLongLessExecutionFee() external view {
        DepositUtils.CreateDepositParams memory params = _depositParams(address(gmEth), address(weth), address(usdc));
        bytes memory sendWnt = _sendWntCall(DEPOSIT_VAULT, 0.401 ether);
        bytes memory sendWeth = _sendTokensCall(address(weth), DEPOSIT_VAULT, 0.6e18);
        params.minMarketTokens = 2970e18;
        bytes memory atLimit = _multicall(sendWnt, sendWeth, _createDepositCall(params));
        params.minMarketTokens = 2970e18 - 1;
        bytes memory belowLimit = _multicall(sendWnt, sendWeth, _createDepositCall(params));

        _assertAllowed(ETH_SLOT, atLimit);
        _assertRefused(ETH_SLOT, belowLimit);
    }

    /// @dev WNT below the execution fee of a WETH-long deposit: GMX's own subtraction underflows, nothing to quote.
    function test_GetActionTypeByCalldata_DepositWethLongBelowExecutionFeeRefused() external view {
        bytes memory createDeposit = _createDepositCall(_depositParams(address(gmEth), address(weth), address(usdc)));

        _assertRefused(
            ETH_SLOT,
            _multicall(
                _sendWntCall(DEPOSIT_VAULT, 0.0009 ether),
                _sendTokensCall(address(usdc), DEPOSIT_VAULT, 3000e6),
                createDeposit
            )
        );
    }

    /// @dev WETH as the short token: stETH/WETH market of 100 stETH at 1.2 ETH and 120 WETH for 720 000 GM, 1 USD each;
    ///      1.001 WNT less the 0.001 fee is 1 WETH, 3000 GM. Below the fee nothing is quoted.
    function test_GetActionTypeByCalldata_DepositWntAddedToWethShortLessExecutionFee() external {
        MockToken gmStethWeth = _deployMarket(
            "GM stETH/USD [stETH-WETH]", address(steth), address(steth), address(weth), 100e18, 120e18, 0, 720_000e18
        );
        _perform(_activate(readerIndex, FREE_SLOT, abi.encode(address(gmStethWeth))));
        DepositUtils.CreateDepositParams memory params =
            _depositParams(address(gmStethWeth), address(steth), address(weth));
        params.minMarketTokens = 2970e18;
        bytes memory atLimit = _multicall(_sendWntCall(DEPOSIT_VAULT, 1.001 ether), _createDepositCall(params));
        params.minMarketTokens = 2970e18 - 1;
        bytes memory belowLimit = _multicall(_sendWntCall(DEPOSIT_VAULT, 1.001 ether), _createDepositCall(params));
        bytes memory belowFee = _multicall(
            _sendWntCall(DEPOSIT_VAULT, 0.0009 ether),
            _sendTokensCall(address(steth), DEPOSIT_VAULT, 1e18),
            _createDepositCall(params)
        );

        _assertAllowed(FREE_SLOT, atLimit);
        _assertRefused(FREE_SLOT, belowLimit);
        _assertRefused(FREE_SLOT, belowFee);
    }

    /// @dev In a market without WETH the WNT only pays the execution fee (GMX makes all of it the fee): 1 WNT next
    ///      to 3000 USDC quotes 3000 GM, not 6000.
    function test_GetActionTypeByCalldata_DepositWntNotCountedWithoutWethLeg() external {
        _perform(_activate(readerIndex, FREE_SLOT, abi.encode(address(gmSteth))));
        DepositUtils.CreateDepositParams memory p = _depositParams(address(gmSteth), address(steth), address(usdc));
        bytes memory sendWnt = _sendWntCall(DEPOSIT_VAULT, 1 ether);
        bytes memory sendUsdc = _sendTokensCall(address(usdc), DEPOSIT_VAULT, 3000e6);
        p.minMarketTokens = 2970e18;
        bytes memory atLimit = _multicall(sendWnt, sendUsdc, _createDepositCall(p));
        p.minMarketTokens = 2970e18 - 1;
        bytes memory belowLimit = _multicall(sendWnt, sendUsdc, _createDepositCall(p));

        _assertAllowed(FREE_SLOT, atLimit);
        _assertRefused(FREE_SLOT, belowLimit);
    }

    /// @dev Single-token ETH/USD [WETH-WETH]: GMX records all WETH as the long amount (the short records nothing
    ///      after it), the fee taken from it; 0.999 + 0.002 - 0.001 WETH is 1 WETH, 3000 GM.
    function test_GetActionTypeByCalldata_DepositIntoSingleTokenMarket() external {
        MockToken gmEthEth = _deployMarket(
            "GM ETH/USD [WETH-WETH]", address(weth), address(weth), address(weth), 100e18, 100e18, 0, 600_000e18
        );
        _perform(_activate(readerIndex, FREE_SLOT, abi.encode(address(gmEthEth))));
        DepositUtils.CreateDepositParams memory p = _depositParams(address(gmEthEth), address(weth), address(weth));
        bytes memory sendWnt = _sendWntCall(DEPOSIT_VAULT, 0.002 ether);
        bytes memory sendWeth = _sendTokensCall(address(weth), DEPOSIT_VAULT, 0.999e18);
        p.minMarketTokens = 2970e18;
        bytes memory atLimit = _multicall(sendWnt, sendWeth, _createDepositCall(p));
        p.minMarketTokens = 2970e18 - 1;
        bytes memory belowLimit = _multicall(sendWnt, sendWeth, _createDepositCall(p));

        _assertAllowed(FREE_SLOT, atLimit);
        _assertRefused(FREE_SLOT, belowLimit);
    }

    /// @dev Each minimum of a withdrawal is checked on its own, against the keeper's quote with the 0.1% withdrawal
    ///      fee (not the 0.5% swap fee): 3000 GM pay 0.4995 WETH and 1498.5 USDC, floors 0.494505 WETH and
    ///      1483.515 USDC.
    function test_GetActionTypeByCalldata_WithdrawalMinOutputsAtDeltaLimit() external {
        _setFeeFactors(address(gmEth), 0, 1e27);
        dataStore.setUint(keccak256(abi.encode(keccak256(abi.encode("SWAP_FEE_FACTOR")), address(gmEth), false)), 5e27);
        bytes memory sendGm = _sendTokensCall(address(gmEth), WITHDRAWAL_VAULT, 3000e18);
        WithdrawalUtils.CreateWithdrawalParams memory params = _withdrawalParams(address(gmEth));
        params.minLongTokenAmount = 0.494505e18;
        params.minShortTokenAmount = 1483.515e6;
        bytes memory atLimit = _multicall(sendGm, _createWithdrawalCall(params));
        params.minLongTokenAmount = 0.494505e18 - 1;
        bytes memory longBelow = _multicall(sendGm, _createWithdrawalCall(params));
        params.minLongTokenAmount = 0.494505e18;
        params.minShortTokenAmount = 1483.515e6 - 1;
        bytes memory shortBelow = _multicall(sendGm, _createWithdrawalCall(params));

        _assertAllowed(ETH_SLOT, atLimit);
        _assertRefused(ETH_SLOT, longBelow);
        _assertRefused(ETH_SLOT, shortBelow);
    }

    /// @dev BREAKING_CHANGES 30.10 (V22-PG-3): a new request is refused while the Protector has a pending deposit or
    ///      withdrawal in the same market, so a large entry cannot be split into parts each quoted on an unmoved
    ///      pool; a request in another market does not block, and a cancel still passes.
    function test_GetActionTypeByCalldata_PendingRequestInMarketBlocksNewOne() external {
        DepositUtils.CreateDepositParams memory deposit = _depositParams(address(gmEth), address(weth), address(usdc));
        deposit.minMarketTokens = 2970e18;
        bytes memory newDeposit = _multicall(
            _sendWntCall(DEPOSIT_VAULT),
            _sendTokensCall(address(usdc), DEPOSIT_VAULT, 3000e6),
            _createDepositCall(deposit)
        );
        bytes memory newWithdrawal = _multicall(_createWithdrawalCall(_withdrawalParams(address(gmEth))));
        _addDeposit(keccak256("btc deposit"), address(gmBtc), address(weth), address(usdc), 1e18, 0);
        _addWithdrawal(keccak256("btc withdrawal"), address(gmBtc), 3000e18);
        _assertAllowed(ETH_SLOT, newDeposit);

        _addDeposit(keccak256("eth deposit"), address(gmEth), address(weth), address(usdc), 0, 3000e6);

        _assertRefused(ETH_SLOT, newDeposit);
        _assertRefused(ETH_SLOT, newWithdrawal);
        (ActionType cancelType,,) = reader.getActionTypeByCalldata(
            protector, ETH_SLOT, abi.encodeCall(IGmxExchangeRouter.cancelDeposit, (keccak256("eth deposit")))
        );
        assertEq(uint8(cancelType), uint8(ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE), "cancel still allowed");
    }

    function test_GetActionTypeByCalldata_PendingWithdrawalInMarketBlocksNewOne() external {
        bytes memory newWithdrawal = _multicall(_createWithdrawalCall(_withdrawalParams(address(gmEth))));
        _assertAllowed(ETH_SLOT, newWithdrawal);

        _addWithdrawal(keccak256("eth withdrawal"), address(gmEth), 3000e18);

        _assertRefused(ETH_SLOT, newWithdrawal);
    }

    function test_CheckReaderData_KnownMarketAccepted() external {
        _perform(_activate(readerIndex, FREE_SLOT, abi.encode(address(gmSteth))));

        assertEq(protector.reader_data(reader, FREE_SLOT), abi.encode(address(gmSteth)), "market stored");
        assertTrue(uint256(_flags()) & (1 << FREE_SLOT) != 0, "slot active");
        assertTrue(reader.checkReaderData(protector, ETH_SLOT, abi.encode(address(gmEth))), "own slot rewritable");
    }

    function test_CheckReaderData_MarketOfAnotherSlotRefused() external {
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(address(gmEth))), "duplicate of slot 225");
        assertFalse(
            reader.checkReaderData(protector, GMX_LAST_SLOT, abi.encode(address(gmBtc))), "duplicate of slot 226"
        );

        vm.expectRevert(bytes("E_43"));
        _perform(_activate(readerIndex, FREE_SLOT, abi.encode(address(gmEth))));
    }

    function test_CheckReaderData_MalformedPayloadRefused() external view {
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encodePacked(address(gmSteth))), "20 bytes");
        assertFalse(
            reader.checkReaderData(protector, FREE_SLOT, bytes.concat(abi.encode(address(gmSteth)), bytes1(0))),
            "33 bytes"
        );
        assertFalse(
            reader.checkReaderData(protector, FREE_SLOT, abi.encode(address(gmSteth), address(gmBig))), "two markets"
        );
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(address(0))), "zero market");
    }

    function test_CheckReaderData_UnknownOrBrokenMarketRefused() external {
        address reverting = makeAddr("reverting market");
        gmxReader.setRevertingMarket(reverting);
        address[4] memory brokenMarkets =
            [makeAddr("no gm"), makeAddr("no index"), makeAddr("no long"), makeAddr("no short")];
        gmxReader.setMarketProps(
            brokenMarkets[0], Market.Props(address(0), address(weth), address(weth), address(usdc))
        );
        gmxReader.setMarketProps(
            brokenMarkets[1], Market.Props(brokenMarkets[1], address(0), address(weth), address(usdc))
        );
        gmxReader.setMarketProps(
            brokenMarkets[2], Market.Props(brokenMarkets[2], address(weth), address(0), address(usdc))
        );
        gmxReader.setMarketProps(
            brokenMarkets[3], Market.Props(brokenMarkets[3], address(weth), address(weth), address(0))
        );

        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(makeAddr("unknown"))), "unknown market");
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(reverting)), "reverting market store");
        for (uint256 i; i < brokenMarkets.length; i++) {
            assertFalse(
                reader.checkReaderData(protector, FREE_SLOT, abi.encode(brokenMarkets[i])), "market with a zero token"
            );
        }
    }

    function test_CheckReaderData_ReaderWithoutGmxRefuses() external {
        ProdReader2 withoutDataStore = _deployReader(address(0), address(gmxReader), GMX_ROUTER, GMX_APPROVAL_ROUTER);
        ProdReader2 withoutGmxReader = _deployReader(address(dataStore), address(0), GMX_ROUTER, GMX_APPROVAL_ROUTER);

        assertFalse(withoutDataStore.checkReaderData(protector, ETH_SLOT, abi.encode(address(gmEth))), "no DataStore");
        assertFalse(withoutGmxReader.checkReaderData(protector, ETH_SLOT, abi.encode(address(gmEth))), "no GMX Reader");
    }

    function test_PerformMultipleActions_AllSixteenGmxSlotsActive() external {
        ProtocolAction[] memory actions = new ProtocolAction[](14);
        for (uint8 i; i < actions.length; i++) {
            MockToken gm =
                _deployMarket("GM", address(weth), address(weth), address(usdc), 100e18, 300_000e6, 0, 600_000e18);
            _giveGm(gm, 3000e18);
            actions[i] = _activate(readerIndex, BTC_SLOT + 1 + i, abi.encode(address(gm)));
        }
        _giveGm(gmEth, 3000e18);
        _giveGm(gmBtc, 3000e18);
        _perform(actions);

        for (uint8 slot = GMX_FIRST_SLOT; slot <= GMX_LAST_SLOT; slot++) {
            assertTrue(uint256(_flags()) & (1 << slot) != 0, "GMX slot active");
            assertEq(protector.reader_data(reader, slot).length, 32, "GMX slot holds a market");
        }
        assertEq(_reported(address(weth)), 15.9e18, "every slot's GM counted: 15 x 1 WETH and 0.9 WETH of BTC/USD");
    }

    /// @dev PLANNED-B (M16, decision 89): a request the keeper never executed must be cancellable by the Protector in
    ///      a regular batch, so that the funds the GMX vault holds for it come back. The pending deposit is valued
    ///      below its amounts (0.07% deposit fee), so the cancel raises NAV.
    function test_PerformMultipleActions_CancelOfOwnPendingDepositAllowed() external {
        _etchCancelRouter();
        _setFeeFactors(address(gmEth), 7e26, 0);
        bytes32 key = keccak256("stuck deposit");
        _addDeposit(key, address(gmEth), address(weth), address(usdc), 1e18, 3000e6);
        weth.mint(GMX_ROUTER, 1e18);
        usdc.mint(GMX_ROUTER, 3000e6);
        int256 navBefore = protector.getMainTokenTotalBalance();

        _perform(_gmxAction(ETH_SLOT, abi.encodeCall(IGmxExchangeRouter.cancelDeposit, (key))));

        assertEq(weth.balanceOf(address(protector)), 1e18, "WETH back on the Protector");
        assertEq(usdc.balanceOf(address(protector)), 3000e6, "USDC back on the Protector");
        assertEq(navBefore, 1.9986e18, "1 WETH and 3000 USDC pending, each less the 0.07% fee");
        assertEq(protector.getMainTokenTotalBalance(), 2e18, "1 WETH and 3000 USDC at 3000 USD");
    }

    /// @dev PLANNED-B (M16, decision 89): as for a deposit, the GM a stuck withdrawal locks must come back.
    function test_PerformMultipleActions_CancelOfOwnPendingWithdrawalAllowed() external {
        _etchCancelRouter();
        bytes32 key = keccak256("stuck withdrawal");
        _addWithdrawal(key, address(gmEth), 3000e18);
        vm.prank(LP_HOLDER);
        gmEth.transfer(GMX_ROUTER, 3000e18);
        int256 navBefore = protector.getMainTokenTotalBalance();

        _perform(_gmxAction(ETH_SLOT, abi.encodeCall(IGmxExchangeRouter.cancelWithdrawal, (key))));

        assertEq(gmEth.balanceOf(address(protector)), 3000e18, "GM back on the Protector");
        assertEq(navBefore, 1e18, "pending withdrawal of 3000 GM at 1 USD");
        assertEq(protector.getMainTokenTotalBalance(), navBefore, "the same GM held");
    }

    /// @dev The cancel passes in an emergency batch too, and the funds come back.
    function test_PerformMultipleActions_CancelOfOwnPendingDepositInEmergencyBatch() external {
        _etchCancelRouter();
        bytes32 key = keccak256("stuck deposit");
        _addDeposit(key, address(gmEth), address(weth), address(usdc), 1e18, 3000e6);
        weth.mint(GMX_ROUTER, 1e18);
        usdc.mint(GMX_ROUTER, 3000e6);
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _gmxAction(ETH_SLOT, abi.encodeCall(IGmxExchangeRouter.cancelDeposit, (key)));

        _performEmergency(actions);

        assertEq(weth.balanceOf(address(protector)), 1e18, "WETH back on the Protector");
        assertEq(usdc.balanceOf(address(protector)), 3000e6, "USDC back on the Protector");
    }

    /// @dev Accepted V22-PG-2 (decision 99): the minimum output check prices every market token in an emergency
    ///      batch too, so a stale feed of a token the Protector does not hold refuses the emergency GM withdrawal;
    ///      the GM leaves through maintenanceReaderProd instead.
    function test_PerformMultipleActions_EmergencyWithdrawalNeedsLivePricesOfMarketTokens() external {
        _giveGm(gmEth, 3000e18);
        WithdrawalUtils.CreateWithdrawalParams memory params = _withdrawalParams(address(gmEth));
        params.executionFee = 0;
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _gmxAction(
            ETH_SLOT,
            _multicall(_sendTokensCall(address(gmEth), WITHDRAWAL_VAULT, 3000e18), _createWithdrawalCall(params))
        );
        vm.warp(block.timestamp + 365 days);
        uint256 heartbeat = uint256(type(uint16).max) * 60;
        vm.mockCall(
            address(usdcFeed),
            abi.encodeCall(IChainlinkAggregator.latestRoundData, ()),
            abi.encode(uint80(1), int256(1e8), block.timestamp - heartbeat, block.timestamp - heartbeat, uint80(1))
        );

        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY,
            protector,
            keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions))
        );

        vm.expectRevert(bytes("GMX: stale price"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);
    }

    /// @dev The floor follows the Protector's ACTION_BALANCE_DELTA_LIMIT, not a fixed 1%: at 5% 3000 USDC may set
    ///      2850 GM, a wei less is refused.
    function test_GetActionTypeByCalldata_DepositMinOutputFollowsProtectorDeltaLimit() external {
        vm.mockCall(address(protector), abi.encodeCall(protector.ACTION_BALANCE_DELTA_LIMIT, ()), abi.encode(5e16));
        DepositUtils.CreateDepositParams memory params = _depositParams(address(gmEth), address(weth), address(usdc));
        bytes memory sendUsdc = _sendTokensCall(address(usdc), DEPOSIT_VAULT, 3000e6);
        params.minMarketTokens = 2850e18;
        bytes memory atLimit = _multicall(_sendWntCall(DEPOSIT_VAULT), sendUsdc, _createDepositCall(params));
        params.minMarketTokens = 2850e18 - 1;
        bytes memory belowLimit = _multicall(_sendWntCall(DEPOSIT_VAULT), sendUsdc, _createDepositCall(params));

        _assertAllowed(ETH_SLOT, atLimit);
        _assertRefused(ETH_SLOT, belowLimit);
    }

    function test_PerformMultipleActions_CancelOfRequestOfOtherMarketRefused() external {
        _etchCancelRouter();
        bytes32 key = keccak256("btc deposit");
        _addDeposit(key, address(gmBtc), address(weth), address(usdc), 1e18, 0);
        weth.mint(GMX_ROUTER, 1e18);

        vm.expectRevert(bytes("E_41"));
        _perform(_gmxAction(ETH_SLOT, abi.encodeCall(IGmxExchangeRouter.cancelDeposit, (key))));
    }

    function _path(address market) internal pure returns (address[] memory path) {
        path = new address[](1);
        path[0] = market;
    }

    function _assertAllowed(uint8 slot, bytes memory data) internal view {
        (ActionType actionType,,) = reader.getActionTypeByCalldata(protector, slot, data);
        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT), "request allowed");
    }

    function _assertRefused(uint8 slot, bytes memory data) internal view {
        (ActionType actionType, address callee, address approvalReceiver) =
            reader.getActionTypeByCalldata(protector, slot, data);
        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), "request refused");
        assertEq(callee, address(0), "no callee");
        assertEq(approvalReceiver, address(0), "no approval receiver");
    }
}
