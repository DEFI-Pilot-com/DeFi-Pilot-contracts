// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

/// @notice The bridge's permanent address, and the list of bridges callers may name.
/// @dev This contract is the whole point. Modules and the calculator hold this
///      address in an immutable, so a change in the Protector's or a reader's ABI
///      costs one deployment of a new implementation and one setter call. Without
///      it all fifteen contracts would have to be rebuilt and re-registered —
///      exactly the work being avoided.
///
///      Two things live here, and only two.
///
///      The default implementation: what every ordinary call gets. A caller that
///      names no bridge is served by it, which is the whole traffic of the
///      frontend. Changing it changes what everyone sees, so it is the one
///      genuinely powerful lever in the viewer family.
///
///      The register of bridges callers may name. One viewer has to serve several
///      generations of Protector at once, and which generation a strategy runs is
///      not something the contracts can work out: ProtectorV2 publishes no version,
///      and its code hash cannot stand in for one — immutables are baked into the
///      runtime code, so every strategy has its own hash within a single release.
///      So the choice belongs to the caller, who does know: it passes the address
///      of the bridge built for that generation. But only an address registered
///      here — otherwise a frontend could point the modules at any contract at
///      all. That would harm nobody else (the call is a staticcall inside the
///      caller's own eth_call, and nothing is written anywhere), yet the numbers
///      on that screen would be whatever that contract chose to return. The
///      register keeps the set of possible answers to the ones we deployed.
///
///      Forwarding is raw rather than per method, unlike maintenanceReaderDev, which
///      lists the IProtocolReaderV2 methods by name. The difference is deliberate:
///      the reader wrapper is called by the Protector through a fixed interface
///      and therefore needs typed methods, whereas the bridge is called by our own
///      modules and its API will grow. Per-method forwarding would mean
///      redeploying the router for every new method — that is, changing the very
///      address that has to be permanent.
///
///      The call goes out as a STATICCALL: the bridge is declared view, there is
///      no reason to call it any other way, and a static context guarantees that
///      the "reading" viewer writes nothing even if non-view code ever slips into
///      an implementation.
contract ProtectorBridgeRouter {
    /// @notice Who may change implementations. Immutable, as in the viewer.
    /// @dev Losing the key means deploying a new router and redeploying the
    ///      modules. A deliberate trade: an owner setter is one more door in a
    ///      contract that stands in the path of every snapshot read.
    address public immutable MAINTAINER;

    /// @notice The implementation every call gets unless the caller names another.
    /// @dev Deploy scripts and the test suite read this getter.
    address public bridge_implementation;

    /// @notice Implementations the maintainer allows callers to name.
    /// @dev A caller may pass its own bridge to read an older generation of
    ///      Protector, but only one that was registered here. Without this a
    ///      frontend could point the modules at any contract at all — harmless
    ///      for everyone else, since the call is a staticcall in the caller's own
    ///      eth_call, but the numbers on that screen would be whatever that
    ///      contract felt like returning. Registration keeps the set of possible
    ///      answers to the ones we deployed.
    mapping(address => bool) public isBridgeRegistered;

    event BridgeImplementationChanged(
        address indexed previous,
        address indexed current
    );
    event BridgeRegistered(address indexed implementation);
    event BridgeUnregistered(address indexed implementation);

    modifier onlyMaintainer() {
        require(msg.sender == MAINTAINER, "Unauthorized");
        _;
    }

    constructor(address maintainer, address implementation) {
        require(maintainer != address(0), "Invalid maintainer");
        _requireContract(implementation);
        MAINTAINER = maintainer;
        bridge_implementation = implementation;
        isBridgeRegistered[implementation] = true;
    }

    /// @dev A zero address is rejected on purpose: a router with an empty
    ///      implementation reverts without data, and every module in the registry
    ///      would answer with a faceless "module reverted", leaving the cause to
    ///      be hunted down by hand. An address with no code does the same thing
    ///      one step later — every call returns empty data, which the callers
    ///      decode as a panic.
    function _requireContract(address implementation) private view {
        require(implementation != address(0), "Invalid implementation");
        require(implementation.code.length > 0, "Implementation has no code");
    }

    function changeBridgeImplementation(
        address implementation
    ) external onlyMaintainer {
        _requireContract(implementation);
        emit BridgeImplementationChanged(bridge_implementation, implementation);
        bridge_implementation = implementation;
        // A bridge that becomes the default registers itself: a separate step
        // here would allow the confusing state of "there is a default, but it
        // cannot be named".
        if (!isBridgeRegistered[implementation]) {
            isBridgeRegistered[implementation] = true;
            emit BridgeRegistered(implementation);
        }
    }

    /// @notice Allow callers to name this implementation explicitly.
    /// @dev Registering is not activating: the default does not move. This is how
    ///      a bridge for an older generation of Protector is rolled out — deploy,
    ///      register, and the web2 side passes its address for the strategies that
    ///      need it.
    function registerBridge(address implementation) external onlyMaintainer {
        _requireContract(implementation);
        if (isBridgeRegistered[implementation]) return;
        isBridgeRegistered[implementation] = true;
        emit BridgeRegistered(implementation);
    }

    /// @notice Take the permission back.
    /// @dev The active default cannot be revoked: that would leave the viewer in a
    ///      state where ordinary calls with a zero go to a bridge the contract
    ///      itself considers inadmissible.
    function unregisterBridge(address implementation) external onlyMaintainer {
        require(
            implementation != bridge_implementation,
            "Cannot unregister the default"
        );
        if (!isBridgeRegistered[implementation]) return;
        isBridgeRegistered[implementation] = false;
        emit BridgeUnregistered(implementation);
    }

    fallback() external {
        address implementation = bridge_implementation;

        assembly ("memory-safe") {
            // The scratch space (0x00..0x3f) and the slot at 0x40 will not do:
            // both calldata and the answer are longer. Memory is taken from the
            // current top, where nobody else is using it, and after the
            // return/revert it is not needed at all.
            let buffer := mload(0x40)
            calldatacopy(buffer, 0, calldatasize())
            let ok := staticcall(
                gas(),
                implementation,
                buffer,
                calldatasize(),
                0,
                0
            )
            returndatacopy(buffer, 0, returndatasize())
            switch ok
            case 0 {
                revert(buffer, returndatasize())
            }
            default {
                return(buffer, returndatasize())
            }
        }
    }
}
