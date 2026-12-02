// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType} from "../../../src/ProtectorV2.sol";
import {IMorphoBase, Id, MarketParams, Market, Position} from "../../../src/interfaces/morpho/IMorphoMarket.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {MorphoMarketLibrary} from "../../../src/protocolReaders/morphoMarketLibrary.sol";
import {MorphoEarnLibrary} from "../../../src/protocolReaders/morphoEarnLibrary.sol";
import {MorphoTestBase} from "./MorphoTestBase.sol";
import {MockMorphoBlue, MockUtilizationIrm, MockVaultV2} from "./MorphoMocks.sol";

/// @notice Health check of Morpho Blue borrow and withdrawCollateral calldata (minimum liquidation HF 1.05) on the
///         mocked Arbitrum USDC/WETH market. Expected verdicts follow Morpho._isHealthy: the borrow shares valued
///         up at the totals after the call (SharesMathLib, virtual 1e6 shares and 1 asset, interest accrued with
///         the three-term Taylor series first) against collateral x oracle price / 1e36 x LLTV. The oracle prices
///         WETH at 2 000 USDC, LLTV is 86 %.
contract MorphoHealthFactorTest is MorphoTestBase {
    address internal constant MORPHO_IRM = 0x66F30587FB8D4206918deb78ecA7d5eBbafD06DA;
    address internal constant ORACLE_WETH_USD = 0x282FEB10549fde52bD61A6979424Ddf18A4971A2;
    uint256 internal constant LLTV = 860000000000000000;
    Id internal constant USDC_WETH_MARKET = Id.wrap(0xca83d02be579485cc10945c9597a6141e772f1cf0e0aa28d09a327b6cbd8642c);

    MockMorphoBlue internal morpho;
    MarketParams internal params = MarketParams(USDC, WETH, ORACLE_WETH_USD, MORPHO_IRM, LLTV);

    function setUp() external {
        morpho = new MockMorphoBlue();
        vm.etch(MORPHO_IRM, address(new MockUtilizationIrm()).code);
        _deployMockStand(address(morpho), address(0));
        morpho.setMarket(
            USDC_WETH_MARKET, params, Market(2000e6, 2000e12, 1000e6, 1000e12, uint128(block.timestamp), 0)
        );
        _activate(MORPHO_MARKET_INDEX, abi.encode(USDC_WETH_MARKET));
        vm.etch(ORACLE_WETH_USD, hex"00");
        vm.mockCall(ORACLE_WETH_USD, abi.encodeWithSignature("price()"), abi.encode(2000e24));
    }

    /// @dev 10 WETH: 20 000 USDC x 86 % = 17 200 USDC of max borrow, so HF 1.05 allows 16 380.9524 USDC.
    function test_Borrow_ByAssetsAllowedDownToHealthFactor105() external {
        morpho.setPosition(USDC_WETH_MARKET, address(protector), Position(0, 0, 10 ether));

        _assertAllowed(_borrow(16_380.95e6, 0));
        _assertRefused(_borrow(16_380.96e6, 0));
    }

    function test_Borrow_BySharesAllowedDownToHealthFactor105() external {
        morpho.setPosition(USDC_WETH_MARKET, address(protector), Position(0, 0, 10 ether));

        _assertAllowed(_borrow(0, 16_380.95e12));
        _assertRefused(_borrow(0, 16_380.96e12));
    }

    function test_Borrow_WithoutCollateralRefused() external {
        morpho.setPosition(USDC_WETH_MARKET, address(protector), Position(0, 500e12, 0));

        _assertRefused(_borrow(1, 0));
    }

    /// @dev 500 USDC of debt shares. With no time elapsed 15 880.9524 USDC more fit. After 100 000 s at
    ///      1e12 per second (half the full-utilization rate of 2e12) the market accrues 105.1667 USDC of interest,
    ///      the position owes 552.5833 USDC, and only 15 828.3690 USDC more fit.
    function test_Borrow_InterestAccruedSinceTheLastUpdateCounted() external {
        morpho.setPosition(USDC_WETH_MARKET, address(protector), Position(0, 500e12, 10 ether));
        MockUtilizationIrm(MORPHO_IRM).setRateAtFullUtilization(USDC_WETH_MARKET, 2e12);
        _assertAllowed(_borrow(15_828.37e6, 0));
        _assertRefused(_borrow(15_880.96e6, 0));

        vm.warp(block.timestamp + 100_000);
        _assertAllowed(_borrow(15_828.36e6, 0));
        _assertRefused(_borrow(15_828.37e6, 0));
    }

    /// @dev 10 000 USDC of debt needs 10 500 / (2 000 x 0.86) = 6.10465 WETH, so at most 3.89535 WETH can leave.
    function test_WithdrawCollateral_AllowedDownToHealthFactor105() external {
        morpho.setMarket(
            USDC_WETH_MARKET, params, Market(40_000e6, 40_000e12, 20_000e6, 20_000e12, uint128(block.timestamp), 0)
        );
        morpho.setPosition(USDC_WETH_MARKET, address(protector), Position(0, 10_000e12, 10 ether));

        _assertAllowed(_withdrawCollateral(3.8953 ether));
        _assertRefused(_withdrawCollateral(3.8954 ether));
        _assertRefused(_withdrawCollateral(10 ether + 1));
    }

    function test_WithdrawCollateral_WithoutDebtAllowedInFull() external {
        morpho.setPosition(USDC_WETH_MARKET, address(protector), Position(0, 0, 10 ether));

        _assertAllowed(_withdrawCollateral(10 ether));
    }

    /// @dev The reader cuts calldata shorter than a selector before routing; both Morpho libraries refuse it on their
    ///      own too (called directly, the library reads the slot this test holds as a reader).
    function test_GetActionTypeByCalldata_CalldataShorterThanASelectorRefusedByTheLibraries() external {
        (ActionType marketType,,) = MorphoMarketLibrary.getActionTypeByCalldata(
            protector, hex"50d8cd", address(morpho), MORPHO_MARKET_INDEX, false
        );
        assertEq(uint8(marketType), uint8(ActionType.NOT_ALLOWED));

        MockVaultV2 vault = new MockVaultV2();
        vault.setAsset(USDC);
        vm.mockCall(
            address(protector),
            abi.encodeCall(protector.reader_data, (IProtocolReaderV2(address(this)), MORPHO_EARN_INDEX)),
            abi.encode(abi.encode(address(vault)))
        );
        (ActionType earnType,,) = MorphoEarnLibrary.getActionTypeByCalldata(protector, hex"6e553f", MORPHO_EARN_INDEX);
        assertEq(uint8(earnType), uint8(ActionType.NOT_ALLOWED));
    }

    function _borrow(uint256 assets, uint256 shares) internal view returns (bytes memory) {
        return abi.encodeWithSelector(
            IMorphoBase.borrow.selector, params, assets, shares, address(protector), address(protector)
        );
    }

    function _withdrawCollateral(uint256 assets) internal view returns (bytes memory) {
        return abi.encodeWithSelector(
            IMorphoBase.withdrawCollateral.selector, params, assets, address(protector), address(protector)
        );
    }

    function _assertAllowed(bytes memory data) internal view {
        (ActionType actionType, address callee,) = reader.getActionTypeByCalldata(protector, MORPHO_MARKET_INDEX, data);
        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING), "allowed");
        assertEq(callee, address(morpho), "callee is Morpho");
    }

    function _assertRefused(bytes memory data) internal view {
        (ActionType actionType,,) = reader.getActionTypeByCalldata(protector, MORPHO_MARKET_INDEX, data);
        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), "refused");
    }
}
