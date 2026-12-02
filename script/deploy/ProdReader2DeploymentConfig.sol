// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import {ProtocolAddressesConfig} from "./ProtocolAddressesConfig.sol";

library ProdReader2DeploymentConfig {
    struct ProdReader2Config {
        address curveMetaRegistry;
        address curveStableswapNgFactory;
        address convexMetaRegistry;
        address convexBooster;
        address stakeDaoMetaRegistry;
        address stakeDaoAccountant;
        address pendleRouter;
        address pendleOracle;
        address pendleMarketFactory;
        address pendleMarketFactoryV3;
        address pendleMarketFactoryV4;
        address pendleMarketFactoryV5;
        address pendleMarketFactoryV6;
        address pendleGaugeController;
        address fluidLendingResolver;
        address fluidVaultResolver;
        address eulerEVC;
        address eulerEVaultFactory;
        address eulerEarnFactory;
        address gmxDataStore;
        address gmxReader;
        address gmxRouter;
        address gmxApprovalRouter;
    }

    struct EnabledProtocols {
        bool fluid;
        bool euler;
        bool curve;
        bool convex;
        bool stakeDao;
        bool gmx;
        bool pendle;
    }

    function getEnabledProtocols(uint256 chainId) internal pure returns (EnabledProtocols memory enabled) {
        if (chainId == 1) {
            return EnabledProtocols({fluid: true, euler: true, curve: true, convex: true, stakeDao: true, gmx: false, pendle: true});
        }
        if (chainId == 42161) {
            return EnabledProtocols({fluid: true, euler: true, curve: true, convex: true, stakeDao: true, gmx: true, pendle: true});
        }
        if (chainId == 8453) {
            return EnabledProtocols({fluid: true, euler: true, curve: false, convex: false, stakeDao: false, gmx: false, pendle: true});
        }
        if (chainId == 10) {
            return EnabledProtocols({fluid: false, euler: false, curve: false, convex: false, stakeDao: false, gmx: false, pendle: true});
        }
        if (chainId == 137) {
            return EnabledProtocols({fluid: true, euler: false, curve: false, convex: false, stakeDao: false, gmx: false, pendle: false});
        }
        if (chainId == 4663) {
            return EnabledProtocols({fluid: false, euler: false, curve: true, convex: false, stakeDao: false, gmx: false, pendle: true});
        }
        revert("Unsupported chain ID");
    }

    function getConfigByChainId(uint256 chainId) internal pure returns (ProdReader2Config memory config) {
        ProtocolAddressesConfig.Dev1ReaderConfig memory dev1 = ProtocolAddressesConfig.getConfigByChainId(chainId);
        EnabledProtocols memory enabled = getEnabledProtocols(chainId);

        if (enabled.curve || enabled.convex || enabled.stakeDao) {
            config.curveStableswapNgFactory = dev1.curveStableswapNgFactory;
        }
        if (enabled.curve) {
            config.curveMetaRegistry = dev1.curveMetaRegistry;
        }
        if (enabled.convex) {
            config.convexMetaRegistry = dev1.convexMetaRegistry;
            config.convexBooster = dev1.convexBooster;
        }
        if (enabled.stakeDao) {
            config.stakeDaoMetaRegistry = dev1.stakeDaoMetaRegistry;
            config.stakeDaoAccountant = dev1.stakeDaoAccountant;
        }
        if (enabled.pendle) {
            config.pendleRouter = dev1.pendleRouter;
            config.pendleOracle = dev1.pendleOracle;
            config.pendleMarketFactory = dev1.pendleMarketFactory;
            config.pendleMarketFactoryV3 = dev1.pendleMarketFactoryV3;
            config.pendleMarketFactoryV4 = dev1.pendleMarketFactoryV4;
            config.pendleMarketFactoryV5 = dev1.pendleMarketFactoryV5;
            config.pendleMarketFactoryV6 = dev1.pendleMarketFactoryV6;
            config.pendleGaugeController = dev1.pendleGaugeController;
        }
        if (enabled.fluid) {
            config.fluidLendingResolver = dev1.fluidLendingResolver;
            config.fluidVaultResolver = dev1.fluidVaultResolver;
        }
        if (enabled.euler) {
            config.eulerEVC = dev1.eulerEVC;
            config.eulerEVaultFactory = dev1.eulerEVaultFactory;
            config.eulerEarnFactory = dev1.eulerEarnFactory;
        }
        if (enabled.gmx) {
            config.gmxDataStore = dev1.gmxDataStore;
            config.gmxReader = dev1.gmxReader;
            config.gmxRouter = dev1.gmxRouter;
            config.gmxApprovalRouter = dev1.gmxApprovalRouter;
        }
    }

    function getNetworkNameByChainId(uint256 chainId) internal pure returns (string memory) {
        return ProtocolAddressesConfig.getNetworkNameByChainId(chainId);
    }
}
