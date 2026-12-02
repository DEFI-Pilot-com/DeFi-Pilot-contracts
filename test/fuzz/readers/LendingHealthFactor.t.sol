// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Config, ProtectorV2, ActionType, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {maintenanceReaderProd} from "../../../src/protocolReaders/maintenanceReaderProd.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IAavePool} from "../../../src/interfaces/aave/IAavePool.sol";
import {IAavePoolAddressesProvider} from "../../../src/interfaces/aave/IAavePoolAddressesProvider.sol";
import {IAaveOracle} from "../../../src/interfaces/aave/IAaveOracle.sol";
import {IAaveDataProvider} from "../../../src/interfaces/aave/IAaveDataProvider.sol";
import {IComet} from "../../../src/interfaces/compound/IComet.sol";
import {AssetInfo} from "../../../src/interfaces/compound/IAssetList.sol";
import {IMorphoStaticTyping, IMorphoBase, MarketParams, Id} from "../../../src/interfaces/morpho/IMorphoMarket.sol";
import {IMorphoOracle} from "../../../src/interfaces/morpho/IMorphoOracle.sol";
import {IEVC} from "../../../src/interfaces/euler/IEVC.sol";
import {IEVault} from "../../../src/interfaces/euler/IEVault.sol";
import {IPriceOracle} from "../../../src/interfaces/euler/IPriceOracle.sol";
import {FluidTickMath} from "../../../src/protocolReaders/libraries/FluidTickMath.sol";
import {IFluidVaultT1} from "../../../src/interfaces/fluid/IFluidVaultT1.sol";
import {UserPosition, VaultEntireData} from "../../../src/interfaces/fluid/IFluidLiquidityResolver.sol";
import {AaveFlashLoanTest} from "../../integration/scenarios/AaveFlashLoanTest.t.sol";
import {MorphoFlashLoanTest} from "../../integration/scenarios/MorphoFlashLoanTest.t.sol";
import {AaveTest} from "../../integration/AaveTest.t.sol";
import {CompoundTest} from "../../integration/CompoundTest.t.sol";
import {MorphoMarketTest} from "../../integration/MorphoMarketTest.t.sol";
import {EulerLendTest} from "../../integration/EulerLendTest.t.sol";
import {FluidVaultT1Test} from "../../integration/FluidVaultT1Test.t.sol";

