// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtectorV2, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IAaveDataProvider} from "../../../src/interfaces/aave/IAaveDataProvider.sol";
import {IAavePool} from "../../../src/interfaces/aave/IAavePool.sol";
import {IAaveOracle} from "../../../src/interfaces/aave/IAaveOracle.sol";
import {IAavePoolAddressesProvider} from "../../../src/interfaces/aave/IAavePoolAddressesProvider.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {LendingForkTestBase} from "./LendingForkTestBase.sol";

interface IAaveV3Pool {
    function supply(address asset, uint256 amount, address onBehalfOf, uint16 referralCode) external;
    function flashLoan(
        address receiverAddress,
        address[] calldata assets,
        uint256[] calldata amounts,
        uint256[] calldata interestRateModes,
        address onBehalfOf,
        bytes calldata params,
        uint16 referralCode
    ) external;
    function liquidationCall(address collateral, address debt, address user, uint256 debtToCover, bool receiveAToken)
        external;
    function getReserveNormalizedIncome(address asset) external view returns (uint256);
    function getReserveNormalizedVariableDebt(address asset) external view returns (uint256);
    function getUserAccountData(address user)
        external
        view
        returns (uint256, uint256, uint256, uint256, uint256, uint256 healthFactor);
    function FLASHLOAN_PREMIUM_TOTAL() external view returns (uint128);
    function ADDRESSES_PROVIDER() external view returns (IAaveV3AddressesProvider);
}

interface IAaveV3AddressesProvider {
    function getPoolConfigurator() external view returns (address);
    function getACLManager() external view returns (address);
    function getACLAdmin() external view returns (address);
    function getPriceOracle() external view returns (address);
}

interface IAaveV3Admin {
    function setReserveFreeze(address asset, bool freeze) external;
    function setReservePause(address asset, bool paused) external;
    function getAssetPrice(address asset) external view returns (uint256);
}

interface IAaveScaledToken {
    function scaledBalanceOf(address user) external view returns (uint256);
}

