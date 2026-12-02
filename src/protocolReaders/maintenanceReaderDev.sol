// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {ProtectorV2, ActionType} from "../ProtectorV2.sol";
/// @notice Development maintenance reader: a wrapper registered in the Protector that either forwards every call to
///         a reader implementation set by the maintainer, or, without one, answers action checks from
///         maintainer-controlled tables. Used in development so that the reader libraries under test can always be
///         replaced with a newer version when a bug is found in them or a new version is released.
/// @dev Without an implementation, balances, checkReaderData and getLibraryInfo revert, and table entries are
///      returned without any commitment check. The implementation's code runs in this wrapper's context through a
///      static self-call and a delegatecall, so both address(this) and msg.sender seen by the implementation are this
///      wrapper, which is the address the Protector stores reader_data under. The same reader works registered
///      directly or behind this wrapper. The implementation must not declare storage variables: its code would read
///      this wrapper's storage.
contract maintenanceReaderDev is IProtocolReaderV2 {
    /// @notice Reader every call is forwarded to; zero means action checks come from the tables.
    IProtocolReaderV2 public reader_implementation;
    /// @notice Whether the maintainer may set the reader implementation.
    bool public immutable ALLOW_READER_IMPLEMENTATION;
    /// @notice Address allowed to set the implementation and edit the tables.
    address public immutable MAINTAINER;
    /// @notice Permission table keyed by contract index and selector: abi.encode(ActionType, callee, receiver).
    mapping(uint8 => mapping(bytes4 => bytes)) public data_by_selector;
    /// @notice Permission table keyed by contract index and exact calldata: abi.encode(ActionType, callee, receiver).
    mapping(uint8 => mapping(bytes => bytes)) public data_by_calldata;

    /// @notice Restricts the call to the maintainer.
    modifier onlyMaintainer() {
        require(msg.sender == MAINTAINER, "Unauthorized");
        _;
    }

    /// @notice Ensures the maintainer is neither the pilot nor the platform of the Protector; applies to forwarded
    ///         action checks too.
    /// @param protector Protector whose current pilot and platform are compared with the maintainer.
    modifier maintainerIsNotPilotOrPlatform(ProtectorV2 protector) {
        require(MAINTAINER != protector.pilot() && MAINTAINER != protector.platform(), "Maintainer is pilot or platform");
        _;
    }

    /// @notice Deploys the reader bound to the given maintainer.
    /// @param maintainer Address allowed to set the implementation and edit the tables.
    /// @param allow_reader_implementation Whether changeReaderImplementation is allowed.
    constructor(address maintainer, bool allow_reader_implementation) {
        MAINTAINER = maintainer;
        ALLOW_READER_IMPLEMENTATION = allow_reader_implementation;
    }

    /// @notice Sets the reader every call is forwarded to; zero switches action checks back to the tables.
    /// @param new_implementation New reader implementation.
    function changeReaderImplementation(IProtocolReaderV2 new_implementation) external onlyMaintainer {
        require(ALLOW_READER_IMPLEMENTATION, "Not allowed");
        reader_implementation = new_implementation;
    }

    /// @notice Batch-updates rules in data_by_selector.
    /// @dev Array lengths are not checked: an array shorter than contract_indexes makes the call revert, extra
    ///      elements beyond contract_indexes.length are ignored.
    /// @param contract_indexes Contract indexes under which the rules are stored.
    /// @param selectors 4-byte selectors of the target functions.
    /// @param action_types ActionType returned to the protector for each pair.
    /// @param callees Addresses to which the protector will dispatch the call.
    /// @param receivers Addresses for which the protector will set up approvals before the call.
    function changeDataBySelector(
        uint8[] calldata contract_indexes,
        bytes4[] calldata selectors,
        ActionType[] calldata action_types,
        address[] calldata callees,
        address[] calldata receivers
    ) external onlyMaintainer {
        for (uint i = 0; i < contract_indexes.length; i++)
            data_by_selector[contract_indexes[i]][selectors[i]] = abi.encode(action_types[i], callees[i], receivers[i]);
    }

    /// @notice Updates a rule in data_by_calldata for one exact calldata payload.
    /// @param contract_index Contract index under which the rule is stored.
    /// @param data Exact action calldata, selector included.
    /// @param action_type ActionType returned to the protector for this calldata.
    /// @param callee Address to which the protector will dispatch the call.
    /// @param receiver Address for which the protector will set up approvals before the call.
    function changeDataByCalldata(
        uint8 contract_index, bytes calldata data, ActionType action_type, address callee, address receiver
    ) external onlyMaintainer {
        data_by_calldata[contract_index][data] = abi.encode(action_type, callee, receiver);
    }

    /// @notice Runs the implementation's code in this wrapper's context.
    /// @dev Reachable only through the static self-call in _forward, so the delegated code cannot write storage.
    /// @param data Calldata forwarded to the implementation.
    /// @return Return data of the implementation.
    function delegateToImplementation(bytes calldata data) external returns (bytes memory) {
        require(msg.sender == address(this), "Only self");
        (bool success, bytes memory result) = address(reader_implementation).delegatecall(data);
        if (!success) assembly { revert(add(result, 32), mload(result)) }
        return result;
    }

    /// @notice Calls delegateToImplementation through a static self-call and bubbles up its revert.
    /// @param data Calldata forwarded to the implementation.
    /// @return Return data of the implementation.
    function _forward(bytes calldata data) private view returns (bytes memory) {
        (bool success, bytes memory result) =
            address(this).staticcall(abi.encodeCall(this.delegateToImplementation, (data)));
        if (!success) assembly { revert(add(result, 32), mload(result)) }
        return abi.decode(result, (bytes));
    }

    /// @notice Forwards the balance read to the implementation; reverts without one.
    /// @return Tokens reported by the implementation.
    /// @return Amounts reported by the implementation.
    /// @return Debt flags reported by the implementation.
    function getTokenBalances(ProtectorV2, bytes32) external view
        returns (IERC20Extended[] memory, uint256[] memory, bool[] memory)
    {
        require(address(reader_implementation) != address(0), "Not implemented");
        return abi.decode(_forward(msg.data), (IERC20Extended[], uint256[], bool[]));
    }

    /// @notice Forwards the selector check to the implementation, or answers from data_by_selector without one.
    /// @dev Without an implementation a missing entry makes the decode revert instead of returning NOT_ALLOWED.
    /// @param protector Protector executing the action.
    /// @param contract_index Contract index of the action.
    /// @param selector First 4 bytes of the action calldata.
    /// @return Action type from the implementation or the table.
    /// @return Callee from the implementation or the table.
    /// @return Approval receiver from the implementation or the table.
    function getActionTypeBySelector(ProtectorV2 protector, uint8 contract_index, bytes4 selector)
        external maintainerIsNotPilotOrPlatform(protector) view returns (ActionType, address, address)
    {
        if (address(reader_implementation) != address(0)) {
            return abi.decode(_forward(msg.data), (ActionType, address, address));
        } else {
            return abi.decode(data_by_selector[contract_index][selector], (ActionType, address, address));
        }
    }

    /// @notice Forwards the calldata check to the implementation, or answers from data_by_calldata without one.
    /// @dev Without an implementation a missing entry makes the decode revert instead of returning NOT_ALLOWED.
    /// @param protector Protector executing the action.
    /// @param contract_index Contract index of the action.
    /// @param data Full action calldata, selector included.
    /// @return Action type from the implementation or the table.
    /// @return Callee from the implementation or the table.
    /// @return Approval receiver from the implementation or the table.
    function getActionTypeByCalldata(ProtectorV2 protector, uint8 contract_index, bytes calldata data)
        external maintainerIsNotPilotOrPlatform(protector) view returns (ActionType, address, address)
    {
        if (address(reader_implementation) != address(0)) {
            return abi.decode(_forward(msg.data), (ActionType, address, address));
        } else {
            return abi.decode(data_by_calldata[contract_index][data], (ActionType, address, address));
        }
    }
    
    /// @notice Forwards the reader_data check to the implementation; reverts without one.
    /// @return Result of the implementation.
    function checkReaderData(ProtectorV2, uint8, bytes calldata) external view returns (bool) {
        require(address(reader_implementation) != address(0), "Not implemented");
        return abi.decode(_forward(msg.data), (bool));
    }

    /// @notice Forwards the library info request to the implementation; reverts without one.
    /// @return Result of the implementation.
    function getLibraryInfo() external view returns (string[] memory) {
        require(address(reader_implementation) != address(0), "Not implemented");
        return abi.decode(_forward(msg.data), (string[]));
    }
}
