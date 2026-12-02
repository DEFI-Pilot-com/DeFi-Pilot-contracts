// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

/// @notice Factories as declared by the strategy's reader itself.
/// @dev The order of the getters here is the order of generations in the response. In Slipstream
///      the generation determines the position manager: a second-generation pool cannot be minted into
///      with the first-generation manager, so the generation number must arrive together
///      with the pool rather than be reconstructed by the client from the factory address.
interface IAerodromeReader {
    function AERODROME_NONFUNGIBLE_POSITION_MANAGER()
        external
        view
        returns (address);

    function AERODROME_NONFUNGIBLE_POSITION_MANAGER_V2()
        external
        view
        returns (address);

    function AERODROME_NONFUNGIBLE_POSITION_MANAGER_V3()
        external
        view
        returns (address);

    function AERODROME_CL_FACTORY() external view returns (address);

    function AERODROME_CL_FACTORY_V2() external view returns (address);

    function AERODROME_CL_FACTORY_V3() external view returns (address);
}

interface IUniswapV3Reader {
    function UNISWAP_NONFUNGIBLE_POSITION_MANAGER()
        external
        view
        returns (address);

    function UNISWAP_V3_FACTORY() external view returns (address);
}

interface IPancakeReader {
    function PANCAKE_NONFUNGIBLE_POSITION_MANAGER()
        external
        view
        returns (address);

    function PANCAKE_V3_FACTORY() external view returns (address);
}
