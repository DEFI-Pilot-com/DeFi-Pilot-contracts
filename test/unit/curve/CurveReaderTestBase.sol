// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtectorExtension, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {AuxRateReader} from "../../../src/protocolReaders/AuxRateReader.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {MockProtectorTestBase, ProtectorParams, MainTokenKind} from "../../helpers/MockProtectorTestBase.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";
import {
    MockCurvePool,
    MockCurveMetaRegistry,
    MockStableSwapNGFactory,
    MockConvexBooster,
    MockStakeDaoAccountant,
    MockStakeDaoProtocolController
} from "./CurveProtocolMocks.sol";

/// @notice Mock stand of the Curve, Convex and Stake DAO libraries behind ProdReader2, on Arbitrum's chain id unless a
///         test switches to Ethereum. USDC main token; basket WETH $3000, USDC, USDT, DAI $1, CRV $0.5,
///         WBTC $60000; EURC $1.1 listed as aux 0 and active. One meta registry serves Curve, Convex and Stake DAO, as
///         in the deployment configs.
abstract contract CurveReaderTestBase is MockProtectorTestBase {
    uint8 internal constant STAKEDAO_REWARDS_INDEX = 0;
    uint8 internal constant CURVE_INDEX = 1;
    uint8 internal constant CURVE_LAST_INDEX = 32;
    uint8 internal constant CONVEX_DEPOSIT_INDEX = 33;
    uint8 internal constant CONVEX_DEPOSIT_LAST_INDEX = 64;
    uint8 internal constant CONVEX_REWARDS_INDEX = 65;
    uint8 internal constant CONVEX_REWARDS_LAST_INDEX = 96;
    uint8 internal constant STAKEDAO_VAULT_INDEX = 97;
    uint8 internal constant STAKEDAO_VAULT_LAST_INDEX = 128;
    uint8 internal constant EURC_AUX_INDEX = 0;

    uint256 internal constant ETHEREUM_CHAIN_ID = 1;
    uint256 internal constant ARBITRUM_CHAIN_ID = 42161;
    bytes4 internal constant CURVE_PROTOCOL_ID = 0xc715e373;

    // Curve pools on the owner's allow list (curve-whitelist-final-2026-11-06.md, DECISIONS 107): only a pool at one of
    // these addresses can be stored in a Curve, Convex or Stake DAO slot, so the mock pools are deployed there
    address[8] internal ARBITRUM_LISTED_POOLS = [
        0x960ea3e3C7FB317332d990873d354E18d7645590,
        0x7f90122BF0700F9E7e1F688fe926940E8839F353,
        0x186cF879186986A20aADFb7eAD50e3C20cb26CeC,
        0x82670f35306253222F8a165869B28c64739ac62e,
        0x49b720F1Aab26260BEAec93A7BeB5BF2925b2A8F,
        0x73aF1150F265419Ef8a5DB41908B700C32D49135,
        0xec090cf6DD891D2d014beA6edAda6e05E025D93d,
        0x3aDf984c937FA6846E5a24E0A68521Bdaf767cE1
    ];
    address[4] internal ETHEREUM_LISTED_POOLS = [
        0xbEbc44782C7dB0a1A60Cb6fe97d0b483032FF1C7,
        0x21E27a5E5513D6e65C4f830167390997aA84843a,
        0xC2921134073151490193AC7369313c8e0b08e1E7,
        0xc061caa073f3d95F80f8e5428d32D2d76F5e1622
    ];

    address internal ADMIN = makeAddr("aux admin");
    address internal OUTSIDER = makeAddr("outsider");
    address internal LP_HOLDER = makeAddr("lp holder");

    MockToken internal usdt;
    MockToken internal dai;
    MockToken internal crv;
    MockToken internal wbtc;
    MockToken internal eurc;
    MockPriceFeed internal usdtFeed;
    MockPriceFeed internal daiFeed;
    MockPriceFeed internal crvFeed;
    MockPriceFeed internal wbtcFeed;
    MockPriceFeed internal eurcFeed;

    MockCurveMetaRegistry internal registry;
    MockStableSwapNGFactory internal ngFactory;
    MockConvexBooster internal booster;
    MockStakeDaoProtocolController internal controller;
    MockStakeDaoAccountant internal accountant;

    ProdReader2 internal reader;
    AuxRateReader internal auxReader;
    uint8 internal readerIndex;
    uint8 internal auxReaderIndex;
    uint256 internal listedPoolsUsed;

    function setUp() public virtual {
        vm.chainId(ARBITRUM_CHAIN_ID);
        vm.warp(1_760_000_000);

        weth = new MockToken("Wrapped Ether", "WETH", 18, false);
        usdc = new MockToken("USD Coin", "USDC", 6, false);
        usdt = new MockToken("Tether USD", "USDT", 6, true);
        dai = new MockToken("Dai Stablecoin", "DAI", 18, false);
        crv = new MockToken("Curve DAO Token", "CRV", 18, false);
        wbtc = new MockToken("Wrapped BTC", "WBTC", 8, false);
        eurc = new MockToken("Euro Coin", "EURC", 6, false);
        wethFeed = new MockPriceFeed(3000e8, 8);
        usdcFeed = new MockPriceFeed(1e8, 8);
        usdtFeed = new MockPriceFeed(1e8, 8);
        daiFeed = new MockPriceFeed(1e8, 8);
        crvFeed = new MockPriceFeed(0.5e8, 8);
        wbtcFeed = new MockPriceFeed(60000e8, 8);
        eurcFeed = new MockPriceFeed(1.1e8, 8);
        mainToken = usdc;
        mainTokenFeed = usdcFeed;

        registry = new MockCurveMetaRegistry();
        ngFactory = new MockStableSwapNGFactory();
        booster = new MockConvexBooster();
        controller = new MockStakeDaoProtocolController();
        accountant = new MockStakeDaoAccountant(address(crv), address(controller), CURVE_PROTOCOL_ID);
        controller.setAccountant(CURVE_PROTOCOL_ID, address(accountant));
        reader = _deployReader(address(registry), address(ngFactory), address(booster), address(accountant));

        auxReader = new AuxRateReader(ADMIN);
        AuxRateReader.AuxFeed[] memory eurcFeeds = new AuxRateReader.AuxFeed[](1);
        eurcFeeds[0] =
            AuxRateReader.AuxFeed({feed: IChainlinkAggregator(address(eurcFeed)), heartbeat_minutes: type(uint16).max});
        vm.prank(ADMIN);
        auxReader.addAuxToken(IERC20Extended(address(eurc)), false, 6, true, 0.5e18, 2e18, eurcFeeds);

        bool readerFirst = address(reader) < address(auxReader);
        readerIndex = readerFirst ? 0 : 1;
        auxReaderIndex = readerFirst ? 1 : 0;
        protector = _deployCurveProtector(_basketTokenConfigs());
    }

    /// @dev Active Protector with both readers, all slots permitted and EURC aux active.
    function _deployCurveProtector(TokenConfig[] memory tokenConfigs) internal returns (ProtectorV2 deployed) {
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](2);
        readers[readerIndex] = IProtocolReaderV2(address(reader));
        readers[auxReaderIndex] = IProtocolReaderV2(address(auxReader));
        bytes32[] memory permissions = new bytes32[](2);
        permissions[0] = bytes32(type(uint256).max);
        permissions[1] = bytes32(type(uint256).max);

        ProtectorParams memory params;
        params.main_token_kind = MainTokenKind.USDC;
        params.max_mt_total_tvl = type(uint128).max;
        Config memory config = _buildConfig(params, readers, permissions);
        config.tokens = tokenConfigs;
        config.aux_reader_index = auxReaderIndex + 1;
        config.action_lock_seconds = 1;
        deployed = new ProtectorV2(config);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(deployed))).toggleActiveState("");

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(EURC_AUX_INDEX, hex"00");
        actions[0].reader_index = auxReaderIndex;
        vm.prank(PILOT);
        deployed.performMultipleActions(actions, "");
    }

    function _deployReader(address curveRegistry, address stableNgFactory, address convexBooster, address sdAccountant)
        internal
        returns (ProdReader2)
    {
        return new ProdReader2(
            curveRegistry,
            stableNgFactory,
            curveRegistry,
            convexBooster,
            curveRegistry,
            sdAccountant,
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
    }

    function _basketTokenConfigs() internal view returns (TokenConfig[] memory configs) {
        configs = new TokenConfig[](6);
        configs[0] = _buildTokenConfig(weth, wethFeed);
        configs[1] = _buildTokenConfig(usdc, usdcFeed);
        configs[2] = _buildTokenConfig(usdt, usdtFeed);
        configs[3] = _buildTokenConfig(dai, daiFeed);
        configs[4] = _buildTokenConfig(crv, crvFeed);
        configs[5] = _buildTokenConfig(wbtc, wbtcFeed);
        for (uint256 i = 1; i < configs.length; i++) {
            for (uint256 j = i; j > 0 && address(configs[j].token) < address(configs[j - 1].token); j--) {
                (configs[j], configs[j - 1]) = (configs[j - 1], configs[j]);
            }
        }
    }

    /// @dev Mock pool at the next unused address of the current chain's allow list.
    function _newPool(uint256 virtualPrice, bool cryptoswap) internal returns (MockCurvePool) {
        address at = block.chainid == ETHEREUM_CHAIN_ID
            ? ETHEREUM_LISTED_POOLS[listedPoolsUsed++]
            : ARBITRUM_LISTED_POOLS[listedPoolsUsed++];
        return _poolAt(at, virtualPrice, cryptoswap);
    }

    /// @dev Mock pool code placed at `at`; its storage starts empty, so the constructor's state is set again.
    function _poolAt(address at, uint256 virtualPrice, bool cryptoswap) internal returns (MockCurvePool pool) {
        vm.etch(at, address(new MockCurvePool(virtualPrice, cryptoswap)).code);
        pool = MockCurvePool(at);
        pool.setVirtualPrice(virtualPrice);
        pool.setCryptoswap(cryptoswap);
    }

    /// @dev Mock pool at an address outside every chain's allow list.
    function _newUnlistedPool(uint256 virtualPrice, bool cryptoswap) internal returns (MockCurvePool) {
        return new MockCurvePool(virtualPrice, cryptoswap);
    }

    /// @dev 3pool-like StableSwap NG pool, its own LP token: 1M DAI, 1M USDC, 1M USDT, LP supply 2.5M, virtual price
    ///      1.2 = D / supply of the balanced pool. No stored_rates, so the plain 10 ** (36 - decimals) rates apply.
    function _deployStablePool() internal returns (MockCurvePool pool) {
        pool = _newPool(1.2e18, false);
        pool.mint(LP_HOLDER, 2_500_000e18);
        registry.setPool(address(pool), address(pool), _stableCoins(), _stableBalances());
    }

    /// @dev Coins and balances of the 3pool-like fixture.
    function _stableCoins() internal view returns (address[] memory coins) {
        coins = new address[](3);
        coins[0] = address(dai);
        coins[1] = address(usdc);
        coins[2] = address(usdt);
    }

    function _stableBalances() internal pure returns (uint256[] memory balances) {
        balances = new uint256[](3);
        balances[0] = 1_000_000e18;
        balances[1] = 1_000_000e6;
        balances[2] = 1_000_000e6;
    }

    /// @dev Twocrypto-like USDC/WETH pool, its own LP token, balanced at price_scale 3000 = the oracle: 3M USDC and
    ///      1000 WETH, D = 6M, xcp = sqrt(D / 2 * D / (2 * 3000)) = 54772.255750516611345696e18, LP supply 50000, so
    ///      virtual price = 1e18 * xcp / supply.
    function _deployCryptoPool() internal returns (MockCurvePool pool) {
        pool = _newPool(1_095445115010332226, true);
        pool.mint(LP_HOLDER, 50_000e18);
        pool.setPrices(3000e18, 3000e18);
        address[] memory coins = new address[](2);
        coins[0] = address(usdc);
        coins[1] = address(weth);
        uint256[] memory balances = new uint256[](2);
        balances[0] = 3_000_000e6;
        balances[1] = 1_000e18;
        registry.setPool(address(pool), address(pool), coins, balances);
    }

    /// @dev Moves LP from the holder of the fixture's whole supply, so the supply stays what the fixture describes.
    function _moveLp(MockToken lpToken, address to, uint256 amount) internal {
        vm.prank(LP_HOLDER);
        lpToken.transfer(to, amount);
    }

    function _activate(uint8 contractIndex, bytes memory readerData) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(contractIndex, readerData);
        actions[0].reader_index = readerIndex;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
    }

    function _setAuxActive(uint8 auxIndex, bool active) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(auxIndex, active ? bytes(hex"00") : bytes(""));
        actions[0].reader_index = auxReaderIndex;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
    }

    function _mockReaderData(uint8 contractIndex, bytes memory readerData) internal {
        vm.mockCall(
            address(protector),
            abi.encodeCall(protector.reader_data, (IProtocolReaderV2(address(reader)), contractIndex)),
            abi.encode(readerData)
        );
    }

    function _checkReaderData(uint8 contractIndex, bytes memory readerData) internal view returns (bool) {
        return reader.checkReaderData(protector, contractIndex, readerData);
    }

    /// @dev Amounts the reader reports for one slot: asset and debt entries of `token` summed separately.
    function _reported(uint8 contractIndex, address token)
        internal
        view
        returns (uint256 assetAmount, uint256 debtAmount)
    {
        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << contractIndex));
        for (uint256 i; i < tokens.length; i++) {
            if (address(tokens[i]) != token) continue;
            if (isDebt[i]) debtAmount += amounts[i];
            else assetAmount += amounts[i];
        }
    }

    function _makeStale(address feed) internal {
        vm.mockCall(
            feed,
            abi.encodeCall(IChainlinkAggregator.latestRoundData, ()),
            abi.encode(uint80(1), int256(1e8), block.timestamp - 60 days, block.timestamp - 60 days, uint80(1))
        );
    }
}
