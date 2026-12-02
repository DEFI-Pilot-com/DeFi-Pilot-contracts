// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "./interfaces/IERC20Extended.sol";
import {BalanceCalculator, IBalanceCalculator, ExplainedBalanceComponent, TokenPrice} from "./libraries/protector-viewer/BalanceCalculator.sol";
import {ViewerModuleRegistry} from "./libraries/protector-viewer/ViewerModuleRegistry.sol";
import {ViewSnapshot, ProtocolModuleResult} from "./libraries/protector-viewer/IProtocolViewModule.sol";
import {IHasBridge, IBridgeRouterView} from "./libraries/protector-viewer/IViewerBridge.sol";

/// @notice One module inside the configuration snapshot.
struct ModuleConfig {
    bytes32 key;
    address module;
    string name;
    string version;
    /// @dev Which bridge the module looks at. Zero means it did not answer
    ///      BRIDGE() — that is what a pre-bridge edition left in the registry
    ///      looks like.
    address bridge;
}

/// @notice Everything the viewer is made of, in a single answer.
/// @dev It exists for verification by someone else. The same picture can be
///      assembled piecewise — getModules, BRIDGE() on every module, three getters
///      on the router — but then every verifier writes that walk again, their own
///      way, with their own chance of missing a piece. One call and one digest
///      make the comparison cheap enough that it actually gets done.
struct ViewerConfig {
    address viewer;
    address owner;
    address balanceCalculator;
    address calculatorBridge;
    /// @dev The router, if EVERY module and the calculator look at the same one.
    ///      Zero otherwise — and that is not a detail: drifted bridges mean part
    ///      of the protocols is being read through a different Protector.
    address bridge;
    address bridgeImplementation;
    address bridgeMaintainer;
    bool bridgeConsistent;
    bool defaultBridgeRegistered;
    ModuleConfig[] modules;
}

