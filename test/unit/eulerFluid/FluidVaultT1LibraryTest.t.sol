// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtectorV2, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {
    IFluidLiquidityResolver,
    UserPosition,
    VaultEntireData
} from "../../../src/interfaces/fluid/IFluidLiquidityResolver.sol";
import {IFluidVaultResolver} from "../../../src/interfaces/fluid/IFluidVaultResolver.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {FluidTickMath} from "../../../src/protocolReaders/libraries/FluidTickMath.sol";
import {FluidVaultT1Library} from "../../../src/protocolReaders/fluidVaultT1Library.sol";
import {FluidFTokenLibrary} from "../../../src/protocolReaders/fluidFTokenLibrary.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {EulerFluidForkTestBase} from "./EulerFluidForkTestBase.sol";

interface IFluidVaultT1 {
    function operate(uint256 nftId, int256 newCol, int256 newDebt, address to)
        external
        payable
        returns (uint256, int256, int256);
}

interface IFluidVaultT1Liquidate {
    function liquidate(uint256 debtAmt, uint256 colPerUnitDebt, address to, bool absorb)
        external
        payable
        returns (uint256 actualDebtAmt, uint256 actualColAmt);
}

interface IFluidOracle {
    function getExchangeRate() external view returns (uint256);
    function getExchangeRateOperate() external view returns (uint256);
    function getExchangeRateLiquidate() external view returns (uint256);
    function getExchangeRateOperateWrite() external returns (uint256);
    function getExchangeRateLiquidateWrite() external returns (uint256);
}

