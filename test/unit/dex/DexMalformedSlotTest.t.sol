// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, Config, ProtectorExtension, ProtectorV2, ProtocolAction} from "../../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {maintenanceReaderDev} from "../../../src/protocolReaders/maintenanceReaderDev.sol";
import {MockProtectorTestBase, ProtectorParams, MainTokenKind} from "../../helpers/MockProtectorTestBase.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {MockDex} from "../../invariant/utils/MockDex.sol";
import {MockFlashLender} from "../../invariant/utils/MockFlashLender.sol";
import {MockProtocolReader} from "../../invariant/utils/MockProtocolReader.sol";

/// @notice Malformed slot payloads of the Uniswap V2, V3 and V4 ranges. The protector stores only what checkReaderData
///         accepts, so such payloads exist only behind maintenanceReaderDev: stored while its implementation accepted
///         anything, then read by ProdReader1 after the implementation is switched.
contract DexMalformedSlotTest is MockProtectorTestBase {
    uint8 internal constant UNISWAP_V2_SLOT = 61;
    uint8 internal constant UNISWAP_V2_ZERO_PAIR_SLOT = 62;
    uint8 internal constant UNISWAP_V3_SLOT = 77;
    uint8 internal constant UNISWAP_V4_SLOT = 109;
    bytes4 internal constant ADD_LIQUIDITY =
        bytes4(keccak256("addLiquidity(address,address,uint256,uint256,uint256,uint256,address,uint256)"));

    address internal MAINTAINER = makeAddr("maintainer");

    maintenanceReaderDev internal wrapper;
    ProdReader1 internal reader;

    function setUp() external {
        ProtectorParams memory params;
        params.main_token_kind = MainTokenKind.USDC;
        params.max_mt_total_tvl = type(uint256).max;
        _deployTokens(params);

        wrapper = new maintenanceReaderDev(MAINTAINER, true);
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(wrapper));
        bytes32[] memory permissions = new bytes32[](1);
        permissions[0] = bytes32(type(uint256).max);
        Config memory config = _buildConfig(params, readers, permissions);
        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");

        MockDex emptyDex = new MockDex(new MockToken[](0), new MockPriceFeed[](0), address(0));
        MockProtocolReader acceptingReader = new MockProtocolReader(emptyDex, new MockFlashLender());
        vm.prank(MAINTAINER);
        wrapper.changeReaderImplementation(acceptingReader);

        ProtocolAction[] memory actions = new ProtocolAction[](4);
        actions[0] = _activateContract(UNISWAP_V2_SLOT, abi.encodePacked(bytes31(uint248(1))));
        actions[1] = _activateContract(UNISWAP_V2_ZERO_PAIR_SLOT, abi.encode(address(0)));
        actions[2] = _activateContract(UNISWAP_V3_SLOT, abi.encodePacked(bytes31(uint248(1))));
        actions[3] = _activateContract(UNISWAP_V4_SLOT, abi.encodePacked(bytes31(uint248(1))));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        reader = new ProdReader1(
            address(0),
            address(0),
            address(0),
            address(0),
            address(weth),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            makeAddr("uniswap v2 factory"),
            makeAddr("uniswap v2 router"),
            makeAddr("uniswap v3 position manager"),
            makeAddr("uniswap v4 position manager"),
            makeAddr("uniswap v4 pool manager"),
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
        vm.prank(MAINTAINER);
        wrapper.changeReaderImplementation(reader);
    }

    function test_GetTokenBalances_MalformedUniswapV2SlotRevertsLoudly() external {
        vm.expectRevert(bytes("UNI2: data"));
        wrapper.getTokenBalances(protector, bytes32(uint256(1) << UNISWAP_V2_SLOT));

        vm.expectRevert(bytes("UNI2: pair"));
        wrapper.getTokenBalances(protector, bytes32(uint256(1) << UNISWAP_V2_ZERO_PAIR_SLOT));
    }

    function test_GetTokenBalances_MalformedUniswapV3SlotRevertsLoudly() external {
        vm.expectRevert(bytes("UNI3: data"));
        wrapper.getTokenBalances(protector, bytes32(uint256(1) << UNISWAP_V3_SLOT));
    }

    function test_GetTokenBalances_MalformedUniswapV4SlotRevertsLoudly() external {
        vm.expectRevert(bytes("UNI4: data"));
        wrapper.getTokenBalances(protector, bytes32(uint256(1) << UNISWAP_V4_SLOT));
    }

    function test_GetMainTokenTotalBalance_MalformedSlotStopsNav() external {
        vm.expectRevert(bytes("UNI2: data"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetActionTypeBySelector_MalformedUniswapV2SlotNotAllowed() external view {
        (ActionType malformedType, address callee, address receiver) =
            wrapper.getActionTypeBySelector(protector, UNISWAP_V2_SLOT, ADD_LIQUIDITY);
        (ActionType zeroPairType,,) =
            wrapper.getActionTypeBySelector(protector, UNISWAP_V2_ZERO_PAIR_SLOT, ADD_LIQUIDITY);

        assertEq(uint8(malformedType), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, address(0));
        assertEq(receiver, address(0));
        assertEq(uint8(zeroPairType), uint8(ActionType.NOT_ALLOWED));
    }

    function test_GetActionTypeByCalldata_MalformedUniswapV2SlotNotAllowed() external view {
        bytes memory add = abi.encodeWithSelector(
            ADD_LIQUIDITY,
            address(weth),
            address(usdc),
            uint256(1 ether),
            uint256(2_000e6),
            uint256(0),
            uint256(0),
            address(protector),
            block.timestamp
        );

        (ActionType malformedType,,) = wrapper.getActionTypeByCalldata(protector, UNISWAP_V2_SLOT, add);
        (ActionType zeroPairType, address callee, address receiver) =
            wrapper.getActionTypeByCalldata(protector, UNISWAP_V2_ZERO_PAIR_SLOT, add);

        assertEq(uint8(malformedType), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(zeroPairType), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, address(0));
        assertEq(receiver, address(0));
    }
}