contract AaveLibraryTest is LendingForkTestBase {
    uint8 internal constant AAVE_INDEX = 2;
    uint256 internal constant RAY = 1e27;
    uint256 internal constant PERCENTAGE_FACTOR = 10_000;

    bytes4 internal constant SUPPLY = bytes4(keccak256("supply(address,uint256,address,uint16)"));
    bytes4 internal constant BORROW = bytes4(keccak256("borrow(address,uint256,uint256,uint16,address)"));
    bytes4 internal constant WITHDRAW = bytes4(keccak256("withdraw(address,uint256,address)"));
    bytes4 internal constant REPAY = bytes4(keccak256("repay(address,uint256,uint256,address)"));
    bytes4 internal constant FLASH_LOAN =
        bytes4(keccak256("flashLoan(address,address[],uint256[],uint256[],address,bytes,uint16)"));

    function setUp() public override {
        super.setUp();
        _perform(_activate(readerIndex, AAVE_INDEX, hex"00"));
    }

    function test_GetActionTypeBySelector_PoolOperationsGoToCalldataCheck() external view {
        bytes4[5] memory selectors = [SUPPLY, BORROW, WITHDRAW, REPAY, FLASH_LOAN];
        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee, address payee) =
                reader.getActionTypeBySelector(protector, AAVE_INDEX, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED), "selector type");
            assertEq(callee, AAVE_POOL, "callee is the pool");
            assertEq(payee, AAVE_POOL, "approval goes to the pool");
        }
    }

    function test_GetActionTypeBySelector_OtherPoolFunctionsRefused() external view {
        bytes4[8] memory selectors = [
            bytes4(keccak256("setUserEMode(uint8)")),
            bytes4(keccak256("setUserUseReserveAsCollateral(address,bool)")),
            bytes4(keccak256("flashLoanSimple(address,address,uint256,bytes,uint16)")),
            bytes4(keccak256("deposit(address,uint256,address,uint16)")),
            bytes4(keccak256("repayWithATokens(address,uint256,uint256)")),
            bytes4(keccak256("liquidationCall(address,address,address,uint256,bool)")),
            bytes4(keccak256("supplyWithPermit(address,uint256,address,uint16,uint256,uint8,bytes32,bytes32)")),
            bytes4(keccak256("repayWithPermit(address,uint256,uint256,address,uint256,uint8,bytes32,bytes32)"))
        ];
        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee, address payee) =
                reader.getActionTypeBySelector(protector, AAVE_INDEX, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), "selector refused");
            assertEq(callee, address(0), "no callee");
            assertEq(payee, address(0), "no approval receiver");
        }
    }

    function test_GetActionTypeBySelector_ChainWithoutAaveRefusesEverything() external {
        ProdReader1 readerWithoutAave = _deployReader(address(0), address(0), address(0));

        (ActionType actionType, address callee,) =
            readerWithoutAave.getActionTypeBySelector(protector, AAVE_INDEX, SUPPLY);

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, address(0));
    }

    /// @dev The borrow is backed by 10 000 USDC supplied first: since 3fed4d0e a borrow without collateral is refused.
    function test_GetActionTypeByCalldata_ProtectorOwnPositionInAccountedTokenAllowed() external {
        _perform(_action(AAVE_INDEX, USDC, 10_000e6, _supplyData(USDC, 10_000e6, address(protector))));
        _assertAllowed(AAVE_INDEX, _supplyData(USDC, 1e6, address(protector)), AAVE_POOL);
        _assertAllowed(AAVE_INDEX, _borrowData(WETH, 1 ether, 2, address(protector)), AAVE_POOL);
        _assertAllowed(AAVE_INDEX, _withdrawData(USDC, type(uint256).max, address(protector)), AAVE_POOL);
        _assertAllowed(AAVE_INDEX, _repayData(WETH, type(uint256).max, 2, address(protector)), AAVE_POOL);
        _assertAllowed(AAVE_INDEX, _supplyData(USDT, 1e6, address(protector)), AAVE_POOL);
    }

    /// @dev The live Arbitrum pool reports the Protector's collateral and liquidation threshold; a USDC borrow that
    ///      leaves its own health factor at 1.04 is refused (E_41), one at 1.06 passes, and the pool then reports
    ///      HF 1.06.
    function test_PerformMultipleActions_BorrowStopsAtProtocolHealthFactor105() external {
        _perform(_action(AAVE_INDEX, WETH, 5 ether, _supplyData(WETH, 5 ether, address(protector))));
        (uint256 collateral,,, uint256 threshold,,) = IAavePool(AAVE_POOL).getUserAccountData(address(protector));
        address oracle = IAavePoolAddressesProvider(IAavePool(AAVE_POOL).ADDRESSES_PROVIDER()).getPriceOracle();
        uint256 usdcPrice = IAaveOracle(oracle).getAssetPrice(USDC);
        uint256 at104 = collateral * threshold * 1e6 / 1e4 * 100 / 104 / usdcPrice;
        uint256 at106 = collateral * threshold * 1e6 / 1e4 * 100 / 106 / usdcPrice;

        ProtocolAction[] memory borrow = new ProtocolAction[](1);
        borrow[0] = _action(AAVE_INDEX, address(0), 0, _borrowData(USDC, at104, 2, address(protector)));
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_41"));
        protector.performMultipleActions(borrow, new bytes(0));

        _perform(_action(AAVE_INDEX, address(0), 0, _borrowData(USDC, at106, 2, address(protector))));
        (,,,,, uint256 healthFactor) = IAavePool(AAVE_POOL).getUserAccountData(address(protector));
        assertApproxEqRel(healthFactor, 1.06e18, 1e15, "the pool reports HF 1.06");
    }

    function test_GetActionTypeByCalldata_ThirdPartyBeneficiaryRefused() external view {
        _assertRefused(AAVE_INDEX, _supplyData(USDC, 1e6, STRANGER));
        _assertRefused(AAVE_INDEX, _borrowData(WETH, 1 ether, 2, STRANGER));
        _assertRefused(AAVE_INDEX, _withdrawData(USDC, 1e6, STRANGER));
        _assertRefused(AAVE_INDEX, _repayData(WETH, 1 ether, 2, STRANGER));
        _assertRefused(
            AAVE_INDEX,
            _flashLoanData(STRANGER, _single(USDC), _single(1e6), _single(0), address(protector), _callbackParams())
        );
        _assertRefused(
            AAVE_INDEX,
            _flashLoanData(address(protector), _single(USDC), _single(1e6), _single(0), STRANGER, _callbackParams())
        );
    }

    function test_GetActionTypeByCalldata_UnaccountedAssetRefused() external view {
        _assertRefused(AAVE_INDEX, _supplyData(DAI, 1e18, address(protector)));
        _assertRefused(AAVE_INDEX, _borrowData(DAI, 1e18, 2, address(protector)));
        _assertRefused(AAVE_INDEX, _withdrawData(DAI, 1e18, address(protector)));
        _assertRefused(AAVE_INDEX, _repayData(DAI, 1e18, 2, address(protector)));
        _assertRefused(AAVE_INDEX, _supplyData(address(noMarketToken), 1e18, address(protector)));
        _assertRefused(AAVE_INDEX, _supplyData(address(0), 1e18, address(protector)));
        _assertRefused(
            AAVE_INDEX,
            _flashLoanData(
                address(protector), _single(DAI), _single(1e18), _single(0), address(protector), _callbackParams()
            )
        );
    }

    function test_GetActionTypeByCalldata_NonVariableRateModeRefused() external view {
        _assertRefused(AAVE_INDEX, _borrowData(WETH, 1 ether, 1, address(protector)));
        _assertRefused(AAVE_INDEX, _borrowData(WETH, 1 ether, 0, address(protector)));
        _assertRefused(AAVE_INDEX, _repayData(WETH, 1 ether, 1, address(protector)));
        _assertRefused(
            AAVE_INDEX,
            _flashLoanData(
                address(protector), _single(USDC), _single(1e6), _single(2), address(protector), _callbackParams()
            )
        );
        _assertRefused(
            AAVE_INDEX,
            _flashLoanData(
                address(protector), _single(USDC), _single(1e6), _single(1), address(protector), _callbackParams()
            )
        );
    }

    function test_GetActionTypeByCalldata_NonCanonicalLengthRefused() external view {
        _assertRefused(AAVE_INDEX, bytes.concat(_supplyData(USDC, 1e6, address(protector)), bytes32(0)));
        _assertRefused(AAVE_INDEX, bytes.concat(_borrowData(WETH, 1 ether, 2, address(protector)), bytes32(0)));
        _assertRefused(AAVE_INDEX, bytes.concat(_withdrawData(USDC, 1e6, address(protector)), bytes32(0)));
        _assertRefused(AAVE_INDEX, bytes.concat(_repayData(WETH, 1 ether, 2, address(protector)), bytes32(0)));
    }

    function test_GetActionTypeByCalldata_UnsupportedSelectorRefused() external view {
        (ActionType actionType, address callee,) = reader.getActionTypeByCalldata(
            protector, AAVE_INDEX, abi.encodeWithSignature("setUserEMode(uint8)", uint8(1))
        );

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, address(0));
    }

    function test_GetActionTypeByCalldata_FlashLoanIntoCallbackAllowed() external view {
        address[] memory assets = new address[](2);
        assets[0] = USDC;
        assets[1] = USDT;
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 1e6;
        amounts[1] = 1e6;

        (ActionType actionType, address callee, address payee) = reader.getActionTypeByCalldata(
            protector,
            AAVE_INDEX,
            _flashLoanData(address(protector), assets, amounts, new uint256[](2), address(protector), _callbackParams())
        );

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_CALLBACK_AND_BALANCE_DELTA_LIMIT));
        assertEq(callee, AAVE_POOL);
        assertEq(payee, AAVE_POOL);
    }

    function test_GetActionTypeByCalldata_MalformedFlashLoanRefused() external view {
        address[] memory twoAssets = new address[](2);
        twoAssets[0] = USDC;
        twoAssets[1] = WETH;
        _assertRefused(
            AAVE_INDEX,
            _flashLoanData(
                address(protector),
                new address[](0),
                new uint256[](0),
                new uint256[](0),
                address(protector),
                _callbackParams()
            )
        );
        _assertRefused(
            AAVE_INDEX,
            _flashLoanData(
                address(protector), twoAssets, _single(1e6), new uint256[](2), address(protector), _callbackParams()
            )
        );
        _assertRefused(
            AAVE_INDEX,
            _flashLoanData(
                address(protector), twoAssets, new uint256[](2), _single(0), address(protector), _callbackParams()
            )
        );
        _assertRefused(
            AAVE_INDEX,
            _flashLoanData(
                address(protector), _single(USDC), _single(0), _single(0), address(protector), _callbackParams()
            )
        );
        _assertRefused(
            AAVE_INDEX,
            _flashLoanData(address(protector), _single(USDC), _single(1e6), _single(0), address(protector), hex"0000")
        );
        _assertRefused(
            AAVE_INDEX,
            _flashLoanData(
                address(protector),
                _single(USDC),
                _single(1e6),
                _single(0),
                address(protector),
                abi.encodeCall(ProtectorV2.performMultipleActions, (new ProtocolAction[](0), new bytes(0)))
            )
        );
    }

    function test_GetTokenBalances_ReportsScaledBalancesTimesIndexes() external {
        _perform(_action(AAVE_INDEX, USDC, 10_000e6, _supplyData(USDC, 10_000e6, address(protector))));
        _perform(_action(AAVE_INDEX, address(0), 0, _borrowData(WETH, 1 ether, 2, address(protector))));
        vm.warp(block.timestamp + 30 days);

        (address aUsdc,,) = IAaveDataProvider(AAVE_DATA_PROVIDER).getReserveTokensAddresses(USDC);
        (,, address debtWeth) = IAaveDataProvider(AAVE_DATA_PROVIDER).getReserveTokensAddresses(WETH);
        uint256 income = IAaveV3Pool(AAVE_POOL).getReserveNormalizedIncome(USDC);
        uint256 debtIndex = IAaveV3Pool(AAVE_POOL).getReserveNormalizedVariableDebt(WETH);
        uint256 expectedSupply = IAaveScaledToken(aUsdc).scaledBalanceOf(address(protector)) * income / RAY;
        uint256 expectedDebt =
            (IAaveScaledToken(debtWeth).scaledBalanceOf(address(protector)) * debtIndex + RAY - 1) / RAY;

        assertEq(_reported(USDC, false), expectedSupply, "supply is scaled balance times income, rounded down");
        assertEq(_reported(WETH, true), expectedDebt, "debt is scaled balance times debt index, rounded up");
        assertGt(expectedSupply, 10_000e6, "supply earned interest without any interaction");
        assertGt(expectedDebt, 1 ether, "debt accrued interest without any interaction");
    }

    function test_GetMainTokenTotalBalance_EqualsWalletPlusSupplyMinusDebt() external {
        _perform(_action(AAVE_INDEX, USDC, 10_000e6, _supplyData(USDC, 10_000e6, address(protector))));
        _perform(_action(AAVE_INDEX, address(0), 0, _borrowData(WETH, 1 ether, 2, address(protector))));
        vm.warp(block.timestamp + 7 days);

        assertEq(protector.getMainTokenTotalBalance(), _navFromAave());
    }

    function test_GetTokenBalances_ReportsAuxTokenPosition() external {
        _perform(_action(AAVE_INDEX, USDC, 10_000e6, _supplyData(USDC, 10_000e6, address(protector))));
        _perform(_action(AAVE_INDEX, address(0), 0, _borrowData(USDT, 1_000e6, 2, address(protector))));

        (,, address debtUsdt) = IAaveDataProvider(AAVE_DATA_PROVIDER).getReserveTokensAddresses(USDT);
        assertEq(_reported(USDT, true), IERC20Extended(debtUsdt).balanceOf(address(protector)));
        assertApproxEqAbs(_reported(USDT, true), 1_000e6, 1, "debt of the borrow, rounded up");
    }

    function test_GetTokenBalances_AuxTokenWithoutReserveReportsNothing() external {
        _perform(_activate(auxReaderIndex, NO_MARKET_AUX_INDEX, hex"00"));
        deal(address(noMarketToken), address(protector), 1e18);

        assertEq(_reported(address(noMarketToken), false), 0);
        assertEq(_reported(address(noMarketToken), true), 0);
    }

    function test_GetMainTokenTotalBalance_StrangerSupplyOnBehalfIsCounted() external {
        int256 navBefore = protector.getMainTokenTotalBalance();
        deal(USDC, STRANGER, 100e6);
        vm.startPrank(STRANGER);
        IERC20Extended(USDC).approve(AAVE_POOL, 100e6);
        IAaveV3Pool(AAVE_POOL).supply(USDC, 100e6, address(protector), 0);
        vm.stopPrank();

        assertEq(protector.getMainTokenTotalBalance(), _navFromAave());
        uint256 gain = uint256(protector.getMainTokenTotalBalance() - navBefore);
        // 100 USDC at the feed prices, give or take one USDC unit lost to the protocol's share rounding
        uint256 giftValue = protector.getMainTokenValue(protector.USDC_INDEX(), 100e6);
        assertApproxEqAbs(gain, giftValue, protector.getMainTokenValue(protector.USDC_INDEX(), 1) + 1, "gift value");
    }

    function test_GetMainTokenTotalBalance_StrangerSupplyOfUnaccountedAssetIgnored() external {
        int256 navBefore = protector.getMainTokenTotalBalance();
        deal(ARB, STRANGER, 100e18);
        vm.startPrank(STRANGER);
        IERC20Extended(ARB).approve(AAVE_POOL, 100e18);
        IAaveV3Pool(AAVE_POOL).supply(ARB, 100e18, address(protector), 0);
        vm.stopPrank();

        assertEq(protector.getMainTokenTotalBalance(), navBefore);
    }

    function test_GetMainTokenTotalBalance_BrokenDataProviderReverts() external {
        _perform(_action(AAVE_INDEX, USDC, 10_000e6, _supplyData(USDC, 10_000e6, address(protector))));

        vm.mockCallRevert(
            AAVE_DATA_PROVIDER,
            abi.encodeWithSelector(IAaveDataProvider.getReserveTokensAddresses.selector),
            "aave down"
        );
        vm.expectRevert(bytes("aave down"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetMainTokenTotalBalance_BrokenATokenReverts() external {
        _perform(_action(AAVE_INDEX, USDC, 10_000e6, _supplyData(USDC, 10_000e6, address(protector))));
        (address aUsdc,,) = IAaveDataProvider(AAVE_DATA_PROVIDER).getReserveTokensAddresses(USDC);

        vm.mockCallRevert(aUsdc, abi.encodeWithSelector(IERC20.balanceOf.selector), "aToken down");
        vm.expectRevert(bytes("aToken down"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetTokenBalances_ActiveAaveSlotWithoutDataProviderReverts() external {
        ProdReader1 readerWithoutAave = _deployReader(address(0), address(0), address(0));

        // the data provider read hits an address without code and returns nothing to decode
        vm.expectRevert(bytes(""));
        readerWithoutAave.getTokenBalances(protector, bytes32(uint256(1) << AAVE_INDEX));
    }

    function test_PerformMultipleActions_RemovingAuxSlotOfAaveDebtRefused() external {
        _perform(_action(AAVE_INDEX, WETH, 1 ether, _supplyData(WETH, 1 ether, address(protector))));
        _perform(_action(AAVE_INDEX, address(0), 0, _borrowData(USDT, 100e6, 2, address(protector))));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activate(auxReaderIndex, USDT_AUX_INDEX, "");
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_55"));
        protector.performMultipleActions(actions, new bytes(0));
    }

    /// NAV-OUT-3, accepted (decision 137, accepted-findings "An emergency action may leave the NAV incomplete"): an
    /// emergency removal of the debt token's aux slot drops the Aave debt from NAV together with the borrowed USDT held
    /// in the wallet, so NAV stays where it was.
    function test_GetMainTokenTotalBalance_AaveDebtLeavesNavAfterEmergencyAuxRemoval() external {
        _perform(_action(AAVE_INDEX, WETH, 1 ether, _supplyData(WETH, 1 ether, address(protector))));
        _perform(_action(AAVE_INDEX, address(0), 0, _borrowData(USDT, 100e6, 2, address(protector))));
        int256 navBefore = protector.getMainTokenTotalBalance();

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activate(auxReaderIndex, USDT_AUX_INDEX, "");
        _performEmergency(actions);

        assertEq(_reported(USDT, true), 0, "the USDT debt is no longer reported");
        assertApproxEqRel(
            protector.getMainTokenTotalBalance(), navBefore, 1e14, "debt and borrowed USDT leave together"
        );
    }

    function test_GetMainTokenTotalBalance_RemovedAuxCollateralSkippedDebtKept() external {
        deal(WBTC, address(protector), 0.1e8);
        _perform(_action(AAVE_INDEX, WBTC, 0.1e8, _supplyData(WBTC, 0.1e8, address(protector))));
        _perform(_action(AAVE_INDEX, address(0), 0, _borrowData(USDC, 1_000e6, 2, address(protector))));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activate(auxReaderIndex, WBTC_AUX_INDEX, "");
        _performEmergency(actions);

        (,, address debtUsdc) = IAaveDataProvider(AAVE_DATA_PROVIDER).getReserveTokensAddresses(USDC);
        assertEq(
            _reported(USDC, true), IERC20Extended(debtUsdc).balanceOf(address(protector)), "USDC debt still reported"
        );
        assertEq(protector.getMainTokenTotalBalance(), _navFromAave(), "only the WBTC leg left NAV");
    }

    function test_PerformMultipleActions_DeactivatingAaveSlotWithPositionRefused() external {
        _perform(_action(AAVE_INDEX, USDC, 10_000e6, _supplyData(USDC, 10_000e6, address(protector))));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activate(readerIndex, AAVE_INDEX, "");
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_55"));
        protector.performMultipleActions(actions, new bytes(0));
    }

    function test_PerformMultipleActions_FrozenReserveStillAllowsWithdrawAndRepay() external {
        _perform(_action(AAVE_INDEX, USDC, 10_000e6, _supplyData(USDC, 10_000e6, address(protector))));
        _perform(_action(AAVE_INDEX, address(0), 0, _borrowData(USDC, 1_000e6, 2, address(protector))));
        _aaveAdmin().setReserveFreeze(USDC, true);

        _perform(_action(AAVE_INDEX, USDC, 500e6, _repayData(USDC, 500e6, 2, address(protector))));
        _perform(_action(AAVE_INDEX, address(0), 0, _withdrawData(USDC, 1_000e6, address(protector))));

        assertEq(protector.getMainTokenTotalBalance(), _navFromAave());
    }

    function test_PerformMultipleActions_FrozenReserveRefusesSupply() external {
        _aaveAdmin().setReserveFreeze(USDC, true);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _action(AAVE_INDEX, USDC, 1_000e6, _supplyData(USDC, 1_000e6, address(protector)));
        vm.prank(PILOT);
        vm.expectRevert(_reraised(abi.encodeWithSignature("ReserveFrozen()")));
        protector.performMultipleActions(actions, new bytes(0));
    }

    function test_GetMainTokenTotalBalance_PausedReserveStillReadsBalances() external {
        _perform(_action(AAVE_INDEX, USDC, 10_000e6, _supplyData(USDC, 10_000e6, address(protector))));
        _aaveAdmin().setReservePause(USDC, true);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _action(AAVE_INDEX, address(0), 0, _withdrawData(USDC, 1_000e6, address(protector)));
        vm.prank(PILOT);
        vm.expectRevert(_reraised(abi.encodeWithSignature("ReservePaused()")));
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(protector.getMainTokenTotalBalance(), _navFromAave());
    }

    function test_GetMainTokenTotalBalance_FollowsThirdPartyLiquidation() external {
        _perform(_action(AAVE_INDEX, WETH, 5 ether, _supplyData(WETH, 5 ether, address(protector))));
        _perform(_action(AAVE_INDEX, address(0), 0, _borrowData(USDC, 9_000e6, 2, address(protector))));
        (address aWeth,,) = IAaveDataProvider(AAVE_DATA_PROVIDER).getReserveTokensAddresses(WETH);
        uint256 collateralBefore = IERC20Extended(aWeth).balanceOf(address(protector));

        IAaveV3AddressesProvider provider = IAaveV3Pool(AAVE_POOL).ADDRESSES_PROVIDER();
        address oracle = provider.getPriceOracle();
        uint256 wethPrice = IAaveV3Admin(oracle).getAssetPrice(WETH);
        vm.mockCall(oracle, abi.encodeCall(IAaveV3Admin.getAssetPrice, (WETH)), abi.encode(wethPrice * 85 / 100));
        (,,,,, uint256 healthFactor) = IAaveV3Pool(AAVE_POOL).getUserAccountData(address(protector));
        assertLt(healthFactor, 1e18, "position became liquidatable");

        deal(USDC, STRANGER, 4_000e6);
        vm.startPrank(STRANGER);
        IERC20Extended(USDC).approve(AAVE_POOL, 4_000e6);
        IAaveV3Pool(AAVE_POOL).liquidationCall(WETH, USDC, address(protector), 4_000e6, false);
        vm.stopPrank();

        assertLt(IERC20Extended(aWeth).balanceOf(address(protector)), collateralBefore, "collateral seized");
        assertEq(
            _reported(WETH, false), IERC20Extended(aWeth).balanceOf(address(protector)), "collateral reported as left"
        );
        assertEq(protector.getMainTokenTotalBalance(), _navFromAave(), "NAV follows the liquidated position");
    }

    function test_PerformMultipleActions_AaveFlashLoanRepaysAmountPlusPremium() external {
        uint256 amount = 2_000;
        uint256 premium =
            (amount * IAaveV3Pool(AAVE_POOL).FLASHLOAN_PREMIUM_TOTAL() + PERCENTAGE_FACTOR - 1) / PERCENTAGE_FACTOR;
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));

        _perform(_flashLoanAction(USDC, amount, premium, new ProtocolAction[](0)));

        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), usdcBefore - premium, "premium paid, loan repaid");
        assertEq(IERC20Extended(USDC).allowance(address(protector), AAVE_POOL), 0, "allowance reset");
    }

    /// R-LEND-2 = K-03 = CHK-FLASH-2, accepted (decision 204): a nested action that approves the flash-loan token to
    /// the same pool resets that approval to zero and the pool can not pull the loan back. The recipe: the nested
    /// action carries no approved_tokens and spends the outer allowance, set to loan + premium + nested spend.
    function test_PerformMultipleActions_AaveFlashLoanWithNestedAaveActionRepays() external {
        uint256 amount = 2_000;
        uint256 premium =
            (amount * IAaveV3Pool(AAVE_POOL).FLASHLOAN_PREMIUM_TOTAL() + PERCENTAGE_FACTOR - 1) / PERCENTAGE_FACTOR;
        ProtocolAction[] memory nested = new ProtocolAction[](2);
        nested[0] = _action(AAVE_INDEX, address(0), 0, _supplyData(USDC, amount, address(protector)));
        nested[1] = _action(AAVE_INDEX, address(0), 0, _withdrawData(USDC, type(uint256).max, address(protector)));
        ProtocolAction memory flash = _flashLoanAction(USDC, amount, premium, nested);
        flash.approved_amounts[0] = amount + premium + amount;

        _perform(flash);

        assertEq(IERC20Extended(USDC).allowance(address(protector), AAVE_POOL), 0);
    }

    /// The same loan with the nested supply approving USDC to the pool itself: the nested reset zeroes the outer
    /// allowance and the pool can not pull the loan back.
    function test_PerformMultipleActions_AaveFlashLoanNestedApprovalOfTheSameTokenResetsTheRepayment() external {
        uint256 amount = 2_000;
        uint256 premium =
            (amount * IAaveV3Pool(AAVE_POOL).FLASHLOAN_PREMIUM_TOTAL() + PERCENTAGE_FACTOR - 1) / PERCENTAGE_FACTOR;
        ProtocolAction[] memory nested = new ProtocolAction[](2);
        nested[0] = _action(AAVE_INDEX, USDC, amount, _supplyData(USDC, amount, address(protector)));
        nested[1] = _action(AAVE_INDEX, address(0), 0, _withdrawData(USDC, type(uint256).max, address(protector)));

        vm.expectRevert();
        _perform(_flashLoanAction(USDC, amount, premium, nested));
    }

    function test_ExecuteOperation_StrangerFlashLoanToProtectorRefused() external {
        ProtocolAction[] memory nested = new ProtocolAction[](1);
        nested[0] = _action(AAVE_INDEX, address(0), 0, _withdrawData(USDC, 1e6, address(protector)));

        vm.prank(STRANGER);
        vm.expectRevert(bytes("E_71"));
        IAaveV3Pool(AAVE_POOL)
            .flashLoan(
                address(protector),
                _single(USDC),
                _single(1e6),
                _single(0),
                STRANGER,
                abi.encodeCall(ProtectorV2.performCallbackActions, (nested)),
                0
            );
    }

    /// @dev The governance executor of the pinned block is both ACL admin and pool admin.
    function _aaveAdmin() internal returns (IAaveV3Admin configurator) {
        IAaveV3AddressesProvider provider = IAaveV3Pool(AAVE_POOL).ADDRESSES_PROVIDER();
        configurator = IAaveV3Admin(provider.getPoolConfigurator());
        vm.prank(provider.getACLAdmin());
    }

    /// @dev NAV of the basket from wallet balances and Aave aToken and variable debt balances; aux tokens hold nothing.
    function _navFromAave() internal view returns (int256 nav) {
        for (uint8 i; i < protector.TOKEN_COUNT(); i++) {
            address token = address(protector.getToken(i).token);
            (address aToken,, address debtToken) =
                IAaveDataProvider(AAVE_DATA_PROVIDER).getReserveTokensAddresses(token);
            int256 net = int256(IERC20Extended(token).balanceOf(address(protector)));
            if (token == WETH) net += int256(address(protector).balance);
            net += int256(IERC20Extended(aToken).balanceOf(address(protector)));
            net -= int256(IERC20Extended(debtToken).balanceOf(address(protector)));
            uint256 value = protector.getMainTokenValue(i, uint256(net >= 0 ? net : -net));
            nav += net >= 0 ? int256(value) : -int256(value);
        }
    }

    function _single(address value) internal pure returns (address[] memory array) {
        array = new address[](1);
        array[0] = value;
    }

    function _single(uint256 value) internal pure returns (uint256[] memory array) {
        array = new uint256[](1);
        array[0] = value;
    }

    function _callbackParams() internal pure returns (bytes memory) {
        return abi.encodeCall(ProtectorV2.performCallbackActions, (new ProtocolAction[](0)));
    }

    function _flashLoanAction(address asset, uint256 amount, uint256 premium, ProtocolAction[] memory nested)
        internal
        view
        returns (ProtocolAction memory)
    {
        return _action(
            AAVE_INDEX,
            asset,
            amount + premium,
            _flashLoanData(
                address(protector),
                _single(asset),
                _single(amount),
                _single(0),
                address(protector),
                abi.encodeCall(ProtectorV2.performCallbackActions, (nested))
            )
        );
    }

    function _supplyData(address asset, uint256 amount, address onBehalfOf) internal pure returns (bytes memory) {
        return abi.encodeWithSelector(SUPPLY, asset, amount, onBehalfOf, uint16(0));
    }

    function _borrowData(address asset, uint256 amount, uint256 rateMode, address onBehalfOf)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encodeWithSelector(BORROW, asset, amount, rateMode, uint16(0), onBehalfOf);
    }

    function _withdrawData(address asset, uint256 amount, address to) internal pure returns (bytes memory) {
        return abi.encodeWithSelector(WITHDRAW, asset, amount, to);
    }

    function _repayData(address asset, uint256 amount, uint256 rateMode, address onBehalfOf)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encodeWithSelector(REPAY, asset, amount, rateMode, onBehalfOf);
    }

    function _flashLoanData(
        address receiver,
        address[] memory assets,
        uint256[] memory amounts,
        uint256[] memory rateModes,
        address onBehalfOf,
        bytes memory params
    ) internal pure returns (bytes memory) {
        return abi.encodeWithSelector(FLASH_LOAN, receiver, assets, amounts, rateModes, onBehalfOf, params, uint16(0));
    }
}