contract AaveHealthFactorForkTest is AaveTest {
    function test_HF_BorrowBoundary() external {
        this.test_PerformMultipleActions_AaveSupply();
        IAavePool pool = IAavePool(AAVE_POOL);
        (uint256 collateral,,, uint256 threshold,,) = pool.getUserAccountData(address(protector));
        IAaveOracle oracle = IAaveOracle(IAavePoolAddressesProvider(pool.ADDRESSES_PROVIDER()).getPriceOracle());
        uint256 max_debt = Math.mulDiv(collateral, threshold, 1e4) * 1e18 / 1.05e18;
        uint256 amount = max_debt * 1e6 / oracle.getAssetPrice(USDC);
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _aaveBorrow(USDC, amount + 10);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _aaveBorrow(USDC, amount - 10);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        (,,,,, uint256 hf) = pool.getUserAccountData(address(protector));
        assertGe(hf, 1.05e18);
        assertLt(hf, 1.05001e18);
    }

    function test_HF_WithdrawBoundaryAndRecovery() external {
        this.test_PerformMultipleActions_AaveBorrow();
        IAavePool pool = IAavePool(AAVE_POOL);
        IAaveOracle oracle = IAaveOracle(IAavePoolAddressesProvider(pool.ADDRESSES_PROVIDER()).getPriceOracle());
        (uint256 collateral, uint256 debt,, uint256 threshold,,) = pool.getUserAccountData(address(protector));
        uint256 keep = Math.mulDiv(debt, 1.050001e18, 1e18, Math.Rounding.Ceil) * 1e4 / threshold;
        uint256 withdraw_amount = (collateral - keep) * 1e18 / oracle.getAssetPrice(WETH);
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _aaveWithdraw(WETH, withdraw_amount + 1e13);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _aaveWithdraw(WETH, withdraw_amount);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        (,,,,, uint256 hf) = pool.getUserAccountData(address(protector));
        assertGe(hf, 1.05e18);
        uint256 price = oracle.getAssetPrice(WETH);
        vm.mockCall(address(oracle), abi.encodeCall(IAaveOracle.getAssetPrice, (WETH)), abi.encode(price * 99 / 100));
        actions[0] = _aaveBorrow(USDC, 1e6);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _aaveWithdraw(WETH, 1e10);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _aaveSupply(WETH, 1e12);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _aaveRepay(USDC, 1e6);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        assertEq(IERC20Extended(USDC).allowance(address(protector), AAVE_POOL), 0);
    }

    function test_HF_EModeBorrowBoundary() external {
        this.test_PerformMultipleActions_AaveSupply();
        vm.prank(address(protector));
        (bool success,) = AAVE_POOL.call(abi.encodeWithSignature("setUserEMode(uint8)", uint8(2)));
        assertTrue(success);
        IAavePool pool = IAavePool(AAVE_POOL);
        assertEq(pool.getUserEMode(address(protector)), 2);
        (uint256 collateral,,, uint256 threshold,,) = pool.getUserAccountData(address(protector));
        IAaveOracle oracle = IAaveOracle(IAavePoolAddressesProvider(pool.ADDRESSES_PROVIDER()).getPriceOracle());
        uint256 amount = Math.mulDiv(collateral, threshold, 1e4) * 1e18 / 1.05e18 * 1e18 / oracle.getAssetPrice(WETH);
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _aaveBorrow(WETH, amount + 1e10);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _aaveBorrow(WETH, amount - 1e10);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        (,,,,, uint256 hf) = pool.getUserAccountData(address(protector));
        assertGe(hf, 1.05e18);
        actions[0] = _aaveWithdraw(WETH, 1e13);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function test_HF_LegacyEModeZeroPriceFallback() external {
        this.test_PerformMultipleActions_AaveSupply();
        IAavePool pool = IAavePool(AAVE_POOL);
        address source = makeAddr("legacy price source");
        IAaveOracle oracle = IAaveOracle(IAavePoolAddressesProvider(pool.ADDRESSES_PROVIDER()).getPriceOracle());
        vm.mockCall(AAVE_POOL, abi.encodeCall(IAavePool.getUserEMode, (address(protector))), abi.encode(uint256(1)));
        vm.mockCallRevert(AAVE_POOL, abi.encodeCall(IAavePool.getEModeCategoryCollateralConfig, (uint8(1))), bytes(""));
        IAavePool.EModeCategory memory category = IAavePool.EModeCategory(9700, 9800, 10100, source, "legacy");
        vm.mockCall(AAVE_POOL, abi.encodeCall(IAavePool.getEModeCategoryData, (uint8(1))), abi.encode(category));
        vm.mockCall(address(oracle), abi.encodeCall(IAaveOracle.getAssetPrice, (source)), abi.encode(uint256(0)));
        IAavePool.ReserveData memory reserve = pool.getReserveData(USDC);
        reserve.configuration = (reserve.configuration & ~(uint256(0xff) << 168)) | (uint256(1) << 168);
        vm.mockCall(AAVE_POOL, abi.encodeCall(IAavePool.getReserveData, (USDC)), abi.encode(reserve));
        (ActionType action_type,,) =
            reader.getActionTypeByCalldata(protector, AAVE_POOL_INDEX, _aaveBorrow(USDC, 1_000_000e6).data);
        assertEq(uint256(action_type), uint256(ActionType.NOT_ALLOWED));
    }

    function test_HF_NonCollateralWithdrawalBelowLimit() external {
        this.test_PerformMultipleActions_AaveBorrow();
        deal(USDC, address(protector), 200e6);
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _aaveSupply(USDC, 100e6);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        vm.prank(address(protector));
        (bool success,) =
            AAVE_POOL.call(abi.encodeWithSignature("setUserUseReserveAsCollateral(address,bool)", USDC, false));
        assertTrue(success);
        IAavePool pool = IAavePool(AAVE_POOL);
        IAaveOracle oracle = IAaveOracle(IAavePoolAddressesProvider(pool.ADDRESSES_PROVIDER()).getPriceOracle());
        vm.mockCall(address(oracle), abi.encodeCall(IAaveOracle.getAssetPrice, (WETH)), abi.encode(uint256(1)));
        (ActionType action_type,,) =
            reader.getActionTypeByCalldata(protector, AAVE_POOL_INDEX, _aaveWithdraw(USDC, type(uint256).max).data);
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
    }
}

contract CompoundHealthFactorForkTest is CompoundTest {
    function test_HF_UnusedCollateralFeedCannotBlockBorrowOrWithdrawal() external {
        this.test_PerformMultipleActions_CompoundBorrow();
        IComet comet = IComet(COMPOUND_COMET);
        uint256 mocked_feeds;
        for (uint8 i; i < comet.numAssets(); i++) {
            AssetInfo memory info = comet.getAssetInfo(i);
            if (comet.collateralBalanceOf(address(protector), info.asset) != 0) continue;
            vm.mockCallRevert(info.priceFeed, abi.encodeWithSignature("latestRoundData()"), bytes("unused feed"));
            mocked_feeds++;
        }
        assertGt(mocked_feeds, 0);
        uint256 initial_debt = comet.borrowBalanceOf(address(protector));
        uint256 initial_collateral = comet.collateralBalanceOf(address(protector), WETH);
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _cometWithdraw(COMPOUND_COMET_INDEX, USDC, 1e6);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        assertApproxEqAbs(comet.borrowBalanceOf(address(protector)), initial_debt + 1e6, 2);
        actions[0] = _cometWithdraw(COMPOUND_COMET_INDEX, WETH, 1e12);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        assertEq(comet.collateralBalanceOf(address(protector), WETH), initial_collateral - 1e12);
    }

    function test_HF_PrincipalRoundingCannotCrossBoundary() external {
        this.test_PerformMultipleActions_CompoundBorrow();
        address feed = makeAddr("rounding feed");
        IComet.TotalsBasic memory totals;
        totals.baseBorrowIndex = 1.5e15;
        totals.lastAccrualTime = uint40(block.timestamp);
        AssetInfo memory info = AssetInfo(0, WETH, feed, 1, 1e18, 1e18, 1e18, type(uint128).max);
        vm.mockCall(COMPOUND_COMET, abi.encodeCall(IComet.totalsBasic, ()), abi.encode(totals));
        vm.mockCall(
            COMPOUND_COMET, abi.encodeCall(IComet.borrowBalanceOf, (address(protector))), abi.encode(uint256(0))
        );
        vm.mockCall(COMPOUND_COMET, abi.encodeCall(IComet.balanceOf, (address(protector))), abi.encode(uint256(0)));
        vm.mockCall(COMPOUND_COMET, abi.encodeCall(IComet.numAssets, ()), abi.encode(uint8(1)));
        vm.mockCall(COMPOUND_COMET, abi.encodeCall(IComet.getAssetInfo, (uint8(0))), abi.encode(info));
        vm.mockCall(COMPOUND_COMET, abi.encodeCall(IComet.baseScale, ()), abi.encode(uint64(1)));
        vm.mockCall(COMPOUND_COMET, abi.encodeWithSelector(IComet.getPrice.selector), abi.encode(uint256(1)));
        vm.mockCall(
            COMPOUND_COMET,
            abi.encodeCall(IComet.collateralBalanceOf, (address(protector), WETH)),
            abi.encode(uint256(1_050_002))
        );
        (ActionType action_type,,) = reader.getActionTypeByCalldata(
            protector, COMPOUND_COMET_INDEX, _cometWithdraw(COMPOUND_COMET_INDEX, USDC, 1_000_001).data
        );
        assertEq(uint256(action_type), uint256(ActionType.NOT_ALLOWED));
    }

    function test_HF_BorrowAndWithdrawalBoundary() external {
        this.test_PerformMultipleActions_CompoundBorrow();
        IComet comet = IComet(COMPOUND_COMET);
        AssetInfo memory info;
        for (uint8 i; i < comet.numAssets(); i++) {
            AssetInfo memory current = comet.getAssetInfo(i);
            if (current.asset == WETH) info = current;
        }
        uint256 debt = comet.borrowBalanceOf(address(protector));
        uint256 debt_value =
            Math.mulDiv(debt, comet.getPrice(comet.baseTokenPriceFeed()), comet.baseScale(), Math.Rounding.Ceil);
        uint256 collateral = comet.collateralBalanceOf(address(protector), WETH);
        uint256 target_price = Math.mulDiv(debt_value, 1.050001e18, 1e18, Math.Rounding.Ceil) * info.scale * 1e18
            / collateral / info.liquidateCollateralFactor;
        vm.mockCall(COMPOUND_COMET, abi.encodeCall(IComet.getPrice, (info.priceFeed)), abi.encode(target_price));
        (ActionType action_type,,) = reader.getActionTypeByCalldata(
            protector, COMPOUND_COMET_INDEX, _cometWithdraw(COMPOUND_COMET_INDEX, USDC, 1).data
        );
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _cometWithdraw(COMPOUND_COMET_INDEX, USDC, 1000);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _cometWithdraw(COMPOUND_COMET_INDEX, WETH, 1e13);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        vm.mockCall(
            COMPOUND_COMET, abi.encodeCall(IComet.getPrice, (info.priceFeed)), abi.encode(target_price * 99 / 100)
        );
        actions[0] = _cometWithdraw(COMPOUND_COMET_INDEX, USDC, 1);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _cometWithdraw(COMPOUND_COMET_INDEX, WETH, 1);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _cometSupply(COMPOUND_COMET_INDEX, USDC, 1e6);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        deal(WETH, address(protector), 1e12);
        actions[0] = _cometSupply(COMPOUND_COMET_INDEX, WETH, 1e12);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        assertLt(comet.borrowBalanceOf(address(protector)), debt);
        assertEq(IERC20Extended(USDC).allowance(address(protector), COMPOUND_COMET), 0);
    }
}

contract MorphoHealthFactorForkTest is MorphoMarketTest {
    function test_HF_ShareBorrowMatchesProtocolAssetRounding() external {
        this.test_PerformMultipleActions_MorphoMarketSupplyCollateral();
        MarketParams memory mp =
            MarketParams(USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV);
        Id id = Id.wrap(keccak256(abi.encode(mp)));
        IMorphoBase(MORPHO_BLUE).accrueInterest(mp);
        (,, uint128 borrowed_assets, uint128 borrowed_shares,,) = IMorphoStaticTyping(MORPHO_BLUE).market(id);
        uint256 shares = 1e12;
        assertGt(mulmod(shares, uint256(borrowed_assets) + 1, uint256(borrowed_shares) + 1e6), 0);
        uint256 expected_assets = Math.mulDiv(shares, uint256(borrowed_assets) + 1, uint256(borrowed_shares) + 1e6);
        assertGt(expected_assets, 0);
        uint256 wallet_before = IERC20Extended(USDC).balanceOf(address(protector));
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _morphoBorrow(MORPHO_MARKET_INDEX, USDC, WSTETH, mp.oracle, mp.irm, mp.lltv, 0);
        actions[0].data = abi.encodeWithSelector(IMorphoBase.borrow.selector,
            mp, uint256(0), shares, address(protector), address(protector));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)) - wallet_before, expected_assets);
        (, uint128 actual_shares,) = IMorphoStaticTyping(MORPHO_BLUE).position(id, address(protector));
        assertEq(actual_shares, shares);
    }

    function test_HF_BorrowBoundarySharesAndInterest() external {
        this.test_PerformMultipleActions_MorphoMarketSupplyCollateral();
        MarketParams memory mp =
            MarketParams(USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV);
        Id id = Id.wrap(keccak256(abi.encode(mp)));
        (,, uint128 collateral) = IMorphoStaticTyping(MORPHO_BLUE).position(id, address(protector));
        uint256 maximum =
            Math.mulDiv(Math.mulDiv(collateral, IMorphoOracle(mp.oracle).price(), 1e36), mp.lltv, 1e18) * 1e18 / 1.05e18;
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _morphoBorrow(MORPHO_MARKET_INDEX, USDC, WSTETH, mp.oracle, mp.irm, mp.lltv, maximum + 10);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _morphoBorrow(MORPHO_MARKET_INDEX, USDC, WSTETH, mp.oracle, mp.irm, mp.lltv, maximum - 10);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        (, uint128 shares_before,) = IMorphoStaticTyping(MORPHO_BLUE).position(id, address(protector));
        assertGt(shares_before, 0);
        actions[0].data = abi.encodeWithSelector(
            IMorphoBase.borrow.selector, mp, uint256(0), uint256(100e6), address(protector), address(protector)
        );
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0].data = abi.encodeWithSelector(
            IMorphoBase.borrow.selector, mp, uint256(1), uint256(0), address(protector), address(protector)
        );
        (ActionType action_type,,) = reader.getActionTypeByCalldata(protector, MORPHO_MARKET_INDEX, actions[0].data);
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        vm.warp(block.timestamp + 1 days);
        (action_type,,) = reader.getActionTypeByCalldata(protector, MORPHO_MARKET_INDEX, actions[0].data);
        assertEq(uint256(action_type), uint256(ActionType.NOT_ALLOWED));
    }

    function test_HF_DeepBorrowRequiresMaintenanceAndSecondRole() external {
        uint256 platform_key = 0xA11CE;
        PLATFORM = vm.addr(platform_key);
        address maintainer = makeAddr("maintainer");
        maintenanceReaderProd maintenance = new maintenanceReaderProd(maintainer);
        Config memory config = _buildConfigWithReader();
        config.protocol_readers = new IProtocolReaderV2[](2);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.protocol_readers[1] = IProtocolReaderV2(address(maintenance));
        config.contract_permissions = new bytes32[](2);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.contract_permissions[1] = bytes32(type(uint256).max);
        protector = new ProtectorV2(config);
        this.test_PerformMultipleActions_MorphoMarketSupplyCollateral();
        MarketParams memory mp =
            MarketParams(USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV);
        Id id = Id.wrap(keccak256(abi.encode(mp)));
        (,, uint128 collateral) = IMorphoStaticTyping(MORPHO_BLUE).position(id, address(protector));
        uint256 amount = Math.mulDiv(Math.mulDiv(collateral, IMorphoOracle(mp.oracle).price(), 1e36), mp.lltv, 1e18)
            * 1e18 / 1.001e18;
        ProtocolAction[] memory ordinary = new ProtocolAction[](1);
        ordinary[0] = _morphoBorrow(MORPHO_MARKET_INDEX, USDC, WSTETH, mp.oracle, mp.irm, mp.lltv, amount);
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            platform_key, protector, keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, ordinary))
        );
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(ordinary, signature);
        uint8[] memory indexes = new uint8[](1);
        bytes4[] memory selectors = new bytes4[](1);
        ActionType[] memory types = new ActionType[](1);
        address[] memory callees = new address[](1);
        address[] memory receivers = new address[](1);
        indexes[0] = 1;
        selectors[0] = IMorphoBase.borrow.selector;
        types[0] = ActionType.CALLDATA_VERIFICATION_NEEDED;
        callees[0] = MORPHO_BLUE;
        receivers[0] = MORPHO_BLUE;
        vm.prank(maintainer);
        maintenance.changeDataBySelector(indexes, selectors, types, callees, receivers);
        vm.prank(maintainer);
        maintenance.changeDataByCalldata(
            1, ordinary[0].data, ActionType.ALLOWED_WITH_BALANCE_ROUNDING, MORPHO_BLUE, MORPHO_BLUE
        );
        bytes32 commitment = keccak256(abi.encode(ActionType.ALLOWED_WITH_BALANCE_ROUNDING, MORPHO_BLUE, MORPHO_BLUE));
        ProtocolAction[] memory actions = new ProtocolAction[](3);
        actions[0] = _activateContract(1, abi.encodePacked(commitment));
        actions[0].reader_index = 1;
        actions[1] = ordinary[0];
        actions[1].reader_index = 1;
        actions[1].contract_index = 1;
        actions[2] = _activateContract(1, "");
        actions[2].reader_index = 1;
        vm.expectRevert(bytes(""));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        signature = ConfirmationSignatures.signConfirmationWithNonce(
            platform_key, protector, keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions))
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);
        (, uint128 debt_shares,) = IMorphoStaticTyping(MORPHO_BLUE).position(id, address(protector));
        assertGt(debt_shares, 0);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), amount);
        assertEq(protector.reader_data(IProtocolReaderV2(address(maintenance)), 1).length, 0);
        assertGt(protector.getMainTokenTotalBalance(), 0);
    }

    function test_HF_WithdrawalBoundaryAndRecovery() external {
        this.test_PerformMultipleActions_MorphoMarketBorrow();
        MarketParams memory mp =
            MarketParams(USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV);
        Id id = Id.wrap(keccak256(abi.encode(mp)));
        IMorphoStaticTyping morpho = IMorphoStaticTyping(MORPHO_BLUE);
        (bool accrued,) =
            MORPHO_BLUE.call(abi.encodeWithSignature("accrueInterest((address,address,address,address,uint256))", mp));
        assertTrue(accrued);
        (, uint128 shares, uint128 collateral) = morpho.position(id, address(protector));
        (,, uint128 total_assets, uint128 total_shares,,) = morpho.market(id);
        uint256 debt = Math.mulDiv(shares, uint256(total_assets) + 1, uint256(total_shares) + 1e6, Math.Rounding.Ceil);
        uint256 keep =
            Math.mulDiv(debt, 1.050001e18, mp.lltv, Math.Rounding.Ceil) * 1e36 / IMorphoOracle(mp.oracle).price();
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _morphoWithdrawCollateral(
            MORPHO_MARKET_INDEX, USDC, WSTETH, mp.oracle, mp.irm, mp.lltv, collateral - keep + 1e13
        );
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] =
            _morphoWithdrawCollateral(MORPHO_MARKET_INDEX, USDC, WSTETH, mp.oracle, mp.irm, mp.lltv, collateral - keep);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        uint256 price = IMorphoOracle(mp.oracle).price();
        vm.mockCall(mp.oracle, abi.encodeCall(IMorphoOracle.price, ()), abi.encode(price * 99 / 100));
        actions[0] = _morphoBorrow(MORPHO_MARKET_INDEX, USDC, WSTETH, mp.oracle, mp.irm, mp.lltv, 1);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _morphoWithdrawCollateral(MORPHO_MARKET_INDEX, USDC, WSTETH, mp.oracle, mp.irm, mp.lltv, 1);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _morphoSupplyCollateral(MORPHO_MARKET_INDEX, USDC, WSTETH, mp.oracle, mp.irm, mp.lltv, 1e12);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _morphoRepay(MORPHO_MARKET_INDEX, USDC, WSTETH, mp.oracle, mp.irm, mp.lltv, 1e6, 0);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        (, uint128 shares_after,) = morpho.position(id, address(protector));
        assertLt(shares_after, shares);
        assertEq(IERC20Extended(USDC).allowance(address(protector), MORPHO_BLUE), 0);
    }
}

