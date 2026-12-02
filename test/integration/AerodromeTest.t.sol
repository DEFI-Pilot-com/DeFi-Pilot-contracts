// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ProdReader1} from "../../src/protocolReaders/ProdReader1.sol";
import {INonfungiblePositionManager} from "../../src/interfaces/aerodrome/INonfungiblePositionManager.sol";
import {ICLGauge} from "../../src/interfaces/aerodrome/ICLGuage.sol";
import {ICLFactory} from "../../src/interfaces/aerodrome/core/interfaces/ICLFactory.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {ProtectorTestBase} from "../helpers/ProtectorTestBase.sol";

contract AerodromeTest is ProtectorTestBase {
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address internal constant AERO = 0x940181a94A35A4569E4529A3CDfB74e38FD98631;

    address internal PERMIT2 = ProtocolAddressesConfig.getBaseMainnetConfig().permit2;
    address internal AERODROME_NFPM = ProtocolAddressesConfig.getBaseMainnetConfig().aerodromeNonfungiblePositionManager;
    address internal AERODROME_CL_FACTORY = ProtocolAddressesConfig.getBaseMainnetConfig().aerodromeClFactory;
    address internal AERODROME_NFPM_V2 =
        ProtocolAddressesConfig.getBaseMainnetConfig().aerodromeNonfungiblePositionManagerV2;
    address internal AERODROME_CL_FACTORY_V2 = ProtocolAddressesConfig.getBaseMainnetConfig().aerodromeClFactoryV2;
    address internal AERODROME_NFPM_V3 =
        ProtocolAddressesConfig.getBaseMainnetConfig().aerodromeNonfungiblePositionManagerV3;
    address internal AERODROME_CL_FACTORY_V3 = ProtocolAddressesConfig.getBaseMainnetConfig().aerodromeClFactoryV3;

    address internal constant AERODROME_WETH_USDC_GAUGE = 0xF33a96b5932D9E9B9A0eDA447AbD8C9d48d2e0c8;
    address internal constant AERODROME_V2_WETH_USDC_POOL = 0xc758d81B9b81A6FCDAd075bD471874A2c46B54e0;
    address internal constant AERODROME_V3_WETH_USDC_POOL = 0x3FE04A59Ebd38cF06080a6F60a98D124eb59392A;

    address internal constant WETH_FEED = 0x71041dddad3595F9CEd3DcCFBe3D1F4b0a16Bb70;
    address internal constant USDC_FEED = 0x7e860098F58bBFC8648a4311b374B1D669a2bc6B;
    address internal constant AERO_FEED = 0x4EC5970fC728C5f65ba413992CD5fF6FD70fcfF0;

    uint8 internal constant WETH_INDEX = 0;
    uint8 internal constant USDC_INDEX = 1;
    uint8 internal constant AERO_INDEX = 2;
    uint8 internal constant AERODROME_POOL_INDEX = 173;

    uint8 internal constant AERODROME_GENERATION_I = 0;
    uint8 internal constant AERODROME_GENERATION_II = 1;
    uint8 internal constant AERODROME_GENERATION_III = 2;

    int24 internal constant AERODROME_TICK_SPACING = 100;
    int24 internal constant AERODROME_TICK_SPACING_50 = 50;
    int24 internal constant AERODROME_TICK_LOWER = -198100;
    int24 internal constant AERODROME_TICK_UPPER = -191100;

    ProdReader1 internal reader;

    function setUp() external {
        // Pinned: on 21.10.2026 (Base block 52918274) the Voter killed the WETH/USDC CL100 gauge (GaugeKilled),
        // and CLGauge.deposit reverts "GK" since. Block 52918000 (21.10.2026 23:29 UTC) is before that:
        // Voter.isAlive(gauge) = true; WETH/USDC/AERO feeds are fresh for the 1-day heartbeat.
        vm.createSelectFork(vm.envString("ALCHEMY_BASE_URL"), 52918000);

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
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            AERODROME_NFPM,
            AERODROME_CL_FACTORY,
            AERODROME_NFPM_V2,
            AERODROME_CL_FACTORY_V2,
            AERODROME_NFPM_V3,
            AERODROME_CL_FACTORY_V3,
            address(0),
            address(0),
            address(0)
        );

        protector = new ProtectorV2(_buildConfigWithReader());
    }

    function test_PerformMultipleActions_AerodromeMint() external {
        uint256 amountWeth = 0.0001 ether;
        uint256 amountUsdc = 10 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_I, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _aerodromeMint(
            AERODROME_POOL_INDEX, WETH, USDC, AERODROME_TICK_SPACING, AERODROME_TICK_LOWER, AERODROME_TICK_UPPER, amountWeth, amountUsdc
        );
        uint256 donation = _measureAerodromeMintDonation(mintActions[0], AERODROME_NFPM);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(AERODROME_NFPM).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(AERODROME_NFPM).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_I, tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        bytes memory stored = protector.reader_data(protector.getProtocolReader(READER_INDEX), AERODROME_POOL_INDEX);
        assertEq(stored.length, 64);
        (, uint256 storedTokenId) = abi.decode(stored, (uint8, uint256));
        assertEq(storedTokenId, tokenId);

        (,, address token0, address token1,,, int24 tickUpper, uint128 liquidity,,,,) =
            INonfungiblePositionManager(AERODROME_NFPM).positions(tokenId);
        assertEq(token0, WETH);
        assertEq(token1, USDC);
        assertEq(tickUpper, AERODROME_TICK_UPPER);
        assertGt(liquidity, 0);
        assertEq(IERC20Extended(WETH).allowance(address(protector), AERODROME_NFPM), 0);
        assertEq(IERC20Extended(USDC).allowance(address(protector), AERODROME_NFPM), 0);

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, _getActiveContractFlags());
        assertGt(
            _getNetProtocolBalance(tokens, amounts, isDebt, WETH_INDEX) + _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX), 0
        );
    }

    function test_PerformMultipleActions_AerodromeMintGenerationII() external {
        uint256 amountWeth = 0.0001 ether;
        uint256 amountUsdc = 10 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_II, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _aerodromeMint(
            AERODROME_POOL_INDEX, WETH, USDC, AERODROME_TICK_SPACING_50, AERODROME_TICK_LOWER, AERODROME_TICK_UPPER, amountWeth, amountUsdc
        );
        uint256 donation = _measureAerodromeMintDonation(mintActions[0], AERODROME_NFPM_V2);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(AERODROME_NFPM_V2).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(AERODROME_NFPM_V2).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_II, tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        assertEq(
            ICLFactory(AERODROME_CL_FACTORY_V2).getPool(WETH, USDC, AERODROME_TICK_SPACING_50), AERODROME_V2_WETH_USDC_POOL
        );
        assertEq(INonfungiblePositionManager(AERODROME_NFPM).balanceOf(address(protector)), 0);

        (,, address token0, address token1, int24 tickSpacing,, int24 tickUpper, uint128 liquidity,,,,) =
            INonfungiblePositionManager(AERODROME_NFPM_V2).positions(tokenId);
        assertEq(token0, WETH);
        assertEq(token1, USDC);
        assertEq(tickSpacing, AERODROME_TICK_SPACING_50);
        assertEq(tickUpper, AERODROME_TICK_UPPER);
        assertGt(liquidity, 0);
        assertEq(IERC20Extended(WETH).allowance(address(protector), AERODROME_NFPM_V2), 0);
        assertEq(IERC20Extended(USDC).allowance(address(protector), AERODROME_NFPM_V2), 0);

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, _getActiveContractFlags());
        assertGt(
            _getNetProtocolBalance(tokens, amounts, isDebt, WETH_INDEX) + _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX), 0
        );
    }

    function test_PerformMultipleActions_AerodromeMintGenerationIII() external {
        uint256 amountWeth = 0.0001 ether;
        uint256 amountUsdc = 10 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_III, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _aerodromeMint(
            AERODROME_POOL_INDEX, WETH, USDC, AERODROME_TICK_SPACING_50, AERODROME_TICK_LOWER, AERODROME_TICK_UPPER, amountWeth, amountUsdc
        );
        uint256 donation = _measureAerodromeMintDonation(mintActions[0], AERODROME_NFPM_V3);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(AERODROME_NFPM_V3).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(AERODROME_NFPM_V3).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_III, tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        assertEq(
            ICLFactory(AERODROME_CL_FACTORY_V3).getPool(WETH, USDC, AERODROME_TICK_SPACING_50), AERODROME_V3_WETH_USDC_POOL
        );
        assertEq(INonfungiblePositionManager(AERODROME_NFPM).balanceOf(address(protector)), 0);

        (,, address token0, address token1, int24 tickSpacing,, int24 tickUpper, uint128 liquidity,,,,) =
            INonfungiblePositionManager(AERODROME_NFPM_V3).positions(tokenId);
        assertEq(token0, WETH);
        assertEq(token1, USDC);
        assertEq(tickSpacing, AERODROME_TICK_SPACING_50);
        assertEq(tickUpper, AERODROME_TICK_UPPER);
        assertGt(liquidity, 0);
        assertEq(IERC20Extended(WETH).allowance(address(protector), AERODROME_NFPM_V3), 0);
        assertEq(IERC20Extended(USDC).allowance(address(protector), AERODROME_NFPM_V3), 0);

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, _getActiveContractFlags());
        assertGt(
            _getNetProtocolBalance(tokens, amounts, isDebt, WETH_INDEX) + _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX), 0
        );
    }

    function test_PerformMultipleActions_AerodromeIncreaseLiquidity() external {
        uint256 amountWeth = 0.0001 ether;
        uint256 amountUsdc = 10 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_I, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _aerodromeMint(
            AERODROME_POOL_INDEX, WETH, USDC, AERODROME_TICK_SPACING, AERODROME_TICK_LOWER, AERODROME_TICK_UPPER, amountWeth, amountUsdc
        );
        uint256 donation = _measureAerodromeMintDonation(mintActions[0], AERODROME_NFPM);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(AERODROME_NFPM).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(AERODROME_NFPM).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_I, tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);
        (,,,,,,, uint128 liquidityBefore,,,,) = INonfungiblePositionManager(AERODROME_NFPM).positions(tokenId);

        ProtocolAction[] memory increaseActions = new ProtocolAction[](1);
        increaseActions[0] =
            _aerodromeIncreaseLiquidity(AERODROME_POOL_INDEX, AERODROME_NFPM, tokenId, amountWeth, amountUsdc);
        vm.prank(PILOT);
        protector.performMultipleActions(increaseActions, new bytes(0));

        (,,,,,,, uint128 liquidityAfter,,,,) = INonfungiblePositionManager(AERODROME_NFPM).positions(tokenId);
        assertGt(liquidityAfter, liquidityBefore);
        assertEq(IERC20Extended(WETH).allowance(address(protector), AERODROME_NFPM), 0);
        assertEq(IERC20Extended(USDC).allowance(address(protector), AERODROME_NFPM), 0);
    }

    function test_PerformMultipleActions_AerodromeDecreaseLiquidity() external {
        uint256 amountWeth = 0.0001 ether;
        uint256 amountUsdc = 10 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_I, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _aerodromeMint(
            AERODROME_POOL_INDEX, WETH, USDC, AERODROME_TICK_SPACING, AERODROME_TICK_LOWER, AERODROME_TICK_UPPER, amountWeth, amountUsdc
        );
        uint256 donation = _measureAerodromeMintDonation(mintActions[0], AERODROME_NFPM);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(AERODROME_NFPM).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(AERODROME_NFPM).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_I, tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        (,,,,,,, uint128 liquidityBefore,,,,) = INonfungiblePositionManager(AERODROME_NFPM).positions(tokenId);

        ProtocolAction[] memory decreaseActions = new ProtocolAction[](1);
        decreaseActions[0] = _aerodromeDecreaseLiquidity(AERODROME_POOL_INDEX, tokenId, liquidityBefore);
        vm.prank(PILOT);
        protector.performMultipleActions(decreaseActions, new bytes(0));

        (,,,,,,, uint128 liquidityAfter,,, uint128 owed0, uint128 owed1) =
            INonfungiblePositionManager(AERODROME_NFPM).positions(tokenId);
        assertEq(liquidityAfter, 0);
        assertGt(uint256(owed0) + uint256(owed1), 0);
    }

    function test_PerformMultipleActions_AerodromeCollect() external {
        uint256 amountWeth = 0.0001 ether;
        uint256 amountUsdc = 10 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_I, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _aerodromeMint(
            AERODROME_POOL_INDEX, WETH, USDC, AERODROME_TICK_SPACING, AERODROME_TICK_LOWER, AERODROME_TICK_UPPER, amountWeth, amountUsdc
        );
        uint256 donation = _measureAerodromeMintDonation(mintActions[0], AERODROME_NFPM);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(AERODROME_NFPM).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(AERODROME_NFPM).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_I, tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        (,,,,,,, uint128 liquidityMinted,,,,) = INonfungiblePositionManager(AERODROME_NFPM).positions(tokenId);
        ProtocolAction[] memory decreaseActions = new ProtocolAction[](1);
        decreaseActions[0] = _aerodromeDecreaseLiquidity(AERODROME_POOL_INDEX, tokenId, liquidityMinted);
        vm.prank(PILOT);
        protector.performMultipleActions(decreaseActions, new bytes(0));

        (,,,,,,,,,, uint128 owed0Before, uint128 owed1Before) =
            INonfungiblePositionManager(AERODROME_NFPM).positions(tokenId);
        assertGt(uint256(owed0Before) + uint256(owed1Before), 0);
        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));

        ProtocolAction[] memory collectActions = new ProtocolAction[](1);
        collectActions[0] = _aerodromeCollect(AERODROME_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(collectActions, new bytes(0));

        (,,,,,,,,,, uint128 owed0After, uint128 owed1After) =
            INonfungiblePositionManager(AERODROME_NFPM).positions(tokenId);
        assertEq(owed0After, 0);
        assertEq(owed1After, 0);
        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore + owed0Before);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), usdcBefore + owed1Before);
    }

    function test_PerformMultipleActions_AerodromeBurn() external {
        uint256 amountWeth = 0.0001 ether;
        uint256 amountUsdc = 10 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_I, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _aerodromeMint(
            AERODROME_POOL_INDEX, WETH, USDC, AERODROME_TICK_SPACING, AERODROME_TICK_LOWER, AERODROME_TICK_UPPER, amountWeth, amountUsdc
        );
        uint256 donation = _measureAerodromeMintDonation(mintActions[0], AERODROME_NFPM);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(AERODROME_NFPM).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(AERODROME_NFPM).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_I, tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        uint256 nftBalanceBefore = INonfungiblePositionManager(AERODROME_NFPM).balanceOf(address(protector));
        (,,,,,,, uint128 liquidityMinted,,,,) = INonfungiblePositionManager(AERODROME_NFPM).positions(tokenId);

        ProtocolAction[] memory decreaseActions = new ProtocolAction[](1);
        decreaseActions[0] = _aerodromeDecreaseLiquidity(AERODROME_POOL_INDEX, tokenId, liquidityMinted);
        vm.prank(PILOT);
        protector.performMultipleActions(decreaseActions, new bytes(0));

        ProtocolAction[] memory collectActions = new ProtocolAction[](1);
        collectActions[0] = _aerodromeCollect(AERODROME_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(collectActions, new bytes(0));

        (,,,,,,, uint128 liquidityCleared,,, uint128 owed0Cleared, uint128 owed1Cleared) =
            INonfungiblePositionManager(AERODROME_NFPM).positions(tokenId);
        assertEq(liquidityCleared, 0);
        assertEq(owed0Cleared, 0);
        assertEq(owed1Cleared, 0);

        ProtocolAction[] memory burnActions = new ProtocolAction[](1);
        burnActions[0] = _aerodromeBurn(AERODROME_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(burnActions, new bytes(0));

        assertEq(INonfungiblePositionManager(AERODROME_NFPM).balanceOf(address(protector)), nftBalanceBefore - 1);
        (bool ownerCallOk,) =
            AERODROME_NFPM.staticcall(abi.encodeWithSelector(IERC721.ownerOf.selector, tokenId));
        assertFalse(ownerCallOk);

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, _getActiveContractFlags());
        assertEq(_getNetProtocolBalance(tokens, amounts, isDebt, WETH_INDEX), 0);
        assertEq(_getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX), 0);
    }

    function test_PerformMultipleActions_AerodromeApprove() external {
        uint256 amountWeth = 0.0001 ether;
        uint256 amountUsdc = 10 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_I, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _aerodromeMint(
            AERODROME_POOL_INDEX, WETH, USDC, AERODROME_TICK_SPACING, AERODROME_TICK_LOWER, AERODROME_TICK_UPPER, amountWeth, amountUsdc
        );
        uint256 donation = _measureAerodromeMintDonation(mintActions[0], AERODROME_NFPM);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(AERODROME_NFPM).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(AERODROME_NFPM).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_I, tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        ProtocolAction[] memory approveActions = new ProtocolAction[](1);
        approveActions[0] = _aerodromeApprove(AERODROME_POOL_INDEX, AERODROME_WETH_USDC_GAUGE, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(approveActions, new bytes(0));

        assertEq(INonfungiblePositionManager(AERODROME_NFPM).getApproved(tokenId), AERODROME_WETH_USDC_GAUGE);
        assertEq(INonfungiblePositionManager(AERODROME_NFPM).ownerOf(tokenId), address(protector));
    }

    function test_PerformMultipleActions_AerodromeStakeDeposit() external {
        uint256 amountWeth = 0.0001 ether;
        uint256 amountUsdc = 10 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_I, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _aerodromeMint(
            AERODROME_POOL_INDEX, WETH, USDC, AERODROME_TICK_SPACING, AERODROME_TICK_LOWER, AERODROME_TICK_UPPER, amountWeth, amountUsdc
        );
        uint256 donation = _measureAerodromeMintDonation(mintActions[0], AERODROME_NFPM);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(AERODROME_NFPM).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(AERODROME_NFPM).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_I, tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        ProtocolAction[] memory approveActions = new ProtocolAction[](1);
        approveActions[0] = _aerodromeApprove(AERODROME_POOL_INDEX, AERODROME_WETH_USDC_GAUGE, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(approveActions, new bytes(0));

        ProtocolAction[] memory depositActions = new ProtocolAction[](1);
        depositActions[0] = _aerodromeStakeDeposit(AERODROME_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(depositActions, new bytes(0));

        assertEq(ICLGauge(AERODROME_WETH_USDC_GAUGE).stakedLength(address(protector)), 1);
        assertEq(ICLGauge(AERODROME_WETH_USDC_GAUGE).stakedByIndex(address(protector), 0), tokenId);
        assertEq(INonfungiblePositionManager(AERODROME_NFPM).ownerOf(tokenId), AERODROME_WETH_USDC_GAUGE);

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, _getActiveContractFlags());
        assertGt(
            _getNetProtocolBalance(tokens, amounts, isDebt, WETH_INDEX) + _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX), 0
        );
    }

    function test_PerformMultipleActions_AerodromeStakeWithdraw() external {
        uint256 amountWeth = 0.0001 ether;
        uint256 amountUsdc = 10 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_I, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _aerodromeMint(
            AERODROME_POOL_INDEX, WETH, USDC, AERODROME_TICK_SPACING, AERODROME_TICK_LOWER, AERODROME_TICK_UPPER, amountWeth, amountUsdc
        );
        uint256 donation = _measureAerodromeMintDonation(mintActions[0], AERODROME_NFPM);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(AERODROME_NFPM).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(AERODROME_NFPM).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_I, tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        ProtocolAction[] memory approveActions = new ProtocolAction[](1);
        approveActions[0] = _aerodromeApprove(AERODROME_POOL_INDEX, AERODROME_WETH_USDC_GAUGE, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(approveActions, new bytes(0));

        ProtocolAction[] memory depositActions = new ProtocolAction[](1);
        depositActions[0] = _aerodromeStakeDeposit(AERODROME_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(depositActions, new bytes(0));

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _aerodromeStakeWithdraw(AERODROME_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));

        assertEq(ICLGauge(AERODROME_WETH_USDC_GAUGE).stakedLength(address(protector)), 0);
        assertEq(INonfungiblePositionManager(AERODROME_NFPM).ownerOf(tokenId), address(protector));
    }

    function test_PerformMultipleActions_AerodromeStakeGetReward() external {
        uint256 amountWeth = 0.0001 ether;
        uint256 amountUsdc = 10 * 1e6;
        deal(WETH, address(protector), amountWeth);
        deal(USDC, address(protector), amountUsdc);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_I, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory mintActions = new ProtocolAction[](1);
        mintActions[0] = _aerodromeMint(
            AERODROME_POOL_INDEX, WETH, USDC, AERODROME_TICK_SPACING, AERODROME_TICK_LOWER, AERODROME_TICK_UPPER, amountWeth, amountUsdc
        );
        uint256 donation = _measureAerodromeMintDonation(mintActions[0], AERODROME_NFPM);
        mintActions[0].donation_mt_amount = donation;
        deal(WETH, PILOT, IERC20Extended(WETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(mintActions, new bytes(0));

        uint256 tokenId = INonfungiblePositionManager(AERODROME_NFPM).tokenOfOwnerByIndex(
            address(protector), INonfungiblePositionManager(AERODROME_NFPM).balanceOf(address(protector)) - 1
        );
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(AERODROME_POOL_INDEX, abi.encode(AERODROME_GENERATION_I, tokenId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        ProtocolAction[] memory approveActions = new ProtocolAction[](1);
        approveActions[0] = _aerodromeApprove(AERODROME_POOL_INDEX, AERODROME_WETH_USDC_GAUGE, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(approveActions, new bytes(0));

        ProtocolAction[] memory depositActions = new ProtocolAction[](1);
        depositActions[0] = _aerodromeStakeDeposit(AERODROME_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(depositActions, new bytes(0));

        vm.warp(block.timestamp + 10 minutes);
        uint256 aeroBefore = IERC20Extended(AERO).balanceOf(address(protector));

        ProtocolAction[] memory rewardActions = new ProtocolAction[](1);
        rewardActions[0] = _aerodromeStakeGetReward(AERODROME_POOL_INDEX, tokenId);
        vm.prank(PILOT);
        protector.performMultipleActions(rewardActions, new bytes(0));

        assertGe(IERC20Extended(AERO).balanceOf(address(protector)), aeroBefore);
    }

    function _measureAerodromeMintDonation(ProtocolAction memory action, address positionManager)
        internal
        returns (uint256 donation)
    {
        uint256 snapshot = vm.snapshotState();

        int256 mtBefore = protector.getMainTokenTotalBalance();
        vm.startPrank(address(protector));
        for (uint256 i; i < action.approved_tokens.length; i++) {
            action.approved_tokens[i].approve(positionManager, action.approved_amounts[i]);
        }
        (bool ok, ) = positionManager.call(action.data);
        vm.stopPrank();
        require(ok, "aerodrome donation probe failed");
        int256 mtAfter = protector.getMainTokenTotalBalance();

        vm.revertToState(snapshot);
        donation = uint256(mtBefore - mtAfter);
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getBaseMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(WETH);
        config.tokens = new TokenConfig[](3);
        config.tokens[WETH_INDEX] = _buildTokenConfig(WETH, WETH_FEED, true);
        config.tokens[USDC_INDEX] = _buildTokenConfig(USDC, USDC_FEED, true);
        config.tokens[AERO_INDEX] = _buildTokenConfig(AERO, AERO_FEED, true);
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

    // --- Aerodrome actions ---

    function _aerodromeMint(
        uint8 slotIndex,
        address token0,
        address token1,
        int24 tickSpacing,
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
                    tickSpacing: tickSpacing,
                    tickLower: tickLower,
                    tickUpper: tickUpper,
                    amount0Desired: amount0,
                    amount1Desired: amount1,
                    amount0Min: 0,
                    amount1Min: 0,
                    recipient: address(protector),
                    deadline: block.timestamp + 30 minutes,
                    sqrtPriceX96: 0
                })
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _aerodromeIncreaseLiquidity(
        uint8 slotIndex,
        address positionManager,
        uint256 tokenId,
        uint256 amount0,
        uint256 amount1
    ) internal view returns (ProtocolAction memory) {
        (,, address token0, address token1,,,,,,,,) = INonfungiblePositionManager(positionManager).positions(tokenId);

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

    function _aerodromeDecreaseLiquidity(uint8 slotIndex, uint256 tokenId, uint128 liquidity)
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

    function _aerodromeCollect(uint8 slotIndex, uint256 tokenId) internal view returns (ProtocolAction memory) {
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

    function _aerodromeBurn(uint8 slotIndex, uint256 tokenId) internal pure returns (ProtocolAction memory) {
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

    function _aerodromeApprove(uint8 slotIndex, address spender, uint256 tokenId)
        internal
        pure
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(INonfungiblePositionManager.approve.selector, spender, tokenId),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _aerodromeStakeDeposit(uint8 slotIndex, uint256 tokenId) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(ICLGauge.deposit.selector, tokenId),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _aerodromeStakeWithdraw(uint8 slotIndex, uint256 tokenId) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(ICLGauge.withdraw.selector, tokenId),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _aerodromeStakeGetReward(uint8 slotIndex, uint256 tokenId) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(ICLGauge.getReward.selector, tokenId),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
