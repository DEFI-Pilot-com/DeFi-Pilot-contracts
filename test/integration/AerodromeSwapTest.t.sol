// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Vm} from "forge-std/Vm.sol";
import {Config, ProtectorV2, ProtocolAction} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {ProdReader1} from "../../src/protocolReaders/ProdReader1.sol";
import {ProtectorTestBase} from "../helpers/ProtectorTestBase.sol";

contract AerodromeSwapTest is ProtectorTestBase {
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;

    address internal PERMIT2 = ProtocolAddressesConfig.getBaseMainnetConfig().permit2;
    address internal AERODROME_UNIVERSAL_ROUTER =
        ProtocolAddressesConfig.getBaseMainnetConfig().aerodromeUniversalRouter;
    address internal AERODROME_ROUTER_PERMIT2 =
        ProtocolAddressesConfig.getBaseMainnetConfig().aerodromeUniversalRouterPermit2;

    address internal constant AERODROME_GEN_I_WETH_USDC_POOL = 0xAaD23a67F2AC693ABBe543489aeB3F24F561D517;
    address internal constant AERODROME_GEN_II_WETH_USDC_POOL = 0xc758d81B9b81A6FCDAd075bD471874A2c46B54e0;
    address internal constant AERODROME_GEN_III_WETH_USDC_POOL = 0x3FE04A59Ebd38cF06080a6F60a98D124eb59392A;
    address internal constant AERODROME_AMM_WETH_USDC_POOL = 0xcDAC0d6c6C59727a65F871236188350531885C43;
    bytes32 internal constant CL_POOL_SWAP_TOPIC =
        keccak256("Swap(address,address,int256,int256,uint160,uint128,int24)");
    bytes32 internal constant AMM_POOL_SWAP_TOPIC = keccak256("Swap(address,address,uint256,uint256,uint256,uint256)");

    uint8 internal constant AERODROME_SWAP_INDEX = 9;
    uint8 internal constant AERODROME_PERMIT_INDEX = 10;

    uint24 internal constant AERODROME_CL_TICK_SPACING = 50;
    uint24 internal constant AERODROME_GENERATION_I_FLAG = 0x100000;
    uint24 internal constant AERODROME_GENERATION_II_FLAG = 0;
    uint24 internal constant AERODROME_GENERATION_III_FLAG = 0x080000;

    bool internal constant PAYER_IS_USER = true;
    bool internal constant IS_UNISWAP_POOL = false;

    ProdReader1 internal reader;

    /// Gen I WETH/USDC pool (0xAaD2...D517) has had little liquidity on the live chain since at least 06.11.2026:
    /// liquidity() 7.6e10 at block 54000000 (06.11.2026), 1.26e9 at 56000000, 4.98e11 at 57400000 (a 0.01 WETH swap still
    /// fails E_56 there), 1.26e9 from 57400844. Block 52918000 (21.10.2026 23:29 UTC) has liquidity 4.04e15.
    uint256 internal constant GEN_I_LIQUID_BLOCK = 52918000;

    function setUp() external {
        _forkAndDeploy(0);
    }

    /// @param forkBlock Base fork block, 0 = the latest block.
    function _forkAndDeploy(uint256 forkBlock) internal {
        if (forkBlock == 0) {
            vm.createSelectFork(vm.envString("ALCHEMY_BASE_URL"));
        } else {
            vm.createSelectFork(vm.envString("ALCHEMY_BASE_URL"), forkBlock);
        }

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
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            AERODROME_UNIVERSAL_ROUTER,
            AERODROME_ROUTER_PERMIT2,
            address(0)
        );

        protector = new ProtectorV2(_buildConfigWithReader());
    }

    function test_PerformMultipleActions_AerodromeUniversalRouterGenerationISwap() external {
        _forkAndDeploy(GEN_I_LIQUID_BLOCK);
        uint256 amountIn = 0.01 ether;
        deal(WETH, address(protector), amountIn);

        ProtocolAction[] memory activateActions = new ProtocolAction[](2);
        activateActions[0] = _activateContract(AERODROME_SWAP_INDEX, hex"00");
        activateActions[1] = _activateContract(AERODROME_PERMIT_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _aerodromePermit2Approve(WETH, AERODROME_UNIVERSAL_ROUTER, amountIn);
        actions[1] = _aerodromeClSwap(WETH, AERODROME_CL_TICK_SPACING, AERODROME_GENERATION_I_FLAG, USDC, amountIn);
        vm.recordLogs();
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore - amountIn);
        assertGt(IERC20Extended(USDC).balanceOf(address(protector)), usdcBefore);
        assertEq(IERC20Extended(WETH).allowance(address(protector), AERODROME_ROUTER_PERMIT2), 0);

        Vm.Log[] memory entries = vm.getRecordedLogs();
        bool tradedGenerationI;
        for (uint256 i; i < entries.length; i++) {
            if (
                entries[i].emitter == AERODROME_GEN_I_WETH_USDC_POOL && entries[i].topics.length != 0
                    && entries[i].topics[0] == CL_POOL_SWAP_TOPIC
            ) tradedGenerationI = true;
        }
        assertTrue(tradedGenerationI);
    }

    function test_PerformMultipleActions_AerodromeUniversalRouterGenerationIISwap() external {
        uint256 amountIn = 0.01 ether;
        deal(WETH, address(protector), amountIn);

        ProtocolAction[] memory activateActions = new ProtocolAction[](2);
        activateActions[0] = _activateContract(AERODROME_SWAP_INDEX, hex"00");
        activateActions[1] = _activateContract(AERODROME_PERMIT_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _aerodromePermit2Approve(WETH, AERODROME_UNIVERSAL_ROUTER, amountIn);
        actions[1] = _aerodromeClSwap(WETH, AERODROME_CL_TICK_SPACING, AERODROME_GENERATION_II_FLAG, USDC, amountIn);
        vm.recordLogs();
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore - amountIn);
        assertGt(IERC20Extended(USDC).balanceOf(address(protector)), usdcBefore);
        assertEq(IERC20Extended(WETH).allowance(address(protector), AERODROME_ROUTER_PERMIT2), 0);

        Vm.Log[] memory entries = vm.getRecordedLogs();
        bool tradedGenerationII;
        for (uint256 i; i < entries.length; i++) {
            if (
                entries[i].emitter == AERODROME_GEN_II_WETH_USDC_POOL && entries[i].topics.length != 0
                    && entries[i].topics[0] == CL_POOL_SWAP_TOPIC
            ) tradedGenerationII = true;
        }
        assertTrue(tradedGenerationII);
    }

    function test_PerformMultipleActions_AerodromeUniversalRouterGenerationIIISwap() external {
        uint256 amountIn = 0.01 ether;
        deal(WETH, address(protector), amountIn);

        ProtocolAction[] memory activateActions = new ProtocolAction[](2);
        activateActions[0] = _activateContract(AERODROME_SWAP_INDEX, hex"00");
        activateActions[1] = _activateContract(AERODROME_PERMIT_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _aerodromePermit2Approve(WETH, AERODROME_UNIVERSAL_ROUTER, amountIn);
        actions[1] = _aerodromeClSwap(WETH, AERODROME_CL_TICK_SPACING, AERODROME_GENERATION_III_FLAG, USDC, amountIn);
        vm.recordLogs();
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore - amountIn);
        assertGt(IERC20Extended(USDC).balanceOf(address(protector)), usdcBefore);
        assertEq(IERC20Extended(WETH).allowance(address(protector), AERODROME_ROUTER_PERMIT2), 0);

        Vm.Log[] memory entries = vm.getRecordedLogs();
        bool tradedGenerationIII;
        for (uint256 i; i < entries.length; i++) {
            if (
                entries[i].emitter == AERODROME_GEN_III_WETH_USDC_POOL && entries[i].topics.length != 0
                    && entries[i].topics[0] == CL_POOL_SWAP_TOPIC
            ) tradedGenerationIII = true;
        }
        assertTrue(tradedGenerationIII);
    }

    function test_PerformMultipleActions_AerodromeUniversalRouterAmmSwap() external {
        uint256 amountIn = 0.01 ether;
        deal(WETH, address(protector), amountIn);

        ProtocolAction[] memory activateActions = new ProtocolAction[](2);
        activateActions[0] = _activateContract(AERODROME_SWAP_INDEX, hex"00");
        activateActions[1] = _activateContract(AERODROME_PERMIT_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));

        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _aerodromePermit2Approve(WETH, AERODROME_UNIVERSAL_ROUTER, amountIn);
        actions[1] = _aerodromeAmmSwap(WETH, false, USDC, amountIn);
        vm.recordLogs();
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore - amountIn);
        assertGt(IERC20Extended(USDC).balanceOf(address(protector)), usdcBefore);
        assertEq(IERC20Extended(WETH).allowance(address(protector), AERODROME_ROUTER_PERMIT2), 0);

        Vm.Log[] memory entries = vm.getRecordedLogs();
        bool tradedAmmPool;
        for (uint256 i; i < entries.length; i++) {
            if (
                entries[i].emitter == AERODROME_AMM_WETH_USDC_POOL && entries[i].topics.length != 0
                    && entries[i].topics[0] == AMM_POOL_SWAP_TOPIC
            ) tradedAmmPool = true;
        }
        assertTrue(tradedAmmPool);
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getBaseMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
    }

    // --- Aerodrome actions ---

    function _aerodromePermit2Approve(address token, address spender, uint256 amount)
        internal
        view
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: AERODROME_PERMIT_INDEX,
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

    function _aerodromeClSwap(address tokenIn, uint24 tickSpacing, uint24 factoryFlag, address tokenOut, uint256 amountIn)
        internal
        view
        returns (ProtocolAction memory)
    {
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = abi.encode(
            address(protector),
            amountIn,
            uint256(0),
            abi.encodePacked(tokenIn, tickSpacing | factoryFlag, tokenOut),
            PAYER_IS_USER,
            IS_UNISWAP_POOL
        );

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(tokenIn);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amountIn;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: AERODROME_SWAP_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "execute(bytes,bytes[],uint256)", hex"00", inputs, block.timestamp + 30 minutes
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _aerodromeAmmSwap(address tokenIn, bool stable, address tokenOut, uint256 amountIn)
        internal
        view
        returns (ProtocolAction memory)
    {
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = abi.encode(
            address(protector),
            amountIn,
            uint256(0),
            abi.encodePacked(tokenIn, stable, tokenOut),
            PAYER_IS_USER,
            IS_UNISWAP_POOL
        );

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(tokenIn);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amountIn;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: AERODROME_SWAP_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "execute(bytes,bytes[],uint256)", hex"08", inputs, block.timestamp + 30 minutes
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
