// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {
    ActionType,
    Config,
    ProtectorV2,
    ProtectorExtension,
    ProtocolAction,
    TokenConfig
} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {MockProtectorTestBase, MainTokenKind, ProtectorParams} from "../../helpers/MockProtectorTestBase.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";
import {
    MockAuxRegistry,
    MockPermit2,
    MockRewardsDistributor,
    MockUniversalRouter,
    MockWrappedNative
} from "./SwapReaderMocks.sol";

/// @notice Stand of the swap and claim readers: a USDC-main Protector on mock tokens (WETH, USDC and a synthetic
///         token) with ProdReader1 as its only reader, mock Permit2, Universal Router and reward sources wired into it.
abstract contract SwapReadersTestBase is MockProtectorTestBase {
    uint8 internal constant PERMIT2_INDEX = 0;
    uint8 internal constant UNIVERSAL_ROUTER_INDEX = 1;
    uint8 internal constant NATIVE_UNWRAP_INDEX = 3;
    uint8 internal constant COMPOUND_REWARDS_INDEX = 4;
    uint8 internal constant MERKL_DISTRIBUTOR_INDEX = 5;
    uint8 internal constant PANCAKE_SWAP_INDEX = 7;
    uint8 internal constant PANCAKE_PERMIT_INDEX = 8;
    uint8 internal constant AERODROME_SWAP_INDEX = 9;
    uint8 internal constant AERODROME_PERMIT_INDEX = 10;
    uint8 internal constant LIFI_INDEX = 11;

    bytes4 internal constant EXECUTE_WITH_DEADLINE = bytes4(keccak256("execute(bytes,bytes[],uint256)"));
    bytes4 internal constant EXECUTE = bytes4(keccak256("execute(bytes,bytes[])"));
    bytes4 internal constant PERMIT2_APPROVE = bytes4(keccak256("approve(address,address,uint160,uint48)"));

    uint256 internal constant USDC_BALANCE = 100_000e6;
    uint256 internal constant WETH_BALANCE = 10 ether;

    address internal OUTSIDER = makeAddr("outsider");
    address internal PANCAKE_ROUTER = makeAddr("pancakeRouter");
    address internal PANCAKE_PERMIT2 = makeAddr("pancakePermit2");
    address internal AERODROME_ROUTER = makeAddr("aerodromeRouter");
    address internal AERODROME_PERMIT2 = makeAddr("aerodromePermit2");
    address internal LIFI_DIAMOND = makeAddr("lifiDiamond");

    MockToken internal synthetic;
    MockPriceFeed internal syntheticFeed;
    MockToken internal unaccounted;
    MockPermit2 internal permit2;
    MockUniversalRouter internal router;
    MockRewardsDistributor internal merkl;
    MockRewardsDistributor internal cometRewards;
    ProdReader1 internal reader;

    function setUp() public virtual {
        _deployTokens(_params());
        weth = new MockWrappedNative();
        synthetic = new MockToken("Synthetic", "SYN", 18, false);
        syntheticFeed = new MockPriceFeed(1e8, 8);
        unaccounted = new MockToken("Unaccounted", "UNA", 18, false);

        permit2 = new MockPermit2();
        router = new MockUniversalRouter(permit2);
        merkl = new MockRewardsDistributor();
        cometRewards = new MockRewardsDistributor();
        reader = _newReader(
            address(router), address(permit2), address(weth), address(merkl), PANCAKE_ROUTER, PANCAKE_PERMIT2
        );

        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(reader));
        protector = _newProtector(_params(), readers, 0);

        usdc.mint(address(protector), USDC_BALANCE);
        weth.mint(address(protector), WETH_BALANCE);
        vm.deal(address(weth), WETH_BALANCE);

        ProtocolAction[] memory activateActions = new ProtocolAction[](10);
        activateActions[0] = _activateContract(PERMIT2_INDEX, hex"00");
        activateActions[1] = _activateContract(UNIVERSAL_ROUTER_INDEX, hex"00");
        activateActions[2] = _activateContract(NATIVE_UNWRAP_INDEX, hex"00");
        activateActions[3] = _activateContract(COMPOUND_REWARDS_INDEX, hex"00");
        activateActions[4] = _activateContract(MERKL_DISTRIBUTOR_INDEX, hex"00");
        activateActions[5] = _activateContract(PANCAKE_SWAP_INDEX, hex"00");
        activateActions[6] = _activateContract(PANCAKE_PERMIT_INDEX, hex"00");
        activateActions[7] = _activateContract(AERODROME_SWAP_INDEX, hex"00");
        activateActions[8] = _activateContract(AERODROME_PERMIT_INDEX, hex"00");
        activateActions[9] = _activateContract(LIFI_INDEX, hex"00");
        vm.prank(PILOT);
        protector.performMultipleActions(activateActions, new bytes(0));
    }

    function _params() internal pure returns (ProtectorParams memory params) {
        params.main_token_kind = MainTokenKind.USDC;
        params.hwm_fee_proportion = 5_000;
        params.max_mt_total_tvl = type(uint256).max;
    }

    function _newReader(
        address uniswapRouter,
        address uniswapPermit2,
        address wrappedNative,
        address merklDistributor,
        address pancakeRouter,
        address pancakePermit2
    ) internal returns (ProdReader1) {
        return new ProdReader1(
            address(0),
            address(0),
            uniswapRouter,
            uniswapPermit2,
            wrappedNative,
            address(0),
            address(cometRewards),
            merklDistributor,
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
            pancakeRouter,
            pancakePermit2,
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            AERODROME_ROUTER,
            AERODROME_PERMIT2,
            LIFI_DIAMOND
        );
    }

    function _newProtector(ProtectorParams memory params, IProtocolReaderV2[] memory readers, uint8 auxReaderIndex)
        internal
        returns (ProtectorV2 newProtector)
    {
        bytes32[] memory permissions = new bytes32[](readers.length);
        for (uint256 i; i < readers.length; i++) {
            permissions[i] = bytes32(type(uint256).max);
        }
        Config memory config = _buildConfig(params, readers, permissions);
        config.tokens = _sortedTokenConfigs();
        config.aux_reader_index = auxReaderIndex;
        config.action_lock_seconds = 1;
        newProtector = new ProtectorV2(config);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(newProtector))).toggleActiveState("");
    }

    function _sortedTokenConfigs() internal view returns (TokenConfig[] memory tokenConfigs) {
        TokenConfig[] memory basket = _buildSortedTokenConfigs();
        tokenConfigs = new TokenConfig[](3);
        (tokenConfigs[0], tokenConfigs[1]) = (basket[0], basket[1]);
        tokenConfigs[2] = _buildTokenConfig(synthetic, syntheticFeed);
        tokenConfigs[2].is_synthetic = true;
        for (uint256 j = 2; j > 0 && tokenConfigs[j].token < tokenConfigs[j - 1].token; j--) {
            (tokenConfigs[j], tokenConfigs[j - 1]) = (tokenConfigs[j - 1], tokenConfigs[j]);
        }
    }

    function _classify(uint8 contractIndex, bytes memory data)
        internal
        view
        returns (ActionType actionType, address callee, address approvalReceiver)
    {
        (actionType, callee, approvalReceiver) = reader.getActionTypeBySelector(protector, contractIndex, bytes4(data));
        if (actionType == ActionType.CALLDATA_VERIFICATION_NEEDED) {
            (actionType, callee, approvalReceiver) = reader.getActionTypeByCalldata(protector, contractIndex, data);
        }
    }

    function _routerCall(bytes1 command, bytes memory input) internal view returns (bytes memory) {
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = input;
        return abi.encodeWithSelector(EXECUTE_WITH_DEADLINE, abi.encodePacked(command), inputs, block.timestamp);
    }

    function _action(uint8 contractIndex, bytes memory data, IERC20Extended approvedToken, uint256 approvedAmount)
        internal
        pure
        returns (ProtocolAction memory)
    {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](approvedAmount == 0 ? 0 : 1);
        uint256[] memory approvedAmounts = new uint256[](approvedAmount == 0 ? 0 : 1);
        if (approvedAmount != 0) {
            approvedTokens[0] = approvedToken;
            approvedAmounts[0] = approvedAmount;
        }
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: contractIndex,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: data,
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _perform(ProtocolAction memory action) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = action;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function _permit2Approve(IERC20Extended token, address spender, uint256 amount, uint48 expiration)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encodeWithSelector(PERMIT2_APPROVE, token, spender, uint160(amount), expiration);
    }

    function _pair(IERC20Extended tokenIn, IERC20Extended tokenOut) internal pure returns (address[] memory path) {
        path = new address[](2);
        path[0] = address(tokenIn);
        path[1] = address(tokenOut);
    }

    function _v3Input(address recipient, bytes memory path, bool payerIsUser) internal pure returns (bytes memory) {
        return _v3Input(recipient, path, payerIsUser, 1_000e6);
    }

    function _v3Input(address recipient, bytes memory path, bool payerIsUser, uint256 amountIn)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encode(recipient, amountIn, uint256(0), path, payerIsUser);
    }

    function _v2Input(address recipient, address[] memory path, bool payerIsUser) internal pure returns (bytes memory) {
        return abi.encode(recipient, uint256(1 ether), uint256(0), path, payerIsUser);
    }
}
