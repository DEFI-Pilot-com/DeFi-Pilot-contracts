// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import {Test} from "forge-std/Test.sol";
import {
    ProtectorV2,
    ProtectorExtension,
    Config,
    ProtocolAction,
    TokenConfig,
    UserHighWaterMark
} from "../../src/ProtectorV2.sol";
import {LpToken} from "../../src/LpToken.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ICCTPTokenMessengerV2, ICCTPMessageTransmitterV2} from "../../src/interfaces/circle/CCTPV2Interfaces.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

contract MockERC20ExtendedTest is ERC20, IERC20Extended {
    uint8 private immutable _tokenDecimals;

    constructor(string memory name_, string memory symbol_, uint8 tokenDecimals_) ERC20(name_, symbol_) {
        _tokenDecimals = tokenDecimals_;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function decimals() public view override(ERC20, IERC20Extended) returns (uint8) {
        return _tokenDecimals;
    }

    function symbol() public view override(ERC20, IERC20Extended) returns (string memory) {
        return super.symbol();
    }

    function UNDERLYING_ASSET_ADDRESS() external view returns (address) {
        return address(this);
    }
}

contract MockChainlinkAggregatorTest is IChainlinkAggregator {
    int256 internal _price;
    uint8 internal _feedDecimals;
    uint256 internal _updatedAt;

    constructor(int256 price_, uint8 feedDecimals_) {
        _price = price_;
        _feedDecimals = feedDecimals_;
        _updatedAt = block.timestamp;
    }

    function decimals() external view returns (uint8) {
        return _feedDecimals;
    }

    function description() external pure returns (string memory) {
        return "mock";
    }

    function version() external pure returns (uint256) {
        return 1;
    }

    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 price, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound)
    {
        return (1, _price, _updatedAt, _updatedAt, 1);
    }

    function getRoundData(
        uint80
    ) external view returns (uint80 roundId, int256 price, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound) {
        return (1, _price, _updatedAt, _updatedAt, 1);
    }

    function latestAnswer() external view returns (int256) {
        return _price;
    }
}

contract ProtectorV2HarnessTest is ProtectorV2 {
    constructor(Config memory config) ProtectorV2(config) {}

    function exposedConvertToMainToken(uint8 index, uint256 amount) external view returns (uint256) {
        return _convertToMainToken(index, amount, getToken(index), new int256[](uint256(TOKEN_COUNT)));
    }
}

interface ISafeProxyFactoryTest {
    function createProxyWithNonce(address singleton, bytes memory initializer, uint256 saltNonce) external returns (address proxy);
}

interface ISafeTest {
    function setup(
        address[] calldata owners,
        uint256 threshold,
        address to,
        bytes calldata data,
        address fallbackHandler,
        address paymentToken,
        uint256 payment,
        address payable paymentReceiver
    ) external;

    function getTransactionHash(
        address to,
        uint256 value,
        bytes calldata data,
        uint8 operation,
        uint256 safeTxGas,
        uint256 baseGas,
        uint256 gasPrice,
        address gasToken,
        address refundReceiver,
        uint256 nonce
    ) external view returns (bytes32);

    function execTransaction(
        address to,
        uint256 value,
        bytes calldata data,
        uint8 operation,
        uint256 safeTxGas,
        uint256 baseGas,
        uint256 gasPrice,
        address gasToken,
        address payable refundReceiver,
        bytes memory signatures
    ) external payable returns (bool);

    function swapOwner(address prevOwner, address oldOwner, address newOwner) external;

    function isOwner(address owner) external view returns (bool);
}

event DecreaseRequested(address indexed user, uint256 lp_amount);
event CCTPTransferred(uint32 destination);

