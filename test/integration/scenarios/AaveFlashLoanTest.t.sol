// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {IAaveDataProvider} from "../../../src/interfaces/aave/IAaveDataProvider.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

interface IAavePoolFlashLoan {
    function FLASHLOAN_PREMIUM_TOTAL() external view returns (uint128);
}

contract AaveFlashLoanTest is ProtectorTestBase {
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85;

    address internal constant AAVE_POOL = 0x794a61358D6845594F94dc1DB02A252b5b4814aD;
    address internal constant AAVE_DATA_PROVIDER = 0x243Aa95cAC2a25651eda86e80bEe66114413c43b;
    address internal constant UNIVERSAL_ROUTER = 0x851116D9223fabED8E56C0E6b8Ad0c31d98B3507;
    address internal constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    address internal constant UNISWAP_V3_NFPM = 0xC36442b4a4522E871399CD717aBDD847Ab11FE88;

    address internal constant WETH_FEED = 0x13e3Ee699D1909E989722E753853AE30b17e08c5;

    uint8 internal constant PERMIT2_INDEX = 0;
    uint8 internal constant UNIVERSAL_ROUTER_INDEX = 1;
    uint8 internal constant AAVE_POOL_INDEX = 2;

    uint24 internal constant UNISWAP_V3_FEE = 500;
    uint8 internal constant SUPPLY_AMOUNT_SLOT = 1;

    uint256 internal constant OWN_WETH = 0.05 ether;
    uint256 internal constant PERCENTAGE_FACTOR = 10_000;
    uint256 internal constant TEST_ACTION_BALANCE_DELTA_LIMIT = 5e17;
    uint256 internal constant TEST_ACCUMULATED_DECREASE_LIMIT = 8e17;

    ProdReader1 internal reader;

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
    }

    function test_PerformMultipleActions_AaveFlashLoanOpensLeveragedPosition() external {
        deal(WETH, address(protector), OWN_WETH);

        uint256 flashUsdc = OWN_WETH * uint256(IChainlinkAggregator(WETH_FEED).latestAnswer()) / 1e20;
        uint256 premiumBps = IAavePoolFlashLoan(AAVE_POOL).FLASHLOAN_PREMIUM_TOTAL();
        uint256 premium = (flashUsdc * premiumBps + PERCENTAGE_FACTOR - 1) / PERCENTAGE_FACTOR;

        uint256 wethFullBalancePlaceholder =
            ((uint256(protector.TOKEN_COUNT()) + protector.NATIVE_INDEX()) << 64) | 1e18;

        (address aWeth,,) = IAaveDataProvider(AAVE_DATA_PROVIDER).getReserveTokensAddresses(WETH);
        (,, address variableDebtUsdc) = IAaveDataProvider(AAVE_DATA_PROVIDER).getReserveTokensAddresses(USDC);

        uint256 tvlBefore = uint256(protector.getMainTokenTotalBalance());

        ProtocolAction[] memory nested = new ProtocolAction[](3);
        nested[0] = _universalRouterV3Swap(USDC, UNISWAP_V3_FEE, WETH, flashUsdc);
        nested[1] = _aaveSupply(WETH, wethFullBalancePlaceholder);
        nested[1].approved_amounts[0] = type(uint256).max;
        nested[1].relative_amount_slot_indexes = bytes.concat(bytes1(SUPPLY_AMOUNT_SLOT));
        nested[2] = _aaveBorrow(USDC, flashUsdc + premium);

        ProtocolAction[] memory actions = new ProtocolAction[](5);
        actions[0] = _activateContract(AAVE_POOL_INDEX, hex"00");
        actions[1] = _activateContract(PERMIT2_INDEX, hex"00");
        actions[2] = _activateContract(UNIVERSAL_ROUTER_INDEX, hex"00");
        actions[3] = _permit2Approve(USDC, UNIVERSAL_ROUTER, flashUsdc);
        actions[4] = _aaveFlashLoan(USDC, flashUsdc, flashUsdc + premium, nested);

        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertGt(IERC20Extended(aWeth).balanceOf(address(protector)), OWN_WETH * 19 / 10);
        assertGe(IERC20Extended(variableDebtUsdc).balanceOf(address(protector)), flashUsdc + premium);
        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(USDC).allowance(address(protector), AAVE_POOL), 0);
        assertEq(IERC20Extended(USDC).allowance(address(protector), PERMIT2), 0);
        assertEq(IERC20Extended(WETH).allowance(address(protector), AAVE_POOL), 0);

        uint256 tvlAfter = uint256(protector.getMainTokenTotalBalance());
        assertGt(tvlAfter, tvlBefore * (1e18 - TEST_ACTION_BALANCE_DELTA_LIMIT) / 1e18);
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getOptimismMainnetConfig();
        config.action_lock_seconds = 1;
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.action_balance_delta_limit = TEST_ACTION_BALANCE_DELTA_LIMIT;
        config.accumulated_decrease_limit = TEST_ACCUMULATED_DECREASE_LIMIT;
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
                "borrow(address,uint256,uint256,uint16,address)",
                token,
                amount,
                uint256(2),
                uint16(0),
                address(protector)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _aaveFlashLoan(address token, uint256 amount, uint256 repayAmount, ProtocolAction[] memory nested)
        internal
        view
        returns (ProtocolAction memory)
    {
        address[] memory assets = new address[](1);
        assets[0] = token;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = amount;
        uint256[] memory rateModes = new uint256[](1);

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(token);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = repayAmount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: AAVE_POOL_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "flashLoan(address,address[],uint256[],uint256[],address,bytes,uint16)",
                address(protector),
                assets,
                amounts,
                rateModes,
                address(protector),
                abi.encodeCall(ProtectorV2.performCallbackActions, (nested)),
                uint16(0)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    // --- Permit2 actions ---

    function _permit2Approve(address token, address spender, uint256 amount) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: PERMIT2_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "approve(address,address,uint160,uint48)",
                token,
                spender,
                uint160(amount),
                uint48(block.timestamp + 1 days)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    // --- Universal Router actions ---

    function _universalRouterV3Swap(address tokenIn, uint24 fee, address tokenOut, uint256 amountIn)
        internal
        view
        returns (ProtocolAction memory)
    {
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = abi.encode(
            address(protector), amountIn, uint256(0), abi.encodePacked(tokenIn, fee, tokenOut), true
        );

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(tokenIn);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amountIn;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: UNIVERSAL_ROUTER_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "execute(bytes,bytes[],uint256)", hex"00", inputs, block.timestamp + 30 minutes
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
