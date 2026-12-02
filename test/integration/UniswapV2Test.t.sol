// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {ProdReader1} from "../../src/protocolReaders/ProdReader1.sol";
import {IUniswapV2Factory} from "../../src/interfaces/uniswap/v2/IUniswapV2Factory.sol";
import {ProtectorTestBase} from "../helpers/ProtectorTestBase.sol";

contract UniswapV2Test is ProtectorTestBase {
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;

    IUniswapV2Factory internal constant UNISWAP_V2_FACTORY =
        IUniswapV2Factory(0xf1D7CC64Fb4452F05c498126312eBE29f30Fbcf9);
    address internal constant UNISWAP_V2_ROUTER02 = 0x4752ba5DBc23f44D87826276BF6Fd6b1C372aD24;

    uint8 internal constant WETH_INDEX = 0;
    uint8 internal constant USDC_INDEX = 1;
    uint8 internal constant UNISWAP_V2_WETH_USDC_INDEX = 61;

    ProdReader1 internal reader;

    address internal wethUsdcPair;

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
            address(0),
            address(0),
            address(UNISWAP_V2_FACTORY),
            UNISWAP_V2_ROUTER02,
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

        wethUsdcPair = UNISWAP_V2_FACTORY.getPair(WETH, USDC);
    }

    function test_PerformMultipleActions_UniswapV2AddLiquidity() external {
        uint256 amountWeth = 1 ether;
        uint256 amountUsdc = 2000 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(UNISWAP_V2_WETH_USDC_INDEX, abi.encode(wethUsdcPair));
        actions[1] = _uniswapV2AddLiquidity(UNISWAP_V2_WETH_USDC_INDEX, WETH, USDC, amountWeth, amountUsdc);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertGt(IERC20Extended(wethUsdcPair).balanceOf(address(protector)), 0);
        assertGt(_getNetReaderBalance(WETH_INDEX), 0);
        assertGt(_getNetReaderBalance(USDC_INDEX), 0);
        assertEq(IERC20Extended(WETH).allowance(address(protector), UNISWAP_V2_ROUTER02), 0);
        assertEq(IERC20Extended(USDC).allowance(address(protector), UNISWAP_V2_ROUTER02), 0);
    }

    function test_PerformMultipleActions_UniswapV2RemoveLiquidity() external {
        uint256 amountWeth = 1 ether;
        uint256 amountUsdc = 2000 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory addActions = new ProtocolAction[](2);
        addActions[0] = _activateContract(UNISWAP_V2_WETH_USDC_INDEX, abi.encode(wethUsdcPair));
        addActions[1] = _uniswapV2AddLiquidity(UNISWAP_V2_WETH_USDC_INDEX, WETH, USDC, amountWeth, amountUsdc);
        vm.prank(PILOT);
        protector.performMultipleActions(addActions, new bytes(0));

        uint256 lpBefore = IERC20Extended(wethUsdcPair).balanceOf(address(protector));
        int256 wethInPoolBefore = _getNetReaderBalance(WETH_INDEX);

        ProtocolAction[] memory removeActions = new ProtocolAction[](1);
        removeActions[0] = _uniswapV2RemoveLiquidity(UNISWAP_V2_WETH_USDC_INDEX, WETH, USDC, wethUsdcPair, lpBefore / 2);
        vm.prank(PILOT);
        protector.performMultipleActions(removeActions, new bytes(0));

        int256 wethInPoolAfter = _getNetReaderBalance(WETH_INDEX);

        assertEq(IERC20Extended(wethUsdcPair).balanceOf(address(protector)), lpBefore - lpBefore / 2);
        assertLt(wethInPoolAfter, wethInPoolBefore);
        assertGt(wethInPoolAfter, 0);
        assertEq(IERC20Extended(wethUsdcPair).allowance(address(protector), UNISWAP_V2_ROUTER02), 0);
    }

    function test_PerformMultipleActions_UniswapV2RemoveLiquidityMax() external {
        uint256 amountWeth = 1 ether;
        uint256 amountUsdc = 2000 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory addActions = new ProtocolAction[](2);
        addActions[0] = _activateContract(UNISWAP_V2_WETH_USDC_INDEX, abi.encode(wethUsdcPair));
        addActions[1] = _uniswapV2AddLiquidity(UNISWAP_V2_WETH_USDC_INDEX, WETH, USDC, amountWeth, amountUsdc);
        vm.prank(PILOT);
        protector.performMultipleActions(addActions, new bytes(0));

        uint256 lp = IERC20Extended(wethUsdcPair).balanceOf(address(protector));

        ProtocolAction[] memory removeActions = new ProtocolAction[](1);
        removeActions[0] = _uniswapV2RemoveLiquidity(UNISWAP_V2_WETH_USDC_INDEX, WETH, USDC, wethUsdcPair, lp);
        vm.prank(PILOT);
        protector.performMultipleActions(removeActions, new bytes(0));

        assertEq(IERC20Extended(wethUsdcPair).balanceOf(address(protector)), 0);
        assertEq(_getNetReaderBalance(WETH_INDEX), 0);
        assertEq(_getNetReaderBalance(USDC_INDEX), 0);
        assertEq(IERC20Extended(wethUsdcPair).allowance(address(protector), UNISWAP_V2_ROUTER02), 0);
    }

    function _getNetReaderBalance(uint8 tokenIndex) internal view returns (int256) {
        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        return _getNetProtocolBalance(tokens, amounts, isDebt, tokenIndex);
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

    // --- Uniswap V2 actions ---

    function _uniswapV2AddLiquidity(uint8 slotIndex, address tokenA, address tokenB, uint256 amountA, uint256 amountB)
        internal
        view
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](2);
        approvedTokens[0] = IERC20Extended(tokenA);
        approvedTokens[1] = IERC20Extended(tokenB);
        uint256[] memory approvedAmounts = new uint256[](2);
        approvedAmounts[0] = amountA;
        approvedAmounts[1] = amountB;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "addLiquidity(address,address,uint256,uint256,uint256,uint256,address,uint256)",
                tokenA,
                tokenB,
                amountA,
                amountB,
                uint256(0),
                uint256(0),
                address(protector),
                block.timestamp + 1 hours
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _uniswapV2RemoveLiquidity(uint8 slotIndex, address tokenA, address tokenB, address pair, uint256 liquidity)
        internal
        view
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(pair);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = liquidity;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "removeLiquidity(address,address,uint256,uint256,uint256,address,uint256)",
                tokenA,
                tokenB,
                liquidity,
                uint256(0),
                uint256(0),
                address(protector),
                block.timestamp + 1 hours
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
