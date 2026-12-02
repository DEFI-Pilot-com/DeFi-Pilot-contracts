// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../../../interfaces/IERC20Extended.sol";
import {IAavePool} from "../../../interfaces/aave/IAavePool.sol";
import {IAavePoolAddressesProvider} from "../../../interfaces/aave/IAavePoolAddressesProvider.sol";
import {IAaveDataProvider} from "../../../interfaces/aave/IAaveDataProvider.sol";
import {IProtocolViewModule, ProtocolModuleResult, ProtocolPosition, TokenAmount, RewardAmount, IndexedBalance, HealthInfo} from "../IProtocolViewModule.sol";
import {ViewModuleLib} from "../ViewModuleLib.sol";
import {IProtectorBridge, IBridgeRegistry} from "../ProtectorBridge.sol";
import {IAaveReader} from "../IProtocolReaderViews.sol";
import {IAaveUiPoolDataProvider} from "../../../interfaces/aave/IAaveUiPoolDataProvider.sol";

/// @notice Aave v3 supply and debt.
/// @dev Two things set this module apart from the DEX ones.
///
///      First, Aave has no per-position slots: AaveLibrary walks the Protector's
///      basket and pairs each asset with its aToken and variable debt token. So
///      one position comes back, holding a leg per asset.
///
///      Second, the asset list comes from Aave itself, not from a database of
///      "allowed tokens". A stored list is a copy of something the protocol
///      already knows, and copies go stale the moment a new market opens.
contract AaveViewModule is IProtocolViewModule {
    /// @notice The single door to the Protector and its readers.
    /// @dev The proxy address, not the bridge implementation: the implementation
    ///      is swapped underneath it, so a change in the Protector's or the
    ///      reader's ABI does not force this module to be rebuilt.
    IProtectorBridge public immutable BRIDGE;

    /// @notice The bridge for this call: the caller's, or this module's default.
    /// @dev Zero means "the current generation" — then the address baked in at
    ///      deployment is used. A client reading a strategy that still runs an
    ///      older Protector passes the address of the bridge built for it, and
    ///      the module is neither rebuilt nor re-registered.
    function _bridge(address bridge) private view returns (IProtectorBridge) {
        // Zero and the router's own address mean the same "read as usual". The
        // second happens when describe has already resolved the bridge and passes
        // it on to a public helper: demanding that the router be registered with
        // itself would be nonsense.
        if (bridge == address(0) || bridge == address(BRIDGE)) return BRIDGE;
        // Only what the maintainer registered may be named. The question goes to
        // the router whose address is baked in here at deployment — answering it
        // is the router's own method, not a forward to an implementation, so the
        // answer cannot be substituted.
        require(
            IBridgeRegistry(address(BRIDGE)).isBridgeRegistered(bridge),
            "Bridge not registered"
        );
        return IProtectorBridge(bridge);
    }

    bytes32 private constant KEY = bytes32("aave");
    bytes32 private constant KIND = bytes32("aave");
    string private constant LIBRARY_NAME = "AaveLibrary";

    /// @dev In the constructor, and that is not a step back from taking addresses
    ///      off the reader. Pool and data provider are derived because the reader
    ///      USES them and disagreeing with it would be a bug. The UI contract the
    ///      reader has never heard of — there is nothing to derive it from, and a
    ///      database row would be no better than an immutable here.
    IAaveUiPoolDataProvider public immutable UI_POOL_DATA_PROVIDER;

    /// @dev The bridge comes first in every one of the thirteen modules, so the
    ///      deploy script never has to remember a per-module position for it.
    constructor(address bridge, address _uiPoolDataProvider) {
        require(bridge != address(0), "Zero bridge");
        require(_uiPoolDataProvider != address(0), "Zero address");
        BRIDGE = IProtectorBridge(bridge);
        UI_POOL_DATA_PROVIDER = IAaveUiPoolDataProvider(_uiPoolDataProvider);
    }

    function moduleKey() external pure returns (bytes32) {
        return KEY;
    }

    function moduleInfo()
        external
        pure
        returns (string memory name, string memory version)
    {
        return ("AaveViewModule", "2.0.0");
    }

    /// @notice Pool, addresses provider and data provider, all from the reader.
    function addresses(
        address protector,
        address bridgeAddress
    )
        public
        view
        returns (address pool, address addressesProvider, address dataProvider)
    {
        IProtectorBridge bridge = _bridge(bridgeAddress);
        IProtectorBridge.LibraryLocation memory location = bridge.locateLibrary(
            protector,
            LIBRARY_NAME
        );
        require(location.found, "Aave reader not found");
        bool answered;
        (pool, addressesProvider, dataProvider, answered) = _addresses(
            location,
            bridge
        );
        require(answered, "Aave reader does not expose AAVE_CONTRACT");
    }

    function _addresses(
        IProtectorBridge.LibraryLocation memory location,
        IProtectorBridge bridge
    )
        private
        view
        returns (
            address pool,
            address addressesProvider,
            address dataProvider,
            bool answered
        )
    {
        (pool, answered) = bridge.readerAddressAt(
            location,
            IAaveReader.AAVE_CONTRACT.selector
        );
        // A zero must not be followed down the chain: ADDRESSES_PROVIDER() on an
        // empty address reverts without data — precisely the failure being fixed.
        if (pool == address(0))
            return (pool, addressesProvider, dataProvider, answered);
        addressesProvider = IAavePool(pool).ADDRESSES_PROVIDER();
        dataProvider = IAavePoolAddressesProvider(addressesProvider)
            .getPoolDataProvider();
    }

    /// @notice Every asset the strategy could touch in Aave.
    /// @dev The intersection of two sets: what Aave lists as a reserve, and what
    ///      the strategy accounts for — the Protector's basket plus the aux
    ///      tokens it has activated. That second set is exactly what `aaveLibrary`
    ///      walks, so every asset shown here can also reach the comparison.
    function candidateAssets(
        address protector,
        address bridgeAddress
    ) public view returns (address[] memory assets) {
        IProtectorBridge bridge = _bridge(bridgeAddress);
        (, address addressesProvider, ) = addresses(protector, address(bridge));
        address[] memory reserves = UI_POOL_DATA_PROVIDER.getReservesList(
            addressesProvider
        );

        // The intersection is computed by the bridge: the basket and the aux
        // registry are the Protector's business. One call for the whole list
        // rather than one per reserve: there are dozens of them.
        assets = bridge.filterKnownTokens(protector, reserves);
    }

    function describe(
        address protector,
        bool includeEmpty,
        address bridgeAddress
    ) external view returns (ProtocolModuleResult memory result) {
        IProtectorBridge bridge = _bridge(bridgeAddress);
        result.protocolKey = KEY;
        result.module = address(this);
        result.ok = true;

        IProtectorBridge.LibraryLocation memory location = bridge.locateLibrary(
            protector,
            LIBRARY_NAME
        );
        result.readerIndex = location.readerIndex;
        result.readerFound = location.found;
        if (!location.found) {
            result.matchesReader = true;
            return result;
        }

        (address pool, , address dataProvider, bool answered) = _addresses(
            location,
            bridge
        );
        if (!answered)
            return ViewModuleLib.noConfigSource(result, "AAVE_CONTRACT");
        if (pool == address(0))
            return ViewModuleLib.notConfigured(result, "AAVE_CONTRACT");
        address[] memory assets = candidateAssets(protector, address(bridge));

        TokenAmount[] memory supplied = new TokenAmount[](assets.length);
        TokenAmount[] memory borrowed = new TokenAmount[](assets.length);
        address[] memory foldTokens = new address[](assets.length);
        int256[] memory foldAmounts = new int256[](assets.length);
        uint256 filled;

        for (uint256 i; i < assets.length; i++) {
            address asset = assets[i];
            (address aToken, , address debtToken) = IAaveDataProvider(
                dataProvider
            ).getReserveTokensAddresses(asset);

            uint256 supply = aToken == address(0)
                ? 0
                : IERC20Extended(aToken).balanceOf(address(protector));
            uint256 debt = debtToken == address(0)
                ? 0
                : IERC20Extended(debtToken).balanceOf(address(protector));
            if (!includeEmpty && supply == 0 && debt == 0) continue;

            supplied[filled] = bridge.toTokenAmount(protector, asset, supply);
            borrowed[filled] = bridge.toTokenAmount(protector, asset, debt);
            foldTokens[filled] = asset;
            // Exactly what AaveLibrary folds into the basket index: supply minus
            // debt on the SAME index. Keeping them apart here while the library
            // nets them would manufacture a mismatch out of shape, not data.
            foldAmounts[filled] = int256(supply) - int256(debt);
            filled++;
        }

        assembly ("memory-safe") {
            mstore(supplied, filled)
            mstore(borrowed, filled)
            mstore(foldTokens, filled)
            mstore(foldAmounts, filled)
        }

        ProtocolPosition[] memory positions = new ProtocolPosition[](
            filled == 0 ? 0 : 1
        );
        if (filled > 0) {
            ProtocolPosition memory position;
            position.kind = KIND;
            position.slot = location.slotStart;
            position.readerData = bridge.slotData(
                protector,
                location,
                location.slotStart
            );
            position.supplied = supplied;
            position.borrowed = borrowed;
            // Empty on purpose. Aave accrues interest into the aToken balance
            // itself, so there is no separate unclaimed amount; anything here
            // would be a second copy of interest already counted in `supplied`.
            position.accrued = new TokenAmount[](0);
            // Aave v3 incentives are claimed through the RewardsController, which
            // this reader does not wire up. An empty array is a fact, not a stub.
            position.rewards = new RewardAmount[](0);
            position.health = _health(pool, address(protector));
            position.extra = abi.encode(pool, dataProvider, includeEmpty);
            positions[0] = position;
        }
        result.positions = positions;

        // foldToIndexes keeps the reader's whole accounted set — basket and
        // activated aux — so aux supply and aux debt are compared like any other.
        IndexedBalance[] memory folded = bridge.foldToIndexes(
            protector,
            foldTokens,
            foldAmounts
        );
        uint8[] memory slots = new uint8[](1);
        slots[0] = location.slotStart;
        (result.matchesReader, result.readerMismatch) = bridge
            .compareWithReader(protector, location, slots, folded);
    }

    /// @dev A strategy that never borrowed has no health factor — Aave returns
    ///      type(uint256).max for it. Reporting that as a number would put
    ///      "infinity" on the screen, so it is flagged absent instead.
    function _health(
        address pool,
        address user
    ) private view returns (HealthInfo memory health) {
        try IAaveDataProvider(pool).getUserAccountData(user) returns (
            uint256,
            uint256 totalDebtBase,
            uint256,
            uint256 currentLiquidationThreshold,
            uint256 ltv,
            uint256 healthFactor
        ) {
            if (totalDebtBase == 0) return health;
            health.present = true;
            health.healthFactor = healthFactor;
            health.ltv = ltv;
            health.liquidationThreshold = currentLiquidationThreshold;
        } catch {
            // Leave present == false: an unreadable health factor must not be
            // mistaken for a healthy one.
        }
    }
}
