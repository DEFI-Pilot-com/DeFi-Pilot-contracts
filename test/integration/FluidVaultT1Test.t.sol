// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {
    IFluidLiquidityResolver,
    UserPosition,
    VaultEntireData
} from "../../src/interfaces/fluid/IFluidLiquidityResolver.sol";
import {ProdReader2} from "../../src/protocolReaders/ProdReader2.sol";
import {ProtectorTestBase} from "../helpers/ProtectorTestBase.sol";

contract FluidVaultT1Test is ProtectorTestBase {
    address internal constant WST_ETH = 0x5979D7b546E38E414F7E9822514be443A4800529;
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant WE_ETH = 0x35751007a407ca6FEFfE80b3cB397736D2cf4dbe;
    address internal constant USDT = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;
    address internal constant USDE = 0x5d3a1Ff2b6BAb83b63cd9AD0787074081a52ef34;

    address internal constant WST_ETH_FEED = 0xb523AE262D20A936BC152e6023996e46FDC2A95D;
    address internal constant WETH_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant USDC_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant WE_ETH_FEED = 0xE141425bc1594b8039De6390db1cDaf4397EA22b;
    address internal constant USDT_FEED = 0x3f3f5dF88dC9F13eac63DF89EC16ef6e7E25DdE7;
    address internal constant USDE_FEED = 0x88AC7Bca36567525A866138F03a6F6844868E0Bc;

    address internal FLUID_LENDING_RESOLVER = ProtocolAddressesConfig.getArbitrumMainnetConfig().fluidLendingResolver;
    address internal FLUID_VAULT_RESOLVER = ProtocolAddressesConfig.getArbitrumMainnetConfig().fluidVaultResolver;
    address internal constant FLUID_T1_WSTETH_USDC_VAULT = 0xA0F83Fc5885cEBc0420ce7C7b139Adc80c4F4D91;
    address internal constant FLUID_T1_ETH_USDC_VAULT = 0xeAbBfca72F8a8bf14C4ac59e69ECB2eB69F0811C;
    address internal constant FLUID_T1_WSTETH_ETH_VAULT = 0x1c2bB46f36561bc4F05A94BD50916496aa501078;

    IFluidLiquidityResolver internal FLUID_RESOLVER = IFluidLiquidityResolver(FLUID_VAULT_RESOLVER);

    uint8 internal constant WE_ETH_INDEX = 0;
    uint8 internal constant WST_ETH_INDEX = 1;
    uint8 internal constant USDE_INDEX = 2;
    uint8 internal constant WETH_INDEX = 3;
    uint8 internal constant USDC_INDEX = 4;
    uint8 internal constant USDT_INDEX = 5;

    uint8 internal constant T1_WSTETH_USDC_INDEX = 185;
    uint8 internal constant T1_ETH_USDC_INDEX = 186;
    uint8 internal constant T1_WSTETH_ETH_INDEX = 187;

    ProdReader2 internal reader;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"));

        reader = new ProdReader2(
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
            FLUID_LENDING_RESOLVER,
            FLUID_VAULT_RESOLVER,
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

    function test_PerformMultipleActions_FluidT1Supply() external {
        uint256 supplyAmount = 0.1 ether;
        deal(WST_ETH, address(protector), supplyAmount);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(T1_WSTETH_USDC_INDEX, abi.encode(FLUID_T1_WSTETH_USDC_VAULT, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory openActions = new ProtocolAction[](1);
        openActions[0] = _fluidSupply(T1_WSTETH_USDC_INDEX, 0, WST_ETH, supplyAmount);
        uint256 donation = _measureFluidDonation(FLUID_T1_WSTETH_USDC_VAULT, openActions[0]);
        openActions[0].donation_mt_amount = donation;
        deal(WST_ETH, PILOT, IERC20Extended(WST_ETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WST_ETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(openActions, new bytes(0));

        uint256 nftId = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(T1_WSTETH_USDC_INDEX, abi.encode(FLUID_T1_WSTETH_USDC_VAULT, nftId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        (UserPosition memory position,) = FLUID_RESOLVER.positionByNftId(nftId);
        assertGt(position.supply, 0, "supply not recorded");
        assertGt(_getNetReaderBalance(WST_ETH_INDEX), 0, "reader wstETH supply missing");
        assertEq(IERC20Extended(WST_ETH).allowance(address(protector), FLUID_T1_WSTETH_USDC_VAULT), 0);
    }

    function test_PerformMultipleActions_FluidT1Borrow() external {
        uint256 supplyAmount = 0.1 ether;
        uint256 borrowAmount = 50 * 1e6;
        deal(WST_ETH, address(protector), supplyAmount);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(T1_WSTETH_USDC_INDEX, abi.encode(FLUID_T1_WSTETH_USDC_VAULT, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory openActions = new ProtocolAction[](1);
        openActions[0] = _fluidSupply(T1_WSTETH_USDC_INDEX, 0, WST_ETH, supplyAmount);
        uint256 donation = _measureFluidDonation(FLUID_T1_WSTETH_USDC_VAULT, openActions[0]);
        openActions[0].donation_mt_amount = donation;
        deal(WST_ETH, PILOT, IERC20Extended(WST_ETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WST_ETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(openActions, new bytes(0));

        uint256 nftId = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(T1_WSTETH_USDC_INDEX, abi.encode(FLUID_T1_WSTETH_USDC_VAULT, nftId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        ProtocolAction[] memory borrowActions = new ProtocolAction[](1);
        borrowActions[0] = _fluidBorrow(T1_WSTETH_USDC_INDEX, nftId, borrowAmount);
        vm.prank(PILOT);
        protector.performMultipleActions(borrowActions, new bytes(0));

        (UserPosition memory position,) = FLUID_RESOLVER.positionByNftId(nftId);
        assertGt(position.borrow, 0, "borrow not recorded");
        assertLt(_getNetReaderBalance(USDC_INDEX), 0, "reader USDC debt missing");
        assertGt(IERC20Extended(USDC).balanceOf(address(protector)), 0, "USDC not received");
    }

    function test_PerformMultipleActions_FluidT1Repay() external {
        uint256 supplyAmount = 0.1 ether;
        uint256 borrowAmount = 50 * 1e6;
        uint256 repayAmount = borrowAmount / 2;
        deal(WST_ETH, address(protector), supplyAmount);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(T1_WSTETH_USDC_INDEX, abi.encode(FLUID_T1_WSTETH_USDC_VAULT, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory openActions = new ProtocolAction[](1);
        openActions[0] = _fluidSupply(T1_WSTETH_USDC_INDEX, 0, WST_ETH, supplyAmount);
        uint256 donation = _measureFluidDonation(FLUID_T1_WSTETH_USDC_VAULT, openActions[0]);
        openActions[0].donation_mt_amount = donation;
        deal(WST_ETH, PILOT, IERC20Extended(WST_ETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WST_ETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(openActions, new bytes(0));

        uint256 nftId = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(T1_WSTETH_USDC_INDEX, abi.encode(FLUID_T1_WSTETH_USDC_VAULT, nftId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        ProtocolAction[] memory borrowActions = new ProtocolAction[](1);
        borrowActions[0] = _fluidBorrow(T1_WSTETH_USDC_INDEX, nftId, borrowAmount);
        vm.prank(PILOT);
        protector.performMultipleActions(borrowActions, new bytes(0));

        ProtocolAction[] memory repayActions = new ProtocolAction[](1);
        repayActions[0] = _fluidRepay(T1_WSTETH_USDC_INDEX, nftId, USDC, repayAmount);
        vm.prank(PILOT);
        protector.performMultipleActions(repayActions, new bytes(0));

        (UserPosition memory position,) = FLUID_RESOLVER.positionByNftId(nftId);
        assertGt(position.borrow, 0, "borrow fully repaid");
        assertLt(_getNetReaderBalance(USDC_INDEX), 0, "reader USDC debt missing");
        assertEq(IERC20Extended(USDC).allowance(address(protector), FLUID_T1_WSTETH_USDC_VAULT), 0);
    }

    function test_PerformMultipleActions_FluidT1RepayMax() external {
        uint256 supplyAmount = 0.1 ether;
        uint256 borrowAmount = 50 * 1e6;
        deal(WST_ETH, address(protector), supplyAmount);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(T1_WSTETH_USDC_INDEX, abi.encode(FLUID_T1_WSTETH_USDC_VAULT, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory openActions = new ProtocolAction[](1);
        openActions[0] = _fluidSupply(T1_WSTETH_USDC_INDEX, 0, WST_ETH, supplyAmount);
        uint256 donation = _measureFluidDonation(FLUID_T1_WSTETH_USDC_VAULT, openActions[0]);
        openActions[0].donation_mt_amount = donation;
        deal(WST_ETH, PILOT, IERC20Extended(WST_ETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WST_ETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(openActions, new bytes(0));

        uint256 nftId = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(T1_WSTETH_USDC_INDEX, abi.encode(FLUID_T1_WSTETH_USDC_VAULT, nftId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        ProtocolAction[] memory borrowActions = new ProtocolAction[](1);
        borrowActions[0] = _fluidBorrow(T1_WSTETH_USDC_INDEX, nftId, borrowAmount);
        vm.prank(PILOT);
        protector.performMultipleActions(borrowActions, new bytes(0));

        deal(USDC, address(protector), borrowAmount * 2);

        ProtocolAction[] memory repayActions = new ProtocolAction[](1);
        repayActions[0] = _fluidRepay(T1_WSTETH_USDC_INDEX, nftId, USDC, type(uint256).max);
        vm.prank(PILOT);
        protector.performMultipleActions(repayActions, new bytes(0));

        (UserPosition memory position,) = FLUID_RESOLVER.positionByNftId(nftId);
        assertEq(position.borrow, 0, "borrow not fully repaid");
        assertEq(_getNetReaderBalance(USDC_INDEX), 0, "reader USDC debt not cleared");
        assertEq(IERC20Extended(USDC).allowance(address(protector), FLUID_T1_WSTETH_USDC_VAULT), 0);
    }

    function test_PerformMultipleActions_FluidT1Withdraw() external {
        uint256 supplyAmount = 0.1 ether;
        deal(WST_ETH, address(protector), supplyAmount);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(T1_WSTETH_USDC_INDEX, abi.encode(FLUID_T1_WSTETH_USDC_VAULT, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory openActions = new ProtocolAction[](1);
        openActions[0] = _fluidSupply(T1_WSTETH_USDC_INDEX, 0, WST_ETH, supplyAmount);
        uint256 donation = _measureFluidDonation(FLUID_T1_WSTETH_USDC_VAULT, openActions[0]);
        openActions[0].donation_mt_amount = donation;
        deal(WST_ETH, PILOT, IERC20Extended(WST_ETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WST_ETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(openActions, new bytes(0));

        uint256 nftId = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(T1_WSTETH_USDC_INDEX, abi.encode(FLUID_T1_WSTETH_USDC_VAULT, nftId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        uint256 wstEthBefore = IERC20Extended(WST_ETH).balanceOf(address(protector));

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _fluidWithdraw(T1_WSTETH_USDC_INDEX, nftId, supplyAmount / 2);
        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));

        (UserPosition memory position,) = FLUID_RESOLVER.positionByNftId(nftId);
        assertGt(position.supply, 0, "supply fully withdrawn");
        assertGt(IERC20Extended(WST_ETH).balanceOf(address(protector)), wstEthBefore, "wstETH not received");
    }

    function test_PerformMultipleActions_FluidT1WithdrawMax() external {
        uint256 supplyAmount = 0.1 ether;
        deal(WST_ETH, address(protector), supplyAmount);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(T1_WSTETH_USDC_INDEX, abi.encode(FLUID_T1_WSTETH_USDC_VAULT, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory openActions = new ProtocolAction[](1);
        openActions[0] = _fluidSupply(T1_WSTETH_USDC_INDEX, 0, WST_ETH, supplyAmount);
        uint256 donation = _measureFluidDonation(FLUID_T1_WSTETH_USDC_VAULT, openActions[0]);
        openActions[0].donation_mt_amount = donation;
        deal(WST_ETH, PILOT, IERC20Extended(WST_ETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WST_ETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(openActions, new bytes(0));

        uint256 nftId = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(T1_WSTETH_USDC_INDEX, abi.encode(FLUID_T1_WSTETH_USDC_VAULT, nftId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        uint256 wstEthBefore = IERC20Extended(WST_ETH).balanceOf(address(protector));

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _fluidWithdraw(T1_WSTETH_USDC_INDEX, nftId, type(uint256).max);
        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));

        (UserPosition memory position,) = FLUID_RESOLVER.positionByNftId(nftId);
        assertEq(position.supply, 0, "supply not fully withdrawn");
        assertGt(IERC20Extended(WST_ETH).balanceOf(address(protector)), wstEthBefore, "wstETH not received");
        assertEq(_getNetReaderBalance(WST_ETH_INDEX), 0, "reader wstETH supply not cleared");
    }

    function test_PerformMultipleActions_FluidT1NativeSupply() external {
        uint256 supplyAmount = 0.1 ether;
        deal(address(protector), supplyAmount);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(T1_ETH_USDC_INDEX, abi.encode(FLUID_T1_ETH_USDC_VAULT, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory openActions = new ProtocolAction[](1);
        openActions[0] = _fluidSupplyNative(T1_ETH_USDC_INDEX, 0, supplyAmount);
        uint256 donation = _measureFluidDonation(FLUID_T1_ETH_USDC_VAULT, openActions[0]);
        openActions[0].donation_mt_amount = donation;
        deal(WST_ETH, PILOT, IERC20Extended(WST_ETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WST_ETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(openActions, new bytes(0));

        uint256 nftId = _findFluidNftId(FLUID_T1_ETH_USDC_VAULT);
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(T1_ETH_USDC_INDEX, abi.encode(FLUID_T1_ETH_USDC_VAULT, nftId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        bytes memory stored = protector.reader_data(protector.getProtocolReader(READER_INDEX), T1_ETH_USDC_INDEX);
        (, uint256 boundNftId) = abi.decode(stored, (address, uint256));
        assertEq(boundNftId, nftId, "slot not bound to the opened position");

        (UserPosition memory position,) = FLUID_RESOLVER.positionByNftId(nftId);
        assertGt(position.supply, 0, "supply not recorded");
        assertGt(_getNetReaderBalance(WETH_INDEX), 0, "reader WETH supply missing");
    }

    function test_PerformMultipleActions_FluidT1NativeBorrow() external {
        uint256 supplyAmount = 0.1 ether;
        uint256 borrowAmount = 0.05 ether;
        deal(WST_ETH, address(protector), supplyAmount);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(T1_WSTETH_ETH_INDEX, abi.encode(FLUID_T1_WSTETH_ETH_VAULT, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory openActions = new ProtocolAction[](1);
        openActions[0] = _fluidSupply(T1_WSTETH_ETH_INDEX, 0, WST_ETH, supplyAmount);
        uint256 donation = _measureFluidDonation(FLUID_T1_WSTETH_ETH_VAULT, openActions[0]);
        openActions[0].donation_mt_amount = donation;
        deal(WST_ETH, PILOT, IERC20Extended(WST_ETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WST_ETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(openActions, new bytes(0));

        uint256 nftId = _findFluidNftId(FLUID_T1_WSTETH_ETH_VAULT);
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(T1_WSTETH_ETH_INDEX, abi.encode(FLUID_T1_WSTETH_ETH_VAULT, nftId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        ProtocolAction[] memory borrowActions = new ProtocolAction[](1);
        borrowActions[0] = _fluidBorrow(T1_WSTETH_ETH_INDEX, nftId, borrowAmount);
        vm.prank(PILOT);
        protector.performMultipleActions(borrowActions, new bytes(0));

        (UserPosition memory position,) = FLUID_RESOLVER.positionByNftId(nftId);
        assertGt(position.borrow, 0, "borrow not recorded");
        assertLt(_getNetReaderBalance(WETH_INDEX), 0, "reader WETH debt missing");
        assertGt(address(protector).balance, 0, "native not received");
    }

    function test_PerformMultipleActions_FluidT1NativeRepay() external {
        uint256 supplyAmount = 0.1 ether;
        uint256 borrowAmount = 0.01 ether;
        deal(WST_ETH, address(protector), supplyAmount);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(T1_WSTETH_ETH_INDEX, abi.encode(FLUID_T1_WSTETH_ETH_VAULT, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory openActions = new ProtocolAction[](1);
        openActions[0] = _fluidSupply(T1_WSTETH_ETH_INDEX, 0, WST_ETH, supplyAmount);
        uint256 donation = _measureFluidDonation(FLUID_T1_WSTETH_ETH_VAULT, openActions[0]);
        openActions[0].donation_mt_amount = donation;
        deal(WST_ETH, PILOT, IERC20Extended(WST_ETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WST_ETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(openActions, new bytes(0));

        uint256 nftId = _findFluidNftId(FLUID_T1_WSTETH_ETH_VAULT);
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(T1_WSTETH_ETH_INDEX, abi.encode(FLUID_T1_WSTETH_ETH_VAULT, nftId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        ProtocolAction[] memory borrowActions = new ProtocolAction[](1);
        borrowActions[0] = _fluidBorrow(T1_WSTETH_ETH_INDEX, nftId, borrowAmount);
        vm.prank(PILOT);
        protector.performMultipleActions(borrowActions, new bytes(0));

        ProtocolAction[] memory repayActions = new ProtocolAction[](1);
        repayActions[0] = _fluidRepayNative(T1_WSTETH_ETH_INDEX, nftId, borrowAmount / 2);
        vm.prank(PILOT);
        protector.performMultipleActions(repayActions, new bytes(0));

        (UserPosition memory position,) = FLUID_RESOLVER.positionByNftId(nftId);
        assertGt(position.borrow, 0, "borrow fully repaid");
        assertLt(_getNetReaderBalance(WETH_INDEX), 0, "reader WETH debt missing");
    }

    function test_PerformMultipleActions_FluidT1NativeRepayMax() external {
        uint256 supplyAmount = 0.1 ether;
        uint256 borrowAmount = 0.02 ether;
        deal(WST_ETH, address(protector), supplyAmount);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(T1_WSTETH_ETH_INDEX, abi.encode(FLUID_T1_WSTETH_ETH_VAULT, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory openActions = new ProtocolAction[](1);
        openActions[0] = _fluidSupply(T1_WSTETH_ETH_INDEX, 0, WST_ETH, supplyAmount);
        uint256 donation = _measureFluidDonation(FLUID_T1_WSTETH_ETH_VAULT, openActions[0]);
        openActions[0].donation_mt_amount = donation;
        deal(WST_ETH, PILOT, IERC20Extended(WST_ETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WST_ETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(openActions, new bytes(0));

        uint256 nftId = _findFluidNftId(FLUID_T1_WSTETH_ETH_VAULT);
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(T1_WSTETH_ETH_INDEX, abi.encode(FLUID_T1_WSTETH_ETH_VAULT, nftId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        ProtocolAction[] memory borrowActions = new ProtocolAction[](1);
        borrowActions[0] = _fluidBorrow(T1_WSTETH_ETH_INDEX, nftId, borrowAmount);
        vm.prank(PILOT);
        protector.performMultipleActions(borrowActions, new bytes(0));

        uint256 repayValue = borrowAmount + 0.001 ether;
        deal(address(protector), address(protector).balance + repayValue);

        ProtocolAction[] memory repayActions = new ProtocolAction[](1);
        repayActions[0] = _fluidRepayNative(T1_WSTETH_ETH_INDEX, nftId, type(uint256).max);
        repayActions[0].native_value = repayValue;
        vm.prank(PILOT);
        protector.performMultipleActions(repayActions, new bytes(0));

        (UserPosition memory position,) = FLUID_RESOLVER.positionByNftId(nftId);
        assertEq(position.borrow, 0, "borrow not fully repaid");
        assertEq(_getNetReaderBalance(WETH_INDEX), 0, "reader WETH debt not cleared");
    }

    function test_PerformMultipleActions_FluidT1NativeWithdraw() external {
        uint256 supplyAmount = 0.1 ether;
        deal(address(protector), supplyAmount);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(T1_ETH_USDC_INDEX, abi.encode(FLUID_T1_ETH_USDC_VAULT, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory openActions = new ProtocolAction[](1);
        openActions[0] = _fluidSupplyNative(T1_ETH_USDC_INDEX, 0, supplyAmount);
        uint256 donation = _measureFluidDonation(FLUID_T1_ETH_USDC_VAULT, openActions[0]);
        openActions[0].donation_mt_amount = donation;
        deal(WST_ETH, PILOT, IERC20Extended(WST_ETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WST_ETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(openActions, new bytes(0));

        uint256 nftId = _findFluidNftId(FLUID_T1_ETH_USDC_VAULT);
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(T1_ETH_USDC_INDEX, abi.encode(FLUID_T1_ETH_USDC_VAULT, nftId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        uint256 ethBefore = address(protector).balance;

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _fluidWithdraw(T1_ETH_USDC_INDEX, nftId, supplyAmount / 2);
        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));

        (UserPosition memory position,) = FLUID_RESOLVER.positionByNftId(nftId);
        assertGt(position.supply, 0, "supply fully withdrawn");
        assertGt(address(protector).balance, ethBefore, "native not received");
    }

    function test_PerformMultipleActions_FluidT1NativeWithdrawMax() external {
        uint256 supplyAmount = 0.1 ether;
        deal(address(protector), supplyAmount);

        ProtocolAction[] memory activateActions = new ProtocolAction[](1);
        activateActions[0] = _activateContract(T1_ETH_USDC_INDEX, abi.encode(FLUID_T1_ETH_USDC_VAULT, uint256(0)));
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        ProtocolAction[] memory openActions = new ProtocolAction[](1);
        openActions[0] = _fluidSupplyNative(T1_ETH_USDC_INDEX, 0, supplyAmount);
        uint256 donation = _measureFluidDonation(FLUID_T1_ETH_USDC_VAULT, openActions[0]);
        openActions[0].donation_mt_amount = donation;
        deal(WST_ETH, PILOT, IERC20Extended(WST_ETH).balanceOf(PILOT) + donation);
        vm.prank(PILOT);
        IERC20Extended(WST_ETH).approve(address(protector), donation);
        vm.prank(PILOT);
        protector.performMultipleActions(openActions, new bytes(0));

        uint256 nftId = _findFluidNftId(FLUID_T1_ETH_USDC_VAULT);
        ProtocolAction[] memory bindActions = new ProtocolAction[](1);
        bindActions[0] = _activateContract(T1_ETH_USDC_INDEX, abi.encode(FLUID_T1_ETH_USDC_VAULT, nftId));
        vm.prank(PILOT);
        protector.performMultipleActions(bindActions, new bytes(0));

        uint256 ethBefore = address(protector).balance;

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _fluidWithdraw(T1_ETH_USDC_INDEX, nftId, type(uint256).max);
        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));

        (UserPosition memory position,) = FLUID_RESOLVER.positionByNftId(nftId);
        assertEq(position.supply, 0, "supply not fully withdrawn");
        assertGt(address(protector).balance, ethBefore, "native not received");
        assertEq(_getNetReaderBalance(WETH_INDEX), 0, "reader WETH supply not cleared");
    }

    function _measureFluidDonation(address vault, ProtocolAction memory action) internal returns (uint256 donation) {
        uint256 snapshot = vm.snapshotState();

        int256 mtBefore = protector.getMainTokenTotalBalance();
        vm.startPrank(address(protector));
        for (uint256 i; i < action.approved_tokens.length; i++) {
            action.approved_tokens[i].approve(vault, action.approved_amounts[i]);
        }
        (bool ok, ) = vault.call{value: action.native_value}(action.data);
        vm.stopPrank();
        require(ok, "fluid t1 donation probe failed");
        int256 mtAfter = protector.getMainTokenTotalBalance();

        vm.revertToState(snapshot);
        require(mtAfter < mtBefore, "fluid t1 open moved no value out");
        donation = uint256(mtBefore - mtAfter);
    }

    function _findFluidNftId(address vault) internal view returns (uint256) {
        uint256[] memory nftIds = FLUID_RESOLVER.positionsNftIdOfUser(address(protector));
        for (uint256 i; i < nftIds.length; i++) {
            (UserPosition memory position, VaultEntireData memory vaultData) = FLUID_RESOLVER.positionByNftId(nftIds[i]);
            if (vaultData.vault == vault && (position.supply > 0 || position.borrow > 0)) return nftIds[i];
        }
        revert("no fluid position");
    }

    function _getNetReaderBalance(uint8 tokenIndex) internal view returns (int256) {
        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        return _getNetProtocolBalance(tokens, amounts, isDebt, tokenIndex);
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.action_lock_seconds = 1;
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(WST_ETH);
        config.action_balance_rounding_limit = 1e17;
        config.action_balance_delta_limit = 2e16;

        config.tokens = new TokenConfig[](6);
        config.tokens[WST_ETH_INDEX] = TokenConfig({
            token: IERC20Extended(WST_ETH),
            token_decimals: IERC20Extended(WST_ETH).decimals(),
            price_feed: IChainlinkAggregator(WST_ETH_FEED),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(WST_ETH_FEED).decimals(),
            is_usd_denominated: false,
            is_synthetic: false
        });
        config.tokens[WETH_INDEX] = TokenConfig({
            token: IERC20Extended(WETH),
            token_decimals: IERC20Extended(WETH).decimals(),
            price_feed: IChainlinkAggregator(WETH_FEED),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(WETH_FEED).decimals(),
            is_usd_denominated: true,
            is_synthetic: false
        });
        config.tokens[USDC_INDEX] = TokenConfig({
            token: IERC20Extended(USDC),
            token_decimals: IERC20Extended(USDC).decimals(),
            price_feed: IChainlinkAggregator(USDC_FEED),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(USDC_FEED).decimals(),
            is_usd_denominated: true,
            is_synthetic: false
        });
        config.tokens[WE_ETH_INDEX] = TokenConfig({
            token: IERC20Extended(WE_ETH),
            token_decimals: IERC20Extended(WE_ETH).decimals(),
            price_feed: IChainlinkAggregator(WE_ETH_FEED),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(WE_ETH_FEED).decimals(),
            is_usd_denominated: false,
            is_synthetic: false
        });
        config.tokens[USDT_INDEX] = TokenConfig({
            token: IERC20Extended(USDT),
            token_decimals: IERC20Extended(USDT).decimals(),
            price_feed: IChainlinkAggregator(USDT_FEED),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(USDT_FEED).decimals(),
            is_usd_denominated: true,
            is_synthetic: false
        });
        config.tokens[USDE_INDEX] = TokenConfig({
            token: IERC20Extended(USDE),
            token_decimals: IERC20Extended(USDE).decimals(),
            price_feed: IChainlinkAggregator(USDE_FEED),
            heartbeat_minutes: 1 days / 60,
            feed_decimals: IChainlinkAggregator(USDE_FEED).decimals(),
            is_usd_denominated: true,
            is_synthetic: false
        });

        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[READER_INDEX] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[READER_INDEX] = bytes32(type(uint256).max);
        config.native_wrapper = IERC20Extended(WETH);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(USDC);
    }

    // --- Fluid T1 actions ---

    function _fluidSupply(uint8 slotIndex, uint256 nftId, address token, uint256 amount)
        internal
        view
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(token);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "operate(uint256,int256,int256,address)", nftId, int256(amount), int256(0), address(protector)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _fluidSupplyNative(uint8 slotIndex, uint256 nftId, uint256 amount)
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
            native_value: amount,
            data: abi.encodeWithSignature(
                "operate(uint256,int256,int256,address)", nftId, int256(amount), int256(0), address(protector)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _fluidWithdraw(uint8 slotIndex, uint256 nftId, uint256 amount)
        internal
        view
        returns (ProtocolAction memory)
    {
        int256 newCol = amount == type(uint256).max ? type(int256).min : -int256(amount);

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "operate(uint256,int256,int256,address)", nftId, newCol, int256(0), address(protector)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _fluidBorrow(uint8 slotIndex, uint256 nftId, uint256 amount)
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
            data: abi.encodeWithSignature(
                "operate(uint256,int256,int256,address)", nftId, int256(0), int256(amount), address(protector)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _fluidRepay(uint8 slotIndex, uint256 nftId, address token, uint256 amount)
        internal
        view
        returns (ProtocolAction memory)
    {
        int256 newDebt = amount == type(uint256).max ? type(int256).min : -int256(amount);

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(token);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "operate(uint256,int256,int256,address)", nftId, int256(0), newDebt, address(protector)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _fluidRepayNative(uint8 slotIndex, uint256 nftId, uint256 amount)
        internal
        view
        returns (ProtocolAction memory)
    {
        int256 newDebt = amount == type(uint256).max ? type(int256).min : -int256(amount);

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slotIndex,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: amount,
            data: abi.encodeWithSignature(
                "operate(uint256,int256,int256,address)", nftId, int256(0), newDebt, address(protector)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
