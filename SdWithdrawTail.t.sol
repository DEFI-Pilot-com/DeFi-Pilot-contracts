// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Config, ProtectorV2, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {IAccountant} from "../../../src/interfaces/stakeDAO/IAccountant.sol";
import {IRewardVault} from "../../../src/interfaces/stakeDAO/IRewardVault.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";
import {MockPriceFeed} from "../../helpers/MockPriceFeed.sol";

interface IMetaRegistryGas {
    function get_pool_from_lp_token(address lp) external view returns (address);
}

interface ISdHarvestPoc {
    function harvest(address[] calldata gauges, bytes[] calldata data, address receiver) external;
}

/// R-CRV-3. Canonical layout on Ethereum: Curve slot + Stake DAO vault slot of the same LP (the LP is aggregated, so a
/// move between the wallet and the vault changes no coin amount), CRV in the basket. The reader now reports the share
/// of rewards the accountant has not credited yet. With the CHECKPOINT policy a vault action credits them only from
/// 1 CRV up; below that the leaver forfeits the share, the report drops, and the guard sees a pure decrease.
contract SdWithdrawTail is ProtectorTestBase {
    uint256 internal constant ETH_BLOCK = 26_529_800;
    // script/deploy/ProtocolAddressesConfig.sol:240-245 (Ethereum)
    address internal constant META_REGISTRY = 0xF98B45FA17DE75FB1aD0e7aFD971b0ca00e379fC;
    address internal constant NG_FACTORY = 0x6A8cbed756804B16E05E741eDaBd5cB544AE21bf;
    address internal constant BOOSTER = 0xF403C135812408BFbE8713b5A23a04b3D48AAE31;
    address internal constant ACCOUNTANT = 0x93b4B9bd266fFA8AF68e39EDFa8cFe2A62011Ce0;
    // allow list: CurveLpValuation.sol:169 (crvUSD/USDC); vault = ProtocolController.vault(gauge) on-chain
    address internal constant CRVUSD_POOL = 0x4DEcE678ceceb27446b35C672dC7d61F30bAD69E;
    address internal constant CRVUSD_VAULT = 0xD4467fBCBd3511112D2FD1af667E745D4987C8eb;
    // allow list: CurveLpValuation.sol:170 (PayPool, PYUSD/USDC); a vault with about 2.5 LP of other holders
    address internal constant PAYPOOL = 0x383E6b4437b59fff47B619CBA855CA29342A8559;
    address internal constant PAYPOOL_VAULT = 0x82940570631CD4022652d0fDf8ac91DF8f83E3Cc;
    address internal constant PYUSD = 0x6c3ea9036406852006290770BEdFcAbA0e23A0e8;
    address internal POOL = CRVUSD_POOL;
    address internal VAULT = CRVUSD_VAULT;
    address internal COIN_B = CRVUSD;
    // chain parameters, Ethereum by default
    string internal RPC = "ALCHEMY_ETHEREUM_URL";
    uint256 internal FORK_BLOCK = ETH_BLOCK;
    address internal REG = META_REGISTRY;
    address internal NGF = NG_FACTORY;
    address internal USDC_T = USDC;
    address internal WETH_T = WETH;
    address internal CRV_T = CRV;
    address internal constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address internal constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address internal constant CRVUSD = 0xf939E0A03FB07F59A73314E73794Be0E57ac1b4E;
    address internal constant CRV = 0xD533a949740bb3306d119CC777fa900bA034cd52;
    uint8 internal constant CURVE_INDEX = 1;
    uint8 internal constant VAULT_INDEX = 97;

    ProdReader2 internal reader;
    IRewardVault internal vault = IRewardVault(CRVUSD_VAULT);
    IERC20Extended internal lp = IERC20Extended(CRVUSD_POOL);
    IERC20Extended internal crv = IERC20Extended(CRV);
    MockPriceFeed internal crvFeed;

    /// Arbitrum, HARVEST policy: script/deploy/ProtocolAddressesConfig.sol:128-133; pool of the allow list
    /// (CurveLpValuation.sol:205, crvUSD/USDC), its Stake DAO vault with a Convex sidecar.
    function _useArbitrum() internal {
        RPC = "ALCHEMY_ARBITRUM_URL";
        FORK_BLOCK = 528_900_000;
        REG = 0x13526206545e2DC7CcfBaF28dC88F440ce7AD3e0;
        NGF = 0x9AF14D26075f142eb3F292D5065EB3faa646167b;
        USDC_T = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
        WETH_T = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
        CRV_T = 0x11cDb42B0EB46D95f990BeDD4695A6e3fA034978;
        POOL = 0xec090cf6DD891D2d014beA6edAda6e05E025D93d;
        VAULT = 0x62803FD2B4AcA206f7D96c32d0f89897c653357D;
        COIN_B = 0x498Bf2B1e120FeD3ad3D42EA2165E9b73f99C1e5; // crvUSD on Arbitrum
        vault = IRewardVault(VAULT);
        lp = IERC20Extended(POOL);
        crv = IERC20Extended(CRV_T);
    }

    function _usePayPool() internal {
        POOL = PAYPOOL;
        VAULT = PAYPOOL_VAULT;
        COIN_B = PYUSD;
        vault = IRewardVault(PAYPOOL_VAULT);
        lp = IERC20Extended(PAYPOOL);
    }

    function _stand(uint256 lpWhole) internal {
        vm.createSelectFork(vm.envString(RPC), FORK_BLOCK);
        reader = new ProdReader2(
            REG, NGF, REG, BOOSTER, REG, ACCOUNTANT,
            address(0), address(0), address(0), address(0), address(0), address(0), address(0), address(0),
            address(0), address(0), address(0), address(0), address(0), address(0), address(0), address(0), address(0)
        );
        address[4] memory sorted = [USDC_T, WETH_T, CRV_T, COIN_B];
        for (uint256 i = 1; i < 4; i++) {
            for (uint256 j = i; j > 0 && sorted[j] < sorted[j - 1]; j--) {
                (sorted[j], sorted[j - 1]) = (sorted[j - 1], sorted[j]);
            }
        }
        Config memory config;
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(USDC_T);
        config.native_wrapper = IERC20Extended(WETH_T);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(USDC_T);
        config.action_lock_seconds = 1;
        // limits of script/deploy/DeploymentConfigV2.sol:236-238
        config.accumulated_decrease_limit = 1e16;
        config.accumulated_decrease_expiry_seconds = 1 days;
        config.action_balance_delta_limit = 5e15;
        config.action_balance_rounding_limit = 1e15;
        config.max_mt_total_tvl = type(uint128).max;
        config.tokens = new TokenConfig[](4);
        MockPriceFeed usd = new MockPriceFeed(1e8, 8);
        crvFeed = new MockPriceFeed(0.4e8, 8); // an order-of-magnitude CRV price; the result does not depend on it
        for (uint256 i; i < 4; i++) {
            config.tokens[i] = TokenConfig({
                token: IERC20Extended(sorted[i]),
                token_decimals: IERC20Extended(sorted[i]).decimals(),
                price_feed: IChainlinkAggregator(sorted[i] == CRV_T ? address(crvFeed) : address(usd)),
                heartbeat_minutes: type(uint16).max,
                feed_decimals: 8,
                is_usd_denominated: true,
                is_synthetic: false
            });
        }
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        protector = new ProtectorV2(config);

        uint256 amount = lpWhole * 1e18;
        deal(POOL, address(protector), amount);
        ProtocolAction[] memory actions = new ProtocolAction[](4);
        actions[0] = _activateContract(CURVE_INDEX, abi.encode(POOL));
        actions[1] = _activateContract(VAULT_INDEX, abi.encode(VAULT));
        actions[2] = _activateContract(0, hex"00");
        actions[3] = _deposit(amount);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function _deposit(uint256 amount) internal view returns (ProtocolAction memory action) {
        action.reader_index = READER_INDEX;
        action.contract_index = VAULT_INDEX;
        action.approved_tokens = new IERC20Extended[](1);
        action.approved_tokens[0] = lp;
        action.approved_amounts = new uint256[](1);
        action.approved_amounts[0] = amount;
        action.data = abi.encodeWithSignature("deposit(uint256,address)", amount, address(protector));
    }

    function _withdraw(uint256 amount) internal view returns (ProtocolAction memory action) {
        action.reader_index = READER_INDEX;
        action.contract_index = VAULT_INDEX;
        action.data =
            abi.encodeWithSignature("withdraw(uint256,address,address)", amount, address(protector), address(protector));
    }

    function _claimWithHarvest() internal view returns (ProtocolAction memory action) {
        address[] memory gauges = new address[](1);
        gauges[0] = vault.gauge();
        action.reader_index = READER_INDEX;
        action.contract_index = 0;
        action.data = abi.encodeWithSelector(IAccountant.claim.selector, gauges, new bytes[](1));
    }

    function _reportedCrv() internal view returns (uint256 amount) {
        (IERC20Extended[] memory tokens, uint256[] memory amounts,) =
            reader.getTokenBalances(protector, bytes32((uint256(1) << VAULT_INDEX) | (uint256(1) << CURVE_INDEX)));
        for (uint256 i; i < tokens.length; i++) {
            if (address(tokens[i]) == CRV_T) amount += amounts[i];
        }
    }

    function _vaultTail() internal view returns (uint128 supply, uint128 storedTotal) {
        (, supply,, storedTotal,,,) = IAccountant(ACCOUNTANT).vaults(VAULT);
    }

    function _one(ProtocolAction memory a) internal pure returns (ProtocolAction[] memory actions) {
        actions = new ProtocolAction[](1);
        actions[0] = a;
    }

    /// 100 000 LP (about a tenth of the vault). The entry credits everything accrued so far; one block later the
    /// vault has accrued a fraction of a CRV, and the full withdrawal is refused.
    function test_FullWithdrawSoonAfterAVaultAction_E56() external {
        _stand(100_000);
        (uint128 supply,) = _vaultTail();
        emit log_named_uint("vault supply after the entry, LP", supply / 1e18);
        emit log_named_uint("protector share, bps", vault.balanceOf(address(protector)) * 10_000 / supply);

        vm.warp(block.timestamp + 12); // next block
        uint256 reported = _reportedCrv();
        emit log_named_uint("CRV reported for the protector, wei", reported);
        int256 navBefore = protector.getMainTokenTotalBalance();

        uint256 all = vault.balanceOf(address(protector));
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_56"));
        protector.performMultipleActions(_one(_withdraw(all)), new bytes(0));

        // the same withdrawal passes when the batch first claims with a harvest (everything gets credited)
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _claimWithHarvest();
        actions[1] = _withdraw(all);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        assertEq(vault.balanceOf(address(protector)), 0);
        assertGe(protector.getMainTokenTotalBalance(), navBefore);
    }

    /// The window is not one block: it lasts until the vault as a whole has accrued 1 CRV since the last credit.
    function test_WindowLastsUntilOneCrvAccrues() external {
        _stand(100_000);
        uint256 all = vault.balanceOf(address(protector));
        uint256 t0 = block.timestamp;
        uint256[5] memory waits = [uint256(12), 60, 120, 300, 900];
        for (uint256 i; i < waits.length; i++) {
            uint256 snap = vm.snapshotState();
            vm.warp(t0 + waits[i]);
            vm.prank(PILOT);
            try protector.performMultipleActions(_one(_withdraw(all)), new bytes(0)) {
                emit log_named_string(string.concat("full withdrawal after ", vm.toString(waits[i]), " s"), "passes");
            } catch Error(string memory reason) {
                emit log_named_string(string.concat("full withdrawal after ", vm.toString(waits[i]), " s"), reason);
            }
            vm.revertToState(snap);
        }
    }

    /// A small position in the same vault: the pilot takes half out and a minute later the rest.
    function test_SecondWithdrawalAMinuteLater_E56() external {
        _stand(10_000);
        vm.warp(block.timestamp + 1 days);
        uint256 half = vault.balanceOf(address(protector)) / 2;
        vm.prank(PILOT);
        protector.performMultipleActions(_one(_withdraw(half)), new bytes(0)); // a day of rewards: credited, passes

        vm.warp(block.timestamp + 60);
        uint256 rest = vault.balanceOf(address(protector));
        uint256 reportedBefore = _reportedCrv();
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_56"));
        protector.performMultipleActions(_one(_withdraw(rest)), new bytes(0));
        emit log_named_uint("CRV reported before the refused withdrawal, wei", reportedBefore);
    }

    /// A vault where the protector is practically the only holder and the gauge emits little: the window after any
    /// vault action is as long as it takes the position itself to earn 1 CRV.
    function test_SmallVault_WindowLength() external {
        _usePayPool();
        _stand(20_000); // about 20 000 USD of PYUSD/USDC LP
        uint256 all = vault.balanceOf(address(protector));
        (uint128 supply,) = _vaultTail();
        emit log_named_uint("vault supply after the entry, LP", supply / 1e18);
        uint256 t0 = block.timestamp;
        uint256[7] memory waits = [uint256(60), 1 hours, 6 hours, 1 days, 2 days, 3 days, 4 days];
        for (uint256 i; i < waits.length; i++) {
            uint256 snap = vm.snapshotState();
            vm.warp(t0 + waits[i]);
            string memory label = string.concat("full withdrawal after ", vm.toString(waits[i] / 60), " min");
            try this.reportedCrv() returns (uint256 r) {
                emit log_named_uint(string.concat(label, ": CRV reported, wei"), r);
            } catch Error(string memory reason) {
                emit log_named_string(string.concat(label, ": report"), reason);
            }
            vm.prank(PILOT);
            try protector.performMultipleActions(_one(_withdraw(all)), new bytes(0)) {
                emit log_named_string(label, "passes");
            } catch Error(string memory reason) {
                emit log_named_string(label, reason);
            }
            vm.revertToState(snap);
        }
    }

    /// Same small vault: even a partial withdrawal is refused (other holders keep 2.5 LP, so the share moves), and
    /// both ways out are shown: a third party harvests, or the batch itself claims with a harvest first.
    function test_SmallVault_PartialRefused_HarvestUnblocks() external {
        _usePayPool();
        _stand(20_000);
        vm.warp(block.timestamp + 1 hours);
        uint256 all = vault.balanceOf(address(protector));

        vm.prank(PILOT);
        vm.expectRevert(bytes("E_56"));
        protector.performMultipleActions(_one(_withdraw(all / 2)), new bytes(0));
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_56"));
        protector.performMultipleActions(_one(_withdraw(all)), new bytes(0));

        uint256 snap = vm.snapshotState();
        // way out 1: anybody harvests the gauge, then the plain withdrawal passes
        address[] memory gauges = new address[](1);
        gauges[0] = vault.gauge();
        vm.prank(makeAddr("anyone"));
        ISdHarvestPoc(ACCOUNTANT).harvest(gauges, new bytes[](1), makeAddr("anyone"));
        vm.prank(PILOT);
        protector.performMultipleActions(_one(_withdraw(all)), new bytes(0));
        assertEq(vault.balanceOf(address(protector)), 0);
        vm.revertToState(snap);

        // way out 2: the batch claims with a harvest first
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _claimWithHarvest();
        actions[1] = _withdraw(all);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        assertEq(vault.balanceOf(address(protector)), 0);
    }

    /// Control on Arbitrum (HARVEST policy: every vault action harvests and credits everything): no window.
    function test_Control_ArbitrumHarvestPolicy_NoWindow() external {
        _useArbitrum();
        _stand(100_000);
        uint256 all = vault.balanceOf(address(protector));
        (uint128 supply,) = _vaultTail();
        emit log_named_uint("vault supply after the entry, LP", supply / 1e18);
        uint256 t0 = block.timestamp;
        uint256[5] memory waits = [uint256(12), 60, 1 hours, 1 days, 3 days];
        for (uint256 i; i < waits.length; i++) {
            for (uint256 part = 1; part <= 2; part++) {
                uint256 snap = vm.snapshotState();
                vm.warp(t0 + waits[i]);
                string memory label = string.concat(
                    part == 1 ? "full" : "half", " withdrawal after ", vm.toString(waits[i]), " s"
                );
                vm.prank(PILOT);
                try protector.performMultipleActions(_one(_withdraw(all / part)), new bytes(0)) {
                    emit log_named_string(label, "passes");
                } catch Error(string memory reason) {
                    emit log_named_string(label, reason);
                }
                vm.revertToState(snap);
            }
        }
    }

    /// Gas of one NAV read in the canonical layout. "First" is the first read after the stand was built, "repeat" is
    /// the same read again in the same transaction (all slots warm). For the status of the registry-gas finding of
    /// 13.11 (R-CURVE-3): the reward model adds external calls to every NAV read of a Stake DAO slot.
    function test_Gas_NavReadWithAndWithoutRewardModel() external {
        _stand(100_000);
        vm.warp(block.timestamp + 1 hours);
        uint256 g = gasleft();
        protector.getMainTokenTotalBalance();
        emit log_named_uint("NAV read gas, LP in the vault, first", g - gasleft());
        g = gasleft();
        protector.getMainTokenTotalBalance();
        uint256 warmWith = g - gasleft();
        emit log_named_uint("NAV read gas, LP in the vault, repeat", warmWith);
        g = gasleft();
        reader.getTokenBalances(protector, bytes32(uint256(1) << VAULT_INDEX));
        uint256 slotOnly = g - gasleft();
        emit log_named_uint("reader gas, vault slot alone, repeat", slotOnly);

        // the same slot when the Protector holds no shares: the reward model and the pool lookup are skipped
        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _claimWithHarvest();
        actions[1] = _withdraw(vault.balanceOf(address(protector)));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        protector.getMainTokenTotalBalance();
        g = gasleft();
        protector.getMainTokenTotalBalance();
        emit log_named_uint("NAV read gas, LP in the wallet, repeat", g - gasleft());
        g = gasleft();
        reader.getTokenBalances(protector, bytes32(uint256(1) << VAULT_INDEX));
        emit log_named_uint("reader gas, empty vault slot alone, repeat", g - gasleft());
        g = gasleft();
        IMetaRegistryGas(REG).get_pool_from_lp_token(POOL);
        emit log_named_uint("MetaRegistry.get_pool_from_lp_token gas, repeat", g - gasleft());
    }

    function reportedCrv() external view returns (uint256) {
        return _reportedCrv();
    }
}
