// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {CurveForkBase} from "./CurveForkBase.sol";

/// @notice Curve pool allow list on the live pools (DECISIONS 105-107, BREAKING_CHANGES 2026-11-06): a Curve slot, a
///         Convex deposit slot and a Stake DAO vault slot are refused with E_43 for pools outside the list of the
///         chain, with every coin of those pools in the basket, and accepted for a listed pool next to them. The
///         refused pools are the ones the fork tests of 27.10 ran through the slots before the list: native ETH
///         (DECISIONS 106), Yield Basis (DECISIONS 105), metapools, StableSwap NG pools, old factory and twocrypto
///         pools; the NG oracle and NG metapools are in CurveStableswapNgFork, the lending and blanked-coin pools in
///         CurveLendingAndGateFork.
contract CurveAllowListFork is CurveForkBase {
    // Ethereum pools: api.curve.finance/v1/getPools/ethereum/*, 27.10.2026; none is in curve-whitelist-final-2026-11-06
    address internal constant ETH_STETH_POOL = 0xDC24316b9AE028F1497c275EB9192a3Ea0f67022; // main, ETH/stETH
    address internal constant ETH_STETH_WETH_POOL = 0x828b154032950C8ff7CF8085D841723Db2696056; // plain2balances
    address internal constant ETH_DOLA_SUSDE_POOL = 0x744793B5110f6ca9cC7CDfe1CE16677c3Eb192ef; // NG, sUSDe ERC-4626
    address internal constant ETH_RLUSD_USDC_POOL = 0xD001aE433f254283FeCE51d4ACcE8c53263aa186; // NG plain
    address internal constant ETH_PXETH_STETH_POOL = 0x6951bDC4734b9f7F3E1B74afeBC670c736A0EDB6; // NG, rebasing
    address internal constant ETH_LUSD_META_POOL = 0xEd279fDD11cA84bEef15AF5D39BB4d4bEE23F0cA; // factory metapool
    address internal constant ETH_MUSD_META_POOL = 0x8474DdbE98F5aA3179B3B3F5942D724aFcdec9f6; // main metapool
    address internal constant ETH_CVX_ETH_POOL = 0xB576491F1E6e5E62f1d8F26062Ee822B40B0E0d4; // crypto v2
    address internal constant ETH_EURS_USDC_POOL = 0x98a7F18d4E56Cfe84E3D081B40001B3d5bD3eB8B; // crypto v2
    address internal constant ETH_YFI_ETH_POOL = 0xC26b89A667578ec7b3f11b2F98d6Fd15C07C54ba; // CryptoSwap factory
    address internal constant ETH_YB_CBBTC_POOL = 0x83f24023d15d835a213df24fd309c47dAb5BEb32; // FXSwap, Yield Basis
    address internal constant ETH_CRVUSD_WETH_POOL = 0x9C9bC7E9F54155760Fb03d406C8813453F284388; // twocrypto v3.0.0
    // listed: Curve.fi Factory Plain Pool crvUSD/USDC, item 6 of the Ethereum list
    address internal constant ETH_CRVUSD_USDC_POOL = 0x4DEcE678ceceb27446b35C672dC7d61F30bAD69E;

    // Arbitrum pools: api.curve.finance/v1/getPools/arbitrum/*, 27.10.2026; none is in the list
    address internal constant ARB_WSTETH_POOL = 0x6eB2dc694eB516B16Dc9FBc678C60052BbdD7d80; // main, ETH/wstETH
    address internal constant ARB_FRAXBP_POOL = 0xC9B8a3FDECB9D5b218d02555a8Baf332E5B740d5; // plain2basic
    address internal constant ARB_FRXETH_POOL = 0x1DeB3b1cA6afca0FF9C5cE9301950dC98Ac0D523; // plain2basicema
    address internal constant ARB_XUSD_META_POOL = 0xb34a7d1444a707349Bc7b981B7F2E1f20F81F013; // factory metapool
    address internal constant ARB_RSR_WETH_POOL = 0x98961b846D1a046701Af1a56023e29FF55522aD5; // twocrypto v2.1.0
    address internal constant ARB_BRAT_USDT_POOL = 0xEef48Df5F1c509cD9730774b4e8A4464626ef8D5; // twocrypto v3.0.0
    // listed: Curve.fi USDC/USDT (2pool), item 2 of the Arbitrum list
    address internal constant ARB_TWO_POOL = 0x7f90122BF0700F9E7e1F688fe926940E8839F353;

    // Convex pids: Booster.poolInfo at the pinned blocks (convex-eth platform contracts.json booster, the
    // convexBooster of ProtocolAddressesConfig)
    uint256 internal constant ETH_STETH_PID = 25;
    uint256 internal constant ETH_EURS_USDC_PID = 54;
    uint256 internal constant ETH_DOLA_SUSDE_PID = 398;
    uint256 internal constant ETH_CRVUSD_USDC_PID = 182; // listed pool
    uint256 internal constant ARB_FRAXBP_PID = 10;
    uint256 internal constant ARB_FRXETH_PID = 14;
    uint256 internal constant ARB_TWO_POOL_PID = 7; // listed pool

    // Stake DAO v2 vaults: api.stakedao.org/api/strategies/v2/curve/{1,42161}.json, checked at the pinned blocks by
    // ProtocolController.vault(gauge) of the accountant's PROTOCOL_CONTROLLER and the vault's asset()
    address internal constant ETH_DOLA_SUSDE_VAULT = 0x0c36ad1a68cdbBBFafaD7d03bb97cbaB24174e55;
    address internal constant ETH_EURS_USDC_VAULT = 0x9c0f43f85C78005401aBc605D74fD435c0fCEbDd;
    address internal constant ETH_CRVUSD_USDC_VAULT = 0xD4467fBCBd3511112D2FD1af667E745D4987C8eb; // listed pool
    address internal constant ARB_UNIETH_WETH_VAULT = 0x7d0172E4b2c154b5966fc42937c5Ec406793DFAb;
    address internal constant ARB_USDC_USDT_VAULT = 0x5E162b4AC251599a218B0C37b4854E33a54fFCa7; // listed pool

    uint8 internal constant CURVE_SLOT = 1;
    uint8 internal constant DEPOSIT_SLOT = 33;
    uint8 internal constant VAULT_SLOT = 97;

    function test_Curve_EthereumPoolsOutsideTheListRefused() external {
        _stand(true, _ethereumCoins(), false);
        address[10] memory refused = [
            ETH_STETH_POOL,
            ETH_STETH_WETH_POOL,
            ETH_DOLA_SUSDE_POOL,
            ETH_RLUSD_USDC_POOL,
            ETH_PXETH_STETH_POOL,
            ETH_CVX_ETH_POOL,
            ETH_EURS_USDC_POOL,
            ETH_YFI_ETH_POOL,
            ETH_YB_CBBTC_POOL,
            ETH_CRVUSD_WETH_POOL
        ];

        for (uint256 i; i < refused.length; i++) {
            _assertRefused(CURVE_SLOT, abi.encode(refused[i]), vm.toString(refused[i]));
        }
        _activate(CURVE_SLOT, abi.encode(ETH_CRVUSD_USDC_POOL));
        assertEq(uint256(_flags()) & (1 << CURVE_SLOT), 1 << CURVE_SLOT, "listed pool not stored");
    }

    /// @notice Metapools with their own coin, the underlying coins of the base pool and the base pool's LP in the
    ///         basket (the LP priced through a proxy feed, CurveForkBase): no coin is unpriced, so the refusal is the
    ///         list's. Before the list both pools passed the gate with their underlying coins (their lifecycles ran on
    ///         27.10).
    function test_Curve_EthereumMetapoolsOutsideTheListRefused() external {
        address[] memory coins = new address[](5);
        coins[0] = ETH_LUSD;
        coins[1] = ETH_MUSD;
        coins[2] = ETH_DAI;
        coins[3] = ETH_USDT;
        coins[4] = ETH_3CRV;
        _stand(true, coins, false);
        address[2] memory refused = [ETH_LUSD_META_POOL, ETH_MUSD_META_POOL];

        for (uint256 i; i < refused.length; i++) {
            _assertRefused(CURVE_SLOT, abi.encode(refused[i]), vm.toString(refused[i]));
        }
    }

    function test_Curve_ArbitrumPoolsOutsideTheListRefused() external {
        _stand(false, _arbitrumCoins(), false);
        address[6] memory refused = [
            ARB_WSTETH_POOL, ARB_FRAXBP_POOL, ARB_FRXETH_POOL, ARB_XUSD_META_POOL, ARB_RSR_WETH_POOL, ARB_BRAT_USDT_POOL
        ];

        for (uint256 i; i < refused.length; i++) {
            _assertRefused(CURVE_SLOT, abi.encode(refused[i]), vm.toString(refused[i]));
        }
        _activate(CURVE_SLOT, abi.encode(ARB_TWO_POOL));
        assertEq(uint256(_flags()) & (1 << CURVE_SLOT), 1 << CURVE_SLOT, "listed pool not stored");
    }

    function test_Convex_EthereumPidsOfPoolsOutsideTheListRefused() external {
        _stand(true, _ethereumCoins(), false);
        uint256[3] memory refused = [ETH_STETH_PID, ETH_EURS_USDC_PID, ETH_DOLA_SUSDE_PID];

        for (uint256 i; i < refused.length; i++) {
            _assertRefused(DEPOSIT_SLOT, abi.encode(refused[i]), vm.toString(i));
        }
        _activate(DEPOSIT_SLOT, abi.encode(ETH_CRVUSD_USDC_PID));
        assertEq(uint256(_flags()) & (1 << DEPOSIT_SLOT), 1 << DEPOSIT_SLOT, "pid of the listed pool not stored");
    }

    function test_Convex_ArbitrumPidsOfPoolsOutsideTheListRefused() external {
        _stand(false, _list(ARB_FRAX, ARB_USDC_E, ARB_FRXETH, ARB_USDT), false);
        uint256[2] memory refused = [ARB_FRAXBP_PID, ARB_FRXETH_PID];

        for (uint256 i; i < refused.length; i++) {
            _assertRefused(DEPOSIT_SLOT, abi.encode(refused[i]), vm.toString(i));
        }
        _activate(DEPOSIT_SLOT, abi.encode(ARB_TWO_POOL_PID));
        assertEq(uint256(_flags()) & (1 << DEPOSIT_SLOT), 1 << DEPOSIT_SLOT, "pid of the listed pool not stored");
    }

    function test_StakeDao_EthereumVaultsOfPoolsOutsideTheListRefused() external {
        _stand(true, _ethereumCoins(), false);
        address[2] memory refused = [ETH_DOLA_SUSDE_VAULT, ETH_EURS_USDC_VAULT];

        for (uint256 i; i < refused.length; i++) {
            _assertRefused(VAULT_SLOT, abi.encode(refused[i]), vm.toString(i));
        }
        _activate(VAULT_SLOT, abi.encode(ETH_CRVUSD_USDC_VAULT));
        assertEq(uint256(_flags()) & (1 << VAULT_SLOT), 1 << VAULT_SLOT, "vault of the listed pool not stored");
    }

    function test_StakeDao_ArbitrumVaultOfPoolOutsideTheListRefused() external {
        _stand(false, _list(ARB_UNIETH, ARB_USDT), false);

        _assertRefused(VAULT_SLOT, abi.encode(ARB_UNIETH_WETH_VAULT), "uniETH/WETH vault");
        _activate(VAULT_SLOT, abi.encode(ARB_USDC_USDT_VAULT));
        assertEq(uint256(_flags()) & (1 << VAULT_SLOT), 1 << VAULT_SLOT, "vault of the listed pool not stored");
    }

    /// @dev The slot payload is refused by checkReaderData and its activation reverts with E_43. A separate frame
    ///      for the loops above: with the check inlined there the file stopped compiling under via_ir on 19.11
    ///      ("stack too deep" after the merge of master 1d6a3f86).
    function _assertRefused(uint8 slot, bytes memory payload, string memory label) internal {
        assertFalse(reader2.checkReaderData(protector, slot, payload), label);
        vm.expectRevert(bytes("E_43"));
        _activate(slot, payload);
    }

    /// @notice Every coin of the refused Arbitrum pools and of the listed control pool, the xUSD metapool's FRAXBP LP
    ///         included (priced through a proxy feed); WETH and USDC come with the stand.
    function _arbitrumCoins() internal pure returns (address[] memory coins) {
        coins = new address[](9);
        coins[0] = ARB_WSTETH;
        coins[1] = ARB_FRAX;
        coins[2] = ARB_USDC_E;
        coins[3] = ARB_FRXETH;
        coins[4] = ARB_XUSD;
        coins[5] = ARB_RSR;
        coins[6] = ARB_BRAT;
        coins[7] = ARB_USDT;
        coins[8] = ARB_FRAXBP_LP;
    }

    /// @notice Every coin of the refused Ethereum pools except the metapools' 3Crv, and the listed control pool's
    ///         crvUSD; WETH and USDC come with the stand.
    function _ethereumCoins() internal pure returns (address[] memory coins) {
        coins = new address[](10);
        (coins[0], coins[1], coins[2], coins[3]) = (ETH_STETH, ETH_DOLA, ETH_SUSDE, ETH_RLUSD);
        (coins[4], coins[5], coins[6], coins[7]) = (ETH_PXETH, ETH_CVX, ETH_EURS, ETH_YFI);
        (coins[8], coins[9]) = (ETH_CBBTC, ETH_CRVUSD);
    }
}
