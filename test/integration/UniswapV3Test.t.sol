// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {ProdReader1} from "../../src/protocolReaders/ProdReader1.sol";
import {INonfungiblePositionManager} from "../../src/interfaces/uniswap/INonfungiblePositionManager.sol";
import {ProtectorTestBase} from "../helpers/ProtectorTestBase.sol";

contract UniswapV3Test is ProtectorTestBase {
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85;

    address internal constant UNISWAP_V3_NFPM = 0xC36442b4a4522E871399CD717aBDD847Ab11FE88;

    uint8 internal constant UNISWAP_V3_POOL_INDEX = 77;
    uint24 internal constant UNISWAP_V3_FEE = 3000;
    int24 internal constant UNISWAP_V3_TICK_LOWER = 183240;
    int24 internal constant UNISWAP_V3_TICK_UPPER = 184200;

    uint256 internal constant TEST_ACTION_BALANCE_DELTA_LIMIT = 5e17;
    uint256 internal constant TEST_ACCUMULATED_DECREASE_LIMIT = 8e17;

    ProdReader1 internal reader;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_OP_URL"));

        reader = new ProdReader1(
            address(0),
            address(0),
            address(0),
            address(0),
            WETH,
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            UNISWAP_V3_NFPM,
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
            address(0),
            address(0),
            address(0)
        );

        protector = new ProtectorV2(_buildConfigWithReader());
    }

    function test_PerformMultipleActions_UniswapV3Mint() external {
        uint256 amount0 = 10_000_000;
        uint256 amount1 = 0.0001 ether;
        deal(USDC, address(protector), amount0);
        deal(WETH, address(protector), amount1);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(UNISWAP_V3_POOL_INDEX, abi.encode(uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _uniswapV3Mint(
            UNISWAP_V3_POOL_INDEX, USDC, WETH, UNISWAP_V3_FEE, UNISWAP_V3_TICK_LOWER, UNISWAP_V3_TICK_UPPER, amount0, amount1
        );
        uint256 donation = _measureV3MintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(UNISWAP_V3_NFPM).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(UNISWAP_V3_NFPM).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(UNISWAP_V3_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        assertEq(INonfungiblePositionManager(UNISWAP_V3_NFPM).balanceOf(address(protector)), 1);
        assertEq(INonfungiblePositionManager(UNISWAP_V3_NFPM).tokenOfOwnerByIndex(address(protector), 0), tokenId);
        (, , , , , , , uint128 liquidity, , , ,) = INonfungiblePositionManager(UNISWAP_V3_NFPM).positions(tokenId);
        assertGt(liquidity, 0);
    }

    function test_PerformMultipleActions_UniswapV3IncreaseLiquidity() external {
        uint256 amount0 = 10_000_000;
        uint256 amount1 = 0.0001 ether;
        deal(USDC, address(protector), amount0);
        deal(WETH, address(protector), amount1);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(UNISWAP_V3_POOL_INDEX, abi.encode(uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _uniswapV3Mint(
            UNISWAP_V3_POOL_INDEX, USDC, WETH, UNISWAP_V3_FEE, UNISWAP_V3_TICK_LOWER, UNISWAP_V3_TICK_UPPER, amount0, amount1
        );
        uint256 donation = _measureV3MintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(UNISWAP_V3_NFPM).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(UNISWAP_V3_NFPM).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(UNISWAP_V3_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        (, , , , , , , uint128 liquidityBefore, , , ,) = INonfungiblePositionManager(UNISWAP_V3_NFPM).positions(tokenId);
        assertGt(liquidityBefore, 0);

        uint256 increaseAmount0 = 5_000_000;
        uint256 increaseAmount1 = 0.00005 ether;
        deal(USDC, address(protector), increaseAmount0);
        deal(WETH, address(protector), increaseAmount1);

        ProtocolAction[] memory increaseActions = new ProtocolAction[](1);
        increaseActions[0] = _uniswapV3IncreaseLiquidity(UNISWAP_V3_POOL_INDEX, tokenId, increaseAmount0, increaseAmount1);
        vm.expectCall(UNISWAP_V3_NFPM, increaseActions[0].data);
        vm.prank(PILOT);
        protector.performMultipleActions(increaseActions, new bytes(0));

        (, , , , , , , uint128 liquidityAfter, , , ,) = INonfungiblePositionManager(UNISWAP_V3_NFPM).positions(tokenId);
        assertGt(liquidityAfter, liquidityBefore);
    }

    function test_PerformMultipleActions_UniswapV3DecreaseLiquidity() external {
        uint256 amount0 = 10_000_000;
        uint256 amount1 = 0.0001 ether;
        deal(USDC, address(protector), amount0);
        deal(WETH, address(protector), amount1);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(UNISWAP_V3_POOL_INDEX, abi.encode(uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _uniswapV3Mint(
            UNISWAP_V3_POOL_INDEX, USDC, WETH, UNISWAP_V3_FEE, UNISWAP_V3_TICK_LOWER, UNISWAP_V3_TICK_UPPER, amount0, amount1
        );
        uint256 donation = _measureV3MintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(UNISWAP_V3_NFPM).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(UNISWAP_V3_NFPM).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(UNISWAP_V3_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        (, , , , , , , uint128 liquidityBefore, , , ,) = INonfungiblePositionManager(UNISWAP_V3_NFPM).positions(tokenId);
        assertGt(liquidityBefore, 0);

        ProtocolAction[] memory decreaseActions = new ProtocolAction[](1);
        decreaseActions[0] = _uniswapV3DecreaseLiquidity(UNISWAP_V3_POOL_INDEX, tokenId, liquidityBefore / 2);
        vm.expectCall(UNISWAP_V3_NFPM, decreaseActions[0].data);
        vm.prank(PILOT);
        protector.performMultipleActions(decreaseActions, new bytes(0));

        (, , , , , , , uint128 liquidityAfter, , , ,) = INonfungiblePositionManager(UNISWAP_V3_NFPM).positions(tokenId);
        assertLt(liquidityAfter, liquidityBefore);
        assertGt(liquidityAfter, 0);
    }

    function test_PerformMultipleActions_UniswapV3Collect() external {
        uint256 amount0 = 10_000_000;
        uint256 amount1 = 0.0001 ether;
        deal(USDC, address(protector), amount0);
        deal(WETH, address(protector), amount1);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(UNISWAP_V3_POOL_INDEX, abi.encode(uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _uniswapV3Mint(
            UNISWAP_V3_POOL_INDEX, USDC, WETH, UNISWAP_V3_FEE, UNISWAP_V3_TICK_LOWER, UNISWAP_V3_TICK_UPPER, amount0, amount1
        );
        uint256 donation = _measureV3MintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(UNISWAP_V3_NFPM).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(UNISWAP_V3_NFPM).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(UNISWAP_V3_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        (, , , , , , , uint128 liquidityMinted, , , ,) = INonfungiblePositionManager(UNISWAP_V3_NFPM).positions(tokenId);

        ProtocolAction[] memory decreaseActions = new ProtocolAction[](1);
        decreaseActions[0] = _uniswapV3DecreaseLiquidity(UNISWAP_V3_POOL_INDEX, tokenId, liquidityMinted / 2);
        vm.prank(PILOT);
        protector.performMultipleActions(decreaseActions, new bytes(0));

        (, , , , , , , uint128 liquidityBefore, , , uint128 owed0Before, uint128 owed1Before) =
            INonfungiblePositionManager(UNISWAP_V3_NFPM).positions(tokenId);
        assertGt(uint256(owed0Before) + uint256(owed1Before), 0);
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));
        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));

        ProtocolAction[] memory collectActions = new ProtocolAction[](1);
        collectActions[0] = _uniswapV3Collect(UNISWAP_V3_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(collectActions, new bytes(0));

        (, , , , , , , uint128 liquidityAfter, , , uint128 owed0After, uint128 owed1After) =
            INonfungiblePositionManager(UNISWAP_V3_NFPM).positions(tokenId);
        assertEq(owed0After, 0);
        assertEq(owed1After, 0);
        assertEq(liquidityAfter, liquidityBefore);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), usdcBefore + owed0Before);
        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore + owed1Before);
    }

    function test_PerformMultipleActions_UniswapV3Burn() external {
        uint256 amount0 = 10_000_000;
        uint256 amount1 = 0.0001 ether;
        deal(USDC, address(protector), amount0);
        deal(WETH, address(protector), amount1);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(UNISWAP_V3_POOL_INDEX, abi.encode(uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _uniswapV3Mint(
            UNISWAP_V3_POOL_INDEX, USDC, WETH, UNISWAP_V3_FEE, UNISWAP_V3_TICK_LOWER, UNISWAP_V3_TICK_UPPER, amount0, amount1
        );
        uint256 donation = _measureV3MintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(UNISWAP_V3_NFPM).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(UNISWAP_V3_NFPM).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(UNISWAP_V3_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        uint256 nftBalanceBefore = INonfungiblePositionManager(UNISWAP_V3_NFPM).balanceOf(address(protector));
        (, , , , , , , uint128 liquidityBefore, , , ,) = INonfungiblePositionManager(UNISWAP_V3_NFPM).positions(tokenId);
        assertGt(liquidityBefore, 0);

        ProtocolAction[] memory decreaseActions = new ProtocolAction[](1);
        decreaseActions[0] = _uniswapV3DecreaseLiquidity(UNISWAP_V3_POOL_INDEX, tokenId, liquidityBefore);
        vm.prank(PILOT);
        protector.performMultipleActions(decreaseActions, new bytes(0));

        ProtocolAction[] memory collectActions = new ProtocolAction[](1);
        collectActions[0] = _uniswapV3Collect(UNISWAP_V3_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(collectActions, new bytes(0));

        (, , , , , , , uint128 liquidityCleared, , , uint128 owed0Cleared, uint128 owed1Cleared) =
            INonfungiblePositionManager(UNISWAP_V3_NFPM).positions(tokenId);
        assertEq(liquidityCleared, 0);
        assertEq(owed0Cleared, 0);
        assertEq(owed1Cleared, 0);

        ProtocolAction[] memory burnActions = new ProtocolAction[](1);
        burnActions[0] = _uniswapV3Burn(UNISWAP_V3_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(burnActions, new bytes(0));

        assertEq(INonfungiblePositionManager(UNISWAP_V3_NFPM).balanceOf(address(protector)), nftBalanceBefore - 1);
    }

    function _measureV3MintDonation(ProtocolAction memory action) internal returns (uint256 donation) {
        uint256 snapshot = vm.snapshotState();

        int256 mtBefore = protector.getMainTokenTotalBalance();
        vm.startPrank(address(protector));
        for (uint256 i; i < action.approved_tokens.length; i++) {
            action.approved_tokens[i].approve(UNISWAP_V3_NFPM, action.approved_amounts[i]);
        }
        (bool ok, ) = UNISWAP_V3_NFPM.call(action.data);
        vm.stopPrank();
        require(ok, "uniswap v3 donation probe failed");
        int256 mtAfter = protector.getMainTokenTotalBalance();

        vm.revertToState(snapshot);
        donation = uint256(mtBefore - mtAfter);
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getOptimismMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.action_balance_delta_limit = TEST_ACTION_BALANCE_DELTA_LIMIT;
        config.accumulated_decrease_limit = TEST_ACCUMULATED_DECREASE_LIMIT;
    }

    // --- Uniswap V3 actions ---

    function _uniswapV3Mint(
        uint8 slotIndex,
        address token0,
        address token1,
        uint24 fee,
        int24 tickLower,
        int24 tickUpper,
        uint256 amount0,
        uint256 amount1
    ) internal view returns (ProtocolAction memory) {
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
                INonfungiblePositionManager.mint.selector,
                INonfungiblePositionManager.MintParams({
                    token0: token0,
                    token1: token1,
                    fee: fee,
                    tickLower: tickLower,
                    tickUpper: tickUpper,
                    amount0Desired: amount0,
                    amount1Desired: amount1,
                    amount0Min: 0,
                    amount1Min: 0,
                    recipient: address(protector),
                    deadline: block.timestamp + 30 minutes
                })
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _uniswapV3IncreaseLiquidity(uint8 slotIndex, uint256 tokenId, uint256 amount0, uint256 amount1)
        internal
        view
        returns (ProtocolAction memory)
    {
        (, , address token0, address token1, , , , , , , ,) = INonfungiblePositionManager(UNISWAP_V3_NFPM).positions(tokenId);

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
                INonfungiblePositionManager.increaseLiquidity.selector,
                INonfungiblePositionManager.IncreaseLiquidityParams({
                    tokenId: tokenId,
                    amount0Desired: amount0,
                    amount1Desired: amount1,
                    amount0Min: 0,
                    amount1Min: 0,
                    deadline: block.timestamp + 30 minutes
                })
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _uniswapV3DecreaseLiquidity(uint8 slotIndex, uint256 tokenId, uint128 liquidity)
        internal
        view
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                INonfungiblePositionManager.decreaseLiquidity.selector,
                INonfungiblePositionManager.DecreaseLiquidityParams({
                    tokenId: tokenId,
                    liquidity: liquidity,
                    amount0Min: 0,
                    amount1Min: 0,
                    deadline: block.timestamp + 30 minutes
                })
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _uniswapV3Collect(uint8 slotIndex, uint256 tokenId) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                INonfungiblePositionManager.collect.selector,
                INonfungiblePositionManager.CollectParams({
                    tokenId: tokenId,
                    recipient: address(protector),
                    amount0Max: type(uint128).max,
                    amount1Max: type(uint128).max
                })
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _uniswapV3Burn(uint8 slotIndex, uint256 tokenId) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(INonfungiblePositionManager.burn.selector, tokenId),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
