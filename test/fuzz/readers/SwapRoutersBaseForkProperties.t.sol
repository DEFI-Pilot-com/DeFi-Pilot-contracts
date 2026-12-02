// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtectorExtension, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IMorphoBase} from "../../../src/interfaces/morpho/IMorphoMarket.sol";
import {IGenericSwapFacetV3} from "../../../src/interfaces/lifi/IGenericSwapFacetV3.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

/// forge-config: default.fuzz.runs = 10
contract SwapRoutersBaseForkProperties is ProtectorTestBase {
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;

    address internal PANCAKE_UNIVERSAL_ROUTER = ProtocolAddressesConfig.getBaseMainnetConfig().pancakeUniversalRouter;
    address internal PANCAKE_PERMIT2 = ProtocolAddressesConfig.getBaseMainnetConfig().pancakePermit2;
    address internal AERODROME_UNIVERSAL_ROUTER =
        ProtocolAddressesConfig.getBaseMainnetConfig().aerodromeUniversalRouter;
    address internal AERODROME_ROUTER_PERMIT2 =
        ProtocolAddressesConfig.getBaseMainnetConfig().aerodromeUniversalRouterPermit2;
    address internal LIFI_DIAMOND = ProtocolAddressesConfig.getBaseMainnetConfig().lifiDiamond;
    address internal MERKL_DISTRIBUTOR = ProtocolAddressesConfig.getBaseMainnetConfig().merklDistributor;
    address internal MORPHO_BLUE = ProtocolAddressesConfig.getBaseMainnetConfig().morphoMarket;

    address internal constant ONEINCH_ROUTER = 0x111111125421cA6dc452d289314280a0f8842A65;
    address internal constant UNISWAP_V2_WETH_USDC_PAIR = 0x88A43bbDF9D098eEC7bCEda4e2494615dfD9bB9C;

    uint256 internal constant MERKL_TREE_ROOT_SLOT = 101;
    uint256 internal constant MERKL_LAST_TREE_ROOT_SLOT = 103;

    uint8 internal constant WETH_INDEX = 0;
    uint8 internal constant USDC_INDEX = 1;
    uint8 internal constant NATIVE_UNWRAP_INDEX = 3;
    uint8 internal constant MERKL_DISTRIBUTOR_INDEX = 5;
    uint8 internal constant MORPHO_FLASH_LOAN_INDEX = 6;
    uint8 internal constant PANCAKE_SWAP_INDEX = 7;
    uint8 internal constant PANCAKE_PERMIT_INDEX = 8;
    uint8 internal constant AERODROME_SWAP_INDEX = 9;
    uint8 internal constant AERODROME_PERMIT_INDEX = 10;
    uint8 internal constant LIFI_INDEX = 11;

    uint24 internal constant PANCAKE_V3_FEE = 500;

    ProdReader1 internal reader;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_BASE_URL"));

        reader = new ProdReader1(
            address(0),
            address(0),
            address(0),
            address(0),
            WETH,
            address(0),
            address(0),
            MERKL_DISTRIBUTOR,
            MORPHO_BLUE,
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            PANCAKE_UNIVERSAL_ROUTER,
            PANCAKE_PERMIT2,
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            AERODROME_UNIVERSAL_ROUTER,
            AERODROME_ROUTER_PERMIT2,
            LIFI_DIAMOND
        );

        protector = new ProtectorV2(_buildConfigWithReader());
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState(new bytes(0));

        address holder = makeAddr("holder");
        deal(WETH, holder, 20 ether);
        vm.prank(holder);
        IERC20Extended(WETH).approve(address(protector), 20 ether);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(20 ether, holder, new bytes(0));
        deal(USDC, address(protector), 50_000e6);

        ProtocolAction[] memory activateActions = new ProtocolAction[](8);
        activateActions[0] = _activateContract(NATIVE_UNWRAP_INDEX, hex"00");
        activateActions[1] = _activateContract(MERKL_DISTRIBUTOR_INDEX, hex"00");
        activateActions[2] = _activateContract(MORPHO_FLASH_LOAN_INDEX, hex"00");
        activateActions[3] = _activateContract(PANCAKE_SWAP_INDEX, hex"00");
        activateActions[4] = _activateContract(PANCAKE_PERMIT_INDEX, hex"00");
        activateActions[5] = _activateContract(AERODROME_SWAP_INDEX, hex"00");
        activateActions[6] = _activateContract(AERODROME_PERMIT_INDEX, hex"00");
        activateActions[7] = _activateContract(LIFI_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));
    }

    function testFuzz_PerformMultipleActions_PancakeSwapToProtectorStaysWithinDeltaLimit(uint256 amount, bool sellWeth)
        external
    {
        address tokenIn = sellWeth ? WETH : USDC;
        address tokenOut = sellWeth ? USDC : WETH;
        uint256 amountIn = sellWeth ? bound(amount, 1e15, 0.2 ether) : bound(amount, 1e6, 500e6);

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _pancakePermit2Approve(tokenIn, PANCAKE_UNIVERSAL_ROUTER, amountIn);
        actions[1] = _pancakeV3Swap(tokenIn, PANCAKE_V3_FEE, tokenOut, amountIn, address(protector));

        int256 navBefore = protector.getMainTokenTotalBalance();
        uint256 swapValue = protector.getMainTokenValue(sellWeth ? WETH_INDEX : USDC_INDEX, amountIn);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertLe(
            navBefore - protector.getMainTokenTotalBalance(),
            int256(swapValue * protector.ACTION_BALANCE_DELTA_LIMIT() / 1e18),
            "swap lost more than the action delta limit"
        );
        assertEq(IERC20Extended(tokenIn).allowance(address(protector), PANCAKE_PERMIT2), 0, "allowance left to Permit2");
        assertEq(
            IERC20Extended(tokenIn).allowance(address(protector), PANCAKE_UNIVERSAL_ROUTER),
            0,
            "allowance left to the router"
        );
    }

    function testFuzz_PerformMultipleActions_PancakeSwapToOutsiderReverts(uint256 amount, address recipient) external {
        vm.assume(recipient != address(protector));
        uint256 amountIn = bound(amount, 1e15, 0.2 ether);

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _pancakePermit2Approve(WETH, PANCAKE_UNIVERSAL_ROUTER, amountIn);
        actions[1] = _pancakeV3Swap(WETH, PANCAKE_V3_FEE, USDC, amountIn, recipient);

        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_41"));
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore, "WETH left the Protector");
    }

    function testFuzz_PerformMultipleActions_AerodromeSwapToProtectorStaysWithinDeltaLimit(
        uint256 amount,
        bool sellWeth
    ) external {
        address tokenIn = sellWeth ? WETH : USDC;
        address tokenOut = sellWeth ? USDC : WETH;
        uint256 amountIn = sellWeth ? bound(amount, 1e15, 0.2 ether) : bound(amount, 1e6, 500e6);

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _aerodromePermit2Approve(tokenIn, AERODROME_UNIVERSAL_ROUTER, amountIn);
        actions[1] = _aerodromeAmmSwap(tokenIn, false, tokenOut, amountIn, address(protector));

        int256 navBefore = protector.getMainTokenTotalBalance();
        uint256 swapValue = protector.getMainTokenValue(sellWeth ? WETH_INDEX : USDC_INDEX, amountIn);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertLe(
            navBefore - protector.getMainTokenTotalBalance(),
            int256(swapValue * protector.ACTION_BALANCE_DELTA_LIMIT() / 1e18),
            "swap lost more than the action delta limit"
        );
        assertEq(
            IERC20Extended(tokenIn).allowance(address(protector), AERODROME_ROUTER_PERMIT2),
            0,
            "allowance left to Permit2"
        );
        assertEq(
            IERC20Extended(tokenIn).allowance(address(protector), AERODROME_UNIVERSAL_ROUTER),
            0,
            "allowance left to the router"
        );
    }

    function testFuzz_PerformMultipleActions_AerodromeSwapToOutsiderReverts(uint256 amount, address recipient)
        external
    {
        vm.assume(recipient != address(protector));
        uint256 amountIn = bound(amount, 1e15, 0.2 ether);

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _aerodromePermit2Approve(WETH, AERODROME_UNIVERSAL_ROUTER, amountIn);
        actions[1] = _aerodromeAmmSwap(WETH, false, USDC, amountIn, recipient);

        uint256 wethBefore = IERC20Extended(WETH).balanceOf(address(protector));
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_41"));
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), wethBefore, "WETH left the Protector");
    }

    function testFuzz_PerformMultipleActions_LiFiSwapToProtectorStaysWithinDeltaLimit(uint256 amount, bool sellWeth)
        external
    {
        address tokenIn = sellWeth ? WETH : USDC;
        address tokenOut = sellWeth ? USDC : WETH;
        uint256 amountIn = sellWeth ? bound(amount, 1e15, 0.2 ether) : bound(amount, 1e6, 500e6);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _lifiSwapSingle(tokenIn, tokenOut, amountIn, address(protector));

        int256 navBefore = protector.getMainTokenTotalBalance();
        uint256 swapValue = protector.getMainTokenValue(sellWeth ? WETH_INDEX : USDC_INDEX, amountIn);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertLe(
            navBefore - protector.getMainTokenTotalBalance(),
            int256(swapValue * protector.ACTION_BALANCE_DELTA_LIMIT() / 1e18),
            "swap lost more than the action delta limit"
        );
        assertEq(IERC20Extended(tokenIn).allowance(address(protector), LIFI_DIAMOND), 0, "allowance left to LiFi");
    }

    function testFuzz_PerformMultipleActions_LiFiSwapToOutsiderReverts(uint256 amount, address recipient) external {
        vm.assume(recipient != address(protector));
        uint256 amountIn = bound(amount, 1e6, 500e6);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _lifiSwapSingle(USDC, WETH, amountIn, recipient);

        uint256 usdcBefore = IERC20Extended(USDC).balanceOf(address(protector));
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_41"));
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), usdcBefore, "USDC left the Protector");
    }

    function testFuzz_PerformMultipleActions_MerklClaimCreditsOnlyTheProtector(uint256 seed, address outsider)
        external
    {
        if (MERKL_DISTRIBUTOR.code.length == 0) vm.skip(true);
        vm.assume(outsider != address(protector) && outsider != address(0));
        (address token, uint8 tokenIndex) = seed % 2 == 0 ? (WETH, WETH_INDEX) : (USDC, USDC_INDEX);
        uint256 amount = token == WETH ? bound(seed >> 1, 1, 100 ether) : bound(seed >> 1, 1, 100_000e6);
        deal(token, MERKL_DISTRIBUTOR, IERC20Extended(token).balanceOf(MERKL_DISTRIBUTOR) + amount);
        int256 navBefore = protector.getMainTokenTotalBalance();

        _setMerklRoot(keccak256(abi.encode(outsider, token, amount)));
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _merklClaim(outsider, token, amount);
        vm.prank(PILOT);
        (bool success,) =
            address(protector).call(abi.encodeCall(ProtectorV2.performMultipleActions, (actions, new bytes(0))));
        assertEq(
            protector.getMainTokenTotalBalance(),
            navBefore,
            string.concat("a claim for an outsider changed NAV in a ", success ? "accepted" : "refused", " batch")
        );

        _setMerklRoot(keccak256(abi.encode(address(protector), token, amount)));
        actions[0] = _merklClaim(address(protector), token, amount);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertApproxEqAbs(
            protector.getMainTokenTotalBalance(),
            navBefore + int256(protector.getMainTokenValue(tokenIndex, amount)),
            1,
            "a Protector claim did not add exactly the claimed amount to NAV"
        );
        assertEq(IERC20Extended(token).allowance(address(protector), MERKL_DISTRIBUTOR), 0, "allowance left to Merkl");
    }

    function testFuzz_PerformMultipleActions_MorphoFlashLoanWithNativeWrapKeepsNav(
        uint256 loanAmount,
        uint256 unwrapAmount,
        uint256 secondUnwrapAmount
    ) external {
        uint256 morphoWethBefore = IERC20Extended(WETH).balanceOf(MORPHO_BLUE);
        uint256 loan = bound(loanAmount, 1e9, morphoWethBefore < 100 ether ? morphoWethBefore : 100 ether);
        uint256 walletWeth = IERC20Extended(WETH).balanceOf(address(protector)) + loan;
        uint256 firstUnwrap = bound(unwrapAmount, 1, walletWeth);
        uint256 secondUnwrap = bound(secondUnwrapAmount, 1, walletWeth);

        ProtocolAction[] memory nested = new ProtocolAction[](4);
        nested[0] = _nativeUnwrap(firstUnwrap);
        nested[1] = _nativeWrap(firstUnwrap);
        nested[2] = _nativeUnwrap(secondUnwrap);
        nested[3] = _nativeWrap(secondUnwrap);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _morphoFlashLoan(WETH, loan, nested);

        int256 navBefore = protector.getMainTokenTotalBalance();
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(protector.getMainTokenTotalBalance(), navBefore, "flash loan with wrap round trips changed NAV");
        assertEq(IERC20Extended(WETH).balanceOf(MORPHO_BLUE), morphoWethBefore, "flash loan was not repaid");
        assertEq(address(protector).balance, 0, "native ETH left on the Protector");
        assertEq(IERC20Extended(WETH).allowance(address(protector), MORPHO_BLUE), 0, "WETH allowance left to Morpho");
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getBaseMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.aux_reader_index = 0;
    }

    function _setMerklRoot(bytes32 root) internal {
        vm.store(MERKL_DISTRIBUTOR, bytes32(MERKL_TREE_ROOT_SLOT), root);
        vm.store(MERKL_DISTRIBUTOR, bytes32(MERKL_LAST_TREE_ROOT_SLOT), root);
        (, bytes memory currentRoot) = MERKL_DISTRIBUTOR.staticcall(abi.encodeWithSignature("getMerkleRoot()"));
        assertEq(abi.decode(currentRoot, (bytes32)), root, "Merkl root slots moved");
    }

    // --- Pancake actions ---

    function _pancakePermit2Approve(address token, address spender, uint256 amount)
        internal
        view
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: PANCAKE_PERMIT_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "approve(address,address,uint160,uint48)", token, spender, uint160(amount), uint48(block.timestamp + 1 days)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _pancakeV3Swap(address tokenIn, uint24 fee, address tokenOut, uint256 amountIn, address recipient)
        internal
        view
        returns (ProtocolAction memory)
    {
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = abi.encode(recipient, amountIn, uint256(0), abi.encodePacked(tokenIn, fee, tokenOut), true);

        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(tokenIn);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amountIn;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: PANCAKE_SWAP_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature("execute(bytes,bytes[],uint256)", hex"00", inputs, block.timestamp + 30 minutes),
            relative_amount_slot_indexes: new bytes(0)
        });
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
                "approve(address,address,uint160,uint48)", token, spender, uint160(amount), uint48(block.timestamp + 1 days)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _aerodromeAmmSwap(address tokenIn, bool stable, address tokenOut, uint256 amountIn, address recipient)
        internal
        view
        returns (ProtocolAction memory)
    {
        bytes[] memory inputs = new bytes[](1);
        inputs[0] =
            abi.encode(recipient, amountIn, uint256(0), abi.encodePacked(tokenIn, stable, tokenOut), true, false);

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
            data: abi.encodeWithSignature("execute(bytes,bytes[],uint256)", hex"08", inputs, block.timestamp + 30 minutes),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    // --- LiFi actions ---

    function _lifiSwapSingle(address tokenIn, address tokenOut, uint256 amountIn, address receiver)
        internal
        pure
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(tokenIn);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amountIn;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: LIFI_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                IGenericSwapFacetV3.swapTokensSingleV3ERC20ToERC20.selector,
                bytes32(0),
                "protector-v2-test",
                "",
                receiver,
                uint256(0),
                IGenericSwapFacetV3.SwapData({
                    callTo: ONEINCH_ROUTER,
                    approveTo: ONEINCH_ROUTER,
                    sendingAssetId: tokenIn,
                    receivingAssetId: tokenOut,
                    fromAmount: amountIn,
                    callData: abi.encodeWithSignature(
                        "unoswap(uint256,uint256,uint256,uint256)",
                        uint256(uint160(tokenIn)),
                        amountIn,
                        uint256(0),
                        uint256(uint160(UNISWAP_V2_WETH_USDC_PAIR)) | (tokenIn == WETH ? 1 << 247 : 0)
                    ),
                    requiresDeposit: true
                })
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    // --- Merkl actions ---

    function _merklClaim(address user, address token, uint256 amount) internal pure returns (ProtocolAction memory) {
        address[] memory users = new address[](1);
        users[0] = user;
        address[] memory tokens = new address[](1);
        tokens[0] = token;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = amount;
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: MERKL_DISTRIBUTOR_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "claim(address[],address[],uint256[],bytes32[][])", users, tokens, amounts, new bytes32[][](1)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    // --- Morpho actions ---

    function _morphoFlashLoan(address token, uint256 amount, ProtocolAction[] memory nested)
        internal
        pure
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(token);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: MORPHO_FLASH_LOAN_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSelector(
                IMorphoBase.flashLoan.selector, token, amount, abi.encodeCall(ProtectorV2.performCallbackActions, (nested))
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    // --- Native wrap actions ---

    function _nativeWrap(uint256 amount) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: NATIVE_UNWRAP_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: amount,
            data: abi.encodeWithSignature("deposit()"),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _nativeUnwrap(uint256 amount) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: NATIVE_UNWRAP_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature("withdraw(uint256)", amount),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
