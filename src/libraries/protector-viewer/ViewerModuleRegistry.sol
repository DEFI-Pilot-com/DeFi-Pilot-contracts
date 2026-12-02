// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IProtocolViewModule, ProtocolModuleResult, ViewSnapshot} from "./IProtocolViewModule.sol";

/// @notice Registry of per-protocol view modules and the snapshot assembler.
/// @dev Split out of the Viewer so the Viewer stays a pure entry point. The
///      registry is global per chain: modules describe protocols, not
///      Protectors, and every Protector is passed in as a parameter.
abstract contract ViewerModuleRegistry {
    /// @dev key is a readable bytes32 — bytes32("uniswap-v3"), not a hash, so it
    ///      is legible in an explorer. Not an enum: adding a protocol would then
    ///      require redeploying the viewer, i.e. changing the address the
    ///      frontend points at — exactly what modules exist to avoid. Not a
    ///      reader index either: that differs per Protector, the registry is one.
    mapping(bytes32 => address) private MODULES;
    bytes32[] private MODULE_KEYS;

    event ModuleSet(bytes32 indexed key, address module);

    error ModuleKeyMismatch(bytes32 expected, bytes32 declared);

    function _onlyModuleAdmin() internal view virtual;

    /// @notice Registers, replaces or removes a module. `address(0)` removes.
    /// @dev Registration and replacement are one operation on purpose: two doors
    ///      into the same room always drift apart in behaviour.
    ///
    ///      The candidate must declare the very key it is being filed under.
    ///      This catches the likeliest operator error — a Curve module installed
    ///      under the Uniswap key, then a day spent staring at odd positions.
    ///      One call at registration, zero at read time.
    function setModule(bytes32 key, address module) public {
        _onlyModuleAdmin();
        require(key != bytes32(0), "Empty key");

        if (module != address(0)) {
            bytes32 declared = IProtocolViewModule(module).moduleKey();
            if (declared != key) revert ModuleKeyMismatch(key, declared);
            if (MODULES[key] == address(0)) MODULE_KEYS.push(key);
        } else if (MODULES[key] != address(0)) {
            uint256 len = MODULE_KEYS.length;
            for (uint256 i; i < len; i++) {
                if (MODULE_KEYS[i] == key) {
                    MODULE_KEYS[i] = MODULE_KEYS[len - 1];
                    MODULE_KEYS.pop();
                    break;
                }
            }
        }

        MODULES[key] = module;
        emit ModuleSet(key, module);
    }

    function setModules(
        bytes32[] calldata keys,
        address[] calldata modules
    ) external {
        require(keys.length == modules.length, "Length mismatch");
        for (uint256 i; i < keys.length; i++) setModule(keys[i], modules[i]);
    }

    /// @notice Everything currently installed, with names and versions.
    function getModules()
        public
        view
        returns (
            bytes32[] memory keys,
            address[] memory addresses,
            string[] memory names,
            string[] memory versions
        )
    {
        uint256 len = MODULE_KEYS.length;
        keys = MODULE_KEYS;
        addresses = new address[](len);
        names = new string[](len);
        versions = new string[](len);
        for (uint256 i; i < len; i++) {
            address module = MODULES[keys[i]];
            addresses[i] = module;
            try IProtocolViewModule(module).moduleInfo() returns (
                string memory name,
                string memory version
            ) {
                names[i] = name;
                versions[i] = version;
            } catch {
                names[i] = "";
                versions[i] = "";
            }
        }
    }

    function getModule(bytes32 key) external view returns (address) {
        return MODULES[key];
    }

    /// @notice Full state of a strategy at this block, across every module.
    /// @dev Every module call is wrapped: one broken module must not blank the
    ///      whole screen. It comes back as a row with ok == false while the rest
    ///      of the protocols still render — the same call we made for stale feeds.
    ///
    ///      No per-module gas cap: these are view calls and the caller sets the
    ///      eth_call budget. A runaway module can still exhaust that budget and
    ///      take the whole snapshot with it — the cure there is to unregister it.
    function _buildSnapshot(
        address protector,
        bool includeEmpty,
        address bridge
    ) internal view returns (ViewSnapshot memory snapshot) {
        uint256 len = MODULE_KEYS.length;
        ProtocolModuleResult[] memory results = new ProtocolModuleResult[](len);

        for (uint256 i; i < len; i++) {
            results[i] = _describeOne(
                protector,
                MODULE_KEYS[i],
                includeEmpty,
                bridge
            );
        }

        snapshot = ViewSnapshot({
            protector: protector,
            blockNumber: block.number,
            blockTimestamp: block.timestamp,
            chainId: block.chainid,
            modules: results
        });
    }

    /// @notice One protocol instead of the whole snapshot.
    /// @dev An unregistered key comes back as a row with ok == false rather than
    ///      a revert. A UI walking a fixed list of protocols would otherwise need
    ///      try/catch around every call, and the batch path already answers in
    ///      this shape — one shape for both is one less branch on the frontend.
    function _describeProtocol(
        address protector,
        bytes32 key,
        bool includeEmpty,
        address bridge
    ) internal view returns (ProtocolModuleResult memory) {
        return _describeOne(protector, key, includeEmpty, bridge);
    }

    function _describeOne(
        address protector,
        bytes32 key,
        bool includeEmpty,
        address bridge
    ) private view returns (ProtocolModuleResult memory) {
        address module = MODULES[key];
        if (module == address(0))
            return _failed(key, address(0), "module not registered");

        try
            IProtocolViewModule(module).describe(
                protector,
                includeEmpty,
                bridge
            )
        returns (ProtocolModuleResult memory result) {
            return result;
        } catch Error(string memory reason) {
            return _failed(key, module, reason);
        } catch {
            return _failed(key, module, "module reverted");
        }
    }

    function _failed(
        bytes32 key,
        address module,
        string memory reason
    ) private pure returns (ProtocolModuleResult memory result) {
        result.protocolKey = key;
        result.module = module;
        result.ok = false;
        result.error = reason;
    }
}
