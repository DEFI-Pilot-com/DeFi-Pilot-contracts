// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Config, ProtectorV2, ProtectorExtension, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {LpToken} from "../../../src/LpToken.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {ProdReader1DeploymentConfig} from "../../../script/deploy/ProdReader1DeploymentConfig.sol";
import {DeploymentConfigV2} from "../../../script/deploy/DeploymentConfigV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

interface ICoreAaveDataProvider {
    function getReserveTokensAddresses(address asset) external view returns (address, address, address);
}

interface ICircleMessageTransmitterV2 {
    function localDomain() external view returns (uint32);
    function version() external view returns (uint32);
    function attesterManager() external view returns (address);
    function enableAttester(address attester) external;
    function signatureThreshold() external view returns (uint256);
    function receiveMessage(bytes calldata message, bytes calldata attestation) external returns (bool);
}

interface ICircleTokenMessengerV2 {
    function localMessageTransmitter() external view returns (address);
    function messageBodyVersion() external view returns (uint32);
    function remoteTokenMessengers(uint32 domain) external view returns (bytes32);
}

/// @notice Shared stand of the CORE fork tests: the production ProdReader1 of the forked chain, a Protector with the
///         limits and fees of the DeploymentConfigV2 templates, a valuation of NAV that does not use the Protector
///         (balances from the tokens and from Aave, prices from Chainlink) and the core life cycle of a strategy.
abstract contract CoreForkBase is ProtectorTestBase {
    struct Coin {
        address token;
        address feed;
        bool usd;
    }

    /// @dev Aux token for the valuation: its feed chain is multiplied in order, as the registry prices it.
    struct AuxCoin {
        address token;
        address[] feeds;
        bool usd;
    }

    // ProdReader1.getLibraryInfo: "2-2 AaveLibrary", "6-6 MorphoMarketLibrary (flashLoan)"
    uint8 internal constant AAVE_INDEX = 2;
    uint8 internal constant MORPHO_FLASH_LOAN_INDEX = 6;

    uint256 internal constant DISCOUNT_FACTOR_SCALE = 1e27;
    uint256 internal constant POINTS_SCALE = 1e18;
    uint256 internal constant FEE_SCALE = 1e4;
    // DeploymentConfigV2 templates (42161, 8453, 10): fees, proportion, cooldown and limits
    uint256 internal constant HWM_FEE = 1500;
    uint256 internal constant HWM_FEE_PROPORTION = 5000;
    uint256 internal constant EXIT_FEE = 10;
    uint40 internal constant HWM_COOLDOWN = 30 days;
    // the templates set entry_fee = 0; production uses a positive one (owner decision 27), so the tests take the
    // template exit fee for it to exercise the entry-fee path
    uint256 internal constant ENTRY_FEE = 10;
    // the fork stands still while the tests warp past the 30-day HWM cooldown, so every feed of a test basket and of
    // the aux registry gets 40 days
    uint16 internal constant HEARTBEAT_MINUTES = 40 days / 60;
    uint64 internal constant FRESH_DEPLOYER_NONCE = 0x434f5245;

    // Circle CCTP V2, developers.circle.com/cctp/references/contract-addresses: the same address on Ethereum (0),
    // OP (2), Arbitrum (3), Base (6) and Polygon PoS (7)
    address internal constant CCTP_TOKEN_MESSENGER_V2 = 0x28b5a0e9C621a5BadaA536219b3a228C8168cf5d;
    address internal constant CCTP_MESSAGE_TRANSMITTER_V2 = 0x81D40F21F12A8F0E3252Bccb954D722d4c464B64;

    ProdReader1 internal reader;
    ProdReader1DeploymentConfig.ProdReader1Config internal chainConfig;
    Coin[] internal coins;
    AuxCoin[] internal auxCoins;
    address internal mainToken;
    address internal mainFeed;
    // ETH/USD of the chain for the valuation of ETH-denominated feeds: deliberately not taken from the Protector
    address internal ethUsdFeed;
    address internal wrappedNative;
    // end of the one-second action lock of the last batch sent through _batch or _emergency
    uint256 internal lockEnd;
    bool internal aaveOn;
    uint256 internal pilotKey = uint256(keccak256(abi.encodePacked("pilot")));
    uint256 internal platformKey = uint256(keccak256(abi.encodePacked("platform")));
    address internal holder = makeAddr("holder");
    address internal second = makeAddr("second holder");

    function _forkWithProductionReader(string memory rpcEnv, uint256 blockNumber) internal {
        vm.createSelectFork(vm.envString(rpcEnv), blockNumber);
        _deployProductionReader();
    }

    function _deployProductionReader() internal {
        ProdReader1DeploymentConfig.ProdReader1Config memory c =
            ProdReader1DeploymentConfig.getConfigByChainId(block.chainid);
        chainConfig = c;
        reader = new ProdReader1(
            c.aaveDataProvider,
            c.aavePool,
            c.uniswapUniversalRouter,
            c.permit2,
            c.wrappedNative,
            c.compoundConfigurator,
            c.compoundRewards,
            c.merklDistributor,
            c.morphoMarket,
            c.morphoVaultV2Factory,
            c.uniswapV2Factory,
            c.uniswapV2Router02,
            c.uniswapV3NonfungiblePositionManager,
            c.uniswapV4PositionManager,
            c.uniswapV4PoolManager,
            c.pancakeNonfungiblePositionManager,
            c.pancakeMasterChefV3,
            c.pancakeCake,
            c.pancakeUniversalRouter,
            c.pancakePermit2,
            c.aerodromeNonfungiblePositionManager,
            c.aerodromeClFactory,
            c.aerodromeNonfungiblePositionManagerV2,
            c.aerodromeClFactoryV2,
            c.aerodromeNonfungiblePositionManagerV3,
            c.aerodromeClFactoryV3,
            c.aerodromeUniversalRouter,
            c.aerodromeUniversalRouterPermit2,
            c.lifiDiamond
        );
    }

    /// @dev Limits, fees and roles as in the templates; ProdReader1 is the only reader, every slot allowed.
    ///      Chains whose native coin is ETH: the wrapped native is also the WETH of the ETH/USD bridge.
    function _config(Coin[] memory basket, address main, address weth, address usdc, address sequencer)
        internal
        returns (Config memory config)
    {
        return _config(basket, main, weth, weth, usdc, sequencer);
    }

    /// @dev Master ea0cb5ef (M11): the native coin is counted as nativeWrapper, ETH-denominated feeds are bridged
    ///      through the feed of weth; on Polygon and BSC these are two basket tokens (owner decision 190).
    function _config(
        Coin[] memory basket,
        address main,
        address nativeWrapper,
        address weth,
        address usdc,
        address sequencer
    ) internal returns (Config memory config) {
        for (uint256 i = 1; i < basket.length; i++) {
            for (uint256 j = i; j > 0 && basket[j].token < basket[j - 1].token; j--) {
                (basket[j], basket[j - 1]) = (basket[j - 1], basket[j]);
            }
        }
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(main);
        config.accumulated_decrease_expiry_seconds = 1 days;
        config.accumulated_decrease_limit = 5e16;
        config.action_balance_delta_limit = 1e16;
        config.action_balance_rounding_limit = 1e15;
        config.max_mt_total_tvl = 100_000 ether;
        config.hwm_fee = HWM_FEE;
        config.hwm_fee_proportion = HWM_FEE_PROPORTION;
        config.exit_fee = EXIT_FEE;
        config.entry_fee = ENTRY_FEE;
        config.regular_hwm_fee_cooldown_seconds = HWM_COOLDOWN;
        config.action_lock_seconds = 1;
        config.tokens = new TokenConfig[](basket.length);
        delete coins;
        delete auxCoins;
        for (uint256 i; i < basket.length; i++) {
            config.tokens[i] = TokenConfig({
                token: IERC20Extended(basket[i].token),
                token_decimals: IERC20Extended(basket[i].token).decimals(),
                price_feed: IChainlinkAggregator(basket[i].feed),
                heartbeat_minutes: HEARTBEAT_MINUTES,
                feed_decimals: IChainlinkAggregator(basket[i].feed).decimals(),
                is_usd_denominated: basket[i].usd,
                is_synthetic: false
            });
            coins.push(basket[i]);
            if (basket[i].token == main) mainFeed = basket[i].feed;
        }
        config.native_wrapper = IERC20Extended(nativeWrapper);
        config.weth = IERC20Extended(weth);
        config.usdc = IERC20Extended(usdc);
        config.sequencer_feed_address = IChainlinkAggregator(sequencer);
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        mainToken = main;
        wrappedNative = nativeWrapper;
        aaveOn = false;
    }

    /// @dev Puts the readers in ascending order, as the constructor requires; auxReader becomes the aux reader.
    function _setReaders(Config memory config, address[] memory readers, address auxReader) internal pure {
        for (uint256 i = 1; i < readers.length; i++) {
            for (uint256 j = i; j > 0 && readers[j] < readers[j - 1]; j--) {
                (readers[j], readers[j - 1]) = (readers[j - 1], readers[j]);
            }
        }
        config.protocol_readers = new IProtocolReaderV2[](readers.length);
        config.contract_permissions = new bytes32[](readers.length);
        for (uint256 i; i < readers.length; i++) {
            config.protocol_readers[i] = IProtocolReaderV2(readers[i]);
            config.contract_permissions[i] = bytes32(type(uint256).max);
            if (readers[i] == auxReader) config.aux_reader_index = uint8(i + 1);
        }
    }

    function _deploy(Config memory config) internal {
        // the default CREATE addresses of the test contract hold foreign dust on mainnet forks
        vm.setNonce(address(this), FRESH_DEPLOYER_NONCE);
        protector = new ProtectorV2(config);
        assertEq(protector.getMainTokenTotalBalance(), 0, "fresh Protector holds nothing");
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState(new bytes(0));
    }

    function _deployProtector(Coin[] memory basket, address main, address weth, address usdc, address sequencer)
        internal
    {
        _deploy(_config(basket, main, weth, usdc, sequencer));
    }

    function _deployProtector(
        Coin[] memory basket,
        address main,
        address nativeWrapper,
        address weth,
        address usdc,
        address sequencer
    ) internal {
        _deploy(_config(basket, main, nativeWrapper, weth, usdc, sequencer));
    }

    function _lp() internal view returns (LpToken) {
        return protector.LP_TOKEN();
    }

    function _readerIndex(address target) internal view returns (uint8 index) {
        while (address(protector.getProtocolReader(index)) != target) index++;
    }

    // --- independent valuation: balances from the tokens and Aave, prices from Chainlink ---

    function _aaveTokens(address token) internal view returns (address aToken, address debtToken) {
        (aToken,, debtToken) = ICoreAaveDataProvider(chainConfig.aaveDataProvider).getReserveTokensAddresses(token);
    }

    function _positionOf(address token) internal view returns (int256 amount) {
        amount = int256(IERC20Extended(token).balanceOf(address(protector)));
        if (token == wrappedNative) amount += int256(address(protector).balance);
        if (aaveOn) {
            (address aToken, address debtToken) = _aaveTokens(token);
            if (aToken != address(0)) amount += int256(IERC20Extended(aToken).balanceOf(address(protector)));
            if (debtToken != address(0)) amount -= int256(IERC20Extended(debtToken).balanceOf(address(protector)));
        }
    }

    function _price(address feed) internal view returns (uint256) {
        (, int256 answer,,,) = IChainlinkAggregator(feed).latestRoundData();
        return uint256(answer);
    }

    function _usdValue18(address token, address[] memory feeds, bool usd, uint256 amount)
        internal
        view
        returns (uint256 value)
    {
        value = Math.mulDiv(amount, 1e18, 10 ** IERC20Extended(token).decimals());
        for (uint256 i; i < feeds.length; i++) {
            value = Math.mulDiv(value, _price(feeds[i]), 10 ** IChainlinkAggregator(feeds[i]).decimals());
        }
        if (!usd) value = Math.mulDiv(value, _price(ethUsdFeed), 10 ** IChainlinkAggregator(ethUsdFeed).decimals());
    }

    function _toMain(uint256 usd18) internal view returns (uint256) {
        uint256 mainUnitUsd18 = Math.mulDiv(_price(mainFeed), 1e18, 10 ** IChainlinkAggregator(mainFeed).decimals());
        return Math.mulDiv(usd18, 10 ** IERC20Extended(mainToken).decimals(), mainUnitUsd18);
    }

    function _mainValue(Coin memory coin, uint256 amount) internal view returns (uint256) {
        if (coin.token == mainToken) return amount;
        address[] memory feeds = new address[](1);
        feeds[0] = coin.feed;
        return _toMain(_usdValue18(coin.token, feeds, coin.usd, amount));
    }

    function _auxValue(AuxCoin memory coin, uint256 amount) internal view returns (uint256) {
        return _toMain(_usdValue18(coin.token, coin.feeds, coin.usd, amount));
    }

    function _expectedNav() internal view returns (int256 nav) {
        for (uint256 i; i < coins.length; i++) {
            int256 amount = _positionOf(coins[i].token);
            if (amount >= 0) nav += int256(_mainValue(coins[i], uint256(amount)));
            else nav -= int256(_mainValue(coins[i], uint256(-amount)));
        }
        for (uint256 i; i < auxCoins.length; i++) {
            int256 amount = _positionOf(auxCoins[i].token);
            if (amount >= 0) nav += int256(_auxValue(auxCoins[i], uint256(amount)));
            else nav -= int256(_auxValue(auxCoins[i], uint256(-amount)));
        }
    }

    function _assertNav(string memory step) internal view {
        // each token is converted by its own floor division on each side: the sums differ by at most 2 units a token
        assertApproxEqAbs(
            protector.getMainTokenTotalBalance(), _expectedNav(), 2 * (coins.length + auxCoins.length) + 1, step
        );
    }

    /// @dev A Protector that holds only its main token (wallet and Aave) has an exact NAV: no price is involved.
    function _assertNavExact(string memory step) internal view {
        assertEq(protector.getMainTokenTotalBalance(), _expectedNav(), step);
    }

    function _expectedDiscountFactor() internal view returns (uint256) {
        uint256 supply = _lp().totalSupply();
        if (supply == 0) return DISCOUNT_FACTOR_SCALE;
        int256 nav = _expectedNav();
        return nav <= 0 ? 0 : uint256(nav) * DISCOUNT_FACTOR_SCALE / supply;
    }

    // --- batches and signatures ---

    function _action(uint8 readerIndex, uint8 contractIndex, bytes memory data, address approveToken, uint256 amount)
        internal
        pure
        returns (ProtocolAction memory action)
    {
        action.reader_index = readerIndex;
        action.contract_index = contractIndex;
        action.data = data;
        action.relative_amount_slot_indexes = new bytes(0);
        action.approved_tokens = new IERC20Extended[](approveToken == address(0) ? 0 : 1);
        action.approved_amounts = new uint256[](approveToken == address(0) ? 0 : 1);
        if (approveToken != address(0)) {
            action.approved_tokens[0] = IERC20Extended(approveToken);
            action.approved_amounts[0] = amount;
        }
    }

    function _activate(uint8 readerIndex, uint8 contractIndex, bytes memory readerData)
        internal
        pure
        returns (ProtocolAction memory action)
    {
        action = _activateContract(contractIndex, readerData);
        action.reader_index = readerIndex;
    }

    function _aaveSupply(address token, uint256 amount) internal view returns (ProtocolAction memory) {
        bytes memory data = abi.encodeWithSignature(
            "supply(address,uint256,address,uint16)", token, amount, address(protector), uint16(0)
        );
        return _action(_readerIndex(address(reader)), AAVE_INDEX, data, token, amount);
    }

    function _aaveWithdraw(address token, uint256 amount) internal view returns (ProtocolAction memory) {
        bytes memory data =
            abi.encodeWithSignature("withdraw(address,uint256,address)", token, amount, address(protector));
        return _action(_readerIndex(address(reader)), AAVE_INDEX, data, address(0), 0);
    }

    function _run(ProtocolAction memory action) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = action;
        _batch(actions);
    }

    function _batch(ProtocolAction[] memory actions) internal {
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        lockEnd = vm.getBlockTimestamp() + 1;
    }

    /// @dev Every batch starts the action lock, at least one second since master 705b0111. Entry and exit helpers wait
    ///      out what is left of it first, so they are refused only for the reason a test checks; time moves only while
    ///      the lock is on, so the exact balance checks right after a batch see the same block as before the lock existed.
    function _waitLock() internal {
        if (vm.getBlockTimestamp() < lockEnd) vm.warp(lockEnd);
    }

    /// @dev Platform confirmation (with the current nonce) of a call the pilot sends, given its call hash.
    function _platformSignature(bytes32 callHash) internal view returns (bytes memory) {
        return ConfirmationSignatures.signConfirmationWithNonce(platformKey, protector, callHash);
    }

    function _emergency(ProtocolAction[] memory actions) internal {
        bytes memory signature =
            _platformSignature(keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions)));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);
        lockEnd = vm.getBlockTimestamp() + 1;
    }

    function _pause() internal {
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState(new bytes(0));
    }

    function _reactivate() internal {
        bytes memory signature =
            _platformSignature(keccak256(abi.encode(ProtectorExtension.toggleActiveState.selector)));
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState(signature);
    }

    // --- entry and exit with the expected amounts of the owner's rules ---

    /// @notice Entry for `user` priced in LP (owner decision 13): exactly ceil(lp × DF / 1e27) main token is pulled,
    ///         the user gets lp minus floor(lp × entry fee), the fee goes to pilot and platform by the proportion
    ///         and the user's HWM grows by the value of the net LP. DF comes from the independent NAV, so this is
    ///         for Protectors whose NAV is exact.
    function _enterExact(address user, uint256 lpAmount) internal returns (uint256 charge) {
        _waitLock();
        LpToken lp = _lp();
        address pilot = protector.pilot();
        address platform = protector.platform();
        uint256 navBefore = uint256(_expectedNav());
        charge = Math.mulDiv(lpAmount, _expectedDiscountFactor(), DISCOUNT_FACTOR_SCALE, Math.Rounding.Ceil);
        uint256 fee = user == platform ? 0 : lpAmount * protector.ENTRY_FEE() / FEE_SCALE;
        uint256 pilotShare = fee * protector.HWM_FEE_PROPORTION() / FEE_SCALE;
        uint256 userLpBefore = lp.balanceOf(user);
        uint256 pilotLpBefore = lp.balanceOf(pilot);
        uint256 platformLpBefore = lp.balanceOf(platform);
        (uint256 hwmBefore,) = protector.hwm_registry(user);
        if (userLpBefore == 0) hwmBefore = 0;

        deal(mainToken, user, charge);
        vm.prank(user);
        IERC20Extended(mainToken).approve(address(protector), charge);
        vm.prank(platform);
        protector.increaseUserLiquidity(lpAmount, user, new bytes(0));

        assertEq(IERC20Extended(mainToken).balanceOf(user), 0, "entry pulls ceil(lp x DF)");
        assertEq(IERC20Extended(mainToken).allowance(user, address(protector)), 0, "entry pulls no more than ceil");
        uint256 userLp = lpAmount - fee;
        if (user == pilot) userLp += pilotShare;
        assertEq(lp.balanceOf(user) - userLpBefore, userLp, "user LP = lp - entry fee (+ own fee share)");
        if (user != pilot) assertEq(lp.balanceOf(pilot) - pilotLpBefore, pilotShare, "pilot share of the entry fee");
        if (user != platform) {
            assertEq(lp.balanceOf(platform) - platformLpBefore, fee - pilotShare, "platform share of the entry fee");
        }
        assertEq(uint256(_expectedNav()), navBefore + charge, "NAV grows by the charge");
        (uint256 hwm,) = protector.hwm_registry(user);
        assertEq(
            hwm, hwmBefore + Math.mulDiv(navBefore + charge, lpAmount - fee, lp.totalSupply()), "HWM += net LP value"
        );
    }

    /// @notice Exit by the operator with the owner's rules: HWM fee on the whole position first (15 % of the growth
    ///         above HWM, in LP at the current DF, rounded for the user), then floor(balance × points) LP burned,
    ///         floor(lp × exit fee) of it minted to the platform, floor((lp - fee) × DF) paid, HWM scaled by the
    ///         remaining LP. Returns the payout.
    function _exitExact(address user, uint256 points) internal returns (uint256 payout) {
        _waitLock();
        LpToken lp = _lp();
        address pilot = protector.pilot();
        address platform = protector.platform();
        uint256 df = _expectedDiscountFactor();
        uint256 balance = lp.balanceOf(user);
        (uint256 hwm,) = protector.hwm_registry(user);
        uint256 value = balance * df / DISCOUNT_FACTOR_SCALE;
        uint256 hwmFee;
        if (value > hwm) {
            if (user != pilot && user != platform) {
                hwmFee = Math.mulDiv(value - hwm, protector.HWM_FEE() * DISCOUNT_FACTOR_SCALE, FEE_SCALE * df);
            }
            hwm = value;
        }
        balance -= hwmFee;
        uint256 burned = balance * points / POINTS_SCALE;
        uint256 exitFee = user == platform ? 0 : burned * protector.EXIT_FEE() / FEE_SCALE;
        payout = (burned - exitFee) * df / DISCOUNT_FACTOR_SCALE;
        uint256 supplyBefore = lp.totalSupply();
        uint256 userMainBefore = IERC20Extended(mainToken).balanceOf(user);
        int256 navBefore = _expectedNav();

        vm.prank(pilot);
        protector.decreaseUserLiquidity(points, user);

        assertEq(IERC20Extended(mainToken).balanceOf(user) - userMainBefore, payout, "payout = (lp - exit fee) x DF");
        assertEq(lp.balanceOf(user), user == platform ? balance - burned + exitFee : balance - burned, "LP burned");
        assertEq(lp.totalSupply(), supplyBefore - burned + exitFee, "supply: burned LP out, exit fee in");
        assertEq(_expectedNav(), navBefore - int256(payout), "NAV falls by the payout");
        (uint256 hwmAfter,) = protector.hwm_registry(user);
        assertEq(hwmAfter, balance == 0 ? 0 : Math.mulDiv(hwm, balance - burned, balance), "HWM follows the LP");
        if (lp.totalSupply() > 0) assertGe(_expectedDiscountFactor(), df, "rounding favours the Protector");
    }

    // --- the core cycle of one chain ---

    /// @notice Core cycle with the chain's USDC as main token and a real open position in its Aave USDC reserve:
    ///         three entries (user, platform, pilot), interest of 30 days, the regular HWM batch with its cooldown,
    ///         partial and full exits, slot removal. NAV is exact at every step: the Protector holds only USDC.
    function _coreCycle(address usdc, address usdcFeed, address weth, address wethFeed, address sequencer) internal {
        Coin[] memory basket = new Coin[](2);
        basket[0] = Coin(usdc, usdcFeed, true);
        basket[1] = Coin(weth, wethFeed, true);
        _deployProtector(basket, usdc, weth, usdc, sequencer);
        _coreCycleOnDeployed(usdc);
    }

    /// @notice The core cycle where the wrapped native is not WETH (Polygon, BSC): both are in the basket, WETH with
    ///         its ETH/USD feed (master ea0cb5ef, owner decision 190).
    function _coreCycle(Coin memory usdc, Coin memory wrapped, Coin memory weth, address sequencer) internal {
        Coin[] memory basket = new Coin[](3);
        basket[0] = usdc;
        basket[1] = wrapped;
        basket[2] = weth;
        _deployProtector(basket, usdc.token, wrapped.token, weth.token, usdc.token, sequencer);
        _coreCycleOnDeployed(usdc.token);
    }

    function _coreCycleOnDeployed(address usdc) internal {
        LpToken lp = _lp();
        (address aUsdc,) = _aaveTokens(usdc);
        assertTrue(aUsdc != address(0), "USDC is an Aave reserve of the chain");

        assertEq(_enterExact(holder, 1_000_000e6), 1_000_000e6, "first entry at DF = 1");
        _enterExact(PLATFORM, 200_000e6);
        _assertNavExact("entries");

        aaveOn = true;
        ProtocolAction[] memory open = new ProtocolAction[](2);
        open[0] = _activate(0, AAVE_INDEX, hex"00");
        open[1] = _aaveSupply(usdc, 1_100_000e6);
        _batch(open);
        // Aave v3.5 rounds the scaled supply and balanceOf in favour of the pool
        assertApproxEqAbs(IERC20Extended(aUsdc).balanceOf(address(protector)), 1_100_000e6, 2, "aUSDC");
        _assertNavExact("Aave: supply");

        vm.warp(vm.getBlockTimestamp() + HWM_COOLDOWN + 1);
        assertGt(uint256(_expectedNav()), 1_200_000e6, "Aave interest raised NAV");
        _assertNavExact("Aave: 30 days of interest");
        assertGt(_expectedDiscountFactor(), DISCOUNT_FACTOR_SCALE, "share price grew");

        _enterExact(PILOT, 50_000e6);
        _assertNavExact("pilot entry at the grown price");

        uint256 df = _expectedDiscountFactor();
        uint256 holderLp = lp.balanceOf(holder);
        (uint256 holderHwm,) = protector.hwm_registry(holder);
        uint256 value = holderLp * df / DISCOUNT_FACTOR_SCALE;
        uint256 fee = Math.mulDiv(value - holderHwm, HWM_FEE * DISCOUNT_FACTOR_SCALE, FEE_SCALE * df);
        assertGt(fee, 0, "growth above HWM is charged");
        uint256 supply = lp.totalSupply();
        uint256 pilotLp = lp.balanceOf(PILOT);
        uint256 platformLp = lp.balanceOf(PLATFORM);
        address[] memory charged = new address[](2);
        charged[0] = PLATFORM;
        charged[1] = holder;
        vm.prank(PILOT);
        protector.chargeRegularHWMFees(charged);
        assertEq(lp.balanceOf(holder), holderLp - fee, "HWM fee burned from the holder");
        assertEq(lp.balanceOf(PILOT) - pilotLp, fee * HWM_FEE_PROPORTION / FEE_SCALE, "pilot share of the HWM fee");
        assertEq(lp.balanceOf(PLATFORM) - platformLp, fee - fee * HWM_FEE_PROPORTION / FEE_SCALE, "platform share");
        assertEq(lp.totalSupply(), supply, "HWM fee keeps the LP supply");
        assertEq(_expectedDiscountFactor(), df, "HWM fee keeps the share price");
        (holderHwm,) = protector.hwm_registry(holder);
        assertEq(holderHwm, value, "HWM raised to the charged value");
        (uint256 platformHwm,) = protector.hwm_registry(PLATFORM);
        assertEq(platformHwm, platformLp * df / DISCOUNT_FACTOR_SCALE, "platform pays nothing, its HWM is raised");

        address[] memory again = new address[](1);
        again[0] = holder;
        vm.expectRevert(bytes("E_70"));
        vm.prank(PILOT);
        protector.chargeRegularHWMFees(again);

        _run(_aaveWithdraw(usdc, 600_000e6));
        _assertNavExact("Aave: partial withdraw");
        _exitExact(holder, POINTS_SCALE / 2);
        _assertNavExact("holder: half exit");

        _run(_aaveWithdraw(usdc, type(uint256).max));
        assertEq(IERC20Extended(aUsdc).balanceOf(address(protector)), 0, "aUSDC withdrawn");
        _assertNavExact("Aave: full withdraw");
        _exitExact(holder, POINTS_SCALE);
        _exitExact(PILOT, POINTS_SCALE);
        _exitExact(PLATFORM, POINTS_SCALE);
        assertEq(lp.totalSupply(), 0, "everybody exited");
        assertLt(IERC20Extended(usdc).balanceOf(address(protector)), 10, "only the rounding of the payouts stays");

        int256 navBeforeRemoval = protector.getMainTokenTotalBalance();
        _run(_activate(0, AAVE_INDEX, ""));
        aaveOn = false;
        assertEq(uint256(_getActiveContractFlags()) & (1 << AAVE_INDEX), 0, "Aave slot removed");
        assertEq(protector.getMainTokenTotalBalance(), navBeforeRemoval, "slot removal keeps NAV");
    }

    /// @notice Native coin is counted as the chain's wrapped native token at its feed (owner decision 56).
    function _nativeCountedAsWrappedNative(Coin memory usdc, Coin memory wrapped) internal {
        Coin[] memory basket = new Coin[](2);
        basket[0] = usdc;
        basket[1] = wrapped;
        _deployProtector(basket, usdc.token, wrapped.token, usdc.token, address(0));
        _nativeValuedAsWrapped(wrapped);
    }

    /// @notice The same where the wrapped native is not WETH (Polygon, BSC): WETH sits in the basket as the ETH/USD
    ///         bridge and does not price the native coin (master ea0cb5ef, owner decisions 56 and 190).
    function _nativeCountedAsWrappedNative(Coin memory usdc, Coin memory wrapped, Coin memory weth) internal {
        Coin[] memory basket = new Coin[](3);
        basket[0] = usdc;
        basket[1] = wrapped;
        basket[2] = weth;
        _deployProtector(basket, usdc.token, wrapped.token, weth.token, usdc.token, address(0));
        _nativeValuedAsWrapped(wrapped);
    }

    function _nativeValuedAsWrapped(Coin memory wrapped) internal {
        _enterExact(holder, 10_000e6);

        vm.deal(address(protector), 3 ether);
        deal(wrapped.token, address(protector), 2 ether);
        assertGt(_mainValue(wrapped, 5 ether), 0, "the wrapped native token has a price");
        _assertNav("native and wrapped native are one token");
        assertApproxEqAbs(
            protector.getMainTokenTotalBalance(),
            int256(10_000e6 + _mainValue(wrapped, 5 ether)),
            3,
            "3 native + 2 wrapped are valued as 5 wrapped"
        );
    }

    /// @notice A token with an ETH-denominated feed is valued in USD through ETH/USD (owner decision 49).
    function _ethDenominatedFeedConvertsThroughEthUsd(Coin memory usdc, Coin memory wrapped, Coin memory ethPriced)
        internal
    {
        assertFalse(ethPriced.usd, "the feed is ETH-denominated");
        Coin[] memory basket = new Coin[](3);
        basket[0] = usdc;
        basket[1] = wrapped;
        basket[2] = ethPriced;
        _deployProtector(basket, usdc.token, wrapped.token, usdc.token, address(0));
        _ethPricedValuedThroughEthUsd(ethPriced);
    }

    /// @notice The same where the wrapped native is not WETH (Polygon, BSC): the bridge is the basket WETH with its
    ///         ETH/USD feed, not the wrapped native (master ea0cb5ef, owner decision 190).
    function _ethDenominatedFeedConvertsThroughEthUsd(
        Coin memory usdc,
        Coin memory wrapped,
        Coin memory weth,
        Coin memory ethPriced
    ) internal {
        assertFalse(ethPriced.usd, "the feed is ETH-denominated");
        Coin[] memory basket = new Coin[](4);
        basket[0] = usdc;
        basket[1] = wrapped;
        basket[2] = weth;
        basket[3] = ethPriced;
        _deployProtector(basket, usdc.token, wrapped.token, weth.token, usdc.token, address(0));
        _ethPricedValuedThroughEthUsd(ethPriced);
    }

    function _ethPricedValuedThroughEthUsd(Coin memory ethPriced) internal {
        _enterExact(holder, 10_000e6);
        deal(ethPriced.token, address(protector), 10 ether);

        uint256 expected = _mainValue(ethPriced, 10 ether);
        assertGt(expected, 10_000e6, "10 ETH-priced tokens are worth more than 10 000 USDC");
        _assertNav("ETH-denominated feed through ETH/USD");
    }

    /// @notice Sequencer down: regular batches stop (E_51); entries, exits and emergency batches go on (owner
    ///         decision 73). The outage is simulated on the real uptime feed: answer 1 = down.
    function _sequencerDownStopsOnlyRegularBatches(
        address usdc,
        address usdcFeed,
        address weth,
        address wethFeed,
        address sequencer
    ) internal {
        Coin[] memory basket = new Coin[](2);
        basket[0] = Coin(usdc, usdcFeed, true);
        basket[1] = Coin(weth, wethFeed, true);
        _deployProtector(basket, usdc, weth, usdc, sequencer);
        assertEq(IChainlinkAggregator(sequencer).latestAnswer(), 0, "sequencer is up on the pinned block");
        _enterExact(holder, 100_000e6);
        aaveOn = true;
        ProtocolAction[] memory open = new ProtocolAction[](2);
        open[0] = _activate(0, AAVE_INDEX, hex"00");
        open[1] = _aaveSupply(usdc, 50_000e6);
        _batch(open);

        ProtocolAction memory withdraw = _aaveWithdraw(usdc, 10_000e6);
        vm.mockCall(sequencer, abi.encodeWithSignature("latestAnswer()"), abi.encode(int256(1)));
        vm.expectRevert(bytes("E_51"));
        _run(withdraw);

        _enterExact(second, 10_000e6);
        _exitExact(second, POINTS_SCALE);
        ProtocolAction[] memory unwind = new ProtocolAction[](1);
        unwind[0] = _aaveWithdraw(usdc, type(uint256).max);
        _emergency(unwind);
        _assertNavExact("emergency withdraw while the sequencer is down");

        vm.clearMockedCalls();
        _run(_aaveSupply(usdc, 10_000e6));
        _assertNavExact("regular batch after the sequencer is back");
    }

    /// @notice The chain's CCTP V2 contracts answer with the domain of Circle's registry.
    function _assertCircleCctp(uint32 domain) internal view {
        assertEq(ICircleMessageTransmitterV2(CCTP_MESSAGE_TRANSMITTER_V2).localDomain(), domain, "transmitter domain");
        assertEq(ICircleMessageTransmitterV2(CCTP_MESSAGE_TRANSMITTER_V2).version(), 1, "message format V2");
        assertEq(
            ICircleTokenMessengerV2(CCTP_TOKEN_MESSENGER_V2).localMessageTransmitter(),
            CCTP_MESSAGE_TRANSMITTER_V2,
            "messenger uses the transmitter"
        );
    }

    /// @notice The DeploymentConfigV2 template of the chain points at Circle's contracts and domain.
    function _assertTemplateCctp(uint32 domain) internal view {
        Config memory template = DeploymentConfigV2.getConfigByChainId(block.chainid);
        assertEq(template.cctp_domain, domain, "template CCTP domain");
        assertEq(address(template.cctp_token_messenger), CCTP_TOKEN_MESSENGER_V2, "template TokenMessengerV2");
        assertEq(address(template.cctp_message_transmitter), CCTP_MESSAGE_TRANSMITTER_V2, "template transmitter");
        _assertCircleCctp(domain);
    }
}
