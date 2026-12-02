// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {CurveFoldHelper} from "../../../src/protocolReaders/libraries/CurveFoldHelper.sol";
import {CurveReaderTestBase} from "./CurveReaderTestBase.sol";
import {MockCurvePool} from "./CurveProtocolMocks.sol";

/// @notice The viewer's fold of a Curve LP amount into basket indexes must be the reader's own valuation.
contract CurveFoldHelperTest is CurveReaderTestBase {
    CurveFoldHelper internal helper;
    MockCurvePool internal pool;

    function setUp() public override {
        super.setUp();
        helper = new CurveFoldHelper();
        pool = _deployStablePool();
    }

    function test_Fold_SplitsLpAmountIntoBasketIndexesAsTheReaderDoes() external {
        _activate(CURVE_INDEX, abi.encode(address(pool)));
        _moveLp(pool, address(protector), 25_000e18);

        uint256[] memory folded =
            helper.fold(address(protector), address(registry), address(pool), address(pool), 25_000e18);

        assertEq(folded.length, 6);
        for (uint8 i; i < folded.length; i++) {
            IERC20Extended token = protector.getToken(i).token;
            (uint256 reported,) = _reported(CURVE_INDEX, address(token));
            assertEq(folded[i], reported, token.symbol());
        }
        assertEq(folded[_basketIndex(address(dai))], 10_000e18);
        assertEq(folded[_basketIndex(address(usdc))], 10_000e6);
        assertEq(folded[_basketIndex(address(usdt))], 10_000e6);
        assertEq(folded[_basketIndex(address(weth))], 0);
    }

    function test_Fold_NothingToFoldGivesZeros() external view {
        address registryAddress = address(registry);
        uint256[] memory noAmount = helper.fold(address(protector), registryAddress, address(pool), address(pool), 0);
        uint256[] memory noPool = helper.fold(address(protector), registryAddress, address(0), address(pool), 1e18);
        uint256[] memory noLpToken = helper.fold(address(protector), registryAddress, address(pool), address(0), 1e18);

        assertEq(noAmount.length, 6);
        assertEq(noPool.length, 6);
        assertEq(noLpToken.length, 6);
        for (uint256 i; i < 6; i++) {
            assertEq(noAmount[i] + noPool[i] + noLpToken[i], 0);
        }
    }

    function test_Fold_AuxCoinHasNoBasketIndexAndIsLeftOut() external {
        address[] memory coins = new address[](2);
        coins[0] = address(usdc);
        coins[1] = address(eurc);
        uint256[] memory balances = new uint256[](2);
        balances[0] = 1_000_000e6;
        balances[1] = 1_000_000e6;
        registry.setPool(address(pool), address(pool), coins, balances);

        uint256[] memory folded =
            helper.fold(address(protector), address(registry), address(pool), address(pool), 25_000e18);

        uint256 total;
        for (uint256 i; i < folded.length; i++) {
            total += folded[i];
        }
        // $30000 of invariant in the cheaper USDC, split by spot values $1M USDC and $1.1M EURC
        assertApproxEqRel(folded[_basketIndex(address(usdc))], uint256(30_000e6) * 10 / 21, 1e9);
        assertEq(total, folded[_basketIndex(address(usdc))]);
    }

    function _basketIndex(address token) internal view returns (uint8 index) {
        while (address(protector.getToken(index).token) != token) index++;
    }
}
