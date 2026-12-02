// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {ProtectorV2, ActionType} from "../ProtectorV2.sol";

/// @notice Production maintenance reader: allowed operations are stored in maintainer-controlled
///         mappings. Acts as an "emergency" reader for interventions (for example, when the legit
///         reader's protocol signatures are outdated or a one-off call is required).
/// @dev Security model:
///      1) The maintainer must be separate from pilot and platform
///         (see modifier `maintainerIsNotPilotOrPlatform`).
///      2) `checkReaderData` accepts only a 32-byte hash of a table entry, written through the protector
///         in a signed (emergency) batch; a final entry is returned only if its hash matches that commitment.
///         The commitment stays valid while the slot is active.
///      3) `getTokenBalances` is a canary: it reverts every balance read of the Protector while any slot of this
///         reader is active.
///      Net effect: any action through this reader is only possible in emergency mode
///      (with a confirmer signature), which skips the protector's pre/post snapshots.
///      The reader reads the commitment from reader_data under its own address, so it must be registered in the
///      Protector directly, not behind a wrapper.
contract maintenanceReaderProd is IProtocolReaderV2 {
    /// @notice Maintainer address — the only one allowed to edit the permission tables below.
    /// @dev Must differ from the protector's pilot/platform (checked on every permission read).
    address public immutable MAINTAINER;

    /// @notice Permission table keyed by the 4-byte call selector.
    /// @dev Keys: contract_index -> bytes4 selector -> abi.encode(ActionType, callee, receiver). contract_index is
    ///      not tied to a protocol: it is the Protector slot the action is sent to, so it must be allowed and active
    ///      there, and that slot's reader_data holds the commitment to the entry.
    mapping(uint8 => mapping(bytes4 => bytes)) public data_by_selector;

    /// @notice Permission table keyed by exact calldata match (for the CALLDATA_VERIFICATION_NEEDED route).
    /// @dev Used when a selector alone is not enough and concrete call arguments must be distinguished.
    mapping(uint8 => mapping(bytes => bytes)) public data_by_calldata;

    /// @notice Restricts the call to the maintainer (protects the permission tables from being overwritten).
    modifier onlyMaintainer() {
        require(msg.sender == MAINTAINER, "Unauthorized");
        _;
    }

    /// @notice Ensures the maintainer is not the same as the protector's pilot/platform.
    /// @dev Without this invariant a single compromised party could both write arbitrary
    ///      permissions and sign a call through performMultipleActions.
    /// @param protector Protector whose current pilot and platform are compared with the maintainer.
    modifier maintainerIsNotPilotOrPlatform(ProtectorV2 protector) {
        require(
            MAINTAINER != protector.pilot() && MAINTAINER != protector.platform(), "Maintainer is pilot or platform"
        );
        _;
    }

    /// @notice Deploys the reader bound to the given maintainer address.
    /// @param maintainer Address allowed to edit the permission tables (must be non-zero).
    constructor(address maintainer) {
        require(maintainer != address(0), "Zero maintainer");
        MAINTAINER = maintainer;
    }

    /// @notice Batch-updates rules in `data_by_selector`.
    /// @dev All arrays must have the same length. Each entry describes one (contract_index, selector):
    ///      which ActionType to return to the protector, which address to call (callee),
    ///      and which address to grant ERC20 approvals to (receiver).
    /// @param contract_indexes Protector slots under which the rules are stored.
    /// @param selectors 4-byte selectors of the target functions.
    /// @param action_types ActionType returned to the protector for the pair (contract_index, selector).
    /// @param callees Addresses to which the protector will dispatch the call.
    /// @param receivers Addresses for which the protector will set up approvals before the call.
    function changeDataBySelector(
        uint8[] calldata contract_indexes,
        bytes4[] calldata selectors,
        ActionType[] calldata action_types,
        address[] calldata callees,
        address[] calldata receivers
    ) external onlyMaintainer {
        require(
            contract_indexes.length == selectors.length && selectors.length == action_types.length
                && action_types.length == callees.length && callees.length == receivers.length,
            "Length mismatch"
        );
        for (uint256 i = 0; i < contract_indexes.length; i++) {
            data_by_selector[contract_indexes[i]][selectors[i]] = abi.encode(action_types[i], callees[i], receivers[i]);
        }
    }

    /// @notice Updates a rule in `data_by_calldata` for one exact calldata payload.
    /// @dev Used when the selector is not specific enough and a byte-level argument check is required. The protector
    ///      reaches this table only if the selector entry returns CALLDATA_VERIFICATION_NEEDED, so that entry must be
    ///      written first.
    /// @param contract_index Protector slot under which the rule is stored.
    /// @param data Exact action calldata, selector included, as the protector sees it after relative amount
    ///        substitution (in emergency mode substituted slots are zero).
    /// @param action_type ActionType returned to the protector for this calldata.
    /// @param callee Address to which the protector will dispatch the call.
    /// @param receiver Address for which the protector will set up approvals before the call.
    function changeDataByCalldata(
        uint8 contract_index,
        bytes calldata data,
        ActionType action_type,
        address callee,
        address receiver
    ) external onlyMaintainer {
        data_by_calldata[contract_index][data] = abi.encode(action_type, callee, receiver);
    }

    /// @notice Canary that forces maintenance actions through the emergency path.
    ///         Protects against a compromised pilot+maintainer borrowing/transferring assets via
    ///         maintenance without a confirmer signature: in normal mode the balance snapshot calls
    ///         this and reverts the whole tx. Emergency mode skips snapshots, so legitimate
    ///         maintenance still works — but only with the confirmer's signature.
    /// @dev The protector calls it only while a slot of this reader is active, so an idle reader does not block
    ///      balance reads. An active slot blocks every balance read, entries and exits included, until it is
    ///      deactivated.
    /// @return Never returns.
    /// @return Never returns.
    /// @return Never returns.
    function getTokenBalances(ProtectorV2, bytes32) external pure
        returns (IERC20Extended[] memory, uint256[] memory, bool[] memory)
    {
        revert();
    }

    /// @notice Returns ActionType/callee/receiver for the pair (contract_index, selector) — the primary verification route.
    /// @dev Returns NOT_ALLOWED if no rule is set, or if the entry's hash does not match the commitment in
    ///      reader_data, which makes the protector's `_performAction` revert. A CALLDATA_VERIFICATION_NEEDED entry is
    ///      returned without the commitment check: the calldata entry is checked instead.
    /// @param protector Protector executing the action.
    /// @param contract_index Protector slot of the action.
    /// @param selector First 4 bytes of the action calldata.
    /// @return Action type from the rule, or NOT_ALLOWED.
    /// @return Callee from the rule; zero when not allowed.
    /// @return Approval receiver from the rule; zero when not allowed.
    function getActionTypeBySelector(ProtectorV2 protector, uint8 contract_index, bytes4 selector)
        external
        view
        maintainerIsNotPilotOrPlatform(protector)
        returns (ActionType, address, address)
    {
        bytes memory data = data_by_selector[contract_index][selector];
        if (data.length == 0) return (ActionType.NOT_ALLOWED, address(0), address(0));
        (ActionType _type, address _callee, address _receiver) = abi.decode(data, (ActionType, address, address));
        if (_type != ActionType.CALLDATA_VERIFICATION_NEEDED && !_matchesCommitment(protector, contract_index, data)) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }
        return (_type, _callee, _receiver);
    }

    /// @notice Returns ActionType/callee/receiver by exact calldata match.
    /// @dev Called by the protector only when `getActionTypeBySelector` returned CALLDATA_VERIFICATION_NEEDED.
    ///      Returns NOT_ALLOWED if no rule is set or its hash does not match the commitment.
    /// @param protector Protector executing the action.
    /// @param contract_index Protector slot of the action.
    /// @param data Full action calldata, selector included.
    /// @return Action type from the rule, or NOT_ALLOWED.
    /// @return Callee from the rule; zero when not allowed.
    /// @return Approval receiver from the rule; zero when not allowed.
    function getActionTypeByCalldata(ProtectorV2 protector, uint8 contract_index, bytes calldata data)
        external
        view
        maintainerIsNotPilotOrPlatform(protector)
        returns (ActionType, address, address)
    {
        bytes memory action_data = data_by_calldata[contract_index][data];
        if (action_data.length == 0) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (!_matchesCommitment(protector, contract_index, action_data)) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }
        return abi.decode(action_data, (ActionType, address, address));
    }

    /// @notice Accepts only a 32-byte `reader_data` value: keccak256 of the signed table entry.
    /// @dev Any other data makes `_activateContractAndStoreReaderData` revert with E_43, except empty data
    ///      (deactivation, never checked) and the single 0x00 byte (activation without new data, checked only if
    ///      this reader is the Protector's AUX_READER).
    /// @param data reader_data to store.
    /// @return True if data is 32 bytes long.
    function checkReaderData(ProtectorV2, uint8, bytes calldata data) external pure returns (bool) {
        return data.length == 32;
    }

    /// @notice True if the Protector stores keccak256 of the table entry under the slot in this reader's reader_data.
    /// @param protector Protector holding the commitment.
    /// @param contract_index Protector slot of the rule.
    /// @param entry Table entry, abi.encode(ActionType, callee, receiver).
    /// @return True if the commitment matches.
    function _matchesCommitment(ProtectorV2 protector, uint8 contract_index, bytes memory entry)
        internal
        view
        returns (bool)
    {
        bytes memory committed = protector.reader_data(this, contract_index);
        return committed.length == 32 && bytes32(committed) == keccak256(entry);
    }

    /// @notice Utility method used to display the reader in external interfaces.
    /// @return info One line with the reader name.
    function getLibraryInfo() external pure returns (string[] memory info) {
        info = new string[](1);
        info[0] = "maintenanceReaderProd";
    }
}
