// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

library ProtocolAddressesConfig {
    struct Dev1ReaderConfig {
        address permit2;
        address aaveDataProvider;
        address aavePool;
        address uniswapUniversalRouter;
        address uniswapV3NonfungiblePositionManager;
        address wrappedNative;
        address uniswapV4PositionManager;
        address uniswapV4PoolManager;
        address compoundConfigurator;
        address compoundRewards;
        address curveMetaRegistry;
        address curveStableswapNgFactory;
        address convexMetaRegistry;
        address convexBooster;
        address stakeDaoMetaRegistry;
        address stakeDaoAccountant;
        address merklDistributor;
        address pendleRouter;
        address pendleOracle;
        address pendleMarketFactory;
        address pendleMarketFactoryV3;
        address pendleMarketFactoryV4;
        address pendleMarketFactoryV5;
        address pendleMarketFactoryV6;
        address pendleGaugeController;
        address fluidVaultResolver;
        address fluidLendingResolver;
        address gmxDataStore;
        address gmxReader;
        address gmxRouter;
        address gmxApprovalRouter;
        address pancakeNonfungiblePositionManager;
        address pancakeV3Factory;
        address pancakeMasterChefV3;
        address pancakeCake;
        address aerodromeNonfungiblePositionManager;
        address aerodromeClFactory;
        address aerodromeNonfungiblePositionManagerV2;
        address aerodromeClFactoryV2;
        address aerodromeNonfungiblePositionManagerV3;
        address aerodromeClFactoryV3;
        address morphoMarket;
        address morphoVaultV2Factory;
        address eulerEVC;
        address eulerEVaultFactory;
        address eulerEarnFactory;
        address pancakeUniversalRouter;
        address pancakePermit2;
        address aerodromeUniversalRouter;
        address aerodromeUniversalRouterPermit2;
        address lifiDiamond;
        address uniswapV2Factory;
        address uniswapV2Router02;
    }

    function getOptimismMainnetConfig() internal pure returns (Dev1ReaderConfig memory config) {
        config.permit2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3; // https://developers.uniswap.org/docs/protocols/v4/deployments
        config.aaveDataProvider = 0x243Aa95cAC2a25651eda86e80bEe66114413c43b; // https://github.com/aave-dao/aave-address-book/blob/main/src/AaveV3Optimism.sol
        config.aavePool = 0x794a61358D6845594F94dc1DB02A252b5b4814aD; // https://github.com/aave-dao/aave-address-book/blob/main/src/AaveV3Optimism.sol
        config.uniswapUniversalRouter = 0x851116D9223fabED8E56C0E6b8Ad0c31d98B3507; // https://developers.uniswap.org/docs/protocols/v3/deployments/v3-optimism-deployments
        config.uniswapV3NonfungiblePositionManager = 0xC36442b4a4522E871399CD717aBDD847Ab11FE88; // https://developers.uniswap.org/docs/protocols/v3/deployments/v3-optimism-deployments
        config.wrappedNative = 0x4200000000000000000000000000000000000006;
        config.uniswapV4PositionManager = 0x3C3Ea4B57a46241e54610e5f022E5c45859A1017; // https://developers.uniswap.org/docs/protocols/v4/deployments
        config.uniswapV4PoolManager = 0x9a13F98Cb987694C9F086b1F5eB990EeA8264Ec3; // https://developers.uniswap.org/docs/protocols/v4/deployments
        config.compoundConfigurator = 0x84E93EC6170ED630f5ebD89A1AAE72d4F63f2713; // https://docs.compound.finance
        config.compoundRewards = 0x443EA0340cb75a160F31A440722dec7b5bc3C2E9; // https://docs.compound.finance
        config.curveMetaRegistry = 0xc65CB3156225380BEda366610BaB18D5835A1647; // https://docs.curve.finance/developer/deployments?search=meta+registry
        config.curveStableswapNgFactory = 0x5eeE3091f747E60a045a2E715a4c71e600e31F6E;
        config.convexMetaRegistry = 0xc65CB3156225380BEda366610BaB18D5835A1647; // https://docs.curve.finance/developer/deployments?search=meta+registry
        config.convexBooster = address(0); // No Optimism deployment listed by Convex. https://docs.convexfinance.com/convexfinance/faq/contract-addresses
        config.stakeDaoMetaRegistry = 0xc65CB3156225380BEda366610BaB18D5835A1647; // https://docs.curve.finance/developer/deployments?search=meta+registry
        config.stakeDaoAccountant = 0x8f872cE018898ae7f218E5a3cE6Fe267206697F8; // https://github.com/stake-dao/offchain-registry/tree/main/data/address-book
        config.merklDistributor = 0x3Ef3D8bA38EBe18DB133cEc108f4D14CE00Dd9Ae; // https://docs.merkl.xyz/integrate-merkl/smart-contract-addresses
        config.pendleRouter = 0x888888888889758F76e7103c6CbF23ABbF58F946; // https://docs.pendle.finance/pendle-v2-dev/Deployments
        config.pendleOracle = 0x5542be50420E88dd7D5B4a3D488FA6ED82F6DAc2; // https://docs.pendle.finance/pendle-v2-dev/Deployments
        config.pendleMarketFactory = 0x17F100fB4bE2707675c6439468d38249DD993d58; // https://docs.pendle.finance/pendle-v2-dev/Deployments
        config.pendleMarketFactoryV3 = 0x4A2B38b9cBd83c86F261a4d64c243795D4d44aBC; // https://docs.pendle.finance/pendle-v2-dev/Deployments
        config.pendleMarketFactoryV4 = 0x73Be47237F12F36203823BAc9A4d80dC798B7015; // https://docs.pendle.finance/pendle-v2-dev/Deployments
        config.pendleMarketFactoryV5 = 0x02Adf72d5D06a9C92136562Eb237C07696833a84; // https://docs.pendle.finance/pendle-v2-dev/Deployments
        config.pendleMarketFactoryV6 = 0x95a937f7064C75C6Bc257160088C0a9D58cca333; // https://docs.pendle.finance/pendle-v2-dev/Deployments
        config.pendleGaugeController = 0x6875e4A945E498FE1B90BbB13CFbAF0b68658C9C; // https://github.com/pendle-finance/pendle-core-v2-public/blob/main/deployments/10-core.json
        config.fluidVaultResolver = address(0); // Fluid is disabled in this reader preset. https://github.com/instadapp/fluid-contracts-public/blob/main/deployments/deployments.md
        config.fluidLendingResolver = address(0); // Fluid is disabled in this reader preset. https://github.com/instadapp/fluid-contracts-public/blob/main/deployments/deployments.md
        config.gmxDataStore = address(0); // GMX is configured only on Arbitrum.
        config.gmxReader = address(0); // GMX is configured only on Arbitrum.
        config.gmxRouter = address(0); // GMX is configured only on Arbitrum.
        config.gmxApprovalRouter = address(0); // GMX is configured only on Arbitrum.
        config.pancakeNonfungiblePositionManager = address(0); // PancakeSwap is disabled in this reader preset.
        config.pancakeV3Factory = address(0); // PancakeSwap is disabled in this reader preset.
        config.pancakeMasterChefV3 = address(0); // PancakeSwap is disabled in this reader preset.
        config.pancakeCake = address(0); // PancakeSwap is disabled in this reader preset.
        config.aerodromeNonfungiblePositionManager = address(0); // Aerodrome is configured only on Base.
        config.aerodromeClFactory = address(0); // Aerodrome is configured only on Base.
        config.aerodromeNonfungiblePositionManagerV2 = address(0); // Aerodrome is configured only on Base.
        config.aerodromeClFactoryV2 = address(0); // Aerodrome is configured only on Base.
        config.aerodromeNonfungiblePositionManagerV3 = address(0); // Aerodrome is configured only on Base.
        config.aerodromeClFactoryV3 = address(0); // Aerodrome is configured only on Base.
        config.morphoMarket = 0xce95AfbB8EA029495c66020883F87aaE8864AF92; // https://docs.morpho.org/get-started/resources/addresses/
        config.morphoVaultV2Factory = 0x6128b680b277Bf4Df80DFE9D8c55A498660870ef; // morpho-org/sdks blue-sdk addresses.ts
        config.eulerEVC = address(0); // Euler is disabled in this reader preset. https://docs.euler.finance/developers/contract-addresses/
        config.eulerEVaultFactory = address(0); // Euler is disabled in this reader preset.
        config.eulerEarnFactory = address(0); // Euler is disabled in this reader preset.
        config.pancakeUniversalRouter = address(0); // PancakeSwap is disabled in this reader preset.
        config.pancakePermit2 = address(0); // PancakeSwap is disabled in this reader preset.
        config.aerodromeUniversalRouter = address(0); // Aerodrome is configured only on Base.
        config.aerodromeUniversalRouterPermit2 = address(0); // Aerodrome is configured only on Base.
        config.lifiDiamond = 0x1231DEB6f5749EF6cE6943a275A1D3E7486F4EaE; // https://docs.li.fi/introduction/lifi-architecture/smart-contract-addresses
        config.uniswapV2Factory = 0x0c3c1c532F1e39EdF36BE9Fe0bE1410313E074Bf; // https://docs.uniswap.org/contracts/v2/reference/smart-contracts/v2-deployments
        config.uniswapV2Router02 = 0x4A7b5Da61326A6379179b40d00F57E5bbDC962c2; // https://docs.uniswap.org/contracts/v2/reference/smart-contracts/v2-deployments
    }

    function getArbitrumMainnetConfig() internal pure returns (Dev1ReaderConfig memory config) {
        config.permit2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
        config.aaveDataProvider = 0x243Aa95cAC2a25651eda86e80bEe66114413c43b; // https://github.com/aave-dao/aave-address-book/blob/main/src/AaveV3Arbitrum.sol
        config.aavePool = 0x794a61358D6845594F94dc1DB02A252b5b4814aD; // https://github.com/aave-dao/aave-address-book/blob/main/src/AaveV3Arbitrum.sol
        config.uniswapUniversalRouter = 0xA51afAFe0263b40EdaEf0Df8781eA9aa03E381a3; // https://developers.uniswap.org/docs/protocols/v3/deployments/v3-arbitrum-deployments
        config.uniswapV3NonfungiblePositionManager = 0xC36442b4a4522E871399CD717aBDD847Ab11FE88; // https://developers.uniswap.org/docs/protocols/v3/deployments/v3-arbitrum-deployments
        config.wrappedNative = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
        config.uniswapV4PositionManager = 0xd88F38F930b7952f2DB2432Cb002E7abbF3dD869;
        config.uniswapV4PoolManager = 0x360E68faCcca8cA495c1B759Fd9EEe466db9FB32;
        config.compoundConfigurator = 0xb21b06D71c75973babdE35b49fFDAc3F82Ad3775;
        config.compoundRewards = 0x88730d254A2f7e6AC8388c3198aFd694bA9f7fae;
        config.curveMetaRegistry = 0x13526206545e2DC7CcfBaF28dC88F440ce7AD3e0;
        config.curveStableswapNgFactory = 0x9AF14D26075f142eb3F292D5065EB3faa646167b;
        config.convexMetaRegistry = 0x13526206545e2DC7CcfBaF28dC88F440ce7AD3e0;
        config.convexBooster = 0xF403C135812408BFbE8713b5A23a04b3D48AAE31;
        config.stakeDaoMetaRegistry = 0x13526206545e2DC7CcfBaF28dC88F440ce7AD3e0;
        config.stakeDaoAccountant = 0x93b4B9bd266fFA8AF68e39EDFa8cFe2A62011Ce0;
        config.merklDistributor = 0x3Ef3D8bA38EBe18DB133cEc108f4D14CE00Dd9Ae;
        config.pendleRouter = 0x888888888889758F76e7103c6CbF23ABbF58F946;
        config.pendleOracle = 0x5542be50420E88dd7D5B4a3D488FA6ED82F6DAc2;
        config.pendleMarketFactory = 0xf5a7De2D276dbda3EEf1b62A9E718EFf4d29dDC8;
        config.pendleMarketFactoryV3 = 0x2FCb47B58350cD377f94d3821e7373Df60bD9Ced;
        config.pendleMarketFactoryV4 = 0xd9f5e9589016da862D2aBcE980A5A5B99A94f3E8;
        config.pendleMarketFactoryV5 = 0xd29e76c6F15ada0150D10A1D3f45aCCD2098283B;
        config.pendleMarketFactoryV6 = 0x49F2f7002669E0e4425Fa0203975625Ab4af3143;
        config.pendleGaugeController = 0x1e56299EbC8A1010cEc26005d12e3e5c5cC2db00; // https://github.com/pendle-finance/pendle-core-v2-public/blob/main/deployments/42161-core.json
        config.fluidVaultResolver = 0xA5C3E16523eeeDDcC34706b0E6bE88b4c6EA95cC;
        config.fluidLendingResolver = 0x48D32f49aFeAEC7AE66ad7B9264f446fc11a1569;
        config.gmxDataStore = 0xFD70de6b91282D8017aA4E741e9Ae325CAb992d8; // https://docs.gmx.io/docs/api/contracts/addresses/#arbitrum-chain-id-42161
        config.gmxReader = 0x470fbC46bcC0f16532691Df360A07d8Bf5ee0789; // https://github.com/gmx-io/gmx-synthetics/blob/main/deployments/arbitrum/Reader.json
        config.gmxRouter = 0x6776c2b52179BC737193DE3bc75262681006AA27; // https://docs.gmx.io/docs/api/contracts/addresses/#arbitrum-chain-id-42161
        config.gmxApprovalRouter = 0x7452c558d45f8afC8c83dAe62C3f8A5BE19c71f6; // https://docs.gmx.io/docs/api/contracts/addresses/#arbitrum-chain-id-42161
        config.pancakeNonfungiblePositionManager = 0x46A15B0b27311cedF172AB29E4f4766fbE7F4364;
        config.pancakeV3Factory = 0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865;
        config.pancakeMasterChefV3 = 0x5e09ACf80C0296740eC5d6F643005a4ef8DaA694;
        config.pancakeCake = 0x1b896893dfc86bb67Cf57767298b9073D2c1bA2c;
        config.aerodromeNonfungiblePositionManager = address(0); // Aerodrome is configured only on Base.
        config.aerodromeClFactory = address(0); // Aerodrome is configured only on Base.
        config.aerodromeNonfungiblePositionManagerV2 = address(0); // Aerodrome is configured only on Base.
        config.aerodromeClFactoryV2 = address(0); // Aerodrome is configured only on Base.
        config.aerodromeNonfungiblePositionManagerV3 = address(0); // Aerodrome is configured only on Base.
        config.aerodromeClFactoryV3 = address(0); // Aerodrome is configured only on Base.
        config.morphoMarket = 0x6c247b1F6182318877311737BaC0844bAa518F5e; // https://docs.morpho.org/get-started/resources/addresses/
        config.morphoVaultV2Factory = 0x6b46fa3cc9EBF8aB230aBAc664E37F2966Bf7971; // morpho-org/sdks blue-sdk addresses.ts
        config.eulerEVC = 0x6302ef0F34100CDDFb5489fbcB6eE1AA95CD1066; // euler-interfaces/addresses/42161/CoreAddresses.json
        config.eulerEVaultFactory = 0x78Df1CF5bf06a7f27f2ACc580B934238C1b80D50;
        config.eulerEarnFactory = 0xB9B5d62B9fE9E1B505466e75817aB178A1D2ec9d;
        config.pancakeUniversalRouter = 0xFE6508f0015C778Bdcc1fB5465bA5ebE224C9912;
        config.pancakePermit2 = 0x31c2F6fcFf4F8759b3Bd5Bf0e1084A055615c768;
        config.aerodromeUniversalRouter = address(0); // Aerodrome is configured only on Base.
        config.aerodromeUniversalRouterPermit2 = address(0); // Aerodrome is configured only on Base.
        config.lifiDiamond = 0x1231DEB6f5749EF6cE6943a275A1D3E7486F4EaE; // https://docs.li.fi/introduction/lifi-architecture/smart-contract-addresses
        config.uniswapV2Factory = 0xf1D7CC64Fb4452F05c498126312eBE29f30Fbcf9; // https://docs.uniswap.org/contracts/v2/reference/smart-contracts/v2-deployments
        config.uniswapV2Router02 = 0x4752ba5DBc23f44D87826276BF6Fd6b1C372aD24; // https://docs.uniswap.org/contracts/v2/reference/smart-contracts/v2-deployments
    }

    function getBaseMainnetConfig() internal pure returns (Dev1ReaderConfig memory config) {
        config.permit2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
        config.aaveDataProvider = 0x0F43731EB8d45A581f4a36DD74F5f358bc90C73A; // https://github.com/aave-dao/aave-address-book/blob/main/src/AaveV3Base.sol
        config.aavePool = 0xA238Dd80C259a72e81d7e4664a9801593F98d1c5; // https://github.com/aave-dao/aave-address-book/blob/main/src/AaveV3Base.sol
        config.uniswapUniversalRouter = 0x6fF5693b99212Da76ad316178A184AB56D299b43; // https://developers.uniswap.org/docs/protocols/v3/deployments/v3-base-deployments
        config.uniswapV3NonfungiblePositionManager = 0x03a520b32C04BF3bEEf7BEb72E919cf822Ed34f1; // https://developers.uniswap.org/docs/protocols/v3/deployments/v3-base-deployments
        config.wrappedNative = 0x4200000000000000000000000000000000000006;
        config.uniswapV4PositionManager = 0x7C5f5A4bBd8fD63184577525326123B519429bDc;
        config.uniswapV4PoolManager = 0x498581fF718922c3f8e6A244956aF099B2652b2b;
        config.compoundConfigurator = 0x45939657d1CA34A8FA39A924B71D28Fe8431e581;
        config.compoundRewards = 0x123964802e6ABabBE1Bc9547D72Ef1B69B00A6b1;
        config.curveMetaRegistry = 0x87DD13Dd25a1DBde0E1EdcF5B8Fa6cfff7eABCaD;
        config.curveStableswapNgFactory = 0xd2002373543Ce3527023C75e7518C274A51ce712;
        config.convexMetaRegistry = address(0); // No Base deployment listed by Convex. https://docs.convexfinance.com/convexfinance/faq/contract-addresses
        config.convexBooster = address(0); // No Base deployment listed by Convex. https://docs.convexfinance.com/convexfinance/faq/contract-addresses
        config.stakeDaoMetaRegistry = 0x87DD13Dd25a1DBde0E1EdcF5B8Fa6cfff7eABCaD;
        config.stakeDaoAccountant = 0x8f872cE018898ae7f218E5a3cE6Fe267206697F8;
        config.merklDistributor = 0x3Ef3D8bA38EBe18DB133cEc108f4D14CE00Dd9Ae;
        config.pendleRouter = 0x888888888889758F76e7103c6CbF23ABbF58F946;
        config.pendleOracle = 0x5542be50420E88dd7D5B4a3D488FA6ED82F6DAc2;
        config.pendleMarketFactory = address(0); // Only factories V5 and V6 are listed for Base. https://github.com/pendle-finance/pendle-core-v2-public/blob/main/deployments/8453-core.json
        config.pendleMarketFactoryV3 = address(0); // Only factories V5 and V6 are listed for Base. https://github.com/pendle-finance/pendle-core-v2-public/blob/main/deployments/8453-core.json
        config.pendleMarketFactoryV4 = address(0); // Only factories V5 and V6 are listed for Base. https://github.com/pendle-finance/pendle-core-v2-public/blob/main/deployments/8453-core.json
        config.pendleMarketFactoryV5 = 0x59968008a703dC13E6beaECed644bdCe4ee45d13;
        config.pendleMarketFactoryV6 = 0x81E80A50E56d10C501fF17B5Fe2F662bd9EA4590;
        config.pendleGaugeController = 0x17F100fB4bE2707675c6439468d38249DD993d58; // https://github.com/pendle-finance/pendle-core-v2-public/blob/main/deployments/8453-core.json
        config.fluidVaultResolver = 0xA5C3E16523eeeDDcC34706b0E6bE88b4c6EA95cC;
        config.fluidLendingResolver = 0x48D32f49aFeAEC7AE66ad7B9264f446fc11a1569;
        config.gmxDataStore = address(0); // GMX is configured only on Arbitrum.
        config.gmxReader = address(0); // GMX is configured only on Arbitrum.
        config.gmxRouter = address(0); // GMX is configured only on Arbitrum.
        config.gmxApprovalRouter = address(0); // GMX is configured only on Arbitrum.
        config.pancakeNonfungiblePositionManager = 0x46A15B0b27311cedF172AB29E4f4766fbE7F4364;
        config.pancakeV3Factory = 0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865;
        config.pancakeMasterChefV3 = 0xC6A2Db661D5a5690172d8eB0a7DEA2d3008665A3;
        config.pancakeCake = 0x3055913c90Fcc1A6CE9a358911721eEb942013A1;
        config.aerodromeNonfungiblePositionManager = 0x827922686190790b37229fd06084350E74485b72; // https://aerodrome.finance
        config.aerodromeClFactory = 0x5e7BB104d84c7CB9B682AaC2F3d509f5F406809A; // https://aerodrome.finance
        config.aerodromeNonfungiblePositionManagerV2 = 0xa990C6a764b73BF43cee5Bb40339c3322FB9D55F; // CL generation II
        config.aerodromeClFactoryV2 = 0xaDe65c38CD4849aDBA595a4323a8C7DdfE89716a;
        config.aerodromeNonfungiblePositionManagerV3 = 0xe1f8cd9AC4e4A65F54f38a5CdAfCA44f6dD68b53; // CL generation III
        config.aerodromeClFactoryV3 = 0xf8f2eB4940CFE7d13603DDDD87f123820Fc061Ef;
        config.morphoMarket = 0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb; // https://docs.morpho.org/get-started/resources/addresses/
        config.morphoVaultV2Factory = 0x4501125508079A99ebBebCE205DeC9593C2b5857; // morpho-org/sdks blue-sdk addresses.ts
        config.eulerEVC = 0x5301c7dD20bD945D2013b48ed0DEE3A284ca8989; // euler-interfaces/addresses/8453/CoreAddresses.json
        config.eulerEVaultFactory = 0x7F321498A801A191a93C840750ed637149dDf8D0;
        config.eulerEarnFactory = 0x75F49a2621b6DeC6a5baB22ce961bF3e676EFAE6;
        config.pancakeUniversalRouter = 0xFE6508f0015C778Bdcc1fB5465bA5ebE224C9912;
        config.pancakePermit2 = 0x31c2F6fcFf4F8759b3Bd5Bf0e1084A055615c768;
        config.aerodromeUniversalRouter = 0xC5b6786D7B64767D775877b0B6A319AD946B11B5; // velodrome-finance/universal-router, deployment-addresses/base.json
        config.aerodromeUniversalRouterPermit2 = 0x494bbD8A3302AcA833D307D11838f18DbAdA9C25; // the router uses its own Permit2, not the canonical one
        config.lifiDiamond = 0x1231DEB6f5749EF6cE6943a275A1D3E7486F4EaE; // https://docs.li.fi/introduction/lifi-architecture/smart-contract-addresses
        config.uniswapV2Factory = 0x8909Dc15e40173Ff4699343b6eB8132c65e18eC6; // https://docs.uniswap.org/contracts/v2/reference/smart-contracts/v2-deployments
        config.uniswapV2Router02 = 0x4752ba5DBc23f44D87826276BF6Fd6b1C372aD24; // https://docs.uniswap.org/contracts/v2/reference/smart-contracts/v2-deployments
    }

    function getEthereumMainnetConfig() internal pure returns (Dev1ReaderConfig memory config) {
        config.permit2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
        config.aaveDataProvider = 0x0a16f2FCC0D44FaE41cc54e079281D84A363bECD; // https://github.com/aave-dao/aave-address-book/blob/main/src/AaveV3Ethereum.sol
        config.aavePool = 0x87870Bca3F3fD6335C3F4ce8392D69350B4fA4E2; // https://github.com/aave-dao/aave-address-book/blob/main/src/AaveV3Ethereum.sol
        config.uniswapUniversalRouter = 0x66a9893cC07D91D95644AEDD05D03f95e1dBA8Af; // https://developers.uniswap.org/docs/protocols/v3/deployments/v3-ethereum-deployments
        config.uniswapV3NonfungiblePositionManager = 0xC36442b4a4522E871399CD717aBDD847Ab11FE88; // https://developers.uniswap.org/docs/protocols/v3/deployments/v3-ethereum-deployments
        config.wrappedNative = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
        config.uniswapV4PositionManager = 0xbD216513d74C8cf14cf4747E6AaA6420FF64ee9e;
        config.uniswapV4PoolManager = 0x000000000004444c5dc75cB358380D2e3dE08A90;
        config.compoundConfigurator = 0x316f9708bB98af7dA9c68C1C3b5e79039cD336E3;
        config.compoundRewards = 0x1B0e765F6224C21223AeA2af16c1C46E38885a40;
        config.curveMetaRegistry = 0xF98B45FA17DE75FB1aD0e7aFD971b0ca00e379fC;
        config.curveStableswapNgFactory = 0x6A8cbed756804B16E05E741eDaBd5cB544AE21bf;
        config.convexMetaRegistry = 0xF98B45FA17DE75FB1aD0e7aFD971b0ca00e379fC;
        config.convexBooster = 0xF403C135812408BFbE8713b5A23a04b3D48AAE31;
        config.stakeDaoMetaRegistry = 0xF98B45FA17DE75FB1aD0e7aFD971b0ca00e379fC;
        config.stakeDaoAccountant = 0x93b4B9bd266fFA8AF68e39EDFa8cFe2A62011Ce0;
        config.merklDistributor = 0x3Ef3D8bA38EBe18DB133cEc108f4D14CE00Dd9Ae;
        config.pendleRouter = 0x888888888889758F76e7103c6CbF23ABbF58F946;
        config.pendleOracle = 0x5542be50420E88dd7D5B4a3D488FA6ED82F6DAc2;
        config.pendleMarketFactory = 0x27b1dAcd74688aF24a64BD3C9C1B143118740784;
        config.pendleMarketFactoryV3 = 0x1A6fCc85557BC4fB7B534ed835a03EF056552D52;
        config.pendleMarketFactoryV4 = 0x3d75Bd20C983edb5fD218A1b7e0024F1056c7A2F;
        config.pendleMarketFactoryV5 = 0x6fcf753f2C67b83f7B09746Bbc4FA0047b35D050;
        config.pendleMarketFactoryV6 = 0x6d247b1c044fA1E22e6B04fA9F71Baf99EB29A9f;
        config.pendleGaugeController = 0x47D74516B33eD5D70ddE7119A40839f6Fcc24e57; // https://github.com/pendle-finance/pendle-core-v2-public/blob/main/deployments/1-core.json
        config.fluidVaultResolver = 0xA5C3E16523eeeDDcC34706b0E6bE88b4c6EA95cC;
        config.fluidLendingResolver = 0x48D32f49aFeAEC7AE66ad7B9264f446fc11a1569;
        config.gmxDataStore = address(0); // GMX is configured only on Arbitrum.
        config.gmxReader = address(0); // GMX is configured only on Arbitrum.
        config.gmxRouter = address(0); // GMX is configured only on Arbitrum.
        config.gmxApprovalRouter = address(0); // GMX is configured only on Arbitrum.
        config.pancakeNonfungiblePositionManager = 0x46A15B0b27311cedF172AB29E4f4766fbE7F4364;
        config.pancakeV3Factory = 0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865;
        config.pancakeMasterChefV3 = 0x556B9306565093C855AEA9AE92A594704c2Cd59e;
        config.pancakeCake = 0x152649eA73beAb28c5b49B26eb48f7EAD6d4c898;
        config.aerodromeNonfungiblePositionManager = address(0); // Aerodrome is configured only on Base.
        config.aerodromeClFactory = address(0); // Aerodrome is configured only on Base.
        config.aerodromeNonfungiblePositionManagerV2 = address(0); // Aerodrome is configured only on Base.
        config.aerodromeClFactoryV2 = address(0); // Aerodrome is configured only on Base.
        config.aerodromeNonfungiblePositionManagerV3 = address(0); // Aerodrome is configured only on Base.
        config.aerodromeClFactoryV3 = address(0); // Aerodrome is configured only on Base.
        config.morphoMarket = 0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb; // https://docs.morpho.org/get-started/resources/addresses/
        config.morphoVaultV2Factory = 0xA1D94F746dEfa1928926b84fB2596c06926C0405; // morpho-org/sdks blue-sdk addresses.ts
        config.eulerEVC = 0x0C9a3dd6b8F28529d72d7f9cE918D493519EE383; // euler-interfaces/addresses/1/CoreAddresses.json
        config.eulerEVaultFactory = 0x29a56a1b8214D9Cf7c5561811750D5cBDb45CC8e;
        config.eulerEarnFactory = 0x59709B029B140C853FE28d277f83C3a65e308aF4;
        config.pancakeUniversalRouter = 0x65b382653f7C31bC0Af67f188122035461ec9C76;
        config.pancakePermit2 = 0x31c2F6fcFf4F8759b3Bd5Bf0e1084A055615c768;
        config.aerodromeUniversalRouter = address(0); // Aerodrome is configured only on Base.
        config.aerodromeUniversalRouterPermit2 = address(0); // Aerodrome is configured only on Base.
        config.lifiDiamond = 0x1231DEB6f5749EF6cE6943a275A1D3E7486F4EaE; // https://docs.li.fi/introduction/lifi-architecture/smart-contract-addresses
        config.uniswapV2Factory = 0x5C69bEe701ef814a2B6a3EDD4B1652CB9cc5aA6f; // https://docs.uniswap.org/contracts/v2/reference/smart-contracts/v2-deployments
        config.uniswapV2Router02 = 0x7a250d5630B4cF539739dF2C5dAcb4c659F2488D; // https://docs.uniswap.org/contracts/v2/reference/smart-contracts/v2-deployments
    }

    function getPolygonMainnetConfig() internal pure returns (Dev1ReaderConfig memory config) {
        config.permit2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3; // https://developers.uniswap.org/docs/protocols/v4/deployments
        config.aaveDataProvider = 0x243Aa95cAC2a25651eda86e80bEe66114413c43b; // https://github.com/aave-dao/aave-address-book/blob/main/src/AaveV3Polygon.sol
        config.aavePool = 0x794a61358D6845594F94dc1DB02A252b5b4814aD; // https://github.com/aave-dao/aave-address-book/blob/main/src/AaveV3Polygon.sol
        config.uniswapUniversalRouter = 0x1095692A6237d83C6a72F3F5eFEdb9A670C49223; // https://developers.uniswap.org/docs/protocols/v3/deployments/v3-polygon-deployments
        config.uniswapV3NonfungiblePositionManager = 0xC36442b4a4522E871399CD717aBDD847Ab11FE88; // https://developers.uniswap.org/docs/protocols/v3/deployments/v3-polygon-deployments
        config.wrappedNative = 0x0d500B1d8E8eF31E21C99d1Db9A6444d3ADf1270;
        config.uniswapV4PositionManager = 0x1Ec2eBf4F37E7363FDfe3551602425af0B3ceef9; // https://developers.uniswap.org/docs/protocols/v4/deployments
        config.uniswapV4PoolManager = 0x67366782805870060151383F4BbFF9daB53e5cD6; // https://developers.uniswap.org/docs/protocols/v4/deployments
        config.compoundConfigurator = 0x83E0F742cAcBE66349E3701B171eE2487a26e738; // https://docs.compound.finance
        config.compoundRewards = 0x45939657d1CA34A8FA39A924B71D28Fe8431e581; // https://docs.compound.finance
        config.curveMetaRegistry = 0x296d2B5C23833A70D07c8fCBB97d846c1ff90DDD; // https://docs.curve.finance/developer/deployments?search=meta+registry
        config.curveStableswapNgFactory = 0x1764ee18e8B3ccA4787249Ceb249356192594585;
        config.convexMetaRegistry = 0x296d2B5C23833A70D07c8fCBB97d846c1ff90DDD; // https://docs.curve.finance/developer/deployments?search=meta+registry
        config.convexBooster = 0xF403C135812408BFbE8713b5A23a04b3D48AAE31; // https://docs.convexfinance.com/convexfinance/faq/contract-addresses
        config.stakeDaoMetaRegistry = 0x296d2B5C23833A70D07c8fCBB97d846c1ff90DDD; // https://docs.curve.finance/developer/deployments?search=meta+registry
        config.stakeDaoAccountant = address(0); // Stake DAO is disabled in this reader preset. https://github.com/stake-dao/offchain-registry/tree/main/data/address-book
        config.merklDistributor = 0x3Ef3D8bA38EBe18DB133cEc108f4D14CE00Dd9Ae; // https://docs.merkl.xyz/integrate-merkl/smart-contract-addresses
        config.pendleRouter = address(0); // Pendle is disabled in this reader preset. https://docs.pendle.finance/pendle-v2-dev/Deployments
        config.pendleOracle = address(0); // Pendle is disabled in this reader preset. https://docs.pendle.finance/pendle-v2-dev/Deployments
        config.pendleMarketFactory = address(0); // Pendle is disabled in this reader preset. https://docs.pendle.finance/pendle-v2-dev/Deployments
        config.pendleMarketFactoryV3 = address(0); // Pendle is disabled in this reader preset. https://docs.pendle.finance/pendle-v2-dev/Deployments
        config.pendleMarketFactoryV4 = address(0); // Pendle is disabled in this reader preset. https://docs.pendle.finance/pendle-v2-dev/Deployments
        config.pendleMarketFactoryV5 = address(0); // Pendle is disabled in this reader preset. https://docs.pendle.finance/pendle-v2-dev/Deployments
        config.pendleMarketFactoryV6 = address(0); // Pendle is disabled in this reader preset. https://docs.pendle.finance/pendle-v2-dev/Deployments
        config.pendleGaugeController = address(0); // Pendle is disabled in this reader preset.
        config.fluidVaultResolver = 0xA5C3E16523eeeDDcC34706b0E6bE88b4c6EA95cC; // https://github.com/Instadapp/fluid-contracts-public/blob/main/deployments/polygon/VaultResolver.json
        config.fluidLendingResolver = 0x48D32f49aFeAEC7AE66ad7B9264f446fc11a1569; // https://github.com/Instadapp/fluid-contracts-public/blob/main/deployments/polygon/LendingResolver.json
        config.gmxDataStore = address(0); // GMX is configured only on Arbitrum.
        config.gmxReader = address(0); // GMX is configured only on Arbitrum.
        config.gmxRouter = address(0); // GMX is configured only on Arbitrum.
        config.gmxApprovalRouter = address(0); // GMX is configured only on Arbitrum.
        config.pancakeNonfungiblePositionManager = address(0); // PancakeSwap is disabled in this reader preset.
        config.pancakeV3Factory = address(0); // PancakeSwap is disabled in this reader preset.
        config.pancakeMasterChefV3 = address(0); // PancakeSwap is disabled in this reader preset.
        config.pancakeCake = address(0); // PancakeSwap is disabled in this reader preset.
        config.aerodromeNonfungiblePositionManager = address(0); // Aerodrome is configured only on Base.
        config.aerodromeClFactory = address(0); // Aerodrome is configured only on Base.
        config.aerodromeNonfungiblePositionManagerV2 = address(0); // Aerodrome is configured only on Base.
        config.aerodromeClFactoryV2 = address(0); // Aerodrome is configured only on Base.
        config.aerodromeNonfungiblePositionManagerV3 = address(0); // Aerodrome is configured only on Base.
        config.aerodromeClFactoryV3 = address(0); // Aerodrome is configured only on Base.
        config.morphoMarket = 0x1bF0c2541F820E775182832f06c0B7Fc27A25f67; // https://docs.morpho.org/get-started/resources/addresses/
        config.morphoVaultV2Factory = 0xC11a53eE9B1eCc7a068D8e40F8F17926584F97Cf; // morpho-org/sdks blue-sdk addresses.ts
        config.eulerEVC = 0x90811DacA4BD23Fc79A87FBdff7522bED2d24B4B; // https://docs.euler.finance/developers/contract-addresses/
        config.eulerEVaultFactory = address(0); // Euler is disabled in this reader preset.
        config.eulerEarnFactory = address(0); // Euler is disabled in this reader preset.
        config.pancakeUniversalRouter = address(0); // PancakeSwap is disabled in this reader preset.
        config.pancakePermit2 = address(0); // PancakeSwap is disabled in this reader preset.
        config.aerodromeUniversalRouter = address(0); // Aerodrome is configured only on Base.
        config.aerodromeUniversalRouterPermit2 = address(0); // Aerodrome is configured only on Base.
        config.lifiDiamond = 0x1231DEB6f5749EF6cE6943a275A1D3E7486F4EaE; // https://docs.li.fi/introduction/lifi-architecture/smart-contract-addresses
        config.uniswapV2Factory = 0x9e5A52f57b3038F1B8EeE45F28b3C1967e22799C; // https://docs.uniswap.org/contracts/v2/reference/smart-contracts/v2-deployments
        config.uniswapV2Router02 = 0xedf6066a2b290C185783862C7F4776A2C8077AD1; // https://docs.uniswap.org/contracts/v2/reference/smart-contracts/v2-deployments
    }

    function getBscMainnetConfig() internal pure returns (Dev1ReaderConfig memory config) {
        config.permit2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
        config.aaveDataProvider = 0xc90Df74A7c16245c5F5C5870327Ceb38Fe5d5328;
        config.aavePool = 0x6807dc923806fE8Fd134338EABCA509979a7e0cB;
        config.uniswapUniversalRouter = 0x1906c1d672b88cD1B9aC7593301cA990F94Eae07;
        config.uniswapV3NonfungiblePositionManager = 0x7b8A01B39D58278b5DE7e48c8449c9f4F5170613;
        config.wrappedNative = 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c; // WBNB
        config.uniswapV4PositionManager = 0x7A4a5c919aE2541AeD11041A1AEeE68f1287f95b;
        config.uniswapV4PoolManager = 0x28e2Ea090877bF75740558f6BFB36A5ffeE9e9dF;
        config.compoundConfigurator = address(0); // Compound is disabled in this reader preset.
        config.compoundRewards = address(0); // Compound is disabled in this reader preset.
        config.curveMetaRegistry = 0x4C7A5A5D57F98D362f1c00D7135F0dA5B6f82227;
        config.curveStableswapNgFactory = 0xd7E72f3615aa65b92A4DBdC211E296a35512988B;
        config.convexMetaRegistry = address(0); // ProdReader2 has no BNB Chain preset.
        config.convexBooster = address(0); // ProdReader2 has no BNB Chain preset.
        config.stakeDaoMetaRegistry = address(0); // ProdReader2 has no BNB Chain preset.
        config.stakeDaoAccountant = address(0); // ProdReader2 has no BNB Chain preset.
        config.merklDistributor = 0x3Ef3D8bA38EBe18DB133cEc108f4D14CE00Dd9Ae;
        config.pendleRouter = 0x888888888889758F76e7103c6CbF23ABbF58F946;
        config.pendleOracle = 0x5542be50420E88dd7D5B4a3D488FA6ED82F6DAc2;
        config.pendleMarketFactory = 0x2bEa6BfD8fbFF45aA2a893EB3B6d85D10EFcC70E;
        config.pendleMarketFactoryV3 = 0xC40fEbF5A33b8C92B187d9be0fD3fe0ac2E4B07c;
        config.pendleMarketFactoryV4 = 0x7D20e644D2A9e149e5be9bE9aD2aB243a7835d37;
        config.pendleMarketFactoryV5 = 0x7C7f73f7a320364DBB3C9aAa9bCcd402040EE0f9;
        config.pendleMarketFactoryV6 = 0x80cE46449DF1c977f6ba60495125ce282F83DdFB;
        config.pendleGaugeController = 0x704478Dd72FD7F9B83d1F1e0fc18C14B54F034d0;
        config.fluidVaultResolver = address(0); // ProdReader2 has no BNB Chain preset.
        config.fluidLendingResolver = address(0); // ProdReader2 has no BNB Chain preset.
        config.gmxDataStore = address(0); // GMX is configured only on Arbitrum.
        config.gmxReader = address(0); // GMX is configured only on Arbitrum.
        config.gmxRouter = address(0); // GMX is configured only on Arbitrum.
        config.gmxApprovalRouter = address(0); // GMX is configured only on Arbitrum.
        config.pancakeNonfungiblePositionManager = 0x46A15B0b27311cedF172AB29E4f4766fbE7F4364;
        config.pancakeV3Factory = 0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865;
        config.pancakeMasterChefV3 = 0x556B9306565093C855AEA9AE92A594704c2Cd59e;
        config.pancakeCake = 0x0E09FaBB73Bd3Ade0a17ECC321fD13a19e81cE82;
        config.aerodromeNonfungiblePositionManager = address(0); // Aerodrome is configured only on Base.
        config.aerodromeClFactory = address(0); // Aerodrome is configured only on Base.
        config.aerodromeNonfungiblePositionManagerV2 = address(0); // Aerodrome is configured only on Base.
        config.aerodromeClFactoryV2 = address(0); // Aerodrome is configured only on Base.
        config.aerodromeNonfungiblePositionManagerV3 = address(0); // Aerodrome is configured only on Base.
        config.aerodromeClFactoryV3 = address(0); // Aerodrome is configured only on Base.
        config.morphoMarket = 0x01b0Bd309AA75547f7a37Ad7B1219A898E67a83a;
        config.morphoVaultV2Factory = address(0); // Morpho is disabled in the BNB Chain reader preset.
        config.eulerEVC = address(0); // ProdReader2 has no BNB Chain preset.
        config.eulerEVaultFactory = address(0); // ProdReader2 has no BNB Chain preset.
        config.eulerEarnFactory = address(0); // ProdReader2 has no BNB Chain preset.
        config.pancakeUniversalRouter = 0x1A0A18AC4BECDDbd6389559687d1A73d8927E416;
        config.pancakePermit2 = 0x31c2F6fcFf4F8759b3Bd5Bf0e1084A055615c768;
        config.aerodromeUniversalRouter = address(0); // Aerodrome is configured only on Base.
        config.aerodromeUniversalRouterPermit2 = address(0); // Aerodrome is configured only on Base.
        config.lifiDiamond = 0x1231DEB6f5749EF6cE6943a275A1D3E7486F4EaE;
        config.uniswapV2Factory = 0x8909Dc15e40173Ff4699343b6eB8132c65e18eC6;
        config.uniswapV2Router02 = 0x4752ba5DBc23f44D87826276BF6Fd6b1C372aD24;
    }

    function getRobinhoodChainConfig() internal pure returns (Dev1ReaderConfig memory config) {
        config.permit2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
        config.aaveDataProvider = address(0); // Aave is disabled in this reader preset.
        config.aavePool = address(0); // Aave is disabled in this reader preset.
        config.uniswapUniversalRouter = 0x8876789976dEcBfCbBbe364623C63652db8C0904;
        config.uniswapV3NonfungiblePositionManager = 0x73991a25C818Bf1f1128dEAaB1492D45638DE0D3;
        config.wrappedNative = 0x0Bd7D308f8E1639FAb988df18A8011f41EAcAD73;
        config.uniswapV4PositionManager = 0x58daec3116aae6D93017bAAea7749052E8a04fA7;
        config.uniswapV4PoolManager = 0x8366a39CC670B4001A1121B8F6A443A643e40951;
        config.compoundConfigurator = address(0); // Compound is disabled in this reader preset.
        config.compoundRewards = address(0); // Compound is disabled in this reader preset.
        config.curveMetaRegistry = 0xe6dA14500f0b5783E2325F9C5a7eE5d99DA0fB42;
        config.curveStableswapNgFactory = 0x8271e06E5887FE5ba05234f5315c19f3Ec90E8aD;
        config.convexMetaRegistry = address(0); // Convex is disabled in this reader preset.
        config.convexBooster = address(0); // Convex is disabled in this reader preset.
        config.stakeDaoMetaRegistry = address(0); // Stake DAO is disabled in this reader preset.
        config.stakeDaoAccountant = address(0); // Stake DAO is disabled in this reader preset.
        config.merklDistributor = 0x3Ef3D8bA38EBe18DB133cEc108f4D14CE00Dd9Ae;
        config.pendleRouter = 0x888888888889758F76e7103c6CbF23ABbF58F946; // https://github.com/pendle-finance/pendle-core-v2-public/blob/main/deployments/4663-core.json
        config.pendleOracle = 0x5542be50420E88dd7D5B4a3D488FA6ED82F6DAc2; // https://github.com/pendle-finance/pendle-core-v2-public/blob/main/deployments/4663-core.json
        config.pendleMarketFactory = address(0); // Only factory V6 is listed for Robinhood. https://github.com/pendle-finance/pendle-core-v2-public/blob/main/deployments/4663-core.json
        config.pendleMarketFactoryV3 = address(0); // Only factory V6 is listed for Robinhood. https://github.com/pendle-finance/pendle-core-v2-public/blob/main/deployments/4663-core.json
        config.pendleMarketFactoryV4 = address(0); // Only factory V6 is listed for Robinhood. https://github.com/pendle-finance/pendle-core-v2-public/blob/main/deployments/4663-core.json
        config.pendleMarketFactoryV5 = address(0); // Only factory V6 is listed for Robinhood. https://github.com/pendle-finance/pendle-core-v2-public/blob/main/deployments/4663-core.json
        config.pendleMarketFactoryV6 = 0x544BF81c855AE84c1e8b65d5E38770898D01EeE2; // https://github.com/pendle-finance/pendle-core-v2-public/blob/main/deployments/4663-core.json
        config.pendleGaugeController = 0x7e500c6efBb00FD3227888256E477171a1304721; // https://github.com/pendle-finance/pendle-core-v2-public/blob/main/deployments/4663-core.json
        config.fluidVaultResolver = address(0); // Fluid is disabled in this reader preset.
        config.fluidLendingResolver = address(0); // Fluid is disabled in this reader preset.
        config.gmxDataStore = address(0); // GMX is configured only on Arbitrum.
        config.gmxReader = address(0); // GMX is configured only on Arbitrum.
        config.gmxRouter = address(0); // GMX is configured only on Arbitrum.
        config.gmxApprovalRouter = address(0); // GMX is configured only on Arbitrum.
        config.pancakeNonfungiblePositionManager = 0x46A15B0b27311cedF172AB29E4f4766fbE7F4364;
        config.pancakeV3Factory = 0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865;
        config.pancakeMasterChefV3 = address(0); // PancakeSwap v3 farming is not configured on Robinhood.
        config.pancakeCake = address(0); // CAKE rewards are not configured on Robinhood.
        config.aerodromeNonfungiblePositionManager = address(0); // Aerodrome is configured only on Base.
        config.aerodromeClFactory = address(0); // Aerodrome is configured only on Base.
        config.aerodromeNonfungiblePositionManagerV2 = address(0); // Aerodrome is configured only on Base.
        config.aerodromeClFactoryV2 = address(0); // Aerodrome is configured only on Base.
        config.aerodromeNonfungiblePositionManagerV3 = address(0); // Aerodrome is configured only on Base.
        config.aerodromeClFactoryV3 = address(0); // Aerodrome is configured only on Base.
        config.morphoMarket = 0x9D53d5E3bd5E8d4Cbfa6DB1ca238AEA02E651010;
        config.morphoVaultV2Factory = 0x0FBad98595b0186dA120E41f77C102beb49f803c;
        config.eulerEVC = address(0); // Euler is disabled in this reader preset.
        config.eulerEVaultFactory = address(0); // Euler is disabled in this reader preset.
        config.eulerEarnFactory = address(0); // Euler is disabled in this reader preset.
        config.pancakeUniversalRouter = 0xE28c0e44F4016b073db20cF28971CAc6ce3664D3;
        config.pancakePermit2 = 0x31c2F6fcFf4F8759b3Bd5Bf0e1084A055615c768;
        config.aerodromeUniversalRouter = address(0); // Aerodrome is configured only on Base.
        config.aerodromeUniversalRouterPermit2 = address(0); // Aerodrome is configured only on Base.
        config.lifiDiamond = 0xB477751B76CF82d00a686A1232f5fCD772414Af3;
        config.uniswapV2Factory = 0x8bcEaA40B9AcdfAedF85AdF4FF01F5Ad6517937f;
        config.uniswapV2Router02 = 0x89e5DB8B5aA49aA85AC63f691524311AEB649eba;
    }

    function getConfigByChainId(uint256 chainId) internal pure returns (Dev1ReaderConfig memory) {
        if (chainId == 42161) {
            return getArbitrumMainnetConfig();
        }
        if (chainId == 10) {
            return getOptimismMainnetConfig();
        }
        if (chainId == 8453) {
            return getBaseMainnetConfig();
        }
        if (chainId == 1) {
            return getEthereumMainnetConfig();
        }
        if (chainId == 137) {
            return getPolygonMainnetConfig();
        }
        if (chainId == 56) {
            return getBscMainnetConfig();
        }
        if (chainId == 4663) {
            return getRobinhoodChainConfig();
        }
        revert("Unsupported chain ID");
    }

    function getNetworkNameByChainId(uint256 chainId) internal pure returns (string memory) {
        if (chainId == 42161) {
            return "Arbitrum Mainnet";
        }
        if (chainId == 10) {
            return "Optimism Mainnet";
        }
        if (chainId == 8453) {
            return "Base Mainnet";
        }
        if (chainId == 1) {
            return "Ethereum Mainnet";
        }
        if (chainId == 137) {
            return "Polygon Mainnet";
        }
        if (chainId == 56) {
            return "BSC Mainnet";
        }
        if (chainId == 4663) {
            return "Robinhood Chain";
        }
        revert("Unsupported chain ID");
    }
}
