// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtectorExtension, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {DepositUtils} from "../../../src/interfaces/gmx/libraries/DepositUtils.sol";
import {WithdrawalUtils} from "../../../src/interfaces/gmx/libraries/WithdrawalUtils.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {AuxRateReader} from "../../../src/protocolReaders/AuxRateReader.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {MainTokenKind, MockProtectorTestBase, ProtectorParams} from "../../helpers/MockProtectorTestBase.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {MockGmxDataStore, MockGmxExchangeRouter, MockGmxReader} from "./GmxMocks.sol";

interface IGmxExchangeRouter {
    function multicall(bytes[] calldata data) external payable returns (bytes[] memory);
    function sendWnt(address receiver, uint256 amount) external payable;
    function sendTokens(address token, address receiver, uint256 amount) external payable;
    function sendNativeToken(address receiver, uint256 amount) external payable;
    function createDeposit(DepositUtils.CreateDepositParams calldata params) external payable returns (bytes32);
    function createWithdrawal(WithdrawalUtils.CreateWithdrawalParams calldata) external payable returns (bytes32);
    function cancelDeposit(bytes32 key) external payable;
    function cancelWithdrawal(bytes32 key) external payable;
}

interface IWeth {
    function withdraw(uint256 amount) external;
}

/// @notice ProtectorV2 with WETH main token and a WETH, USDC, stETH (ETH-denominated feed) and 22-decimal basket,
///         ProdReader2 over a mock GMX DataStore and Reader, and an AuxRateReader listing synthetic BTC (aux 0,
///         active), ARB (aux 1, active) and an unpriced token (aux 2, never activated). Fork tests override setUp.
/// @dev Chain id is Arbitrum, so the GMX vaults of the library are the Arbitrum ones. Toy GM markets, each GM token
///      is its own market address: ETH/USD, BTC/USD with the synthetic index, stETH/USD, BIG/USD and a market whose
///      index token has no price. Every GM supply sits with LP_HOLDER.
abstract contract GmxTestBase is MockProtectorTestBase {
    uint256 internal constant ARBITRUM_CHAIN_ID = 42161;
    // ExchangeRouter.depositHandler().depositVault() and withdrawalHandler().withdrawalVault() of the live deployment
    address internal constant DEPOSIT_VAULT = 0xF89e77e8Dc11691C9e8757e84aaFbCD8A67d7A55;
    address internal constant WITHDRAWAL_VAULT = 0x0628D46b5D145f183AdB6Ef1f2c97eD1C4701C55;

    uint8 internal constant GMX_FIRST_SLOT = 225;
    uint8 internal constant GMX_LAST_SLOT = 240;
    uint8 internal constant ETH_SLOT = 225;
    uint8 internal constant BTC_SLOT = 226;
    uint8 internal constant BTC_AUX_INDEX = 0;
    uint8 internal constant ARB_AUX_INDEX = 1;

    uint256 internal constant FEE_FACTOR_PRECISION = 1e30;

    bytes32 internal constant ACCOUNT_DEPOSIT_LIST = keccak256(abi.encode("ACCOUNT_DEPOSIT_LIST"));
    bytes32 internal constant ACCOUNT_WITHDRAWAL_LIST = keccak256(abi.encode("ACCOUNT_WITHDRAWAL_LIST"));
    bytes32 internal constant DEPOSIT_FEE_FACTOR = keccak256(abi.encode("DEPOSIT_FEE_FACTOR"));
    bytes32 internal constant WITHDRAWAL_FEE_FACTOR = keccak256(abi.encode("WITHDRAWAL_FEE_FACTOR"));

    address internal GMX_ROUTER = makeAddr("gmx exchange router");
    address internal GMX_APPROVAL_ROUTER = makeAddr("gmx router");
    address internal LP_HOLDER = makeAddr("gm holder");
    address internal STRANGER = makeAddr("stranger");
    address internal AUX_ADMIN = makeAddr("aux admin");
    address internal BTC = makeAddr("synthetic BTC");

    MockToken internal steth;
    MockToken internal big;
    MockToken internal arb;
    MockToken internal unpriced;
    MockPriceFeed internal stethFeed;
    MockPriceFeed internal bigFeed;

    MockToken internal gmEth;
    MockToken internal gmBtc;
    MockToken internal gmSteth;
    MockToken internal gmBig;
    MockToken internal gmUnpriced;

    MockGmxDataStore internal dataStore;
    MockGmxReader internal gmxReader;
    ProdReader2 internal reader;
    AuxRateReader internal auxReader;
    uint8 internal readerIndex;
    uint8 internal auxReaderIndex;

    function setUp() public virtual {
        vm.chainId(ARBITRUM_CHAIN_ID);

        ProtectorParams memory params = ProtectorParams({
            main_token_kind: MainTokenKind.WETH,
            entry_fee: 0,
            exit_fee: 0,
            hwm_fee: 0,
            hwm_fee_proportion: 0,
            regular_hwm_fee_cooldown_seconds: 0,
            max_mt_total_tvl: type(uint256).max
        });
        _deployTokens(params);
        steth = new MockToken("Staked Ether", "stETH", 18, false);
        stethFeed = new MockPriceFeed(1.2e18, 18);
        big = new MockToken("Big Decimals", "BIG", 22, false);
        bigFeed = new MockPriceFeed(2e8, 8);
        arb = new MockToken("Arbitrum", "ARB", 18, false);
        unpriced = new MockToken("Unpriced", "UNP", 18, false);

        dataStore = new MockGmxDataStore();
        gmxReader = new MockGmxReader();
        gmEth =
            _deployMarket("GM ETH/USD", address(weth), address(weth), address(usdc), 100e18, 300_000e6, 0, 600_000e18);
        gmBtc = _deployMarket("GM BTC/USD", BTC, address(weth), address(usdc), 100e18, 300_000e6, 1e8, 600_000e18);
        gmSteth = _deployMarket(
            "GM stETH/USD", address(steth), address(steth), address(usdc), 100e18, 360_000e6, 0, 720_000e18
        );
        gmBig = _deployMarket("GM BIG/USD", address(big), address(big), address(usdc), 1000e22, 2000e6, 0, 4000e18);
        gmUnpriced = _deployMarket(
            "GM UNP/USD", address(unpriced), address(weth), address(usdc), 100e18, 300_000e6, 0, 600_000e18
        );

        reader = _deployReader(address(dataStore), address(gmxReader), GMX_ROUTER, GMX_APPROVAL_ROUTER);

        auxReader = new AuxRateReader(AUX_ADMIN);
        vm.startPrank(AUX_ADMIN);
        auxReader.addAuxToken(
            IERC20Extended(BTC), true, 8, true, 1_000e18, 1_000_000e18, _feeds(new MockPriceFeed(60_000e8, 8))
        );
        auxReader.addAuxToken(
            IERC20Extended(address(arb)), false, 18, true, 0.1e18, 10e18, _feeds(new MockPriceFeed(0.5e8, 8))
        );
        auxReader.addAuxToken(
            IERC20Extended(address(unpriced)), false, 18, true, 0.1e18, 10e18, _feeds(new MockPriceFeed(1e8, 8))
        );
        vm.stopPrank();

        bool readerFirst = address(reader) < address(auxReader);
        readerIndex = readerFirst ? 0 : 1;
        auxReaderIndex = readerFirst ? 1 : 0;
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](2);
        readers[readerIndex] = IProtocolReaderV2(address(reader));
        readers[auxReaderIndex] = IProtocolReaderV2(address(auxReader));
        bytes32[] memory permissions = new bytes32[](2);
        permissions[0] = bytes32(type(uint256).max);
        permissions[1] = bytes32(type(uint256).max);

        Config memory config = _buildConfig(params, readers, permissions);
        config.tokens = new TokenConfig[](4);
        config.tokens[0] = _buildTokenConfig(weth, wethFeed);
        config.tokens[1] = _buildTokenConfig(usdc, usdcFeed);
        config.tokens[2] = _buildTokenConfig(steth, stethFeed);
        config.tokens[2].feed_decimals = 18;
        config.tokens[2].is_usd_denominated = false;
        config.tokens[3] = _buildTokenConfig(big, bigFeed);
        for (uint256 i = 1; i < config.tokens.length; i++) {
            for (uint256 j = i; j > 0 && address(config.tokens[j].token) < address(config.tokens[j - 1].token); j--) {
                TokenConfig memory swappedConfig = config.tokens[j];
                config.tokens[j] = config.tokens[j - 1];
                config.tokens[j - 1] = swappedConfig;
            }
        }
        config.aux_reader_index = auxReaderIndex + 1;
        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState(new bytes(0));

        ProtocolAction[] memory actions = new ProtocolAction[](4);
        actions[0] = _activate(auxReaderIndex, BTC_AUX_INDEX, hex"00");
        actions[1] = _activate(auxReaderIndex, ARB_AUX_INDEX, hex"00");
        actions[2] = _activate(readerIndex, ETH_SLOT, abi.encode(address(gmEth)));
        actions[3] = _activate(readerIndex, BTC_SLOT, abi.encode(address(gmBtc)));
        _perform(actions);
    }

    function _deployMarket(
        string memory name,
        address indexToken,
        address longToken,
        address shortToken,
        uint256 longAmount,
        uint256 shortAmount,
        uint256 impactAmount,
        uint256 supply
    ) internal returns (MockToken gm) {
        gm = new MockToken(name, "GM", 18, false);
        gm.mint(LP_HOLDER, supply);
        gmxReader.setMarket(address(gm), indexToken, longToken, shortToken);
        gmxReader.setPool(address(gm), longAmount, shortAmount, impactAmount);
    }

    function _deployReader(address gmxDataStore, address gmxReaderAddress, address router, address approvalRouter)
        internal
        returns (ProdReader2)
    {
        return new ProdReader2(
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
            gmxDataStore,
            gmxReaderAddress,
            router,
            approvalRouter
        );
    }

    function _feeds(MockPriceFeed feed) internal pure returns (AuxRateReader.AuxFeed[] memory feeds) {
        feeds = new AuxRateReader.AuxFeed[](1);
        feeds[0] =
            AuxRateReader.AuxFeed({feed: IChainlinkAggregator(address(feed)), heartbeat_minutes: type(uint16).max});
    }

    function _activate(uint8 reader_index, uint8 contract_index, bytes memory data)
        internal
        pure
        returns (ProtocolAction memory)
    {
        return ProtocolAction({
            reader_index: reader_index,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(contract_index), data),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _gmxAction(uint8 contract_index, bytes memory data) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: readerIndex,
            contract_index: contract_index,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: data,
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _perform(ProtocolAction memory action) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = action;
        _perform(actions);
    }

    function _perform(ProtocolAction[] memory actions) internal {
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function _performEmergency(ProtocolAction[] memory actions) internal {
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY,
            protector,
            keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions))
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);
    }

    function _depositParams(address market, address longToken, address shortToken)
        internal
        view
        returns (DepositUtils.CreateDepositParams memory params)
    {
        params.addresses.receiver = address(protector);
        params.addresses.market = market;
        params.addresses.initialLongToken = longToken;
        params.addresses.initialShortToken = shortToken;
        params.addresses.longTokenSwapPath = new address[](0);
        params.addresses.shortTokenSwapPath = new address[](0);
        params.executionFee = 0.001 ether;
        params.dataList = new bytes32[](0);
    }

    function _withdrawalParams(address market)
        internal
        view
        returns (WithdrawalUtils.CreateWithdrawalParams memory params)
    {
        params.addresses.receiver = address(protector);
        params.addresses.market = market;
        params.addresses.longTokenSwapPath = new address[](0);
        params.addresses.shortTokenSwapPath = new address[](0);
        params.executionFee = 0.001 ether;
        params.dataList = new bytes32[](0);
    }

    function _createDepositCall(DepositUtils.CreateDepositParams memory params) internal pure returns (bytes memory) {
        return abi.encodeCall(IGmxExchangeRouter.createDeposit, (params));
    }

    function _createWithdrawalCall(WithdrawalUtils.CreateWithdrawalParams memory params)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encodeCall(IGmxExchangeRouter.createWithdrawal, (params));
    }

    function _sendWntCall(address receiver) internal pure returns (bytes memory) {
        return abi.encodeCall(IGmxExchangeRouter.sendWnt, (receiver, 0.001 ether));
    }

    function _sendWntCall(address receiver, uint256 amount) internal pure returns (bytes memory) {
        return abi.encodeCall(IGmxExchangeRouter.sendWnt, (receiver, amount));
    }

    function _sendTokensCall(address token, address receiver, uint256 amount) internal pure returns (bytes memory) {
        return abi.encodeCall(IGmxExchangeRouter.sendTokens, (token, receiver, amount));
    }

    function _multicall(bytes memory call0) internal pure returns (bytes memory) {
        bytes[] memory calls = new bytes[](1);
        calls[0] = call0;
        return abi.encodeCall(IGmxExchangeRouter.multicall, (calls));
    }

    function _multicall(bytes memory call0, bytes memory call1) internal pure returns (bytes memory) {
        bytes[] memory calls = new bytes[](2);
        calls[0] = call0;
        calls[1] = call1;
        return abi.encodeCall(IGmxExchangeRouter.multicall, (calls));
    }

    function _multicall(bytes memory call0, bytes memory call1, bytes memory call2)
        internal
        pure
        returns (bytes memory)
    {
        bytes[] memory calls = new bytes[](3);
        calls[0] = call0;
        calls[1] = call1;
        calls[2] = call2;
        return abi.encodeCall(IGmxExchangeRouter.multicall, (calls));
    }

    /// @dev Puts the cancel-capable mock ExchangeRouter at the router address the reader calls.
    function _etchCancelRouter() internal {
        vm.etch(GMX_ROUTER, address(new MockGmxExchangeRouter(dataStore, gmxReader)).code);
    }

    function _addDeposit(
        bytes32 key,
        address market,
        address longToken,
        address shortToken,
        uint256 longAmount,
        uint256 shortAmount
    ) internal {
        gmxReader.setDeposit(
            key,
            MockGmxReader.PendingDeposit({
                account: address(protector),
                market: market,
                initial_long_token: longToken,
                initial_short_token: shortToken,
                initial_long_amount: longAmount,
                initial_short_amount: shortAmount
            })
        );
        dataStore.addBytes32(keccak256(abi.encode(ACCOUNT_DEPOSIT_LIST, address(protector))), key);
    }

    function _addWithdrawal(bytes32 key, address market, uint256 marketTokenAmount) internal {
        gmxReader.setWithdrawal(
            key,
            MockGmxReader.PendingWithdrawal({
                account: address(protector), market: market, market_token_amount: marketTokenAmount
            })
        );
        dataStore.addBytes32(keccak256(abi.encode(ACCOUNT_WITHDRAWAL_LIST, address(protector))), key);
    }

    function _setFeeFactors(address market, uint256 depositFeeFactor, uint256 withdrawalFeeFactor) internal {
        dataStore.setUint(keccak256(abi.encode(DEPOSIT_FEE_FACTOR, market, false)), depositFeeFactor);
        dataStore.setUint(keccak256(abi.encode(WITHDRAWAL_FEE_FACTOR, market, false)), withdrawalFeeFactor);
    }

    function _giveGm(MockToken gm, uint256 amount) internal {
        vm.prank(LP_HOLDER);
        gm.transfer(address(protector), amount);
    }

    function _flags() internal view returns (bytes32) {
        return bytes32(protector.reader_data(reader, type(uint8).max));
    }

    /// @dev Sum of the reader's getTokenBalances entries for the token.
    function _reported(address token) internal view returns (uint256 amount) {
        (IERC20Extended[] memory tokens, uint256[] memory amounts,) = reader.getTokenBalances(protector, _flags());
        for (uint256 i; i < tokens.length; i++) {
            if (address(tokens[i]) == token) amount += amounts[i];
        }
    }
}
