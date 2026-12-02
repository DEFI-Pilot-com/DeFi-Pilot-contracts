// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {
    ActionType,
    Config,
    ProtectorV2,
    ProtocolAction,
    TokenConfig,
    AUX_RATE_SCALE
} from "../../src/ProtectorV2.sol";
import {DeploymentConfigV2} from "../../script/deploy/DeploymentConfigV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {AuxRateReader} from "../../src/protocolReaders/AuxRateReader.sol";

contract MockAuxDebtReader is IProtocolReaderV2 {
    uint8 internal immutable AUX_INDEX;
    uint256 internal debt_amount;

    constructor(uint8 aux_index) {
        AUX_INDEX = aux_index;
    }

    function setDebt(uint256 amount) external {
        debt_amount = amount;
    }

    function getLibraryInfo() external pure returns (string[] memory info) {
        info = new string[](1);
        info[0] = "0 MockAuxDebtReader";
    }

    function getTokenBalances(ProtectorV2 protector, bytes32 flags) external view
        returns (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory is_debt)
    {
        if (flags == 0 || debt_amount == 0) {
            return (new IERC20Extended[](0), new uint256[](0), new bool[](0));
        }

        tokens = new IERC20Extended[](1);
        amounts = new uint256[](1);
        is_debt = new bool[](1);
        tokens[0] = protector.getAuxTokensInfo(false)[AUX_INDEX];
        amounts[0] = debt_amount;
        is_debt[0] = true;
    }

    function checkReaderData(ProtectorV2, uint8, bytes calldata) external pure returns (bool) {
        return false;
    }

    function getActionTypeBySelector(ProtectorV2, uint8, bytes4) external pure
        returns (ActionType, address, address)
    {
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    function getActionTypeByCalldata(ProtectorV2, uint8, bytes calldata) external pure
        returns (ActionType, address, address)
    {
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }
}

contract AuxDebtBalanceTest is Test {
    address internal constant SUSDS = 0x5875eEE11Cf8398102FdAd704C9E96607675467a;
    address internal constant SUSDS_USDS_FEED = 0x906B24a339b848369B24Dc9Ed368b947fB9693bf;
    address internal constant USDS_USD_FEED = 0x2330aaE3bca5F05169d5f4597964D44522F62930;

    uint8 internal constant SUSDS_AUX_INDEX = 0;

    address internal PILOT = makeAddr("pilot");
    address internal PLATFORM = makeAddr("platform");
    address internal ADMIN = makeAddr("admin");

    AuxRateReader internal auxReader;
    MockAuxDebtReader internal debtReader;
    ProtectorV2 internal protector;

    uint8 internal auxReaderIndex;
    uint8 internal debtReaderIndex;

    function setUp() external {
        vm.createSelectFork(vm.envString("ALCHEMY_BASE_URL"));

        auxReader = new AuxRateReader(ADMIN);
        AuxRateReader.AuxFeed[] memory susdsFeeds = new AuxRateReader.AuxFeed[](2);
        susdsFeeds[0] = AuxRateReader.AuxFeed({
            feed: IChainlinkAggregator(SUSDS_USDS_FEED),
            heartbeat_minutes: 1440
        });
        susdsFeeds[1] = AuxRateReader.AuxFeed({
            feed: IChainlinkAggregator(USDS_USD_FEED),
            heartbeat_minutes: 1440
        });
        vm.prank(ADMIN);
        auxReader.addAuxToken(IERC20Extended(SUSDS), false, 18, true, 0.5e18, 5e18, susdsFeeds);
        debtReader = new MockAuxDebtReader(SUSDS_AUX_INDEX);

        bool auxFirst = address(auxReader) < address(debtReader);
        auxReaderIndex = auxFirst ? 0 : 1;
        debtReaderIndex = auxFirst ? 1 : 0;

        Config memory config = DeploymentConfigV2.getBaseMainnetConfig();
        config.action_lock_seconds = 1;
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.protocol_readers = new IProtocolReaderV2[](2);
        config.protocol_readers[auxReaderIndex] = IProtocolReaderV2(address(auxReader));
        config.protocol_readers[debtReaderIndex] = IProtocolReaderV2(address(debtReader));
        config.contract_permissions = new bytes32[](2);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.contract_permissions[1] = bytes32(type(uint256).max);
        config.aux_reader_index = auxReaderIndex + 1;

        protector = new ProtectorV2(config);

        _activate(auxReaderIndex, SUSDS_AUX_INDEX);
        _activate(debtReaderIndex, 0);
    }

    function test_AuxDebt_ReducesMainTokenTotalBalanceByRatedAmount() external {
        int256 before = protector.getMainTokenTotalBalance();

        uint256 debtAmount = 1000 * 10 ** 18;
        debtReader.setDebt(debtAmount);

        int256 afterDebt = protector.getMainTokenTotalBalance();
        assertEq(before - afterDebt, int256(Math.mulDiv(debtAmount, _expectedRate(), AUX_RATE_SCALE)));
    }

    function test_AuxDebt_CancelsOutMatchingAuxBalance() external {
        uint256 amount = 1000 * 10 ** 18;
        deal(SUSDS, address(protector), amount);

        int256 withBalanceOnly = protector.getMainTokenTotalBalance();
        debtReader.setDebt(amount);

        assertEq(protector.getMainTokenTotalBalance(), withBalanceOnly - int256(_ratedAmount(amount)));
    }

    function _activate(uint8 reader_index, uint8 contract_index) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = ProtocolAction({
            reader_index: reader_index,
            contract_index: type(uint8).max,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: bytes.concat(bytes1(contract_index), hex"00"),
            relative_amount_slot_indexes: new bytes(0)
        });
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function _ratedAmount(uint256 amount) internal view returns (uint256) {
        return Math.mulDiv(amount, _expectedRate(), AUX_RATE_SCALE);
    }

    function _expectedRate() internal view returns (uint256 rate) {
        (, int256 p1,,,) = IChainlinkAggregator(SUSDS_USDS_FEED).latestRoundData();
        (, int256 p2,,,) = IChainlinkAggregator(USDS_USD_FEED).latestRoundData();
        TokenConfig memory weth = protector.getToken(protector.MAIN_TOKEN_INDEX());
        (, int256 pWeth,,,) = weth.price_feed.latestRoundData();

        rate = Math.mulDiv(AUX_RATE_SCALE, uint256(p1), 10 ** IChainlinkAggregator(SUSDS_USDS_FEED).decimals());
        rate = Math.mulDiv(rate, uint256(p2), 10 ** IChainlinkAggregator(USDS_USD_FEED).decimals());
        rate = Math.mulDiv(
            rate,
            10 ** (uint256(weth.price_feed.decimals()) + uint256(weth.token_decimals)),
            uint256(pWeth) * 10 ** uint256(18)
        );
    }
}
