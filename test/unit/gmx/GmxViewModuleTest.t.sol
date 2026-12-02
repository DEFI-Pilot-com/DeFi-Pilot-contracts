// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorExtension, ProtectorV2, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {ProtectorBridgeV1} from "../../../src/libraries/protector-viewer/ProtectorBridge.sol";
import {ProtocolModuleResult} from "../../../src/libraries/protector-viewer/IProtocolViewModule.sol";
import {GmxViewModule} from "../../../src/libraries/protector-viewer/protocol-modules/GmxViewModule.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";
import {MainTokenKind, ProtectorParams} from "../../helpers/MockProtectorTestBase.sol";
import {GmxTestBase} from "./GmxTestBase.sol";

/// @notice GmxViewModule over the mock GMX stand: the module values the position itself and compares its fold with
///         the reader's report (matchesReader); the fold must agree with gmxLibrary wei for wei.
contract GmxViewModuleTest is GmxTestBase {
    uint8 internal constant STETH_SLOT = 227;

    ProtectorBridgeV1 internal bridge;
    GmxViewModule internal module;

    function setUp() public override {
        super.setUp();
        bridge = new ProtectorBridgeV1(address(0));
        module = new GmxViewModule(address(bridge));
    }

    function test_Describe_GmFoldMatchesReader() external {
        _giveGm(gmEth, 3000e18);

        ProtocolModuleResult memory result = module.describe(address(protector), false, address(0));

        assertTrue(result.readerFound, "GmxLibrary found in ProdReader2");
        assertTrue(result.ok);
        assertTrue(result.matchesReader, "module fold equals the reader report");
    }

    function test_ModuleKeyAndInfo() external view {
        (string memory name, string memory version) = module.moduleInfo();

        assertEq(module.moduleKey(), bytes32("gmx"));
        assertEq(name, "GmxViewModule");
        assertEq(version, "1.3.0");
    }

    /// @dev The BTC/USD market's index is the synthetic BTC of the aux registry: both sides price it as the main
    ///      token times the aux rate.
    function test_Describe_GmOfAuxIndexMarketMatchesReader() external {
        _giveGm(gmBtc, 3000e18);
        assertEq(_reported(address(weth)), 0.9e18, "the reader folds 0.9 WETH");

        ProtocolModuleResult memory result = module.describe(address(protector), false, address(0));

        assertTrue(result.matchesReader, "module fold equals the reader report");
    }

    /// @dev Pending requests at plain fees (no price impact): the deposit stays in its input tokens net of the
    ///      deposit and withdrawal fees, the withdrawal is valued like GM; both sides agree.
    function test_Describe_PendingDepositAndWithdrawalMatchReader() external {
        _setFeeFactors(address(gmEth), 7e26, 1e27);
        _addDeposit(keccak256("deposit"), address(gmEth), address(weth), address(usdc), 1e18, 3000e6);
        _addWithdrawal(keccak256("withdrawal"), address(gmEth), 3000e18);

        ProtocolModuleResult memory result = module.describe(address(protector), false, address(0));

        assertTrue(result.matchesReader, "module fold equals the reader report");
        assertEq(result.positions.length, 2, "ETH and BTC slots");
    }

    /// @dev gmxLibrary values a pending deposit at the lower of its fee-net amounts and the GM the GMX reader quotes
    ///      for it, so a negative price impact (here 2% of the deposit) lowers the report to 0.98 x 0.999 of the
    ///      amounts. Since module 1.3.0 (f9e46978) the module takes the same lower value.
    function test_Describe_PendingDepositWithNegativeImpactMatchesReader() external {
        _setFeeFactors(address(gmEth), 0, 1e27);
        gmxReader.setDepositImpactFactor(address(gmEth), -0.02e30);
        _addDeposit(keccak256("deposit"), address(gmEth), address(weth), address(usdc), 1e18, 3000e6);
        assertApproxEqAbs(_reported(address(weth)), 0.97902e18, 1e6, "the reader: 1 WETH x 0.98 x 0.999");

        ProtocolModuleResult memory result = module.describe(address(protector), false, address(0));

        assertTrue(result.matchesReader, "module fold equals the reader report");
    }

    /// @dev R-GMX-5 is fixed in gmxLibrary: GM is priced at the lower of the prices with the withdrawal and the
    ///      traders' PnL cap. The module promises the reader's valuation wei for wei, so with traders' profit above
    ///      the withdrawal cap (pool 600k USD: 510k with the 30% cap, 450k with the 60% one) it must also fold 0.75
    ///      WETH, not 0.85.
    function test_Describe_GmFoldMatchesReaderWhenTradersProfitAboveWithdrawalCap() external {
        bytes32 maxPnlFactor = keccak256(abi.encode("MAX_PNL_FACTOR"));
        bytes32 forWithdrawals = keccak256(abi.encode("MAX_PNL_FACTOR_FOR_WITHDRAWALS"));
        bytes32 forTraders = keccak256(abi.encode("MAX_PNL_FACTOR_FOR_TRADERS"));
        dataStore.setUint(keccak256(abi.encode(maxPnlFactor, forWithdrawals, address(gmEth), true)), 0.3e30);
        dataStore.setUint(keccak256(abi.encode(maxPnlFactor, forTraders, address(gmEth), true)), 0.6e30);
        gmxReader.setTraderPnl(address(gmEth), 150_000e30, 0);
        _giveGm(gmEth, 3000e18);
        assertEq(_reported(address(weth)), 0.75e18, "the reader folds 0.75 WETH");

        ProtocolModuleResult memory result = module.describe(address(protector), false, address(0));

        assertTrue(result.matchesReader, "module fold equals the reader report");
    }

    /// @dev M11, fixed in master: the module bridges an ETH-denominated feed through the WETH entry and folds GM into
    ///      the wrapped native, as the reader does. In an Avalanche basket (WAVAX 25 USD native, WETH 3000 USD) the
    ///      stETH market is priced through WETH and both sides agree.
    function test_Describe_EthFeedBridgedThroughWethOnNativeOtherThanWeth() external {
        MockToken wavax = new MockToken("Wrapped AVAX", "WAVAX", 18, false);
        TokenConfig[] memory tokens = new TokenConfig[](4);
        tokens[0] = _buildTokenConfig(weth, wethFeed);
        tokens[1] = _buildTokenConfig(usdc, usdcFeed);
        tokens[2] = _buildTokenConfig(steth, stethFeed);
        tokens[2].feed_decimals = 18;
        tokens[2].is_usd_denominated = false;
        tokens[3] = _buildTokenConfig(wavax, new MockPriceFeed(25e8, 8));
        for (uint256 i = 1; i < tokens.length; i++) {
            for (uint256 j = i; j > 0 && address(tokens[j].token) < address(tokens[j - 1].token); j--) {
                (tokens[j], tokens[j - 1]) = (tokens[j - 1], tokens[j]);
            }
        }
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(reader));
        bytes32[] memory permissions = new bytes32[](1);
        permissions[0] = bytes32(type(uint256).max);
        ProtectorParams memory params;
        params.main_token_kind = MainTokenKind.WETH;
        params.max_mt_total_tvl = type(uint256).max;
        Config memory config = _buildConfig(params, readers, permissions);
        config.tokens = tokens;
        config.native_wrapper = IERC20Extended(address(wavax));
        config.weth = IERC20Extended(address(weth));
        config.action_lock_seconds = 1;
        ProtectorV2 avaxProtector = new ProtectorV2(config);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(avaxProtector))).toggleActiveState("");
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activate(0, STETH_SLOT, abi.encode(address(gmSteth)));
        vm.prank(PILOT);
        avaxProtector.performMultipleActions(actions, "");
        vm.prank(LP_HOLDER);
        gmSteth.transfer(address(avaxProtector), 3600e18);

        ProtocolModuleResult memory result = module.describe(address(avaxProtector), false, address(0));

        assertTrue(result.readerFound);
        assertTrue(result.matchesReader, "module fold equals the reader report");
        assertEq(result.positions.length, 1);
    }
}
