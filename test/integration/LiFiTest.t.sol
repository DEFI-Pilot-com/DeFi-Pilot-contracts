// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ProdReader1} from "../../src/protocolReaders/ProdReader1.sol";
import {ProtectorTestBase} from "../helpers/ProtectorTestBase.sol";

contract LiFiTest is ProtectorTestBase {
    struct SwapData {
        address callTo;
        address approveTo;
        address sendingAssetId;
        address receivingAssetId;
        uint256 fromAmount;
        bytes callData;
        bool requiresDeposit;
    }

    address internal constant LIFI_DIAMOND = 0x1231DEB6f5749EF6cE6943a275A1D3E7486F4EaE;
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address internal PERMIT2 = ProtocolAddressesConfig.getBaseMainnetConfig().permit2;

    address internal constant WETH_FEED = 0x71041dddad3595F9CEd3DcCFBe3D1F4b0a16Bb70;
    address internal constant USDC_FEED = 0x7e860098F58bBFC8648a4311b374B1D669a2bc6B;

    bytes4 internal constant SWAP_SINGLE_SELECTOR = 0x4666fc80;
    bytes4 internal constant SWAP_MULTIPLE_SELECTOR = 0x5fd9ae2e;

    uint8 internal constant WETH_INDEX = 0;
    uint8 internal constant USDC_INDEX = 1;
    uint8 internal constant LIFI_INDEX = 11;

    uint256 internal constant FROM_AMOUNT = 1_000_000_000;

    ProdReader1 internal reader;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_BASE_URL"));

        reader = new ProdReader1(
            address(0),
            address(0),
            address(0),
            PERMIT2,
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
            address(0),
            address(0),
            address(0),
            LIFI_DIAMOND
        );

        protector = new ProtectorV2(_buildConfigWithReader());
    }

    function test_PerformMultipleActions_LiFiSwapMultiple() external {
        deal(USDC, address(protector), FROM_AMOUNT);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(LIFI_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));
        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));

        bytes memory quoteData = _fetchLiFiQuote(address(protector));
        assertEq(bytes4(quoteData), SWAP_MULTIPLE_SELECTOR);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _lifiSwapMultiple(quoteData, USDC, FROM_AMOUNT);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(USDC).balanceOf(address(protector)) + FROM_AMOUNT, usdcBefore);
        assertGt(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore);
        assertEq(IERC20Extended(USDC).allowance(address(protector), LIFI_DIAMOND), 0);
    }

    function test_PerformMultipleActions_LiFiSwapSingle() external {
        deal(USDC, address(protector), FROM_AMOUNT);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(LIFI_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));
        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));

        bytes memory quoteData = _fetchLiFiQuote(address(protector));
        assertEq(bytes4(quoteData), SWAP_MULTIPLE_SELECTOR);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _lifiSwapSingle(quoteData, USDC, FROM_AMOUNT);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertLt(IERC20Extended(USDC).balanceOf(address(protector)), usdcBefore);
        assertGt(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore);
        assertEq(IERC20Extended(USDC).allowance(address(protector), LIFI_DIAMOND), 0);
    }

    function _fetchLiFiQuote(address recipient) internal returns (bytes memory) {
        string[] memory cmd = new string[](3);
        cmd[0] = "bash";
        cmd[1] = "-c";
        cmd[2] = string(
            abi.encodePacked(
                "curl -s 'https://li.quest/v1/quote?fromChain=8453&toChain=8453",
                "&fromToken=",
                vm.toString(USDC),
                "&toToken=",
                vm.toString(WETH),
                "&fromAmount=",
                vm.toString(FROM_AMOUNT),
                "&fromAddress=",
                vm.toString(recipient),
                "&toAddress=",
                vm.toString(recipient),
                "&slippage=0.005&integrator=protector-v2-test'",
                " | python3 -c \"import json,sys; print(json.load(sys.stdin)['transactionRequest']['data'])\""
            )
        );
        return vm.ffi(cmd);
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getBaseMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(WETH);
        config.action_balance_delta_limit = 1e16;
        config.tokens = new TokenConfig[](2);
        config.tokens[WETH_INDEX] = _buildTokenConfig(WETH, WETH_FEED, true);
        config.tokens[USDC_INDEX] = _buildTokenConfig(USDC, USDC_FEED, true);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.native_wrapper = IERC20Extended(WETH);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(USDC);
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

    // --- LiFi actions ---

    function _lifiSwapMultiple(bytes memory quoteData, address tokenIn, uint256 amountIn)
        internal
        pure
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(tokenIn);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amountIn;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: LIFI_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: quoteData,
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _lifiSwapSingle(bytes memory multipleQuoteData, address tokenIn, uint256 amountIn)
        internal
        pure
        returns (ProtocolAction memory)
    {
        bytes memory params = new bytes(multipleQuoteData.length - 4);
        for (uint256 i; i < params.length; i++) {
            params[i] = multipleQuoteData[i + 4];
        }
        (
            bytes32 txId,
            string memory integrator,
            string memory referrer,
            address receiver,
            uint256 minAmountOut,
            SwapData[] memory swaps
        ) = abi.decode(params, (bytes32, string, string, address, uint256, SwapData[]));

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(tokenIn);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amountIn;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: LIFI_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                SWAP_SINGLE_SELECTOR, txId, integrator, referrer, receiver, minAmountOut, swaps[swaps.length - 1]
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