/// @notice Entry point for reading strategy state.
/// @dev Nothing here imports ProtectorV2 — not even for a type. The Protector is
///      an address that travels through to the calculator and the modules, and
///      each of them speaks to it through ProtectorBridge. A rename of an enum or
///      a struct over there cannot break the viewer's build, because the viewer
///      has never seen them.
///
///      Deliberately holds no logic. The viewer knows nothing about
///      TokenConversionLib, about the aux registry, or about which list a
///      token came from — all of that lives in BalanceCalculator. That is what
///      allows the accounting to be swapped via setBalanceCalculator without
///      changing the address the frontend points at.
contract Viewer is ViewerModuleRegistry {
    address private immutable OWNER;
    IBalanceCalculator private BALANCE_CALCULATOR;

    modifier onlyOwner() {
        require(msg.sender == OWNER, "Only owner");
        _;
    }

    /// @dev Registry admin is the same owner. Ownership stays immutable: losing
    ///      the key means deploying a new viewer, which is the agreed trade-off.
    function _onlyModuleAdmin() internal view override {
        require(msg.sender == OWNER, "Only owner");
    }

    /// @dev The calculator is deployed here, protocol modules are not — and the
    ///      asymmetry is intentional. Without a calculator the viewer cannot
    ///      answer anything at all, so a viewer that ships without one is simply
    ///      broken; it still stays replaceable through setBalanceCalculator.
    ///      Modules are additive: each needs chain-specific constructor
    ///      arguments the viewer cannot know, and embedding thirteen of them
    ///      would put their creation code into this bytecode and make swapping
    ///      one of them a redeploy of the address the frontend points at.
    constructor(address _bridge) {
        require(_bridge != address(0), "Zero bridge");
        OWNER = msg.sender;
        BALANCE_CALCULATOR = IBalanceCalculator(
            address(new BalanceCalculator(_bridge))
        );
    }

    function setBalanceCalculator(
        address _balance_calculator
    ) external onlyOwner {
        require(_balance_calculator != address(0), "Invalid address");
        BALANCE_CALCULATOR = IBalanceCalculator(_balance_calculator);
    }

    function getViewerInfo()
        external
        view
        returns (address balanceCalculator, address owner)
    {
        return (address(BALANCE_CALCULATOR), OWNER);
    }

    /// @dev The Protector is cast to its type in exactly two places, both of
    ///      them calls into the balance calculator. Everything else — the module
    ///      registry and the modules themselves — speaks addresses and goes
    ///      through ProtectorBridge. The calculator keeps the type deliberately:
    ///      it has its own upgrade path through setBalanceCalculator, so an ABI
    ///      change there costs one deployment and one setter, exactly what the
    ///      bridge costs, and routing it through the bridge as well would buy
    ///      nothing.

    /// @notice Balance broken down by token across both baskets.
    function getTotalBalanceExplained(
        address _protector
    ) external view returns (ExplainedBalanceComponent[] memory) {
        return getTotalBalanceExplained(_protector, address(0));
    }

    /// @param _bridge Which bridge to read through. Zero means the one baked into
    ///        the calculator — the current generation of Protector.
    function getTotalBalanceExplained(
        address _protector,
        address _bridge
    ) public view returns (ExplainedBalanceComponent[] memory) {
        require(_protector != address(0), "Invalid protector address");
        return BALANCE_CALCULATOR.calculateAllBalances(_protector, _bridge);
    }

    /// @notice Token price in USD (8 decimals), from either basket.
    function getTokenPriceByToken(
        IERC20Extended _token,
        address _protector
    ) external view returns (uint256) {
        return BALANCE_CALCULATOR.getTokenPrice(_protector, _token, address(0));
    }

    function getTokenPriceByToken(
        IERC20Extended _token,
        address _protector,
        address _bridge
    ) external view returns (uint256) {
        return BALANCE_CALCULATOR.getTokenPrice(_protector, _token, _bridge);
    }

    /// @notice Full protocol state at this block, across every registered module.
    /// @dev The one call meant to serve all three consumers at once: the client
    ///      store, the server-side earnings pipeline and the reader cross-check.
    ///      Today each of them derives position state separately, which is not a
    ///      risk of drifting apart but a guarantee of it.
    function getSnapshot(
        address _protector
    ) external view returns (ViewSnapshot memory) {
        return getSnapshot(_protector, false, address(0));
    }

    /// @param _includeEmpty Also list assets the strategy could use but holds
    ///        nothing of. Default is false: a dashboard should not pay for rows
    ///        of zeroes on every refresh.
    function getSnapshot(
        address _protector,
        bool _includeEmpty
    ) public view returns (ViewSnapshot memory) {
        return getSnapshot(_protector, _includeEmpty, address(0));
    }

    /// @param _bridge Which bridge to read the whole strategy through. Zero means
    ///        the one baked into the modules — the current generation. It goes to
    ///        EVERY module at once: a snapshot assembled half by one generation
    ///        and half by another would be worse than no snapshot at all.
    function getSnapshot(
        address _protector,
        bool _includeEmpty,
        address _bridge
    ) public view returns (ViewSnapshot memory) {
        require(_protector != address(0), "Invalid protector address");
        return _buildSnapshot(_protector, _includeEmpty, _bridge);
    }

    /// @notice State of ONE protocol, without walking every module.
    /// @dev Same shape as a row of getSnapshot, so the frontend has one decoder.
    ///      An unknown key answers with ok == false, it does not revert.
    /// @param _protocolKey Readable bytes32, e.g. bytes32("uniswap-v3").
    function getProtocolSnapshot(
        address _protector,
        bytes32 _protocolKey
    ) external view returns (ProtocolModuleResult memory) {
        return getProtocolSnapshot(_protector, _protocolKey, false, address(0));
    }

    function getProtocolSnapshot(
        address _protector,
        bytes32 _protocolKey,
        bool _includeEmpty
    ) public view returns (ProtocolModuleResult memory) {
        return
            getProtocolSnapshot(
                _protector,
                _protocolKey,
                _includeEmpty,
                address(0)
            );
    }

    function getProtocolSnapshot(
        address _protector,
        bytes32 _protocolKey,
        bool _includeEmpty,
        address _bridge
    ) public view returns (ProtocolModuleResult memory) {
        require(_protector != address(0), "Invalid protector address");
        return
            _describeProtocol(_protector, _protocolKey, _includeEmpty, _bridge);
    }

    /// @notice The viewer's full composition: owner, calculator, bridge, modules.
    /// @dev One call instead of fifteen. It checks nothing and affects nothing —
    ///      it only tells about itself, so that anyone can do the checking.
    function getConfig() public view returns (ViewerConfig memory config) {
        config.viewer = address(this);
        config.owner = OWNER;
        config.balanceCalculator = address(BALANCE_CALCULATOR);
        config.calculatorBridge = _bridgeOf(config.balanceCalculator);

        (
            bytes32[] memory keys,
            address[] memory addresses,
            string[] memory names,
            string[] memory versions
        ) = getModules();

        config.modules = new ModuleConfig[](keys.length);
        address common = config.calculatorBridge;
        bool consistent = common != address(0);
        for (uint256 i; i < keys.length; i++) {
            address moduleBridge = _bridgeOf(addresses[i]);
            config.modules[i] = ModuleConfig({
                key: keys[i],
                module: addresses[i],
                name: names[i],
                version: versions[i],
                bridge: moduleBridge
            });
            if (moduleBridge == address(0) || moduleBridge != common) {
                consistent = false;
            }
        }

        config.bridgeConsistent = consistent;
        if (consistent) config.bridge = common;

        // The router is asked even when the bridges have drifted: the
        // calculator's address still leads to the one balances are read through,
        // and knowing it serves the verifier better than an empty field.
        address router = consistent ? common : config.calculatorBridge;
        if (router != address(0)) {
            try IBridgeRouterView(router).bridge_implementation() returns (
                address implementation
            ) {
                config.bridgeImplementation = implementation;
                try
                    IBridgeRouterView(router).isBridgeRegistered(implementation)
                returns (bool registered) {
                    config.defaultBridgeRegistered = registered;
                } catch {}
            } catch {}
            try IBridgeRouterView(router).MAINTAINER() returns (
                address maintainer
            ) {
                config.bridgeMaintainer = maintainer;
            } catch {}
        }
    }

    /// @notice The same composition folded into thirty-two bytes.
    /// @dev Not a defence but a way to make a substitution VISIBLE. An observer
    ///      compares this number with a published expectation and with a second
    ///      node's answer: a single node can lie about it too, independence comes
    ///      from comparing sources, and the digest makes that comparison cheap.
    ///
    ///      It moves on any replacement — module, calculator, bridge
    ///      implementation — and on the version a module reports about itself.
    function configDigest() external view returns (bytes32) {
        return keccak256(abi.encode(getConfig()));
    }

    /// @dev Zero means the contract did not answer — a pre-bridge edition.
    function _bridgeOf(address target) private view returns (address) {
        if (target == address(0)) return address(0);
        try IHasBridge(target).BRIDGE() returns (address bridge) {
            return bridge;
        } catch {
            return address(0);
        }
    }

    /// @notice Prices of every token in both baskets in a single call.
    function getAllTokensPrices(
        address _protector
    ) external view returns (TokenPrice[] memory) {
        return getAllTokensPrices(_protector, address(0));
    }

    function getAllTokensPrices(
        address _protector,
        address _bridge
    ) public view returns (TokenPrice[] memory) {
        require(_protector != address(0), "Invalid protector address");
        return BALANCE_CALCULATOR.collectTokenPrices(_protector, _bridge);
    }
}
