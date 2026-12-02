// SPDX-License-Identifier: LicenseRef-Curve-All-Rights-Reserved
// This identifier refers to the original Curve all-rights-reserved notices for StableSwap and CryptoSwap.
// https://github.com/curvefi/curve-contract/blob/master/LICENSE
// https://github.com/curvefi/stableswap-ng/blob/main/contracts/main/CurveStableSwapNG.vy
// https://github.com/curvefi/curve-crypto-contract/blob/master/contracts/tricrypto/CurveCryptoSwap.vy
// https://github.com/curvefi/tricrypto-ng/blob/main/contracts/main/CurveTricryptoOptimized.vy
pragma solidity 0.8.30;

interface ICurvePool {
    function coins(uint256 i) external view returns (address);
    function balances(uint256 i) external view returns (uint256);
    function get_virtual_price() external view returns (uint256);
    function gamma() external view returns (uint256);
    function price_scale() external view returns (uint256);
    function price_scale(uint256 i) external view returns (uint256);
}
