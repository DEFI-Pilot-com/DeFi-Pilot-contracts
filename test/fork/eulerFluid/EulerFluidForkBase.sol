// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProdReader2DeploymentConfig} from "../../../script/deploy/ProdReader2DeploymentConfig.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

/// @notice Stand of the Euler and Fluid fork tests: a fork on the brief's pinned block, ProdReader2 built from the
///         chain's deploy config exactly as DeployProdReader2 builds it, and a Protector holding the chain's tokens.
abstract contract EulerFluidForkBase is ProtectorTestBase {
    struct Call {
        address target;
        uint256 value;
        bytes data;
    }

    // Fork blocks of the brief (27.10.2026, Alchemy RPC from .env).
    uint256 internal constant ETHEREUM_BLOCK = 26286000;
    uint256 internal constant ARBITRUM_BLOCK = 518850000;
    uint256 internal constant BASE_BLOCK = 53173000;
    uint256 internal constant POLYGON_BLOCK = 96286000;

    // Tokens: issuer/bridge addresses, the same ones the Fluid API and euler-labels vaults report as assets.
    // Feeds: Chainlink proxies from reference-data-directory.vercel.app/feeds-<chain>.json (description() checked
    // on the pinned blocks); Arbitrum and Base WETH/USDC feeds are the DeploymentConfigV2 template ones.
    address internal constant ETH_USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address internal constant ETH_WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address internal constant ETH_CBBTC = 0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf;
    address internal constant ETH_USDC_FEED = 0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6; // USDC / USD
    address internal constant ETH_WETH_FEED = 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419; // ETH / USD
    address internal constant ETH_CBBTC_FEED = 0x2665701293fCbEB223D11A08D826563EDcCE423A; // cbBTC / USD

    address internal constant ARB_WBTC = 0x2f2a2543B76A4166549F7aaB2e75Bef0aefC5B0f;
    address internal constant ARB_WSTETH = 0x5979D7b546E38E414F7E9822514be443A4800529;
    address internal constant ARB_WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant ARB_USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant ARB_USDT = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;
    address internal constant ARB_WBTC_FEED = 0xd0C7101eACbB49F3deCcCc166d238410D6D46d57; // WBTC / USD
    address internal constant ARB_WSTETH_FEED = 0xb523AE262D20A936BC152e6023996e46FDC2A95D; // WSTETH / ETH
    address internal constant ARB_WETH_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612; // ETH / USD
    address internal constant ARB_USDC_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3; // USDC / USD
    address internal constant ARB_USDT_FEED = 0x3f3f5dF88dC9F13eac63DF89EC16ef6e7E25DdE7; // USDT / USD

    address internal constant BASE_CBETH = 0x2Ae3F1Ec7F1F5012CFEab0185bfc7aa3cf0DEc22;
    address internal constant BASE_WETH = 0x4200000000000000000000000000000000000006;
    address internal constant BASE_USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address internal constant BASE_WSTETH = 0xc1CBa3fCea344f92D9239c08C0568f6F2F0ee452;
    address internal constant BASE_CBBTC = 0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf;
    address internal constant BASE_CBETH_FEED = 0xd7818272B9e248357d13057AAb0B417aF31E817d; // CBETH / USD
    address internal constant BASE_WETH_FEED = 0x71041dddad3595F9CEd3DcCFBe3D1F4b0a16Bb70; // ETH / USD
    address internal constant BASE_USDC_FEED = 0x7e860098F58bBFC8648a4311b374B1D669a2bc6B; // USDC / USD
    address internal constant BASE_WSTETH_FEED = 0x43a5C292A453A3bF3606fa856197f09D7B74251a; // WSTETH / ETH
    address internal constant BASE_CBBTC_FEED = 0x07DA0E54543a844a80ABE69c8A12F22B3aA59f9D; // cbBTC / USD

    // Polygon: native POL is accounted through WPOL (owner decision 56), the Protector's native_wrapper; the ETH bridge
    // `weth` is the real WETH with the ETH / USD feed (decision 190).
    address internal constant POL_WPOL = 0x0d500B1d8E8eF31E21C99d1Db9A6444d3ADf1270;
    address internal constant POL_WBTC = 0x1BFD67037B42Cf73acF2047067bd4F2C47D9BfD6;
    address internal constant POL_USDC = 0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359;
    address internal constant POL_WETH = 0x7ceB23fD6bC0adD59E62ac25578270cFf1b9f619;
    address internal constant POL_WPOL_FEED = 0xAB594600376Ec9fD91F8e885dADF0CE036862dE0; // MATIC / USD
    address internal constant POL_WBTC_FEED = 0xDE31F8bFBD8c84b5360CFACCa3539B938dd78ae6; // WBTC / USD
    address internal constant POL_USDC_FEED = 0xfE4A8cc5b5B2366C1B58Bea3858e81843581b2F7; // USDC / USD
    address internal constant POL_WETH_FEED = 0xF9680D99D6C9589e2a93a78A04A279e509205945; // ETH / USD

    ProdReader2 internal reader;

    function _setUpEthereum() internal {
        _forkWithReader("ALCHEMY_ETHEREUM_URL", ETHEREUM_BLOCK);
        Config memory config = _baseConfig(ETH_WETH, ETH_WETH, ETH_USDC);
        config.tokens = new TokenConfig[](3);
        config.tokens[0] = _tokenConfig(ETH_USDC, ETH_USDC_FEED, true);
        config.tokens[1] = _tokenConfig(ETH_WETH, ETH_WETH_FEED, true);
        config.tokens[2] = _tokenConfig(ETH_CBBTC, ETH_CBBTC_FEED, true);
        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);
    }

    function _setUpArbitrum() internal {
        _forkWithReader("ALCHEMY_ARBITRUM_URL", ARBITRUM_BLOCK);
        Config memory config = DeploymentConfigV2.getArbitrumMainnetConfig();
        _applyStand(config, ARB_WETH);
        config.tokens = new TokenConfig[](5);
        config.tokens[0] = _tokenConfig(ARB_WBTC, ARB_WBTC_FEED, true);
        config.tokens[1] = _tokenConfig(ARB_WSTETH, ARB_WSTETH_FEED, false);
        config.tokens[2] = _tokenConfig(ARB_WETH, ARB_WETH_FEED, true);
        config.tokens[3] = _tokenConfig(ARB_USDC, ARB_USDC_FEED, true);
        config.tokens[4] = _tokenConfig(ARB_USDT, ARB_USDT_FEED, true);
        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);
    }

    function _setUpBase() internal {
        _forkWithReader("ALCHEMY_BASE_URL", BASE_BLOCK);
        Config memory config = DeploymentConfigV2.getBaseMainnetConfig();
        _applyStand(config, BASE_WETH);
        config.tokens = new TokenConfig[](5);
        config.tokens[0] = _tokenConfig(BASE_CBETH, BASE_CBETH_FEED, true);
        config.tokens[1] = _tokenConfig(BASE_WETH, BASE_WETH_FEED, true);
        config.tokens[2] = _tokenConfig(BASE_USDC, BASE_USDC_FEED, true);
        config.tokens[3] = _tokenConfig(BASE_WSTETH, BASE_WSTETH_FEED, false);
        config.tokens[4] = _tokenConfig(BASE_CBBTC, BASE_CBBTC_FEED, true);
        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);
    }

    function _setUpPolygon() internal {
        _forkWithReader("ALCHEMY_POLYGON_URL", POLYGON_BLOCK);
        Config memory config = _baseConfig(POL_USDC, POL_WPOL, POL_USDC);
        config.tokens = new TokenConfig[](4);
        config.tokens[0] = _tokenConfig(POL_WPOL, POL_WPOL_FEED, true);
        config.tokens[1] = _tokenConfig(POL_WBTC, POL_WBTC_FEED, true);
        config.tokens[2] = _tokenConfig(POL_USDC, POL_USDC_FEED, true);
        config.tokens[3] = _tokenConfig(POL_WETH, POL_WETH_FEED, true);
        config.weth = IERC20Extended(POL_WETH);
        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);
    }

    function _forkWithReader(string memory rpcEnv, uint256 blockNumber) internal {
        vm.createSelectFork(vm.envString(rpcEnv), blockNumber);
        ProdReader2DeploymentConfig.ProdReader2Config memory c =
            ProdReader2DeploymentConfig.getConfigByChainId(block.chainid);
        reader = new ProdReader2(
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
            c.gmxRouter,
            c.gmxApprovalRouter
        );
    }

    /// @dev Limits and fees of the DeploymentConfigV2 templates, for chains that have no template.
    function _baseConfig(address mainToken, address weth, address usdc) internal view returns (Config memory config) {
        config.accumulated_decrease_expiry_seconds = 1 days;
        config.accumulated_decrease_limit = 5e16;
        config.action_balance_delta_limit = 1e16;
        config.action_balance_rounding_limit = 1e15;
        config.max_mt_total_tvl = 100000 ether;
        config.hwm_fee_proportion = 5000;
        config.hwm_fee = 1500;
        config.exit_fee = 10;
        config.regular_hwm_fee_cooldown_seconds = 30 days;
        config.native_wrapper = IERC20Extended(weth);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(usdc);
        _applyStand(config, mainToken);
    }

    function _applyStand(Config memory config, address mainToken) internal view {
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(mainToken);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[READER_INDEX] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[READER_INDEX] = bytes32(type(uint256).max);
    }

    function _tokenConfig(address token, address feed, bool isUsdDenominated)
        internal
        view
        returns (TokenConfig memory)
    {
        return TokenConfig({
            token: IERC20Extended(token),
            token_decimals: IERC20Extended(token).decimals(),
            price_feed: IChainlinkAggregator(feed),
            heartbeat_minutes: type(uint16).max,
            feed_decimals: IChainlinkAggregator(feed).decimals(),
            is_usd_denominated: isUsdDenominated,
            is_synthetic: false
        });
    }

    function _run(ProtocolAction memory action) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = action;
        _run(actions);
    }

    function _run(ProtocolAction[] memory actions) internal {
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function _action(uint8 slot, bytes memory data, address approvedToken, uint256 approvedAmount, uint256 value)
        internal
        pure
        returns (ProtocolAction memory action)
    {
        action.reader_index = READER_INDEX;
        action.contract_index = slot;
        action.native_value = value;
        action.data = data;
        action.approved_tokens = new IERC20Extended[](approvedToken == address(0) ? 0 : 1);
        action.approved_amounts = new uint256[](approvedToken == address(0) ? 0 : 1);
        if (approvedToken != address(0)) {
            action.approved_tokens[0] = IERC20Extended(approvedToken);
            action.approved_amounts[0] = approvedAmount;
        }
    }

    function _nav() internal view returns (int256) {
        return protector.getMainTokenTotalBalance();
    }

    /// @notice NAV after the Protector itself makes the given protocol calls, outside DFP: the independent estimate
    ///         of what an exit through the protocol really returns. State is rolled back.
    function _navAfterCalls(Call[] memory calls) internal returns (int256 nav) {
        uint256 snapshot = vm.snapshotState();
        for (uint256 i; i < calls.length; i++) {
            vm.prank(address(protector));
            (bool ok, bytes memory result) = calls[i].target.call{value: calls[i].value}(calls[i].data);
            if (!ok) {
                assembly ("memory-safe") {
                    revert(add(result, 32), mload(result))
                }
            }
        }
        nav = protector.getMainTokenTotalBalance();
        vm.revertToState(snapshot);
    }

    function _approveCall(address token, address spender) internal pure returns (Call memory) {
        return Call(token, 0, abi.encodeWithSignature("approve(address,uint256)", spender, type(uint256).max));
    }
}
