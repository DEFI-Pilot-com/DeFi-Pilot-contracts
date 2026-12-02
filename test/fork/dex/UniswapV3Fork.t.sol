// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {INonfungiblePositionManager} from "../../../src/interfaces/uniswap/INonfungiblePositionManager.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {DexForkBase, IDexV3Pool} from "./DexForkBase.sol";

contract UniswapV3ForkTest is DexForkBase {
    // Pools = UniswapV3Factory.getPool(WETH|WPOL, USDC, fee) at the fork block (factory of the configured NPM,
    // developers.uniswap.org/deployments.json); TVL = token balances of the pool at that block.
    address internal constant ETHEREUM_USDC_WETH_100 = 0xE0554a476A092703abdB3Ef35c80e0D76d32939F; // ~9 M$
    address internal constant ETHEREUM_USDC_WETH_500 = 0x88e6A0c2dDD26FEEb64F039a2c41296FcB3f5640; // ~84 M$
    address internal constant ETHEREUM_USDC_WETH_3000 = 0x8ad599c3A0ff1De082011EFDDc58f1908eb6e6D8; // ~54 M$
    address internal constant ETHEREUM_USDC_WETH_10000 = 0x7BeA39867e4169DBe237d55C8242a8f2fcDcc387; // ~0.8 M$
    address internal constant ARBITRUM_WETH_USDC_100 = 0x6f38e884725a116C9C7fBF208e79FE8828a2595F; // ~0.14 M$
    address internal constant ARBITRUM_WETH_USDC_500 = 0xC6962004f452bE9203591991D15f6b388e09E8D0; // ~38 M$
    address internal constant ARBITRUM_WETH_USDC_3000 = 0xc473e2aEE3441BF9240Be85eb122aBB059A3B57c; // ~5.3 M$
    address internal constant ARBITRUM_WETH_USDC_10000 = 0x42FC852A750BA93D5bf772ecdc857e87a86403a9; // ~0.14 M$
    address internal constant OPTIMISM_USDC_WETH_100 = 0xeb0D8D9e19B749eFB20c67D71EE50b46dFE5755F; // ~70 $
    address internal constant OPTIMISM_USDC_WETH_500 = 0x1fb3cf6e48F1E7B10213E7b6d87D4c073C7Fdb7b; // ~0.25 M$
    address internal constant OPTIMISM_USDC_WETH_3000 = 0xc1738D90E2E26C35784A0d3E3d8A9f795074bcA4; // ~5.2 M$
    address internal constant OPTIMISM_USDC_WETH_10000 = 0xd4CB5566b5C16eF2f4A08b1438052013171212A2; // ~49 k$
    address internal constant BASE_WETH_USDC_100 = 0xb4CB800910B228ED3d0834cF79D697127BBB00e5; // ~0.52 M$
    // tiers 200, 300 and 400 are enabled on Base only: ~0.6 k$, ~35 k$, ~1.7 k$
    address internal constant BASE_WETH_USDC_200 = 0x1C450D7d1FD98A0b04E30deCFc83497b33A4F608;
    address internal constant BASE_WETH_USDC_300 = 0x18b497f71122622557E4634c47a05647fF859f47;
    address internal constant BASE_WETH_USDC_400 = 0x56C8989222ed293E3c4a22628d8BCA633cE1eb99;
    address internal constant BASE_WETH_USDC_500 = 0xd0b53D9277642d899DF5C87A3966A349A798F224; // ~8.4 M$
    address internal constant BASE_WETH_USDC_3000 = 0x6c561B446416E1A00E8E93E221854d6eA4171372; // ~157 M$
    address internal constant BASE_WETH_USDC_10000 = 0x0b1C2DCbBfA744ebD3fC17fF1A96A1E1Eb4B2d69; // ~0.94 M$
    address internal constant POLYGON_WPOL_USDC_100 = 0x504E73e75e5e88500F632fFe130FC91fcE1559DA; // ~0.7 k$
    address internal constant POLYGON_WPOL_USDC_500 = 0xB6e57ed85c4c9dbfEF2a68711e9d6f36c56e0FcB; // ~0.22 M$
    address internal constant POLYGON_WPOL_USDC_3000 = 0x2DB87C4831B2fec2E35591221455834193b50D1B; // ~16 k$
    address internal constant POLYGON_WPOL_USDC_10000 = 0xc9F9F6E0D776eed0d53f96Ba29247832e2C4D91d; // ~2.9 k$

    function test_UniswapV3_Ethereum_PositionLifecycle() external {
        _positionLifecycle(ETHEREUM, ETHEREUM_USDC_WETH_500, 500, 10, 2000);
    }

    function test_UniswapV3_Arbitrum_PositionLifecycle() external {
        _positionLifecycle(ARBITRUM, ARBITRUM_WETH_USDC_500, 500, 10, 2000);
    }

    function test_UniswapV3_Optimism_PositionLifecycle() external {
        _positionLifecycle(OPTIMISM, OPTIMISM_USDC_WETH_3000, 3000, 60, 1000);
    }

    function test_UniswapV3_Base_PositionLifecycle() external {
        _positionLifecycle(BASE, BASE_WETH_USDC_500, 500, 10, 2000);
    }

    function test_UniswapV3_Polygon_PositionLifecycle() external {
        _positionLifecycle(POLYGON, POLYGON_WPOL_USDC_500, 500, 10, 500);
    }

    function test_UniswapV3_Ethereum_FeeTiers() external {
        _deploy(ETHEREUM);
        _feeTiers(
            [ETHEREUM_USDC_WETH_100, ETHEREUM_USDC_WETH_500, ETHEREUM_USDC_WETH_3000, ETHEREUM_USDC_WETH_10000],
            [uint24(100), 500, 3000, 10000],
            [int24(1), 10, 60, 200]
        );
    }

    function test_UniswapV3_Arbitrum_FeeTiers() external {
        _deploy(ARBITRUM);
        _feeTiers(
            [ARBITRUM_WETH_USDC_100, ARBITRUM_WETH_USDC_500, ARBITRUM_WETH_USDC_3000, ARBITRUM_WETH_USDC_10000],
            [uint24(100), 500, 3000, 10000],
            [int24(1), 10, 60, 200]
        );
    }

    function test_UniswapV3_Optimism_FeeTiers() external {
        _deploy(OPTIMISM);
        _feeTiers(
            [OPTIMISM_USDC_WETH_100, OPTIMISM_USDC_WETH_500, OPTIMISM_USDC_WETH_3000, OPTIMISM_USDC_WETH_10000],
            [uint24(100), 500, 3000, 10000],
            [int24(1), 10, 60, 200]
        );
    }

    function test_UniswapV3_Polygon_FeeTiers() external {
        _deploy(POLYGON);
        _feeTiers(
            [POLYGON_WPOL_USDC_100, POLYGON_WPOL_USDC_500, POLYGON_WPOL_USDC_3000, POLYGON_WPOL_USDC_10000],
            [uint24(100), 500, 3000, 10000],
            [int24(1), 10, 60, 200]
        );
    }

    /// @notice Base enables three extra tiers (200/4, 300/6, 400/8 — UniswapV3Factory.feeAmountTickSpacing).
    function test_UniswapV3_Base_FeeTiers() external {
        _deploy(BASE);
        _feeTiers(
            [BASE_WETH_USDC_100, BASE_WETH_USDC_200, BASE_WETH_USDC_300, BASE_WETH_USDC_400],
            [uint24(100), 200, 300, 400],
            [int24(1), 4, 6, 8]
        );
        _feeTiers(
            [BASE_WETH_USDC_500, BASE_WETH_USDC_3000, BASE_WETH_USDC_10000, BASE_WETH_USDC_100],
            [uint24(500), 3000, 10000, 100],
            [int24(10), 60, 200, 1]
        );
    }

    function test_UniswapV3_Base_RangeShapes() external {
        _rangeShapes(BASE, BASE_WETH_USDC_500, 500, 10);
    }

    function test_UniswapV3_Ethereum_RangeShapes() external {
        _rangeShapes(ETHEREUM, ETHEREUM_USDC_WETH_3000, 3000, 60);
    }

    function _positionLifecycle(uint256 chainId, address pool, uint24 fee, int24 spacing, uint256 usd) internal {
        _deploy(chainId);
        address npm = cfg.uniswapV3NonfungiblePositionManager;
        (, int24 tick) = IDexV3Pool(pool).slot0();
        (int24 lower, int24 upper) = _rangeAround(tick, spacing);

        uint256 id = _npmMint(V3_SLOT, npm, pool, fee, lower, upper, usd);
        assertEq(IERC721(npm).ownerOf(id), address(protector));
        _checkNav("mint");

        uint128 liquidity = _npmLiquidity(npm, id);
        _npmIncrease(V3_SLOT, npm, id, usd / 2);
        assertGt(_npmLiquidity(npm, id), liquidity);
        _checkNav("increase");

        uint256 navBeforeSwaps = _nav();
        _roundTripV3(pool, usd * 20);
        // principal is valued at the oracle price, so only the fees the swaps paid move NAV
        assertGt(_nav(), navBeforeSwaps, "uncollected fees not in NAV");
        _checkNav("fees accrued");

        uint256 navBeforeCollect = _nav();
        uint256 token0Before = IERC20Extended(IDexV3Pool(pool).token0()).balanceOf(address(protector));
        _npmCollect(V3_SLOT, id);
        assertGt(IERC20Extended(IDexV3Pool(pool).token0()).balanceOf(address(protector)), token0Before);
        _checkNeutral(navBeforeCollect, "collect fees");

        _npmDecrease(V3_SLOT, id, _npmLiquidity(npm, id) / 2);
        _checkNav("partial decrease");
        uint256 navOwed = _nav();
        _npmCollect(V3_SLOT, id);
        _checkNeutral(navOwed, "collect partial");

        _npmDecrease(V3_SLOT, id, _npmLiquidity(npm, id));
        (,,,,,,, uint128 left,,, uint128 owed0, uint128 owed1) = INonfungiblePositionManager(npm).positions(id);
        assertEq(left, 0);
        assertGt(uint256(owed0) + owed1, 0);
        _checkNav("closed position with owed tokens");

        navOwed = _nav();
        _npmCollect(V3_SLOT, id);
        _checkNeutral(navOwed, "collect all");
        _npmBurn(V3_SLOT, id);
        vm.expectRevert(bytes("ERC721: owner query for nonexistent token"));
        IERC721(npm).ownerOf(id);
        _checkNeutral(navOwed, "burn");

        _bind(V3_SLOT, "");
        assertEq(uint256(_getActiveContractFlags()) & (1 << V3_SLOT), 0);
        assertEq(_checkNav("unbound"), 0);
    }

    function _feeTiers(address[4] memory pools, uint24[4] memory fees, int24[4] memory spacings) internal {
        address npm = cfg.uniswapV3NonfungiblePositionManager;
        uint256[4] memory ids;
        for (uint256 i; i < 4; i++) {
            _allowPriceGap(pools[i]);
            (, int24 tick) = IDexV3Pool(pools[i]).slot0();
            (int24 lower, int24 upper) = _rangeAround(tick, spacings[i]);
            ids[i] = _npmMint(uint8(V3_SLOT + i), npm, pools[i], fees[i], lower, upper, 200);
            (,,,, uint24 fee,,,,,,,) = INonfungiblePositionManager(npm).positions(ids[i]);
            assertEq(fee, fees[i]);
            _checkNav("tier minted");
        }
        for (uint256 i; i < 4; i++) {
            _npmDecrease(uint8(V3_SLOT + i), ids[i], _npmLiquidity(npm, ids[i]));
            _npmCollect(uint8(V3_SLOT + i), ids[i]);
            _npmBurn(uint8(V3_SLOT + i), ids[i]);
            _bind(uint8(V3_SLOT + i), "");
            _checkNav("tier closed");
        }
        assertEq(_checkNav("tiers unbound"), 0);
    }

    /// @notice Position above the price (token0 only), below the price (token1 only) and over the full tick range.
    function _rangeShapes(uint256 chainId, address pool, uint24 fee, int24 spacing) internal {
        _deploy(chainId);
        address npm = cfg.uniswapV3NonfungiblePositionManager;
        (, int24 tick) = IDexV3Pool(pool).slot0();
        int24 base = _floorTick(tick, spacing);
        int24 away = (500 / spacing + 1) * spacing;
        int24 width = (200 / spacing + 1) * spacing;
        uint256 above = _npmMint(V3_SLOT, npm, pool, fee, base + away, base + away + width, 500);
        uint256 below = _npmMint(V3_SLOT + 1, npm, pool, fee, base - away - width, base - away, 500);
        uint256 full =
            _npmMint(V3_SLOT + 2, npm, pool, fee, -887272 / spacing * spacing, 887272 / spacing * spacing, 500);
        _checkNav("three shapes");

        _roundTripV3(pool, 20_000);
        _checkNav("three shapes after swaps");

        uint256[3] memory ids = [above, below, full];
        for (uint256 i; i < 3; i++) {
            _npmDecrease(uint8(V3_SLOT + i), ids[i], _npmLiquidity(npm, ids[i]));
            _npmCollect(uint8(V3_SLOT + i), ids[i]);
            _npmBurn(uint8(V3_SLOT + i), ids[i]);
            _bind(uint8(V3_SLOT + i), "");
        }
        assertEq(_checkNav("shapes unbound"), 0);
    }
}
