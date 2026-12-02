// SPDX-License-Identifier: LicenseRef-Curve-All-Rights-Reserved
// This identifier refers to the original Curve all-rights-reserved notices.
// https://github.com/curvefi/stableswap-ng/blob/main/contracts/main/CurveStableSwapFactoryNG.vy
// https://github.com/curvefi/stableswap-ng/blob/main/LICENSE
pragma solidity 0.8.30;

interface ICurveStableSwapNGFactory {
    function is_meta(address pool) external view returns (bool);
    function get_pool_asset_types(address pool) external view returns (uint8[] memory);
}
