// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProdReader1DeploymentConfig} from "../../../script/deploy/ProdReader1DeploymentConfig.sol";
import {ProdReader2DeploymentConfig} from "../../../script/deploy/ProdReader2DeploymentConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

interface IPermit2Allowance {
    function allowance(address owner, address token, address spender) external view returns (uint160, uint48, uint48);
}

/// @notice Group base: production readers built from the deploy configs, a Protector with a test basket, the
///         Protector's NAV and an independent valuation of the same holdings straight from the Chainlink feeds.
abstract contract GmxSwapForkBase is ProtectorTestBase {
    /// @notice NAV floors every basket token separately when converting to the main token, so two independent
    ///         valuations of the same holdings may differ by one main-token unit per token.
    uint256 internal constant ROUNDING_PER_TOKEN = 1;

    // blocks pinned by the brief of 27.10.2026 (Alchemy RPC from .env, ALCHEMY_<CHAIN>_URL)
    uint256 internal constant ETHEREUM_BLOCK = 26286000;
    uint256 internal constant ARBITRUM_BLOCK = 518850000;
    uint256 internal constant OPTIMISM_BLOCK = 158768000;
    uint256 internal constant BASE_BLOCK = 53173000;
    uint256 internal constant POLYGON_BLOCK = 96286000;

    IProtocolReaderV2 internal reader;
    /// @notice Optional second reader of the Protector (a maintenance reader), placed after `reader`.
    IProtocolReaderV2 internal secondReader;
    TokenConfig[] internal basket;
    address internal mainToken;
    address internal wrappedNative;

    function _deployProdReader1() internal returns (IProtocolReaderV2) {
        ProdReader1DeploymentConfig.ProdReader1Config memory c =
            ProdReader1DeploymentConfig.getConfigByChainId(block.chainid);
        return IProtocolReaderV2(
            address(
                new ProdReader1(
                    c.aaveDataProvider,
                    c.aavePool,
                    c.uniswapUniversalRouter,
                    c.permit2,
                    c.wrappedNative,
                    c.compoundConfigurator,
                    c.compoundRewards,
                    c.merklDistributor,
                    c.morphoMarket,
                    c.morphoVaultV2Factory,
                    c.uniswapV2Factory,
                    c.uniswapV2Router02,
                    c.uniswapV3NonfungiblePositionManager,
                    c.uniswapV4PositionManager,
                    c.uniswapV4PoolManager,
                    c.pancakeNonfungiblePositionManager,
                    c.pancakeMasterChefV3,
                    c.pancakeCake,
                    c.pancakeUniversalRouter,
                    c.pancakePermit2,
                    c.aerodromeNonfungiblePositionManager,
                    c.aerodromeClFactory,
                    c.aerodromeNonfungiblePositionManagerV2,
                    c.aerodromeClFactoryV2,
                    c.aerodromeNonfungiblePositionManagerV3,
                    c.aerodromeClFactoryV3,
                    c.aerodromeUniversalRouter,
                    c.aerodromeUniversalRouterPermit2,
                    c.lifiDiamond
                )
            )
        );
    }

    function _deployProdReader2(address gmxRouter) internal returns (IProtocolReaderV2) {
        ProdReader2DeploymentConfig.ProdReader2Config memory c =
            ProdReader2DeploymentConfig.getConfigByChainId(block.chainid);
        return IProtocolReaderV2(
            address(
                new ProdReader2(
                    c.curveMetaRegistry,
                    c.curveStableswapNgFactory,
                    c.convexMetaRegistry,
                    c.convexBooster,
                    c.stakeDaoMetaRegistry,
                    c.stakeDaoAccountant,
                    c.pendleRouter,
                    c.pendleOracle,
                    c.pendleMarketFactory,
                    c.pendleMarketFactoryV3,
                    c.pendleMarketFactoryV4,
                    c.pendleMarketFactoryV5,
                    c.pendleMarketFactoryV6,
                    c.pendleGaugeController,
                    c.fluidLendingResolver,
                    c.fluidVaultResolver,
                    c.eulerEVC,
                    c.eulerEVaultFactory,
                    c.eulerEarnFactory,
                    c.gmxDataStore,
                    c.gmxReader,
                    gmxRouter,
                    c.gmxApprovalRouter
                )
            )
        );
    }

    function _addToken(address token, address feed, bool synthetic, uint8 syntheticDecimals) internal {
        basket.push(
            TokenConfig({
                token: IERC20Extended(token),
                token_decimals: synthetic ? syntheticDecimals : IERC20Extended(token).decimals(),
                price_feed: IChainlinkAggregator(feed),
                heartbeat_minutes: 1 days / 60,
                feed_decimals: IChainlinkAggregator(feed).decimals(),
                is_usd_denominated: true,
                is_synthetic: synthetic
            })
        );
    }

    /// @dev The chain's own deployment config where it exists (limits, sequencer feed), else the numeric defaults of
    ///      the stub config without a sequencer feed; the basket of the test replaces the config tokens.
    function _deployProtector(address main, address weth, address usdc) internal {
        Config memory config;
        if (block.chainid == 42161) config = DeploymentConfigV2.getArbitrumMainnetConfig();
        else if (block.chainid == 8453) config = DeploymentConfigV2.getBaseMainnetConfig();
        else if (block.chainid == 10) config = DeploymentConfigV2.getOptimismMainnetConfig();
        else config = DeploymentConfigV2.getBscMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(main);
        config.native_wrapper = IERC20Extended(weth);
        // decision 190: on Polygon the native wrapper is WPOL and the ETH bridge is the real (PoS) WETH of the basket
        config.weth = block.chainid == 137 ? IERC20Extended(0x7ceB23fD6bC0adD59E62ac25578270cFf1b9f619) : config.native_wrapper;
        config.action_lock_seconds = 1;
        config.usdc = IERC20Extended(usdc);
        config.tokens = basket;
        uint256 readerCount = address(secondReader) == address(0) ? 1 : 2;
        config.protocol_readers = new IProtocolReaderV2[](readerCount);
        config.protocol_readers[0] = reader;
        config.contract_permissions = new bytes32[](readerCount);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        if (readerCount == 2) {
            config.protocol_readers[1] = secondReader;
            config.contract_permissions[1] = bytes32(type(uint256).max);
        }
        protector = new ProtectorV2(config);
        // the CREATE address of a test Protector is a common test address and can hold native dust on a mainnet fork
        vm.deal(address(protector), 0);
        mainToken = main;
        wrappedNative = weth;
    }

    /// @notice Standard basket of the chain, sorted by address: WETH and USDC with the feeds of DeploymentConfigV2 on
    ///         Arbitrum, Base and Optimism, Chainlink reference-data-directory feeds on Ethereum (feeds-mainnet.json)
    ///         and Polygon (feeds-matic-mainnet.json). On Polygon the wrapper of the native coin is WPOL (owner answer
    ///         56), USDC is the main token and bridged WETH and USDT are priced tokens.
    function _deployDefaultProtector() internal {
        if (block.chainid == 1) {
            _addToken(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48, 0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6, false, 0);
            _addToken(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2, 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419, false, 0);
            _deployProtector(
                0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2,
                0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2,
                0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48
            );
        } else if (block.chainid == 42161) {
            _addToken(0x82aF49447D8a07e3bd95BD0d56f35241523fBab1, 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612, false, 0);
            _addToken(0xaf88d065e77c8cC2239327C5EDb3A432268e5831, 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3, false, 0);
            _deployProtector(
                0x82aF49447D8a07e3bd95BD0d56f35241523fBab1,
                0x82aF49447D8a07e3bd95BD0d56f35241523fBab1,
                0xaf88d065e77c8cC2239327C5EDb3A432268e5831
            );
        } else if (block.chainid == 10) {
            _addToken(0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85, 0x16a9FA2FDa030272Ce99B29CF780dFA30361E0f3, false, 0);
            _addToken(0x4200000000000000000000000000000000000006, 0x13e3Ee699D1909E989722E753853AE30b17e08c5, false, 0);
            _deployProtector(
                0x4200000000000000000000000000000000000006,
                0x4200000000000000000000000000000000000006,
                0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85
            );
        } else if (block.chainid == 8453) {
            _addToken(0x4200000000000000000000000000000000000006, 0x71041dddad3595F9CEd3DcCFBe3D1F4b0a16Bb70, false, 0);
            _addToken(0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913, 0x7e860098F58bBFC8648a4311b374B1D669a2bc6B, false, 0);
            _deployProtector(
                0x4200000000000000000000000000000000000006,
                0x4200000000000000000000000000000000000006,
                0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913
            );
        } else {
            require(block.chainid == 137, "no default basket");
            _addToken(0x0d500B1d8E8eF31E21C99d1Db9A6444d3ADf1270, 0xAB594600376Ec9fD91F8e885dADF0CE036862dE0, false, 0);
            _addToken(0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359, 0xfE4A8cc5b5B2366C1B58Bea3858e81843581b2F7, false, 0);
            _addToken(0x7ceB23fD6bC0adD59E62ac25578270cFf1b9f619, 0xF9680D99D6C9589e2a93a78A04A279e509205945, false, 0);
            _addToken(0xc2132D05D31c914a87C6611C10748AEb04B58e8F, 0x0A6513e40db6EB1b165753AD52E80663aeA50545, false, 0);
            _deployProtector(
                0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359,
                0x0d500B1d8E8eF31E21C99d1Db9A6444d3ADf1270,
                0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359
            );
        }
    }

    function _nav() internal view returns (uint256) {
        return uint256(protector.getMainTokenTotalBalance());
    }

    /// @notice Holdings of the account in main-token units, priced by the basket feeds; native counts as the wrapper.
    function _valueInMain(address account) internal view returns (uint256 value) {
        (, int256 mainPrice,,,) = _feedOf(mainToken).latestRoundData();
        uint256 mainScale = 10 ** (IERC20Extended(mainToken).decimals() + _feedOf(mainToken).decimals());
        for (uint256 i; i < basket.length; i++) {
            if (basket[i].is_synthetic) continue;
            address token = address(basket[i].token);
            uint256 amount = IERC20Extended(token).balanceOf(account);
            if (token == wrappedNative) amount += account.balance;
            if (amount == 0) continue;
            if (token == mainToken) {
                value += amount;
                continue;
            }
            (, int256 price,,,) = basket[i].price_feed.latestRoundData();
            value += amount * uint256(price) * mainScale / uint256(mainPrice) / 10
                ** (basket[i].token_decimals + basket[i].feed_decimals);
        }
    }

    function _feedOf(address token) internal view returns (IChainlinkAggregator) {
        for (uint256 i; i < basket.length; i++) {
            if (address(basket[i].token) == token) return basket[i].price_feed;
        }
        revert("token not in basket");
    }

    function _action(
        uint8 contractIndex,
        address approvedToken,
        uint256 approvedAmount,
        uint256 nativeValue,
        bytes memory data
    ) internal pure returns (ProtocolAction memory action) {
        action = ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: contractIndex,
            approved_tokens: new IERC20Extended[](approvedToken == address(0) ? 0 : 1),
            approved_amounts: new uint256[](approvedToken == address(0) ? 0 : 1),
            donation_mt_amount: 0,
            native_value: nativeValue,
            data: data,
            relative_amount_slot_indexes: new bytes(0)
        });
        if (approvedToken != address(0)) {
            action.approved_tokens[0] = IERC20Extended(approvedToken);
            action.approved_amounts[0] = approvedAmount;
        }
    }

    function _run(ProtocolAction memory a) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = a;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function _run(ProtocolAction memory a, ProtocolAction memory b) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = a;
        actions[1] = b;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function _permit2Approve(uint8 permitIndex, address token, address spender, uint256 amount)
        internal
        view
        returns (ProtocolAction memory)
    {
        return _action(
            permitIndex,
            address(0),
            0,
            0,
            abi.encodeWithSignature(
                "approve(address,address,uint160,uint48)",
                token,
                spender,
                uint160(amount),
                uint48(block.timestamp + 1 hours)
            )
        );
    }

    /// @notice One-command Universal Router call (Uniswap, PancakeSwap and Aerodrome share the execute layout).
    function _routerExecute(
        uint8 routerIndex,
        bytes1 command,
        bytes memory input,
        address tokenIn,
        uint256 amountIn,
        uint256 nativeValue
    ) internal view returns (ProtocolAction memory) {
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = input;
        return _action(
            routerIndex,
            tokenIn,
            amountIn,
            nativeValue,
            abi.encodeWithSignature(
                "execute(bytes,bytes[],uint256)", abi.encodePacked(command), inputs, block.timestamp + 30 minutes
            )
        );
    }

    /// @notice The same call through the router's other entry point, execute(bytes,bytes[]), which runs the commands
    ///         without a deadline check (UniversalRouter.sol of Uniswap universal-router 2.0.0 and 2.1.1 and of
    ///         velodrome-finance/universal-router; the PancakeSwap v3 router answers it on the pinned blocks).
    function _routerExecuteWithoutDeadline(
        uint8 routerIndex,
        bytes1 command,
        bytes memory input,
        address tokenIn,
        uint256 amountIn
    ) internal pure returns (ProtocolAction memory) {
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = input;
        return _action(
            routerIndex,
            tokenIn,
            amountIn,
            0,
            abi.encodeWithSignature("execute(bytes,bytes[])", abi.encodePacked(command), inputs)
        );
    }
}
