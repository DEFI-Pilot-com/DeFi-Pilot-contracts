// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {GmxSwapForkBase} from "./GmxSwapForkBase.sol";

/// @notice Wrapping and unwrapping the chain's native coin through the NativeUnWrap slot (index 3) of ProdReader1: the
///         wrapper of ProtocolAddressesConfig (WETH, or WPOL on Polygon) is the Protector's native wrapper, so both
///         directions leave the NAV unchanged to the unit and the slot can be removed afterwards.
///         WETH9-type wrappers (Ethereum, Optimism, Base, WPOL) pay the native coin with a 2300-gas transfer, the
///         Arbitrum wrapper with a plain call: the Protector's receive() takes both. BSC (WBNB) and Robinhood: no RPC.
contract NativeWrapForkTest is GmxSwapForkBase {
    uint8 internal constant NATIVE_UNWRAP_INDEX = 3;
    uint256 internal constant AMOUNT = 1 ether;

    function test_NativeWrap_Ethereum_Deposit() external {
        _open("ALCHEMY_ETHEREUM_URL", ETHEREUM_BLOCK);
        _deposit();
    }

    function test_NativeWrap_Ethereum_Withdraw() external {
        _open("ALCHEMY_ETHEREUM_URL", ETHEREUM_BLOCK);
        _withdraw();
    }

    function test_NativeWrap_Arbitrum_Deposit() external {
        _open("ALCHEMY_ARBITRUM_URL", ARBITRUM_BLOCK);
        _deposit();
    }

    function test_NativeWrap_Arbitrum_Withdraw() external {
        _open("ALCHEMY_ARBITRUM_URL", ARBITRUM_BLOCK);
        _withdraw();
    }

    function test_NativeWrap_Optimism_Deposit() external {
        _open("ALCHEMY_OP_URL", OPTIMISM_BLOCK);
        _deposit();
    }

    function test_NativeWrap_Optimism_Withdraw() external {
        _open("ALCHEMY_OP_URL", OPTIMISM_BLOCK);
        _withdraw();
    }

    function test_NativeWrap_Base_Deposit() external {
        _open("ALCHEMY_BASE_URL", BASE_BLOCK);
        _deposit();
    }

    function test_NativeWrap_Base_Withdraw() external {
        _open("ALCHEMY_BASE_URL", BASE_BLOCK);
        _withdraw();
    }

    function test_NativeWrap_Polygon_Deposit() external {
        _open("ALCHEMY_POLYGON_URL", POLYGON_BLOCK);
        _deposit();
    }

    function test_NativeWrap_Polygon_Withdraw() external {
        _open("ALCHEMY_POLYGON_URL", POLYGON_BLOCK);
        _withdraw();
    }

    function _open(string memory rpc, uint256 forkBlock) internal {
        vm.createSelectFork(vm.envString(rpc), forkBlock);
        reader = _deployProdReader1();
        _deployDefaultProtector();
        assertEq(wrappedNative, ProtocolAddressesConfig.getConfigByChainId(block.chainid).wrappedNative);
        _run(_activateContract(NATIVE_UNWRAP_INDEX, hex"00"));
    }

    function _deposit() internal {
        vm.deal(address(protector), AMOUNT);
        uint256 navBefore = _nav();
        assertApproxEqAbs(navBefore, _valueInMain(address(protector)), ROUNDING_PER_TOKEN * basket.length);

        _run(_action(NATIVE_UNWRAP_INDEX, address(0), 0, AMOUNT, abi.encodeWithSignature("deposit()")));

        assertEq(address(protector).balance, 0);
        assertEq(IERC20Extended(wrappedNative).balanceOf(address(protector)), AMOUNT);
        assertEq(_nav(), navBefore);
        _run(_activateContract(NATIVE_UNWRAP_INDEX, ""));
        assertEq(_getActiveContractFlags(), bytes32(0));
    }

    function _withdraw() internal {
        deal(wrappedNative, address(protector), AMOUNT);
        uint256 navBefore = _nav();
        assertApproxEqAbs(navBefore, _valueInMain(address(protector)), ROUNDING_PER_TOKEN * basket.length);

        _run(_action(NATIVE_UNWRAP_INDEX, address(0), 0, 0, abi.encodeWithSignature("withdraw(uint256)", AMOUNT)));

        assertEq(IERC20Extended(wrappedNative).balanceOf(address(protector)), 0);
        assertEq(address(protector).balance, AMOUNT);
        assertEq(_nav(), navBefore);
        _run(_activateContract(NATIVE_UNWRAP_INDEX, ""));
        assertEq(_getActiveContractFlags(), bytes32(0));
    }
}
