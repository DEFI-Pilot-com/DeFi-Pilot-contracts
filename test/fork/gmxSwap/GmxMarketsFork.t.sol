// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {stdError} from "forge-std/StdError.sol";
import {ActionType, ProtectorV2, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {IReader} from "../../../src/interfaces/gmx/IReader.sol";
import {Market} from "../../../src/interfaces/gmx/libraries/Market.sol";
import {MarketUtils} from "../../../src/interfaces/gmx/libraries/MarketUtils.sol";
import {Price} from "../../../src/interfaces/gmx/libraries/Price.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {maintenanceReaderProd} from "../../../src/protocolReaders/maintenanceReaderProd.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {GmxSwapForkBase} from "./GmxSwapForkBase.sol";
import {
    IGmxExchangeRouter,
    GmxSetPricesParams,
    GmxValidatedPrice,
    IGmxHandler,
    IGmxOracleProvider,
    IGmxDataStore,
    IGmxRoleStore,
    IGmxMarketReader
} from "./GmxMarketsInterfaces.sol";

/// @notice GMX v2 on Arbitrum through ProdReader2 (slots 225-240): every market type of the protocol, the full life of
///         a GM position (deposit request, keeper execution, top-up, partial and full withdrawal, slot removal), the
///         request lifecycle (automatic cancel on a failed execution, cancel of a stuck request, execution fee), a
///         release of GMX, and the types the code does not take (swap-only markets, GLV, shift). After every step the
///         Protector's NAV is compared with what the protocol really pays out: in a state snapshot the keeper executes
///         the pending requests, the Protector withdraws all its GM and the holdings are priced by the basket feeds.
///         The keeper is simulated as GMX runs it: an ORDER_KEEPER of RoleStore calls the live handler, and the
///         signed Data Streams report is replaced by a mock of the provider's getOraclePrice that returns the price of
///         the token's own GMX reference feed (DataStore PRICE_FEED), so Oracle validation, timestamps, the reference
///         price check and all GMX accounting run as deployed.
contract GmxMarketsForkTest is GmxSwapForkBase {
    // tokens: GMX API arbitrum-api.gmxinfra.io/tokens; synthetic index tokens have no code and 8 decimals there
    address internal constant USDG = 0x004B506865409877C9fA29bfb1ebA929984B9bbC;
    address internal constant WBTC = 0x2f2a2543B76A4166549F7aaB2e75Bef0aefC5B0f;
    address internal constant BTC = 0x47904963fc8b2340414262125aF798B9655E58Cd;
    address internal constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address internal constant DOGE = 0xC4da4c24fd591125c3F47b340b6f4f76111883d8;
    address internal constant LINK = 0xf97f4df75117a78c1A5a0DBb814Af92458539FB4;
    uint8 internal constant SYNTHETIC_DECIMALS = 8;

    // Chainlink RDD feeds-ethereum-mainnet-arbitrum-1.json (USDG/USD, WBTC/USD, BTC/USD, ETH/USD, USDC/USD, DOGE/USD,
    // LINK/USD); the same feeds are GMX's reference feeds for these tokens (DataStore PRICE_FEED), WBTC excepted
    address internal constant USDG_USD_FEED = 0xE9Bd4Ca2CDacb56cd06c9C4C5231e69c33340B3c;
    address internal constant WBTC_USD_FEED = 0xd0C7101eACbB49F3deCcCc166d238410D6D46d57;
    address internal constant BTC_USD_FEED = 0x6ce185860a4963106506C203335A2910413708e9;
    address internal constant ETH_USD_FEED = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address internal constant USDC_USD_FEED = 0x50834F3163758fcC1Df9973b6e91f0F0F0434aD3;
    address internal constant DOGE_USD_FEED = 0x9A7FB1b3950837a8D9b40517626E11D4127C098C;
    address internal constant LINK_USD_FEED = 0x86E53CF1B870786351Da77A57575e79CB55812CB;

    // markets: on-chain Reader.getMarkets on the fork block; names and sizes: arbitrum-api.gmxinfra.io/markets/info
    // normal, ~$50M
    address internal constant ETH_USD_ETH_USDC = 0x70d95587d40A2caf56bd97485aB3Eec10Bee6336;
    // synthetic index, ~$59M
    address internal constant BTC_USD_WBTC_USDC = 0x47c031236e19d024b42f8AE6780E44A573170703;
    // synthetic index, ~$1.1M
    address internal constant DOGE_USD_ETH_USDC = 0x6853EA96FF216fAb11D2d930CE3C508556A4bdc4;
    // real index token, not the long token, ~$0.2M
    address internal constant LINK_USD_ETH_USDC = 0xF913B4748031EF569898ED91e5BA0d602bB93298;
    // single-token, ~$7.8M
    address internal constant ETH_USD_ETH_ETH = 0x450bb6774Dd8a756274E0ab4107953259d2ac541;
    // single-token with USDG collateral, ~$3.2M
    address internal constant BTC_USD_USDG_USDG = 0xe57B97F2f83F39E74Ec83f3e039FD370884784fF;
    // swap-only, index token 0
    address internal constant SWAP_ONLY_USDC_USDT = 0xB686BcB112660343E6d15BDb65297e110C8311c4;
    // GLV vault, arbitrum-api.gmxinfra.io/glvs
    address internal constant GLV_ETH_USDC = 0x528A5bac7E746C9A509A1f4F6dF58A03d44279F9;

    // GMX contracts, fixed across releases: DataStore, vaults, RoleStore (gmx-synthetics docs/arbitrum-deployments.md)
    address internal constant GMX_DATA_STORE = 0xFD70de6b91282D8017aA4E741e9Ae325CAb992d8;
    address internal constant GMX_DEPOSIT_VAULT = 0xF89e77e8Dc11691C9e8757e84aaFbCD8A67d7A55;
    address internal constant GMX_WITHDRAWAL_VAULT = 0x0628D46b5D145f183AdB6Ef1f2c97eD1C4701C55;
    address internal constant GMX_ROLE_STORE = 0x3c3d99FD298f679DBC2CEcd132b4eC4d0F5e6e72;
    // an ORDER_KEEPER of RoleStore on the fork block (getRoleMembers)
    address internal constant GMX_ORDER_KEEPER = 0xE47b36382DC50b90bCF6176Ddb159C4b9333A7AB;
    // TimelockConfig of release_2.2.1 (docs/arbitrum-deployments.md), a ROLE_ADMIN of RoleStore on the fork block
    // (getRoleMembers): the contract through which GMX moves the roles at a release
    address internal constant GMX_ROLE_ADMIN = 0xE7706986A8cec50a2BB8d42D34f8a0404106d4F5;
    // next GMX generation, deployed and without roles on the fork block (gmx-synthetics branch
    // 2026-10-23-deployments, docs/arbitrum-deployments.md): ExchangeRouter, its WithdrawalHandler, and the Router
    // that pulls approved tokens, which stays across releases
    address internal constant NEXT_GMX_EXCHANGE_ROUTER = 0x6776c2b52179BC737193DE3bc75262681006AA27;
    address internal constant NEXT_GMX_WITHDRAWAL_HANDLER = 0xe93fA5956199d1e395885AB10BBE45b0Bd04F0F2;
    address internal constant GMX_APPROVAL_ROUTER = 0x7452c558d45f8afC8c83dAe62C3f8A5BE19c71f6;

    // Maintenance reader of the Protector, its runtime code (MAINTAINER is an immutable) placed above ProdReader2,
    // so that the latter keeps READER_INDEX
    address internal constant MAINTENANCE_READER = address(type(uint160).max);
    uint8 internal constant MAINTENANCE_READER_INDEX = 1;
    uint8 internal constant MAINTENANCE_SLOT = 0;
    address internal MAINTAINER = makeAddr("maintainer");
    // makeAddr("platform") of ProtectorTestBase
    uint256 internal PLATFORM_PRIVATE_KEY = uint256(keccak256(abi.encodePacked("platform")));

    bytes32 internal constant ACCOUNT_DEPOSIT_LIST = keccak256(abi.encode("ACCOUNT_DEPOSIT_LIST"));
    bytes32 internal constant ACCOUNT_WITHDRAWAL_LIST = keccak256(abi.encode("ACCOUNT_WITHDRAWAL_LIST"));
    bytes32 internal constant ORACLE_PROVIDER_FOR_TOKEN = keccak256(abi.encode("ORACLE_PROVIDER_FOR_TOKEN"));
    bytes32 internal constant PRICE_FEED = keccak256(abi.encode("PRICE_FEED"));
    bytes32 internal constant PRICE_FEED_MULTIPLIER = keccak256(abi.encode("PRICE_FEED_MULTIPLIER"));
    bytes32 internal constant REQUEST_EXPIRATION_TIME = keccak256(abi.encode("REQUEST_EXPIRATION_TIME"));
    // gmx-synthetics contracts/role/Role.sol
    bytes32 internal constant CONTROLLER = keccak256(abi.encode("CONTROLLER"));
    bytes32 internal constant ROUTER_PLUGIN = keccak256(abi.encode("ROUTER_PLUGIN"));

    uint8 internal constant SLOT = 225;
    // GMX ISwapPricingUtils.SwapPricingType the keeper executes deposits and withdrawals with
    uint8 internal constant SWAP_PRICING_DEPOSIT = 3;
    uint8 internal constant SWAP_PRICING_WITHDRAWAL = 4;
    /// @notice Marks a request whose minimum output is the lowest the reader accepts: the GMX quote at the
    ///         Protector's prices less ACTION_BALANCE_DELTA_LIMIT (BREAKING_CHANGES 30.10), as off-chain code sets it.
    uint256 internal constant FAIR_MIN = type(uint256).max;

    /// @notice Executed GM against the real exit: GMX rounds the GM price and the pro-rata payout down in 30-decimal
    ///         math and pools accrue borrowing and funding over the seconds between the two, 1e-5 of the value.
    uint256 internal constant HELD_TOLERANCE = 1e13;
    /// @notice Pending deposit against the real exit, 0.1 % of the value. Below the exit the NAV may be by the fee:
    ///         the code nets the "balance not improved" deposit fee (0.07 %) where GMX may charge 0.05 %, and leaves
    ///         out a positive price impact. Above the exit it could be only by a negative price impact left out
    ///         (H9, red on 9e5f2fed); since 70c4a18b the pending deposit is valued at the GMX quote, impact included.
    uint256 internal constant PENDING_DEPOSIT_TOLERANCE = 1e15;
    /// @notice NAV after the two executed deposits of a life cycle against the NAV before them: what entering costs,
    ///         the deposit fee of each and the price impact, which the reader shows already on the pending request
    ///         since 70c4a18b. The large markets take up to 0.104 % on the pinned block (BTC/USD [WBTC-USDC]), so
    ///         0.2 %; the small LINK/USD pool (~$0.2M) takes 0.23 % for 500 USDC and 0.1 WETH, so it gets 0.5 %.
    uint256 internal constant ENTRY_COST_TOLERANCE = 2e15;
    uint256 internal constant SMALL_POOL_ENTRY_COST_TOLERANCE = 5e15;

    address internal gmxRouter;
    address internal gmxReader;

    function setUp() external {
        // The GMX v2.2c ExchangeRouter holds CONTROLLER and ROUTER_PLUGIN at this block.
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"), ARBITRUM_BLOCK);
        ProtocolAddressesConfig.Dev1ReaderConfig memory c = ProtocolAddressesConfig.getArbitrumMainnetConfig();
        gmxRouter = 0x7dE39FF2e232A2203196788d37e234cF8F1b83f1;
        gmxReader = c.gmxReader;
        reader = _deployProdReader2(gmxRouter);
        vm.etch(MAINTENANCE_READER, address(new maintenanceReaderProd(MAINTAINER)).code);
        secondReader = IProtocolReaderV2(MAINTENANCE_READER);
        _addToken(USDG, USDG_USD_FEED, false, 0);
        _addToken(WBTC, WBTC_USD_FEED, false, 0);
        _addToken(BTC, BTC_USD_FEED, true, SYNTHETIC_DECIMALS);
        _addToken(WETH, ETH_USD_FEED, false, 0);
        _addToken(USDC, USDC_USD_FEED, false, 0);
        _addToken(DOGE, DOGE_USD_FEED, true, SYNTHETIC_DECIMALS);
        _addToken(LINK, LINK_USD_FEED, false, 0);
        _deployProtector(WETH, WETH, USDC);
    }

    // --- every market type: full life of the position ---

    function test_GmNormalEthUsdc_DepositTopUpPartialAndFullWithdrawal() external {
        _lifecycle(ETH_USD_ETH_USDC, USDC, 10_000e6, WETH, 2 ether, ENTRY_COST_TOLERANCE);
    }

    function test_GmSyntheticBtcWbtcUsdc_DepositTopUpPartialAndFullWithdrawal() external {
        _lifecycle(BTC_USD_WBTC_USDC, USDC, 10_000e6, WBTC, 0.05e8, ENTRY_COST_TOLERANCE);
    }

    function test_GmSyntheticDogeEthUsdc_DepositTopUpPartialAndFullWithdrawal() external {
        _lifecycle(DOGE_USD_ETH_USDC, WETH, 1 ether, USDC, 2_000e6, ENTRY_COST_TOLERANCE);
    }

    function test_GmRealIndexLinkEthUsdc_DepositTopUpPartialAndFullWithdrawal() external {
        _lifecycle(LINK_USD_ETH_USDC, USDC, 500e6, WETH, 0.1 ether, SMALL_POOL_ENTRY_COST_TOLERANCE);
    }

    function test_GmSingleTokenEthEth_DepositTopUpPartialAndFullWithdrawal() external {
        _lifecycle(ETH_USD_ETH_ETH, WETH, 2 ether, WETH, 1 ether, ENTRY_COST_TOLERANCE);
    }

    function test_GmSingleTokenUsdgBtc_DepositTopUpPartialAndFullWithdrawal() external {
        _lifecycle(BTC_USD_USDG_USDG, USDG, 5_000e6, USDG, 1_000e6, ENTRY_COST_TOLERANCE);
    }

    // --- every market type: exit of a GM balance already held (no deposit valuation involved) ---

    function test_GmNormalEthUsdc_ExitHeldGm() external {
        _exitHeld(ETH_USD_ETH_USDC, 3_000e18);
    }

    function test_GmSyntheticBtcWbtcUsdc_ExitHeldGm() external {
        _exitHeld(BTC_USD_WBTC_USDC, 2_000e18);
    }

    function test_GmSyntheticDogeEthUsdc_ExitHeldGm() external {
        _exitHeld(DOGE_USD_ETH_USDC, 2_000e18);
    }

    function test_GmRealIndexLinkEthUsdc_ExitHeldGm() external {
        _exitHeld(LINK_USD_ETH_USDC, 300e18);
    }

    function test_GmSingleTokenEthEth_ExitHeldGm() external {
        _exitHeld(ETH_USD_ETH_ETH, 6_000e18);
    }

    function test_GmSingleTokenUsdgBtc_ExitHeldGm() external {
        _exitHeld(BTC_USD_USDG_USDG, 5_000e18);
    }

    /// @dev Deposit with both market tokens in one request.
    function test_GmNormalEthUsdc_DepositBothTokensInOneRequest() external {
        deal(WETH, address(protector), 1 ether);
        deal(USDC, address(protector), 3_000e6);
        _run(_activateContract(SLOT, abi.encode(ETH_USD_ETH_USDC)));
        uint256 navBefore = _nav();

        _run(_depositAction(ETH_USD_ETH_USDC, WETH, 1 ether, USDC, 3_000e6, 0, FAIR_MIN));
        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), 0);
        assertApproxEqRel(_nav(), _realExitValue(), PENDING_DEPOSIT_TOLERANCE);

        _executePending();
        assertGt(IERC20Extended(ETH_USD_ETH_USDC).balanceOf(address(protector)), 0);
        assertApproxEqRel(_nav(), _realExitValue(), HELD_TOLERANCE);
        assertApproxEqRel(_nav(), navBefore, PENDING_DEPOSIT_TOLERANCE);
    }

    /// @dev Native ETH deposit: the Protector unwraps WETH through the GMX slot and sends it with sendWnt as the long
    ///      token of the request.
    function test_GmNormalEthUsdc_DepositNativeEth() external {
        deal(WETH, address(protector), 1 ether);
        _run(_activateContract(SLOT, abi.encode(ETH_USD_ETH_USDC)));
        uint256 navBefore = _nav();

        bytes[] memory calls = new bytes[](2);
        calls[0] = abi.encodeCall(IGmxExchangeRouter.sendWnt, (GMX_DEPOSIT_VAULT, 1 ether));
        calls[1] = abi.encodeCall(
            IGmxExchangeRouter.createDeposit,
            (_depositParams(ETH_USD_ETH_USDC, WETH, USDC, 0, _fairDepositMin(ETH_USD_ETH_USDC, 1 ether, 0)))
        );
        _run(
            _unwrapAction(1 ether),
            _action(SLOT, address(0), 0, 1 ether, abi.encodeCall(IGmxExchangeRouter.multicall, (calls)))
        );
        assertEq(address(protector).balance, 0);
        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), 0);
        assertApproxEqRel(_nav(), _realExitValue(), PENDING_DEPOSIT_TOLERANCE);

        _executePending();
        assertApproxEqRel(_nav(), _realExitValue(), HELD_TOLERANCE);
        assertApproxEqRel(_nav(), navBefore, PENDING_DEPOSIT_TOLERANCE);
    }

    /// @dev The pilot pays the keeper fee in native ETH unwrapped from the Protector's WETH and donates the same in
    ///      WETH; the keeper keeps its gas cost and GMX refunds the rest to the Protector in native ETH.
    function test_GmNormalEthUsdc_ExecutionFeeUnwrappedDonatedAndRefunded() external {
        uint256 fee = 0.001 ether;
        deal(WETH, address(protector), fee);
        deal(USDC, address(protector), 1_000e6);
        deal(WETH, PILOT, fee);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), fee);
        _run(_activateContract(SLOT, abi.encode(ETH_USD_ETH_USDC)));
        uint256 navBefore = _nav();

        ProtocolAction memory deposit = _depositAction(ETH_USD_ETH_USDC, USDC, 1_000e6, address(0), 0, fee, FAIR_MIN);
        deposit.donation_mt_amount = fee;
        _run(_unwrapAction(fee), deposit);
        assertEq(address(protector).balance, 0);
        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), fee);
        assertApproxEqRel(_nav(), navBefore, PENDING_DEPOSIT_TOLERANCE);

        vm.txGasPrice(0.01 gwei);
        uint256 keeperBefore = GMX_ORDER_KEEPER.balance;
        _executePending();
        uint256 keeperFee = GMX_ORDER_KEEPER.balance - keeperBefore;
        assertGt(keeperFee, 0);
        assertEq(address(protector).balance, fee - keeperFee);
        vm.txGasPrice(0);
        assertApproxEqRel(_nav(), _realExitValue(), HELD_TOLERANCE);
    }

    // --- request lifecycle ---

    /// @dev A request the keeper cannot fill (minMarketTokens above the output) is cancelled by GMX inside the
    ///      execution, and the tokens come back to the Protector.
    function test_GmNormalEthUsdc_FailedExecutionCancelsAndRefunds() external {
        deal(USDC, address(protector), 1_000e6);
        _run(_activateContract(SLOT, abi.encode(ETH_USD_ETH_USDC)));
        uint256 navBefore = _nav();

        _run(_depositAction(ETH_USD_ETH_USDC, USDC, 1_000e6, address(0), 0, 0, type(uint128).max));
        _executePending();

        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), 1_000e6);
        assertEq(IERC20Extended(ETH_USD_ETH_USDC).balanceOf(address(protector)), 0);
        assertEq(_accountKeys(ACCOUNT_DEPOSIT_LIST).length, 0);
        assertEq(_nav(), navBefore);
        _run(_activateContract(SLOT, ""));
    }

    /// @dev Red on 9e5f2fed, closed by b305e359 (M16, owner decision 89): the Protector must be able to cancel its
    ///      own request that the keeper left behind. After REQUEST_EXPIRATION_TIME the keeper can no longer fill it
    ///      and GMX lets only the account cancel.
    function test_GmNormalEthUsdc_CancelOwnStuckDeposit() external {
        deal(USDC, address(protector), 1_000e6);
        _run(_activateContract(SLOT, abi.encode(ETH_USD_ETH_USDC)));
        uint256 navBefore = _nav();
        _run(_depositAction(ETH_USD_ETH_USDC, USDC, 1_000e6, address(0), 0, 0, FAIR_MIN));
        bytes32 key = _accountKeys(ACCOUNT_DEPOSIT_LIST)[0];
        vm.warp(block.timestamp + IGmxDataStore(GMX_DATA_STORE).getUint(REQUEST_EXPIRATION_TIME) + 1);

        _run(_action(SLOT, address(0), 0, 0, abi.encodeCall(IGmxExchangeRouter.cancelDeposit, (key))));

        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), 1_000e6);
        assertEq(_accountKeys(ACCOUNT_DEPOSIT_LIST).length, 0);
        assertEq(_nav(), navBefore);
    }

    /// @dev Red on 9e5f2fed, closed by b305e359 (M16): the same for a withdrawal request, the GM goes back.
    function test_GmNormalEthUsdc_CancelOwnStuckWithdrawal() external {
        deal(USDC, address(protector), 1_000e6);
        _run(_activateContract(SLOT, abi.encode(ETH_USD_ETH_USDC)));
        _run(_depositAction(ETH_USD_ETH_USDC, USDC, 1_000e6, address(0), 0, 0, FAIR_MIN));
        _executePending();
        uint256 gm = IERC20Extended(ETH_USD_ETH_USDC).balanceOf(address(protector));
        uint256 navBefore = _nav();
        _run(_withdrawalAction(ETH_USD_ETH_USDC, gm, 0));
        bytes32 key = _accountKeys(ACCOUNT_WITHDRAWAL_LIST)[0];
        vm.warp(block.timestamp + IGmxDataStore(GMX_DATA_STORE).getUint(REQUEST_EXPIRATION_TIME) + 1);

        _run(_action(SLOT, address(0), 0, 0, abi.encodeCall(IGmxExchangeRouter.cancelWithdrawal, (key))));

        assertEq(IERC20Extended(ETH_USD_ETH_USDC).balanceOf(address(protector)), gm);
        assertEq(_accountKeys(ACCOUNT_WITHDRAWAL_LIST).length, 0);
        assertApproxEqRel(_nav(), navBefore, HELD_TOLERANCE);
    }

    /// @dev The cancel of a stuck request also passes in an emergency batch, signed by the platform: the reader's
    ///      calldata check runs there too, and the deposit's USDC comes back.
    function test_GmNormalEthUsdc_CancelOwnStuckDepositInEmergencyBatch() external {
        deal(USDC, address(protector), 1_000e6);
        _run(_activateContract(SLOT, abi.encode(ETH_USD_ETH_USDC)));
        _run(_depositAction(ETH_USD_ETH_USDC, USDC, 1_000e6, address(0), 0, 0, FAIR_MIN));
        bytes32 key = _accountKeys(ACCOUNT_DEPOSIT_LIST)[0];
        vm.warp(block.timestamp + IGmxDataStore(GMX_DATA_STORE).getUint(REQUEST_EXPIRATION_TIME) + 1);
        ProtocolAction[] memory batch = new ProtocolAction[](1);
        batch[0] = _action(SLOT, address(0), 0, 0, abi.encodeCall(IGmxExchangeRouter.cancelDeposit, (key)));
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY, protector, keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, batch))
        );

        vm.prank(PILOT);
        protector.performMultipleActions(batch, signature);

        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), 1_000e6, "USDC back");
        assertEq(_accountKeys(ACCOUNT_DEPOSIT_LIST).length, 0, "request gone");
    }

    /// @dev Red on 9e5f2fed, closed by 70c4a18b (H9, R-GMX-1): owner answer 26.10, a request may be comparable to the
    ///      pool. The pending deposit must be valued at what it will mint, price impact included: 20M USDC into the
    ///      ETH/USD pool of ~50M (10.7k WETH and 25.2M USDC on the fork block, MAX_POOL_AMOUNT of USDC 100M).
    function test_GmNormalEthUsdc_LargePendingDepositValuedAtWhatItMints() external {
        deal(USDC, address(protector), 20_000_000e6);
        _run(_activateContract(SLOT, abi.encode(ETH_USD_ETH_USDC)));
        _run(_depositAction(ETH_USD_ETH_USDC, USDC, 20_000_000e6, address(0), 0, 0, FAIR_MIN));

        assertApproxEqRel(_nav(), _realExitValue(), PENDING_DEPOSIT_TOLERANCE);
    }

    /// @dev Red on 9e5f2fed, closed by b305e359 (M9, R-GMX-2): owner answer 26.10 (18), known ways to hand funds to an
    ///      outsider must be closed. A token pre-funded into the deposit vault but not named by the request stays in
    ///      the vault unrecorded and goes to whoever records it next. The same request without it passes.
    function test_GmNormalEthUsdc_PrefundOutsideRequestRefused() external {
        deal(USDC, address(protector), 10_000e6);
        deal(LINK, address(protector), 0.5 ether);
        _run(_activateContract(SLOT, abi.encode(ETH_USD_ETH_USDC)));

        bytes[] memory calls = new bytes[](3);
        calls[0] = abi.encodeCall(IGmxExchangeRouter.sendTokens, (LINK, GMX_DEPOSIT_VAULT, 0.5 ether));
        calls[1] = abi.encodeCall(IGmxExchangeRouter.sendTokens, (USDC, GMX_DEPOSIT_VAULT, 10_000e6));
        calls[2] = abi.encodeCall(
            IGmxExchangeRouter.createDeposit,
            (_depositParams(ETH_USD_ETH_USDC, WETH, USDC, 0, _fairDepositMin(ETH_USD_ETH_USDC, 0, 10_000e6)))
        );
        ProtocolAction memory action =
            _action(SLOT, LINK, 0.5 ether, 0, abi.encodeCall(IGmxExchangeRouter.multicall, (calls)));
        action.approved_tokens = new IERC20Extended[](2);
        action.approved_amounts = new uint256[](2);
        action.approved_tokens[0] = IERC20Extended(LINK);
        action.approved_amounts[0] = 0.5 ether;
        action.approved_tokens[1] = IERC20Extended(USDC);
        action.approved_amounts[1] = 10_000e6;

        vm.expectRevert(bytes("E_41"));
        _run(action);

        _run(_depositAction(ETH_USD_ETH_USDC, USDC, 10_000e6, address(0), 0, 0, FAIR_MIN));
        assertEq(IERC20Extended(LINK).balanceOf(address(protector)), 0.5 ether, "LINK stays on the Protector");
    }

    /// @dev Accepted (decision 98, GMXSWAP P-1 lowered to Low): GMX ships a new ExchangeRouter with every release
    ///      and moves the CONTROLLER and ROUTER_PLUGIN roles to it in RoleStore, while the reader's GMX_ROUTER is
    ///      immutable. After a release the regular withdrawal through the retired router fails in GMX's Router (only
    ///      a ROUTER_PLUGIN may pull tokens) and the GM stays on the Protector. The owner takes it out through
    ///      maintenanceReaderProd: the maintainer writes an entry for the new ExchangeRouter, and the two roles send
    ///      the withdrawal in an emergency batch. The release is replayed as GMX does it: the roles move to the next
    ///      generation deployed on the fork block. Its Oracle has no price providers there yet, so the keeper fills
    ///      the request, which lives in the shared DataStore, through the handler GMX runs on that block.
    function test_GmRetiredRouterGeneration_GmLeavesThroughEmergencyMaintenance() external {
        deal(ETH_USD_ETH_USDC, address(protector), 1_000e18);
        _run(_activateContract(SLOT, abi.encode(ETH_USD_ETH_USDC)));
        uint256 navHeld = _nav();
        assertTrue(IGmxRoleStore(GMX_ROLE_STORE).hasRole(gmxRouter, ROUTER_PLUGIN), "the configured router is live");
        (uint256 longOut, uint256 shortOut) = _withdrawalQuote(ETH_USD_ETH_USDC, 1_000e18);
        ProtocolAction memory withdrawal = _withdrawalAction(ETH_USD_ETH_USDC, 1_000e18, 0);

        vm.startPrank(GMX_ROLE_ADMIN);
        IGmxRoleStore(GMX_ROLE_STORE).revokeRole(gmxRouter, CONTROLLER);
        IGmxRoleStore(GMX_ROLE_STORE).revokeRole(gmxRouter, ROUTER_PLUGIN);
        IGmxRoleStore(GMX_ROLE_STORE).grantRole(NEXT_GMX_EXCHANGE_ROUTER, CONTROLLER);
        IGmxRoleStore(GMX_ROLE_STORE).grantRole(NEXT_GMX_EXCHANGE_ROUTER, ROUTER_PLUGIN);
        IGmxRoleStore(GMX_ROLE_STORE).grantRole(NEXT_GMX_WITHDRAWAL_HANDLER, CONTROLLER);
        vm.stopPrank();

        vm.expectRevert(abi.encodeWithSignature("Unauthorized(address,string)", gmxRouter, "ROUTER_PLUGIN"));
        _run(withdrawal);
        assertEq(IERC20Extended(ETH_USD_ETH_USDC).balanceOf(address(protector)), 1_000e18, "GM stays");

        bytes memory entry = abi.encode(
            ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, NEXT_GMX_EXCHANGE_ROUTER, GMX_APPROVAL_ROUTER
        );
        uint8[] memory slots = new uint8[](1);
        slots[0] = MAINTENANCE_SLOT;
        bytes4[] memory selectors = new bytes4[](1);
        selectors[0] = IGmxExchangeRouter.multicall.selector;
        ActionType[] memory types = new ActionType[](1);
        types[0] = ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT;
        address[] memory callees = new address[](1);
        callees[0] = NEXT_GMX_EXCHANGE_ROUTER;
        address[] memory receivers = new address[](1);
        receivers[0] = GMX_APPROVAL_ROUTER;
        vm.prank(MAINTAINER);
        maintenanceReaderProd(MAINTENANCE_READER).changeDataBySelector(slots, selectors, types, callees, receivers);
        ProtocolAction[] memory batch = new ProtocolAction[](3);
        batch[0] = _activateContract(MAINTENANCE_SLOT, abi.encode(keccak256(entry)));
        batch[1] = withdrawal;
        batch[1].contract_index = MAINTENANCE_SLOT;
        batch[2] = _activateContract(MAINTENANCE_SLOT, new bytes(0));
        for (uint256 i; i < batch.length; i++) {
            batch[i].reader_index = MAINTENANCE_READER_INDEX;
        }
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            PLATFORM_PRIVATE_KEY, protector, keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, batch))
        );
        vm.prank(PILOT);
        protector.performMultipleActions(batch, signature);

        assertEq(IERC20Extended(ETH_USD_ETH_USDC).balanceOf(address(protector)), 0, "GM sent to the vault");
        assertEq(_accountKeys(ACCOUNT_WITHDRAWAL_LIST).length, 1, "withdrawal request of the Protector");
        assertEq(protector.reader_data(secondReader, MAINTENANCE_SLOT).length, 0, "maintenance slot left active");
        _executePending();
        assertGe(IERC20Extended(WETH).balanceOf(address(protector)), _withinLimit(longOut), "WETH paid");
        assertGe(IERC20Extended(USDC).balanceOf(address(protector)), _withinLimit(shortOut), "USDC paid");
        assertApproxEqRel(_nav(), navHeld, HELD_TOLERANCE, "the GM came back as its value");
    }

    // --- minimum output, one request per market, cancels (b305e359, 70c4a18b, 7eeaf463) ---

    /// @dev BREAKING_CHANGES 30.10: each minimum output may be at most ACTION_BALANCE_DELTA_LIMIT below the live GMX
    ///      quote at the Protector's prices; a wei lower is refused, at the floor the keeper fills the request.
    function test_GmNormalEthUsdc_MinimumOutputsAtDeltaLimit() external {
        deal(USDC, address(protector), 10_000e6);
        _run(_activateContract(SLOT, abi.encode(ETH_USD_ETH_USDC)));
        uint256 minGm = _fairDepositMin(ETH_USD_ETH_USDC, 0, 10_000e6);
        ProtocolAction memory below = _depositAction(ETH_USD_ETH_USDC, USDC, 10_000e6, address(0), 0, 0, minGm - 1);

        vm.expectRevert(bytes("E_41"));
        _run(below);
        _run(_depositAction(ETH_USD_ETH_USDC, USDC, 10_000e6, address(0), 0, 0, minGm));
        _executePending();
        uint256 gm = IERC20Extended(ETH_USD_ETH_USDC).balanceOf(address(protector));
        assertGe(gm, minGm, "the keeper minted at least the minimum");

        (uint256 longOut, uint256 shortOut) = _withdrawalQuote(ETH_USD_ETH_USDC, gm);
        uint256 minLong = _withinLimit(longOut);
        uint256 minShort = _withinLimit(shortOut);
        ProtocolAction memory longBelow = _withdrawalAction(ETH_USD_ETH_USDC, gm, 0, minLong - 1, minShort);
        ProtocolAction memory shortBelow = _withdrawalAction(ETH_USD_ETH_USDC, gm, 0, minLong, minShort - 1);
        vm.expectRevert(bytes("E_41"));
        _run(longBelow);
        vm.expectRevert(bytes("E_41"));
        _run(shortBelow);
        _run(_withdrawalAction(ETH_USD_ETH_USDC, gm, 0, minLong, minShort));
        _executePending();
        assertGe(IERC20Extended(WETH).balanceOf(address(protector)), minLong, "WETH paid at least the minimum");
        assertGe(IERC20Extended(USDC).balanceOf(address(protector)), minShort, "USDC paid at least the minimum");
    }

    /// @dev A deposit with nothing pre-funded cannot be quoted: the live GMX Reader divides the price impact by the
    ///      deposit's USD value, zero (ReaderDepositUtils.getDepositAmountOut); GMX refuses it anyway
    ///      (EmptyDepositAmounts).
    function test_GmNormalEthUsdc_DepositWithoutFundsCannotBeQuoted() external {
        _run(_activateContract(SLOT, abi.encode(ETH_USD_ETH_USDC)));
        bytes[] memory calls = new bytes[](1);
        calls[0] =
            abi.encodeCall(IGmxExchangeRouter.createDeposit, (_depositParams(ETH_USD_ETH_USDC, WETH, USDC, 0, 0)));

        vm.expectRevert(stdError.divisionError);
        _run(_action(SLOT, address(0), 0, 0, abi.encodeCall(IGmxExchangeRouter.multicall, (calls))));
    }

    /// @dev V22-PG-3 closed by 7eeaf463: 20M USDC split into two requests of 10M; the second is refused while the
    ///      first pends, and after the keeper fills the first it is quoted on the pool the first moved.
    function test_GmNormalEthUsdc_SplitDepositRefusedWhileFirstPartPends() external {
        deal(USDC, address(protector), 20_000_000e6);
        _run(_activateContract(SLOT, abi.encode(ETH_USD_ETH_USDC)));
        _run(_depositAction(ETH_USD_ETH_USDC, USDC, 10_000_000e6, address(0), 0, 0, FAIR_MIN));
        uint256 firstQuote = _depositQuote(ETH_USD_ETH_USDC, 0, 10_000_000e6);
        ProtocolAction memory secondPart =
            _depositAction(ETH_USD_ETH_USDC, USDC, 10_000_000e6, address(0), 0, 0, FAIR_MIN);
        ProtocolAction memory withdrawal = _withdrawalAction(ETH_USD_ETH_USDC, 0, 0, 0, 0);

        vm.expectRevert(bytes("E_41"));
        _run(secondPart);
        vm.expectRevert(bytes("E_41"));
        _run(withdrawal);

        _executePending();
        assertLt(_depositQuote(ETH_USD_ETH_USDC, 0, 10_000_000e6), firstQuote, "the moved pool quotes less");
        _run(_depositAction(ETH_USD_ETH_USDC, USDC, 10_000_000e6, address(0), 0, 0, FAIR_MIN));
        assertEq(_accountKeys(ACCOUNT_DEPOSIT_LIST).length, 1, "second part pending");
    }

    /// @dev 7eeaf463: the second request of one market in the same batch is checked after the first is created.
    function test_GmNormalEthUsdc_TwoRequestsInOneBatchRefused() external {
        deal(USDC, address(protector), 2_000e6);
        _run(_activateContract(SLOT, abi.encode(ETH_USD_ETH_USDC)));
        ProtocolAction memory first = _depositAction(ETH_USD_ETH_USDC, USDC, 1_000e6, address(0), 0, 0, FAIR_MIN);
        ProtocolAction memory second = _depositAction(ETH_USD_ETH_USDC, USDC, 1_000e6, address(0), 0, 0, FAIR_MIN);

        vm.expectRevert(bytes("E_41"));
        _run(first, second);
    }

    /// @dev Requests in other markets do not block each other (BREAKING_CHANGES 30.10).
    function test_GmPendingRequestInOtherMarketDoesNotBlock() external {
        deal(USDC, address(protector), 2_000e6);
        _run(
            _activateContract(SLOT, abi.encode(ETH_USD_ETH_USDC)),
            _activateContract(SLOT + 1, abi.encode(DOGE_USD_ETH_USDC))
        );
        _run(_depositAction(ETH_USD_ETH_USDC, USDC, 1_000e6, address(0), 0, 0, FAIR_MIN));

        ProtocolAction memory doge = _depositAction(DOGE_USD_ETH_USDC, USDC, 1_000e6, address(0), 0, 0, FAIR_MIN);
        doge.contract_index = SLOT + 1;
        _run(doge);

        assertEq(_accountKeys(ACCOUNT_DEPOSIT_LIST).length, 2, "one request per market");
    }

    /// @dev GMX lets the account cancel only after REQUEST_EXPIRATION_TIME (ExchangeUtils.validateRequestCancellation),
    ///      so the reader's permission does not shorten the keeper's window.
    function test_GmNormalEthUsdc_CancelBeforeExpirationRefusedByGmx() external {
        deal(USDC, address(protector), 1_000e6);
        _run(_activateContract(SLOT, abi.encode(ETH_USD_ETH_USDC)));
        _run(_depositAction(ETH_USD_ETH_USDC, USDC, 1_000e6, address(0), 0, 0, FAIR_MIN));
        bytes32 key = _accountKeys(ACCOUNT_DEPOSIT_LIST)[0];
        uint256 expiration = IGmxDataStore(GMX_DATA_STORE).getUint(REQUEST_EXPIRATION_TIME);
        vm.warp(block.timestamp + expiration - 1);

        vm.expectRevert(
            abi.encodeWithSignature(
                "RequestNotYetCancellable(uint256,uint256,string)", expiration - 1, expiration, "Deposit"
            )
        );
        _run(_action(SLOT, address(0), 0, 0, abi.encodeCall(IGmxExchangeRouter.cancelDeposit, (key))));

        assertEq(_accountKeys(ACCOUNT_DEPOSIT_LIST).length, 1, "request still pending");
    }

    /// @dev The reader lets the Protector cancel only its own requests: a stranger's request in the slot's market is
    ///      refused before GMX's own account check.
    function test_GmNormalEthUsdc_CancelOfStrangersRequestRefused() external {
        _run(_activateContract(SLOT, abi.encode(ETH_USD_ETH_USDC)));
        address stranger = makeAddr("stranger");
        deal(USDC, stranger, 1_000e6);
        bytes[] memory calls = new bytes[](2);
        calls[0] = abi.encodeCall(IGmxExchangeRouter.sendTokens, (USDC, GMX_DEPOSIT_VAULT, 1_000e6));
        IGmxExchangeRouter.CreateDepositParams memory params = _depositParams(ETH_USD_ETH_USDC, WETH, USDC, 0, 0);
        params.addresses.receiver = stranger;
        calls[1] = abi.encodeCall(IGmxExchangeRouter.createDeposit, (params));
        vm.startPrank(stranger);
        IERC20Extended(USDC).approve(ProtocolAddressesConfig.getArbitrumMainnetConfig().gmxApprovalRouter, 1_000e6);
        IGmxExchangeRouter(gmxRouter).multicall(calls);
        vm.stopPrank();
        bytes32 key = IGmxDataStore(GMX_DATA_STORE)
            .getBytes32ValuesAt(keccak256(abi.encode(ACCOUNT_DEPOSIT_LIST, stranger)), 0, 1)[0];
        vm.warp(block.timestamp + IGmxDataStore(GMX_DATA_STORE).getUint(REQUEST_EXPIRATION_TIME) + 1);

        vm.expectRevert(bytes("E_41"));
        _run(_action(SLOT, address(0), 0, 0, abi.encodeCall(IGmxExchangeRouter.cancelDeposit, (key))));
    }

    // --- what the code does not take ---

    /// @dev Swap-only markets (index token 0) are GM pools of the protocol; the reader's slot check needs a non-zero
    ///      index token, so activation is refused.
    function test_GmSwapOnlyUsdcUsdt_ActivationRefused() external {
        vm.expectRevert(bytes("E_43"));
        _run(_activateContract(SLOT, abi.encode(SWAP_ONLY_USDC_USDT)));
    }

    /// @dev A GLV vault is not a market of the GMX reader, and the GMX slot reaches only ExchangeRouter and WETH,
    ///      so GLV positions cannot be opened.
    function test_GlvEthUsdc_ActivationRefused() external {
        vm.expectRevert(bytes("E_43"));
        _run(_activateContract(SLOT, abi.encode(GLV_ETH_USDC)));
    }

    /// @dev Shift (GM to GM of the same pair) goes through the same multicall but is not a deposit or withdrawal.
    function test_GmShift_Refused() external {
        deal(USDC, address(protector), 1_000e6);
        _run(_activateContract(SLOT, abi.encode(ETH_USD_ETH_USDC)));
        _run(_depositAction(ETH_USD_ETH_USDC, USDC, 1_000e6, address(0), 0, 0, FAIR_MIN));
        _executePending();
        uint256 gm = IERC20Extended(ETH_USD_ETH_USDC).balanceOf(address(protector));

        bytes[] memory calls = new bytes[](2);
        calls[0] = abi.encodeCall(IGmxExchangeRouter.sendTokens, (ETH_USD_ETH_USDC, GMX_DEPOSIT_VAULT, gm));
        calls[1] = abi.encodeCall(
            IGmxExchangeRouter.createShift,
            (IGmxExchangeRouter.CreateShiftParams(
                    IGmxExchangeRouter.ShiftAddresses(
                        address(protector), address(0), address(0), ETH_USD_ETH_USDC, DOGE_USD_ETH_USDC
                    ),
                    0,
                    0,
                    0,
                    new bytes32[](0)
                ))
        );
        vm.expectRevert(bytes("E_41"));
        _run(_action(SLOT, ETH_USD_ETH_USDC, gm, 0, abi.encodeCall(IGmxExchangeRouter.multicall, (calls))));
    }

    // --- steps ---

    /// @dev Deposit, keeper execution, top-up with the other token, partial (half) and full withdrawal, slot removal;
    ///      the NAV is compared with the real exit after every step and with the holdings at the end. Red on 9e5f2fed
    ///      for LINK, whose first deposit was valued above what it mints (H9, closed by 70c4a18b), and for ETH/ETH,
    ///      whose partial withdrawal was refused (P-13, see _exitHeld).
    function _lifecycle(
        address market,
        address firstToken,
        uint256 firstAmount,
        address topUpToken,
        uint256 topUpAmount,
        uint256 entryCostTolerance
    ) internal {
        deal(firstToken, address(protector), firstAmount);
        deal(topUpToken, address(protector), IERC20Extended(topUpToken).balanceOf(address(protector)) + topUpAmount);
        _run(_activateContract(SLOT, abi.encode(market)));
        uint256 navStart = _nav();
        assertApproxEqAbs(navStart, _valueInMain(address(protector)), ROUNDING_PER_TOKEN * basket.length);

        _run(_depositAction(market, firstToken, firstAmount, address(0), 0, 0, FAIR_MIN));
        assertEq(_accountKeys(ACCOUNT_DEPOSIT_LIST).length, 1);
        assertApproxEqRel(_nav(), _realExitValue(), PENDING_DEPOSIT_TOLERANCE);

        _executePending();
        assertGt(IERC20Extended(market).balanceOf(address(protector)), 0);
        assertApproxEqRel(_nav(), _realExitValue(), HELD_TOLERANCE);

        _run(_depositAction(market, topUpToken, topUpAmount, address(0), 0, 0, FAIR_MIN));
        assertApproxEqRel(_nav(), _realExitValue(), PENDING_DEPOSIT_TOLERANCE);
        _executePending();
        uint256 gm = IERC20Extended(market).balanceOf(address(protector));
        uint256 navHeld = _nav();
        assertApproxEqRel(navHeld, _realExitValue(), HELD_TOLERANCE);
        assertApproxEqRel(navHeld, navStart, entryCostTolerance);

        _run(_withdrawalAction(market, gm / 2, 0));
        assertEq(IERC20Extended(market).balanceOf(address(protector)), gm - gm / 2);
        assertApproxEqRel(_nav(), navHeld, HELD_TOLERANCE);
        assertApproxEqRel(_nav(), _realExitValue(), HELD_TOLERANCE);
        _executePending();
        assertApproxEqRel(_nav(), navHeld, HELD_TOLERANCE);

        _run(_withdrawalAction(market, gm - gm / 2, 0));
        _executePending();
        assertEq(IERC20Extended(market).balanceOf(address(protector)), 0);
        uint256 navEnd = _nav();
        assertApproxEqRel(navEnd, navHeld, HELD_TOLERANCE);
        assertApproxEqAbs(navEnd, _valueInMain(address(protector)), ROUNDING_PER_TOKEN * basket.length);

        _run(_activateContract(SLOT, ""));
        assertEq(_getActiveContractFlags(), bytes32(0));
        assertEq(_nav(), navEnd);
    }

    /// @dev GM held as if bought from another holder: NAV against the real exit, a third withdrawn, then the rest,
    ///      the holdings priced by the feeds and the slot removed. Red on 9e5f2fed for every second amount whatever
    ///      the market (GMXSWAP P-13): the code valued the GM left and the GM requested in 1e-12 USD steps rounded
    ///      down apart, lost a step on the partial withdrawal and the balance check refused it (E_56); 70c4a18b values
    ///      both with one finer formula.
    function _exitHeld(address market, uint256 gm) internal {
        deal(market, address(protector), gm);
        _run(_activateContract(SLOT, abi.encode(market)));
        uint256 navHeld = _nav();
        assertGt(navHeld, 0);
        assertApproxEqRel(navHeld, _realExitValue(), HELD_TOLERANCE);

        _run(_withdrawalAction(market, gm / 3, 0));
        assertApproxEqRel(_nav(), navHeld, HELD_TOLERANCE);
        _executePending();
        assertApproxEqRel(_nav(), navHeld, HELD_TOLERANCE);

        _run(_withdrawalAction(market, gm - gm / 3, 0));
        assertApproxEqRel(_nav(), navHeld, HELD_TOLERANCE);
        _executePending();
        assertEq(IERC20Extended(market).balanceOf(address(protector)), 0);
        uint256 navEnd = _nav();
        assertApproxEqRel(navEnd, navHeld, HELD_TOLERANCE);
        assertApproxEqAbs(navEnd, _valueInMain(address(protector)), ROUNDING_PER_TOKEN * basket.length);

        _run(_activateContract(SLOT, ""));
        assertEq(_getActiveContractFlags(), bytes32(0));
        assertEq(_nav(), navEnd);
    }

    /// @dev What the protocol pays out: in a snapshot the keeper fills the pending requests, the Protector withdraws
    ///      all its GM and the holdings are priced by the basket feeds.
    function _realExitValue() internal returns (uint256 value) {
        uint256 snapshot = vm.snapshotState();
        _executePending();
        address market = abi.decode(protector.reader_data(reader, SLOT), (address));
        uint256 gm = IERC20Extended(market).balanceOf(address(protector));
        if (gm != 0) {
            _run(_withdrawalAction(market, gm, 0));
            _executePending();
        }
        assertEq(IERC20Extended(market).balanceOf(address(protector)), 0);
        value = _valueInMain(address(protector));
        vm.revertToState(snapshot);
    }

    function _executePending() internal {
        vm.warp(block.timestamp + 2);
        bytes32[] memory deposits = _accountKeys(ACCOUNT_DEPOSIT_LIST);
        bytes32[] memory withdrawals = _accountKeys(ACCOUNT_WITHDRAWAL_LIST);
        IGmxHandler depositHandler = IGmxHandler(IGmxExchangeRouter(gmxRouter).depositHandler());
        IGmxHandler withdrawalHandler = IGmxHandler(IGmxExchangeRouter(gmxRouter).withdrawalHandler());
        address market = abi.decode(protector.reader_data(reader, SLOT), (address));
        for (uint256 i; i < deposits.length; i++) {
            GmxSetPricesParams memory prices = _keeperPrices(depositHandler.oracle(), market);
            vm.prank(GMX_ORDER_KEEPER);
            depositHandler.executeDeposit(deposits[i], prices);
        }
        for (uint256 i; i < withdrawals.length; i++) {
            GmxSetPricesParams memory prices = _keeperPrices(withdrawalHandler.oracle(), market);
            vm.prank(GMX_ORDER_KEEPER);
            withdrawalHandler.executeWithdrawal(withdrawals[i], prices);
        }
    }

    /// @dev Prices of the market's index, long and short tokens from GMX's own reference feeds, served through the
    ///      provider GMX configures for the token on this oracle.
    function _keeperPrices(address oracle, address market) internal returns (GmxSetPricesParams memory p) {
        IGmxMarketReader.MarketProps memory m = IGmxMarketReader(gmxReader).getMarket(GMX_DATA_STORE, market);
        address[] memory tokens = new address[](3);
        uint256 count;
        address[3] memory candidates = [m.indexToken, m.longToken, m.shortToken];
        for (uint256 i; i < 3; i++) {
            bool seen = candidates[i] == address(0);
            for (uint256 j; j < count; j++) {
                if (tokens[j] == candidates[i]) seen = true;
            }
            if (!seen) tokens[count++] = candidates[i];
        }
        p.tokens = new address[](count);
        p.providers = new address[](count);
        p.data = new bytes[](count);
        IGmxDataStore ds = IGmxDataStore(GMX_DATA_STORE);
        for (uint256 i; i < count; i++) {
            address token = tokens[i];
            address provider = ds.getAddress(keccak256(abi.encode(ORACLE_PROVIDER_FOR_TOKEN, oracle, token)));
            (, int256 answer,,,) =
                IChainlinkAggregator(ds.getAddress(keccak256(abi.encode(PRICE_FEED, token)))).latestRoundData();
            uint256 price = uint256(answer) * ds.getUint(keccak256(abi.encode(PRICE_FEED_MULTIPLIER, token))) / 1e30;
            vm.mockCall(
                provider,
                abi.encodeWithSelector(IGmxOracleProvider.getOraclePrice.selector, token),
                abi.encode(GmxValidatedPrice(token, price, price, price, price, block.timestamp, provider))
            );
            p.tokens[i] = token;
            p.providers[i] = provider;
        }
    }

    function _accountKeys(bytes32 listName) internal view returns (bytes32[] memory) {
        bytes32 key = keccak256(abi.encode(listName, address(protector)));
        uint256 count = IGmxDataStore(GMX_DATA_STORE).getBytes32Count(key);
        return IGmxDataStore(GMX_DATA_STORE).getBytes32ValuesAt(key, 0, count);
    }

    function _depositParams(address market, address longToken, address shortToken, uint256 fee, uint256 minMarketTokens)
        internal
        view
        returns (IGmxExchangeRouter.CreateDepositParams memory)
    {
        return IGmxExchangeRouter.CreateDepositParams({
            addresses: IGmxExchangeRouter.DepositAddresses({
                receiver: address(protector),
                callbackContract: address(0),
                uiFeeReceiver: address(0),
                market: market,
                initialLongToken: longToken,
                initialShortToken: shortToken,
                longTokenSwapPath: new address[](0),
                shortTokenSwapPath: new address[](0)
            }),
            minMarketTokens: minMarketTokens,
            shouldUnwrapNativeToken: false,
            executionFee: fee,
            callbackGasLimit: 0,
            dataList: new bytes32[](0)
        });
    }

    /// @dev Pre-funds the deposit vault with up to two tokens (and the native fee) and creates the request; the
    ///      request names the market's own long and short tokens.
    function _depositAction(
        address market,
        address tokenA,
        uint256 amountA,
        address tokenB,
        uint256 amountB,
        uint256 fee,
        uint256 minMarketTokens
    ) internal view returns (ProtocolAction memory action) {
        IGmxExchangeRouter.CreateDepositParams memory params;
        {
            IGmxMarketReader.MarketProps memory m = IGmxMarketReader(gmxReader).getMarket(GMX_DATA_STORE, market);
            if (minMarketTokens == FAIR_MIN) {
                uint256 longAmount = (tokenA == m.longToken ? amountA : 0) + (tokenB == m.longToken ? amountB : 0);
                uint256 shortAmount = (tokenA == m.longToken ? 0 : amountA) + (tokenB == m.longToken ? 0 : amountB);
                minMarketTokens = _fairDepositMin(market, longAmount, shortAmount);
            }
            params = _depositParams(market, m.longToken, m.shortToken, fee, minMarketTokens);
        }
        uint256 n = (fee == 0 ? 0 : 1) + (amountA == 0 ? 0 : 1) + (amountB == 0 ? 0 : 1) + 1;
        bytes[] memory calls = new bytes[](n);
        uint256 i;
        if (fee != 0) calls[i++] = abi.encodeCall(IGmxExchangeRouter.sendWnt, (GMX_DEPOSIT_VAULT, fee));
        if (amountA != 0) {
            calls[i++] = abi.encodeCall(IGmxExchangeRouter.sendTokens, (tokenA, GMX_DEPOSIT_VAULT, amountA));
        }
        if (amountB != 0) {
            calls[i++] = abi.encodeCall(IGmxExchangeRouter.sendTokens, (tokenB, GMX_DEPOSIT_VAULT, amountB));
        }
        calls[i] = abi.encodeCall(IGmxExchangeRouter.createDeposit, (params));
        action = _action(SLOT, tokenA, amountA, fee, abi.encodeCall(IGmxExchangeRouter.multicall, (calls)));
        if (amountB != 0) {
            action.approved_tokens = new IERC20Extended[](tokenA == tokenB ? 1 : 2);
            action.approved_amounts = new uint256[](tokenA == tokenB ? 1 : 2);
            action.approved_tokens[0] = IERC20Extended(tokenA);
            action.approved_amounts[0] = tokenA == tokenB ? amountA + amountB : amountA;
            if (tokenA != tokenB) {
                action.approved_tokens[1] = IERC20Extended(tokenB);
                action.approved_amounts[1] = amountB;
            }
        }
    }

    function _withdrawalAction(address market, uint256 gmAmount, uint256 fee)
        internal
        view
        returns (ProtocolAction memory)
    {
        (uint256 longOut, uint256 shortOut) = _withdrawalQuote(market, gmAmount);
        return _withdrawalAction(market, gmAmount, fee, _withinLimit(longOut), _withinLimit(shortOut));
    }

    function _withdrawalAction(address market, uint256 gmAmount, uint256 fee, uint256 minLong, uint256 minShort)
        internal
        view
        returns (ProtocolAction memory)
    {
        IGmxExchangeRouter.CreateWithdrawalParams memory params = IGmxExchangeRouter.CreateWithdrawalParams({
            addresses: IGmxExchangeRouter.WithdrawalAddresses({
                receiver: address(protector),
                callbackContract: address(0),
                uiFeeReceiver: address(0),
                market: market,
                longTokenSwapPath: new address[](0),
                shortTokenSwapPath: new address[](0)
            }),
            minLongTokenAmount: minLong,
            minShortTokenAmount: minShort,
            shouldUnwrapNativeToken: false,
            executionFee: fee,
            callbackGasLimit: 0,
            dataList: new bytes32[](0)
        });
        bytes[] memory calls = new bytes[](fee == 0 ? 2 : 3);
        uint256 i;
        if (fee != 0) calls[i++] = abi.encodeCall(IGmxExchangeRouter.sendWnt, (GMX_WITHDRAWAL_VAULT, fee));
        calls[i++] = abi.encodeCall(IGmxExchangeRouter.sendTokens, (market, GMX_WITHDRAWAL_VAULT, gmAmount));
        calls[i] = abi.encodeCall(IGmxExchangeRouter.createWithdrawal, (params));
        return _action(SLOT, market, gmAmount, fee, abi.encodeCall(IGmxExchangeRouter.multicall, (calls)));
    }

    /// @dev GM the GMX Reader quotes for a deposit at the Protector's prices, with the keeper's deposit pricing.
    function _depositQuote(address market, uint256 longAmount, uint256 shortAmount) internal view returns (uint256) {
        (Market.Props memory m, MarketUtils.MarketPrices memory prices) = _marketPrices(market);
        return IReader(gmxReader)
            .getDepositAmountOut(
                GMX_DATA_STORE, m, prices, longAmount, shortAmount, address(0), SWAP_PRICING_DEPOSIT, true
            );
    }

    function _withdrawalQuote(address market, uint256 gmAmount) internal view returns (uint256, uint256) {
        (Market.Props memory m, MarketUtils.MarketPrices memory prices) = _marketPrices(market);
        return IReader(gmxReader)
            .getWithdrawalAmountOut(GMX_DATA_STORE, m, prices, gmAmount, address(0), SWAP_PRICING_WITHDRAWAL);
    }

    function _fairDepositMin(address market, uint256 longAmount, uint256 shortAmount) internal view returns (uint256) {
        return _withinLimit(_depositQuote(market, longAmount, shortAmount));
    }

    function _withinLimit(uint256 quote) internal view returns (uint256) {
        return quote - quote * protector.ACTION_BALANCE_DELTA_LIMIT() / 1e18;
    }

    /// @dev The Protector's basket feed prices per smallest unit with 30 decimals, min == max, as GMX takes them.
    function _marketPrices(address market)
        internal
        view
        returns (Market.Props memory m, MarketUtils.MarketPrices memory prices)
    {
        m = IReader(gmxReader).getMarket(GMX_DATA_STORE, market);
        (IERC20Extended[] memory tokens, uint256[] memory feedPrices, TokenConfig[] memory configs) =
            protector.getTokensInfo(true, true, false);
        for (uint256 i; i < tokens.length; i++) {
            uint256 price = feedPrices[i] * 10 ** (30 - configs[i].feed_decimals - configs[i].token_decimals);
            if (address(tokens[i]) == m.indexToken) prices.indexTokenPrice = Price.Props(price, price);
            if (address(tokens[i]) == m.longToken) prices.longTokenPrice = Price.Props(price, price);
            if (address(tokens[i]) == m.shortToken) prices.shortTokenPrice = Price.Props(price, price);
        }
    }

    function _unwrapAction(uint256 amount) internal pure returns (ProtocolAction memory) {
        return _action(SLOT, address(0), 0, 0, abi.encodeWithSignature("withdraw(uint256)", amount));
    }
}
