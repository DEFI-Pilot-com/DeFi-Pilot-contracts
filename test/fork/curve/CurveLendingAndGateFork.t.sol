// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {CurveForkBase} from "./CurveForkBase.sol";

/// @notice Old lending pools (aave-style with use_underlying, compound-style in wrapped coins) and old pools whose
///         meta-registry underlying list blanks a coin (renBTC, ankrETH). Until the allow list the gate let them
///         through on these baskets and the tests of 27.10 found an LP valued above its exit (renBTC) and entries
///         without an ordinary exit (cTokens, ankrETH). None of them is in curve-whitelist-final-2026-11-06.md, so each
///         is now refused at activation with E_43 (DECISIONS 107; the ren class is closed by the list, DECISIONS 108).
contract CurveLendingAndGateFork is CurveForkBase {
    // pools: api.curve.finance/v1/getPools/ethereum/main; coins: MetaRegistry 0xF98B…79fC (get_coins,
    // get_underlying_coins) at the pinned block
    address internal constant AAVE_POOL = 0xDeBF20617708857ebe4F679508E7b7863a8A8EeE; // aDAI/aUSDC/aUSDT, $0.30M
    address internal constant A_DAI = 0x028171bCA77440897B824Ca71D1c56caC55b68A3;
    address internal constant A_USDC = 0xBcca60bB61934080951369a648Fb03DF4F96263C;
    address internal constant A_USDT = 0x3Ed3B47Dd13EC9a98b44e6204A523E766B225811;
    address internal constant COMPOUND_POOL = 0xA2B47E3D5c44877cca798226B7B8118F9BFb7A56; // cDAI/cUSDC, Vyper 0.1
    address internal constant REN_POOL = 0x93054188d876f558f4a66B2EF1d97d16eDf0895B; // renBTC/WBTC, Vyper 0.1
    address internal constant AETH_POOL = 0xA96A65c051bF88B4095Ee1f2451C2A9d43F53Ae2; // ETH/ankrETH, A = 10

    uint8 internal constant SLOT = 11;

    function test_Curve_LendingUseUnderlyingPoolRefused() external {
        // aTokens redeem 1:1 for their underlying coin and have no feed of their own in RDD
        _feed(A_DAI, ETH_DAI_FEED, false);
        _feed(A_USDC, ETH_USDC_FEED, false);
        _feed(A_USDT, ETH_USDT_FEED, false);
        address[] memory tokens = new address[](6);
        (tokens[0], tokens[1], tokens[2], tokens[3], tokens[4], tokens[5]) =
        (ETH_DAI, ETH_USDC, ETH_USDT, A_DAI, A_USDC, A_USDT);
        _stand(true, tokens, false);

        assertFalse(reader2.checkReaderData(protector, SLOT, abi.encode(AAVE_POOL)));
        vm.expectRevert(bytes("E_43"));
        _activate(SLOT, abi.encode(AAVE_POOL));
    }

    /// @notice P-2 of fork-tests-findings-2026-10-28.md: the old gate valued the compound pool in DAI/USDC while its
    ///         exit pays cTokens.
    function test_Curve_LendingWrappedCoinsPoolRefused() external {
        _stand(true, _list(ETH_DAI, ETH_USDC), false);

        assertFalse(reader2.checkReaderData(protector, SLOT, abi.encode(COMPOUND_POOL)));
        vm.expectRevert(bytes("E_43"));
        _activate(SLOT, abi.encode(COMPOUND_POOL));
    }

    /// @notice P-1(a) of fork-tests-findings-2026-10-28.md: an outsider's renBTC/WBTC LP was valued at 947.66 $
    ///         against an exit of 4.55 $.
    function test_Curve_BlankedCoinPoolRefused() external {
        _stand(true, _list(ETH_WBTC, ETH_USDC), false);

        assertFalse(reader2.checkReaderData(protector, SLOT, abi.encode(REN_POOL)));
        vm.expectRevert(bytes("E_43"));
        _activate(SLOT, abi.encode(REN_POOL));
    }

    /// @notice P-1(b) of fork-tests-findings-2026-10-28.md: the native entry into ETH/ankrETH passed and its exit was
    ///         refused with E_56.
    function test_Curve_NativePoolWithBlankedCoinRefused() external {
        _stand(true, new address[](0), true);

        assertFalse(reader2.checkReaderData(protector, SLOT, abi.encode(AETH_POOL)));
        vm.expectRevert(bytes("E_43"));
        _activate(SLOT, abi.encode(AETH_POOL));
    }
}
