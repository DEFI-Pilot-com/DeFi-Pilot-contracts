// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {ProdReader1} from "../../src/protocolReaders/ProdReader1.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {ProtectorTestBase} from "../helpers/ProtectorTestBase.sol";

contract UniswapV4Test is ProtectorTestBase {
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal PERMIT2 = ProtocolAddressesConfig.getArbitrumMainnetConfig().permit2;
    address internal UNISWAP_V4_POSITION_MANAGER = ProtocolAddressesConfig.getArbitrumMainnetConfig().uniswapV4PositionManager;
    address internal UNISWAP_V4_POOL_MANAGER = ProtocolAddressesConfig.getArbitrumMainnetConfig().uniswapV4PoolManager;

    uint8 internal constant WETH_INDEX = 0;
    uint8 internal constant PERMIT2_INDEX = 0;
    uint8 internal constant UNISWAP_V4_POOL_INDEX = 109;
    uint24 internal constant UNISWAP_V4_FEE = 3000;
    int24 internal constant UNISWAP_V4_TICK_SPACING = 60;
    int24 internal constant UNISWAP_V4_TICK_LOWER = -189300;
    int24 internal constant UNISWAP_V4_TICK_UPPER = 198840;

    ProdReader1 internal reader;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"));

        reader = new ProdReader1(
            address(0),
            address(0),
            address(0),
            PERMIT2,
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            UNISWAP_V4_POSITION_MANAGER,
            UNISWAP_V4_POOL_MANAGER,
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0)
        );

        protector = new ProtectorV2(_buildConfigWithReader());
    }

    function test_PerformMultipleActions_UniswapV4Mint() external {
        uint256 amountWeth = 11 ether;
        uint256 amountUsdc = 20000 * 1e6;
        uint256 liquidity = 774772101;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](4);
        prepareActions[0] = _activateContract(PERMIT2_INDEX, hex"00");
        prepareActions[1] = _activateContract(UNISWAP_V4_POOL_INDEX, abi.encode(uint256(0)));
        prepareActions[2] = _permit2Approve(WETH, UNISWAP_V4_POSITION_MANAGER, amountWeth);
        prepareActions[3] = _permit2Approve(USDC, UNISWAP_V4_POSITION_MANAGER, amountUsdc);
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        uint256 tokenId = IPositionManager(UNISWAP_V4_POSITION_MANAGER).nextTokenId();

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _uniswapV4Mint(
            UNISWAP_V4_POOL_INDEX, WETH, USDC, UNISWAP_V4_FEE, UNISWAP_V4_TICK_SPACING, UNISWAP_V4_TICK_LOWER, UNISWAP_V4_TICK_UPPER, liquidity, amountWeth, amountUsdc
        );
        uint256 donation = _measureV4MintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(UNISWAP_V4_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        (PoolKey memory key,) = IPositionManager(UNISWAP_V4_POSITION_MANAGER).getPoolAndPositionInfo(tokenId);
        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());

        assertEq(Currency.unwrap(key.currency0), WETH);
        assertEq(Currency.unwrap(key.currency1), USDC);
        assertEq(IERC721(UNISWAP_V4_POSITION_MANAGER).ownerOf(tokenId), address(protector));
        assertEq(IPositionManager(UNISWAP_V4_POSITION_MANAGER).getPositionLiquidity(tokenId), liquidity);
        assertGt(_getNetProtocolBalance(tokens, amounts, isDebt, WETH_INDEX), 0);
        assertEq(IERC20Extended(WETH).allowance(address(protector), PERMIT2), 0);
        assertEq(IERC20Extended(USDC).allowance(address(protector), PERMIT2), 0);
    }

    function test_PerformMultipleActions_UniswapV4MintNative() external {
        uint256 amountEth = 11 ether;
        uint256 amountUsdc = 20000 * 1e6;
        uint256 liquidity = 774772101;
        vm.deal(address(protector), amountEth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](3);
        prepareActions[0] = _activateContract(PERMIT2_INDEX, hex"00");
        prepareActions[1] = _activateContract(UNISWAP_V4_POOL_INDEX, abi.encode(uint256(0)));
        prepareActions[2] = _permit2Approve(USDC, UNISWAP_V4_POSITION_MANAGER, amountUsdc);
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        uint256 tokenId = IPositionManager(UNISWAP_V4_POSITION_MANAGER).nextTokenId();

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _uniswapV4MintNative(
            UNISWAP_V4_POOL_INDEX, USDC, UNISWAP_V4_FEE, UNISWAP_V4_TICK_SPACING, UNISWAP_V4_TICK_LOWER, UNISWAP_V4_TICK_UPPER, liquidity, amountEth, amountUsdc
        );
        uint256 donation = _measureV4MintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(UNISWAP_V4_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        (PoolKey memory key,) = IPositionManager(UNISWAP_V4_POSITION_MANAGER).getPoolAndPositionInfo(tokenId);
        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());

        assertEq(Currency.unwrap(key.currency0), address(0));
        assertEq(Currency.unwrap(key.currency1), USDC);
        assertEq(IERC721(UNISWAP_V4_POSITION_MANAGER).ownerOf(tokenId), address(protector));
        assertEq(IPositionManager(UNISWAP_V4_POSITION_MANAGER).getPositionLiquidity(tokenId), liquidity);
        assertGt(_getNetProtocolBalance(tokens, amounts, isDebt, WETH_INDEX), 0);
        assertEq(IERC20Extended(USDC).allowance(address(protector), PERMIT2), 0);
    }

    function test_PerformMultipleActions_UniswapV4IncreaseLiquidity() external {
        uint256 amountWeth = 11 ether;
        uint256 amountUsdc = 20000 * 1e6;
        uint256 liquidity = 774772101;
        deal(WETH, address(protector), amountWeth * 2);
        deal(USDC, address(protector), amountUsdc * 2);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](4);
        prepareActions[0] = _activateContract(PERMIT2_INDEX, hex"00");
        prepareActions[1] = _activateContract(UNISWAP_V4_POOL_INDEX, abi.encode(uint256(0)));
        prepareActions[2] = _permit2Approve(WETH, UNISWAP_V4_POSITION_MANAGER, amountWeth * 2);
        prepareActions[3] = _permit2Approve(USDC, UNISWAP_V4_POSITION_MANAGER, amountUsdc * 2);
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        uint256 tokenId = IPositionManager(UNISWAP_V4_POSITION_MANAGER).nextTokenId();

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _uniswapV4Mint(
            UNISWAP_V4_POOL_INDEX, WETH, USDC, UNISWAP_V4_FEE, UNISWAP_V4_TICK_SPACING, UNISWAP_V4_TICK_LOWER, UNISWAP_V4_TICK_UPPER, liquidity, amountWeth, amountUsdc
        );
        uint256 donation = _measureV4MintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(UNISWAP_V4_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        uint128 liquidityBefore = IPositionManager(UNISWAP_V4_POSITION_MANAGER).getPositionLiquidity(tokenId);
        uint256 addLiquidity = liquidity / 2;

        ProtocolAction[] memory increaseActions = new ProtocolAction[](1);
        increaseActions[0] = _uniswapV4IncreaseLiquidity(UNISWAP_V4_POOL_INDEX, tokenId, addLiquidity, amountWeth, amountUsdc);
        vm.prank(PILOT);
        protector.performMultipleActions(increaseActions, new bytes(0));

        uint128 liquidityAfter = IPositionManager(UNISWAP_V4_POSITION_MANAGER).getPositionLiquidity(tokenId);
        assertEq(liquidityAfter - liquidityBefore, addLiquidity);
        assertEq(IERC721(UNISWAP_V4_POSITION_MANAGER).ownerOf(tokenId), address(protector));
        assertEq(IERC20Extended(WETH).allowance(address(protector), PERMIT2), 0);
        assertEq(IERC20Extended(USDC).allowance(address(protector), PERMIT2), 0);
    }

    function test_PerformMultipleActions_UniswapV4IncreaseLiquidityNative() external {
        uint256 amountEth = 11 ether;
        uint256 amountUsdc = 20000 * 1e6;
        uint256 liquidity = 774772101;
        vm.deal(address(protector), amountEth * 2);
        deal(USDC, address(protector), amountUsdc * 2);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](3);
        prepareActions[0] = _activateContract(PERMIT2_INDEX, hex"00");
        prepareActions[1] = _activateContract(UNISWAP_V4_POOL_INDEX, abi.encode(uint256(0)));
        prepareActions[2] = _permit2Approve(USDC, UNISWAP_V4_POSITION_MANAGER, amountUsdc * 2);
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        uint256 tokenId = IPositionManager(UNISWAP_V4_POSITION_MANAGER).nextTokenId();

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _uniswapV4MintNative(
            UNISWAP_V4_POOL_INDEX, USDC, UNISWAP_V4_FEE, UNISWAP_V4_TICK_SPACING, UNISWAP_V4_TICK_LOWER, UNISWAP_V4_TICK_UPPER, liquidity, amountEth, amountUsdc
        );
        uint256 donation = _measureV4MintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(UNISWAP_V4_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        uint128 liquidityBefore = IPositionManager(UNISWAP_V4_POSITION_MANAGER).getPositionLiquidity(tokenId);
        uint256 ethBefore = address(protector).balance;
        uint256 addLiquidity = liquidity / 2;

        ProtocolAction[] memory increaseActions = new ProtocolAction[](1);
        increaseActions[0] = _uniswapV4IncreaseLiquidityNative(UNISWAP_V4_POOL_INDEX, tokenId, addLiquidity, amountEth, amountUsdc);
        vm.prank(PILOT);
        protector.performMultipleActions(increaseActions, new bytes(0));

        uint128 liquidityAfter = IPositionManager(UNISWAP_V4_POSITION_MANAGER).getPositionLiquidity(tokenId);
        assertEq(liquidityAfter - liquidityBefore, addLiquidity);
        assertLt(address(protector).balance, ethBefore);
        assertEq(IERC721(UNISWAP_V4_POSITION_MANAGER).ownerOf(tokenId), address(protector));
        assertEq(IERC20Extended(USDC).allowance(address(protector), PERMIT2), 0);
    }

    function test_PerformMultipleActions_UniswapV4DecreaseLiquidity() external {
        uint256 amountWeth = 11 ether;
        uint256 amountUsdc = 20000 * 1e6;
        uint256 liquidity = 774772101;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](4);
        prepareActions[0] = _activateContract(PERMIT2_INDEX, hex"00");
        prepareActions[1] = _activateContract(UNISWAP_V4_POOL_INDEX, abi.encode(uint256(0)));
        prepareActions[2] = _permit2Approve(WETH, UNISWAP_V4_POSITION_MANAGER, amountWeth);
        prepareActions[3] = _permit2Approve(USDC, UNISWAP_V4_POSITION_MANAGER, amountUsdc);
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        uint256 tokenId = IPositionManager(UNISWAP_V4_POSITION_MANAGER).nextTokenId();

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _uniswapV4Mint(
            UNISWAP_V4_POOL_INDEX, WETH, USDC, UNISWAP_V4_FEE, UNISWAP_V4_TICK_SPACING, UNISWAP_V4_TICK_LOWER, UNISWAP_V4_TICK_UPPER, liquidity, amountWeth, amountUsdc
        );
        uint256 donation = _measureV4MintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(UNISWAP_V4_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        uint128 liquidityBefore = IPositionManager(UNISWAP_V4_POSITION_MANAGER).getPositionLiquidity(tokenId);
        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));

        ProtocolAction[] memory decreaseActions = new ProtocolAction[](1);
        decreaseActions[0] = _uniswapV4DecreaseLiquidity(UNISWAP_V4_POOL_INDEX, tokenId, liquidity / 2);
        vm.prank(PILOT);
        protector.performMultipleActions(decreaseActions, new bytes(0));

        assertEq(IPositionManager(UNISWAP_V4_POSITION_MANAGER).getPositionLiquidity(tokenId), liquidityBefore - liquidity / 2);
        assertGt(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore);
        assertEq(IERC721(UNISWAP_V4_POSITION_MANAGER).ownerOf(tokenId), address(protector));
    }

    function test_PerformMultipleActions_UniswapV4DecreaseLiquidityNative() external {
        uint256 amountEth = 11 ether;
        uint256 amountUsdc = 20000 * 1e6;
        uint256 liquidity = 774772101;
        vm.deal(address(protector), amountEth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](3);
        prepareActions[0] = _activateContract(PERMIT2_INDEX, hex"00");
        prepareActions[1] = _activateContract(UNISWAP_V4_POOL_INDEX, abi.encode(uint256(0)));
        prepareActions[2] = _permit2Approve(USDC, UNISWAP_V4_POSITION_MANAGER, amountUsdc);
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        uint256 tokenId = IPositionManager(UNISWAP_V4_POSITION_MANAGER).nextTokenId();

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _uniswapV4MintNative(
            UNISWAP_V4_POOL_INDEX, USDC, UNISWAP_V4_FEE, UNISWAP_V4_TICK_SPACING, UNISWAP_V4_TICK_LOWER, UNISWAP_V4_TICK_UPPER, liquidity, amountEth, amountUsdc
        );
        uint256 donation = _measureV4MintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(UNISWAP_V4_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        uint128 liquidityBefore = IPositionManager(UNISWAP_V4_POSITION_MANAGER).getPositionLiquidity(tokenId);
        uint256 ethBefore = address(protector).balance;

        ProtocolAction[] memory decreaseActions = new ProtocolAction[](1);
        decreaseActions[0] = _uniswapV4DecreaseLiquidity(UNISWAP_V4_POOL_INDEX, tokenId, liquidity / 2);
        vm.prank(PILOT);
        protector.performMultipleActions(decreaseActions, new bytes(0));

        assertEq(IPositionManager(UNISWAP_V4_POSITION_MANAGER).getPositionLiquidity(tokenId), liquidityBefore - liquidity / 2);
        assertGt(address(protector).balance, ethBefore);
        assertEq(IERC721(UNISWAP_V4_POSITION_MANAGER).ownerOf(tokenId), address(protector));
    }

    function test_PerformMultipleActions_UniswapV4Burn() external {
        uint256 amountWeth = 11 ether;
        uint256 amountUsdc = 20000 * 1e6;
        uint256 liquidity = 774772101;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory prepareActions = new ProtocolAction[](4);
        prepareActions[0] = _activateContract(PERMIT2_INDEX, hex"00");
        prepareActions[1] = _activateContract(UNISWAP_V4_POOL_INDEX, abi.encode(uint256(0)));
        prepareActions[2] = _permit2Approve(WETH, UNISWAP_V4_POSITION_MANAGER, amountWeth);
        prepareActions[3] = _permit2Approve(USDC, UNISWAP_V4_POSITION_MANAGER, amountUsdc);
        vm.prank(PILOT);
        protector.performMultipleActions(prepareActions, new bytes(0));

        uint256 tokenId = IPositionManager(UNISWAP_V4_POSITION_MANAGER).nextTokenId();

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _uniswapV4Mint(
            UNISWAP_V4_POOL_INDEX, WETH, USDC, UNISWAP_V4_FEE, UNISWAP_V4_TICK_SPACING, UNISWAP_V4_TICK_LOWER, UNISWAP_V4_TICK_UPPER, liquidity, amountWeth, amountUsdc
        );
        uint256 donation = _measureV4MintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(UNISWAP_V4_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));

        ProtocolAction[] memory burnActions = new ProtocolAction[](1);
        burnActions[0] = _uniswapV4Burn(UNISWAP_V4_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(burnActions, new bytes(0));

        (bool ownerCallOk,) = UNISWAP_V4_POSITION_MANAGER.staticcall(abi.encodeWithSelector(IERC721.ownerOf.selector, tokenId));
        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());

        assertFalse(ownerCallOk);
        assertEq(IPositionManager(UNISWAP_V4_POSITION_MANAGER).getPositionLiquidity(tokenId), 0);
        assertGt(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore);
        assertEq(_getNetProtocolBalance(tokens, amounts, isDebt, WETH_INDEX), 0);
    }

    function _measureV4MintDonation(ProtocolAction memory action) internal returns (uint256 donation) {
        uint256 snapshot = vm.snapshotState();

        int256 mtBefore = protector.getMainTokenTotalBalance();
        vm.startPrank(address(protector));
        for (uint256 i; i < action.approved_tokens.length; i++) {
            action.approved_tokens[i].approve(PERMIT2, action.approved_amounts[i]);
        }
        (bool ok, ) = UNISWAP_V4_POSITION_MANAGER.call{value: action.native_value}(action.data);
        vm.stopPrank();
        require(ok, "uniswap v4 donation probe failed");
        int256 mtAfter = protector.getMainTokenTotalBalance();

        vm.revertToState(snapshot);
        donation = uint256(mtBefore - mtAfter);
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
    }

    // --- Permit2 actions ---

    function _permit2Approve(address token, address spender, uint256 amount) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: PERMIT2_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "approve(address,address,uint160,uint48)",
                token,
                spender,
                uint160(amount),
                uint48(block.timestamp + 1 days)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    // --- Uniswap V4 actions ---

    function _uniswapV4Mint(
        uint8 slotIndex,
        address token0,
        address token1,
        uint24 fee,
        int24 tickSpacing,
        int24 tickLower,
        int24 tickUpper,
        uint256 liquidity,
        uint256 amount0,
        uint256 amount1
    ) internal view returns (ProtocolAction memory) {
        PoolKey memory key = PoolKey({
            currency0: Currency.wrap(token0),
            currency1: Currency.wrap(token1),
            fee: fee,
            tickSpacing: tickSpacing,
            hooks: IHooks(address(0))
        });
        bytes memory actions = abi.encodePacked(uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR));
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(key, tickLower, tickUpper, liquidity, amount0, amount1, address(protector), new bytes(0));
        params[1] = abi.encode(key.currency0, key.currency1);

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](2);
        approvedTokens[0] = IERC20Extended(token0);
        approvedTokens[1] = IERC20Extended(token1);
        uint256[] memory approvedAmounts = new uint256[](2);
        approvedAmounts[0] = amount0;
        approvedAmounts[1] = amount1;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                IPositionManager.modifyLiquidities.selector, abi.encode(actions, params), block.timestamp + 1 days
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _uniswapV4MintNative(
        uint8 slotIndex,
        address token1,
        uint24 fee,
        int24 tickSpacing,
        int24 tickLower,
        int24 tickUpper,
        uint256 liquidity,
        uint256 amount0,
        uint256 amount1
    ) internal view returns (ProtocolAction memory) {
        PoolKey memory key = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(token1),
            fee: fee,
            tickSpacing: tickSpacing,
            hooks: IHooks(address(0))
        });
        bytes memory actions =
            abi.encodePacked(uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR), uint8(Actions.SWEEP));
        bytes[] memory params = new bytes[](3);
        params[0] = abi.encode(key, tickLower, tickUpper, liquidity, amount0, amount1, address(protector), new bytes(0));
        params[1] = abi.encode(key.currency0, key.currency1);
        params[2] = abi.encode(key.currency0, address(protector));

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(token1);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amount1;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: amount0,
            data: abi.encodeWithSelector(
                IPositionManager.modifyLiquidities.selector, abi.encode(actions, params), block.timestamp + 1 days
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _uniswapV4IncreaseLiquidity(
        uint8 slotIndex,
        uint256 tokenId,
        uint256 liquidity,
        uint256 amount0,
        uint256 amount1
    ) internal view returns (ProtocolAction memory) {
        (PoolKey memory key,) = IPositionManager(UNISWAP_V4_POSITION_MANAGER).getPoolAndPositionInfo(tokenId);
        bytes memory actions = abi.encodePacked(uint8(Actions.INCREASE_LIQUIDITY), uint8(Actions.SETTLE_PAIR));
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(tokenId, liquidity, amount0, amount1, new bytes(0));
        params[1] = abi.encode(key.currency0, key.currency1);

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](2);
        approvedTokens[0] = IERC20Extended(Currency.unwrap(key.currency0));
        approvedTokens[1] = IERC20Extended(Currency.unwrap(key.currency1));
        uint256[] memory approvedAmounts = new uint256[](2);
        approvedAmounts[0] = amount0;
        approvedAmounts[1] = amount1;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                IPositionManager.modifyLiquidities.selector, abi.encode(actions, params), block.timestamp + 1 days
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _uniswapV4IncreaseLiquidityNative(
        uint8 slotIndex,
        uint256 tokenId,
        uint256 liquidity,
        uint256 amount0,
        uint256 amount1
    ) internal view returns (ProtocolAction memory) {
        (PoolKey memory key,) = IPositionManager(UNISWAP_V4_POSITION_MANAGER).getPoolAndPositionInfo(tokenId);
        bytes memory actions =
            abi.encodePacked(uint8(Actions.INCREASE_LIQUIDITY), uint8(Actions.SETTLE_PAIR), uint8(Actions.SWEEP));
        bytes[] memory params = new bytes[](3);
        params[0] = abi.encode(tokenId, liquidity, amount0, amount1, new bytes(0));
        params[1] = abi.encode(key.currency0, key.currency1);
        params[2] = abi.encode(key.currency0, address(protector));

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(Currency.unwrap(key.currency1));
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amount1;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: amount0,
            data: abi.encodeWithSelector(
                IPositionManager.modifyLiquidities.selector, abi.encode(actions, params), block.timestamp + 1 days
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _uniswapV4DecreaseLiquidity(uint8 slotIndex, uint256 tokenId, uint256 liquidity)
        internal
        view
        returns (ProtocolAction memory)
    {
        (PoolKey memory key,) = IPositionManager(UNISWAP_V4_POSITION_MANAGER).getPoolAndPositionInfo(tokenId);
        bytes memory actions = abi.encodePacked(uint8(Actions.DECREASE_LIQUIDITY), uint8(Actions.TAKE_PAIR));
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(tokenId, liquidity, uint128(0), uint128(0), new bytes(0));
        params[1] = abi.encode(key.currency0, key.currency1, address(protector));

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                IPositionManager.modifyLiquidities.selector, abi.encode(actions, params), block.timestamp + 1 days
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _uniswapV4Burn(uint8 slotIndex, uint256 tokenId) internal view returns (ProtocolAction memory) {
        (PoolKey memory key,) = IPositionManager(UNISWAP_V4_POSITION_MANAGER).getPoolAndPositionInfo(tokenId);
        bytes memory actions = abi.encodePacked(uint8(Actions.BURN_POSITION), uint8(Actions.TAKE_PAIR));
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(tokenId, uint128(0), uint128(0), new bytes(0));
        params[1] = abi.encode(key.currency0, key.currency1, address(protector));

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                IPositionManager.modifyLiquidities.selector, abi.encode(actions, params), block.timestamp + 1 days
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
