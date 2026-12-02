// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IFToken} from "../../../src/interfaces/fluid/IFToken.sol";
import {EulerFluidForkBase} from "./EulerFluidForkBase.sol";

interface IFTokenRedeem {
    function redeem(uint256 shares, address receiver, address owner) external returns (uint256);
}

/// @notice Fluid lending fTokens through ProtectorV2 and ProdReader2 on every chain where the deploy config enables
///         Fluid: an ERC-20 fToken, and a native-underlying fToken used through both its native and its ERC-20 path.
contract FluidFTokenForkTest is EulerFluidForkBase {
    // fTokens: fluid-contracts-public deployments.md and api.fluid.instadapp.io/v2/lending/<chainId>/tokens.
    address internal constant ETH_FUSDC = 0x9Fb7b4477576Fe5B32be4C1843aFB1e55F251B33;
    address internal constant ETH_FWETH = 0x90551c1795392094FE6D29B758EcCD233cFAa260; // native underlying
    address internal constant ARB_FUSDC = 0x1A996cb54bb95462040408C06122D45D6Cdb6096;
    address internal constant ARB_FWETH = 0x45Df0656F8aDf017590009d2f1898eeca4F0a205; // native underlying
    address internal constant BASE_FUSDC = 0xf42f5795D9ac7e9D757dB633D693cD548Cfd9169;
    address internal constant BASE_FWETH = 0x9272D6153133175175Bc276512B2336BE3931CE9; // native underlying
    address internal constant POL_FUSDC = 0x571d456b578fDC34E26E6D636736ED7c0CDB9d89;
    address internal constant POL_FWPOL = 0x41b8B33A413681CB7d869D287E99C30c6DF775b9; // native underlying (POL)

    // first slot of the Fluid fToken range of ProdReader2 (FLUID_FTOKEN_RANGE_START)
    uint8 internal constant FTOKEN_SLOT = 161;

    function test_FluidFToken_Erc20Lifecycle_Ethereum() external {
        _setUpEthereum();
        _erc20Lifecycle(ETH_FUSDC, 10_000e6);
    }

    function test_FluidFToken_Erc20Lifecycle_Arbitrum() external {
        _setUpArbitrum();
        _erc20Lifecycle(ARB_FUSDC, 10_000e6);
    }

    function test_FluidFToken_Erc20Lifecycle_Base() external {
        _setUpBase();
        _erc20Lifecycle(BASE_FUSDC, 10_000e6);
    }

    function test_FluidFToken_Erc20Lifecycle_Polygon() external {
        _setUpPolygon();
        _erc20Lifecycle(POL_FUSDC, 1_000e6);
    }

    function test_FluidFToken_NativeLifecycle_Ethereum() external {
        _setUpEthereum();
        _nativeLifecycle(ETH_FWETH, 2 ether);
    }

    function test_FluidFToken_NativeLifecycle_Arbitrum() external {
        _setUpArbitrum();
        _nativeLifecycle(ARB_FWETH, 2 ether);
    }

    function test_FluidFToken_NativeLifecycle_Base() external {
        _setUpBase();
        _nativeLifecycle(BASE_FWETH, 2 ether);
    }

    function test_FluidFToken_NativeLifecycle_Polygon() external {
        _setUpPolygon();
        _nativeLifecycle(POL_FWPOL, 5_000 ether);
    }

    /// @dev Activate, deposit, top up, withdraw part, accrue interest, withdraw(max), remove the slot.
    ///      Exit estimate: redeem(all shares) pays previewRedeem = convertToAssets rounded down, the number the reader
    ///      reports, so NAV and exit match exactly.
    function _erc20Lifecycle(address fToken, uint256 amount) internal {
        address asset = IFToken(fToken).asset();
        deal(asset, address(protector), amount);

        _run(_activateContract(FTOKEN_SLOT, abi.encode(fToken)));
        _run(_action(FTOKEN_SLOT, _deposit(amount / 2), asset, amount / 2, 0));
        assertEq(_navAfterExit(fToken), _nav(), "deposit: NAV != exit");

        _run(_action(FTOKEN_SLOT, _deposit(amount - amount / 2), asset, amount - amount / 2, 0));
        assertEq(IERC20Extended(asset).balanceOf(address(protector)), 0, "top-up left asset");
        assertEq(_navAfterExit(fToken), _nav(), "top-up: NAV != exit");

        bytes memory partialWithdraw = _withdraw("withdraw(uint256,address,address,uint256)", amount / 4);
        _run(_action(FTOKEN_SLOT, partialWithdraw, address(0), 0, 0));
        assertEq(IERC20Extended(asset).balanceOf(address(protector)), amount / 4, "partial withdraw amount");
        assertEq(_navAfterExit(fToken), _nav(), "partial withdraw: NAV != exit");

        vm.warp(block.timestamp + 10 minutes);
        vm.roll(block.number + 50);
        assertEq(_navAfterExit(fToken), _nav(), "accrued interest: NAV != exit");

        _run(
            _action(
                FTOKEN_SLOT, _withdraw("withdraw(uint256,address,address,uint256)", type(uint256).max), address(0), 0, 0
            )
        );
        assertEq(IFToken(fToken).balanceOf(address(protector)), 0, "shares left after withdraw(max)");

        _run(_activateContract(FTOKEN_SLOT, ""));
        assertEq(_getActiveContractFlags(), bytes32(0), "slot not removed");
        assertGe(IERC20Extended(asset).balanceOf(address(protector)) + 2, amount, "asset not back");
    }

    /// @dev Native deposit, ERC-20 top-up of the wrapped token, native partial withdraw, accrued interest, native
    ///      withdraw(max), slot removal. Native balance is accounted as the wrapped token, so the exit estimate is the
    ///      same redeem of all shares.
    function _nativeLifecycle(address fToken, uint256 amount) internal {
        address wrapped = IFToken(fToken).asset();
        vm.deal(address(protector), amount);
        deal(wrapped, address(protector), amount);

        _run(_activateContract(FTOKEN_SLOT, abi.encode(fToken)));
        _run(
            _action(
                FTOKEN_SLOT,
                abi.encodeWithSignature("depositNative(address,uint256)", address(protector), uint256(0)),
                address(0),
                0,
                amount / 2
            )
        );
        assertEq(address(protector).balance, amount - amount / 2, "native not sent");
        assertEq(_navAfterExit(fToken), _nav(), "native deposit: NAV != exit");

        _run(_action(FTOKEN_SLOT, _deposit(amount), wrapped, amount, 0));
        assertEq(IERC20Extended(wrapped).balanceOf(address(protector)), 0, "wrapped top-up left");
        assertEq(_navAfterExit(fToken), _nav(), "wrapped top-up: NAV != exit");

        uint256 nativeBefore = address(protector).balance;
        _run(
            _action(
                FTOKEN_SLOT, _withdraw("withdrawNative(uint256,address,address,uint256)", amount / 4), address(0), 0, 0
            )
        );
        assertEq(address(protector).balance, nativeBefore + amount / 4, "native partial withdraw amount");
        assertEq(_navAfterExit(fToken), _nav(), "native partial withdraw: NAV != exit");

        vm.warp(block.timestamp + 10 minutes);
        vm.roll(block.number + 50);
        assertEq(_navAfterExit(fToken), _nav(), "accrued interest: NAV != exit");

        _run(
            _action(
                FTOKEN_SLOT,
                _withdraw("withdrawNative(uint256,address,address,uint256)", type(uint256).max),
                address(0),
                0,
                0
            )
        );
        assertEq(IFToken(fToken).balanceOf(address(protector)), 0, "shares left after withdrawNative(max)");

        _run(_activateContract(FTOKEN_SLOT, ""));
        assertEq(_getActiveContractFlags(), bytes32(0), "slot not removed");
        assertGe(address(protector).balance + 2, 2 * amount, "native not back");
    }

    function _deposit(uint256 assets) internal view returns (bytes memory) {
        return abi.encodeWithSignature("deposit(uint256,address,uint256)", assets, address(protector), uint256(0));
    }

    function _withdraw(string memory signature, uint256 assets) internal view returns (bytes memory) {
        return abi.encodeWithSignature(signature, assets, address(protector), address(protector), type(uint256).max);
    }

    /// @dev Exit through the protocol by the Protector itself: redeem every share for the underlying.
    function _navAfterExit(address fToken) internal returns (int256) {
        uint256 shares = IFToken(fToken).balanceOf(address(protector));
        Call[] memory calls = new Call[](1);
        calls[0] =
            Call(fToken, 0, abi.encodeCall(IFTokenRedeem.redeem, (shares, address(protector), address(protector))));
        return _navAfterCalls(calls);
    }
}