/// @notice FluidVaultT1Library through ProdReader2 on Arbitrum. Vaults (collateral / debt): wstETH / USDC (slot 177),
///         ETH / USDC (slot 178), wstETH / ETH (slot 179) and ETH / USDT0 (slot 180); wstETH is aux 0, USDT0 aux 1,
///         native ETH is accounted as the basket WETH.
contract FluidVaultT1LibraryTest is EulerFluidForkTestBase {
    address internal constant T1_WSTETH_USDC = 0xA0F83Fc5885cEBc0420ce7C7b139Adc80c4F4D91;
    address internal constant T1_ETH_USDC = 0xeAbBfca72F8a8bf14C4ac59e69ECB2eB69F0811C;
    address internal constant T1_WSTETH_ETH = 0x1c2bB46f36561bc4F05A94BD50916496aa501078;
    address internal constant T1_ETH_USDT0 = 0xbEC491FeF7B4f666b270F9D5E5C3f443cBf20991;
    address internal constant T1_WEETH_USDC = 0x4045720a33193b4Fe66c94DFbc8D37B0b4D9B469;
    address internal constant T2_SMART_COLLATERAL = 0x3996464c0fCCa8183e13ea5E5e74375e2c8744Dd;

    uint8 internal constant WSTETH_USDC_SLOT = 177;
    uint8 internal constant ETH_USDC_SLOT = 178;
    uint8 internal constant WSTETH_ETH_SLOT = 179;
    uint8 internal constant ETH_USDT0_SLOT = 180;
    uint8 internal constant FREE_SLOT = 181;

    bytes4 internal constant OPERATE = IFluidVaultT1.operate.selector;
    /// @dev action_balance_rounding_limit of the Arbitrum deployment config (0.1%): the rounding the owner accepts
    ///      inside actions; Fluid itself rounds against the position by a few units (vaultT1/coreModule/main.sol).
    uint256 internal constant ROUNDING_LIMIT = 1e15;

    IFluidLiquidityResolver internal resolver;

    function setUp() public override {
        super.setUp();
        resolver = IFluidLiquidityResolver(addresses.fluidVaultResolver);
    }

    function test_CheckReaderData_UnboundSlotOfAccountedVaultAccepted() external {
        _writeSlot(WSTETH_USDC_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0)));
        _writeSlot(FREE_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0)));

        assertEq(
            protector.reader_data(reader, FREE_SLOT), abi.encode(T1_WSTETH_USDC, uint256(0)), "several unbound slots"
        );
        assertTrue(
            reader.checkReaderData(protector, ETH_USDC_SLOT, abi.encode(T1_ETH_USDC, uint256(0))), "native collateral"
        );
        assertTrue(
            reader.checkReaderData(protector, WSTETH_ETH_SLOT, abi.encode(T1_WSTETH_ETH, uint256(0))), "native debt"
        );
    }

    function test_CheckReaderData_ProtectorPositionBound() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);

        assertEq(protector.reader_data(reader, WSTETH_USDC_SLOT), abi.encode(T1_WSTETH_USDC, nft));
        (UserPosition memory position,) = resolver.positionByNftId(nft);
        assertEq(position.owner, address(protector));
    }

    function test_CheckReaderData_ForeignOrMisplacedPositionRefused() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        uint256 strangerNft = _strangerPosition(T1_WSTETH_USDC);

        assertFalse(
            reader.checkReaderData(protector, FREE_SLOT, abi.encode(T1_WSTETH_USDC, strangerNft)), "not the Protector's"
        );
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(T1_ETH_USDC, nft)), "another vault");
        assertFalse(
            reader.checkReaderData(protector, FREE_SLOT, abi.encode(T1_WSTETH_USDC, nft)), "bound in another slot"
        );
        assertTrue(
            reader.checkReaderData(protector, WSTETH_USDC_SLOT, abi.encode(T1_WSTETH_USDC, nft)),
            "rebinding its own slot"
        );
    }

    function test_CheckReaderData_UnlistedOrSmartVaultRefused() external view {
        assertFalse(
            reader.checkReaderData(protector, FREE_SLOT, abi.encode(T2_SMART_COLLATERAL, uint256(0))),
            "smart collateral"
        );
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(STRANGER, uint256(0))), "not a vault");
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(USDC, uint256(0))), "a token");
    }

    function test_CheckReaderData_VaultWithUnaccountedTokenRefused() external view {
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(T1_WEETH_USDC, uint256(0))));
    }

    function test_CheckReaderData_VaultWithoutTokenRefused() external {
        VaultEntireData memory vaultData = IFluidVaultResolver(address(resolver)).getVaultEntireData(T1_WSTETH_USDC);
        vaultData.constantVariables.borrowToken.token0 = address(0);
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidVaultResolver.getVaultEntireData, (T1_WSTETH_USDC)),
            abi.encode(vaultData)
        );

        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0))));
    }

    function test_CheckReaderData_MalformedPayloadRefused() external view {
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(T1_WSTETH_USDC)));
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0), uint256(0))));
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(address(0), uint256(0))));
    }

    function test_CheckReaderData_ResolverMissingOrFailingRefused() external {
        ProdReader2 readerWithoutFluid = _deployReader(address(0), address(0), address(0), address(0), address(0));
        assertFalse(
            readerWithoutFluid.checkReaderData(protector, FREE_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0))),
            "no resolver"
        );

        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidVaultResolver.getAllVaultsAddresses, ()),
            abi.encode(new address[](0))
        );
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0))), "not listed");

        vm.mockCallRevert(address(resolver), abi.encodeCall(IFluidVaultResolver.getAllVaultsAddresses, ()), "");
        assertFalse(
            reader.checkReaderData(protector, FREE_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0))), "list reverts"
        );

        vm.clearMockedCalls();
        vm.mockCallRevert(
            address(resolver), abi.encodeCall(IFluidVaultResolver.getVaultEntireData, (T1_WSTETH_USDC)), ""
        );
        assertFalse(
            reader.checkReaderData(protector, FREE_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0))), "vault data reverts"
        );

        vm.mockCallRevert(
            address(resolver), abi.encodeWithSelector(IFluidLiquidityResolver.positionByNftId.selector), ""
        );
        assertFalse(
            reader.checkReaderData(protector, FREE_SLOT, abi.encode(T1_WSTETH_USDC, uint256(1))), "position reverts"
        );
    }

    function test_GetActionTypeBySelector_OperateGoesToCalldataCheck() external {
        _writeSlot(WSTETH_USDC_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0)));

        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, WSTETH_USDC_SLOT, OPERATE);

        assertEq(uint8(actionType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(callee, T1_WSTETH_USDC);
        assertEq(receiver, T1_WSTETH_USDC);
    }

    function test_GetActionTypeBySelector_OtherVaultFunctionsAndEmptySlotRefused() external {
        _writeSlot(WSTETH_USDC_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0)));
        bytes4[3] memory selectors = [
            bytes4(keccak256("liquidate(uint256,uint256,uint256,address,bool)")),
            bytes4(keccak256("absorb()")),
            bytes4(keccak256("rebalance()"))
        ];
        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee,) =
                reader.getActionTypeBySelector(protector, WSTETH_USDC_SLOT, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
            assertEq(callee, address(0));
        }

        _writeSlot(FREE_SLOT, hex"00");
        (ActionType emptySlot,,) = reader.getActionTypeBySelector(protector, FREE_SLOT, OPERATE);
        assertEq(uint8(emptySlot), uint8(ActionType.NOT_ALLOWED), "activated without data");

        _mockSlot(FREE_SLOT, abi.encode(address(0), uint256(0)));
        (ActionType zeroVault,,) = reader.getActionTypeBySelector(protector, FREE_SLOT, OPERATE);
        assertEq(uint8(zeroVault), uint8(ActionType.NOT_ALLOWED), "zero vault");
    }

    function test_GetActionTypeByCalldata_OpeningAndOwnPositionAllowed() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(0, 1 ether, 0, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, -1 ether, 0, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, 0, 100e6, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
    }

    function test_GetActionTypeByCalldata_FundsToAnotherAddressRefused() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);

        _assertType(
            WSTETH_USDC_SLOT, _operateData(nft, -1 ether, 0, STRANGER), ActionType.NOT_ALLOWED, address(0), address(0)
        );
        _assertType(
            WSTETH_USDC_SLOT, _operateData(nft, 0, 100e6, address(0)), ActionType.NOT_ALLOWED, address(0), address(0)
        );
        _assertType(
            WSTETH_USDC_SLOT, _operateData(0, 1 ether, 100e6, STRANGER), ActionType.NOT_ALLOWED, address(0), address(0)
        );
    }

    function test_GetActionTypeByCalldata_PositionOtherThanTheSlotsRefused() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        uint256 strangerNft = _strangerPosition(T1_WSTETH_USDC);
        _writeSlot(FREE_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0)));

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(strangerNft, 0, 100e6, address(protector)),
            ActionType.NOT_ALLOWED,
            address(0),
            address(0)
        );
        _assertType(
            FREE_SLOT,
            _operateData(nft, -1 ether, 0, address(protector)),
            ActionType.NOT_ALLOWED,
            address(0),
            address(0)
        );
    }

    function test_GetActionTypeByCalldata_PositionThatLeftTheProtectorOrVaultRefused() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        (UserPosition memory position, VaultEntireData memory vaultData) = resolver.positionByNftId(nft);

        position.owner = STRANGER;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );
        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, -1 ether, 0, address(protector)),
            ActionType.NOT_ALLOWED,
            address(0),
            address(0)
        );

        position.owner = address(protector);
        vaultData.vault = T1_ETH_USDC;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );
        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, -1 ether, 0, address(protector)),
            ActionType.NOT_ALLOWED,
            address(0),
            address(0)
        );
    }

    function test_GetActionTypeByCalldata_UnreadablePositionRefused() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        _mockOracleRevert(T1_WSTETH_USDC);

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, 0, 100e6, address(protector)),
            ActionType.NOT_ALLOWED,
            address(0),
            address(0)
        );
        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, -1e12, 0, address(protector)),
            ActionType.NOT_ALLOWED,
            address(0),
            address(0)
        );
    }

    function test_GetActionTypeByCalldata_OtherFunctionsAndEmptySlotRefused() external {
        _writeSlot(WSTETH_USDC_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0)));
        _assertType(
            WSTETH_USDC_SLOT,
            abi.encodeWithSignature(
                "liquidate(uint256,uint256,uint256,address,bool)", 1, 0, 0, address(protector), false
            ),
            ActionType.NOT_ALLOWED,
            address(0),
            address(0)
        );

        _writeSlot(FREE_SLOT, hex"00");
        _assertType(
            FREE_SLOT, _operateData(0, 1 ether, 0, address(protector)), ActionType.NOT_ALLOWED, address(0), address(0)
        );

        _mockSlot(FREE_SLOT, abi.encode(address(0), uint256(0)));
        _assertType(
            FREE_SLOT, _operateData(0, 1 ether, 0, address(protector)), ActionType.NOT_ALLOWED, address(0), address(0)
        );
    }

    /// @dev The owner accepts the rounding of the resolver in NAV (decision 92), so the report is the resolver's
    ///      supply and a full withdrawal pays it within Fluid's own rounding against the position.
    function test_GetTokenBalances_CollateralReportedAsTheResolverSupply() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        (UserPosition memory position,) = resolver.positionByNftId(nft);
        uint256 reported = _reported(WSTETH, false);
        assertEq(reported, position.supply, "the resolver's supply");
        assertApproxEqAbs(reported, 1 ether, 1e10, "collateral value");
        assertLe(reported, 1 ether, "rounding never favours the depositor");

        _perform(_operate(WSTETH_USDC_SLOT, nft, type(int256).min, 0, address(0), 0));

        uint256 withdrawn = IERC20Extended(WSTETH).balanceOf(address(protector));
        assertApproxEqRel(withdrawn, reported, ROUNDING_LIMIT, "the withdrawal pays the reported collateral");
        assertEq(_reportedCount(), 0, "an empty position reports nothing");
    }

    function test_PerformMultipleActions_AuxCollateralAddedToBoundPosition() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        uint256 reportedBefore = _reported(WSTETH, false);
        deal(WSTETH, address(protector), 1 ether);

        _perform(_operate(WSTETH_USDC_SLOT, nft, 1 ether, 0, WSTETH, 1 ether));

        assertApproxEqRel(_reported(WSTETH, false), reportedBefore + 1 ether, ROUNDING_LIMIT);
    }

    /// @dev The owner accepts the rounding of the resolver in NAV (decision 92), so the report is the resolver's
    ///      borrow and a full payback takes it within Fluid's own rounding against the position.
    function test_GetTokenBalances_DebtReportedAsTheResolverBorrow() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        _perform(_operate(WSTETH_USDC_SLOT, nft, 0, 500e6, address(0), 0));
        assertApproxEqRel(_reported(USDC, true), 500e6, ROUNDING_LIMIT, "debt right after the borrow");

        vm.warp(block.timestamp + 30 days);
        (UserPosition memory position,) = resolver.positionByNftId(nft);
        uint256 reported = _reported(USDC, true);
        assertEq(reported, position.borrow, "the resolver's borrow");
        assertGt(reported, 500e6, "borrow interest accrues");

        deal(USDC, address(protector), 600e6);
        _perform(_operate(WSTETH_USDC_SLOT, nft, 0, type(int256).min, USDC, type(uint256).max));

        uint256 paid = 600e6 - IERC20Extended(USDC).balanceOf(address(protector));
        assertApproxEqRel(paid, reported, ROUNDING_LIMIT, "payback takes the reported debt");
        assertEq(_reported(USDC, true), 0);
    }

    function test_GetTokenBalances_NativeCollateralReportedAsWeth() external {
        uint256 nft = _openPosition(ETH_USDC_SLOT, T1_ETH_USDC, address(0), 1 ether);
        uint256 reported = _reported(WETH, false);
        assertApproxEqAbs(reported, 1 ether, 1e10, "native collateral accounted as WETH");

        uint256 ethBefore = address(protector).balance;
        _perform(_operate(ETH_USDC_SLOT, nft, type(int256).min, 0, address(0), 0));
        assertApproxEqRel(
            address(protector).balance - ethBefore, reported, ROUNDING_LIMIT, "the withdrawal pays the reported ETH"
        );
    }

    /// @dev M11 (ea0cb5ef): native ETH is the basket token at NATIVE_INDEX (the chain's native wrapper), not the ETH
    ///      bridge at WETH_INDEX. Pointing each index in turn at USDC shows which one the reader follows.
    function test_GetTokenBalances_NativeCollateralFollowsNativeIndex() external {
        _openPosition(ETH_USDC_SLOT, T1_ETH_USDC, address(0), 1 ether);
        (IERC20Extended[] memory tokens,,) = protector.getTokensInfo(false, false, false);
        uint8 usdcIndex;
        for (uint8 i; i < tokens.length; i++) {
            if (address(tokens[i]) == USDC) usdcIndex = i;
        }

        vm.mockCall(address(protector), abi.encodeWithSignature("WETH_INDEX()"), abi.encode(usdcIndex));
        assertApproxEqAbs(_reported(WETH, false), 1 ether, 1e10, "the ETH bridge index does not move native");

        vm.mockCall(address(protector), abi.encodeWithSignature("NATIVE_INDEX()"), abi.encode(usdcIndex));
        assertEq(_reported(WETH, false), 0, "native follows NATIVE_INDEX");
        assertApproxEqAbs(_reported(USDC, false), 1 ether, 1e10, "reported under the native index token");
    }

    function test_GetTokenBalances_NativeDebtReportedAsWeth() external {
        uint256 nft = _openPosition(WSTETH_ETH_SLOT, T1_WSTETH_ETH, WSTETH, 1 ether);
        int256 navBefore = protector.getMainTokenTotalBalance();

        _perform(_operate(WSTETH_ETH_SLOT, nft, 0, 0.3 ether, address(0), 0));

        assertApproxEqRel(_reported(WETH, true), 0.3 ether, ROUNDING_LIMIT, "native debt accounted as WETH");
        assertApproxEqRel(
            protector.getMainTokenTotalBalance(), navBefore, ROUNDING_LIMIT, "borrowed ETH offsets the debt"
        );
    }

    function test_GetTokenBalances_LiquidatedPositionReportedAsWhatRemains() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        VaultEntireData memory vaultData = IFluidVaultResolver(address(resolver)).getVaultEntireData(T1_WSTETH_USDC);
        uint256 debt =
            1 ether * vaultData.configs.oraclePriceOperate / 1e27 * (vaultData.configs.collateralFactor - 100) / 1e4;
        _perform(_operate(WSTETH_USDC_SLOT, nft, 0, int256(debt), address(0), 0));

        // the collateral price falls so the position sits between the liquidation threshold and the max limit
        uint256 targetRatio =
            (uint256(vaultData.configs.liquidationThreshold) + vaultData.configs.liquidationMaxLimit) / 2;
        _mockOracleRate(vaultData.configs.oracle, debt * 1e27 * 1e4 / (1 ether * targetRatio));
        deal(USDC, STRANGER, 100_000_000e6);
        vm.startPrank(STRANGER);
        IERC20Extended(USDC).approve(T1_WSTETH_USDC, type(uint256).max);
        IFluidVaultT1Liquidate(T1_WSTETH_USDC).liquidate(100_000_000e6, 0, STRANGER, true);
        vm.stopPrank();

        (UserPosition memory position,) = resolver.positionByNftId(nft);
        assertTrue(position.isLiquidated, "the position was liquidated");
        uint256 reportedCollateral = _reported(WSTETH, false);
        uint256 reportedDebt = _reported(USDC, true);
        assertEq(reportedDebt, position.borrow, "the resolver's borrow after the liquidation");
        assertEq(reportedCollateral, position.supply, "the resolver's supply after the liquidation");
        assertLt(reportedDebt, debt, "liquidation repaid part of the debt");
        assertLt(reportedCollateral, 1 ether, "and took part of the collateral");

        deal(USDC, address(protector), debt);
        _perform(_operate(WSTETH_USDC_SLOT, nft, 0, type(int256).min, USDC, type(uint256).max));
        _perform(_operate(WSTETH_USDC_SLOT, nft, type(int256).min, 0, address(0), 0));

        assertApproxEqRel(
            debt - IERC20Extended(USDC).balanceOf(address(protector)),
            reportedDebt,
            ROUNDING_LIMIT,
            "payback takes the reported debt"
        );
        assertApproxEqRel(
            IERC20Extended(WSTETH).balanceOf(address(protector)),
            reportedCollateral,
            ROUNDING_LIMIT,
            "withdrawal pays the reported collateral"
        );
    }

    function test_GetTokenBalances_UnboundSlotReportsNothing() external {
        _writeSlot(WSTETH_USDC_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0)));

        assertEq(_reportedCount(), 0);
    }

    function test_GetTokenBalances_PositionThatLeftTheProtectorOrVaultReportsNothing() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        (UserPosition memory position, VaultEntireData memory vaultData) = resolver.positionByNftId(nft);

        position.owner = STRANGER;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );
        assertEq(_reportedCount(), 0, "owned by someone else");

        position.owner = address(protector);
        vaultData.vault = T1_ETH_USDC;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );
        assertEq(_reportedCount(), 0, "in another vault");
    }

    function test_GetTokenBalances_DebtWithoutCollateralReportsTheDebt() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        (UserPosition memory position, VaultEntireData memory vaultData) = resolver.positionByNftId(nft);
        position.supply = 0;
        position.borrow = 100e6;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );

        assertEq(_reported(USDC, true), 100e6);
        assertEq(_reported(WSTETH, false), 0);
    }

    function test_GetTokenBalances_SmartVaultPositionReverts() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        (UserPosition memory position, VaultEntireData memory vaultData) = resolver.positionByNftId(nft);
        vaultData.isSmartCol = true;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );

        vm.expectRevert(bytes("FLT1: vault type"));
        protector.getMainTokenTotalBalance();

        vaultData.isSmartCol = false;
        vaultData.isSmartDebt = true;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );

        vm.expectRevert(bytes("FLT1: vault type"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetTokenBalances_MalformedSlotReverts() external {
        _writeSlot(FREE_SLOT, hex"00");
        bytes32 flags = bytes32(uint256(1) << FREE_SLOT);

        _mockSlot(FREE_SLOT, abi.encode(T1_WSTETH_USDC));
        vm.expectRevert(bytes("FLT1: data"));
        reader.getTokenBalances(protector, flags);

        _mockSlot(FREE_SLOT, abi.encode(address(0), uint256(1)));
        vm.expectRevert(bytes("FLT1: vault"));
        reader.getTokenBalances(protector, flags);
    }

    function test_GetTokenBalances_VaultOracleFailureRevertsNav() external {
        _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        _mockOracleRevert(T1_WSTETH_USDC);

        vm.expectRevert(bytes("oracle down"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetMainTokenTotalBalance_OutsiderCollateralOnlyRaisesNav() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        int256 navBefore = protector.getMainTokenTotalBalance();
        uint256 reportedBefore = _reported(WSTETH, false);

        deal(WSTETH, STRANGER, 0.01 ether);
        vm.startPrank(STRANGER);
        IERC20Extended(WSTETH).approve(T1_WSTETH_USDC, 0.01 ether);
        IFluidVaultT1(T1_WSTETH_USDC).operate(nft, 0.01 ether, 0, STRANGER);
        vm.stopPrank();

        assertApproxEqAbs(_reported(WSTETH, false), reportedBefore + 0.01 ether, 1e10);
        assertGt(protector.getMainTokenTotalBalance(), navBefore);
    }

    function test_PerformMultipleActions_OpeningWithBorrowWithoutDonationRefused() external {
        _writeSlot(WSTETH_USDC_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0)));
        deal(WSTETH, address(protector), 1 ether);

        vm.prank(PILOT);
        vm.expectRevert(bytes("E_56"));
        protector.performMultipleActions(
            _single(_operate(WSTETH_USDC_SLOT, 0, 1 ether, 1_000e6, WSTETH, 1 ether)), new bytes(0)
        );
    }

    function test_PerformMultipleActions_DroppingCollateralAuxUnderLivePositionRefused() external {
        _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);

        vm.prank(PILOT);
        vm.expectRevert(bytes("E_55"));
        protector.performMultipleActions(
            _single(_activate(auxReaderIndex, WSTETH_AUX_INDEX, new bytes(0))), new bytes(0)
        );
    }

    /// @dev V-EF-1, accepted as Low (decisions 142, 164 "If this is Low, accept it as is"): the borrowed USDC enters
    ///      NAV while the debt against the unaccounted collateral does not.
    function test_GetTokenBalances_BorrowAgainstUnaccountedCollateralLeavesTheDebtOut() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 0.01 ether);
        _perform(_operate(WSTETH_USDC_SLOT, nft, type(int256).min, 0, address(0), 0));
        // the pilot has sold the withdrawn wstETH, so the aux slot is dropped while the position is empty
        deal(WSTETH, address(protector), 0);
        _perform(_activate(auxReaderIndex, WSTETH_AUX_INDEX, new bytes(0)));

        deal(WSTETH, address(protector), 10 ether);
        _perform(_operate(WSTETH_USDC_SLOT, nft, 10 ether, 0, WSTETH, 10 ether));
        _perform(_operate(WSTETH_USDC_SLOT, nft, 0, 10_000e6, address(0), 0));

        (UserPosition memory position,) = resolver.positionByNftId(nft);
        assertApproxEqRel(position.borrow, 10_000e6, ROUNDING_LIMIT, "the debt is owed");
        assertEq(_reported(USDC, true), 0, "the USDC debt is not reported");
    }

    /// @dev NAV-OUT-4, accepted (decision 137, accepted-findings "An emergency action may leave the NAV incomplete"):
    ///      dropping the collateral leg in an emergency drops the accounted debt leg with it.
    function test_GetTokenBalances_DebtDroppedWithCollateralAuxInEmergency() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        _perform(_operate(WSTETH_USDC_SLOT, nft, 0, 500e6, address(0), 0));

        _performEmergency(_activate(auxReaderIndex, WSTETH_AUX_INDEX, new bytes(0)));

        (UserPosition memory position,) = resolver.positionByNftId(nft);
        assertGt(position.borrow, 0, "the debt is still owed");
        assertEq(_reported(USDC, true), 0, "the USDC debt is dropped with the position");
    }

    /// @dev NAV-OUT-3, accepted (decision 137, accepted-findings "An emergency action may leave the NAV incomplete"):
    ///      once the USDT0 aux slot is dropped in an emergency the whole position, ETH collateral and USDT0 debt,
    ///      leaves NAV.
    function test_GetMainTokenTotalBalance_PositionLeavesNavAfterEmergencyDebtAuxRemoval() external {
        uint256 nft = _openPosition(ETH_USDT0_SLOT, T1_ETH_USDT0, address(0), 1 ether);
        _perform(_operate(ETH_USDT0_SLOT, nft, 0, 500e6, address(0), 0));
        assertApproxEqRel(
            _reported(USDT0, true), 500e6, ROUNDING_LIMIT, "the USDT0 debt is reported while USDT0 is accounted"
        );

        _performEmergency(_activate(auxReaderIndex, USDT0_AUX_INDEX, new bytes(0)));

        assertEq(_reported(USDT0, true), 0, "the USDT0 debt is not reported");
        assertEq(_reported(WETH, false), 0, "nor is the ETH collateral");
        protector.getMainTokenTotalBalance();
    }

    /// @dev HF of a T1 position after an operate, by Fluid's definition: collateral x liquidation price (debt per
    ///      collateral, 1e27) x liquidation threshold (1e4) / debt, all in token units; exchange prices cancel out. The
    ///      check is conservative by up to two ticks (0.3 %), so the cases sit 1 % on either side of 1.05.
    function test_HF_BorrowOnCollateralOnlyPositionAllowedDownTo105() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        uint256 lt = _hfPrice(4000e15);

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, 0, int256(_debtAtHf(1 ether, 4000e15, lt, 1.06e18)), address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertRefused(
            WSTETH_USDC_SLOT, _operateData(nft, 0, int256(_debtAtHf(1 ether, 4000e15, lt, 1.04e18)), address(protector))
        );
    }

    function test_HF_OpeningWithBorrowCheckedOnTheNewCollateral() external {
        _writeSlot(WSTETH_USDC_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0)));
        uint256 lt = _hfPrice(4000e15);

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(0, 1 ether, int256(_debtAtHf(1 ether, 4000e15, lt, 1.06e18)), address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertRefused(
            WSTETH_USDC_SLOT,
            _operateData(0, 1 ether, int256(_debtAtHf(1 ether, 4000e15, lt, 1.04e18)), address(protector))
        );
    }

    function test_HF_WithdrawUnderDebtAllowedDownTo105() external {
        (uint256 nft, UserPosition memory position) = _borrowedPosition(1000e6);
        uint256 lt = _hfPrice(4000e15);

        uint256 keep106 = _collateralAtHf(position.borrow, 4000e15, lt, 1.06e18);
        uint256 keep104 = _collateralAtHf(position.borrow, 4000e15, lt, 1.04e18);
        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, -int256(position.supply - keep106), 0, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, -int256(position.supply - keep104), 0, address(protector)));
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, type(int256).min, 0, address(protector)));
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, -int256(position.supply) - 1e12, 0, address(protector)));
    }

    /// @dev At HF 1.03 a repayment of 1 % with a withdrawal of 0.5 % lowers the debt-to-collateral ratio, so the
    ///      liquidation tick does not worsen and the step is allowed although HF stays below 1.05 (1.0352). The
    ///      reverse mix, and a withdrawal alone, raise the ratio and are refused.
    function test_HF_RepayAndWithdrawBelow105AllowedOnlyIfTheTickDoesNotWorsen() external {
        (uint256 nft, UserPosition memory position) = _borrowedPosition(1000e6);
        _hfPrice(_priceAtHf(position.supply, position.borrow, 1.03e18));

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, -int256(position.supply / 200), -int256(position.borrow / 100), address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertRefused(
            WSTETH_USDC_SLOT,
            _operateData(nft, -int256(position.supply / 100), -int256(position.borrow / 200), address(protector))
        );
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, -int256(position.supply / 200), 0, address(protector)));
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, -int256(position.supply / 200), -1, address(protector)));
    }

    function test_HF_FullRepaymentWithFullWithdrawalAllowedAndOverRepaymentRefused() external {
        (uint256 nft, UserPosition memory position) = _borrowedPosition(1000e6);
        _hfPrice(_priceAtHf(position.supply, position.borrow, 1.01e18));

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, type(int256).min, type(int256).min, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, -1, -int256(position.borrow * 2), address(protector)));
    }

    /// @dev Pure repayment or deposit needs no price: it passes with the oracle down, once the NFT is the
    ///      Protector's in this vault by the factory and the resolver.
    function test_HF_RecoveryWithoutOracleChecksOwnerAndVault() external {
        (uint256 nft,) = _borrowedPosition(1000e6);
        _mockOracleRevert(T1_WSTETH_USDC);

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, 0, -1e6, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, 1e12, 0, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );

        address factory = IFluidVaultResolver(address(resolver)).FACTORY();
        vm.mockCall(factory, abi.encodeWithSignature("ownerOf(uint256)", nft), abi.encode(STRANGER));
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, 0, -1e6, address(protector)));
        vm.clearMockedCalls();

        vm.mockCall(
            address(resolver), abi.encodeCall(IFluidVaultResolver.vaultByNftId, (nft)), abi.encode(T1_WSTETH_ETH)
        );
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, 0, -1e6, address(protector)));
    }

    /// @dev A 2 % borrow fee is added to the debt: the borrow at HF 1.06 before the fee lands at 1.039.
    function test_HF_BorrowFeeAddedToTheDebt() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        uint256 lt = _hfPrice(4000e15);
        (UserPosition memory position, VaultEntireData memory vaultData) = resolver.positionByNftId(nft);
        vaultData.configs.borrowFee = 200;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );

        _assertRefused(
            WSTETH_USDC_SLOT, _operateData(nft, 0, int256(_debtAtHf(1 ether, 4000e15, lt, 1.06e18)), address(protector))
        );
        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, 0, int256(_debtAtHf(1 ether, 4000e15, lt, 1.08e18)), address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
    }

    /// @dev A liquidated position is read through the vault's fetchLatestPosition: with half of the collateral left
    ///      a withdrawal that the stored position would allow is refused; with the debt down to the dust the
    ///      liquidation took everything and nothing can be borrowed.
    function test_HF_LiquidatedPositionUsesTheVaultsLatestPosition() external {
        (uint256 nft, UserPosition memory position) = _borrowedPosition(1000e6);
        uint256 lt = _hfPrice(4000e15);
        uint256 packed = IFluidVaultResolver(address(resolver)).getPositionDataRaw(T1_WSTETH_USDC, nft);
        uint256 colRaw = ((packed >> 45) & type(uint64).max) >> 8 << (((packed >> 45) & type(uint64).max) & 0xff);
        int256 tick = int256((packed >> 2) & ((1 << 19) - 1));
        if (packed & 2 == 0) tick = -tick;
        uint256 exponent = (packed >> 45) & 0xff;
        uint256 debtRaw = FluidTickMath.getRatioAtTick(tick) * (colRaw + (uint256(1) << exponent)) / (1 << 96) + 1;
        (, VaultEntireData memory vaultData) = resolver.positionByNftId(nft);
        position.isLiquidated = true;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );
        bytes memory withdrawal = _operateData(
            nft, -int256(position.supply - _collateralAtHf(position.borrow, 4000e15, lt, 1.2e18)), 0, address(protector)
        );

        vm.mockCall(
            T1_WSTETH_USDC,
            abi.encodeWithSignature("fetchLatestPosition(int256,uint256,uint256,uint256)"),
            abi.encode(tick, debtRaw, colRaw, uint256(0), uint256(0))
        );
        _assertType(
            WSTETH_USDC_SLOT, withdrawal, ActionType.ALLOWED_WITH_BALANCE_ROUNDING, T1_WSTETH_USDC, T1_WSTETH_USDC
        );

        vm.mockCall(
            T1_WSTETH_USDC,
            abi.encodeWithSignature("fetchLatestPosition(int256,uint256,uint256,uint256)"),
            abi.encode(tick, debtRaw, colRaw / 2, uint256(0), uint256(0))
        );
        _assertRefused(WSTETH_USDC_SLOT, withdrawal);

        vm.mockCall(
            T1_WSTETH_USDC,
            abi.encodeWithSignature("fetchLatestPosition(int256,uint256,uint256,uint256)"),
            abi.encode(tick, uint256(0), colRaw, uint256(0), uint256(0))
        );
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, 0, 1e6, address(protector)));
    }

    /// @dev 0.01 wstETH is stored without a big-number exponent; the limit is the same 1.05.
    function test_HF_SmallCollateralBorrowAllowedDownTo105() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 0.01 ether);
        uint256 lt = _hfPrice(4000e15);

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, 0, int256(_debtAtHf(0.01 ether, 4000e15, lt, 1.06e18)), address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertRefused(
            WSTETH_USDC_SLOT,
            _operateData(nft, 0, int256(_debtAtHf(0.01 ether, 4000e15, lt, 1.04e18)), address(protector))
        );
    }

    /// @dev Fluid keeps collateral and debt of a position under 2^128 raw units (Vault__UserCollateralDebtExceed).
    function test_HF_AmountsAbove128BitsRefused() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        _hfPrice(4000e15);

        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, int256(uint256(1) << 130), 1, address(protector)));
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, 0, int256(uint256(1) << 130), address(protector)));
    }

    /// @dev A position whose debt exceeds its collateral in raw units sits at a positive tick: 1 000 000 raw collateral
    ///      at tick 100 owes ratio(100) x (collateral + 1) / 2^96 + 1 raw debt (Fluid's operate). Half of the
    ///      collateral is withdrawn; the oracle is set for HF 1.06 and 1.04 after it.
    function test_HF_PositiveTickPositionWithdrawalAllowedDownTo105() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        VaultEntireData memory vaultData = IFluidVaultResolver(address(resolver)).getVaultEntireData(T1_WSTETH_USDC);
        uint256 supplyPrice = vaultData.exchangePricesAndRates.vaultSupplyExchangePrice;
        uint256 borrowPrice = vaultData.exchangePricesAndRates.vaultBorrowExchangePrice;
        uint256 colRaw = 1_000_000;
        uint256 debtRaw = FluidTickMath.getRatioAtTick(100) * (colRaw + 1) / (1 << 96) + 1;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidVaultResolver.getPositionDataRaw, (T1_WSTETH_USDC, nft)),
            abi.encode(uint256(2) | (uint256(100) << 2) | ((colRaw << 8) << 45))
        );
        bytes memory withdrawal =
            _operateData(nft, -int256(colRaw / 2 * supplyPrice / 1e12), 0, address(protector));

        _mockOracleRate(
            vaultData.configs.oracle, _rawPriceAtHf(colRaw / 2, debtRaw, supplyPrice, borrowPrice, 1.06e18)
        );
        _assertType(
            WSTETH_USDC_SLOT, withdrawal, ActionType.ALLOWED_WITH_BALANCE_ROUNDING, T1_WSTETH_USDC, T1_WSTETH_USDC
        );

        _mockOracleRate(
            vaultData.configs.oracle, _rawPriceAtHf(colRaw / 2, debtRaw, supplyPrice, borrowPrice, 1.04e18)
        );
        _assertRefused(WSTETH_USDC_SLOT, withdrawal);
    }

    /// @dev Fluid's _addDebtToTickWrite writes the debt at the ratio of the tick above the one getTickAtRatio returns
    ///      and subtracts the debt from it; when the returned tick is one too low that ratio does not cover the debt
    ///      and the subtraction underflows (vaultT1/coreModule/helpers.sol, "rawDust_ = userRawDebt_ - netDebtRaw_").
    ///      With 2^96 raw collateral the ratio is the debt itself: a debt of 7 616 577 276 660 820 raw (borrowed 7 616
    ///      577 269 044 242 plus Fluid's 1e-9 and 1 rounding) sits exactly on tick -19997 and lands on -19998. That
    ///      borrow is refused at HF 2; one raw unit more or less passes.
    function test_HF_BorrowWhoseTickWouldNotCoverTheDebtRefused() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        (uint256 supplyPrice, uint256 borrowPrice) = _exchangePrices();
        uint256 borrowed = 7_616_577_269_044_242;
        _rawPosition(
            nft, 1 | (((1 << 8) | 96) << 45), 0, _rawPriceAtHf(1 << 96, borrowed, supplyPrice, borrowPrice, 2e18)
        );

        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, 0, _rawBorrow(borrowed, borrowPrice), address(protector)));
        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, 0, _rawBorrow(borrowed - 1, borrowPrice), address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, 0, _rawBorrow(borrowed + 1, borrowPrice), address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
    }

    /// @dev Ratios outside Fluid's tick range have no tick (TickMath reverts): 3 raw of debt on 2^127 raw collateral,
    ///      and a position at tick 32766 withdrawn to the top tick or past it.
    function test_HF_RatioOutsideTheTickRangeOrAtTheTopTickRefused() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        (uint256 supplyPrice, uint256 borrowPrice) = _exchangePrices();
        _rawPosition(nft, 1 | (((1 << 8) | 127) << 45), 0, 1e27);
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, 0, _rawBorrow(2, borrowPrice), address(protector)));

        _rawPosition(nft, 2 | (32766 << 2) | (((((1 << 55) - 1) << 8) | 45) << 45), 0, 1e27);
        uint256 withdrawn = 1_898_626_692_652_729_614_201_525_581;
        _assertRefused(
            WSTETH_USDC_SLOT, _operateData(nft, -_rawWithdrawal(withdrawn, supplyPrice), 0, address(protector))
        );
        _assertRefused(
            WSTETH_USDC_SLOT, _operateData(nft, -_rawWithdrawal(withdrawn * 2, supplyPrice), 0, address(protector))
        );
    }

    /// @dev Fluid caps a position's raw debt at 2^128 - 1. With a 0.01 % fee a borrow of
    ///      340 248 342 086 729 790 484 326 174 814 286 782 777 raw reaches exactly the cap with the deployed
    ///      floor-rounded fee, and one unit beyond it with the ceil-rounded alternative; the deployed case decides.
    function test_HF_BorrowAtThe128BitDebtCapCheckedWithTheDeployedFee() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        (uint256 supplyPrice, uint256 borrowPrice) = _exchangePrices();
        uint256 borrowed = 340_248_342_086_729_790_484_326_174_814_286_782_777;
        _rawPosition(
            nft,
            1 | (((1 << 8) | 127) << 45),
            1,
            _rawPriceAtHf(1 << 127, type(uint128).max, supplyPrice, borrowPrice, 2e18)
        );

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, 0, _rawBorrow(borrowed, borrowPrice), address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertRefused(
            WSTETH_USDC_SLOT, _operateData(nft, 0, _rawBorrow(borrowed + 2, borrowPrice), address(protector))
        );
    }

    /// @dev A position of 1e18 raw collateral at tick -12000 owes ratio(-12000) x (1e18 + 2^18) / 2^96 + 1 raw
    ///      (Fluid's operate). A repayment of exactly that, rounded as Fluid rounds it (floor(amount x 1e12 / price)
    ///      - 1), leaves no debt, so the withdrawal beside it is not judged even at a price that leaves HF 0.5; a
    ///      quarter of it beside half of the collateral is judged and refused.
    function test_HF_ExactFullRepaymentWithWithdrawalNotJudged() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        uint256 colRaw = 1e18;
        (uint256 supplyPrice, uint256 borrowPrice) = _exchangePrices();
        uint256 debtRaw = FluidTickMath.getRatioAtTick(-12000) * (colRaw + (1 << 18)) / (1 << 96) + 1;
        _rawPosition(
            nft,
            (12000 << 2) | (((3814697265625 << 8) | 18) << 45),
            0,
            _rawPriceAtHf(colRaw, debtRaw, supplyPrice, borrowPrice, 0.5e18)
        );

        int256 repayment = -int256(Math.mulDiv(debtRaw + 1, borrowPrice, 1e12, Math.Rounding.Ceil));
        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, -1e12, repayment, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertRefused(
            WSTETH_USDC_SLOT,
            _operateData(nft, -int256(colRaw / 2 * supplyPrice / 1e12), repayment / 4, address(protector))
        );
    }

    /// @dev Fluid's net debt is the tick debt minus the dust (operate: debtRaw -= dustDebtRaw); a position whose dust
    ///      covers its tick debt owes nothing and may withdraw everything at any price.
    function test_HF_DebtCoveredByDustCountsAsNone() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        uint256 debtRaw = FluidTickMath.getRatioAtTick(-12000) * (1e18 + (1 << 18)) / (1 << 96) + 1;
        (uint256 supplyPrice, uint256 borrowPrice) = _exchangePrices();
        _rawPosition(
            nft,
            (12000 << 2) | (((3814697265625 << 8) | 18) << 45) | ((debtRaw << 8) << 109),
            0,
            _rawPriceAtHf(1e18, debtRaw, supplyPrice, borrowPrice, 0.5e18)
        );

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, type(int256).min, 0, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
    }

    /// @dev The reader cuts calldata shorter than a selector before routing; the T1 and fToken libraries refuse it on
    ///      their own too.
    function test_GetActionTypeByCalldata_CalldataShorterThanASelectorRefusedByTheLibraries() external view {
        (ActionType vaultType,,) =
            FluidVaultT1Library.getActionTypeByCalldata(protector, resolver, hex"690d83", WSTETH_USDC_SLOT);
        assertEq(uint8(vaultType), uint8(ActionType.NOT_ALLOWED));
        (ActionType fTokenType,,) = FluidFTokenLibrary.getActionTypeByCalldata(protector, hex"6e553f", 161);
        assertEq(uint8(fTokenType), uint8(ActionType.NOT_ALLOWED));
    }

    /// @dev Replaces the stored raw position of the NFT, the vault's borrow fee and its liquidation price (debt per
    ///      collateral, 1e27) as the reader reads them.
    function _rawPosition(uint256 nft, uint256 packed, uint16 borrowFee, uint256 price) internal {
        (UserPosition memory position, VaultEntireData memory vaultData) = resolver.positionByNftId(nft);
        vaultData.configs.borrowFee = borrowFee;
        vaultData.configs.oraclePriceLiquidate = price;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidVaultResolver.getPositionDataRaw, (T1_WSTETH_USDC, nft)),
            abi.encode(packed)
        );
    }

    function _exchangePrices() internal view returns (uint256 supplyPrice, uint256 borrowPrice) {
        VaultEntireData memory vaultData = IFluidVaultResolver(address(resolver)).getVaultEntireData(T1_WSTETH_USDC);
        supplyPrice = vaultData.exchangePricesAndRates.vaultSupplyExchangePrice;
        borrowPrice = vaultData.exchangePricesAndRates.vaultBorrowExchangePrice;
    }

    /// @dev Token amount whose raw borrow, floor(amount x 1e12 / price) + 1 as Fluid rounds it, is `raw`.
    function _rawBorrow(uint256 raw, uint256 borrowPrice) internal pure returns (int256) {
        return int256(Math.mulDiv(raw - 1, borrowPrice, 1e12, Math.Rounding.Ceil));
    }

    /// @dev Token amount whose raw withdrawal, floor(amount x 1e12 / price) + 1, is `raw`.
    function _rawWithdrawal(uint256 raw, uint256 supplyPrice) internal pure returns (int256) {
        return int256(Math.mulDiv(raw - 1, supplyPrice, 1e12, Math.Rounding.Ceil));
    }

    /// @dev Oracle price (1e27, token units) at which raw collateral and raw debt stand at `hf`.
    function _rawPriceAtHf(uint256 colRaw, uint256 debtRaw, uint256 supplyPrice, uint256 borrowPrice, uint256 hf)
        internal
        view
        returns (uint256)
    {
        uint256 lt =
            IFluidVaultResolver(address(resolver)).getVaultEntireData(T1_WSTETH_USDC).configs.liquidationThreshold;
        return Math.mulDiv(Math.mulDiv(debtRaw, hf, colRaw), 1e13 * borrowPrice, lt * supplyPrice);
    }

    /// @dev Mocks the vault oracle at `price` (debt per collateral, 1e27) and returns the liquidation threshold.
    function _hfPrice(uint256 price) internal returns (uint256 lt) {
        VaultEntireData memory vaultData = IFluidVaultResolver(address(resolver)).getVaultEntireData(T1_WSTETH_USDC);
        _mockOracleRate(vaultData.configs.oracle, price);
        lt = vaultData.configs.liquidationThreshold;
    }

    function _debtAtHf(uint256 collateral, uint256 price, uint256 lt, uint256 hf) internal pure returns (uint256) {
        return Math.mulDiv(collateral * price, lt * 1e18, hf * 1e31);
    }

    function _collateralAtHf(uint256 debt, uint256 price, uint256 lt, uint256 hf) internal pure returns (uint256) {
        return Math.mulDiv(debt * hf, 1e13, price * lt);
    }

    function _priceAtHf(uint256 collateral, uint256 debt, uint256 hf) internal view returns (uint256) {
        uint256 lt =
            IFluidVaultResolver(address(resolver)).getVaultEntireData(T1_WSTETH_USDC).configs.liquidationThreshold;
        return Math.mulDiv(debt * hf, 1e13, collateral * lt);
    }

    /// @dev 1 wstETH of collateral with `debt` USDC borrowed at the live oracle.
    function _borrowedPosition(uint256 debt) internal returns (uint256 nft, UserPosition memory position) {
        nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        _perform(_operate(WSTETH_USDC_SLOT, nft, 0, int256(debt), address(0), 0));
        (position,) = resolver.positionByNftId(nft);
    }

    /// @dev Opens a position through an unbound slot with a donation that covers the collateral leaving the
    ///      accounting, then binds the minted NFT to the slot. collateral zero means native ETH.
    function _openPosition(uint8 slot, address vault, address collateral, uint256 amount)
        internal
        returns (uint256 nft)
    {
        _writeSlot(slot, abi.encode(vault, uint256(0)));

        int256 navWithout = protector.getMainTokenTotalBalance();
        if (collateral == address(0)) deal(address(protector), address(protector).balance + amount);
        else deal(collateral, address(protector), IERC20Extended(collateral).balanceOf(address(protector)) + amount);
        uint256 donation = uint256(protector.getMainTokenTotalBalance() - navWithout);

        ProtocolAction memory open = _operate(slot, 0, int256(amount), 0, collateral, amount);
        open.donation_mt_amount = donation;
        deal(WETH, PILOT, donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        _perform(open);

        uint256[] memory nfts = resolver.positionsNftIdOfUser(address(protector));
        for (uint256 i; i < nfts.length; i++) {
            (, VaultEntireData memory vaultData) = resolver.positionByNftId(nfts[i]);
            if (vaultData.vault == vault && nfts[i] > nft) nft = nfts[i];
        }
        _writeSlot(slot, abi.encode(vault, nft));
    }

    function _strangerPosition(address vault) internal returns (uint256 nft) {
        deal(WSTETH, STRANGER, 0.01 ether);
        vm.startPrank(STRANGER);
        IERC20Extended(WSTETH).approve(vault, 0.01 ether);
        (nft,,) = IFluidVaultT1(vault).operate(0, 0.01 ether, 0, STRANGER);
        vm.stopPrank();
    }

    /// @dev approvedToken zero with a positive newCol sends native ETH.
    function _operate(
        uint8 slot,
        uint256 nft,
        int256 newCol,
        int256 newDebt,
        address approvedToken,
        uint256 approvedAmount
    ) internal view returns (ProtocolAction memory action) {
        action = _action(slot, _operateData(nft, newCol, newDebt, address(protector)), approvedToken, approvedAmount);
        if (approvedToken == address(0) && newCol > 0) action.native_value = uint256(newCol);
    }

    function _operateData(uint256 nft, int256 newCol, int256 newDebt, address to) internal pure returns (bytes memory) {
        return abi.encodeCall(IFluidVaultT1.operate, (nft, newCol, newDebt, to));
    }

    function _mockOracleRevert(address vault) internal {
        address oracle = IFluidVaultResolver(address(resolver)).getVaultEntireData(vault).configs.oracle;
        vm.mockCallRevert(oracle, abi.encodeCall(IFluidOracle.getExchangeRate, ()), "oracle down");
        vm.mockCallRevert(oracle, abi.encodeCall(IFluidOracle.getExchangeRateOperate, ()), "oracle down");
        vm.mockCallRevert(oracle, abi.encodeCall(IFluidOracle.getExchangeRateLiquidate, ()), "oracle down");
    }

    function _mockOracleRate(address oracle, uint256 rate) internal {
        vm.mockCall(oracle, abi.encodeCall(IFluidOracle.getExchangeRate, ()), abi.encode(rate));
        vm.mockCall(oracle, abi.encodeCall(IFluidOracle.getExchangeRateOperate, ()), abi.encode(rate));
        vm.mockCall(oracle, abi.encodeCall(IFluidOracle.getExchangeRateLiquidate, ()), abi.encode(rate));
        vm.mockCall(oracle, abi.encodeCall(IFluidOracle.getExchangeRateOperateWrite, ()), abi.encode(rate));
        vm.mockCall(oracle, abi.encodeCall(IFluidOracle.getExchangeRateLiquidateWrite, ()), abi.encode(rate));
    }
}
