// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {IMorphoStaticTyping, IMorphoBase, Id, MarketParams} from "../../../src/interfaces/morpho/IMorphoMarket.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

contract MorphoFlashLoanTest is ProtectorTestBase {
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;

    address internal constant WETH_FEED = 0x71041dddad3595F9CEd3DcCFBe3D1F4b0a16Bb70;
    address internal constant USDC_FEED = 0x7e860098F58bBFC8648a4311b374B1D669a2bc6B;

    address internal constant MORPHO_MARKET_ORACLE_WETH_USDC = 0xFEa2D58cEfCb9fcb597723c6bAE66fFE4193aFE4;
    address internal constant MORPHO_MARKET_IRM = 0x46415998764C29aB2a25CbeA6254146D50D22687;
    uint256 internal constant MORPHO_MARKET_LLTV = 860000000000000000;

    address internal MORPHO_BLUE = ProtocolAddressesConfig.getBaseMainnetConfig().morphoMarket;
    address internal PANCAKE_UNIVERSAL_ROUTER = ProtocolAddressesConfig.getBaseMainnetConfig().pancakeUniversalRouter;
    address internal PANCAKE_PERMIT2 = ProtocolAddressesConfig.getBaseMainnetConfig().pancakePermit2;

    uint8 internal constant WETH_INDEX = 0;
    uint8 internal constant USDC_INDEX = 1;
    uint8 internal constant TOKEN_COUNT = 2;
    uint8 internal constant PANCAKE_SWAP_INDEX = 7;
    uint8 internal constant PANCAKE_PERMIT_INDEX = 8;
    uint8 internal constant MORPHO_MARKET_INDEX = 29;
    uint8 internal constant MORPHO_FLASH_LOAN_INDEX = 6;

    uint256 internal constant OWN_WETH = 0.01 ether;
    uint24 internal constant PANCAKE_V3_FEE = 500;
    uint256 internal constant TEST_ACTION_BALANCE_DELTA_LIMIT = 1e17;
    uint256 internal constant TEST_ACCUMULATED_DECREASE_LIMIT = 1e17;

    uint256 internal constant WETH_FULL_BALANCE_PLACEHOLDER = (uint256(TOKEN_COUNT + WETH_INDEX) << 64) | 1e18;
    uint8 internal constant SUPPLY_COLLATERAL_ASSETS_SLOT = 5;

    ProdReader1 internal reader;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_BASE_URL"));

        reader = new ProdReader1(
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            MORPHO_BLUE,
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            PANCAKE_UNIVERSAL_ROUTER,
            PANCAKE_PERMIT2,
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

    function test_PerformMultipleActions_MorphoFlashLoanOpensLeveragedPosition() external {
        deal(WETH, address(protector), OWN_WETH);

        Id marketId = Id.wrap(
            keccak256(abi.encode(USDC, WETH, MORPHO_MARKET_ORACLE_WETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV))
        );

        uint256 flashUsdc = OWN_WETH * uint256(IChainlinkAggregator(WETH_FEED).latestAnswer()) / 1e20;

        uint256 tvlBefore = uint256(protector.getMainTokenTotalBalance());

        ProtocolAction[] memory nested = new ProtocolAction[](3);
        nested[0] = _pancakeV3Swap(USDC, PANCAKE_V3_FEE, WETH, flashUsdc);
        nested[1] = _morphoSupplyCollateral(
            MORPHO_MARKET_INDEX, USDC, WETH, MORPHO_MARKET_ORACLE_WETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV, WETH_FULL_BALANCE_PLACEHOLDER
        );
        nested[1].approved_amounts[0] = type(uint256).max;
        nested[1].relative_amount_slot_indexes = bytes.concat(bytes1(SUPPLY_COLLATERAL_ASSETS_SLOT));
        nested[2] = _morphoBorrow(
            MORPHO_MARKET_INDEX, USDC, WETH, MORPHO_MARKET_ORACLE_WETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV, flashUsdc
        );

        ProtocolAction[] memory actions = new ProtocolAction[](6);
        actions[0] = _activateContract(MORPHO_MARKET_INDEX, abi.encode(Id.unwrap(marketId)));
        actions[1] = _activateContract(MORPHO_FLASH_LOAN_INDEX, hex"00");
        actions[2] = _activateContract(PANCAKE_PERMIT_INDEX, hex"00");
        actions[3] = _activateContract(PANCAKE_SWAP_INDEX, hex"00");
        actions[4] = _pancakePermit2Approve(USDC, PANCAKE_UNIVERSAL_ROUTER, flashUsdc);
        actions[5] = _morphoFlashLoan(USDC, flashUsdc, nested);

        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        (, uint128 borrowShares, uint128 collateral) =
            IMorphoStaticTyping(MORPHO_BLUE).position(marketId, address(protector));

        assertGt(collateral, OWN_WETH * 19 / 10);
        assertGt(borrowShares, 0);
        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(USDC).allowance(address(protector), MORPHO_BLUE), 0);
        assertEq(IERC20Extended(USDC).allowance(address(protector), PANCAKE_PERMIT2), 0);

        uint256 tvlAfter = uint256(protector.getMainTokenTotalBalance());
        assertGt(tvlAfter, tvlBefore * (1e18 - TEST_ACTION_BALANCE_DELTA_LIMIT) / 1e18);
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getBaseMainnetConfig();
        config.action_lock_seconds = 1;
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(WETH);
        config.tokens = new TokenConfig[](TOKEN_COUNT);
        config.tokens[WETH_INDEX] = _buildTokenConfig(WETH, WETH_FEED);
        config.tokens[USDC_INDEX] = _buildTokenConfig(USDC, USDC_FEED);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.action_balance_delta_limit = TEST_ACTION_BALANCE_DELTA_LIMIT;
        config.accumulated_decrease_limit = TEST_ACCUMULATED_DECREASE_LIMIT;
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

    // --- Morpho actions ---

    function _morphoFlashLoan(address token, uint256 amount, ProtocolAction[] memory nested)
        internal
        pure
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(token);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: MORPHO_FLASH_LOAN_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                IMorphoBase.flashLoan.selector, token, amount, abi.encodeCall(ProtectorV2.performCallbackActions, (nested))
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _morphoSupplyCollateral(
        uint8 marketIndex,
        address loanToken,
        address collateralToken,
        address oracle,
        address irm,
        uint256 lltv,
        uint256 assets
    ) internal view returns (ProtocolAction memory) {
        MarketParams memory marketParams =
            MarketParams({loanToken: loanToken, collateralToken: collateralToken, oracle: oracle, irm: irm, lltv: lltv});

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(collateralToken);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = assets;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: marketIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                IMorphoBase.supplyCollateral.selector, marketParams, assets, address(protector), bytes("")
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _morphoBorrow(
        uint8 marketIndex,
        address loanToken,
        address collateralToken,
        address oracle,
        address irm,
        uint256 lltv,
        uint256 assets
    ) internal view returns (ProtocolAction memory) {
        MarketParams memory marketParams =
            MarketParams({loanToken: loanToken, collateralToken: collateralToken, oracle: oracle, irm: irm, lltv: lltv});

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: marketIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                IMorphoBase.borrow.selector, marketParams, assets, uint256(0), address(protector), address(protector)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    // --- Pancake actions ---

    function _pancakePermit2Approve(address token, address spender, uint256 amount)
        internal
        view
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: PANCAKE_PERMIT_INDEX,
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

    function _pancakeV3Swap(address tokenIn, uint24 fee, address tokenOut, uint256 amountIn)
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
            contract_index: PANCAKE_SWAP_INDEX,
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
