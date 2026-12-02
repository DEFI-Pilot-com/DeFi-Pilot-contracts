// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../../../interfaces/IERC20Extended.sol";
import {IFluidLiquidityResolver, UserPosition, VaultEntireData} from "../../../interfaces/fluid/IFluidLiquidityResolver.sol";
import {IFToken} from "../../../interfaces/fluid/IFToken.sol";
import {IFluidDexOracle} from "../../../interfaces/fluid/IFluidDexOracle.sol";
import {IDexSmartDebtPegOracle} from "../../../interfaces/fluid/IDexSmartDebtPegOracle.sol";
import {IDexSmartColPegOracleL2} from "../../../interfaces/fluid/IDexSmartColPegOracleL2.sol";
import {IProtocolViewModule, ProtocolModuleResult, ProtocolPosition, TokenAmount, RewardAmount, IndexedBalance, HealthInfo} from "../IProtocolViewModule.sol";
import {ViewModuleLib} from "../ViewModuleLib.sol";
import {IProtectorBridge, IBridgeRegistry} from "../ProtectorBridge.sol";
import {IFluidReader} from "../IProtocolReaderViews.sol";

/// @notice Fluid lending (fTokens) and vault positions, T1 through T4.
/// @dev Smart vaults do not split a position across token0 and token1. The
///      reader picks ONE settlement side from the vault's dex oracle
///      (`quote_in_token0`) and converts shares through the operate rates. This
///      module repeats that arithmetic exactly, constants included — a different
///      scale would shift every smart-vault position while still looking
///      plausible.
///
///      A T4 vault whose collateral and debt sit in DIFFERENT dex pools is
///      handled too, and separately: there the debt settles through the vault's
///      own oracle while the collateral settles through a SECOND one, reached by
///      getDexColDebtOracleData. Using one oracle for both sides would place the
///      collateral on the wrong settlement token — and the number would still
///      look reasonable, which is the dangerous part.
contract FluidViewModule is IProtocolViewModule {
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

    bytes32 private constant KEY = bytes32("fluid");
    bytes32 private constant KIND_FTOKEN = bytes32("fluid-ftoken");
    bytes32 private constant KIND_VAULT = bytes32("fluid-vault");

    string private constant FTOKEN_LIBRARY = "FluidFTokenLibrary";
    string private constant VAULT_T1_LIBRARY = "FluidVaultT1Library";
    string private constant VAULT_T2_LIBRARY = "FluidVaultT2Library";
    string private constant VAULT_T3_LIBRARY = "FluidVaultT3Library";
    string private constant VAULT_T4_LIBRARY = "FluidVaultT4Library";

    /// @dev The reader's own scales. Copied, not chosen.
    uint256 private constant OPERATE_RATE_SCALE = 1e27;
    uint256 private constant SHARES_SCALE = 1e18;

    function moduleKey() external pure returns (bytes32) {
        return KEY;
    }

    function moduleInfo()
        external
        pure
        returns (string memory name, string memory version)
    {
        return ("FluidViewModule", "1.0.0");
    }

    /// @notice Whether there are still active slots in the disabled T2-T4 tiers.
    /// @dev The reader returns zero for them, so they do not go into the fold; but if a slot
    ///      is active, this has to be stated explicitly — otherwise the position would vanish
    ///      from the snapshot without a trace. An error with `ok == true` exists exactly for
    ///      this: the answer is complete, but with a caveat.
    function _legacyTierActive(
        address protector,
        IProtectorBridge bridge
    ) private view returns (bool) {
        string[3] memory legacy = [
            VAULT_T2_LIBRARY,
            VAULT_T3_LIBRARY,
            VAULT_T4_LIBRARY
        ];
        for (uint256 i; i < 3; i++) {
            IProtectorBridge.LibraryLocation memory location = bridge
                .locateLibrary(protector, legacy[i]);
            if (!location.found) continue;
            if (bridge.activeSlots(protector, location).length != 0)
                return true;
        }
        return false;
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

        IProtectorBridge.LibraryLocation memory fToken = bridge.locateLibrary(
            protector,
            FTOKEN_LIBRARY
        );
        // Walk ONLY over T1. The reader has tiers T2-T4 disabled entirely: their
        // imports, `addTokenBalances`, `isVaultAllowed` and calldata parsing are
        // commented out, so for slots 140-163 the reader returns zero even
        // for a position opened before the disabling. The module, however, found them by
        // substring — `locateLibrary` matches the string «140-147 FluidVaultT2Library
        // (disabled)» — and folded the legacy position, which made the reconciliation false on
        // any strategy where such a slot is still active.
        //
        // Silently losing the position is not acceptable either, so active legacy slots are not
        // folded but are flagged in `error`: the snapshot stays reconciling, and
        // a human sees that something sits on Fluid that the viewer does not value.
        IProtectorBridge.LibraryLocation[4] memory tiers;
        tiers[0] = bridge.locateLibrary(protector, VAULT_T1_LIBRARY);
        bool anyVault = tiers[0].found;
        uint256 vaultSlotCount = anyVault
            ? bridge.activeSlots(protector, tiers[0]).length
            : 0;
        IProtectorBridge.LibraryLocation memory vault = tiers[0];
        if (_legacyTierActive(protector, bridge))
            result
                .error = "legacy Fluid T2-T4 slot is active and NOT valued: the reader has those tiers disabled";

        result.readerFound = fToken.found || anyVault;
        result.readerIndex = fToken.found
            ? fToken.readerIndex
            : vault.readerIndex;
        if (!result.readerFound) {
            result.matchesReader = true;
            return result;
        }

        uint8[] memory fSlots = fToken.found
            ? bridge.activeSlots(protector, fToken)
            : new uint8[](0);
        uint8[] memory vSlots = new uint8[](vaultSlotCount);

        ProtocolPosition[] memory positions = new ProtocolPosition[](
            fSlots.length + vaultSlotCount
        );
        address[] memory foldTokens = new address[](
            fSlots.length + vSlots.length * 2
        );
        int256[] memory foldAmounts = new int256[](
            fSlots.length + vSlots.length * 2
        );
        uint256 filled;
        uint256 folded;

        for (uint256 i; i < fSlots.length; i++) {
            bytes memory raw = bridge.slotData(protector, fToken, fSlots[i]);
            if (raw.length != 32) continue;
            address token = abi.decode(raw, (address));
            if (token == address(0)) continue;

            (
                ProtocolPosition memory position,
                address asset,
                uint256 assets
            ) = _describeFToken(protector, fSlots[i], raw, token, bridge);
            positions[filled++] = position;
            if (assets > 0) {
                foldTokens[folded] = asset;
                foldAmounts[folded++] = int256(assets);
            }
        }

        address resolver;
        if (anyVault) {
            bool answered;
            (resolver, answered) = bridge.readerAddressAt(
                vault,
                IFluidReader.FLUID_VAULT_RESOLVER.selector
            );
            // The fToken side needs no resolver — it is not dropped.
            if (!answered)
                result.error = "reader does not expose FLUID_VAULT_RESOLVER";
        }

        uint256 vFilled;
        if (tiers[0].found) {
            uint8[] memory tierSlots = bridge.activeSlots(protector, tiers[0]);
            for (uint256 k; k < tierSlots.length; k++) {
                vSlots[vFilled++] = tierSlots[k];
            }
        }

        for (uint256 i; i < vFilled; i++) {
            bytes memory raw = bridge.slotData(protector, vault, vSlots[i]);
            // The vault slot carries a PAIR — vault address and nft id — so it is
            // 64 bytes, not 32. Treating it like the single-word slots of every
            // other protocol would decode the vault address and lose the nft.
            if (raw.length != 64) continue;
            (address vaultAddress, uint256 nftId) = abi.decode(
                raw,
                (address, uint256)
            );
            if (vaultAddress == address(0) || nftId == 0) continue;

            (
                ProtocolPosition memory position,
                address supplyToken,
                uint256 supply,
                address borrowToken,
                uint256 borrow
            ) = _describeVault(
                    protector,
                    resolver,
                    vSlots[i],
                    raw,
                    nftId,
                    bridge
                );
            positions[filled++] = position;

            if (supply > 0) {
                foldTokens[folded] = supplyToken;
                foldAmounts[folded++] = int256(supply);
            }
            if (borrow > 0) {
                foldTokens[folded] = borrowToken;
                // Debt folds in negative — that is how the reader reports it and
                // how the Protector's negative-balance tracking expects it.
                foldAmounts[folded++] = -int256(borrow);
            }
        }

        assembly ("memory-safe") {
            mstore(positions, filled)
            mstore(foldTokens, folded)
            mstore(foldAmounts, folded)
        }
        result.positions = positions;

        // BOTH ranges are checked at once — fTokens and vaults. A mask covering
        // only one of them would make the reader stay silent about the other,
        // and a position from the unasked range would look like a mismatch of
        // exactly its own size. vSlots is already collected across all four
        // tiers, and the tiers sit on one reader, so a single location is
        // enough for them.
        IProtectorBridge.LibraryLocation[]
            memory locations = new IProtectorBridge.LibraryLocation[](2);
        locations[0] = fToken;
        locations[1] = vault;
        uint8[][] memory slotSets = new uint8[][](2);
        slotSets[0] = fSlots;
        slotSets[1] = vSlots;
        (result.matchesReader, result.readerMismatch) = bridge
            .compareWithReaders(
                protector,
                locations,
                slotSets,
                bridge.foldToIndexes(protector, foldTokens, foldAmounts)
            );
    }

    function _describeFToken(
        address protector,
        uint8 slot,
        bytes memory raw,
        address fToken,
        IProtectorBridge bridge
    )
        private
        view
        returns (
            ProtocolPosition memory position,
            address asset,
            uint256 assets
        )
    {
        uint256 shares = IFToken(fToken).balanceOf(address(protector));
        asset = IFToken(fToken).asset();
        assets = shares == 0 ? 0 : IFToken(fToken).convertToAssets(shares);

        position.kind = KIND_FTOKEN;
        position.slot = slot;
        position.readerData = raw;
        position.supplied = new TokenAmount[](assets > 0 ? 1 : 0);
        if (assets > 0)
            position.supplied[0] = bridge.toTokenAmount(
                protector,
                asset,
                assets
            );
        position.borrowed = new TokenAmount[](0);
        // Interest is inside the share price: convertToAssets already returns
        // principal plus yield, so a separate accrued line would double it.
        position.accrued = new TokenAmount[](0);
        position.rewards = new RewardAmount[](0);
        position.health = HealthInfo(false, 0, 0, 0);
        position.extra = abi.encode(fToken, asset, shares, assets);
    }

    /// @notice Converts a vault position into the tokens it settles in.
    /// @dev Mirrors the reader tier by tier. A side with a single token is taken
    ///      at face value; a smart side is a share balance and has to go through
    ///      the dex operate rate, denominated in whichever of the two tokens the
    ///      oracle quotes in.
    function _settle(
        address protector,
        VaultEntireData memory vaultData,
        uint256 supply,
        uint256 borrow,
        IProtectorBridge bridge
    )
        private
        view
        returns (
            address supplyToken,
            uint256 supplyAmount,
            address borrowToken,
            uint256 borrowAmount
        )
    {
        address supply0 = vaultData.constantVariables.supplyToken.token0;
        address supply1 = vaultData.constantVariables.supplyToken.token1;
        address borrow0 = vaultData.constantVariables.borrowToken.token0;
        address borrow1 = vaultData.constantVariables.borrowToken.token1;

        bool smartSupply = supply1 != address(0);
        bool smartBorrow = borrow1 != address(0);

        if (!smartSupply && !smartBorrow) {
            return (supply0, supply, borrow0, borrow);
        }

        // Two sides, two pools: each settles through its own oracle.
        if (
            smartSupply &&
            smartBorrow &&
            (supply0 != borrow0 || supply1 != borrow1)
        ) {
            return
                _settleSplitPools(
                    protector,
                    vaultData,
                    supply,
                    borrow,
                    supply0,
                    supply1,
                    borrow0,
                    borrow1,
                    bridge
                );
        }

        IFluidDexOracle oracle = IFluidDexOracle(vaultData.configs.oracle);
        bool quoteInToken0;
        // (dexPool, quoteInToken0, liquidity, resultMultiplier, resultDivisor)
        try oracle.dexOracleData() returns (
            address,
            bool q,
            address,
            uint256,
            uint256
        ) {
            quoteInToken0 = q;
        } catch {
            return (address(0), 0, address(0), 0);
        }

        if (smartSupply) {
            supplyToken = quoteInToken0 ? supply0 : supply1;
            if (supply > 0) {
                uint256 divisor = _divisor(protector, supplyToken, bridge);
                if (divisor != 0) {
                    try oracle.dexSmartColSharesRates() returns (
                        uint256 rate,
                        uint256
                    ) {
                        supplyAmount = (supply * rate) / divisor;
                    } catch {}
                }
            }
        } else {
            supplyToken = supply0;
            supplyAmount = supply;
        }

        if (smartBorrow) {
            borrowToken = quoteInToken0 ? borrow0 : borrow1;
            if (borrow > 0) {
                uint256 divisor = _divisor(protector, borrowToken, bridge);
                if (divisor != 0) {
                    try oracle.dexSmartDebtSharesRates() returns (
                        uint256 rate,
                        uint256
                    ) {
                        // Debt inverts the rate — shares are worth MORE debt as
                        // the rate falls, and using the collateral form here
                        // would understate what is owed.
                        if (rate != 0)
                            borrowAmount =
                                (borrow * OPERATE_RATE_SCALE) /
                                ((rate * SHARES_SCALE) /
                                    (10 **
                                        _decimals(
                                            protector,
                                            borrowToken,
                                            bridge
                                        )));
                    } catch {}
                }
            }
        } else {
            borrowToken = borrow0;
            borrowAmount = borrow;
        }
    }

    /// @notice T4 with collateral and debt in different dex pools.
    /// @dev Debt goes through the vault's oracle, collateral through the one it
    ///      points at via getDexColDebtOracleData. Each side asks ITS OWN oracle
    ///      for quote_in_token0 — the two can disagree, and borrowing the answer
    ///      from the other side is exactly how a position lands on the wrong
    ///      token while still looking plausible.
    function _settleSplitPools(
        address protector,
        VaultEntireData memory vaultData,
        uint256 supply,
        uint256 borrow,
        address supply0,
        address supply1,
        address borrow0,
        address borrow1,
        IProtectorBridge bridge
    )
        private
        view
        returns (
            address supplyToken,
            uint256 supplyAmount,
            address borrowToken,
            uint256 borrowAmount
        )
    {
        IDexSmartDebtPegOracle debtOracle = IDexSmartDebtPegOracle(
            vaultData.configs.oracle
        );

        if (borrow > 0) {
            try debtOracle.dexOracleData() returns (
                address,
                bool quoteInToken0,
                address,
                uint256,
                uint256
            ) {
                borrowToken = quoteInToken0 ? borrow0 : borrow1;
                try debtOracle.dexSmartDebtSharesRates() returns (
                    uint256 rate,
                    uint256
                ) {
                    if (rate != 0)
                        borrowAmount =
                            (borrow * OPERATE_RATE_SCALE) /
                            ((rate * SHARES_SCALE) /
                                (10 **
                                    _decimals(protector, borrowToken, bridge)));
                } catch {}
            } catch {}
        }

        if (supply > 0) {
            try debtOracle.getDexColDebtOracleData() returns (
                address colOracle,
                bool
            ) {
                IDexSmartColPegOracleL2 supplyOracle = IDexSmartColPegOracleL2(
                    colOracle
                );
                try supplyOracle.dexOracleData() returns (
                    address,
                    bool quoteInToken0,
                    address,
                    uint256,
                    uint256
                ) {
                    supplyToken = quoteInToken0 ? supply0 : supply1;
                    try supplyOracle.dexSmartColSharesRates() returns (
                        uint256 rate,
                        uint256
                    ) {
                        uint256 divisor = _divisor(
                            protector,
                            supplyToken,
                            bridge
                        );
                        if (divisor != 0)
                            supplyAmount = (supply * rate) / divisor;
                    } catch {}
                } catch {}
            } catch {}
        }
    }

    function _divisor(
        address protector,
        address token,
        IProtectorBridge bridge
    ) private view returns (uint256) {
        return
            (OPERATE_RATE_SCALE * SHARES_SCALE) /
            (10 ** _decimals(protector, token, bridge));
    }

    function _decimals(
        address protector,
        address token,
        IProtectorBridge bridge
    ) private view returns (uint8) {
        if (ViewModuleLib.isNative(token))
            return bridge.basketFeed(protector, address(0)).tokenDecimals;
        return IERC20Extended(token).decimals();
    }

    function _describeVault(
        address protector,
        address resolver,
        uint8 slot,
        bytes memory raw,
        uint256 nftId,
        IProtectorBridge bridge
    )
        private
        view
        returns (
            ProtocolPosition memory position,
            address supplyToken,
            uint256 supply,
            address borrowToken,
            uint256 borrow
        )
    {
        position.kind = KIND_VAULT;
        position.slot = slot;
        position.readerData = raw;
        position.borrowed = new TokenAmount[](0);
        position.supplied = new TokenAmount[](0);
        position.accrued = new TokenAmount[](0);
        position.rewards = new RewardAmount[](0);
        position.health = HealthInfo(false, 0, 0, 0);

        if (resolver == address(0))
            return (position, address(0), 0, address(0), 0);

        try IFluidLiquidityResolver(resolver).positionByNftId(nftId) returns (
            UserPosition memory userPosition,
            VaultEntireData memory vaultData
        ) {
            supply = userPosition.supply;
            borrow = userPosition.borrow;
            (supplyToken, supply, borrowToken, borrow) = _settle(
                protector,
                vaultData,
                supply,
                borrow,
                bridge
            );

            if (supply > 0) {
                position.supplied = new TokenAmount[](1);
                position.supplied[0] = bridge.toTokenAmount(
                    protector,
                    supplyToken,
                    supply
                );
            }
            if (borrow > 0) {
                position.borrowed = new TokenAmount[](1);
                position.borrowed[0] = bridge.toTokenAmount(
                    protector,
                    borrowToken,
                    borrow
                );
            }

            // The risk thresholds arrive in the SAME resolver answer as the
            // position — no separate call needed. Fluid already stores them in
            // basis points (8800 == 88%), so no conversion is required.
            position.health = ViewModuleLib.healthFrom(
                ViewModuleLib.usdTotal(position.supplied),
                ViewModuleLib.usdTotal(position.borrowed),
                vaultData.configs.collateralFactor,
                vaultData.configs.liquidationThreshold
            );

            position.extra = abi.encode(
                vaultData.vault,
                nftId,
                supplyToken,
                borrowToken,
                supply,
                borrow
            );
        } catch {
            // An unreadable position stays visible with its slot and raw data,
            // but carries no amounts — better an obviously empty row than a
            // confident zero.
            position.extra = abi.encode(address(0), nftId);
        }
    }
}
