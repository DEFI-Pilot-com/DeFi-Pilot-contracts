// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../../../interfaces/IERC20Extended.sol";
import {IProtocolViewModule, ProtocolModuleResult, ProtocolPosition, TokenAmount, RewardAmount, IndexedBalance, HealthInfo} from "../IProtocolViewModule.sol";
import {ViewModuleLib} from "../ViewModuleLib.sol";
import {IProtectorBridge, IBridgeRegistry} from "../ProtectorBridge.sol";
import {IEVault} from "../../../interfaces/euler/IEVault.sol";

/// @notice Euler earn vaults and lending vaults.
/// @dev Both ranges are walked. The shapes look alike — an ERC4626 balance on
///      each side — but a lending vault carries a second, opposite leg: the debt
///      token's balance is what the strategy OWES in the very same asset.
///
///      Supply and debt therefore land on ONE index with opposite signs, which
///      is how the reader folds them. Reporting the debt under some other token
///      would break the netting and leave a phantom surplus next to a phantom
///      shortfall.
contract EulerViewModule is IProtocolViewModule {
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

    constructor(address bridge) {
        require(bridge != address(0), "Zero bridge");
        BRIDGE = IProtectorBridge(bridge);
    }

    bytes32 private constant KEY = bytes32("euler");
    bytes32 private constant KIND_EARN = bytes32("euler-earn");
    bytes32 private constant KIND_LEND = bytes32("euler-lend");

    string private constant EARN_LIBRARY = "EulerEarnLibrary";
    string private constant LEND_LIBRARY = "EulerLendLibrary";

    function moduleKey() external pure returns (bytes32) {
        return KEY;
    }

    function moduleInfo()
        external
        pure
        returns (string memory name, string memory version)
    {
        return ("EulerViewModule", "1.0.0");
    }

    function describe(
        address protector,
        bool includeEmpty,
        address bridgeAddress
    ) external view returns (ProtocolModuleResult memory result) {
        IProtectorBridge bridge = _bridge(bridgeAddress);
        includeEmpty;
        result.protocolKey = KEY;
        result.module = address(this);
        result.ok = true;

        IProtectorBridge.LibraryLocation memory earn = bridge.locateLibrary(
            protector,
            EARN_LIBRARY
        );
        IProtectorBridge.LibraryLocation memory lend = bridge.locateLibrary(
            protector,
            LEND_LIBRARY
        );

        result.readerFound = earn.found || lend.found;
        result.readerIndex = earn.found ? earn.readerIndex : lend.readerIndex;
        if (!result.readerFound) {
            result.matchesReader = true;
            return result;
        }

        uint8[] memory eSlots = earn.found
            ? bridge.activeSlots(protector, earn)
            : new uint8[](0);
        uint8[] memory lSlots = lend.found
            ? bridge.activeSlots(protector, lend)
            : new uint8[](0);

        ProtocolPosition[] memory positions = new ProtocolPosition[](
            eSlots.length + lSlots.length
        );
        address[] memory foldTokens = new address[](
            eSlots.length + lSlots.length * 2
        );
        int256[] memory foldAmounts = new int256[](
            eSlots.length + lSlots.length * 2
        );
        uint256 filled;
        uint256 folded;

        for (uint256 i; i < eSlots.length; i++) {
            bytes memory raw = bridge.slotData(protector, earn, eSlots[i]);
            if (raw.length != 32) continue;
            address vault = abi.decode(raw, (address));
            if (vault == address(0)) continue;

            (
                ProtocolPosition memory position,
                address asset,
                uint256 assets,

            ) = _describeVault(protector, eSlots[i], raw, vault, false, bridge);
            positions[filled++] = position;
            if (assets > 0) {
                foldTokens[folded] = asset;
                foldAmounts[folded++] = int256(assets);
            }
        }

        for (uint256 i; i < lSlots.length; i++) {
            bytes memory raw = bridge.slotData(protector, lend, lSlots[i]);
            if (raw.length != 32) continue;
            address vault = abi.decode(raw, (address));
            if (vault == address(0)) continue;

            (
                ProtocolPosition memory position,
                address asset,
                uint256 assets,
                uint256 debt
            ) = _describeVault(protector, lSlots[i], raw, vault, true, bridge);
            positions[filled++] = position;

            // Same index, opposite signs — netting is the reader's behaviour and
            // the Protector's negative-balance tracking depends on it.
            if (assets > 0) {
                foldTokens[folded] = asset;
                foldAmounts[folded++] = int256(assets);
            }
            if (debt > 0) {
                foldTokens[folded] = asset;
                foldAmounts[folded++] = -int256(debt);
            }
        }

        assembly ("memory-safe") {
            mstore(positions, filled)
            mstore(foldTokens, folded)
            mstore(foldAmounts, folded)
        }
        result.positions = positions;

        (result.matchesReader, result.readerMismatch) = bridge
            .compareWithReaders(
                protector,
                _locations(earn, lend),
                _slotSets(eSlots, lSlots),
                bridge.foldToIndexes(protector, foldTokens, foldAmounts)
            );
    }

    function _describeVault(
        address protector,
        uint8 slot,
        bytes memory raw,
        address vault,
        bool lending,
        IProtectorBridge bridge
    )
        private
        view
        returns (
            ProtocolPosition memory position,
            address asset,
            uint256 assets,
            uint256 debt
        )
    {
        asset = IEVault(vault).asset();
        uint256 shares = IEVault(vault).balanceOf(address(protector));
        assets = shares == 0 ? 0 : IEVault(vault).convertToAssets(shares);

        address debtToken;
        if (lending) {
            // Only lending vaults have one; asking an earn vault would revert
            // and take the whole position with it.
            try IEVault(vault).dToken() returns (address token) {
                debtToken = token;
            } catch {}
            if (debtToken != address(0)) {
                debt = IERC20Extended(debtToken).balanceOf(address(protector));
            }
        }

        position.kind = lending ? KIND_LEND : KIND_EARN;
        position.slot = slot;
        position.readerData = raw;

        position.supplied = new TokenAmount[](assets > 0 ? 1 : 0);
        if (assets > 0)
            position.supplied[0] = bridge.toTokenAmount(
                protector,
                asset,
                assets
            );

        position.borrowed = new TokenAmount[](debt > 0 ? 1 : 0);
        if (debt > 0)
            position.borrowed[0] = bridge.toTokenAmount(protector, asset, debt);

        // Interest sits inside the share price on the supply side and inside the
        // debt token's own balance on the borrow side. Both already include it,
        // so a separate accrued line would count the same yield twice.
        position.accrued = new TokenAmount[](0);
        position.rewards = new RewardAmount[](0);
        position.health = HealthInfo(false, 0, 0, 0);
        position.extra = abi.encode(
            vault,
            asset,
            debtToken,
            shares,
            assets,
            debt
        );
    }

    /// @dev Both halves of the protocol are checked together: a mask built from
    ///      one of them would make the reader stay silent about the other, and
    ///      that position would show up as a mismatch.
    function _locations(
        IProtectorBridge.LibraryLocation memory a,
        IProtectorBridge.LibraryLocation memory b
    ) private pure returns (IProtectorBridge.LibraryLocation[] memory list) {
        list = new IProtectorBridge.LibraryLocation[](2);
        list[0] = a;
        list[1] = b;
    }

    function _slotSets(
        uint8[] memory a,
        uint8[] memory b
    ) private pure returns (uint8[][] memory sets) {
        sets = new uint8[][](2);
        sets[0] = a;
        sets[1] = b;
    }
}
