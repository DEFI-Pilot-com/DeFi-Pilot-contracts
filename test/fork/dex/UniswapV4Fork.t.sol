// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {DexForkBase} from "./DexForkBase.sol";

contract UniswapV4ForkTest is DexForkBase {
    using StateLibrary for IPoolManager;

    // Hookless pools are identified by their PoolKey; each one was checked live at the fork block through
    // StateView.getSlot0/getLiquidity (StateView from developers.uniswap.org/deployments.json).
    // Base WETHHook: developers.uniswap.org/deployments.json, record v4-wethhook-base.
    address internal constant BASE_WETH_HOOK = 0xB08211d57032Dd10b1974d4B876851a7F7596888;

    function test_UniswapV4_Ethereum_NativePositionLifecycle() external {
        _positionLifecycle(ETHEREUM, true, 500, 10, 2000); // ETH/USDC 0.05 %, pool id 0x21c67e77…
    }

    function test_UniswapV4_Arbitrum_NativePositionLifecycle() external {
        _positionLifecycle(ARBITRUM, true, 500, 10, 2000); // ETH/USDC 0.05 %, pool id 0x864abca0…
    }

    function test_UniswapV4_Optimism_NativePositionLifecycle() external {
        _positionLifecycle(OPTIMISM, true, 500, 10, 500); // ETH/USDC 0.05 %, pool id 0x51bf4cc5…
    }

    function test_UniswapV4_Base_NativePositionLifecycle() external {
        _positionLifecycle(BASE, true, 500, 10, 2000); // ETH/USDC 0.05 %, pool id 0x96d4b53a…
    }

    function test_UniswapV4_Polygon_NativePositionLifecycle() external {
        _positionLifecycle(POLYGON, true, 3000, 60, 1000); // POL/USDC 0.3 %, pool id 0x81d3c579…
    }

    function test_UniswapV4_Ethereum_Erc20PositionLifecycle() external {
        _positionLifecycle(ETHEREUM, false, 500, 10, 1000); // USDC/WETH 0.05 %, pool id 0x4f88f7c9…
    }

    function test_UniswapV4_Arbitrum_Erc20PositionLifecycle() external {
        _positionLifecycle(ARBITRUM, false, 500, 10, 1000); // WETH/USDC 0.05 %, pool id 0xfc7b3ad1…
    }

    function test_UniswapV4_Base_Erc20PositionLifecycle() external {
        _positionLifecycle(BASE, false, 3000, 60, 1000); // WETH/USDC 0.3 %, pool id 0x1d8c55f3…
    }

    function test_UniswapV4_Polygon_Erc20PositionLifecycle() external {
        _positionLifecycle(POLYGON, false, 500, 10, 1000); // USDC/WETH 0.05 %, pool id 0xdb26d6f2…
    }

    /// @notice Base ETH/USDC pools with the four common tick spacings: 0.01 %/1, 0.05 %/10, 0.3 %/60, 1 %/200.
    function test_UniswapV4_Base_TickSpacings() external {
        _deploy(BASE);
        uint24[4] memory fees = [uint24(100), 500, 3000, 10000];
        int24[4] memory spacings = [int24(1), 10, 60, 200];
        uint256[4] memory ids;
        for (uint256 i; i < 4; i++) {
            PoolKey memory key = _v4Key(address(0), net.usdc, fees[i], spacings[i]);
            (, int24 tick,,) = IPoolManager(cfg.uniswapV4PoolManager).getSlot0(key.toId());
            (int24 lower, int24 upper) = _rangeAround(tick, spacings[i]);
            ids[i] = _v4Mint(uint8(V4_SLOT + i), key, lower, upper, 300);
            _checkNav("spacing minted");
        }
        for (uint256 i; i < 4; i++) {
            _v4Exit(uint8(V4_SLOT + i), ids[i], Actions.BURN_POSITION, 0);
            _bind(uint8(V4_SLOT + i), "");
            _checkNav("spacing burned");
        }
        _wrapNative();
        assertEq(_checkNav("spacings unbound"), 0);
    }

    /// @notice Above the price (ETH only), below the price (USDC only) and the full tick range.
    function test_UniswapV4_Base_RangeShapes() external {
        _deploy(BASE);
        PoolKey memory key = _v4Key(address(0), net.usdc, 3000, 60);
        (, int24 tick,,) = IPoolManager(cfg.uniswapV4PoolManager).getSlot0(key.toId());
        int24 base = _floorTick(tick, 60);
        uint256 above = _v4Mint(V4_SLOT, key, base + 540, base + 780, 500);
        uint256 below = _v4Mint(V4_SLOT + 1, key, base - 780, base - 540, 500);
        uint256 full = _v4Mint(V4_SLOT + 2, key, -887220, 887220, 500);
        _checkNav("three shapes");
        _roundTripV4(key, 20_000);
        _checkNav("three shapes after swaps");
        uint256[3] memory ids = [above, below, full];
        for (uint256 i; i < 3; i++) {
            _v4Exit(uint8(V4_SLOT + i), ids[i], Actions.BURN_POSITION, 0);
            _bind(uint8(V4_SLOT + i), "");
        }
        _wrapNative();
        assertEq(_checkNav("shapes unbound"), 0);
    }

    /// @notice V4 pays the accrued fees into the caller's delta on any liquidity change. When the fees of one currency
    ///         exceed what an increase needs while the other currency is owed, neither SETTLE_PAIR nor TAKE_PAIR — the
    ///         only closing actions the reader allows — can close both deltas; collecting the fees first does.
    function test_UniswapV4_Base_IncreaseWithAccruedFees() external {
        _deploy(BASE);
        PoolKey memory key = _v4Key(address(0), net.usdc, 500, 10);
        IPoolManager manager = IPoolManager(cfg.uniswapV4PoolManager);
        uint256 id = _mintAround(key, 2000);

        // one-way swap: the position earns fees in ETH only
        uint256 ethIn = _usd(net.weth, 10_000);
        vm.deal(address(swapper), ethIn);
        uint256 usdcOut = swapper.swapV4(manager, key, true, ethIn);

        uint128 tiny = IPositionManager(cfg.uniswapV4PositionManager).getPositionLiquidity(id) / 1_000_000;
        ProtocolAction memory increase = _tinyIncrease(key, id, tiny);
        ProtocolAction[] memory batch = new ProtocolAction[](1);
        batch[0] = increase;
        vm.expectRevert(
            _wrappedRevert(abi.encodeWithSignature("DeltaNotNegative(address)", Currency.unwrap(key.currency0)))
        );
        vm.prank(PILOT);
        protector.performMultipleActions(batch, new bytes(0));

        swapper.swapV4(manager, key, false, usdcOut);
        uint256 nav = _nav();
        _v4Exit(V4_SLOT, id, Actions.DECREASE_LIQUIDITY, 0);
        _checkNeutral(nav, "fees collected");
        _run(increase);
        _checkNav("increase after collecting");

        _v4Exit(V4_SLOT, id, Actions.BURN_POSITION, 0);
        _bind(V4_SLOT, "");
        _wrapNative();
        assertEq(_checkNav("unbound"), 0);
    }

    function test_UniswapV4_Base_HookedPoolRejected() external {
        _deploy(BASE);
        PoolKey memory key = PoolKey(Currency.wrap(address(0)), Currency.wrap(net.weth), 0, 1, IHooks(BASE_WETH_HOOK));
        _bind(V4_SLOT, abi.encode(uint256(0)));
        bytes memory first = _v4MintParams(key, -10, 10, 1e9, 1 ether, 1 ether);
        ProtocolAction[] memory batch = new ProtocolAction[](1);
        batch[0] = _v4Settle(V4_SLOT, key, Actions.MINT_POSITION, first, 1 ether, 1 ether);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(batch, new bytes(0));
    }

    /// @notice Native pools pair the chain's native coin with USDC; ERC-20 pools pair USDC with the chain's WETH
    ///         (WETH9, or the PoS-bridged WETH on Polygon).
    function _positionLifecycle(uint256 chainId, bool native, uint24 fee, int24 spacing, uint256 usd) internal {
        _deploy(chainId);
        address token = native ? address(0) : chainId == POLYGON ? net.extra : net.weth;
        PoolKey memory key = token == address(0) || token < net.usdc
            ? _v4Key(token, net.usdc, fee, spacing)
            : _v4Key(net.usdc, token, fee, spacing);
        assertGt(IPoolManager(cfg.uniswapV4PoolManager).getLiquidity(key.toId()), 0, "pool not live");
        uint256 id = _mintAround(key, usd);
        assertEq(IERC721(cfg.uniswapV4PositionManager).ownerOf(id), address(protector));
        _checkNav("mint");

        uint128 liquidity = IPositionManager(cfg.uniswapV4PositionManager).getPositionLiquidity(id);
        _v4Increase(V4_SLOT, id, usd / 2);
        assertGt(IPositionManager(cfg.uniswapV4PositionManager).getPositionLiquidity(id), liquidity);
        _checkNav("increase");

        uint256 nav = _nav();
        _roundTripV4(key, usd * 20);
        assertGt(_nav(), nav, "uncollected fees not in NAV");
        _checkNav("fees accrued");

        nav = _nav();
        _v4Exit(V4_SLOT, id, Actions.DECREASE_LIQUIDITY, 0);
        _checkNeutral(nav, "collect fees");

        _v4Exit(
            V4_SLOT,
            id,
            Actions.DECREASE_LIQUIDITY,
            IPositionManager(cfg.uniswapV4PositionManager).getPositionLiquidity(id) / 2
        );
        _checkNav("partial decrease");

        _v4Exit(V4_SLOT, id, Actions.BURN_POSITION, 0);
        vm.expectRevert(bytes("NOT_MINTED"));
        IERC721(cfg.uniswapV4PositionManager).ownerOf(id);
        _checkNav("burn");

        _bind(V4_SLOT, "");
        _wrapNative();
        assertEq(address(protector).balance, 0);
        assertEq(_checkNav("unbound"), 0);
    }

    function _mintAround(PoolKey memory key, uint256 usd) internal returns (uint256) {
        (, int24 tick,,) = IPoolManager(cfg.uniswapV4PoolManager).getSlot0(key.toId());
        (int24 lower, int24 upper) = _rangeAround(tick, key.tickSpacing);
        return _v4Mint(V4_SLOT, key, lower, upper, usd);
    }

    /// @notice Wraps the native coin the position returned back into the basket token through WETH9.deposit().
    function _wrapNative() internal {
        uint256 native = address(protector).balance;
        if (native == 0) return;
        _bind(NATIVE_SLOT, hex"00");
        ProtocolAction memory wrap =
            _action(NATIVE_SLOT, abi.encodeWithSignature("deposit()"), address(0), 0, address(0), 0);
        wrap.native_value = native;
        uint256 nav = _nav();
        _run(wrap);
        _checkNeutral(nav, "wrap native");
    }

    function _tinyIncrease(PoolKey memory key, uint256 id, uint128 liquidity) internal returns (ProtocolAction memory) {
        uint256 max0 = _usd(net.weth, 10);
        uint256 max1 = _usd(net.usdc, 10);
        vm.deal(address(protector), address(protector).balance + max0);
        _give(net.usdc, max1);
        bytes memory first = abi.encode(id, uint256(liquidity), uint128(max0), uint128(max1), new bytes(0));
        return _v4Settle(V4_SLOT, key, Actions.INCREASE_LIQUIDITY, first, max0, max1);
    }
}