contract ProtectorV2Test is Test {
    uint256 internal constant DISCOUNT_FACTOR_SCALE = 1e27;
    uint256 internal constant POINTS_SCALE = 1e18;
    uint256 internal constant FEE_SCALE = 1e4;
    uint256 internal constant START_BALANCE = 10 ether;
    uint256 internal constant ENTER_AMOUNT = 1 ether;
    address internal constant AAVE_POOL = 0x794a61358D6845594F94dc1DB02A252b5b4814aD;
    address internal constant AAVE_DATA_PROVIDER = 0x14496b405D62c24F91f04Cda1c69Dc526D56fDE5;
    uint256 internal constant SIGNING_PILOT_PK = 0xA11CE;
    uint256 internal constant SIGNING_PLATFORM_PK = 0xB0B;
    uint256 internal constant SAFE_OWNER_1_PK = 0x5AFE1;
    uint256 internal constant SAFE_OWNER_2_PK = 0x5AFE2;
    uint256 internal constant SAFE_OWNER_3_PK = 0x5AFE3;
    address internal constant SAFE_PROXY_FACTORY = 0x14F2982D601c9458F93bd70B218933A6f8165e7b;
    address internal constant SAFE_L2_SINGLETON = 0xEdd160fEBBD92E350D4D398fb636302fccd67C7e;
    address internal constant SAFE_FALLBACK_HANDLER = 0x3EfCBb83A4A7AfcB4F68D501E2c2203a38be77f4;
    bytes32 internal constant PROTECTOR_CONFIRMATION_TYPEHASH = keccak256("Confirmation(bytes32 digest)");
    bytes32 internal constant PROTECTOR_DOMAIN_SEPARATOR = keccak256(
        abi.encode(keccak256("EIP712Domain(string name,string version)"), keccak256("ProtectorV2"), keccak256("1"))
    );
    uint32 internal constant BASE_CCTP_DOMAIN = 6;
    uint32 internal constant CCTP_STANDARD_TRANSFER_FINALITY = 2000;

    address internal PILOT = makeAddr("pilot");
    address internal PLATFORM = makeAddr("platform");
    address internal USER = makeAddr("user");
    address internal ANOTHER_USER = makeAddr("anotherUser");
    address internal signingPilot;
    address internal signingPlatform;

    ProtectorV2 internal protector;
    LpToken internal lpToken;
    IERC20Extended internal mainToken;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"));

        Config memory config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;

        protector = _createProtector(config);
        lpToken = protector.LP_TOKEN();
        mainToken = protector.MAIN_TOKEN();
        signingPilot = vm.addr(SIGNING_PILOT_PK);
        signingPlatform = vm.addr(SIGNING_PLATFORM_PK);

        deal(address(mainToken), USER, START_BALANCE);
        deal(address(mainToken), ANOTHER_USER, START_BALANCE);
    }

    function test_SetupIsCorrect() external view {
        assertEq(protector.pilot(), PILOT);
        assertEq(protector.platform(), PLATFORM);
        assertEq(address(protector.MAIN_TOKEN()), address(mainToken));
        assertEq(address(protector.LP_TOKEN()), address(lpToken));
        assertEq(protector.TOKEN_COUNT(), 2);
        assertEq(protector.READER_COUNT(), 0);
    }

    function test_InitialState() external view {
        assertEq(protector.state(), 0);
        assertEq(lpToken.totalSupply(), 0);
        assertEq(protector.getDiscountFactor(), DISCOUNT_FACTOR_SCALE);
        assertEq(protector.getMainTokenTotalBalance(), 0);
    }

    function test_RevertWhen_TokensMoreThan16() external {
        Config memory config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.tokens = new TokenConfig[](17);

        vm.expectRevert();
        _createProtector(config);
    }

    function test_RequireIsWork() external {
        Config memory config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.tokens = new TokenConfig[](17);

        vm.expectRevert(bytes("E_10"));
        _createProtector(config);
    }

    function test_RevertWhen_UnsortedTokens() external {
        Config memory config = DeploymentConfigV2.getArbitrumMainnetConfig();
        TokenConfig memory first = config.tokens[0];
        TokenConfig memory second = config.tokens[1];
        config.tokens[0] = second;
        config.tokens[1] = first;

        vm.expectRevert();
        _createProtector(config);
    }

    function test_IncreaseUserLiquidity_RevertsWhileInactive() external {
        vm.startPrank(USER);
        mainToken.approve(address(protector), ENTER_AMOUNT);
        vm.stopPrank();

        vm.expectRevert();
        vm.prank(PILOT);
        protector.increaseUserLiquidity(ENTER_AMOUNT, USER, "");
    }

    function test_IncreaseUserLiquidity_MintsLpAndUpdatesBalances() external {
        _activateProtector();

        uint256 userBalanceBefore = mainToken.balanceOf(USER);

        vm.startPrank(USER);
        mainToken.approve(address(protector), ENTER_AMOUNT);
        vm.stopPrank();

        vm.prank(PILOT);
        protector.increaseUserLiquidity(ENTER_AMOUNT, USER, "");

        (uint256 hwm, uint40 lastRegularUpdate) = protector.hwm_registry(USER);

        assertEq(lpToken.balanceOf(USER), ENTER_AMOUNT);
        assertEq(lpToken.totalSupply(), ENTER_AMOUNT);
        assertEq(mainToken.balanceOf(USER), userBalanceBefore - ENTER_AMOUNT);
        assertEq(mainToken.balanceOf(address(protector)), ENTER_AMOUNT);
        assertEq(protector.getMainTokenTotalBalance(), int256(ENTER_AMOUNT));
        assertEq(protector.getDiscountFactor(), DISCOUNT_FACTOR_SCALE);
        assertEq(hwm, ENTER_AMOUNT);
        assertEq(lastRegularUpdate, uint40(block.timestamp));
    }

    function test_DecreaseUserLiquidity_FullExitTransfersMainTokenAndMintsFeeToPlatform() external {
        _depositForUser(USER, ENTER_AMOUNT);

        uint256 exitFee = ENTER_AMOUNT * protector.EXIT_FEE() / FEE_SCALE;
        uint256 expectedUserReceived = ENTER_AMOUNT - exitFee;

        vm.prank(PILOT);
        protector.decreaseUserLiquidity(POINTS_SCALE, USER);

        assertEq(lpToken.balanceOf(USER), 0);
        assertEq(lpToken.balanceOf(PLATFORM), exitFee);
        assertEq(lpToken.totalSupply(), exitFee);
        assertEq(mainToken.balanceOf(USER), START_BALANCE - ENTER_AMOUNT + expectedUserReceived);
        assertEq(mainToken.balanceOf(address(protector)), exitFee);
        assertEq(protector.getMainTokenTotalBalance(), int256(exitFee));
    }

    function test_ToggleActiveState_DeactivatesContract() external {
        _depositForUser(USER, ENTER_AMOUNT);

        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");

        vm.expectRevert();
        vm.prank(USER);
        protector.requestUserLiquidityDecrease(POINTS_SCALE);
    }

    function test_ToggleWhitelisted_RevertsWithInvalidSignature() external {
        Config memory config = _buildConfigWithSigningKeys();
        config.whitelist_enabled = true;
        ProtectorV2 whitelistProtector = _createProtector(config);
        bytes memory invalidSignature = _signDigest(SIGNING_PLATFORM_PK, bytes32(uint256(1)));

        vm.expectRevert();
        vm.prank(signingPilot);
        ProtectorExtension(payable(address(whitelistProtector))).toggleWhitelisted(USER, invalidSignature);
    }

    function test_RequestUserLiquidityDecrease_RevertsWhenPointsAreZero() external {
        _depositForUser(USER, ENTER_AMOUNT);

        vm.prank(USER);
        vm.expectRevert(bytes("E_31"));
        protector.requestUserLiquidityDecrease(0);
    }

    function test_RequestUserLiquidityDecrease_RevertsWhenPointsExceedScale() external {
        _depositForUser(USER, ENTER_AMOUNT);

        vm.prank(USER);
        vm.expectRevert(bytes("E_31"));
        protector.requestUserLiquidityDecrease(POINTS_SCALE + 1);
    }

    function test_RequestUserLiquidityDecrease_RevertsWhenUserHasNoLp() external {
        _activateProtector();

        vm.prank(USER);
        vm.expectRevert(bytes("E_30"));
        protector.requestUserLiquidityDecrease(POINTS_SCALE / 2);
    }

    function test_RequestUserLiquidityDecrease_CompletesImmediatelyWhenFullyLiquid() external {
        _depositForUser(USER, ENTER_AMOUNT);
        uint256 userMainBalanceBefore = mainToken.balanceOf(USER);
        uint256 userLpBalanceBefore = lpToken.balanceOf(USER);
        uint256 expectedLpAmount = userLpBalanceBefore;
        uint256 expectedExitFee = expectedLpAmount * protector.EXIT_FEE() / FEE_SCALE;
        uint256 expectedTransfer = expectedLpAmount - expectedExitFee;

        vm.prank(USER);
        protector.requestUserLiquidityDecrease(POINTS_SCALE);

        assertEq(mainToken.balanceOf(USER), userMainBalanceBefore + expectedTransfer);
        assertEq(lpToken.balanceOf(USER), 0);
        assertEq(lpToken.balanceOf(PLATFORM), expectedExitFee);
    }

    function test_DecreaseUserLiquidity_TransfersAmountUsingDiscountFactor() external {
        Config memory config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.hwm_fee = 0;

        ProtectorV2 customProtector = _createProtector(config);
        IERC20Extended customMainToken = customProtector.MAIN_TOKEN();
        LpToken customLpToken = customProtector.LP_TOKEN();
        deal(address(customMainToken), USER, START_BALANCE);

        _depositForUserIntoProtector(customProtector, customMainToken, USER, ENTER_AMOUNT);
        deal(address(customMainToken), address(customProtector), ENTER_AMOUNT);

        uint256 discountFactor = customProtector.getDiscountFactor();
        uint256 expectedLpAmount = ENTER_AMOUNT / 2;
        uint256 expectedExitFee = expectedLpAmount * customProtector.EXIT_FEE() / FEE_SCALE;
        uint256 expectedTransfer =
            (expectedLpAmount - expectedExitFee) * discountFactor / DISCOUNT_FACTOR_SCALE;
        uint256 userMainBalanceBefore = customMainToken.balanceOf(USER);

        vm.prank(PILOT);
        customProtector.decreaseUserLiquidity(POINTS_SCALE / 2, USER);

        assertEq(customMainToken.balanceOf(USER), userMainBalanceBefore + expectedTransfer);
        assertEq(customLpToken.balanceOf(PLATFORM), expectedExitFee);
    }

    function test_DecreaseUserLiquidity_ExitsAfterActionLockExpires() external {
        Config memory config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.action_lock_seconds = 10 minutes;

        ProtectorV2 lockedProtector = _createProtector(config);
        IERC20Extended lockedMainToken = lockedProtector.MAIN_TOKEN();
        deal(address(lockedMainToken), USER, START_BALANCE);
        _depositForUserIntoProtector(lockedProtector, lockedMainToken, USER, ENTER_AMOUNT);
        uint256 userMainBalanceBefore = lockedMainToken.balanceOf(USER);

        vm.prank(PILOT);
        lockedProtector.performMultipleActions(new ProtocolAction[](0), "");
        vm.warp(block.timestamp + 10 minutes);

        vm.prank(PILOT);
        lockedProtector.decreaseUserLiquidity(POINTS_SCALE, USER);

        assertEq(lockedProtector.LP_TOKEN().balanceOf(USER), 0);
        assertGt(lockedMainToken.balanceOf(USER), userMainBalanceBefore);
    }

    function test_LiftActionLock_OpensExitRightAfterAction() external {
        Config memory config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.action_lock_seconds = 10 minutes;

        ProtectorV2 lockedProtector = _createProtector(config);
        IERC20Extended lockedMainToken = lockedProtector.MAIN_TOKEN();
        deal(address(lockedMainToken), USER, START_BALANCE);
        _depositForUserIntoProtector(lockedProtector, lockedMainToken, USER, ENTER_AMOUNT);
        uint256 userMainBalanceBefore = lockedMainToken.balanceOf(USER);

        vm.prank(PILOT);
        lockedProtector.performMultipleActions(new ProtocolAction[](0), "");
        vm.prank(PLATFORM);
        ProtectorExtension(payable(address(lockedProtector))).liftActionLock();

        vm.prank(PILOT);
        lockedProtector.decreaseUserLiquidity(POINTS_SCALE, USER);

        assertEq(lockedProtector.LP_TOKEN().balanceOf(USER), 0);
        assertGt(lockedMainToken.balanceOf(USER), userMainBalanceBefore);
    }

    function test_LiftActionLock_PilotOpensExitAfterPlatformAction() external {
        Config memory config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.action_lock_seconds = 10 minutes;

        ProtectorV2 lockedProtector = _createProtector(config);
        IERC20Extended lockedMainToken = lockedProtector.MAIN_TOKEN();
        deal(address(lockedMainToken), USER, START_BALANCE);
        _depositForUserIntoProtector(lockedProtector, lockedMainToken, USER, ENTER_AMOUNT);
        uint256 userMainBalanceBefore = lockedMainToken.balanceOf(USER);

        vm.prank(PLATFORM);
        lockedProtector.performMultipleActions(new ProtocolAction[](0), "");
        vm.prank(PILOT);
        ProtectorExtension(payable(address(lockedProtector))).liftActionLock();

        vm.prank(PLATFORM);
        lockedProtector.decreaseUserLiquidity(POINTS_SCALE, USER);

        assertEq(lockedProtector.LP_TOKEN().balanceOf(USER), 0);
        assertGt(lockedMainToken.balanceOf(USER), userMainBalanceBefore);
    }

    function test_ChargeRegularHWMFees_MintsFeesAfterProfit() external {
        _depositForUser(USER, ENTER_AMOUNT);
        deal(address(mainToken), address(protector), ENTER_AMOUNT + 0.1 ether);

        (uint256 hwmBefore,) = protector.hwm_registry(USER);

        address[] memory users = new address[](1);
        users[0] = USER;

        vm.warp(block.timestamp + protector.REGULAR_HWM_FEE_COOLDOWN());

        vm.prank(PILOT);
        protector.chargeRegularHWMFees(users);

        (uint256 hwmAfter, uint40 lastRegularUpdate) = protector.hwm_registry(USER);

        assertGt(hwmAfter, hwmBefore);
        assertEq(lastRegularUpdate, uint40(block.timestamp));
        assertGt(lpToken.balanceOf(PILOT), 0);
        assertGt(lpToken.balanceOf(PLATFORM), 0);
    }

    function test_ReplaceCounterpart_ReplacesPilot() external {
        Config memory config = _buildConfigWithSigningKeys();
        ProtectorV2 signingProtector = _createProtector(config);
        address newPilot = makeAddr("newPilot");
        bytes32 salt = keccak256("pilot replacement salt");
        bytes32 replacementHash = keccak256(abi.encode(newPilot, salt));

        vm.prank(signingPilot);
        ProtectorExtension(payable(address(signingProtector))).setReplacementHash(replacementHash);
        vm.prank(signingPlatform);
        ProtectorExtension(payable(address(signingProtector))).replaceCounterpart(newPilot, salt);

        assertEq(signingProtector.pilot(), newPilot);
        assertEq(signingProtector.platform(), signingPlatform);
    }

    function test_ReplaceCounterpart_ReplacesPilotWithHashFromConfig() external {
        address newPilot = makeAddr("newPilot");
        bytes32 salt = keccak256("pilot replacement salt");
        Config memory config = _buildConfigWithSigningKeys();
        config.pilot_replacement_hash = keccak256(abi.encode(newPilot, salt));
        ProtectorV2 signingProtector = _createProtector(config);

        vm.prank(signingPlatform);
        ProtectorExtension(payable(address(signingProtector))).replaceCounterpart(newPilot, salt);

        assertEq(signingProtector.pilot(), newPilot);
        assertEq(signingProtector.platform(), signingPlatform);
    }

    function test_ReplaceCounterpart_ReplacesPlatform() external {
        Config memory config = _buildConfigWithSigningKeys();
        ProtectorV2 signingProtector = _createProtector(config);
        address newPlatform = makeAddr("newPlatform");
        bytes32 salt = keccak256("platform replacement salt");
        bytes32 replacementHash = keccak256(abi.encode(newPlatform, salt));

        vm.prank(signingPlatform);
        ProtectorExtension(payable(address(signingProtector))).setReplacementHash(replacementHash);
        vm.prank(signingPilot);
        ProtectorExtension(payable(address(signingProtector))).replaceCounterpart(newPlatform, salt);

        assertEq(signingProtector.platform(), newPlatform);
        assertEq(signingProtector.pilot(), signingPilot);
    }

    function test_ReplaceCounterpart_ReplacesSafePilotAfterOwnerChange() external {
        address[] memory owners = new address[](3);
        owners[0] = vm.addr(SAFE_OWNER_1_PK);
        owners[1] = vm.addr(SAFE_OWNER_2_PK);
        owners[2] = vm.addr(SAFE_OWNER_3_PK);
        address safe = ISafeProxyFactoryTest(SAFE_PROXY_FACTORY).createProxyWithNonce(
            SAFE_L2_SINGLETON,
            abi.encodeCall(ISafeTest.setup, (owners, 2, address(0), "", SAFE_FALLBACK_HANDLER, address(0), 0, payable(address(0)))),
            0
        );

        Config memory config = _buildConfigWithSigningKeys();
        config.pilot = safe;
        ProtectorV2 signingProtector = _createProtector(config);
        address newPilot = makeAddr("newPilot");
        bytes32 salt = keccak256("pilot replacement salt");
        bytes32 replacementHash = keccak256(abi.encode(newPilot, salt));

        vm.prank(safe);
        ProtectorExtension(payable(address(signingProtector))).setReplacementHash(replacementHash);

        bytes memory swapOwnerData = abi.encodeCall(ISafeTest.swapOwner, (address(1), owners[0], makeAddr("newSafeOwner")));
        bytes32 safeTxHash = ISafeTest(safe).getTransactionHash(
            safe, 0, swapOwnerData, 0, 0, 0, 0, address(0), address(0), 0
        );
        (uint8 v1, bytes32 r1, bytes32 s1) = vm.sign(SAFE_OWNER_1_PK, safeTxHash);
        (uint8 v2, bytes32 r2, bytes32 s2) = vm.sign(SAFE_OWNER_2_PK, safeTxHash);
        // Safe requires owner signatures sorted by owner address
        bytes memory safeTxSignatures = owners[0] < owners[1]
            ? abi.encodePacked(r1, s1, v1, r2, s2, v2)
            : abi.encodePacked(r2, s2, v2, r1, s1, v1);
        ISafeTest(safe).execTransaction(
            safe, 0, swapOwnerData, 0, 0, 0, 0, address(0), payable(address(0)), safeTxSignatures
        );
        assertFalse(ISafeTest(safe).isOwner(owners[0]));

        vm.prank(signingPlatform);
        ProtectorExtension(payable(address(signingProtector))).replaceCounterpart(newPilot, salt);

        assertEq(signingProtector.pilot(), newPilot);
        assertEq(signingProtector.platform(), signingPlatform);
    }

    function test_GetTokenAndTokenIndex_ReturnConfiguredValues() external view {
        TokenConfig memory token0 = protector.getToken(0);
        TokenConfig memory token1 = protector.getToken(1);

        assertEq(address(token0.token), address(mainToken));
        assertEq(_getTokenIndex(protector, mainToken), 0);
        assertEq(_getTokenIndex(protector, token1.token), 1);
        assertEq(_getTokenIndex(protector, IERC20Extended(address(0x1234))), 255);
    }

    function test_GetTokensInfo_ReturnsTokensAndPrices() external {
        (IERC20Extended[] memory allTokens, uint256[] memory noPrices, TokenConfig[] memory noConfig) =
            protector.getTokensInfo(false, false, false);
        (IERC20Extended[] memory configuredTokens, uint256[] memory prices, TokenConfig[] memory configuredTokenData) =
            protector.getTokensInfo(true, true, false);

        assertEq(allTokens.length, 2);
        assertEq(noPrices.length, 0);
        assertEq(noConfig.length, 0);
        assertEq(configuredTokens.length, 2);
        assertEq(configuredTokenData.length, 2);
        assertEq(address(configuredTokens[0]), address(mainToken));
        assertEq(address(configuredTokenData[0].token), address(mainToken));
        assertEq(prices.length, 2);
        assertGt(prices[0], 0);
    }

    function test_GetTokensInfo_ReturnsConfigsWithoutPrices() external view {
        (IERC20Extended[] memory tokens, uint256[] memory prices, TokenConfig[] memory configs) =
            protector.getTokensInfo(false, true, false);

        assertEq(tokens.length, 2);
        assertEq(prices.length, 0);
        assertEq(configs.length, 2);
        for (uint8 i; i < configs.length; i++) {
            TokenConfig memory expected = protector.getToken(i);
            assertEq(address(configs[i].token), address(expected.token));
            assertEq(address(configs[i].price_feed), address(expected.price_feed));
            assertEq(configs[i].token_decimals, expected.token_decimals);
            assertEq(configs[i].heartbeat_minutes, expected.heartbeat_minutes);
        }
    }

    function test_RequestUserLiquidityDecrease_EmitsEventWhenStrategyIsNotFullyLiquid() external {
        _depositForUser(USER, ENTER_AMOUNT);
        IERC20Extended usdc = protector.getToken(protector.USDC_INDEX()).token;
        uint256 userLpBalanceBefore = lpToken.balanceOf(USER);

        deal(address(usdc), address(protector), 1e6);

        vm.expectEmit(true, false, false, true);
        emit DecreaseRequested(USER, POINTS_SCALE / 2);

        vm.prank(USER);
        protector.requestUserLiquidityDecrease(POINTS_SCALE / 2);

        assertEq(lpToken.balanceOf(USER), userLpBalanceBefore);
    }

    function test_RequestUserLiquidityDecrease_EmitsEventDuringActionLock() external {
        Config memory config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.action_lock_seconds = 10 minutes;

        ProtectorV2 lockedProtector = _createProtector(config);
        IERC20Extended lockedMainToken = lockedProtector.MAIN_TOKEN();
        deal(address(lockedMainToken), USER, START_BALANCE);
        _depositForUserIntoProtector(lockedProtector, lockedMainToken, USER, ENTER_AMOUNT);
        uint256 userLpBalanceBefore = lockedProtector.LP_TOKEN().balanceOf(USER);

        vm.prank(PILOT);
        lockedProtector.performMultipleActions(new ProtocolAction[](0), "");

        vm.expectEmit(true, false, false, true);
        emit DecreaseRequested(USER, POINTS_SCALE);

        vm.prank(USER);
        lockedProtector.requestUserLiquidityDecrease(POINTS_SCALE);

        assertEq(lockedProtector.LP_TOKEN().balanceOf(USER), userLpBalanceBefore);
    }

    function test_ConvertToMainToken_ConvertsUsdTokenToUsdMainToken() external {
        MockERC20ExtendedTest weth = new MockERC20ExtendedTest("Wrapped Ether", "WETH", 18);
        MockERC20ExtendedTest mainUsdToken = new MockERC20ExtendedTest("Main USD", "mUSD", 18);
        MockERC20ExtendedTest usdToken = new MockERC20ExtendedTest("USD Token", "USDC", 6);
        MockChainlinkAggregatorTest wethUsdFeed = new MockChainlinkAggregatorTest(3e8, 8);
        MockChainlinkAggregatorTest mainUsdFeed = new MockChainlinkAggregatorTest(4e8, 8);
        MockChainlinkAggregatorTest usdFeed = new MockChainlinkAggregatorTest(2e8, 8);

        TokenConfig[] memory tokens = new TokenConfig[](3);
        tokens[0] = _buildTokenConfig(weth, wethUsdFeed, true);
        tokens[1] = _buildTokenConfig(mainUsdToken, mainUsdFeed, true);
        tokens[2] = _buildTokenConfig(usdToken, usdFeed, true);

        ProtectorV2HarnessTest harness = _createProtectorHarness(_buildHarnessConfig(tokens, mainUsdToken, weth));
        uint8 usdTokenIndex = _getTokenIndex(harness, usdToken);

        assertEq(harness.exposedConvertToMainToken(usdTokenIndex, 3e6), 1.5 ether);
    }

    function test_ConvertToMainToken_ConvertsUsdTokenToEthDenominatedMainToken() external {
        MockERC20ExtendedTest weth = new MockERC20ExtendedTest("Wrapped Ether", "WETH", 18);
        MockERC20ExtendedTest mainEthToken = new MockERC20ExtendedTest("Main ETH", "mETH", 18);
        MockERC20ExtendedTest usdToken = new MockERC20ExtendedTest("USD Token", "USDC", 6);
        MockChainlinkAggregatorTest wethUsdFeed = new MockChainlinkAggregatorTest(3e8, 8);
        MockChainlinkAggregatorTest mainEthFeed = new MockChainlinkAggregatorTest(1e8, 8);
        MockChainlinkAggregatorTest usdFeed = new MockChainlinkAggregatorTest(2e8, 8);

        TokenConfig[] memory tokens = new TokenConfig[](3);
        tokens[0] = _buildTokenConfig(weth, wethUsdFeed, true);
        tokens[1] = _buildTokenConfig(mainEthToken, mainEthFeed, false);
        tokens[2] = _buildTokenConfig(usdToken, usdFeed, true);

        ProtectorV2HarnessTest harness = _createProtectorHarness(_buildHarnessConfig(tokens, mainEthToken, weth));
        uint8 usdTokenIndex = _getTokenIndex(harness, usdToken);

        assertEq(harness.exposedConvertToMainToken(usdTokenIndex, 3e6), 2 ether);
    }

    function test_ConvertToMainToken_ConvertsEthDenominatedTokenToUsdMainToken() external {
        MockERC20ExtendedTest weth = new MockERC20ExtendedTest("Wrapped Ether", "WETH", 18);
        MockERC20ExtendedTest mainUsdToken = new MockERC20ExtendedTest("Main USD", "mUSD", 18);
        MockERC20ExtendedTest ethToken = new MockERC20ExtendedTest("ETH Token", "eTOK", 18);
        MockChainlinkAggregatorTest wethUsdFeed = new MockChainlinkAggregatorTest(3e8, 8);
        MockChainlinkAggregatorTest mainUsdFeed = new MockChainlinkAggregatorTest(2e8, 8);
        MockChainlinkAggregatorTest ethFeed = new MockChainlinkAggregatorTest(4e8, 8);

        TokenConfig[] memory tokens = new TokenConfig[](3);
        tokens[0] = _buildTokenConfig(weth, wethUsdFeed, true);
        tokens[1] = _buildTokenConfig(mainUsdToken, mainUsdFeed, true);
        tokens[2] = _buildTokenConfig(ethToken, ethFeed, false);

        ProtectorV2HarnessTest harness = _createProtectorHarness(_buildHarnessConfig(tokens, mainUsdToken, weth));
        uint8 ethTokenIndex = _getTokenIndex(harness, ethToken);

        assertEq(harness.exposedConvertToMainToken(ethTokenIndex, 5 ether), 30 ether);
    }

    function test_ReplaceCounterpart_RevertsForUnauthorizedCaller() external {
        Config memory config = _buildConfigWithSigningKeys();
        ProtectorV2 signingProtector = _createProtector(config);

        vm.expectRevert(bytes("E_03"));
        ProtectorExtension(payable(address(signingProtector))).replaceCounterpart(makeAddr("newPlatform"), bytes32(0));
    }

    function test_OnERC721Received_ReturnsSelector() external {
        bytes4 selector = protector.onERC721Received(address(this), USER, 1, "");

        assertEq(selector, IERC721Receiver.onERC721Received.selector);
    }

    function test_InitForCCTPTransfer_SetsLpAndHwmAndSendsConfirmationHash() external {
        Config memory config = _buildConfigWithSigningKeys();
        ProtectorV2 destinationProtector = _createProtector(config);
        LpToken destinationLpToken = destinationProtector.LP_TOKEN();

        (address firstUser, address secondUser) = USER < ANOTHER_USER ? (USER, ANOTHER_USER) : (ANOTHER_USER, USER);
        address[] memory users = new address[](2);
        users[0] = firstUser;
        users[1] = secondUser;
        uint256[] memory lps = new uint256[](2);
        lps[0] = 1 ether;
        lps[1] = 2 ether;
        UserHighWaterMark[] memory hwms = new UserHighWaterMark[](2);
        hwms[0] = UserHighWaterMark({high_water_mark: 1.1 ether, last_regular_update: uint40(block.timestamp)});
        hwms[1] = UserHighWaterMark({high_water_mark: 2.2 ether, last_regular_update: uint40(block.timestamp)});

        bytes32 digest = keccak256(
            abi.encode(block.chainid, address(destinationProtector), uint256(0), BASE_CCTP_DOMAIN, users, lps, hwms)
        );
        bytes memory signature = _signDigest(SIGNING_PLATFORM_PK, digest);

        bytes32 confirmationHash = keccak256(
            abi.encode(
                config.cctp_domain,
                address(destinationProtector),
                ProtectorExtension.transferTVLViaCCTPv2AndClearData.selector
            )
        );
        confirmationHash = keccak256(abi.encode(confirmationHash, users[0], lps[0], hwms[0]));
        confirmationHash = keccak256(abi.encode(confirmationHash, users[1], lps[1], hwms[1]));

        vm.expectCall(
            address(config.cctp_message_transmitter),
            abi.encodeCall(
                ICCTPMessageTransmitterV2.sendMessage,
                (
                    BASE_CCTP_DOMAIN,
                    bytes32(uint256(uint160(address(destinationProtector)))),
                    bytes32(0),
                    CCTP_STANDARD_TRANSFER_FINALITY,
                    bytes.concat(confirmationHash)
                )
            )
        );

        vm.prank(signingPilot);
        ProtectorExtension(payable(address(destinationProtector))).initForCCTPTransfer(BASE_CCTP_DOMAIN, users, lps, hwms, signature);

        (uint256 firstHwm, uint40 firstLastRegularUpdate) = destinationProtector.hwm_registry(users[0]);
        (uint256 secondHwm, uint40 secondLastRegularUpdate) = destinationProtector.hwm_registry(users[1]);

        assertEq(destinationLpToken.balanceOf(users[0]), 1 ether);
        assertEq(destinationLpToken.balanceOf(users[1]), 2 ether);
        assertEq(destinationLpToken.totalSupply(), 3 ether);
        assertEq(firstHwm, 1.1 ether);
        assertEq(firstLastRegularUpdate, uint40(block.timestamp));
        assertEq(secondHwm, 2.2 ether);
        assertEq(secondLastRegularUpdate, uint40(block.timestamp));
        assertEq(destinationProtector.state(), 1);
    }

    function test_TransferTVLViaCCTPv2AndClearData_BurnsLpAndUsdcAfterConfirmation() external {
        Config memory config = _buildConfigWithSigningKeys();
        ProtectorV2 sourceProtector = _createProtector(config);
        LpToken sourceLpToken = sourceProtector.LP_TOKEN();
        IERC20Extended usdc = config.usdc;
        uint256 usdcAmount = 5_000e6;
        uint256 maxFee = 0;
        uint256 deadline = block.timestamp + 1 hours;

        vm.prank(signingPilot);
        ProtectorExtension(payable(address(sourceProtector))).toggleActiveState("");

        vm.prank(USER);
        mainToken.approve(address(sourceProtector), ENTER_AMOUNT);
        vm.prank(signingPilot);
        sourceProtector.increaseUserLiquidity(ENTER_AMOUNT, USER, "");

        vm.prank(ANOTHER_USER);
        mainToken.approve(address(sourceProtector), ENTER_AMOUNT);
        vm.prank(signingPilot);
        sourceProtector.increaseUserLiquidity(ENTER_AMOUNT, ANOTHER_USER, "");

        deal(address(mainToken), address(sourceProtector), 0);
        deal(address(usdc), address(sourceProtector), usdcAmount);

        vm.prank(signingPilot);
        ProtectorExtension(payable(address(sourceProtector))).toggleActiveState("");

        (address firstUser, address secondUser) = USER < ANOTHER_USER ? (USER, ANOTHER_USER) : (ANOTHER_USER, USER);
        address[] memory users = new address[](2);
        users[0] = firstUser;
        users[1] = secondUser;

        (uint256 firstHwm, uint40 firstLastRegularUpdate) = sourceProtector.hwm_registry(users[0]);
        (uint256 secondHwm, uint40 secondLastRegularUpdate) = sourceProtector.hwm_registry(users[1]);
        bytes32 confirmationHash = keccak256(
            abi.encode(
                BASE_CCTP_DOMAIN,
                address(sourceProtector),
                ProtectorExtension.transferTVLViaCCTPv2AndClearData.selector
            )
        );
        confirmationHash = keccak256(
            abi.encode(
                confirmationHash,
                users[0],
                sourceLpToken.balanceOf(users[0]),
                UserHighWaterMark(firstHwm, firstLastRegularUpdate)
            )
        );
        confirmationHash = keccak256(
            abi.encode(
                confirmationHash,
                users[1],
                sourceLpToken.balanceOf(users[1]),
                UserHighWaterMark(secondHwm, secondLastRegularUpdate)
            )
        );

        vm.prank(address(config.cctp_message_transmitter));
        bool received = ProtectorExtension(payable(address(sourceProtector))).handleReceiveFinalizedMessage(
            BASE_CCTP_DOMAIN,
            bytes32(uint256(uint160(address(sourceProtector)))),
            CCTP_STANDARD_TRANSFER_FINALITY,
            abi.encode(confirmationHash)
        );

        bytes32 digest = keccak256(
            abi.encode(
                BASE_CCTP_DOMAIN,
                address(sourceProtector),
                ProtectorExtension.transferTVLViaCCTPv2AndClearData.selector,
                maxFee,
                deadline
            )
        );
        bytes memory signature = _signDigest(SIGNING_PLATFORM_PK, digest);

        vm.expectCall(
            address(config.cctp_token_messenger),
            abi.encodeCall(
                ICCTPTokenMessengerV2.depositForBurn,
                (
                    usdcAmount,
                    BASE_CCTP_DOMAIN,
                    bytes32(uint256(uint160(address(sourceProtector)))),
                    address(usdc),
                    bytes32(0),
                    maxFee,
                    CCTP_STANDARD_TRANSFER_FINALITY
                )
            )
        );
        vm.expectEmit(address(sourceProtector));
        emit CCTPTransferred(BASE_CCTP_DOMAIN);

        vm.prank(signingPilot);
        ProtectorExtension(payable(address(sourceProtector))).transferTVLViaCCTPv2AndClearData(
            BASE_CCTP_DOMAIN, users, maxFee, deadline, signature
        );

        assertTrue(received);
        assertEq(sourceLpToken.balanceOf(users[0]), 0);
        assertEq(sourceLpToken.balanceOf(users[1]), 0);
        assertEq(sourceLpToken.totalSupply(), 0);
        assertEq(usdc.balanceOf(address(sourceProtector)), 0);
    }

    function test_TransferTVLViaCCTPv2AndClearData_SendsIncentivesWithoutLp() external {
        Config memory config = _buildConfigWithSigningKeys();
        ProtectorV2 incentivesProtector = _createProtector(config);
        IERC20Extended usdc = config.usdc;
        uint256 usdcAmount = 1_000e6;
        uint256 maxFee = 0;
        uint256 deadline = block.timestamp + 1 hours;

        deal(address(usdc), address(incentivesProtector), usdcAmount);

        bytes32 digest = keccak256(
            abi.encode(
                BASE_CCTP_DOMAIN,
                address(incentivesProtector),
                ProtectorExtension.transferTVLViaCCTPv2AndClearData.selector,
                maxFee,
                deadline
            )
        );
        bytes memory signature = _signDigest(SIGNING_PLATFORM_PK, digest);

        vm.expectCall(
            address(config.cctp_token_messenger),
            abi.encodeCall(
                ICCTPTokenMessengerV2.depositForBurn,
                (
                    usdcAmount,
                    BASE_CCTP_DOMAIN,
                    bytes32(uint256(uint160(address(incentivesProtector)))),
                    address(usdc),
                    bytes32(0),
                    maxFee,
                    CCTP_STANDARD_TRANSFER_FINALITY
                )
            )
        );

        vm.prank(signingPilot);
        ProtectorExtension(payable(address(incentivesProtector))).transferTVLViaCCTPv2AndClearData(
            BASE_CCTP_DOMAIN, new address[](0), maxFee, deadline, signature
        );

        assertEq(usdc.balanceOf(address(incentivesProtector)), 0);
        assertEq(incentivesProtector.LP_TOKEN().totalSupply(), 0);
    }

    function _depositForUser(address user, uint256 amount) internal {
        _depositForUserIntoProtector(protector, mainToken, user, amount);
    }

    function _activateProtector() internal {
        _activateProtectorInstance(protector);
    }

    function _setProtocolData(ProtectorV2 targetProtector, bytes memory data) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = ProtocolAction({
            reader_index: 0,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(uint8(0)), data),
            relative_amount_slot_indexes: new bytes(0)
        });

        vm.prank(PILOT);
        targetProtector.performMultipleActions(actions, new bytes(0));
    }

    function _signDigest(uint256 privateKey, bytes32 digest) internal returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privateKey, _confirmationHash(digest));
        return abi.encodePacked(r, s, v);
    }

    function _confirmationHash(bytes32 digest) internal pure returns (bytes32) {
        return MessageHashUtils.toTypedDataHash(
            PROTECTOR_DOMAIN_SEPARATOR, keccak256(abi.encode(PROTECTOR_CONFIRMATION_TYPEHASH, digest))
        );
    }

    function _buildConfigWithSigningKeys() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getArbitrumMainnetConfig();
        config.pilot = signingPilot;
        config.platform = signingPlatform;
    }

    function _extractBaseTokens(TokenConfig[] memory tokens) internal pure returns (IERC20Extended[] memory baseTokens) {
        baseTokens = new IERC20Extended[](tokens.length);
        for (uint256 i = 0; i < tokens.length; i++) {
            baseTokens[i] = tokens[i].token;
        }
    }

    function _createProtector(Config memory config) internal returns (ProtectorV2) {
        return new ProtectorV2(config);
    }

    function _createProtectorHarness(Config memory config) internal returns (ProtectorV2HarnessTest) {
        return new ProtectorV2HarnessTest(config);
    }

    function _getTokenIndex(ProtectorV2 targetProtector, IERC20Extended token) internal view returns (uint8) {
        uint8 tokenCount = targetProtector.TOKEN_COUNT();
        for (uint8 i = 0; i < tokenCount; i++) {
            if (address(targetProtector.getToken(i).token) == address(token)) return i;
        }
        return type(uint8).max;
    }

    function _activateProtectorInstance(ProtectorV2 targetProtector) internal {
        if (targetProtector.state() == 0) {
            vm.prank(PILOT);
            ProtectorExtension(payable(address(targetProtector))).toggleActiveState("");
        }
    }

    function _depositForUserIntoProtector(
        ProtectorV2 targetProtector,
        IERC20Extended targetMainToken,
        address user,
        uint256 amount
    ) internal {
        _activateProtectorInstance(targetProtector);

        vm.startPrank(user);
        targetMainToken.approve(address(targetProtector), amount);
        vm.stopPrank();

        vm.prank(PILOT);
        targetProtector.increaseUserLiquidity(amount, user, "");
    }

    function _buildTokenConfig(
        IERC20Extended token,
        IChainlinkAggregator priceFeed,
        bool isUsdDenominated
    ) internal view returns (TokenConfig memory) {
        return TokenConfig({
            token: token,
            token_decimals: token.decimals(),
            price_feed: priceFeed,
            heartbeat_minutes: 1 days / 60,
            feed_decimals: priceFeed.decimals(),
            is_usd_denominated: isUsdDenominated,
            is_synthetic: false
        });
    }

    function _buildHarnessConfig(
        TokenConfig[] memory tokens,
        IERC20Extended mainToken_,
        IERC20Extended weth_
    ) internal view returns (Config memory config) {
        _sortTokenConfigs(tokens);
        config = Config({
            pilot: PILOT,
            platform: PLATFORM,
            pilot_replacement_hash: bytes32(0),
            platform_replacement_hash: bytes32(0),
            main_token: mainToken_,
            whitelist_enabled: false,
            accumulated_decrease_expiry_seconds: 1 days,
            accumulated_decrease_limit: 5e16,
            action_balance_delta_limit: 1e16,
            action_balance_rounding_limit: 1e15,
            max_mt_total_tvl: type(uint256).max,
            hwm_fee: 0,
            hwm_fee_proportion: 5_000,
            exit_fee: 0,
            entry_fee: 0,
            regular_hwm_fee_cooldown_seconds: 30 days,
            action_lock_seconds: 1,
            tokens: tokens,
            protocol_readers: new IProtocolReaderV2[](0),
            aux_reader_index: 0,
            contract_permissions: new bytes32[](0),
            sequencer_feed_address: IChainlinkAggregator(address(0)),
            native_wrapper: weth_,
            weth: weth_,
            usdc: tokens[0].token,
            cctp_token_messenger: ICCTPTokenMessengerV2(address(0)),
            cctp_message_transmitter: ICCTPMessageTransmitterV2(address(0)),
            cctp_domain: 0
        });
    }

    function _sortTokenConfigs(TokenConfig[] memory tokens) internal pure {
        uint256 length = tokens.length;
        for (uint256 i = 0; i < length; i++) {
            for (uint256 j = i + 1; j < length; j++) {
                if (address(tokens[j].token) < address(tokens[i].token)) {
                    TokenConfig memory tmp = tokens[i];
                    tokens[i] = tokens[j];
                    tokens[j] = tmp;
                }
            }
        }
    }
}