contract EulerHealthFactorForkTest is EulerLendTest {
    function test_HF_ZeroLiquidationLtvWithdrawalLeavesProtocolHealthUnchanged() external {
        this.test_PerformMultipleActions_EulerBorrow();
        IEVault controller = IEVault(EVAULT_USDC);
        assertEq(controller.LTVLiquidation(EVAULT_USDC), 0);
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _eulerDeposit(EULER_USDC_VAULT_INDEX, EVAULT_USDC, 5e6);
        actions[1] = _eulerEnableCollateral(EULER_USDC_VAULT_INDEX, EVAULT_USDC);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        (, uint256 liability) = controller.accountLiquidity(address(protector), true);
        uint256 shares = IEVault(EVAULT_USDT).balanceOf(address(protector));
        uint256 quote = liability * 104 / 100 * 1e4 / controller.LTVLiquidation(EVAULT_USDT);
        vm.mockCall(controller.oracle(), abi.encodeCall(IPriceOracle.getQuote,
            (shares, EVAULT_USDT, controller.unitOfAccount())), abi.encode(quote));
        (uint256 before_collateral, uint256 before_liability) = controller.accountLiquidity(address(protector), true);
        assertLt(before_collateral * 1e18 / before_liability, 1.05e18);
        uint256 shares_before = controller.balanceOf(address(protector));
        actions = new ProtocolAction[](1);
        actions[0] = _eulerWithdraw(EULER_USDC_VAULT_INDEX, EVAULT_USDC, 1e6);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        (uint256 after_collateral, uint256 after_liability) = controller.accountLiquidity(address(protector), true);
        assertEq(after_collateral, before_collateral);
        assertEq(after_liability, before_liability);
        assertLt(controller.balanceOf(address(protector)), shares_before);
    }

    function test_HF_BorrowBoundaryAndEnableController() external {
        this.test_PerformMultipleActions_EulerBorrow();
        IEVault controller = IEVault(EVAULT_USDC);
        (uint256 collateral_value,) = controller.accountLiquidity(address(protector), true);
        uint256 debt = controller.debtOf(address(protector));
        address oracle = controller.oracle();
        address unit = controller.unitOfAccount();
        vm.mockCall(
            oracle,
            abi.encodeCall(IPriceOracle.getQuote, (debt + 1e6, USDC, unit)),
            abi.encode(collateral_value * 1e18 / 1.04999e18)
        );
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _eulerBorrow(EULER_USDC_VAULT_INDEX, EVAULT_USDC, 1e6);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        vm.mockCall(
            oracle,
            abi.encodeCall(IPriceOracle.getQuote, (debt + 1e6, USDC, unit)),
            abi.encode(collateral_value * 1e18 / 1.05001e18)
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        assertApproxEqAbs(controller.debtOf(address(protector)), debt + 1e6, 1);
        actions[0] = _eulerRepay(EULER_USDC_VAULT_INDEX, EVAULT_USDC, type(uint256).max);
        deal(USDC, address(protector), 100e6);
        actions[0].approved_amounts[0] = 100e6;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        assertEq(controller.debtOf(address(protector)), 0);
        vm.prank(address(protector));
        controller.disableController();
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](2);
        items[0] = IEVC.BatchItem(
            EULER_EVC, address(0), 0, abi.encodeCall(IEVC.enableController, (address(protector), EVAULT_USDC))
        );
        items[1] = IEVC.BatchItem(
            EVAULT_USDC, address(protector), 0, abi.encodeCall(IEVault.borrow, (1e6, address(protector)))
        );
        actions[0] = _eulerBorrow(EULER_USDC_VAULT_INDEX, EVAULT_USDC, 1e6);
        actions[0].data = abi.encodeCall(IEVC.batch, (items));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        assertGt(controller.debtOf(address(protector)), 0);
    }

    function test_HF_BelowBufferAllowsRecovery() external {
        this.test_PerformMultipleActions_EulerBorrow();
        IEVault controller = IEVault(EVAULT_USDC);
        (, uint256 liability) = controller.accountLiquidity(address(protector), true);
        uint256 shares = IEVault(EVAULT_USDT).balanceOf(address(protector));
        uint256 burned = Math.mulDiv(
            1e6, IEVault(EVAULT_USDT).totalSupply() + 1e6, IEVault(EVAULT_USDT).totalAssets() + 1e6, Math.Rounding.Ceil
        );
        uint256 quote = liability * 1.04e18 / 1e18 * 1e4 / controller.LTVLiquidation(EVAULT_USDT);
        address oracle = controller.oracle();
        address unit = controller.unitOfAccount();
        vm.mockCall(oracle, abi.encodeCall(IPriceOracle.getQuote, (shares, EVAULT_USDT, unit)), abi.encode(quote));
        vm.mockCall(
            oracle, abi.encodeCall(IPriceOracle.getQuote, (shares - burned, EVAULT_USDT, unit)), abi.encode(quote)
        );
        (uint256 collateral_value, uint256 debt_value) = controller.accountLiquidity(address(protector), true);
        assertLt(collateral_value * 1e18 / debt_value, 1.05e18);
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _eulerBorrow(EULER_USDC_VAULT_INDEX, EVAULT_USDC, 1e6);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _eulerWithdraw(EULER_USDT_VAULT_INDEX, EVAULT_USDT, 1e6);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _eulerRepay(EULER_USDC_VAULT_INDEX, EVAULT_USDC, 1e6);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        deal(USDT, address(protector), 1e6);
        actions[0] = _eulerDeposit(EULER_USDT_VAULT_INDEX, EVAULT_USDT, 1e6);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        assertGt(IEVault(EVAULT_USDT).balanceOf(address(protector)), shares);
        assertEq(IERC20Extended(USDT).allowance(address(protector), EVAULT_USDT), 0);
    }

    function test_HF_WithdrawalBoundaryAndNetDeposit() external {
        this.test_PerformMultipleActions_EulerBorrow();
        IEVault controller = IEVault(EVAULT_USDC);
        (, uint256 liability) = controller.accountLiquidity(address(protector), true);
        uint256 shares = IEVault(EVAULT_USDT).balanceOf(address(protector));
        uint256 burned = Math.mulDiv(
            1e6, IEVault(EVAULT_USDT).totalSupply() + 1e6, IEVault(EVAULT_USDT).totalAssets() + 1e6, Math.Rounding.Ceil
        );
        uint256 threshold = controller.LTVLiquidation(EVAULT_USDT);
        uint256 safe_quote = Math.mulDiv(liability, 1.05001e18, 1e18, Math.Rounding.Ceil) * 1e4 / threshold;
        address oracle = controller.oracle();
        address unit = controller.unitOfAccount();
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _eulerWithdraw(EULER_USDT_VAULT_INDEX, EVAULT_USDT, 1e6);
        vm.mockCall(
            oracle,
            abi.encodeCall(IPriceOracle.getQuote, (shares - burned, EVAULT_USDT, unit)),
            abi.encode(safe_quote * 99998 / 100000)
        );
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        vm.mockCall(
            oracle, abi.encodeCall(IPriceOracle.getQuote, (shares - burned, EVAULT_USDT, unit)), abi.encode(safe_quote)
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        assertEq(IEVault(EVAULT_USDT).balanceOf(address(protector)), shares - burned);
        vm.clearMockedCalls();
        deal(USDT, address(protector), 5e6);
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](2);
        items[0] = IEVC.BatchItem(
            EVAULT_USDT, address(protector), 0, abi.encodeCall(IEVault.deposit, (2e6, address(protector)))
        );
        items[1] = IEVC.BatchItem(
            EVAULT_USDT,
            address(protector),
            0,
            abi.encodeCall(IEVault.withdraw, (1e6, address(protector), address(protector)))
        );
        actions[0] = _eulerDeposit(EULER_USDT_VAULT_INDEX, EVAULT_USDT, 2e6);
        actions[0].data = abi.encodeCall(IEVC.batch, (items));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        assertGt(IEVault(EVAULT_USDT).balanceOf(address(protector)), shares - burned);
        uint256 current_shares = IEVault(EVAULT_USDT).balanceOf(address(protector));
        uint256 total_assets = IEVault(EVAULT_USDT).totalAssets() + 1e6;
        uint256 total_shares = IEVault(EVAULT_USDT).totalSupply() + 1e6;
        uint256 deposited = Math.mulDiv(2e6, total_shares, total_assets);
        uint256 withdrawn = Math.mulDiv(3e6, total_shares + deposited, total_assets + 2e6, Math.Rounding.Ceil);
        uint256 final_shares = current_shares + deposited - withdrawn;
        items[1].data = abi.encodeCall(IEVault.withdraw, (3e6, address(protector), address(protector)));
        actions[0].data = abi.encodeCall(IEVC.batch, (items));
        vm.mockCall(
            oracle, abi.encodeCall(IPriceOracle.getQuote, (final_shares, EVAULT_USDT, unit)), abi.encode(safe_quote / 2)
        );
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }
}

