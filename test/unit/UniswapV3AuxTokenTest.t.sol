// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Config, ProtectorV2, ProtocolAction, AUX_RATE_SCALE} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ProdReader1} from "../../src/protocolReaders/ProdReader1.sol";
import {AuxRateReader} from "../../src/protocolReaders/AuxRateReader.sol";
import {INonfungiblePositionManager} from "../../src/interfaces/uniswap/INonfungiblePositionManager.sol";
import {IUniswapV3Pool} from "../../src/interfaces/uniswap/IUniswapV3Pool.sol";

contract UniswapV3AuxTokenTest is Test {
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85;
    address internal constant OP = 0x4200000000000000000000000000000000000042;
    address internal constant WBTC = 0x68f180fcCe6836688e9084f035309E29Bf0A2095;

    address internal constant OP_USD_FEED = 0x0D276FC14719f9292D5C1eA2198673d1f4269246;
    address internal constant WBTC_USD_FEED = 0x718A5788b89454aAE3A028AE9c111A29Be6c2a6F;

    address internal constant OP_WETH_POOL = 0x68F5C0A2DE713a54991E01858Fd27a3832401849;
    address internal constant OP_WBTC_POOL = 0x0893e340eE2B0263dDaD2f3B8bD23DbA11859AEA;

    address internal constant AAVE_POOL = 0x794a61358D6845594F94dc1DB02A252b5b4814aD;
    address internal constant AAVE_DATA_PROVIDER = 0x243Aa95cAC2a25651eda86e80bEe66114413c43b;
    address internal constant UNIVERSAL_ROUTER = 0x851116D9223fabED8E56C0E6b8Ad0c31d98B3507;
    address internal constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    address internal constant UNISWAP_V3_NFPM = 0xC36442b4a4522E871399CD717aBDD847Ab11FE88;

    uint8 internal constant UNISWAP_V3_POOL_INDEX = 77;
    uint24 internal constant POOL_FEE = 3000;
    uint8 internal constant OP_AUX_INDEX = 0;
    uint8 internal constant WBTC_AUX_INDEX = 1;

    address internal PILOT = makeAddr("pilot");
    address internal PLATFORM = makeAddr("platform");
    address internal MINTER = makeAddr("minter");
    address internal ADMIN = makeAddr("admin");

    ProdReader1 internal reader;
    AuxRateReader internal auxReader;
    ProtectorV2 internal protector;

    uint8 internal v3ReaderIndex;
    uint8 internal auxReaderIndex;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_OP_URL"));

        reader = new ProdReader1(
            AAVE_DATA_PROVIDER,
            AAVE_POOL,
            UNIVERSAL_ROUTER,
            PERMIT2,
            WETH,
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            UNISWAP_V3_NFPM,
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

        auxReader = new AuxRateReader(ADMIN);

        AuxRateReader.AuxFeed[] memory opFeeds = new AuxRateReader.AuxFeed[](1);
        opFeeds[0] = AuxRateReader.AuxFeed({
            feed: IChainlinkAggregator(OP_USD_FEED),
            heartbeat_minutes: 1440
        });
        vm.prank(ADMIN);
        auxReader.addAuxToken(IERC20Extended(OP), false, 18, true, 0.01e18, 100e18, opFeeds);

        AuxRateReader.AuxFeed[] memory wbtcFeeds = new AuxRateReader.AuxFeed[](1);
        wbtcFeeds[0] = AuxRateReader.AuxFeed({
            feed: IChainlinkAggregator(WBTC_USD_FEED),
            heartbeat_minutes: 1440
        });
        vm.prank(ADMIN);
        auxReader.addAuxToken(IERC20Extended(WBTC), false, 8, true, 1_000e18, 1_000_000e18, wbtcFeeds);

        bool readerFirst = address(reader) < address(auxReader);
        v3ReaderIndex = readerFirst ? 0 : 1;
        auxReaderIndex = readerFirst ? 1 : 0;

        protector = new ProtectorV2(_buildConfig(true));
    }

    function test_GetTokenBalances_OpWethPosition_ReportsAuxLegAtAuxIndex() external {
        (uint256 tokenId, uint256 amountWeth, uint256 amountOp) = _mintToProtector(OP_WETH_POOL, WETH, OP, 0.02 ether, 500e18);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = ProtocolAction({
            reader_index: auxReaderIndex,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(OP_AUX_INDEX), hex"00"),
            relative_amount_slot_indexes: new bytes(0)
        });
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        actions[0] = ProtocolAction({
            reader_index: v3ReaderIndex,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(UNISWAP_V3_POOL_INDEX), abi.encode(tokenId)),
            relative_amount_slot_indexes: new bytes(0)
        });
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts,) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << UNISWAP_V3_POOL_INDEX));

        assertEq(amounts.length, 2);
        address mainToken = address(protector.getToken(protector.MAIN_TOKEN_INDEX()).token);
        assertApproxEqRel(_amountOf(tokens, amounts, mainToken), amountWeth, 0.05e18);
        assertApproxEqRel(_amountOf(tokens, amounts, OP), amountOp, 0.05e18);
    }

    function test_GetTokenBalances_OpWethPosition_ZeroWithoutAuxReader() external {
        protector = new ProtectorV2(_buildConfig(false));
        v3ReaderIndex = 0;

        (uint256 tokenId,,) = _mintToProtector(OP_WETH_POOL, WETH, OP, 0.02 ether, 500e18);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = ProtocolAction({
            reader_index: v3ReaderIndex,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(UNISWAP_V3_POOL_INDEX), abi.encode(tokenId)),
            relative_amount_slot_indexes: new bytes(0)
        });
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        (, uint256[] memory amounts,) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << UNISWAP_V3_POOL_INDEX));

        assertEq(amounts.length, 0);
    }

    function test_GetTokenBalances_BothTokensAux_ReportedByAddress() external {
        (uint256 tokenId, uint256 amountOp, uint256 amountWbtc) = _mintToProtector(OP_WBTC_POOL, OP, WBTC, 500e18, 0.0005e8);

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = ProtocolAction({
            reader_index: auxReaderIndex,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(OP_AUX_INDEX), hex"00"),
            relative_amount_slot_indexes: new bytes(0)
        });
        actions[1] = ProtocolAction({
            reader_index: auxReaderIndex,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(WBTC_AUX_INDEX), hex"00"),
            relative_amount_slot_indexes: new bytes(0)
        });
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        ProtocolAction[] memory registerPosition = new ProtocolAction[](1);
        registerPosition[0] = ProtocolAction({
            reader_index: v3ReaderIndex,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(UNISWAP_V3_POOL_INDEX), abi.encode(tokenId)),
            relative_amount_slot_indexes: new bytes(0)
        });
        vm.prank(PILOT);
        protector.performMultipleActions(registerPosition, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts,) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << UNISWAP_V3_POOL_INDEX));

        assertEq(amounts.length, 2);
        assertApproxEqRel(_amountOf(tokens, amounts, OP), amountOp, 0.10e18);
        assertApproxEqRel(_amountOf(tokens, amounts, WBTC), amountWbtc, 0.10e18);
    }

    function test_GetMainTokenTotalBalance_GrowsByAuxPositionValue() external {
        (uint256 tokenId, uint256 amountWeth, uint256 amountOp) = _mintToProtector(OP_WETH_POOL, WETH, OP, 0.02 ether, 500e18);

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = ProtocolAction({
            reader_index: auxReaderIndex,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(OP_AUX_INDEX), hex"00"),
            relative_amount_slot_indexes: new bytes(0)
        });
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        int256 balanceBefore = protector.getMainTokenTotalBalance();

        actions[0] = ProtocolAction({
            reader_index: v3ReaderIndex,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(UNISWAP_V3_POOL_INDEX), abi.encode(tokenId)),
            relative_amount_slot_indexes: new bytes(0)
        });
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        uint256 expected = amountWeth
            + Math.mulDiv(amountOp, protector.getAuxRate(OP_AUX_INDEX), AUX_RATE_SCALE);
        assertApproxEqRel(
            uint256(protector.getMainTokenTotalBalance() - balanceBefore), expected, 0.02e18
        );
    }

    function _mintToProtector(address pool, address token0, address token1, uint256 amount0, uint256 amount1)
        internal returns (uint256 tokenId, uint256 used0, uint256 used1)
    {
        (, int24 _tick,,,,,) = IUniswapV3Pool(pool).slot0();
        int24 _spacing = IUniswapV3Pool(pool).tickSpacing();
        int24 _aligned = (_tick / _spacing) * _spacing;
        if (_tick < 0 && _tick % _spacing != 0) _aligned -= _spacing;

        deal(token0, MINTER, amount0);
        deal(token1, MINTER, amount1);

        vm.startPrank(MINTER);
        IERC20Extended(token0).approve(UNISWAP_V3_NFPM, amount0);
        IERC20Extended(token1).approve(UNISWAP_V3_NFPM, amount1);
        (tokenId,, used0, used1) = INonfungiblePositionManager(UNISWAP_V3_NFPM).mint(
            INonfungiblePositionManager.MintParams({
                token0: token0,
                token1: token1,
                fee: POOL_FEE,
                tickLower: _aligned - 20 * _spacing,
                tickUpper: _aligned + 20 * _spacing,
                amount0Desired: amount0,
                amount1Desired: amount1,
                amount0Min: 0,
                amount1Min: 0,
                recipient: address(protector),
                deadline: block.timestamp + 30 minutes
            })
        );
        vm.stopPrank();

        assertGt(used0, 0);
        assertGt(used1, 0);
    }

    function _buildConfig(bool withAux) internal view returns (Config memory config) {
        config = DeploymentConfigV2.getOptimismMainnetConfig();
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.action_lock_seconds = 1;

        if (!withAux) {
            config.protocol_readers = new IProtocolReaderV2[](1);
            config.protocol_readers[0] = IProtocolReaderV2(address(reader));
            config.contract_permissions = new bytes32[](1);
            config.contract_permissions[0] = bytes32(type(uint256).max);
            return config;
        }

        bool readerFirst = address(reader) < address(auxReader);
        config.protocol_readers = new IProtocolReaderV2[](2);
        config.protocol_readers[0] =
            IProtocolReaderV2(readerFirst ? address(reader) : address(auxReader));
        config.protocol_readers[1] =
            IProtocolReaderV2(readerFirst ? address(auxReader) : address(reader));
        config.contract_permissions = new bytes32[](2);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.contract_permissions[1] = bytes32(type(uint256).max);
        config.aux_reader_index = readerFirst ? 2 : 1;
    }
    function _amountOf(IERC20Extended[] memory tokens, uint256[] memory amounts, address token)
        internal pure returns (uint256)
    {
        for (uint256 i = 0; i < tokens.length; i++) if (address(tokens[i]) == token) return amounts[i];
        revert("token not reported");
    }

}
