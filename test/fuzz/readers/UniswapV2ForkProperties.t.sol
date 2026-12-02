// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Config, ProtectorV2, ProtectorExtension, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {IUniswapV2Factory} from "../../../src/interfaces/uniswap/v2/IUniswapV2Factory.sol";
import {IUniswapV2Pair} from "../../../src/interfaces/uniswap/v2/IUniswapV2Pair.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

/// forge-config: default.fuzz.runs = 10
contract UniswapV2ForkProperties is ProtectorTestBase {
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;

    address internal constant WETH_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant USDC_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;

    IUniswapV2Factory internal constant UNISWAP_V2_FACTORY =
        IUniswapV2Factory(0xf1D7CC64Fb4452F05c498126312eBE29f30Fbcf9);
    address internal constant UNISWAP_V2_ROUTER02 = 0x4752ba5DBc23f44D87826276BF6Fd6b1C372aD24;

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
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState(new bytes(0));

        address holder = makeAddr("holder");
        deal(WETH, holder, 10 ether);
        vm.prank(holder);
        IERC20Extended(WETH).approve(address(protector), 10 ether);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(10 ether, holder, new bytes(0));
        deal(USDC, address(protector), 20_000e6);

        wethUsdcPair = UNISWAP_V2_FACTORY.getPair(WETH, USDC);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(UNISWAP_V2_WETH_USDC_INDEX, abi.encode(wethUsdcPair));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function testFuzz_PerformMultipleActions_LpMatchesReservesShareAfterAnySequence(uint256 seed) external {
        address outsider = makeAddr("outsider");

        for (uint256 step = 0; step < 6; step++) {
            uint256 randomWord = uint256(keccak256(abi.encode(seed, step)));
            uint256 operation = randomWord % 3;

            bool success;
            if (operation == 0) {
                uint256 wethWallet = IERC20Extended(WETH).balanceOf(address(protector));
                uint256 usdcWallet = IERC20Extended(USDC).balanceOf(address(protector));
                ProtocolAction[] memory actions = new ProtocolAction[](1);
                actions[0] = _uniswapV2AddLiquidity(
                    UNISWAP_V2_WETH_USDC_INDEX,
                    WETH,
                    USDC,
                    bound(randomWord >> 8, 1, wethWallet + 1),
                    bound(randomWord >> 96, 1, usdcWallet + 1)
                );
                vm.prank(PILOT);
                (success,) =
                    address(protector).call(abi.encodeCall(ProtectorV2.performMultipleActions, (actions, new bytes(0))));
            } else if (operation == 1) {
                uint256 lpBalance = IERC20Extended(wethUsdcPair).balanceOf(address(protector));
                ProtocolAction[] memory actions = new ProtocolAction[](1);
                actions[0] = _uniswapV2RemoveLiquidity(
                    UNISWAP_V2_WETH_USDC_INDEX, WETH, USDC, wethUsdcPair, bound(randomWord >> 8, 1, lpBalance + 1)
                );
                vm.prank(PILOT);
                (success,) =
                    address(protector).call(abi.encodeCall(ProtectorV2.performMultipleActions, (actions, new bytes(0))));
            } else {
                (uint112 reserve0, uint112 reserve1,) = IUniswapV2Pair(wethUsdcPair).getReserves();
                bool wethIn = (randomWord >> 8) % 2 == 0;
                uint256 reserveIn = wethIn ? reserve0 : reserve1;
                uint256 reserveOut = wethIn ? reserve1 : reserve0;
                uint256 amountIn = bound(randomWord >> 16, 1, reserveIn / 20);
                uint256 amountOut = amountIn * 997 * reserveOut / (reserveIn * 1000 + amountIn * 997);
                deal(wethIn ? WETH : USDC, outsider, amountIn);
                vm.startPrank(outsider);
                IERC20Extended(wethIn ? WETH : USDC).transfer(wethUsdcPair, amountIn);
                (success,) = wethUsdcPair.call(
                    abi.encodeCall(
                        IUniswapV2Pair.swap, (wethIn ? 0 : amountOut, wethIn ? amountOut : 0, outsider, new bytes(0))
                    )
                );
                vm.stopPrank();
            }
            string memory stepLabel = string.concat("step ", vm.toString(step), success ? " (accepted)" : " (refused)");

            (uint256 expectedWeth, uint256 expectedUsdc) = _getFairPairShare();
            (uint256 rawWeth, uint256 rawUsdc) = _getRawPairShare();
            assertLe(
                _getUsdValue(WETH_FEED, WETH, expectedWeth) + _getUsdValue(USDC_FEED, USDC, expectedUsdc),
                _getUsdValue(WETH_FEED, WETH, rawWeth) + _getUsdValue(USDC_FEED, USDC, rawUsdc) + 1,
                string.concat("fair share is worth more than the raw pair share after ", stepLabel)
            );
            assertEq(
                _getReportedAmount(WETH),
                expectedWeth,
                string.concat("WETH differs from the pair share after ", stepLabel)
            );
            assertEq(
                _getReportedAmount(USDC),
                expectedUsdc,
                string.concat("USDC differs from the pair share after ", stepLabel)
            );
            assertEq(
                IERC20Extended(WETH).allowance(address(protector), UNISWAP_V2_ROUTER02),
                0,
                string.concat("WETH allowance left after ", stepLabel)
            );
            assertEq(
                IERC20Extended(USDC).allowance(address(protector), UNISWAP_V2_ROUTER02),
                0,
                string.concat("USDC allowance left after ", stepLabel)
            );
            assertEq(
                IERC20Extended(wethUsdcPair).allowance(address(protector), UNISWAP_V2_ROUTER02),
                0,
                string.concat("LP allowance left after ", stepLabel)
            );

            vm.warp(block.timestamp + bound(randomWord >> 200, 1, 300));
            vm.roll(block.number + 1);
        }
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
            reader.getTokenBalances(protector, bytes32(uint256(1) << UNISWAP_V2_WETH_USDC_INDEX));
        for (uint256 i = 0; i < tokens.length; i++) {
            if (address(tokens[i]) == token) amount += amounts[i];
        }
    }

    function _getFairPairShare() internal view returns (uint256 wethAmount, uint256 usdcAmount) {
        uint256 lpBalance = IERC20Extended(wethUsdcPair).balanceOf(address(protector));
        if (lpBalance == 0) return (0, 0);

        (uint112 reserve0, uint112 reserve1,) = IUniswapV2Pair(wethUsdcPair).getReserves();
        uint256 invariantK = uint256(reserve0) * uint256(reserve1);
        (, int256 wethPrice,,,) = IChainlinkAggregator(WETH_FEED).latestRoundData();
        (, int256 usdcPrice,,,) = IChainlinkAggregator(USDC_FEED).latestRoundData();
        uint256 wethScale = IChainlinkAggregator(WETH_FEED).decimals() + IERC20Extended(WETH).decimals();
        uint256 usdcScale = IChainlinkAggregator(USDC_FEED).decimals() + IERC20Extended(USDC).decimals();

        uint256 fairWethReserve =
            Math.sqrt(Math.mulDiv(invariantK, uint256(usdcPrice) * 10 ** (wethScale - usdcScale), uint256(wethPrice)));
        uint256 fairUsdcReserve = invariantK / fairWethReserve;
        uint256 totalSupply = IERC20Extended(wethUsdcPair).totalSupply();

        wethAmount = lpBalance * fairWethReserve / totalSupply;
        usdcAmount = lpBalance * fairUsdcReserve / totalSupply;
    }

    function _getRawPairShare() internal view returns (uint256 wethAmount, uint256 usdcAmount) {
        uint256 lpBalance = IERC20Extended(wethUsdcPair).balanceOf(address(protector));
        (uint112 reserve0, uint112 reserve1,) = IUniswapV2Pair(wethUsdcPair).getReserves();
        (uint256 wethReserve, uint256 usdcReserve) = IUniswapV2Pair(wethUsdcPair).token0() == WETH
            ? (uint256(reserve0), uint256(reserve1))
            : (uint256(reserve1), uint256(reserve0));
        uint256 totalSupply = IERC20Extended(wethUsdcPair).totalSupply();
        wethAmount = lpBalance * wethReserve / totalSupply;
        usdcAmount = lpBalance * usdcReserve / totalSupply;
    }

    function _getUsdValue(address feed, address token, uint256 amount) internal view returns (uint256) {
        (, int256 price,,,) = IChainlinkAggregator(feed).latestRoundData();
        return amount * uint256(price) / 10 ** IERC20Extended(token).decimals();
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
