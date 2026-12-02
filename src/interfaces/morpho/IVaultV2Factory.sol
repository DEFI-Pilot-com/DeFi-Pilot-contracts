// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.30;

interface IVaultV2Factory {
    function isVaultV2(address vault) external view returns (bool);
}
