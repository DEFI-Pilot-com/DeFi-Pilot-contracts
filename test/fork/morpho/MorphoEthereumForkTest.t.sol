// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {IMorphoBase, IMorphoStaticTyping, Id, MarketParams} from "../../../src/interfaces/morpho/IMorphoMarket.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IMorphoVault} from "../../../src/interfaces/morpho/IMorphoVault.sol";
import {IVaultV2Factory} from "../../../src/interfaces/morpho/IVaultV2Factory.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IVaultV2Extra, MorphoForkBase} from "./MorphoForkBase.sol";

contract MorphoEthereumForkTest is MorphoForkBase {
    uint256 internal constant FORK_BLOCK = 26_286_000;

    // docs.morpho.org/developers/contracts/addresses (Ethereum)
    address internal constant MORPHO = 0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb;
    address internal constant VAULT_V2_FACTORY = 0xA1D94F746dEfa1928926b84fB2596c06926C0405;
    // developers.uniswap.org deployments (Ethereum): Universal Router, Permit2
    address internal constant UNIVERSAL_ROUTER = 0x66a9893cC07D91D95644AEDD05D03f95e1dBA8Af;
    address internal constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;

    // Tokens as returned by Morpho.idToMarketParams and VaultV2.asset of the positions below
    address internal constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address internal constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address internal constant CBBTC = 0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf;
    address internal constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;
    address internal constant USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;
    address internal constant PYUSD = 0x6c3ea9036406852006290770BEdFcAbA0e23A0e8;
    address internal constant SUSDE = 0x9D39A5DE30e57443BfF2A8307A4256c8797A3497;
    address internal constant WSTETH = 0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0;
    address internal constant RLUSD = 0x8292Bb45bf1Ee4d140127049757C2E0fF06317eD;
    address internal constant USDS = 0xdC035D45d973E3EC169d2276DDab16f1e407384F;

    // Chainlink Reference Data Directory, feeds-mainnet.json (description checked on-chain at FORK_BLOCK)
    address internal constant USDC_USD_FEED = 0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6;
    address internal constant ETH_USD_FEED = 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419;
    address internal constant CBBTC_USD_FEED = 0x2665701293fCbEB223D11A08D826563EDcCE423A;
    address internal constant BTC_USD_FEED = 0xF4030086522a5bEEa4988F8cA5B36dbC97BeE88c; // WBTC priced as BTC
    address internal constant USDT_USD_FEED = 0x3E7d1eAB13ad0104d2750B8863b489D65364e32D;
    address internal constant PYUSD_USD_FEED = 0x8f1dF6D7F2db73eECE86a18b4381F4707b918FB1;
    address internal constant SUSDE_USD_FEED = 0xFF3BC18cCBd5999CE63E788A1c250a88626aD099;
    address internal constant WSTETH_USD_FEED = 0x164b276057258d81941e97B0a900D4C7B358bCe0;
    address internal constant RLUSD_USD_FEED = 0x26C46B7aD0012cA71F2298ada567dC9Af14E7f2A;
    address internal constant USDS_USD_FEED = 0xfF30586cD0F29eD462364C7e81375FC0C71219b1;

    // Morpho Blue markets of the Ethereum allow-list; oracle type and supply from the Morpho API on 27.10.2026
    // cbBTC/USDC 86%, ChainlinkOracleV2, $343M
    bytes32 internal constant CBBTC_USDC = 0x64d65c9a2d91c36d56fbc42d69e979335320169b3df63bf92789e2c8883fcc64;
    // WBTC/USDC 86%, ChainlinkOracle v1, $128M
    bytes32 internal constant WBTC_USDC = 0x3a85e619751152991742810df6ec69ce473daef99e28a64ab2340d7b7ccfee49;
    // cbBTC/USDT 86%, custom oracle, $7.8M
    bytes32 internal constant CBBTC_USDT = 0x4fe72543c5c95cd6b5f3cb516cd235ba882e2e705fe3424db6f99dfe5811d0d3;
    // sUSDe/PYUSD 91.5%, ERC4626 share as collateral, $110M
    bytes32 internal constant SUSDE_PYUSD = 0x90ef0c5a0dc7c4de4ad4585002d44e9d411d212d2f6258e94948beecf8b4c0d5;
    // wstETH/WETH 96.5%, WETH loan, $70M
    bytes32 internal constant WSTETH_WETH = 0xb8fc70e82bc5bb53e773626fcc6a23f7eefa036918d7ef216ecfb1950a94a85e;
    // cbBTC/RLUSD 86%, 18-decimal loan token, $3.4M
    bytes32 internal constant CBBTC_RLUSD = 0xffd010618ed3cb39bb2c5de0e3e58d3d2ec9f52187a180f29723c31756a939bc;
    // WETH/USDC 86%, ChainlinkOracleV2, $9M
    bytes32 internal constant WETH_USDC = 0x94b823e6bd8ea533b4e33fbc307faea0b307301bc48763acc4d4aa4def7636cd;

    // Morpho Vault V2 of the Ethereum allow-list; liquidity adapter read on-chain at FORK_BLOCK
    // steakUSDC, liquidity adapter MorphoMarketV1AdapterV2, $110M
    address internal constant STEAK_USDC = 0xbeef088055857739C12CD3765F20b7679Def0f51;
    // senPYUSDmain, no liquidity adapter (idle only), management fee 1%/year, $367M
    address internal constant SEN_PYUSD_MAIN = 0xb576765fB15505433aF24FEe2c0325895C559FB2;
    // steakETH, WETH asset, liquidity adapter MorphoMarketV1AdapterV2, $25M
    address internal constant STEAK_ETH = 0xbeef0046fcab1dE47E41fB75BB3dC4Dfc94108E3;
    // skyMoneyUsdsFlagship, USDS (18 decimals), no liquidity adapter, $40M
    address internal constant SKY_USDS_FLAGSHIP = 0xE15fcC81118895b67b6647BBd393182dF44E11E0;

    // Types the code must refuse; Morpho API on 27.10.2026
    // sparkUSDCbc, MetaMorpho v1.1 (factory 0x1897A8997241C1cD4bD0698647e4EB7213535c24)
    address internal constant META_MORPHO_V1_1 = 0x56A76b428244a50513ec81e225a293d128fd581D;
    // steakUSDC, MetaMorpho v1.0 (factory 0xA9c3D3a366466Fa809d1Ae982Fb2c46E5fC41101)
    address internal constant META_MORPHO_V1_0 = 0xBEEF01735c132Ada46AA9aA4c54623cAA92A64CB;
    // idle market -/WBTC: no collateral, oracle or IRM, $16.4M
    bytes32 internal constant IDLE_WBTC = 0xa36e440fbc54d7ed744ae4895b2729642a8be5d488cdd477c59b54afbb90b5bf;
    // PT-reUSD-10DEC2026/USDC 91.5%, listed, $139M, not in the allow-list
    bytes32 internal constant PT_REUSD_USDC = 0x1e9d614631a7df0ec07fb05b2c8cb2491575fd1a63a33bf187a6afb295a4fc64;

    // Uniswap V3 USDC/WETH 0.05%, pool 0x88e6A0c2dDD26FEEb64F039a2c41296FcB3f5640 (factory getPool at FORK_BLOCK)
    uint24 internal constant USDC_WETH_FEE = 500;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ETHEREUM_URL"), FORK_BLOCK);
        TokenConfig[] memory tokens = new TokenConfig[](10);
        tokens[0] = _token(USDC, USDC_USD_FEED, true);
        tokens[1] = _token(WETH, ETH_USD_FEED, true);
        tokens[2] = _token(CBBTC, CBBTC_USD_FEED, true);
        tokens[3] = _token(WBTC, BTC_USD_FEED, true);
        tokens[4] = _token(USDT, USDT_USD_FEED, true);
        tokens[5] = _token(PYUSD, PYUSD_USD_FEED, true);
        tokens[6] = _token(SUSDE, SUSDE_USD_FEED, true);
        tokens[7] = _token(WSTETH, WSTETH_USD_FEED, true);
        tokens[8] = _token(RLUSD, RLUSD_USD_FEED, true);
        tokens[9] = _token(USDS, USDS_USD_FEED, true);
        _deployStand(MORPHO, VAULT_V2_FACTORY, UNIVERSAL_ROUTER, PERMIT2, USDC, WETH, address(0), tokens);
    }

    function test_Config_MorphoAddressesMatchOfficialRegistry() external pure {
        ProtocolAddressesConfig.Dev1ReaderConfig memory config = ProtocolAddressesConfig.getEthereumMainnetConfig();
        assertEq(config.morphoMarket, MORPHO);
        assertEq(config.morphoVaultV2Factory, VAULT_V2_FACTORY);
    }

    // --- Morpho Blue ---

    function test_BlueLender_CbBtcUsdc_ChainlinkOracleV2Market() external {
        _lenderLifecycle(CBBTC_USDC, 15_000e6);
    }

    function test_BlueLender_CbBtcRlusd_EighteenDecimalLoanToken() external {
        _lenderLifecycle(CBBTC_RLUSD, 15_000e18);
    }

    function test_BlueBorrower_CbBtcUsdc_ChainlinkOracleV2Market() external {
        _borrowerLifecycle(CBBTC_USDC, 0.5e8, 15_000e6);
    }

    function test_BlueBorrower_WbtcUsdc_ChainlinkOracleV1Market() external {
        _borrowerLifecycle(WBTC_USDC, 0.3e8, 8_000e6);
    }

    function test_BlueBorrower_CbBtcUsdt_CustomOracleMarket() external {
        _borrowerLifecycle(CBBTC_USDT, 0.3e8, 8_000e6);
    }

    function test_BlueBorrower_SUsdePyusd_Erc4626CollateralMarket() external {
        _borrowerLifecycle(SUSDE_PYUSD, 10_000e18, 6_000e6);
    }

    function test_BlueBothSides_WstEthWeth_WethLoanMarket() external {
        _bothSidesLifecycle(WSTETH_WETH, 2e18, 3e18, 2.5e18);
    }

    /// @dev Market fee (up to 25% of the interest, minted as supply shares to the fee recipient) is off on every listed
    ///      market at FORK_BLOCK; the Morpho owner switches it on here, as governance may.
    function test_BlueLender_CbBtcUsdc_MarketFeeSwitchedOn() external {
        MarketParams memory mp = _params(CBBTC_USDC);
        vm.prank(IMorphoBase(MORPHO).owner());
        IMorphoBase(MORPHO).setFee(mp, 0.1e18);
        _lenderLifecycle(CBBTC_USDC, 15_000e6);
    }

    function test_BlueShareInputs_CbBtcUsdc_SupplyAndBorrowByShares() external {
        MarketParams memory mp = _params(CBBTC_USDC);
        _give(USDC, 10_000e6);
        _give(CBBTC, 0.3e8);
        (uint128 supplyAssets, uint128 supplyShares, uint128 borrowAssets, uint128 borrowShares,,) =
            IMorphoStaticTyping(MORPHO).market(Id.wrap(CBBTC_USDC));
        uint256 sharesToSupply = 5_000e6 * (uint256(supplyShares) + 1e6) / (uint256(supplyAssets) + 1);
        uint256 sharesToBorrow = 3_000e6 * (uint256(borrowShares) + 1e6) / (uint256(borrowAssets) + 1);

        ProtocolAction[] memory enter = new ProtocolAction[](4);
        enter[0] = _activateContract(MARKET_INDEX, abi.encode(CBBTC_USDC));
        enter[1] = _call(
            MARKET_INDEX,
            USDC,
            type(uint256).max,
            abi.encodeCall(IMorphoBase.supply, (mp, 0, sharesToSupply, address(protector), ""))
        );
        enter[2] = _supplyCollateral(MARKET_INDEX, mp, 0.3e8);
        enter[3] = _call(
            MARKET_INDEX,
            address(0),
            0,
            abi.encodeCall(IMorphoBase.borrow, (mp, 0, sharesToBorrow, address(protector), address(protector)))
        );
        _run(enter);
        (uint256 heldSupply, uint256 heldBorrow,) = _position(mp);
        assertEq(heldSupply, sharesToSupply, "supply shares as asked");
        assertEq(heldBorrow, sharesToBorrow, "borrow shares as asked");
        _assertNav(_marketNav(mp), "entered by shares");

        ProtocolAction[] memory exit = new ProtocolAction[](4);
        exit[0] = _repay(MARKET_INDEX, mp, 0, heldBorrow, type(uint256).max);
        exit[1] = _withdrawCollateral(MARKET_INDEX, mp, 0.3e8);
        exit[2] = _withdraw(MARKET_INDEX, mp, 0, heldSupply);
        exit[3] = _activateContract(MARKET_INDEX, "");
        _run(exit);
        _assertNav(_marketNav(mp), "exit");
    }

    /// @dev Liquidation is not a pilot action, but the protector must value what is left and free the slot after it:
    ///      a partial liquidation first, then a full seizure that leaves debt behind for Morpho to write off.
    function test_BlueBorrower_CbBtcUsdc_LiquidatedByThirdPartyThenBadDebtWrittenOff() external {
        MarketParams memory mp = _params(CBBTC_USDC);
        _give(CBBTC, 0.2e8);
        ProtocolAction[] memory enter = new ProtocolAction[](3);
        enter[0] = _activateContract(MARKET_INDEX, abi.encode(CBBTC_USDC));
        enter[1] = _supplyCollateral(MARKET_INDEX, mp, 0.2e8);
        enter[2] = _borrow(MARKET_INDEX, mp, 12_000e6);
        _run(enter);
        _assertNav(_marketNav(mp), "borrowed");

        address liquidator = makeAddr("liquidator");
        deal(USDC, liquidator, 100_000e6);
        vm.prank(liquidator);
        IERC20Extended(USDC).approve(MORPHO, type(uint256).max);
        (bool ok, bytes memory price) = mp.oracle.staticcall(abi.encodeWithSignature("price()"));
        assertTrue(ok);
        vm.mockCall(mp.oracle, abi.encodeWithSignature("price()"), abi.encode(abi.decode(price, (uint256)) * 80 / 100));
        vm.prank(liquidator);
        IMorphoBase(MORPHO).liquidate(mp, address(protector), 0.05e8, 0, "");
        (, uint256 borrowShares, uint256 collateral) = _position(mp);
        assertEq(collateral, 0.15e8, "part of the collateral seized");
        assertGt(borrowShares, 0);
        _assertNav(_marketNav(mp), "after partial liquidation");

        vm.mockCall(mp.oracle, abi.encodeWithSignature("price()"), abi.encode(abi.decode(price, (uint256)) * 50 / 100));
        vm.prank(liquidator);
        IMorphoBase(MORPHO).liquidate(mp, address(protector), 0.15e8, 0, "");
        vm.clearMockedCalls();
        (, borrowShares, collateral) = _position(mp);
        assertEq(borrowShares + collateral, 0, "remaining debt written off");
        _assertNav(_marketNav(mp), "after bad debt");

        _run(_activateContract(MARKET_INDEX, ""));
        assertEq(uint256(_flags()) & (1 << MARKET_INDEX), 0, "slot freed");
    }

    // --- Morpho Vault V2 ---

    function test_VaultV2_SteakUsdc_LiquidityAdapterVault() external {
        _vaultLifecycle(STEAK_USDC, 10_000e6, 5_000e6, 4_000e6);
    }

    function test_VaultV2_SenPyusdMain_IdleOnlyVaultWithManagementFee() external {
        _vaultLifecycle(SEN_PYUSD_MAIN, 10_000e6, 5_000e6, 4_000e6);
    }

    function test_VaultV2_SteakEth_WethVaultWithLiquidityAdapter() external {
        _vaultLifecycle(STEAK_ETH, 4e18, 1e18, 2e18);
    }

    function test_VaultV2_SkyUsdsFlagship_IdleOnlyEighteenDecimalVault() external {
        _vaultLifecycle(SKY_USDS_FLAGSHIP, 10_000e18, 5_000e18, 4_000e18);
    }

    // --- Morpho flash loan in a batch ---

    function test_FlashLoan_WethUsdc_LeverageOpenAndClose() external {
        _flashLeverageCycle(WETH_USDC, 1e18, USDC_WETH_FEE);
    }

    /// @dev R-LEND-2 = K-03 = CHK-FLASH-2, accepted (decision 204), "Morpho inside Morpho": a nested repay with its
    ///      own approval of the loan token to the same Morpho would reset the allowance Morpho needs to pull the flash
    ///      loan back; by the recipe the repay carries no approved_tokens and the flash loan approves loan + repay.
    function test_FlashLoan_WethUsdc_DeleverageWithLoanTokenFlash() external {
        MarketParams memory mp = _params(WETH_USDC);
        _give(WETH, 2e18);
        ProtocolAction[] memory open = new ProtocolAction[](6);
        open[0] = _activateContract(MARKET_INDEX, abi.encode(WETH_USDC));
        open[1] = _activateContract(FLASH_LOAN_INDEX, hex"00");
        open[2] = _activateContract(PERMIT2_INDEX, hex"00");
        open[3] = _activateContract(ROUTER_INDEX, hex"00");
        open[4] = _supplyCollateral(MARKET_INDEX, mp, 2e18);
        open[5] = _borrow(MARKET_INDEX, mp, _convert(WETH, 1e18, USDC));
        _run(open);
        int256 navOpen = protector.getMainTokenTotalBalance();

        (, uint256 borrowShares, uint256 collateral) = _position(mp);
        uint256 debt = _debtExit(mp);
        uint256 sellWeth = _convert(USDC, debt, WETH) * 1015 / 1000;
        ProtocolAction[] memory unwind = new ProtocolAction[](3);
        unwind[0] = _repay(MARKET_INDEX, mp, 0, borrowShares, 0);
        unwind[0].approved_tokens = new IERC20Extended[](0);
        unwind[0].approved_amounts = new uint256[](0);
        unwind[1] = _withdrawCollateral(MARKET_INDEX, mp, collateral);
        unwind[2] = _swap(WETH, USDC_WETH_FEE, USDC, sellWeth);

        ProtocolAction[] memory close = new ProtocolAction[](2);
        close[0] = _permit2Approve(WETH, sellWeth);
        close[1] = _flashLoan(USDC, debt, unwind);
        close[1].approved_amounts[0] = debt + debt + 1;
        _run(close);
        (, borrowShares, collateral) = _position(mp);
        assertEq(borrowShares + collateral, 0, "position closed");
        assertGt(protector.getMainTokenTotalBalance(), navOpen * 99 / 100, "unwind costs swap fees only");
    }

    // --- What the code refuses on purpose ---

    function test_Boundary_MetaMorphoVaultsAreRejected() external {
        assertFalse(IVaultV2Factory(VAULT_V2_FACTORY).isVaultV2(META_MORPHO_V1_1));
        assertFalse(IVaultV2Factory(VAULT_V2_FACTORY).isVaultV2(META_MORPHO_V1_0));
        _runReverts(_activateContract(VAULT_INDEX, abi.encode(META_MORPHO_V1_1)), bytes("E_43"));
        _runReverts(_activateContract(VAULT_INDEX, abi.encode(META_MORPHO_V1_0)), bytes("E_43"));
    }

    function test_Boundary_IdleMarketAndMarketOutsideAllowListAreRejected() external {
        MarketParams memory idle = _params(IDLE_WBTC);
        assertEq(idle.collateralToken, address(0));
        _runReverts(_activateContract(MARKET_INDEX, abi.encode(IDLE_WBTC)), bytes("E_43"));
        _runReverts(_activateContract(MARKET_INDEX, abi.encode(PT_REUSD_USDC)), bytes("E_43"));
    }

    function test_Boundary_VaultMintAndForceDeallocateAreNotRouted() external {
        _give(USDC, 10_000e6);
        ProtocolAction[] memory enter = new ProtocolAction[](2);
        enter[0] = _activateContract(VAULT_INDEX, abi.encode(STEAK_USDC));
        enter[1] = _deposit(VAULT_INDEX, STEAK_USDC, 5_000e6);
        _run(enter);

        bytes memory mint = abi.encodeCall(IVaultV2Extra.mint, (1e18, address(protector)));
        _runReverts(_call(VAULT_INDEX, USDC, 5_000e6, mint), bytes("E_41"));
        address adapter = IMorphoVault(STEAK_USDC).liquidityAdapter();
        bytes memory forceDeallocate =
            abi.encodeCall(IVaultV2Extra.forceDeallocate, (adapter, "", 1_000e6, address(protector)));
        _runReverts(_call(VAULT_INDEX, address(0), 0, forceDeallocate), bytes("E_41"));
    }

    function test_Boundary_BlueLiquidateAuthorizationAndMarketSlotFlashLoanAreNotRouted() external {
        MarketParams memory mp = _params(CBBTC_USDC);
        _run(_activateContract(MARKET_INDEX, abi.encode(CBBTC_USDC)));
        bytes memory liquidate = abi.encodeCall(IMorphoBase.liquidate, (mp, PILOT, 1, 0, ""));
        _runReverts(_call(MARKET_INDEX, USDC, 1e6, liquidate), bytes("E_41"));
        bytes memory authorize = abi.encodeCall(IMorphoBase.setAuthorization, (PILOT, true));
        _runReverts(_call(MARKET_INDEX, address(0), 0, authorize), bytes("E_41"));
        bytes memory flashLoan = abi.encodeCall(IMorphoBase.flashLoan, (USDC, 1e6, ""));
        _runReverts(_call(MARKET_INDEX, USDC, 1e6, flashLoan), bytes("E_41"));
    }
}
