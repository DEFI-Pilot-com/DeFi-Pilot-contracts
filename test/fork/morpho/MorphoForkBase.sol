// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IMorphoStaticTyping, IMorphoBase, Id, MarketParams} from "../../../src/interfaces/morpho/IMorphoMarket.sol";
import {IMorphoVault} from "../../../src/interfaces/morpho/IMorphoVault.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {AuxRateReader} from "../../../src/protocolReaders/AuxRateReader.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

/// @dev Vault V2 functions the libraries do not declare: the ERC4626 preview used as the protocol's own valuation,
///      and the two exits the reader does not route.
interface IVaultV2Extra {
    function previewRedeem(uint256 shares) external view returns (uint256);
    function mint(uint256 shares, address onBehalf) external returns (uint256);
    function forceDeallocate(address adapter, bytes memory data, uint256 assets, address onBehalf)
        external
        returns (uint256);
}

/// @dev One stand per chain: the live Morpho contracts at a pinned block, a fresh ProdReader1 with the positional
///      constructor of test/integration and a ProtectorV2 whose basket prices every token the chain's tests touch.
///      The main token is USDC everywhere; the other parameters copy the DeploymentConfigV2 defaults.
abstract contract MorphoForkBase is ProtectorTestBase {
    // slots of ProdReader1: PERMIT2_INDEX, UNIVERSAL_ROUTER_INDEX, MORPHO_FLASH_LOAN_INDEX and the first slots of the
    // Morpho Blue market and Morpho Earn ranges (MORPHO_MARKET_RANGE_START, MORPHO_EARN_RANGE_START)
    uint8 internal constant PERMIT2_INDEX = 0;
    uint8 internal constant ROUTER_INDEX = 1;
    uint8 internal constant FLASH_LOAN_INDEX = 6;
    uint8 internal constant MARKET_INDEX = 29;
    uint8 internal constant VAULT_INDEX = 45;

    /// @dev Feeds lag up to a day at the pinned blocks and the tests jump 30 days ahead; staleness is not tested here.
    uint16 internal constant HEARTBEAT_MINUTES = type(uint16).max;
    /// @dev Each token is converted to the main token rounding down: NAV and estimate may differ by a unit per leg.
    uint256 internal constant NAV_TOLERANCE = 3;

    ProdReader1 internal reader;
    AuxRateReader internal auxReader;
    /// @dev Set before _deployStand to plug an aux registry in as the second reader.
    bool internal withAuxReader;
    address internal AUX_ADMIN = makeAddr("auxAdmin");
    address[] internal auxTokens;
    mapping(address token => AuxRateReader.AuxFeed[]) internal auxFeeds;
    mapping(address token => bool) internal auxUsd;
    address internal morpho;
    address internal router;
    address internal mainToken;
    address internal wethToken;
    /// @dev Wrapped native coin where it is not WETH (Polygon WPOL, decision 190); zero means WETH.
    address internal nativeWrapper;
    TokenConfig[] internal basket;

    function _deployStand(
        address morpho_,
        address vaultFactory,
        address router_,
        address permit2_,
        address usdc,
        address weth,
        address sequencer,
        TokenConfig[] memory tokens
    ) internal {
        morpho = morpho_;
        router = router_;
        mainToken = usdc;
        wethToken = weth;
        reader = new ProdReader1(
            address(0),
            address(0),
            router_,
            permit2_,
            address(0),
            address(0),
            address(0),
            address(0),
            morpho_,
            vaultFactory,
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
            address(0)
        );

        for (uint256 i = 1; i < tokens.length; i++) {
            for (uint256 j = i; j > 0 && address(tokens[j].token) < address(tokens[j - 1].token); j--) {
                (tokens[j], tokens[j - 1]) = (tokens[j - 1], tokens[j]);
            }
        }
        for (uint256 i; i < tokens.length; i++) {
            basket.push(tokens[i]);
        }

        Config memory config;
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(usdc);
        config.accumulated_decrease_expiry_seconds = 1 days;
        config.accumulated_decrease_limit = 5e16;
        config.action_balance_delta_limit = 1e16;
        config.action_balance_rounding_limit = 1e15;
        config.max_mt_total_tvl = type(uint128).max;
        config.hwm_fee_proportion = 5000;
        config.hwm_fee = 1500;
        config.exit_fee = 10;
        config.regular_hwm_fee_cooldown_seconds = 30 days;
        config.tokens = tokens;
        uint256 readerCount = withAuxReader ? 2 : 1;
        config.protocol_readers = new IProtocolReaderV2[](readerCount);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](readerCount);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        if (withAuxReader) {
            // Readers are sorted by address: redeploy until the registry lands after ProdReader1, at index 1.
            do {
                auxReader = new AuxRateReader(AUX_ADMIN);
            } while (address(auxReader) < address(reader));
            config.protocol_readers[1] = IProtocolReaderV2(address(auxReader));
            config.contract_permissions[1] = bytes32(type(uint256).max);
            config.aux_reader_index = 2;
        }
        config.native_wrapper = IERC20Extended(nativeWrapper == address(0) ? weth : nativeWrapper);
        config.weth = IERC20Extended(weth);
        config.usdc = IERC20Extended(usdc);
        config.sequencer_feed_address = IChainlinkAggregator(sequencer);
        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);
        // The deterministic test address already holds outsiders' dust on some chains; dust has a test of its own.
        vm.deal(address(protector), 0);
    }

    function _token(address token, address feed, bool isUsd) internal view returns (TokenConfig memory) {
        return TokenConfig({
            token: IERC20Extended(token),
            token_decimals: IERC20Extended(token).decimals(),
            price_feed: IChainlinkAggregator(feed),
            heartbeat_minutes: HEARTBEAT_MINUTES,
            feed_decimals: IChainlinkAggregator(feed).decimals(),
            is_usd_denominated: isUsd,
            is_synthetic: false
        });
    }

    /// @dev Lists a token in the aux registry with a wide price gate and activates its aux slot on the Protector.
    function _listAux(address token, bool isUsd, AuxRateReader.AuxFeed[] memory feeds) internal {
        uint8 auxIndex = uint8(auxTokens.length);
        uint8 decimals = IERC20Extended(token).decimals();
        vm.prank(AUX_ADMIN);
        auxReader.addAuxToken(IERC20Extended(token), false, decimals, isUsd, 1, 1e30, feeds);
        auxTokens.push(token);
        for (uint256 i; i < feeds.length; i++) {
            auxFeeds[token].push(feeds[i]);
        }
        auxUsd[token] = isUsd;
        ProtocolAction memory activate = _activateContract(auxIndex, hex"00");
        activate.reader_index = 1;
        _run(activate);
    }

    // --- Batches ---

    function _call(uint8 index, address approveToken, uint256 approveAmount, bytes memory data)
        internal
        pure
        returns (ProtocolAction memory action)
    {
        action = ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: index,
            approved_tokens: new IERC20Extended[](approveToken == address(0) ? 0 : 1),
            approved_amounts: new uint256[](approveToken == address(0) ? 0 : 1),
            donation_mt_amount: 0,
            native_value: 0,
            data: data,
            relative_amount_slot_indexes: new bytes(0)
        });
        if (approveToken != address(0)) {
            action.approved_tokens[0] = IERC20Extended(approveToken);
            action.approved_amounts[0] = approveAmount;
        }
    }

    function _run(ProtocolAction memory action) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = action;
        _run(actions);
    }

    function _run(ProtocolAction[] memory actions) internal {
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
    }

    function _runReverts(ProtocolAction memory action, bytes memory reason) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = action;
        vm.prank(PILOT);
        vm.expectRevert(reason);
        protector.performMultipleActions(actions, "");
    }

    // --- Morpho Blue calls on a market slot ---

    function _params(bytes32 id) internal view returns (MarketParams memory mp) {
        (mp.loanToken, mp.collateralToken, mp.oracle, mp.irm, mp.lltv) =
            IMorphoStaticTyping(morpho).idToMarketParams(Id.wrap(id));
    }

    function _supply(uint8 index, MarketParams memory mp, uint256 assets)
        internal
        view
        returns (ProtocolAction memory)
    {
        bytes memory data = abi.encodeCall(IMorphoBase.supply, (mp, assets, 0, address(protector), ""));
        return _call(index, mp.loanToken, assets, data);
    }

    function _withdraw(uint8 index, MarketParams memory mp, uint256 assets, uint256 shares)
        internal
        view
        returns (ProtocolAction memory)
    {
        bytes memory data =
            abi.encodeCall(IMorphoBase.withdraw, (mp, assets, shares, address(protector), address(protector)));
        return _call(index, address(0), 0, data);
    }

    function _supplyCollateral(uint8 index, MarketParams memory mp, uint256 assets)
        internal
        view
        returns (ProtocolAction memory)
    {
        bytes memory data = abi.encodeCall(IMorphoBase.supplyCollateral, (mp, assets, address(protector), ""));
        return _call(index, mp.collateralToken, assets, data);
    }

    function _withdrawCollateral(uint8 index, MarketParams memory mp, uint256 assets)
        internal
        view
        returns (ProtocolAction memory)
    {
        bytes memory data =
            abi.encodeCall(IMorphoBase.withdrawCollateral, (mp, assets, address(protector), address(protector)));
        return _call(index, address(0), 0, data);
    }

    function _borrow(uint8 index, MarketParams memory mp, uint256 assets)
        internal
        view
        returns (ProtocolAction memory)
    {
        bytes memory data = abi.encodeCall(IMorphoBase.borrow, (mp, assets, 0, address(protector), address(protector)));
        return _call(index, address(0), 0, data);
    }

    function _repay(uint8 index, MarketParams memory mp, uint256 assets, uint256 shares, uint256 approveAmount)
        internal
        view
        returns (ProtocolAction memory)
    {
        bytes memory data = abi.encodeCall(IMorphoBase.repay, (mp, assets, shares, address(protector), ""));
        return _call(index, mp.loanToken, approveAmount, data);
    }

    function _position(MarketParams memory mp)
        internal
        view
        returns (uint256 supplyShares, uint256 borrowShares, uint256 collateral)
    {
        (supplyShares, borrowShares, collateral) =
            IMorphoStaticTyping(morpho).position(Id.wrap(keccak256(abi.encode(mp))), address(protector));
    }

    // --- Vault V2 calls on a vault slot ---

    function _deposit(uint8 index, address vault, uint256 assets) internal view returns (ProtocolAction memory) {
        bytes memory data = abi.encodeCall(IMorphoVault.deposit, (assets, address(protector)));
        return _call(index, IMorphoVault(vault).asset(), assets, data);
    }

    function _vaultWithdraw(uint8 index, uint256 assets) internal view returns (ProtocolAction memory) {
        bytes memory data = abi.encodeCall(IMorphoVault.withdraw, (assets, address(protector), address(protector)));
        return _call(index, address(0), 0, data);
    }

    function _redeem(uint8 index, uint256 shares) internal view returns (ProtocolAction memory) {
        bytes memory data = abi.encodeCall(IMorphoVault.redeem, (shares, address(protector), address(protector)));
        return _call(index, address(0), 0, data);
    }

    // --- Independent valuation ---

    /// @dev Main-token value of the basket balances plus the given protocol-held amounts (negative for debt). Each
    ///      token's net amount is priced by its Chainlink feed, ETH-denominated feeds through the WETH feed.
    function _nav(address[] memory tokens, int256[] memory amounts) internal view returns (int256 nav) {
        TokenConfig memory main = _config(mainToken);
        for (uint256 i; i < basket.length; i++) {
            TokenConfig memory c = basket[i];
            int256 net = int256(c.token.balanceOf(address(protector)));
            for (uint256 j; j < tokens.length; j++) {
                if (tokens[j] == address(c.token)) net += amounts[j];
            }
            uint256 abs = uint256(net >= 0 ? net : -net);
            if (abs == 0) continue;
            uint256 num = abs * _answer(c);
            uint256 den = _answer(main);
            int256 exponent = int256(uint256(main.token_decimals) + main.feed_decimals)
                - int256(uint256(c.token_decimals) + c.feed_decimals);
            if (!c.is_usd_denominated) {
                TokenConfig memory w = _config(wethToken);
                num *= _answer(w);
                exponent -= int256(uint256(w.feed_decimals));
            }
            if (exponent > 0) num *= 10 ** uint256(exponent);
            else if (exponent < 0) den *= 10 ** uint256(-exponent);
            nav += net >= 0 ? int256(num / den) : -int256(num / den);
        }
        for (uint256 i; i < auxTokens.length; i++) {
            address token = auxTokens[i];
            int256 net = int256(IERC20Extended(token).balanceOf(address(protector)));
            for (uint256 j; j < tokens.length; j++) {
                if (tokens[j] == token) net += amounts[j];
            }
            uint256 abs = uint256(net >= 0 ? net : -net);
            if (abs == 0) continue;
            // Price of one whole token: the feed chain multiplied in order, scaled by 1e18.
            uint256 price = 1e18;
            for (uint256 k; k < auxFeeds[token].length; k++) {
                IChainlinkAggregator feed = auxFeeds[token][k].feed;
                (, int256 answer,,,) = feed.latestRoundData();
                price = price * uint256(answer) / 10 ** feed.decimals();
            }
            if (!auxUsd[token]) {
                TokenConfig memory w = _config(wethToken);
                price = price * _answer(w) / 10 ** w.feed_decimals;
            }
            uint256 value = abs * price * 10 ** (uint256(main.token_decimals) + main.feed_decimals)
                / (_answer(main) * 10 ** IERC20Extended(token).decimals() * 1e18);
            nav += net >= 0 ? int256(value) : -int256(value);
        }
    }

    /// @dev Estimate of the NAV with one Morpho Blue market: what withdrawing all supply shares pays out and repaying
    ///      all borrow shares costs right now (simulated on Morpho and rolled back), plus the collateral as held.
    function _marketNav(MarketParams memory mp) internal returns (int256) {
        (,, uint256 collateral) = _position(mp);
        address[] memory tokens = new address[](3);
        int256[] memory amounts = new int256[](3);
        (tokens[0], amounts[0]) = (mp.loanToken, int256(_supplyExit(mp)));
        (tokens[1], amounts[1]) = (mp.loanToken, -int256(_debtExit(mp)));
        (tokens[2], amounts[2]) = (mp.collateralToken, int256(collateral));
        return _nav(tokens, amounts);
    }

    /// @dev Estimate of the NAV with one Vault V2 position, valued by the vault's own previewRedeem.
    function _vaultNav(address vault) internal view returns (int256) {
        address[] memory tokens = new address[](1);
        int256[] memory amounts = new int256[](1);
        tokens[0] = IMorphoVault(vault).asset();
        amounts[0] = int256(IVaultV2Extra(vault).previewRedeem(IMorphoVault(vault).balanceOf(address(protector))));
        return _nav(tokens, amounts);
    }

    function _assertNav(int256 expected, string memory step) internal view {
        assertApproxEqAbs(protector.getMainTokenTotalBalance(), expected, NAV_TOLERANCE, step);
    }

    function _supplyExit(MarketParams memory mp) internal returns (uint256 assets) {
        (uint256 shares,,) = _position(mp);
        if (shares == 0) return 0;
        uint256 snapshot = vm.snapshotState();
        vm.prank(address(protector));
        (assets,) = IMorphoBase(morpho).withdraw(mp, 0, shares, address(protector), address(protector));
        vm.revertToState(snapshot);
    }

    function _debtExit(MarketParams memory mp) internal returns (uint256 assets) {
        (, uint256 shares,) = _position(mp);
        if (shares == 0) return 0;
        uint256 snapshot = vm.snapshotState();
        deal(mp.loanToken, address(protector), type(uint128).max);
        vm.startPrank(address(protector));
        (bool approved,) =
            mp.loanToken.call(abi.encodeWithSignature("approve(address,uint256)", morpho, type(uint256).max));
        require(approved, "approve");
        (assets,) = IMorphoBase(morpho).repay(mp, 0, shares, address(protector), "");
        vm.stopPrank();
        vm.revertToState(snapshot);
    }

    function _config(address token) internal view returns (TokenConfig memory c) {
        for (uint256 i; i < basket.length; i++) {
            if (address(basket[i].token) == token) return basket[i];
        }
        revert("token not in basket");
    }

    function _answer(TokenConfig memory c) internal view returns (uint256) {
        (, int256 answer,,,) = c.price_feed.latestRoundData();
        return uint256(answer);
    }

    function _flags() internal view returns (bytes32) {
        return bytes32(protector.reader_data(IProtocolReaderV2(address(reader)), type(uint8).max));
    }

    function _give(address token, uint256 amount) internal {
        deal(token, address(protector), IERC20Extended(token).balanceOf(address(protector)) + amount);
    }

    /// @dev Tops the wallet up to the debt of the market, so that repaying every borrow share can be paid for.
    function _coverDebt(MarketParams memory mp) internal {
        uint256 owed = _debtExit(mp);
        uint256 held = IERC20Extended(mp.loanToken).balanceOf(address(protector));
        if (owed > held) _give(mp.loanToken, owed - held);
    }

    function _usdPrice(TokenConfig memory c) internal view returns (uint256 price) {
        price = _answer(c) * 1e18 / 10 ** c.feed_decimals;
        if (!c.is_usd_denominated) {
            TokenConfig memory w = _config(wethToken);
            price = price * _answer(w) / 10 ** w.feed_decimals;
        }
    }

    function _convert(address from, uint256 amount, address to) internal view returns (uint256) {
        TokenConfig memory a = _config(from);
        TokenConfig memory b = _config(to);
        return amount * _usdPrice(a) * 10 ** b.token_decimals / (_usdPrice(b) * 10 ** a.token_decimals);
    }

    // --- Swap and flash loan actions ---

    function _swap(address tokenIn, uint24 fee, address tokenOut, uint256 amountIn)
        internal
        view
        returns (ProtocolAction memory)
    {
        bytes[] memory inputs = new bytes[](1);
        bytes memory path = abi.encodePacked(tokenIn, fee, tokenOut);
        inputs[0] = abi.encode(address(protector), amountIn, uint256(0), path, true);
        bytes memory data =
            abi.encodeWithSignature("execute(bytes,bytes[],uint256)", hex"00", inputs, block.timestamp + 1 hours);
        return _call(ROUTER_INDEX, tokenIn, amountIn, data);
    }

    function _permit2Approve(address token, uint256 amount) internal view returns (ProtocolAction memory) {
        bytes memory data = abi.encodeWithSignature(
            "approve(address,address,uint160,uint48)", token, router, uint160(amount), uint48(block.timestamp + 1 days)
        );
        return _call(PERMIT2_INDEX, address(0), 0, data);
    }

    function _flashLoan(address token, uint256 amount, ProtocolAction[] memory nested)
        internal
        pure
        returns (ProtocolAction memory)
    {
        bytes memory data = abi.encodeCall(
            IMorphoBase.flashLoan, (token, amount, abi.encodeCall(ProtectorV2.performCallbackActions, (nested)))
        );
        return _call(FLASH_LOAN_INDEX, token, amount, data);
    }

    /// @dev Puts a relative-amount placeholder (100% of the token's on-contract balance) into calldata word 5, the
    ///      assets argument of supplyCollateral.
    function _withFullBalance(bytes memory data, address token) internal view returns (bytes memory) {
        uint256 index;
        while (address(basket[index].token) != token) index++;
        uint256 placeholder = ((basket.length + index) << 64) | 1e18;
        assembly {
            mstore(add(data, 196), placeholder)
        }
        return data;
    }

    // --- Shared flows: every step is followed by a NAV check against the independent estimate ---

    /// @dev Lender side: supply, top up, 30 days of interest, partial withdraw by assets, full withdraw by shares, slot
    ///      removal.
    function _lenderLifecycle(bytes32 id, uint256 amount) internal {
        MarketParams memory mp = _params(id);
        _give(mp.loanToken, amount);

        ProtocolAction[] memory enter = new ProtocolAction[](2);
        enter[0] = _activateContract(MARKET_INDEX, abi.encode(id));
        enter[1] = _supply(MARKET_INDEX, mp, amount * 2 / 3);
        _run(enter);
        _assertNav(_marketNav(mp), "supply");

        _run(_supply(MARKET_INDEX, mp, amount - amount * 2 / 3));
        _assertNav(_marketNav(mp), "top up");

        uint256 supplied = _supplyExit(mp);
        vm.warp(block.timestamp + 30 days);
        assertGt(_supplyExit(mp), supplied, "supply earns interest");
        _assertNav(_marketNav(mp), "accrued");

        _run(_withdraw(MARKET_INDEX, mp, amount / 4, 0));
        _assertNav(_marketNav(mp), "partial withdraw");

        (uint256 shares,,) = _position(mp);
        ProtocolAction[] memory exit = new ProtocolAction[](2);
        exit[0] = _withdraw(MARKET_INDEX, mp, 0, shares);
        exit[1] = _activateContract(MARKET_INDEX, "");
        _run(exit);
        (shares,,) = _position(mp);
        assertEq(shares, 0, "no supply left");
        assertEq(uint256(_flags()) & (1 << MARKET_INDEX), 0, "slot freed");
        assertGt(IERC20Extended(mp.loanToken).balanceOf(address(protector)), amount, "loan token back with interest");
        _assertNav(_marketNav(mp), "exit");
    }

    /// @dev Borrower side: collateral, borrow, top up of both, 30 days of interest, partial repay by assets, full repay
    ///      by shares, partial and full collateral withdraw, slot removal.
    function _borrowerLifecycle(bytes32 id, uint256 collateralAmount, uint256 borrowAmount) internal {
        MarketParams memory mp = _params(id);
        _give(mp.collateralToken, collateralAmount);

        ProtocolAction[] memory enter = new ProtocolAction[](2);
        enter[0] = _activateContract(MARKET_INDEX, abi.encode(id));
        enter[1] = _supplyCollateral(MARKET_INDEX, mp, collateralAmount * 2 / 3);
        _run(enter);
        _assertNav(_marketNav(mp), "supply collateral");

        _run(_borrow(MARKET_INDEX, mp, borrowAmount * 2 / 3));
        _assertNav(_marketNav(mp), "borrow");

        ProtocolAction[] memory topUp = new ProtocolAction[](2);
        topUp[0] = _supplyCollateral(MARKET_INDEX, mp, collateralAmount - collateralAmount * 2 / 3);
        topUp[1] = _borrow(MARKET_INDEX, mp, borrowAmount - borrowAmount * 2 / 3);
        _run(topUp);
        _assertNav(_marketNav(mp), "top up");

        uint256 debt = _debtExit(mp);
        vm.warp(block.timestamp + 30 days);
        assertGt(_debtExit(mp), debt, "debt accrues interest");
        _assertNav(_marketNav(mp), "accrued");

        _run(_repay(MARKET_INDEX, mp, borrowAmount / 3, 0, borrowAmount / 3));
        _assertNav(_marketNav(mp), "partial repay");

        _coverDebt(mp);
        (, uint256 borrowShares,) = _position(mp);
        _run(_repay(MARKET_INDEX, mp, 0, borrowShares, type(uint256).max));
        (, borrowShares,) = _position(mp);
        assertEq(borrowShares, 0, "debt repaid");
        _assertNav(_marketNav(mp), "full repay");

        _run(_withdrawCollateral(MARKET_INDEX, mp, collateralAmount / 4));
        _assertNav(_marketNav(mp), "partial collateral withdraw");

        (,, uint256 collateral) = _position(mp);
        ProtocolAction[] memory exit = new ProtocolAction[](2);
        exit[0] = _withdrawCollateral(MARKET_INDEX, mp, collateral);
        exit[1] = _activateContract(MARKET_INDEX, "");
        _run(exit);
        assertEq(IERC20Extended(mp.collateralToken).balanceOf(address(protector)), collateralAmount, "collateral back");
        assertEq(uint256(_flags()) & (1 << MARKET_INDEX), 0, "slot freed");
        _assertNav(_marketNav(mp), "exit");
    }

    /// @dev Lender and borrower in the same market at once: supply, collateral and debt are reported side by side.
    function _bothSidesLifecycle(bytes32 id, uint256 supplyAmount, uint256 collateralAmount, uint256 borrowAmount)
        internal
    {
        MarketParams memory mp = _params(id);
        _give(mp.loanToken, supplyAmount);
        _give(mp.collateralToken, collateralAmount);

        ProtocolAction[] memory enter = new ProtocolAction[](4);
        enter[0] = _activateContract(MARKET_INDEX, abi.encode(id));
        enter[1] = _supply(MARKET_INDEX, mp, supplyAmount);
        enter[2] = _supplyCollateral(MARKET_INDEX, mp, collateralAmount);
        enter[3] = _borrow(MARKET_INDEX, mp, borrowAmount);
        _run(enter);
        (uint256 supplyShares, uint256 borrowShares, uint256 collateral) = _position(mp);
        assertGt(supplyShares, 0);
        assertGt(borrowShares, 0);
        assertEq(collateral, collateralAmount);
        _assertNav(_marketNav(mp), "lender and borrower");

        vm.warp(block.timestamp + 30 days);
        _assertNav(_marketNav(mp), "accrued");

        _coverDebt(mp);
        ProtocolAction[] memory exit = new ProtocolAction[](4);
        exit[0] = _repay(MARKET_INDEX, mp, 0, borrowShares, type(uint256).max);
        exit[1] = _withdrawCollateral(MARKET_INDEX, mp, collateral);
        exit[2] = _withdraw(MARKET_INDEX, mp, 0, supplyShares);
        exit[3] = _activateContract(MARKET_INDEX, "");
        _run(exit);
        (supplyShares, borrowShares, collateral) = _position(mp);
        assertEq(supplyShares + borrowShares + collateral, 0, "position closed");
        assertEq(IERC20Extended(mp.collateralToken).balanceOf(address(protector)), collateralAmount, "collateral back");
        _assertNav(_marketNav(mp), "exit");
    }

    /// @dev Vault V2: deposit, top up, partial withdraw by assets, full redeem by shares, slot removal. Interest is not
    ///      visible inside one transaction (the vault accrues once per transaction); the accrual tests cover it.
    function _vaultLifecycle(address vault, uint256 deposit, uint256 topUp, uint256 partialWithdraw) internal {
        address asset = IMorphoVault(vault).asset();
        _give(asset, deposit + topUp);
        int256 navStart = protector.getMainTokenTotalBalance();

        ProtocolAction[] memory enter = new ProtocolAction[](2);
        enter[0] = _activateContract(VAULT_INDEX, abi.encode(vault));
        enter[1] = _deposit(VAULT_INDEX, vault, deposit);
        _run(enter);
        assertGt(IMorphoVault(vault).balanceOf(address(protector)), 0, "shares minted");
        _assertNav(_vaultNav(vault), "deposit");

        _run(_deposit(VAULT_INDEX, vault, topUp));
        _assertNav(_vaultNav(vault), "top up");

        _run(_vaultWithdraw(VAULT_INDEX, partialWithdraw));
        assertEq(IERC20Extended(asset).balanceOf(address(protector)), partialWithdraw, "partial withdraw paid");
        _assertNav(_vaultNav(vault), "partial withdraw");

        uint256 shares = IMorphoVault(vault).balanceOf(address(protector));
        uint256 expected = IVaultV2Extra(vault).previewRedeem(shares);
        ProtocolAction[] memory exit = new ProtocolAction[](2);
        exit[0] = _redeem(VAULT_INDEX, shares);
        exit[1] = _activateContract(VAULT_INDEX, "");
        _run(exit);
        assertEq(IMorphoVault(vault).balanceOf(address(protector)), 0, "shares redeemed");
        assertEq(IERC20Extended(asset).balanceOf(address(protector)), partialWithdraw + expected, "redeem = preview");
        assertEq(uint256(_flags()) & (1 << VAULT_INDEX), 0, "slot freed");
        _assertNav(_vaultNav(vault), "exit");
        // Deposit and withdraw round in the vault's favour by a unit of the asset each.
        assertApproxEqAbs(protector.getMainTokenTotalBalance(), navStart, NAV_TOLERANCE + 2, "round trip");
    }

    /// @dev Leverage opened with a flash loan of the loan token (swap to collateral, supply all of it, borrow the loan
    ///      back) and closed with a flash loan of the collateral token (swap to the loan token, repay all, withdraw
    ///      all); a flash loan of the token the nested action repays is blocked by K-03 = CHK-FLASH-2. Each swap costs
    ///      the pool fee plus the pool-to-feed gap, so the NAV may drop by a small fraction.
    function _flashLeverageCycle(bytes32 id, uint256 ownCollateral, uint24 fee) internal {
        MarketParams memory mp = _params(id);
        _give(mp.collateralToken, ownCollateral);
        int256 navStart = protector.getMainTokenTotalBalance();
        uint256 flashAmount = _convert(mp.collateralToken, ownCollateral, mp.loanToken);

        ProtocolAction[] memory nested = new ProtocolAction[](3);
        nested[0] = _swap(mp.loanToken, fee, mp.collateralToken, flashAmount);
        nested[1] = _supplyCollateral(MARKET_INDEX, mp, 0);
        nested[1].approved_amounts[0] = type(uint256).max;
        nested[1].data = _withFullBalance(nested[1].data, mp.collateralToken);
        nested[1].relative_amount_slot_indexes = bytes.concat(bytes1(uint8(5)));
        nested[2] = _borrow(MARKET_INDEX, mp, flashAmount);

        ProtocolAction[] memory open = new ProtocolAction[](6);
        open[0] = _activateContract(MARKET_INDEX, abi.encode(id));
        open[1] = _activateContract(FLASH_LOAN_INDEX, hex"00");
        open[2] = _activateContract(PERMIT2_INDEX, hex"00");
        open[3] = _activateContract(ROUTER_INDEX, hex"00");
        open[4] = _permit2Approve(mp.loanToken, flashAmount);
        open[5] = _flashLoan(mp.loanToken, flashAmount, nested);
        _run(open);
        (, uint256 borrowShares, uint256 collateral) = _position(mp);
        assertGt(collateral, ownCollateral * 19 / 10, "leveraged collateral");
        assertGt(borrowShares, 0, "flash loan refinanced by the market");
        assertEq(IERC20Extended(mp.loanToken).allowance(address(protector), morpho), 0, "no allowance left");
        _assertNav(_marketNav(mp), "leverage opened");
        assertGt(protector.getMainTokenTotalBalance(), navStart * 99 / 100, "opening costs swap fees only");

        uint256 flashCollateral = _convert(mp.loanToken, _debtExit(mp), mp.collateralToken) * 1015 / 1000;
        ProtocolAction[] memory unwind = new ProtocolAction[](3);
        unwind[0] = _swap(mp.collateralToken, fee, mp.loanToken, flashCollateral);
        unwind[1] = _repay(MARKET_INDEX, mp, 0, borrowShares, type(uint256).max);
        unwind[2] = _withdrawCollateral(MARKET_INDEX, mp, collateral);

        ProtocolAction[] memory close = new ProtocolAction[](3);
        close[0] = _permit2Approve(mp.collateralToken, flashCollateral);
        close[1] = _flashLoan(mp.collateralToken, flashCollateral, unwind);
        close[2] = _activateContract(MARKET_INDEX, "");
        _run(close);
        (, borrowShares, collateral) = _position(mp);
        assertEq(borrowShares + collateral, 0, "position closed");
        assertEq(IERC20Extended(mp.collateralToken).allowance(address(protector), morpho), 0, "no allowance left");
        _assertNav(_marketNav(mp), "leverage closed");
        assertGt(protector.getMainTokenTotalBalance(), navStart * 98 / 100, "round trip costs swap fees only");
    }
}
