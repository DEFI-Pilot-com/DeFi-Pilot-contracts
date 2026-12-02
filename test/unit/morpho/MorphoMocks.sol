// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Id, MarketParams, Market, Position} from "../../../src/interfaces/morpho/IMorphoMarket.sol";
import {MockToken} from "../../helpers/MockToken.sol";

/// @dev Public getters return the struct fields in the order of Morpho's own public mappings.
contract MockMorphoBlue {
    mapping(Id => MarketParams) public idToMarketParams;
    mapping(Id => Market) public market;
    mapping(Id => mapping(address => Position)) public position;

    function setMarket(Id id, MarketParams memory marketParams, Market memory marketState) external {
        idToMarketParams[id] = marketParams;
        market[id] = marketState;
    }

    function setPosition(Id id, address user, Position memory userPosition) external {
        position[id][user] = userPosition;
    }

    /// @dev Borrows at one unit of assets per 1e6 shares, the rate of the markets set by the tests, and pays the loan
    ///      token out like Morpho does; health is not checked.
    function borrow(MarketParams memory marketParams, uint256 assets, uint256, address onBehalf, address receiver)
        external
        returns (uint256, uint256)
    {
        Id id = Id.wrap(keccak256(abi.encode(marketParams)));
        position[id][onBehalf].borrowShares += uint128(assets * 1e6);
        MockToken(marketParams.loanToken).mint(receiver, assets);
        return (assets, assets * 1e6);
    }
}

/// @dev Rate grows linearly with utilization of the market passed in, per market id, like AdaptiveCurveIrm's curve.
contract MockUtilizationIrm {
    mapping(Id => uint256) public rateAtFullUtilization;

    function setRateAtFullUtilization(Id id, uint256 rate) external {
        rateAtFullUtilization[id] = rate;
    }

    function borrowRateView(MarketParams memory marketParams, Market memory marketState)
        external
        view
        returns (uint256)
    {
        if (marketState.totalSupplyAssets == 0) return 0;
        return rateAtFullUtilization[Id.wrap(keccak256(abi.encode(marketParams)))] * marketState.totalBorrowAssets
            / marketState.totalSupplyAssets;
    }
}

/// @dev Vault V2 surface the reader touches; shares are priced at a fixed rate in assets per 1e18 shares.
contract MockVaultV2 {
    address public asset;
    address public adapterRegistry;
    address[] public adapters;
    mapping(bytes4 => bool) public abdicated;
    mapping(address => uint256) public balanceOf;
    uint256 public assetsPerShare;

    function setAsset(address newAsset) external {
        asset = newAsset;
    }

    function setAdapterRegistry(address newAdapterRegistry) external {
        adapterRegistry = newAdapterRegistry;
    }

    function setAdapters(address[] memory newAdapters) external {
        adapters = newAdapters;
    }

    function setAbdicated(bytes4 selector, bool isAbdicated) external {
        abdicated[selector] = isAbdicated;
    }

    function setBalance(address account, uint256 shares) external {
        balanceOf[account] = shares;
    }

    function setAssetsPerShare(uint256 assets) external {
        assetsPerShare = assets;
    }

    function adaptersLength() external view returns (uint256) {
        return adapters.length;
    }

    function convertToAssets(uint256 shares) external view returns (uint256) {
        return shares * assetsPerShare / 1e18;
    }
}

contract MockVaultV2Factory {
    mapping(address => bool) public isVaultV2;

    function setVaultV2(address vault, bool created) external {
        isVaultV2[vault] = created;
    }
}

contract MockAdapterRegistry {
    mapping(address => bool) public isInRegistry;

    function setInRegistry(address adapter, bool listed) external {
        isInRegistry[adapter] = listed;
    }
}
