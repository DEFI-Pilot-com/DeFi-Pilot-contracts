// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtectorV2, TokenConfig} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ICurvePool} from "../../../src/interfaces/curve/ICurvePool.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {CurveReaderTestBase} from "./CurveReaderTestBase.sol";
import {MockCurvePool} from "./CurveProtocolMocks.sol";

contract CurveLibraryTest is CurveReaderTestBase {
    address internal constant NATIVE_ETH = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;
    // StableSwap NG oracle pools the removed oracle gate allowed on Ethereum (DECISIONS 86)
    address internal constant ETHEREUM_WEETH_WETH_NG_POOL = 0xDB74dfDD3BB46bE8Ce6C33dC9D82777BCFc3dEd5;
    address internal constant ETHEREUM_WETH_RETH_NG_POOL = 0x9EfE1A1Cbd6Ca51Ee8319AFc4573d253C3B732af;

    MockCurvePool internal pool;

    function setUp() public override {
        super.setUp();
        pool = _deployStablePool();
    }

    function test_GetActionTypeBySelector_BalancedLiquiditySelectorsAllowedWithDeltaLimit() external {
        _activate(CURVE_INDEX, abi.encode(address(pool)));
        string[16] memory signatures = [
            "add_liquidity(uint256[],uint256)",
            "add_liquidity(uint256[],uint256,bool)",
            "remove_liquidity(uint256,uint256[])",
            "remove_liquidity(uint256,uint256[],bool)",
            "add_liquidity(uint256[2],uint256)",
            "add_liquidity(uint256[2],uint256,bool)",
            "remove_liquidity(uint256,uint256[2])",
            "remove_liquidity(uint256,uint256[2],bool)",
            "add_liquidity(uint256[3],uint256)",
            "add_liquidity(uint256[3],uint256,bool)",
            "remove_liquidity(uint256,uint256[3])",
            "remove_liquidity(uint256,uint256[3],bool)",
            "add_liquidity(uint256[4],uint256)",
            "add_liquidity(uint256[4],uint256,bool)",
            "remove_liquidity(uint256,uint256[4])",
            "remove_liquidity(uint256,uint256[4],bool)"
        ];

        for (uint256 i; i < signatures.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeBySelector(protector, CURVE_INDEX, bytes4(keccak256(bytes(signatures[i]))));
            assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT), signatures[i]);
            assertEq(callee, address(pool), signatures[i]);
            assertEq(receiver, address(pool), signatures[i]);
        }
    }

    function test_GetActionTypeBySelector_ReceiverSwapAndSingleCoinVariantsRefused() external {
        _activate(CURVE_INDEX, abi.encode(address(pool)));
        // receiver variants of StableSwap NG, twocrypto-NG and tricrypto-NG would pay someone else
        string[12] memory signatures = [
            "add_liquidity(uint256[],uint256,address)",
            "remove_liquidity(uint256,uint256[],address)",
            "remove_liquidity(uint256,uint256[],address,bool)",
            "add_liquidity(uint256[2],uint256,address)",
            "remove_liquidity(uint256,uint256[2],address)",
            "add_liquidity(uint256[3],uint256,bool,address)",
            "remove_liquidity(uint256,uint256[3],bool,address)",
            "exchange(int128,int128,uint256,uint256)",
            "exchange(uint256,uint256,uint256,uint256,bool)",
            "remove_liquidity_one_coin(uint256,int128,uint256)",
            "remove_liquidity_imbalance(uint256[3],uint256)",
            "approve(address,uint256)"
        ];

        for (uint256 i; i < signatures.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeBySelector(protector, CURVE_INDEX, bytes4(keccak256(bytes(signatures[i]))));
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), signatures[i]);
            assertEq(callee, address(0), signatures[i]);
            assertEq(receiver, address(0), signatures[i]);
        }
    }

    function test_GetActionTypeBySelector_SlotWithoutPoolRefused() external {
        _activate(CURVE_INDEX, hex"00");

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeBySelector(
            protector, CURVE_INDEX, bytes4(keccak256("add_liquidity(uint256[3],uint256)"))
        );

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, address(0));
        assertEq(receiver, address(0));
    }

    function test_GetActionTypeBySelector_ZeroPoolPayloadRefused() external {
        _mockReaderData(CURVE_INDEX, abi.encode(address(0)));

        (ActionType actionType, address callee, address receiver) = reader.getActionTypeBySelector(
            protector, CURVE_INDEX, bytes4(keccak256("add_liquidity(uint256[3],uint256)"))
        );

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, address(0));
        assertEq(receiver, address(0));
    }

    function test_CheckReaderData_PoolWithAccountedCoinsAccepted() external view {
        assertTrue(_checkReaderData(CURVE_INDEX, abi.encode(address(pool))));
    }

    function test_CheckReaderData_PayloadOtherThanOneAddressRefused() external view {
        assertFalse(_checkReaderData(CURVE_INDEX, abi.encode(address(pool), uint256(0))));
        assertFalse(_checkReaderData(CURVE_INDEX, abi.encodePacked(address(pool))));
    }

    function test_CheckReaderData_PoolStoredInAnotherSlotRefused() external {
        _activate(CURVE_INDEX, abi.encode(address(pool)));
        _activate(CURVE_INDEX + 1, abi.encode(address(_deployCryptoPool())));

        assertFalse(_checkReaderData(CURVE_LAST_INDEX, abi.encode(address(pool))));
        assertTrue(_checkReaderData(CURVE_INDEX, abi.encode(address(pool))));
    }

    function test_CheckReaderData_ZeroPoolRefused() external view {
        assertFalse(_checkReaderData(CURVE_INDEX, abi.encode(address(0))));
    }

    /// @dev BREAKING_CHANGES 2026-11-06: the NG factory is kept in the constructor for compatibility only.
    function test_CheckReaderData_ChainWithoutRegistryRefusedNgFactoryNotNeeded() external {
        ProdReader2 withoutRegistry = _deployReader(address(0), address(ngFactory), address(0), address(0));
        ProdReader2 withoutNgFactory = _deployReader(address(registry), address(0), address(0), address(0));

        assertFalse(withoutRegistry.checkReaderData(protector, CURVE_INDEX, abi.encode(address(pool))));
        assertTrue(withoutNgFactory.checkReaderData(protector, CURVE_INDEX, abi.encode(address(pool))));
    }

    /// @dev DECISIONS 107: the allow list replaced the NG metapool and oracle-coin gate (DECISIONS 16), so the NG
    ///      factory's answer no longer decides; whether a metapool is listed is the owner's choice.
    function test_CheckReaderData_ListedNgMetapoolAccepted() external {
        ngFactory.setMeta(address(pool), true);

        assertTrue(_checkReaderData(CURVE_INDEX, abi.encode(address(pool))));
    }

    /// @dev DECISIONS 107, as above.
    function test_CheckReaderData_ListedNgPoolWithOracleCoinAccepted() external {
        uint8[] memory assetTypes = new uint8[](3);
        assetTypes[2] = 1;
        ngFactory.setAssetTypes(address(pool), assetTypes);

        assertTrue(_checkReaderData(CURVE_INDEX, abi.encode(address(pool))));
    }

    function test_CheckReaderData_NgPoolWithRebasingAndErc4626CoinsAccepted() external {
        uint8[] memory assetTypes = new uint8[](3);
        assetTypes[1] = 2;
        assetTypes[2] = 3;
        ngFactory.setAssetTypes(address(pool), assetTypes);

        assertTrue(_checkReaderData(CURVE_INDEX, abi.encode(address(pool))));
    }

    /// @dev DECISIONS 86 and 107: the two Ethereum pools the removed oracle gate let through are kept only if the
    ///      owner's list holds them: weETH/WETH is listed on Ethereum, WETH/rETH is not listed anywhere.
    function test_CheckReaderData_FormerOraclePoolExceptionsFollowTheList() external {
        address[2] memory formerExceptions = [ETHEREUM_WEETH_WETH_NG_POOL, ETHEREUM_WETH_RETH_NG_POOL];
        uint8[] memory assetTypes = new uint8[](2);
        assetTypes[1] = 1;
        address[] memory coins = new address[](2);
        coins[0] = address(weth);
        coins[1] = address(dai);
        uint256[] memory balances = new uint256[](2);
        balances[0] = 1_000e18;
        balances[1] = 3_000_000e18;
        for (uint256 i; i < formerExceptions.length; i++) {
            _poolAt(formerExceptions[i], 1.01e18, false);
            MockCurvePool(formerExceptions[i]).mint(address(0xdead), 1_000e18);
            registry.setPool(formerExceptions[i], formerExceptions[i], coins, balances);
            ngFactory.setAssetTypes(formerExceptions[i], assetTypes);
        }

        assertFalse(_checkReaderData(CURVE_INDEX, abi.encode(ETHEREUM_WEETH_WETH_NG_POOL)), "weETH/WETH off Ethereum");
        assertFalse(_checkReaderData(CURVE_INDEX, abi.encode(ETHEREUM_WETH_RETH_NG_POOL)), "WETH/rETH off Ethereum");
        vm.chainId(ETHEREUM_CHAIN_ID);
        assertTrue(_checkReaderData(CURVE_INDEX, abi.encode(ETHEREUM_WEETH_WETH_NG_POOL)), "weETH/WETH on Ethereum");
        assertFalse(_checkReaderData(CURVE_INDEX, abi.encode(ETHEREUM_WETH_RETH_NG_POOL)), "WETH/rETH on Ethereum");
    }

    function test_CheckReaderData_PoolWithoutVirtualPriceRefused() external {
        pool.setVirtualPrice(0);
        assertFalse(_checkReaderData(CURVE_INDEX, abi.encode(address(pool))));

        pool.setVirtualPrice(1.2e18);
        vm.mockCallRevert(address(pool), abi.encodeCall(ICurvePool.get_virtual_price, ()), "");
        assertFalse(_checkReaderData(CURVE_INDEX, abi.encode(address(pool))));
    }

    function test_CheckReaderData_PoolWithoutLpSupplyRefused() external {
        MockCurvePool emptyPool = _newPool(1e18, false);
        address[] memory coins = new address[](2);
        coins[0] = address(usdc);
        coins[1] = address(usdt);
        registry.setPool(address(emptyPool), address(emptyPool), coins, new uint256[](2));

        assertFalse(_checkReaderData(CURVE_INDEX, abi.encode(address(emptyPool))));

        emptyPool.mint(address(0xdead), 1e18);
        vm.mockCallRevert(address(emptyPool), abi.encodeWithSignature("totalSupply()"), "");
        assertFalse(_checkReaderData(CURVE_INDEX, abi.encode(address(emptyPool))));
    }

    function test_CheckReaderData_PoolOutsideRegistryRefused() external {
        MockCurvePool unregistered = _newPool(1e18, false);
        unregistered.mint(address(0xdead), 1e18);

        assertFalse(_checkReaderData(CURVE_INDEX, abi.encode(address(unregistered))));
    }

    function test_CheckReaderData_PoolWithUnaccountedCoinRefused() external {
        MockToken frax = new MockToken("Frax", "FRAX", 18, false);
        address[] memory coins = new address[](3);
        coins[0] = address(dai);
        coins[1] = address(frax);
        coins[2] = address(usdc);
        registry.setPool(address(pool), address(pool), coins, new uint256[](3));

        assertFalse(_checkReaderData(CURVE_INDEX, abi.encode(address(pool))));
    }

    function test_CheckReaderData_PoolWithActiveAuxCoinAcceptedInactiveRefused() external {
        address[] memory coins = new address[](2);
        coins[0] = address(usdc);
        coins[1] = address(eurc);
        registry.setPool(address(pool), address(pool), coins, new uint256[](2));

        assertTrue(_checkReaderData(CURVE_INDEX, abi.encode(address(pool))));

        _setAuxActive(EURC_AUX_INDEX, false);
        assertFalse(_checkReaderData(CURVE_INDEX, abi.encode(address(pool))));
    }

    function test_CheckReaderData_BasketCoinWithoutPriceFeedRefused() external {
        TokenConfig[] memory tokenConfigs = _basketTokenConfigs();
        for (uint256 i; i < tokenConfigs.length; i++) {
            if (tokenConfigs[i].token == IERC20Extended(address(dai))) {
                tokenConfigs[i].price_feed = IChainlinkAggregator(address(0));
            }
        }
        ProtectorV2 daiUnpriced = _deployCurveProtector(tokenConfigs);

        assertFalse(reader.checkReaderData(daiUnpriced, CURVE_INDEX, abi.encode(address(pool))));
        assertTrue(reader.checkReaderData(protector, CURVE_INDEX, abi.encode(address(pool))));
    }

    function test_CheckReaderData_NativeEthCoinCountsAsWeth() external {
        address[] memory coins = new address[](2);
        coins[0] = NATIVE_ETH;
        coins[1] = address(usdc);
        registry.setPool(address(pool), address(pool), coins, new uint256[](2));

        assertTrue(_checkReaderData(CURVE_INDEX, abi.encode(address(pool))));
    }

    function test_CheckReaderData_StoredRatesPoolIsCheckedOnItsOwnCoins() external {
        MockToken aDai = new MockToken("Aave DAI", "aDAI", 18, false);
        address[] memory wrapped = new address[](2);
        wrapped[0] = address(aDai);
        wrapped[1] = address(usdc);
        address[] memory underlying = new address[](2);
        underlying[0] = address(dai);
        underlying[1] = address(usdc);
        registry.setPool(address(pool), address(pool), wrapped, new uint256[](2));
        registry.setUnderlying(address(pool), underlying, new uint256[](2));

        assertTrue(_checkReaderData(CURVE_INDEX, abi.encode(address(pool))), "lending pool without stored_rates");

        pool.setStoredRatesAnswer(abi.encode([uint256(1e18), uint256(1e30)]));
        assertFalse(_checkReaderData(CURVE_INDEX, abi.encode(address(pool))), "stored_rates pool on underlying coins");
    }

    function test_CheckReaderData_CryptoswapNeedsTwoOrThreeCoins() external {
        MockCurvePool cryptoPool = _deployCryptoPool();
        assertTrue(_checkReaderData(CURVE_INDEX, abi.encode(address(cryptoPool))), "two coins");

        address[] memory coins = new address[](4);
        coins[0] = address(usdc);
        coins[1] = address(weth);
        coins[2] = address(wbtc);
        registry.setPool(address(cryptoPool), address(cryptoPool), coins, new uint256[](4));
        assertTrue(_checkReaderData(CURVE_INDEX, abi.encode(address(cryptoPool))), "three coins");

        coins[3] = address(dai);
        registry.setPool(address(cryptoPool), address(cryptoPool), coins, new uint256[](4));
        assertFalse(_checkReaderData(CURVE_INDEX, abi.encode(address(cryptoPool))), "four coins");

        coins = new address[](1);
        coins[0] = address(usdc);
        registry.setPool(address(cryptoPool), address(cryptoPool), coins, new uint256[](1));
        assertFalse(_checkReaderData(CURVE_INDEX, abi.encode(address(cryptoPool))), "one coin");
    }

    /// @dev R-CURVE-1 (H5), DECISIONS 54 and 108: a listed cryptoswap pool whose price_scale sits 10 % off the oracle
    ///      is accepted, and its LP is valued by the invariant share at the cheapest oracle price relative to
    ///      price_scale, which can not exceed what remove_liquidity pays at the oracle prices (BREAKING_CHANGES
    ///      2026-11-05).
    function test_CheckReaderData_CryptoswapPriceScaleFarFromOracleValuedAtMostAtItsExit() external {
        MockCurvePool cryptoPool = _deployCryptoPool();
        // balanced at 3300 USDC per WETH: 3.3M USDC and 1000 WETH, D = 6.6M, xcp = sqrt(3.3M * 1000) = 57445.626465e18,
        // virtual price = xcp / 50000; the oracle prices WETH at 3000
        cryptoPool.setVirtualPrice(1_148912529307605856);
        cryptoPool.setPrices(3300e18, 3300e18);
        uint256[] memory balances = new uint256[](2);
        balances[0] = 3_300_000e6;
        balances[1] = 1_000e18;
        registry.setBalances(address(cryptoPool), balances);
        assertTrue(_checkReaderData(CURVE_INDEX, abi.encode(address(cryptoPool))));
        _activate(CURVE_INDEX, abi.encode(address(cryptoPool)));
        _moveLp(cryptoPool, address(protector), 500e18);

        (uint256 usdcAmount,) = _reported(CURVE_INDEX, address(usdc));
        (uint256 wethAmount,) = _reported(CURVE_INDEX, address(weth));

        // 1 % of D is 66000 USDC-units of the pool; the cheaper coin against the scale is WETH, 3000 / 3300 USDC per
        // unit: $60000, split by the spot values $33000 and $30000; remove_liquidity pays 33000 USDC + 10 WETH = $63000
        uint256 value = usdcAmount * 1e12 + wethAmount * 3000;
        assertApproxEqRel(value, 60_000e18, 1e12);
        assertLe(value, 63_000e18);
        assertApproxEqRel(usdcAmount, uint256(60_000e6) * 33 / 63, 1e12);
    }

    function test_GetTokenBalances_SlotWithoutPoolReportsNothing() external {
        _activate(CURVE_INDEX, hex"00");

        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));

        assertEq(tokens.length, 0);
    }

    function test_GetTokenBalances_MalformedPayloadReverts() external {
        _mockReaderData(CURVE_INDEX, abi.encode(address(pool), uint256(1)));

        vm.expectRevert("CRV: data");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));
    }

    function test_GetTokenBalances_ZeroPoolPayloadReverts() external {
        _mockReaderData(CURVE_INDEX, abi.encode(address(0)));

        vm.expectRevert("CRV: pool");
        reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));
    }

    function test_GetTokenBalances_NoLpReportsNothing() external {
        _activate(CURVE_INDEX, abi.encode(address(pool)));

        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));

        assertEq(tokens.length, 0);
    }
}
