// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {IComet} from "../../src/interfaces/compound/IComet.sol";
import {ICurveMetaRegistry} from "../../src/interfaces/curve/ICurveMetaRegistry.sol";
import {maintenanceReaderDev} from "../../src/protocolReaders/maintenanceReaderDev.sol";
import {ProdReader1} from "../../src/protocolReaders/ProdReader1.sol";
import {ProdReader2} from "../../src/protocolReaders/ProdReader2.sol";

contract ProdReaderMaintenanceWrapperTest is Test {
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant USDT = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;
    address internal constant WETH_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant USDC_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant USDT_FEED = 0x3f3f5dF88dC9F13eac63DF89EC16ef6e7E25DdE7;

    address internal constant COMPOUND_COMET = 0x9c4ec768c28520B50860ea7a15bd7213a9fF58bf;
    address internal COMPOUND_CONFIGURATOR = ProtocolAddressesConfig.getArbitrumMainnetConfig().compoundConfigurator;
    address internal COMPOUND_REWARDS = ProtocolAddressesConfig.getArbitrumMainnetConfig().compoundRewards;

    address internal constant CURVE_STABLE_NG_POOL = 0x49b720F1Aab26260BEAec93A7BeB5BF2925b2A8F;
    address internal CURVE_META_REGISTRY = ProtocolAddressesConfig.getArbitrumMainnetConfig().curveMetaRegistry;
    address internal CURVE_STABLESWAP_NG_FACTORY =
        ProtocolAddressesConfig.getArbitrumMainnetConfig().curveStableswapNgFactory;

    uint8 internal constant READER_INDEX = 0;
    uint8 internal constant WETH_INDEX = 0;
    uint8 internal constant USDC_INDEX = 1;
    uint8 internal constant COMPOUND_COMET_INDEX = 21;
    uint8 internal constant CURVE_POOL_INDEX = 10;

    uint256 internal constant ACTION_BALANCE_DELTA_LIMIT = 5e16;
    bytes4 internal constant CURVE_ADD_LIQUIDITY_DYNAMIC_SELECTOR = bytes4(keccak256("add_liquidity(uint256[],uint256)"));

    address internal PILOT = makeAddr("pilot");
    address internal PLATFORM = makeAddr("platform");

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"));
    }

    function test_ProdReader1BehindWrapper_CompoundSupply() external {
        ProdReader1 prodReader = new ProdReader1(
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            COMPOUND_CONFIGURATOR,
            COMPOUND_REWARDS,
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
            address(0)
        );
        maintenanceReaderDev wrapper = new maintenanceReaderDev(address(this), true);
        wrapper.changeReaderImplementation(IProtocolReaderV2(address(prodReader)));
        ProtectorV2 protector = new ProtectorV2(_buildConfig(IProtocolReaderV2(address(wrapper))));

        uint256 supplyAmount = 0.2 ether;
        deal(WETH, address(protector), supplyAmount);

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(WETH);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = supplyAmount;

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(COMPOUND_COMET_INDEX), abi.encode(COMPOUND_COMET)),
            relative_amount_slot_indexes: new bytes(0)
        });
        actions[1] = ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: COMPOUND_COMET_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IComet.supply.selector, WETH, supplyAmount),
            relative_amount_slot_indexes: new bytes(0)
        });

        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(
            protector.reader_data(IProtocolReaderV2(address(wrapper)), COMPOUND_COMET_INDEX), abi.encode(COMPOUND_COMET)
        );

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            IProtocolReaderV2(address(wrapper)).getTokenBalances(protector, _readerFlags(protector));

        assertEq(_findAmountByTokenIndex(protector, tokens, amounts, isDebt, WETH_INDEX), int256(supplyAmount));
        assertEq(IERC20Extended(WETH).allowance(address(protector), COMPOUND_COMET), 0);
    }

    function test_ProdReader2BehindWrapper_CurveAddLiquidity() external {
        ProdReader2 prodReader = new ProdReader2(
            CURVE_META_REGISTRY,
            CURVE_STABLESWAP_NG_FACTORY,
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
            address(0)
        );
        maintenanceReaderDev wrapper = new maintenanceReaderDev(address(this), true);
        wrapper.changeReaderImplementation(IProtocolReaderV2(address(prodReader)));
        ProtectorV2 protector = new ProtectorV2(_buildConfig(IProtocolReaderV2(address(wrapper))));

        uint256 amount = 100 * 1e6;
        deal(USDC, address(protector), amount);
        deal(USDT, address(protector), amount);

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = amount;
        amounts[1] = amount;

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](2);
        approvedTokens[0] = IERC20Extended(USDC);
        approvedTokens[1] = IERC20Extended(USDT);
        uint256[] memory approvedAmounts = new uint256[](2);
        approvedAmounts[0] = amount;
        approvedAmounts[1] = amount;

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(CURVE_POOL_INDEX), abi.encode(CURVE_STABLE_NG_POOL)),
            relative_amount_slot_indexes: new bytes(0)
        });
        actions[1] = ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: CURVE_POOL_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(CURVE_ADD_LIQUIDITY_DYNAMIC_SELECTOR, amounts, 0),
            relative_amount_slot_indexes: new bytes(0)
        });

        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        IERC20Extended lpToken = IERC20Extended(ICurveMetaRegistry(CURVE_META_REGISTRY).get_lp_token(CURVE_STABLE_NG_POOL));
        assertGt(lpToken.balanceOf(address(protector)), 0);

        (IERC20Extended[] memory tokens, uint256[] memory balances, bool[] memory isDebt) =
            IProtocolReaderV2(address(wrapper)).getTokenBalances(protector, _readerFlags(protector));

        assertGt(_findAmountByTokenIndex(protector, tokens, balances, isDebt, USDC_INDEX), 0);
        assertEq(IERC20Extended(USDC).allowance(address(protector), CURVE_STABLE_NG_POOL), 0);
        assertEq(IERC20Extended(USDT).allowance(address(protector), CURVE_STABLE_NG_POOL), 0);
    }

    function _buildConfig(IProtocolReaderV2 protocolReader) internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(WETH);
        config.action_lock_seconds = 1;
        config.action_balance_delta_limit = ACTION_BALANCE_DELTA_LIMIT;
        config.tokens = new TokenConfig[](3);
        config.tokens[WETH_INDEX] = _buildTokenConfig(WETH, WETH_FEED);
        config.tokens[USDC_INDEX] = _buildTokenConfig(USDC, USDC_FEED);
        config.tokens[2] = _buildTokenConfig(USDT, USDT_FEED);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = protocolReader;
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.native_wrapper = IERC20Extended(WETH);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(USDC);
    }

    function _buildTokenConfig(address token, address priceFeed) internal view returns (TokenConfig memory) {
        return TokenConfig({
            token: IERC20Extended(token),
            token_decimals: IERC20Extended(token).decimals(),
            price_feed: IChainlinkAggregator(priceFeed),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(priceFeed).decimals(),
            is_usd_denominated: true,
            is_synthetic: false
        });
    }

    function _readerFlags(ProtectorV2 protector) internal view returns (bytes32) {
        return bytes32(protector.reader_data(protector.getProtocolReader(READER_INDEX), type(uint8).max));
    }

    function _findAmountByTokenIndex(
        ProtectorV2 protector,
        IERC20Extended[] memory tokens,
        uint256[] memory amounts,
        bool[] memory isDebt,
        uint8 tokenIndex
    ) internal view returns (int256 total) {
        IERC20Extended token = protector.getToken(tokenIndex).token;
        for (uint256 i; i < tokens.length; i++) {
            if (tokens[i] != token) continue;
            if (isDebt[i]) total -= int256(amounts[i]);
            else total += int256(amounts[i]);
        }
    }
}
