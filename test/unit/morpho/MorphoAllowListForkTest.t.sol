// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";
import {IMorphoStaticTyping, Id, MarketParams} from "../../../src/interfaces/morpho/IMorphoMarket.sol";
import {IMorphoVault} from "../../../src/interfaces/morpho/IMorphoVault.sol";
import {IVaultV2Factory} from "../../../src/interfaces/morpho/IVaultV2Factory.sol";
import {IMorphoAdapterRegistry} from "../../../src/interfaces/morpho/IMorphoAdapterRegistry.sol";
import {MorphoMarketLibrary} from "../../../src/protocolReaders/morphoMarketLibrary.sol";
import {MorphoEarnLibrary} from "../../../src/protocolReaders/morphoEarnLibrary.sol";

/// @notice Every allow-listed market and vault must be a live Morpho market or a Vault V2 vault that passes the
///         reader's gates on its chain; otherwise its slot can never be set.
contract MorphoAllowListForkTest is Test {
    bytes4 internal constant SET_ADAPTER_REGISTRY = bytes4(keccak256("setAdapterRegistry(address)"));

    function test_AllowList_EthereumMarketsAndVaultsLiveOnMorpho() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ETHEREUM_URL"), 26_278_000);
        ProtocolAddressesConfig.Dev1ReaderConfig memory addresses = ProtocolAddressesConfig.getEthereumMainnetConfig();

        _assertMarketsLive(IMorphoStaticTyping(addresses.morphoMarket));
        _assertVaultsPassGates(IVaultV2Factory(addresses.morphoVaultV2Factory));
    }

    function test_AllowList_BaseMarketsAndVaultsLiveOnMorpho() external {
        vm.createSelectFork(vm.envString("ALCHEMY_BASE_URL"), 53_126_000);
        ProtocolAddressesConfig.Dev1ReaderConfig memory addresses = ProtocolAddressesConfig.getBaseMainnetConfig();

        _assertMarketsLive(IMorphoStaticTyping(addresses.morphoMarket));
        _assertVaultsPassGates(IVaultV2Factory(addresses.morphoVaultV2Factory));
    }

    function test_AllowList_ArbitrumMarketsAndVaultsLiveOnMorpho() external {
        vm.createSelectFork(vm.envString("ALCHEMY_ARBITRUM_URL"), 518_500_000);
        ProtocolAddressesConfig.Dev1ReaderConfig memory addresses = ProtocolAddressesConfig.getArbitrumMainnetConfig();

        _assertMarketsLive(IMorphoStaticTyping(addresses.morphoMarket));
        _assertVaultsPassGates(IVaultV2Factory(addresses.morphoVaultV2Factory));
    }

    function test_AllowList_PolygonMarketsLiveOnMorpho() external {
        vm.createSelectFork(vm.envString("ALCHEMY_POLYGON_URL"), 96_224_000);

        _assertMarketsLive(IMorphoStaticTyping(ProtocolAddressesConfig.getPolygonMainnetConfig().morphoMarket));
    }

    function test_AllowList_OptimismMarketsLiveOnMorpho() external {
        vm.createSelectFork(vm.envString("ALCHEMY_OP_URL"), 158_721_000);

        _assertMarketsLive(IMorphoStaticTyping(ProtocolAddressesConfig.getOptimismMainnetConfig().morphoMarket));
    }

    function _assertMarketsLive(IMorphoStaticTyping morpho) internal view {
        bytes32[] memory markets = MorphoMarketLibrary.getAllowedMarkets(block.chainid);
        assertGt(markets.length, 0);
        for (uint256 i; i < markets.length; i++) {
            (address loanToken, address collateralToken, address oracle, address irm, uint256 lltv) =
                morpho.idToMarketParams(Id.wrap(markets[i]));
            (,,,, uint128 lastUpdate,) = morpho.market(Id.wrap(markets[i]));
            assertEq(
                keccak256(abi.encode(MarketParams(loanToken, collateralToken, oracle, irm, lltv))),
                markets[i],
                vm.toString(markets[i])
            );
            assertGt(lastUpdate, 0, vm.toString(markets[i]));
        }
    }

    function _assertVaultsPassGates(IVaultV2Factory factory) internal view {
        address[] memory vaults = MorphoEarnLibrary.getAllowedVaults(block.chainid);
        assertGt(vaults.length, 0);
        for (uint256 i; i < vaults.length; i++) {
            IMorphoVault vault = IMorphoVault(vaults[i]);
            string memory label = vm.toString(vaults[i]);
            assertTrue(factory.isVaultV2(vaults[i]), label);
            assertTrue(vault.adapterRegistry() != address(0), label);
            assertTrue(vault.abdicated(SET_ADAPTER_REGISTRY), label);
            assertTrue(vault.asset() != address(0), label);
            for (uint256 j; j < vault.adaptersLength(); j++) {
                assertTrue(IMorphoAdapterRegistry(vault.adapterRegistry()).isInRegistry(vault.adapters(j)), label);
            }
        }
    }
}
