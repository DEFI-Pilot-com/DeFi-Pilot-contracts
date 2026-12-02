// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ProdReader1} from "../../src/protocolReaders/ProdReader1.sol";
import {INonfungiblePositionManager} from "../../src/interfaces/pancake/interfaces/INonfungiblePositionManager.sol";
import {IMasterChefV3} from "../../src/interfaces/pancake/IMasterChefV3.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {ProtectorTestBase} from "../helpers/ProtectorTestBase.sol";

contract PancakeV3Test is ProtectorTestBase {
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant CAKE = 0x1b896893dfc86bb67Cf57767298b9073D2c1bA2c;
    address internal PERMIT2 = ProtocolAddressesConfig.getArbitrumMainnetConfig().permit2;
    address internal PANCAKE_NONFUNGIBLE_POSITION_MANAGER = ProtocolAddressesConfig.getArbitrumMainnetConfig().pancakeNonfungiblePositionManager;
    address internal PANCAKE_MASTER_CHEF_V3 = ProtocolAddressesConfig.getArbitrumMainnetConfig().pancakeMasterChefV3;

    address internal constant WETH_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant USDC_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant CAKE_FEED = 0x256654437f1ADA8057684b18d742eFD14034C400;

    uint8 internal constant CAKE_INDEX = 0;
    uint8 internal constant WETH_INDEX = 1;
    uint8 internal constant USDC_INDEX = 2;
    uint8 internal constant PANCAKE_POOL_INDEX = 141;

    uint24 internal constant PANCAKE_FEE = 100;
    int24 internal constant PANCAKE_TICK_LOWER = -198080;
    int24 internal constant PANCAKE_TICK_UPPER = -191148;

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
            address(0),
            address(0),
            PANCAKE_NONFUNGIBLE_POSITION_MANAGER,
            PANCAKE_MASTER_CHEF_V3,
            CAKE,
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

    function test_PerformMultipleActions_PancakeMint() external {
        uint256 amountWeth = 0.0001 ether;
        uint256 amountUsdc = 10 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(PANCAKE_POOL_INDEX, abi.encode(uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _pancakeMint(
            PANCAKE_POOL_INDEX, WETH, USDC, PANCAKE_FEE, PANCAKE_TICK_LOWER, PANCAKE_TICK_UPPER, amountWeth, amountUsdc
        );
        uint256 donation = _measurePancakeMintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(PANCAKE_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        assertEq(abi.decode(protector.reader_data(protector.getProtocolReader(READER_INDEX), PANCAKE_POOL_INDEX), (uint256)), tokenId);
        (,, address token0, address token1,,, int24 tickUpper, uint128 liquidity,,,,) =
            INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).positions(tokenId);
        assertEq(token0, WETH);
        assertEq(token1, USDC);
        assertEq(tickUpper, PANCAKE_TICK_UPPER);
        assertGt(liquidity, 0);
        assertEq(IERC20Extended(WETH).allowance(address(protector), PANCAKE_NONFUNGIBLE_POSITION_MANAGER), 0);
        assertEq(IERC20Extended(USDC).allowance(address(protector), PANCAKE_NONFUNGIBLE_POSITION_MANAGER), 0);

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, _getActiveContractFlags());
        assertGt(
            _getNetProtocolBalance(tokens, amounts, isDebt, WETH_INDEX) + _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX), 0
        );
    }

    function test_PerformMultipleActions_PancakeIncreaseLiquidity() external {
        uint256 amountWeth = 0.0001 ether;
        uint256 amountUsdc = 10 * 1e6;
        deal(WETH, address(protector), amountWeth * 2);
        deal(USDC, address(protector), amountUsdc * 2);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(PANCAKE_POOL_INDEX, abi.encode(uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _pancakeMint(
            PANCAKE_POOL_INDEX, WETH, USDC, PANCAKE_FEE, PANCAKE_TICK_LOWER, PANCAKE_TICK_UPPER, amountWeth, amountUsdc
        );
        uint256 donation = _measurePancakeMintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(PANCAKE_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        (,,,,,,, uint128 liquidityBefore,,,,) =
            INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).positions(tokenId);

        ProtocolAction[] memory increaseActions = new ProtocolAction[](1);
        increaseActions[0] = _pancakeIncreaseLiquidity(PANCAKE_POOL_INDEX, tokenId, amountWeth, amountUsdc);
        vm.prank(PILOT);
        protector.performMultipleActions(increaseActions, new bytes(0));

        (,,,,,,, uint128 liquidityAfter,,,,) =
            INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).positions(tokenId);
        assertGt(liquidityAfter, liquidityBefore);
        assertEq(IERC20Extended(WETH).allowance(address(protector), PANCAKE_NONFUNGIBLE_POSITION_MANAGER), 0);
        assertEq(IERC20Extended(USDC).allowance(address(protector), PANCAKE_NONFUNGIBLE_POSITION_MANAGER), 0);
    }

    function test_PerformMultipleActions_PancakeDecreaseLiquidity() external {
        uint256 amountWeth = 0.0001 ether;
        uint256 amountUsdc = 10 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(PANCAKE_POOL_INDEX, abi.encode(uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _pancakeMint(
            PANCAKE_POOL_INDEX, WETH, USDC, PANCAKE_FEE, PANCAKE_TICK_LOWER, PANCAKE_TICK_UPPER, amountWeth, amountUsdc
        );
        uint256 donation = _measurePancakeMintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(PANCAKE_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        (,,,,,,, uint128 liquidityBefore,,,,) =
            INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).positions(tokenId);

        ProtocolAction[] memory decreaseActions = new ProtocolAction[](1);
        decreaseActions[0] = _pancakeDecreaseLiquidity(PANCAKE_POOL_INDEX, tokenId, liquidityBefore);
        vm.prank(PILOT);
        protector.performMultipleActions(decreaseActions, new bytes(0));

        (,,,,,,, uint128 liquidityAfter,,, uint128 owed0, uint128 owed1) =
            INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).positions(tokenId);
        assertEq(liquidityAfter, 0);
        assertGt(uint256(owed0) + uint256(owed1), 0);
    }

    function test_PerformMultipleActions_PancakeCollect() external {
        uint256 amountWeth = 0.0001 ether;
        uint256 amountUsdc = 10 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(PANCAKE_POOL_INDEX, abi.encode(uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _pancakeMint(
            PANCAKE_POOL_INDEX, WETH, USDC, PANCAKE_FEE, PANCAKE_TICK_LOWER, PANCAKE_TICK_UPPER, amountWeth, amountUsdc
        );
        uint256 donation = _measurePancakeMintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(PANCAKE_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        (,,,,,,, uint128 liquidityMinted,,,,) =
            INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).positions(tokenId);
        ProtocolAction[] memory decreaseActions = new ProtocolAction[](1);
        decreaseActions[0] = _pancakeDecreaseLiquidity(PANCAKE_POOL_INDEX, tokenId, liquidityMinted);
        vm.prank(PILOT);
        protector.performMultipleActions(decreaseActions, new bytes(0));

        (,,,,,,,,,, uint128 owed0Before, uint128 owed1Before) =
            INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).positions(tokenId);
        assertGt(uint256(owed0Before) + uint256(owed1Before), 0);
        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));

        ProtocolAction[] memory collectActions = new ProtocolAction[](1);
        collectActions[0] = _pancakeCollect(PANCAKE_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(collectActions, new bytes(0));

        (,,,,,,,,,, uint128 owed0After, uint128 owed1After) =
            INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).positions(tokenId);
        assertEq(owed0After, 0);
        assertEq(owed1After, 0);
        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore + owed0Before);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), usdcBefore + owed1Before);
    }

    function test_PerformMultipleActions_PancakeBurn() external {
        uint256 amountWeth = 0.0001 ether;
        uint256 amountUsdc = 10 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(PANCAKE_POOL_INDEX, abi.encode(uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _pancakeMint(
            PANCAKE_POOL_INDEX, WETH, USDC, PANCAKE_FEE, PANCAKE_TICK_LOWER, PANCAKE_TICK_UPPER, amountWeth, amountUsdc
        );
        uint256 donation = _measurePancakeMintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(PANCAKE_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        uint256 nftBalanceBefore =
            INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).balanceOf(address(protector));
        (,,,,,,, uint128 liquidityMinted,,,,) =
            INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).positions(tokenId);

        ProtocolAction[] memory decreaseActions = new ProtocolAction[](1);
        decreaseActions[0] = _pancakeDecreaseLiquidity(PANCAKE_POOL_INDEX, tokenId, liquidityMinted);
        vm.prank(PILOT);
        protector.performMultipleActions(decreaseActions, new bytes(0));

        ProtocolAction[] memory collectActions = new ProtocolAction[](1);
        collectActions[0] = _pancakeCollect(PANCAKE_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(collectActions, new bytes(0));

        (,,,,,,, uint128 liquidityCleared,,, uint128 owed0Cleared, uint128 owed1Cleared) =
            INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).positions(tokenId);
        assertEq(liquidityCleared, 0);
        assertEq(owed0Cleared, 0);
        assertEq(owed1Cleared, 0);

        ProtocolAction[] memory burnActions = new ProtocolAction[](1);
        burnActions[0] = _pancakeBurn(PANCAKE_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(burnActions, new bytes(0));

        assertEq(
            INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).balanceOf(address(protector)),
            nftBalanceBefore - 1
        );
        (bool ownerCallOk,) = PANCAKE_NONFUNGIBLE_POSITION_MANAGER.staticcall(
            abi.encodeWithSelector(IERC721.ownerOf.selector, tokenId)
        );
        assertFalse(ownerCallOk);

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, _getActiveContractFlags());
        assertEq(_getNetProtocolBalance(tokens, amounts, isDebt, WETH_INDEX), 0);
        assertEq(_getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX), 0);
    }

    function test_PerformMultipleActions_PancakeWithoutMasterChef() external {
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
            address(0),
            address(0),
            PANCAKE_NONFUNGIBLE_POSITION_MANAGER,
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

        uint256 amountWeth = 0.0001 ether;
        uint256 amountUsdc = 10 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(PANCAKE_POOL_INDEX, abi.encode(uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _pancakeMint(
            PANCAKE_POOL_INDEX, WETH, USDC, PANCAKE_FEE, PANCAKE_TICK_LOWER, PANCAKE_TICK_UPPER, amountWeth, amountUsdc
        );
        uint256 donation = _measurePancakeMintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(PANCAKE_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        assertEq(abi.decode(protector.reader_data(protector.getProtocolReader(READER_INDEX), PANCAKE_POOL_INDEX), (uint256)), tokenId);
        assertEq(IERC20Extended(WETH).allowance(address(protector), PANCAKE_NONFUNGIBLE_POSITION_MANAGER), 0);
        assertEq(IERC20Extended(USDC).allowance(address(protector), PANCAKE_NONFUNGIBLE_POSITION_MANAGER), 0);

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, _getActiveContractFlags());
        assertGt(
            _getNetProtocolBalance(tokens, amounts, isDebt, WETH_INDEX) + _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX), 0
        );

        (,,,,,,, uint128 liquidityMinted,,,,) =
            INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).positions(tokenId);
        ProtocolAction[] memory decreaseActions = new ProtocolAction[](1);
        decreaseActions[0] = _pancakeDecreaseLiquidity(PANCAKE_POOL_INDEX, tokenId, liquidityMinted);
        vm.prank(PILOT);
        protector.performMultipleActions(decreaseActions, new bytes(0));

        ProtocolAction[] memory collectActions = new ProtocolAction[](1);
        collectActions[0] = _pancakeCollect(PANCAKE_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(collectActions, new bytes(0));

        (,,,,,,, uint128 liquidityCleared,,, uint128 owed0Cleared, uint128 owed1Cleared) =
            INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).positions(tokenId);
        assertEq(liquidityCleared, 0);
        assertEq(owed0Cleared, 0);
        assertEq(owed1Cleared, 0);

        ProtocolAction[] memory burnActions = new ProtocolAction[](1);
        burnActions[0] = _pancakeBurn(PANCAKE_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(burnActions, new bytes(0));

        (bool ownerCallOk,) = PANCAKE_NONFUNGIBLE_POSITION_MANAGER.staticcall(
            abi.encodeWithSelector(IERC721.ownerOf.selector, tokenId)
        );
        assertFalse(ownerCallOk);

        (tokens, amounts, isDebt) = reader.getTokenBalances(protector, _getActiveContractFlags());
        assertEq(_getNetProtocolBalance(tokens, amounts, isDebt, WETH_INDEX), 0);
        assertEq(_getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX), 0);
    }

    function test_PerformMultipleActions_PancakeStake() external {
        uint256 amountWeth = 0.0001 ether;
        uint256 amountUsdc = 10 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(PANCAKE_POOL_INDEX, abi.encode(uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _pancakeMint(
            PANCAKE_POOL_INDEX, WETH, USDC, PANCAKE_FEE, PANCAKE_TICK_LOWER, PANCAKE_TICK_UPPER, amountWeth, amountUsdc
        );
        uint256 donation = _measurePancakeMintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(PANCAKE_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        ProtocolAction[] memory stakeActions = new ProtocolAction[](1);
        stakeActions[0] = _pancakeStake(PANCAKE_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(stakeActions, new bytes(0));

        assertEq(IMasterChefV3(PANCAKE_MASTER_CHEF_V3).balanceOf(address(protector)), 1);
        assertEq(IMasterChefV3(PANCAKE_MASTER_CHEF_V3).tokenOfOwnerByIndex(address(protector), 0), tokenId);

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, _getActiveContractFlags());
        assertGt(
            _getNetProtocolBalance(tokens, amounts, isDebt, WETH_INDEX) + _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX), 0
        );
    }

    function test_PerformMultipleActions_PancakeUnstake() external {
        uint256 amountWeth = 0.0001 ether;
        uint256 amountUsdc = 10 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(PANCAKE_POOL_INDEX, abi.encode(uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _pancakeMint(
            PANCAKE_POOL_INDEX, WETH, USDC, PANCAKE_FEE, PANCAKE_TICK_LOWER, PANCAKE_TICK_UPPER, amountWeth, amountUsdc
        );
        uint256 donation = _measurePancakeMintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(PANCAKE_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        ProtocolAction[] memory stakeActions = new ProtocolAction[](1);
        stakeActions[0] = _pancakeStake(PANCAKE_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(stakeActions, new bytes(0));

        ProtocolAction[] memory unstakeActions = new ProtocolAction[](1);
        unstakeActions[0] = _pancakeUnstake(PANCAKE_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(unstakeActions, new bytes(0));

        assertEq(INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).ownerOf(tokenId), address(protector));
        assertEq(IMasterChefV3(PANCAKE_MASTER_CHEF_V3).balanceOf(address(protector)), 0);
    }

    function test_PerformMultipleActions_PancakeCollectCake() external {
        uint256 amountWeth = 0.0001 ether;
        uint256 amountUsdc = 10 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(PANCAKE_POOL_INDEX, abi.encode(uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _pancakeMint(
            PANCAKE_POOL_INDEX, WETH, USDC, PANCAKE_FEE, PANCAKE_TICK_LOWER, PANCAKE_TICK_UPPER, amountWeth, amountUsdc
        );
        uint256 donation = _measurePancakeMintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(PANCAKE_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        ProtocolAction[] memory stakeActions = new ProtocolAction[](1);
        stakeActions[0] = _pancakeStake(PANCAKE_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(stakeActions, new bytes(0));

        vm.warp(block.timestamp + 10 minutes);
        uint256 cakeBefore = IERC20Extended(CAKE).balanceOf(address(protector));

        ProtocolAction[] memory harvestActions = new ProtocolAction[](1);
        harvestActions[0] = _pancakeCollectCake(PANCAKE_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(harvestActions, new bytes(0));

        assertGe(IERC20Extended(CAKE).balanceOf(address(protector)), cakeBefore);
    }

    function test_PerformMultipleActions_PancakeCollectRewards() external {
        uint256 amountWeth = 0.0001 ether;
        uint256 amountUsdc = 10 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(PANCAKE_POOL_INDEX, abi.encode(uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _pancakeMint(
            PANCAKE_POOL_INDEX, WETH, USDC, PANCAKE_FEE, PANCAKE_TICK_LOWER, PANCAKE_TICK_UPPER, amountWeth, amountUsdc
        );
        uint256 donation = _measurePancakeMintDonation(mintActions[0]);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(PANCAKE_POOL_INDEX, abi.encode(tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        ProtocolAction[] memory stakeActions = new ProtocolAction[](1);
        stakeActions[0] = _pancakeStake(PANCAKE_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(stakeActions, new bytes(0));

        vm.warp(block.timestamp + 10 minutes);
        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));

        ProtocolAction[] memory collectActions = new ProtocolAction[](1);
        collectActions[0] = _pancakeCollect(PANCAKE_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(collectActions, new bytes(0));

        assertGe(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore);
        assertGe(IERC20Extended(USDC).balanceOf(address(protector)), usdcBefore);
        assertEq(INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).ownerOf(tokenId), PANCAKE_MASTER_CHEF_V3);
    }

    function _measurePancakeMintDonation(ProtocolAction memory action) internal returns (uint256 donation) {
        uint256 snapshot = vm.snapshotState();

        int256 mtBefore = protector.getMainTokenTotalBalance();
        vm.startPrank(address(protector));
        for (uint256 i; i < action.approved_tokens.length; i++) {
            action.approved_tokens[i].approve(PANCAKE_NONFUNGIBLE_POSITION_MANAGER, action.approved_amounts[i]);
        }
        (bool ok, ) = PANCAKE_NONFUNGIBLE_POSITION_MANAGER.call(action.data);
        vm.stopPrank();
        require(ok, "pancake donation probe failed");
        int256 mtAfter = protector.getMainTokenTotalBalance();

        vm.revertToState(snapshot);
        donation = uint256(mtBefore - mtAfter);
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(WETH);
        config.tokens = new TokenConfig[](3);
        config.tokens[CAKE_INDEX] = _buildTokenConfig(CAKE, CAKE_FEED, true);
        config.tokens[WETH_INDEX] = _buildTokenConfig(WETH, WETH_FEED, true);
        config.tokens[USDC_INDEX] = _buildTokenConfig(USDC, USDC_FEED, true);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.native_wrapper = IERC20Extended(WETH);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(USDC);
    }

    function _buildTokenConfig(address token, address priceFeed, bool isUsdDenominated)
        internal
        view
        returns (TokenConfig memory)
    {
        return TokenConfig({
            token: IERC20Extended(token),
            token_decimals: IERC20Extended(token).decimals(),
            price_feed: IChainlinkAggregator(priceFeed),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(priceFeed).decimals(),
            is_usd_denominated: isUsdDenominated,
            is_synthetic: false
        });
    }

    // --- Pancake actions ---

    function _pancakeMint(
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

    function _pancakeIncreaseLiquidity(uint8 slotIndex, uint256 tokenId, uint256 amount0, uint256 amount1)
        internal
        view
        returns (ProtocolAction memory)
    {
        (,, address token0, address token1,,,,,,,,) =
            INonfungiblePositionManager(PANCAKE_NONFUNGIBLE_POSITION_MANAGER).positions(tokenId);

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

    function _pancakeDecreaseLiquidity(uint8 slotIndex, uint256 tokenId, uint128 liquidity)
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

    function _pancakeCollect(uint8 slotIndex, uint256 tokenId) internal view returns (ProtocolAction memory) {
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

    function _pancakeBurn(uint8 slotIndex, uint256 tokenId) internal pure returns (ProtocolAction memory) {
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

    function _pancakeStake(uint8 slotIndex, uint256 tokenId) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                INonfungiblePositionManager.safeTransferFrom.selector, address(protector), PANCAKE_MASTER_CHEF_V3, tokenId
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _pancakeUnstake(uint8 slotIndex, uint256 tokenId) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IMasterChefV3.withdraw.selector, tokenId, address(protector)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _pancakeCollectCake(uint8 slotIndex, uint256 tokenId) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(IMasterChefV3.harvest.selector, tokenId, address(protector)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
