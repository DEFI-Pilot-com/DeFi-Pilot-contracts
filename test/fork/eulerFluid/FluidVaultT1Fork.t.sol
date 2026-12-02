// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {
    IFluidLiquidityResolver,
    UserPosition,
    VaultEntireData
} from "../../../src/interfaces/fluid/IFluidLiquidityResolver.sol";
import {IFluidVaultResolver} from "../../../src/interfaces/fluid/IFluidVaultResolver.sol";
import {EulerFluidForkBase} from "./EulerFluidForkBase.sol";

/// @notice Fluid T1 vaults (one collateral token, one debt token) through ProtectorV2 and ProdReader2 on every chain
///         where the deploy config enables Fluid: ERC-20 collateral and debt, native collateral, native debt.
contract FluidVaultT1ForkTest is EulerFluidForkBase {
    // Vaults: fluid-contracts-public deployments.md ("Vaults v1.1.0") and api.fluid.instadapp.io/v2/<chainId>/vaults;
    // the same address means a different market on another chain, so each one is named with its chain.
    address internal constant ETH_CBBTC_USDC = 0x01c7c1c41dea58b043e700eFb23Dc077F12a125e; // id 29
    address internal constant ETH_ETH_USDC = 0x0C8C77B7FF4c2aF7F6CEBbe67350A490E3DD6cB3; // id 11
    address internal constant ETH_USDC_ETH = 0x348aD11DB2c90e7FdF8e57420C569F76dBe38a59; // id 100
    address internal constant ARB_WBTC_USDC = 0xE16A6f5359ABB1f61cE71e25dD0932e3E00B00eB; // id 12
    address internal constant ARB_ETH_USDC = 0xeAbBfca72F8a8bf14C4ac59e69ECB2eB69F0811C; // id 1
    address internal constant ARB_WSTETH_ETH = 0x1c2bB46f36561bc4F05A94BD50916496aa501078; // id 5
    address internal constant BASE_CBBTC_USDC = 0x4045720a33193b4Fe66c94DFbc8D37B0b4D9B469; // id 7
    address internal constant BASE_ETH_USDC = 0xeAbBfca72F8a8bf14C4ac59e69ECB2eB69F0811C; // id 1
    address internal constant BASE_WSTETH_ETH = 0xA0F83Fc5885cEBc0420ce7C7b139Adc80c4F4D91; // id 3
    address internal constant POL_WBTC_USDC = 0xf55B8e9F0c51Ace009f4b41d03321675d4C643b3; // id 9
    address internal constant POL_POL_USDC = 0x4045720a33193b4Fe66c94DFbc8D37B0b4D9B469; // id 7
    address internal constant POL_WETH_POL = 0x40D9b8417E6E1DcD358f04E3328bCEd061018A82; // id 6

    // Ethereum VaultResolver of the Fluid registry (deployments.md, deployments/mainnet/VaultResolver.json); the
    // deploy config uses 0xA5C3E16523eeeDDcC34706b0E6bE88b4c6EA95cC, the resolver of the other chains.
    address internal constant ETH_REGISTRY_VAULT_RESOLVER = 0x6943Ed9E53e3713Bf24a92016984254311772F1A;

    // native token as Fluid names it: supplyToken / borrowToken of the native vaults in deployments.md
    address internal constant NATIVE = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;
    // first slot of the Fluid T1 vault range of ProdReader2 (FLUID_T1_VAULT_RANGE_START)
    uint8 internal constant T1_SLOT = 177;

    function test_FluidT1_Erc20Lifecycle_Ethereum() external {
        _setUpEthereum();
        _t1Lifecycle(ETH_CBBTC_USDC, 0.1e8, 2_000e6);
    }

    function test_FluidT1_Erc20Lifecycle_Arbitrum() external {
        _setUpArbitrum();
        _t1Lifecycle(ARB_WBTC_USDC, 0.05e8, 1_000e6);
    }

    function test_FluidT1_Erc20Lifecycle_Base() external {
        _setUpBase();
        _t1Lifecycle(BASE_CBBTC_USDC, 0.05e8, 1_000e6);
    }

    function test_FluidT1_Erc20Lifecycle_Polygon() external {
        _setUpPolygon();
        _t1Lifecycle(POL_WBTC_USDC, 0.02e8, 500e6);
    }

    function test_FluidT1_NativeCollateralLifecycle_Ethereum() external {
        _setUpEthereum();
        _t1Lifecycle(ETH_ETH_USDC, 2 ether, 1_000e6);
    }

    function test_FluidT1_NativeCollateralLifecycle_Arbitrum() external {
        _setUpArbitrum();
        _t1Lifecycle(ARB_ETH_USDC, 2 ether, 1_000e6);
    }

    function test_FluidT1_NativeCollateralLifecycle_Base() external {
        _setUpBase();
        _t1Lifecycle(BASE_ETH_USDC, 2 ether, 1_000e6);
    }

    function test_FluidT1_NativeCollateralLifecycle_Polygon() external {
        _setUpPolygon();
        _t1Lifecycle(POL_POL_USDC, 20_000 ether, 300e6);
    }

    function test_FluidT1_NativeDebtLifecycle_Ethereum() external {
        _setUpEthereum();
        _t1Lifecycle(ETH_USDC_ETH, 10_000e6, 1 ether);
    }

    function test_FluidT1_NativeDebtLifecycle_Arbitrum() external {
        _setUpArbitrum();
        _t1Lifecycle(ARB_WSTETH_ETH, 2 ether, 1 ether);
    }

    function test_FluidT1_NativeDebtLifecycle_Base() external {
        _setUpBase();
        _t1Lifecycle(BASE_WSTETH_ETH, 2 ether, 1 ether);
    }

    function test_FluidT1_NativeDebtLifecycle_Polygon() external {
        _setUpPolygon();
        _t1Lifecycle(POL_WETH_POL, 0.5 ether, 5_000 ether);
    }

    /// @dev Unbound slot, open with a quarter of the collateral and a donation of its value, bind the NFT, top up,
    ///      borrow, accrue interest, repay part, repay all (type(int).min), withdraw part, withdraw all, remove the
    ///      slot. Exit estimate: operate(nft, type(int).min, type(int).min) made by the Protector itself, outside DFP.
    function _t1Lifecycle(address vault, uint256 collateral, uint256 debt) internal {
        IFluidLiquidityResolver resolver = reader.FLUID_VAULT_RESOLVER();
        VaultEntireData memory data = IFluidVaultResolver(address(resolver)).getVaultEntireData(vault);
        address collateralToken = data.constantVariables.supplyToken.token0;
        address debtToken = data.constantVariables.borrowToken.token0;
        _fund(collateralToken, collateral);
        _fund(debtToken, debt / 100);
        // Fluid books positions in BigMath (56-bit coefficient) and rounds every operate by a raw unit, the resolver
        // its own way (owner decision 92: this Fluid T1 NAV rounding is correct): NAV and exit may differ by 4 raw
        // units plus 2^-52 of each leg.
        uint256 tolerance = _roundingValue(collateralToken, collateral) + _roundingValue(debtToken, debt) + 1;

        _run(_activateContract(T1_SLOT, abi.encode(vault, uint256(0))));
        ProtocolAction memory open = _operate(0, collateralToken, debtToken, int256(collateral / 4), 0);
        uint256 donation = uint256(_nav() - _navAfterCalls(_protectorCalls(vault, open)));
        open.donation_mt_amount = donation;
        IERC20Extended mainToken = protector.MAIN_TOKEN();
        deal(address(mainToken), PILOT, donation);
        vm.prank(PILOT);
        mainToken.approve(address(protector), donation);
        _run(open);

        uint256 nftId = _positionOf(resolver, vault);
        _run(_activateContract(T1_SLOT, abi.encode(vault, nftId)));
        _assertNavMatchesExit(_navAfterExit(resolver, vault, nftId), tolerance, "bind");

        _run(_operate(nftId, collateralToken, debtToken, int256(collateral - collateral / 4), 0));
        (UserPosition memory position,) = resolver.positionByNftId(nftId);
        assertApproxEqAbs(position.supply, collateral, collateral / 2 ** 52 + 4, "collateral not booked");
        _assertNavMatchesExit(_navAfterExit(resolver, vault, nftId), tolerance, "top-up");

        uint256 debtBalance = _balanceOf(debtToken);
        _run(_operate(nftId, collateralToken, debtToken, 0, int256(debt)));
        assertEq(_balanceOf(debtToken), debtBalance + debt, "borrowed amount");
        _assertNavMatchesExit(_navAfterExit(resolver, vault, nftId), tolerance, "borrow");

        vm.warp(block.timestamp + 10 minutes);
        vm.roll(block.number + 50);
        (position,) = resolver.positionByNftId(nftId);
        assertGt(position.borrow, debt, "no interest accrued");
        _assertNavMatchesExit(_navAfterExit(resolver, vault, nftId), tolerance, "accrued interest");
        if (block.chainid == 1) {
            (UserPosition memory registry,) =
                IFluidLiquidityResolver(ETH_REGISTRY_VAULT_RESOLVER).positionByNftId(nftId);
            assertEq(position.supply, registry.supply, "config resolver collateral != registry resolver");
            assertEq(position.borrow, registry.borrow, "config resolver debt != registry resolver");
        }

        _run(_operate(nftId, collateralToken, debtToken, 0, -int256(debt / 2)));
        _assertNavMatchesExit(_navAfterExit(resolver, vault, nftId), tolerance, "partial repay");

        _run(_operate(nftId, collateralToken, debtToken, 0, type(int256).min));
        (position,) = resolver.positionByNftId(nftId);
        assertEq(position.borrow, 0, "debt left after full repay");
        _assertNavMatchesExit(_navAfterExit(resolver, vault, nftId), tolerance, "full repay");

        _run(_operate(nftId, collateralToken, debtToken, -int256(collateral / 4), 0));
        _assertNavMatchesExit(_navAfterExit(resolver, vault, nftId), tolerance, "partial withdraw");

        _run(_operate(nftId, collateralToken, debtToken, type(int256).min, 0));
        (position,) = resolver.positionByNftId(nftId);
        assertEq(position.supply, 0, "collateral left after full withdraw");

        _run(_activateContract(T1_SLOT, ""));
        assertEq(_getActiveContractFlags(), bytes32(0), "slot not removed");
        assertGe(_balanceOf(collateralToken) + collateral / 2 ** 52 + 4, collateral, "collateral not back");
    }

    /// @dev operate on the Protector's behalf: ERC-20 legs that pay in are approved, native legs are sent as value
    ///      (the whole native balance for a full repay, the vault refunds the rest).
    function _operate(uint256 nftId, address collateralToken, address debtToken, int256 col, int256 debt)
        internal
        view
        returns (ProtocolAction memory)
    {
        address approvedToken;
        uint256 approvedAmount;
        uint256 value;
        if (col > 0) {
            if (collateralToken == NATIVE) value = uint256(col);
            else (approvedToken, approvedAmount) = (collateralToken, uint256(col));
        }
        if (debt < 0) {
            uint256 payback = debt == type(int256).min ? _balanceOf(debtToken) : uint256(-debt);
            if (debtToken == NATIVE) value = payback;
            else (approvedToken, approvedAmount) = (debtToken, payback);
        }
        bytes memory data =
            abi.encodeWithSignature("operate(uint256,int256,int256,address)", nftId, col, debt, address(protector));
        return _action(T1_SLOT, data, approvedToken, approvedAmount, value);
    }

    /// @dev Exit through the protocol by the Protector itself: pay back all debt and withdraw all collateral at once.
    function _navAfterExit(IFluidLiquidityResolver resolver, address vault, uint256 nftId) internal returns (int256) {
        (UserPosition memory position, VaultEntireData memory data) = resolver.positionByNftId(nftId);
        address debtToken = data.constantVariables.borrowToken.token0;
        int256 col = position.supply > 0 ? type(int256).min : int256(0);
        int256 debt = position.borrow > 0 ? type(int256).min : int256(0);
        return _navAfterCalls(
            _protectorCalls(vault, _operate(nftId, data.constantVariables.supplyToken.token0, debtToken, col, debt))
        );
    }

    function _assertNavMatchesExit(int256 exitNav, uint256 tolerance, string memory step) internal view {
        assertApproxEqAbs(_nav(), exitNav, tolerance, string.concat(step, ": NAV != exit"));
    }

    function _roundingValue(address token, uint256 amount) internal view returns (uint256) {
        uint256 units = 4 + amount / 2 ** 52;
        if (token == NATIVE) return protector.getMainTokenValue(protector.WETH_INDEX(), units);
        for (uint8 i; i < protector.TOKEN_COUNT(); i++) {
            if (address(protector.getToken(i).token) == token) return protector.getMainTokenValue(i, units);
        }
        revert("token not in basket");
    }

    function _protectorCalls(address vault, ProtocolAction memory action) internal pure returns (Call[] memory calls) {
        calls = new Call[](action.approved_tokens.length + 1);
        if (action.approved_tokens.length == 1) calls[0] = _approveCall(address(action.approved_tokens[0]), vault);
        calls[calls.length - 1] = Call(vault, action.native_value, action.data);
    }

    function _positionOf(IFluidLiquidityResolver resolver, address vault) internal view returns (uint256) {
        uint256[] memory nftIds = resolver.positionsNftIdOfUser(address(protector));
        for (uint256 i; i < nftIds.length; i++) {
            (, VaultEntireData memory data) = resolver.positionByNftId(nftIds[i]);
            if (data.vault == vault) return nftIds[i];
        }
        revert("no position opened");
    }

    function _fund(address token, uint256 amount) internal {
        if (token == NATIVE) vm.deal(address(protector), address(protector).balance + amount);
        else deal(token, address(protector), IERC20Extended(token).balanceOf(address(protector)) + amount);
    }

    function _balanceOf(address token) internal view returns (uint256) {
        return token == NATIVE ? address(protector).balance : IERC20Extended(token).balanceOf(address(protector));
    }
}