contract FluidHealthFactorForkTest is FluidVaultT1Test {
    function test_HF_PureRecoveryDoesNotReadOracle() external {
        this.test_PerformMultipleActions_FluidT1Borrow();
        uint256 nft = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        (UserPosition memory before_position, VaultEntireData memory vault_data) = FLUID_RESOLVER.positionByNftId(nft);
        vm.mockCallRevert(address(FLUID_RESOLVER), abi.encodeCall(FLUID_RESOLVER.positionByNftId, (nft)), bytes("oracle"));
        vm.mockCallRevert(vault_data.configs.oracle, abi.encodeWithSignature("getExchangeRateOperate()"), bytes("oracle"));
        vm.mockCallRevert(vault_data.configs.oracle, abi.encodeWithSignature("getExchangeRateLiquidate()"), bytes("oracle"));
        ProtocolAction memory repay = _fluidRepay(T1_WSTETH_USDC_INDEX, nft, USDC, 1e6);
        ProtocolAction memory supply = _fluidSupply(T1_WSTETH_USDC_INDEX, nft, WST_ETH, 1e12);
        (ActionType action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, repay.data);
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        (action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, supply.data);
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        deal(WST_ETH, address(protector), 1e12);
        vm.startPrank(address(protector));
        IERC20Extended(USDC).approve(FLUID_T1_WSTETH_USDC_VAULT, 1e6);
        (bool repaid,) = FLUID_T1_WSTETH_USDC_VAULT.call(repay.data);
        IERC20Extended(WST_ETH).approve(FLUID_T1_WSTETH_USDC_VAULT, 1e12);
        (bool supplied,) = FLUID_T1_WSTETH_USDC_VAULT.call(supply.data);
        vm.stopPrank();
        assertTrue(repaid);
        assertTrue(supplied);
        vm.clearMockedCalls();
        (UserPosition memory after_position,) = FLUID_RESOLVER.positionByNftId(nft);
        assertLt(after_position.borrow, before_position.borrow);
        assertGt(after_position.supply, before_position.supply);
    }

    function test_HF_GrossTickBoundaryMatchesExecutedVault() external {
        this.test_PerformMultipleActions_FluidT1Borrow();
        uint256 nft = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _fluidBorrow(T1_WSTETH_USDC_INDEX, nft, 1e6);
        uint256 snapshot = vm.snapshotState();
        vm.prank(address(protector));
        (bool success,) = FLUID_T1_WSTETH_USDC_VAULT.call(actions[0].data);
        assertTrue(success);
        (UserPosition memory actual_position, VaultEntireData memory vault_data) = FLUID_RESOLVER.positionByNftId(nft);
        uint256 actual_ratio = FluidTickMath.getRatioAtTick(actual_position.tick);
        uint256 gross_boundary_price = Math.mulDiv(actual_ratio, 1.05e27, uint256(1) << 96)
            * vault_data.exchangePricesAndRates.vaultBorrowExchangePrice
            / vault_data.exchangePricesAndRates.vaultSupplyExchangePrice * 1e4 / vault_data.configs.liquidationThreshold;
        uint256 net_boundary_price = Math.mulDiv(actual_position.borrow, 1.05e27, actual_position.supply)
            * 1e4 / vault_data.configs.liquidationThreshold;
        assertGt(gross_boundary_price, net_boundary_price);
        uint256 price = (gross_boundary_price + net_boundary_price) / 2;
        uint256 liquidation_price_before = Math.mulDiv(price,
            vault_data.exchangePricesAndRates.vaultSupplyExchangePrice, vault_data.exchangePricesAndRates.vaultBorrowExchangePrice);
        uint256 actual_hf_before = Math.mulDiv(Math.mulDiv(liquidation_price_before, vault_data.configs.liquidationThreshold, 1e4),
            uint256(1) << 96, actual_ratio) / 1e9;
        assertLt(actual_hf_before, 1.05e18);
        assertTrue(vm.revertToState(snapshot));
        vm.mockCall(vault_data.configs.oracle, abi.encodeWithSignature("getExchangeRateLiquidate()"), abi.encode(price));
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        vm.mockCall(vault_data.configs.oracle, abi.encodeWithSignature("getExchangeRateLiquidate()"), abi.encode(price * 1053 / 1049));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        (actual_position, vault_data) = FLUID_RESOLVER.positionByNftId(nft);
        uint256 liquidation_price = Math.mulDiv(vault_data.configs.oraclePriceLiquidate,
            vault_data.exchangePricesAndRates.vaultSupplyExchangePrice, vault_data.exchangePricesAndRates.vaultBorrowExchangePrice);
        uint256 actual_hf = Math.mulDiv(Math.mulDiv(liquidation_price, vault_data.configs.liquidationThreshold, 1e4),
            uint256(1) << 96, FluidTickMath.getRatioAtTick(actual_position.tick)) / 1e9;
        assertGe(actual_hf, 1.05e18);
        assertEq(IERC20Extended(USDC).allowance(address(protector), FLUID_T1_WSTETH_USDC_VAULT), 0);
    }

    function test_HF_MixedRecoveryBelowBufferImprovesProtocolTick() external {
        this.test_PerformMultipleActions_FluidT1Borrow();
        uint256 nft = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        (UserPosition memory before_position, VaultEntireData memory vault_data) = FLUID_RESOLVER.positionByNftId(nft);
        uint256 price = Math.mulDiv(FluidTickMath.getRatioAtTick(before_position.tick), 1.0185e27, uint256(1) << 96)
            * vault_data.exchangePricesAndRates.vaultBorrowExchangePrice
            / vault_data.exchangePricesAndRates.vaultSupplyExchangePrice * 1e4 / vault_data.configs.liquidationThreshold;
        vm.mockCall(vault_data.configs.oracle, abi.encodeWithSignature("getExchangeRateLiquidate()"), abi.encode(price));
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _fluidRepay(T1_WSTETH_USDC_INDEX, nft, USDC, 1e6);
        actions[0].data = abi.encodeWithSignature("operate(uint256,int256,int256,address)",
            nft, -int256(before_position.supply / 1000), -int256(1e6), address(protector));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        (UserPosition memory after_position,) = FLUID_RESOLVER.positionByNftId(nft);
        uint256 hf_after = Math.mulDiv(1.0185e18, FluidTickMath.getRatioAtTick(before_position.tick),
            FluidTickMath.getRatioAtTick(after_position.tick));
        assertGe(hf_after, 1.0185e18);
        assertLt(hf_after, 1.05e18);
        assertLt(after_position.borrow, before_position.borrow);
        assertLt(after_position.supply, before_position.supply);
        assertEq(IERC20Extended(USDC).allowance(address(protector), FLUID_T1_WSTETH_USDC_VAULT), 0);
    }

    function test_HF_LargeRepayAndWithdrawalIncludesOldDebtRounding() external {
        this.test_PerformMultipleActions_FluidT1Borrow();
        uint256 nft = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        (UserPosition memory position, VaultEntireData memory vault_data) = FLUID_RESOLVER.positionByNftId(nft);
        position.supply = 38685626227668133590597632;
        position.borrow = 38685626227668133591486824;
        position.dustBorrow = 58028439341502199496704;
        position.tick = 1;
        position.tickId = 1;
        position.isSupplyPosition = false;
        vault_data.exchangePricesAndRates.vaultSupplyExchangePrice = 1e12;
        vault_data.exchangePricesAndRates.vaultBorrowExchangePrice = 1e12;
        vault_data.configs.liquidationThreshold = 10000;
        vault_data.configs.oraclePriceLiquidate = 1.050001e27;
        uint256 collateral_encoding = (uint256(1) << 63) | 30;
        uint256 dust_exponent = Math.log2(position.dustBorrow) - 55;
        uint256 dust_encoding = ((position.dustBorrow >> dust_exponent) << 8) | dust_exponent;
        uint256 packed_position = (uint256(1) << 1) | (uint256(1) << 2) | (uint256(1) << 21)
            | (collateral_encoding << 45) | (dust_encoding << 109);
        vm.mockCall(
            address(FLUID_RESOLVER),
            abi.encodeWithSignature("getPositionDataRaw(address,uint256)", FLUID_T1_WSTETH_USDC_VAULT, nft),
            abi.encode(packed_position)
        );
        vm.mockCall(
            address(FLUID_RESOLVER),
            abi.encodeCall(FLUID_RESOLVER.positionByNftId, (nft)),
            abi.encode(position, vault_data)
        );
        bytes memory data = abi.encodeWithSignature(
            "operate(uint256,int256,int256,address)",
            nft,
            -int256(38685626227668033590597631),
            -int256(38685626227668033591486824),
            address(protector)
        );
        uint256 actual_debt = 101075352541;
        uint256 actual_hf = uint256(100000000000) * vault_data.configs.oraclePriceLiquidate / 1e27 * 1e18 / actual_debt;
        assertLt(actual_hf, 1.05e18);
        (ActionType action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, data);
        assertEq(uint256(action_type), uint256(ActionType.NOT_ALLOWED));
        vault_data.configs.oraclePriceLiquidate = 1.065e27;
        vm.mockCall(
            address(FLUID_RESOLVER),
            abi.encodeCall(FLUID_RESOLVER.positionByNftId, (nft)),
            abi.encode(position, vault_data)
        );
        actual_hf = uint256(100000000000) * vault_data.configs.oraclePriceLiquidate / 1e27 * 1e18 / actual_debt;
        assertGe(actual_hf, 1.05e18);
        (action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, data);
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
    }

    function test_HF_LiquidatedPositionUsesRoundedOldDebt() external {
        this.test_PerformMultipleActions_FluidT1Borrow();
        uint256 nft = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        (UserPosition memory position, VaultEntireData memory vault_data) = FLUID_RESOLVER.positionByNftId(nft);
        position.isLiquidated = true;
        position.isSupplyPosition = false;
        vault_data.exchangePricesAndRates.vaultSupplyExchangePrice = 1e12;
        vault_data.exchangePricesAndRates.vaultBorrowExchangePrice = 1e12;
        vault_data.configs.liquidationThreshold = 10000;
        vault_data.configs.oraclePriceLiquidate = 1.049e27;
        uint256 old_collateral = 38685626227668133590597632;
        uint256 old_dust = 58028439341502199496704;
        uint256 collateral_encoding = (uint256(1) << 63) | 30;
        uint256 dust_exponent = Math.log2(old_dust) - 55;
        uint256 dust_encoding = ((old_dust >> dust_exponent) << 8) | dust_exponent;
        uint256 packed_position = (uint256(1) << 1) | (uint256(1) << 2) | (uint256(1) << 21)
            | (collateral_encoding << 45) | (dust_encoding << 109);
        vm.mockCall(
            address(FLUID_RESOLVER),
            abi.encodeWithSignature("getPositionDataRaw(address,uint256)", FLUID_T1_WSTETH_USDC_VAULT, nft),
            abi.encode(packed_position)
        );
        vm.mockCall(
            address(FLUID_RESOLVER),
            abi.encodeWithSignature("getTickDataRaw(address,int256)", FLUID_T1_WSTETH_USDC_VAULT, int256(1)),
            abi.encode(uint256(3))
        );
        vm.mockCall(
            address(FLUID_RESOLVER),
            abi.encodeCall(FLUID_RESOLVER.positionByNftId, (nft)),
            abi.encode(position, vault_data)
        );
        uint256 old_ratio = 79347004758035734099934266262;
        uint256 old_gross_debt = old_ratio * (old_collateral + (uint256(1) << 30)) / (uint256(1) << 96) + 1;
        bytes memory recovery_call =
            abi.encodeCall(IFluidVaultT1.fetchLatestPosition, (int256(1), uint256(1), old_gross_debt, uint256(3)));
        vm.mockCall(
            FLUID_T1_WSTETH_USDC_VAULT,
            recovery_call,
            abi.encode(int256(0), old_dust + 100000000000, uint256(100000000000), uint256(0), uint256(0))
        );
        vm.expectCall(FLUID_T1_WSTETH_USDC_VAULT, recovery_call);
        (ActionType action_type,,) = reader.getActionTypeByCalldata(
            protector, T1_WSTETH_USDC_INDEX, _fluidWithdraw(T1_WSTETH_USDC_INDEX, nft, 1).data
        );
        assertEq(uint256(action_type), uint256(ActionType.NOT_ALLOWED));
        vm.mockCall(
            FLUID_T1_WSTETH_USDC_VAULT,
            recovery_call,
            abi.encode(int256(0), old_dust, uint256(100000000000), uint256(0), uint256(0))
        );
        bytes memory data = abi.encodeWithSignature(
            "operate(uint256,int256,int256,address)", nft, int256(1000000), int256(1000000), address(protector)
        );
        (action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, data);
        assertEq(uint256(action_type), uint256(ActionType.NOT_ALLOWED));
    }

    function test_HF_BorrowUsesConservativeFeeProjection() external {
        this.test_PerformMultipleActions_FluidT1Borrow();
        uint256 nft = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        (UserPosition memory position, VaultEntireData memory vault_data) = FLUID_RESOLVER.positionByNftId(nft);
        position.isSupplyPosition = true;
        position.isLiquidated = false;
        vault_data.exchangePricesAndRates.vaultSupplyExchangePrice = 1e12;
        vault_data.exchangePricesAndRates.vaultBorrowExchangePrice = 1e12;
        vault_data.configs.liquidationThreshold = 10000;
        vault_data.configs.borrowFee = 123;
        vault_data.configs.oraclePriceLiquidate = uint256(1062918) * 1e27 / 1e12;
        uint256 packed_position = (uint256(1000000000000) << 53) | 1;
        vm.mockCall(
            address(FLUID_RESOLVER),
            abi.encodeWithSignature("getPositionDataRaw(address,uint256)", FLUID_T1_WSTETH_USDC_VAULT, nft),
            abi.encode(packed_position)
        );
        vm.mockCall(
            address(FLUID_RESOLVER),
            abi.encodeCall(FLUID_RESOLVER.positionByNftId, (nft)),
            abi.encode(position, vault_data)
        );
        bytes memory data = _fluidBorrow(T1_WSTETH_USDC_INDEX, nft, 1000000).data;
        (ActionType action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, data);
        assertEq(uint256(action_type), uint256(ActionType.NOT_ALLOWED));
        vault_data.configs.oraclePriceLiquidate = uint256(1067000) * 1e27 / 1e12;
        vm.mockCall(
            address(FLUID_RESOLVER),
            abi.encodeCall(FLUID_RESOLVER.positionByNftId, (nft)),
            abi.encode(position, vault_data)
        );
        (action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, data);
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
    }

    function test_HF_NewPositionBorrowBoundary() external {
        this.test_PerformMultipleActions_FluidT1Borrow();
        uint256 nft = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        (, VaultEntireData memory vault_data) = FLUID_RESOLVER.positionByNftId(nft);
        vault_data.exchangePricesAndRates.vaultSupplyExchangePrice = 1e12;
        vault_data.exchangePricesAndRates.vaultBorrowExchangePrice = 1e12;
        vault_data.configs.liquidationThreshold = 10000;
        vault_data.configs.borrowFee = 0;
        vault_data.configs.oraclePriceLiquidate = 1.05e27;
        vm.mockCall(
            address(FLUID_RESOLVER),
            abi.encodeWithSignature("getVaultEntireData(address)", FLUID_T1_WSTETH_USDC_VAULT),
            abi.encode(vault_data)
        );
        bytes memory data = abi.encodeWithSignature(
            "operate(uint256,int256,int256,address)", uint256(0), int256(1000000), int256(1000000), address(protector)
        );
        (ActionType action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, data);
        assertEq(uint256(action_type), uint256(ActionType.NOT_ALLOWED));
        vault_data.configs.oraclePriceLiquidate = 1.053e27;
        vm.mockCall(
            address(FLUID_RESOLVER),
            abi.encodeWithSignature("getVaultEntireData(address)", FLUID_T1_WSTETH_USDC_VAULT),
            abi.encode(vault_data)
        );
        (action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, data);
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    function testFuzz_HF_FluidMixedProjectionRespectsGrossTickOrRecovery(uint256 seed, bool healthy) external {
        this.test_PerformMultipleActions_FluidT1Borrow();
        uint256 nft = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        (UserPosition memory position, VaultEntireData memory vault_data) = FLUID_RESOLVER.positionByNftId(nft);
        uint256 collateral_bits = 56 + seed % 45;
        uint256 initial_collateral = uint256(1) << collateral_bits;
        uint256 old_ratio = 79347004758035734099934266262;
        uint256 resolver_debt = old_ratio * initial_collateral / (uint256(1) << 96);
        uint256 final_collateral = 100000000000 + (seed >> 8) % 900000000000;
        uint256 repay = resolver_debt - final_collateral;
        uint256 withdraw = initial_collateral - final_collateral - 1;
        uint256 native_debt =
            old_ratio * (initial_collateral + (uint256(1) << (collateral_bits - 55))) / (uint256(1) << 96) + 1;
        native_debt -= repay - 1;
        native_debt = native_debt * 1000000001 / 1000000000 + 1;
        (int256 final_tick, uint256 write_ratio) =
            FluidTickMath.getTickAtRatio(native_debt * (uint256(1) << 96) / final_collateral);
        final_tick++;
        uint256 final_dust = (write_ratio * 10015 / 10000) * final_collateral / (uint256(1) << 96) - native_debt;
        assertLt(final_collateral, uint256(1) << 56);
        assertLt(final_dust, uint256(1) << 56);
        uint256 stored_debt =
            FluidTickMath.getRatioAtTick(final_tick) * final_collateral / (uint256(1) << 96);
        uint256 target_hf = healthy ? 1.0501e18 : 1.0499e18;
        position.supply = initial_collateral;
        position.borrow = resolver_debt;
        position.dustBorrow = 0;
        position.isSupplyPosition = false;
        position.isLiquidated = false;
        vault_data.exchangePricesAndRates.vaultSupplyExchangePrice = 1e12;
        vault_data.exchangePricesAndRates.vaultBorrowExchangePrice = 1e12;
        vault_data.configs.liquidationThreshold = 10000;
        vault_data.configs.oraclePriceLiquidate =
            Math.mulDiv(stored_debt, target_hf * 1e9, final_collateral, Math.Rounding.Ceil);
        uint256 packed_position = (uint256(1) << 1) | (uint256(1) << 2) | (uint256(1) << 21)
            | (((uint256(1) << 63) | (collateral_bits - 55)) << 45);
        vm.mockCall(
            address(FLUID_RESOLVER),
            abi.encodeWithSignature("getPositionDataRaw(address,uint256)", FLUID_T1_WSTETH_USDC_VAULT, nft),
            abi.encode(packed_position)
        );
        vm.mockCall(
            address(FLUID_RESOLVER),
            abi.encodeCall(FLUID_RESOLVER.positionByNftId, (nft)),
            abi.encode(position, vault_data)
        );
        bytes memory data = abi.encodeWithSignature(
            "operate(uint256,int256,int256,address)", nft, -int256(withdraw), -int256(repay), address(protector)
        );
        (ActionType action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, data);
        assertEq(
            uint256(action_type),
            uint256(healthy || final_tick <= 1 ? ActionType.ALLOWED_WITH_BALANCE_ROUNDING : ActionType.NOT_ALLOWED)
        );
    }

    function test_HF_BorrowWithdrawalAndRecovery() external {
        this.test_PerformMultipleActions_FluidT1Borrow();
        uint256 nft = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        (UserPosition memory position, VaultEntireData memory vault_data) = FLUID_RESOLVER.positionByNftId(nft);
        uint256 borrowed = 1e6;
        uint256 debt_after =
            position.borrow + borrowed + Math.mulDiv(borrowed, vault_data.configs.borrowFee, 1e4, Math.Rounding.Ceil);
        uint256 price = Math.mulDiv(debt_after, 1.05001e18, 1e18, Math.Rounding.Ceil) * 1e27 * 1e4 / position.supply
            / vault_data.configs.liquidationThreshold;
        vault_data.configs.oraclePriceLiquidate = price * 99998 / 100000;
        vm.mockCall(
            vault_data.configs.oracle,
            abi.encodeWithSignature("getExchangeRateLiquidate()"),
            abi.encode(vault_data.configs.oraclePriceLiquidate)
        );
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _fluidBorrow(T1_WSTETH_USDC_INDEX, nft, borrowed);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        vault_data.configs.oraclePriceLiquidate = price * 1003 / 1000;
        vm.mockCall(
            vault_data.configs.oracle,
            abi.encodeWithSignature("getExchangeRateLiquidate()"),
            abi.encode(vault_data.configs.oraclePriceLiquidate)
        );
        (ActionType action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, actions[0].data);
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        vm.clearMockedCalls();
        (position, vault_data) = FLUID_RESOLVER.positionByNftId(nft);
        assertGt(position.borrow, debt_after - 100);
        uint256 withdraw_amount = 1e12;
        price = Math.mulDiv(position.borrow, 1.05001e18, 1e18, Math.Rounding.Ceil) * 1e27 * 1e4
            / (position.supply - withdraw_amount) / vault_data.configs.liquidationThreshold;
        vault_data.configs.oraclePriceLiquidate = price * 99998 / 100000;
        vm.mockCall(
            vault_data.configs.oracle,
            abi.encodeWithSignature("getExchangeRateLiquidate()"),
            abi.encode(vault_data.configs.oraclePriceLiquidate)
        );
        actions[0] = _fluidWithdraw(T1_WSTETH_USDC_INDEX, nft, withdraw_amount);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        vault_data.configs.oraclePriceLiquidate = price * 1003 / 1000;
        vm.mockCall(
            vault_data.configs.oracle,
            abi.encodeWithSignature("getExchangeRateLiquidate()"),
            abi.encode(vault_data.configs.oraclePriceLiquidate)
        );
        (action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, actions[0].data);
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        vault_data.configs.oraclePriceLiquidate = price * 99 / 100;
        vm.mockCall(
            vault_data.configs.oracle,
            abi.encodeWithSignature("getExchangeRateLiquidate()"),
            abi.encode(vault_data.configs.oraclePriceLiquidate)
        );
        (action_type,,) = reader.getActionTypeByCalldata(
            protector, T1_WSTETH_USDC_INDEX, _fluidRepay(T1_WSTETH_USDC_INDEX, nft, USDC, 1e6).data
        );
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        (action_type,,) = reader.getActionTypeByCalldata(
            protector, T1_WSTETH_USDC_INDEX, _fluidSupply(T1_WSTETH_USDC_INDEX, nft, WST_ETH, 1e12).data
        );
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        actions[0] = _fluidRepay(T1_WSTETH_USDC_INDEX, nft, USDC, 1e6);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _fluidSupply(T1_WSTETH_USDC_INDEX, nft, WST_ETH, 1e12);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        assertEq(IERC20Extended(USDC).allowance(address(protector), FLUID_T1_WSTETH_USDC_VAULT), 0);
        actions[0] = _fluidWithdraw(T1_WSTETH_USDC_INDEX, nft, 1);
        actions[0].data = abi.encodeWithSignature(
            "operate(uint256,int256,int256,address)", nft, type(int256).min, type(int256).min, address(protector)
        );
        (action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, actions[0].data);
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
    }
}

contract MorphoFlashHealthFactorForkTest is MorphoFlashLoanTest {
    function test_HF_FlashCallbackRejectsDeepBorrow() external {
        uint256 price = IMorphoOracle(MORPHO_MARKET_ORACLE_WETH_USDC).price();
        vm.mockCall(MORPHO_MARKET_ORACLE_WETH_USDC, abi.encodeCall(IMorphoOracle.price, ()), abi.encode(price / 2));
        bytes memory callback_error = abi.encodeWithSignature("Error(string)", "E_41");
        vm.expectRevert(abi.encodeWithSignature("Error(string)", string(callback_error)));
        this.test_PerformMultipleActions_MorphoFlashLoanOpensLeveragedPosition();
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), 0);
    }
}

contract AaveFlashHealthFactorForkTest is AaveFlashLoanTest {
    function test_HF_FlashCallbackRejectsDeepBorrow() external {
        IAaveOracle oracle =
            IAaveOracle(IAavePoolAddressesProvider(IAavePool(AAVE_POOL).ADDRESSES_PROVIDER()).getPriceOracle());
        uint256 price = oracle.getAssetPrice(WETH);
        vm.mockCall(address(oracle), abi.encodeCall(IAaveOracle.getAssetPrice, (WETH)), abi.encode(price / 2));
        bytes memory callback_error = abi.encodeWithSignature("Error(string)", "E_41");
        vm.expectRevert(abi.encodeWithSignature("Error(string)", string(callback_error)));
        this.test_PerformMultipleActions_AaveFlashLoanOpensLeveragedPosition();
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), 0);
    }
}
