// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

/// @notice The one Aave address the reader publishes.
/// @dev `AAVE_DATA_PROVIDER` is immutable but not public, so it cannot be read
///      directly. The pool is public, and Aave chains from it:
///      pool.ADDRESSES_PROVIDER().getPoolDataProvider(). Deriving the provider
///      that way keeps every address the reader USES rooted in the reader itself.
interface IAaveReader {
    function AAVE_CONTRACT() external view returns (address);
}

/// @dev Slipstream on Base has THREE generations: each with its own `CLFactory` and its own NFPM.
///      The reader holds all three pairs as immutables, and the protector slot says which
///      generation the position belongs to. The V2/V3 getters appeared only in the new reader —
///      the old one does not have them, and that is a normal answer, not a failure: the old reader
///      physically cannot hold a position of the second or third generation.
interface IAerodromeReader {
    function AERODROME_NONFUNGIBLE_POSITION_MANAGER()
        external
        view
        returns (address);

    function AERODROME_CL_FACTORY() external view returns (address);

    function AERODROME_NONFUNGIBLE_POSITION_MANAGER_V2()
        external
        view
        returns (address);

    function AERODROME_CL_FACTORY_V2() external view returns (address);

    function AERODROME_NONFUNGIBLE_POSITION_MANAGER_V3()
        external
        view
        returns (address);

    function AERODROME_CL_FACTORY_V3() external view returns (address);
}

interface ICompoundReader {
    function COMPOUND_REWARDS() external view returns (address);
}

interface IWrappedLpReader {
    function CURVE_META_REGISTRY() external view returns (address);

    function CONVEX_META_REGISTRY() external view returns (address);

    function STAKEDAO_META_REGISTRY() external view returns (address);

    function CONVEX_BOOSTER() external view returns (address);

    function STAKEDAO_ACCOUNTANT() external view returns (address);
}

interface IFluidReader {
    function FLUID_VAULT_RESOLVER() external view returns (address);
}

interface IGmxReader {
    function GMX_DATA_STORE() external view returns (address);

    function GMX_READER() external view returns (address);
}

interface IMorphoReader {
    function MORPHO_MARKET() external view returns (address);
}

/// @dev The allow-lists are `pure` functions of the reader's libraries, not of the reader itself.
///      The linker bakes the library address into the reader's bytecode, and there is no way to
///      get it onchain, so the addresses come in as a parameter: they live in the public
///      `reader-addresses.json`, and there is nothing to forge here — this is a pure read, it grants
///      no rights. Once the reader starts returning the lists itself, a branch
///      "address is zero — ask the reader" will appear here.
interface IMorphoEarnLibrary {
    function getAllowedVaults(
        uint256 chainId
    ) external pure returns (address[] memory);
}

interface IMorphoMarketLibrary {
    function getAllowedMarkets(
        uint256 chainId
    ) external pure returns (bytes32[] memory);
}

interface IPancakeReader {
    function PANCAKE_NONFUNGIBLE_POSITION_MANAGER()
        external
        view
        returns (address);

    function PANCAKE_V3_FACTORY() external view returns (address);

    /// @dev The reader knows about the farm: it hardcodes the MasterChef and CAKE and accounts for
    ///      the uncollected reward in the balance of a staked position. While the module did
    ///      not read them, reconciliation diverged by all uncollected CAKE in every
    ///      block.
    function PANCAKE_MASTER_CHEF_V3() external view returns (address);

    function PANCAKE_CAKE() external view returns (address);
}

interface IPendleReader {
    function PENDLE_ORACLE() external view returns (address);
}

/// @notice The addresses the reader itself was configured with.
/// @dev Published as public immutables by the reader hosting
///      "4-254 UniswapV3PoolLibrary". Taking them from there instead of a
///      constructor removes a whole class of drift: the module physically
///      cannot point at a different position manager than the reader does.
interface IUniswapV3Reader {
    function UNISWAP_NONFUNGIBLE_POSITION_MANAGER()
        external
        view
        returns (address);

    function UNISWAP_V3_FACTORY() external view returns (address);
}

interface IUniswapV4Reader {
    function UNISWAP_V4_POSITION_MANAGER() external view returns (address);

    function UNISWAP_V4_POOL_MANAGER() external view returns (address);
}
