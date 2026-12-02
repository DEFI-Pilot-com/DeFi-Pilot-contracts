// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ProtectorV2, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IMorphoStaticTyping, IMorphoBase, Id, MarketParams} from "../../../src/interfaces/morpho/IMorphoMarket.sol";
import {MorphoTestBase} from "./MorphoTestBase.sol";

interface IMorphoOracle {
    function price() external view returns (uint256);
}

contract MorphoMarketForkTest is MorphoTestBase {
    // Allow-listed USDC/WETH market, params from Morpho idToMarketParams at FORK_BLOCK
    address internal constant ORACLE_WETH_USDC = 0x282FEB10549fde52bD61A6979424Ddf18A4971A2;
    address internal constant ADAPTIVE_CURVE_IRM = 0x66F30587FB8D4206918deb78ecA7d5eBbafD06DA;
    uint256 internal constant LLTV = 860000000000000000;

    address internal MORPHO_BLUE = ProtocolAddressesConfig.getArbitrumMainnetConfig().morphoMarket;

    address internal BORROWER = makeAddr("borrower");
    address internal LIQUIDATOR = makeAddr("liquidator");

    MarketParams internal marketParams;
    Id internal marketId;

    function setUp() external {
        _deployForkStand();

        marketParams = MarketParams(USDC, WETH, ORACLE_WETH_USDC, ADAPTIVE_CURVE_IRM, LLTV);
        marketId = Id.wrap(keccak256(abi.encode(marketParams)));

        deal(WETH, address(protector), 5 ether);
        deal(USDC, address(protector), 5_000e6);
        ProtocolAction[] memory actions = new ProtocolAction[](3);
        actions[0] = _activateContract(MORPHO_MARKET_INDEX, abi.encode(Id.unwrap(marketId)));
        actions[1] = _activateContract(MORPHO_FLASH_LOAN_INDEX, hex"00");
        actions[2] = _protocolAction(
            MORPHO_MARKET_INDEX,
            USDC,
            5_000e6,
            abi.encodeCall(IMorphoBase.supply, (marketParams, 5_000e6, 0, address(protector), ""))
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
    }

    function test_GetTokenBalances_EqualsMorphoAfterAccrueInterestWithMarketFee() external {
        _supplyCollateralAndBorrow(5 ether, 4_000e6);
        vm.prank(IMorphoBase(MORPHO_BLUE).owner());
        IMorphoBase(MORPHO_BLUE).setFee(marketParams, 0.1e18);
        (uint256 suppliedBefore, uint256 debtBefore) = _reported(USDC);
        vm.warp(block.timestamp + 30 days);

        (uint256 supplied, uint256 debt) = _reported(USDC);
        (uint256 collateral,) = _reported(WETH);
        IMorphoBase(MORPHO_BLUE).accrueInterest(marketParams);
        (uint256 morphoSupplied, uint256 morphoDebt, uint256 morphoCollateral) = _morphoPosition();

        assertEq(supplied, morphoSupplied);
        assertEq(debt, morphoDebt);
        assertEq(collateral, morphoCollateral);
        assertGt(supplied, suppliedBefore);
        assertGt(debt, debtBefore);
    }

    function test_GetTokenBalances_EqualsMorphoAfterBadDebtIsRealizedOnLenders() external {
        deal(WETH, BORROWER, 1 ether);
        uint256 oraclePrice = IMorphoOracle(ORACLE_WETH_USDC).price();
        // borrow 80% of the collateral value, under the 86% LLTV
        uint256 borrowed = Math.mulDiv(1 ether, oraclePrice, 1e36) * 80 / 100;
        vm.startPrank(BORROWER);
        IERC20Extended(WETH).approve(MORPHO_BLUE, 1 ether);
        IMorphoBase(MORPHO_BLUE).supplyCollateral(marketParams, 1 ether, BORROWER, "");
        IMorphoBase(MORPHO_BLUE).borrow(marketParams, borrowed, 0, BORROWER, BORROWER);
        vm.stopPrank();
        (uint256 suppliedBefore,) = _reported(USDC);

        vm.mockCall(ORACLE_WETH_USDC, abi.encodeCall(IMorphoOracle.price, ()), abi.encode(oraclePrice / 2));
        deal(USDC, LIQUIDATOR, borrowed);
        vm.startPrank(LIQUIDATOR);
        IERC20Extended(USDC).approve(MORPHO_BLUE, borrowed);
        IMorphoBase(MORPHO_BLUE).liquidate(marketParams, BORROWER, 1 ether, 0, "");
        vm.stopPrank();

        (uint256 supplied,) = _reported(USDC);
        (uint256 morphoSupplied,,) = _morphoPosition();
        (, uint128 borrowerShares,) = IMorphoStaticTyping(MORPHO_BLUE).position(marketId, BORROWER);
        assertEq(borrowerShares, 0);
        assertEq(supplied, morphoSupplied);
        assertLt(supplied, suppliedBefore);
    }

    function test_SupplyCollateral_OutsiderAddsToProtectorPositionWithoutAuthorization() external {
        deal(WETH, OUTSIDER, 1);
        deal(USDC, OUTSIDER, 1e6);

        vm.startPrank(OUTSIDER);
        IERC20Extended(WETH).approve(MORPHO_BLUE, 1);
        IMorphoBase(MORPHO_BLUE).supplyCollateral(marketParams, 1, address(protector), "");
        IERC20Extended(USDC).approve(MORPHO_BLUE, 1e6);
        IMorphoBase(MORPHO_BLUE).supply(marketParams, 1e6, 0, address(protector), "");
        vm.expectRevert(bytes("unauthorized"));
        IMorphoBase(MORPHO_BLUE).borrow(marketParams, 1, 0, address(protector), OUTSIDER);
        vm.expectRevert(bytes("unauthorized"));
        IMorphoBase(MORPHO_BLUE).withdrawCollateral(marketParams, 1, address(protector), OUTSIDER);
        vm.stopPrank();

        (uint256 collateral,) = _reported(WETH);
        (uint256 supplied,) = _reported(USDC);
        assertEq(collateral, 1);
        assertApproxEqAbs(supplied, 5_001e6, 1);
    }

    function test_PerformMultipleActions_FlashLoanUnwindsBorrowOnTheSameMarket() external {
        _supplyCollateralAndBorrow(5 ether, 4_000e6);
        deal(USDC, address(protector), IERC20Extended(USDC).balanceOf(address(protector)) + 1e6);
        (, uint128 borrowShares,) = IMorphoStaticTyping(MORPHO_BLUE).position(marketId, address(protector));

        // The nested repay spends the allowance the flash loan action set, so it covers the repay and the pull-back
        ProtocolAction[] memory nested = new ProtocolAction[](2);
        nested[0] = _protocolAction(
            MORPHO_MARKET_INDEX,
            address(0),
            0,
            abi.encodeCall(IMorphoBase.repay, (marketParams, 0, uint256(borrowShares), address(protector), ""))
        );
        nested[1] = _protocolAction(
            MORPHO_MARKET_INDEX,
            address(0),
            0,
            abi.encodeCall(
                IMorphoBase.withdrawCollateral, (marketParams, 5 ether, address(protector), address(protector))
            )
        );
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _protocolAction(
            MORPHO_FLASH_LOAN_INDEX,
            USDC,
            8_001e6,
            abi.encodeCall(
                IMorphoBase.flashLoan, (USDC, 4_000e6, abi.encodeCall(ProtectorV2.performCallbackActions, (nested)))
            )
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");

        (uint256 collateral,) = _reported(WETH);
        (, uint256 debt) = _reported(USDC);
        assertEq(collateral, 0);
        assertEq(debt, 0);
        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), 5 ether);
        assertEq(IERC20Extended(USDC).allowance(address(protector), MORPHO_BLUE), 0);
    }

    function _supplyCollateralAndBorrow(uint256 collateral, uint256 borrowed) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _protocolAction(
            MORPHO_MARKET_INDEX,
            WETH,
            collateral,
            abi.encodeCall(IMorphoBase.supplyCollateral, (marketParams, collateral, address(protector), ""))
        );
        actions[1] = _protocolAction(
            MORPHO_MARKET_INDEX,
            address(0),
            0,
            abi.encodeCall(IMorphoBase.borrow, (marketParams, borrowed, 0, address(protector), address(protector)))
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
    }

    /// @dev Position from Morpho storage after accrueInterest, converted with SharesMathLib rounding.
    function _morphoPosition() internal view returns (uint256 supplied, uint256 debt, uint256 collateral) {
        (uint256 supplyShares, uint128 borrowShares, uint128 collateralAmount) =
            IMorphoStaticTyping(MORPHO_BLUE).position(marketId, address(protector));
        (uint128 totalSupplyAssets, uint128 totalSupplyShares, uint128 totalBorrowAssets, uint128 totalBorrowShares,,) =
            IMorphoStaticTyping(MORPHO_BLUE).market(marketId);

        supplied = Math.mulDiv(supplyShares, uint256(totalSupplyAssets) + 1, uint256(totalSupplyShares) + 1e6);
        debt = Math.mulDiv(
            borrowShares, uint256(totalBorrowAssets) + 1, uint256(totalBorrowShares) + 1e6, Math.Rounding.Ceil
        );
        collateral = collateralAmount;
    }
}
