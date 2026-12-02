// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {IERC1271} from "@openzeppelin/contracts/interfaces/IERC1271.sol";
import {ProtectorV2, ProtectorStorage, ActionType} from "../../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IAuxRateReader} from "../../../src/interfaces/IAuxRateReader.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {MockToken} from "../../helpers/MockToken.sol";

/// Reader whose answers are set by the test; it is also the default callee, so an action can rewrite the positions
/// it reports. As the aux reader it serves a registry of aux tokens with fixed rates.
contract MockScriptedReader is IProtocolReaderV2, IAuxRateReader {
    IERC20Extended[] internal legTokens;
    mapping(IERC20Extended => uint256) public positions;
    mapping(IERC20Extended => uint256) public debts;

    ActionType public selectorActionType = ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT;
    ActionType public calldataActionType = ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT;
    address public callee;
    address public receiver;
    bool public isReaderDataAccepted = true;

    IERC20Extended[] internal auxTokens;
    uint256[] internal auxRates;

    uint256 public lastValue;
    uint256 public lastAllowance;

    constructor(IERC20Extended[] memory tokens) {
        legTokens = tokens;
        callee = address(this);
        receiver = address(this);
    }

    function setActionTypes(ActionType bySelector, ActionType byCalldata) external {
        selectorActionType = bySelector;
        calldataActionType = byCalldata;
    }

    function setTargets(address newCallee, address newReceiver) external {
        callee = newCallee;
        receiver = newReceiver;
    }

    function setReaderDataAccepted(bool isAccepted) external {
        isReaderDataAccepted = isAccepted;
    }

    function setLeg(IERC20Extended token, uint256 position, uint256 debt) external {
        positions[token] = position;
        debts[token] = debt;
    }

    function addAuxToken(IERC20Extended token, uint256 rate) external {
        auxTokens.push(token);
        auxRates.push(rate);
    }

    function execute(MockToken token, uint256 newPosition, uint256 newDebt, uint256 mintAmount, uint256 burnAmount)
        external
        payable
    {
        lastValue = msg.value;
        lastAllowance = token.allowance(msg.sender, receiver);
        positions[token] = newPosition;
        debts[token] = newDebt;
        if (mintAmount > 0) token.mint(msg.sender, mintAmount);
        if (burnAmount > 0) token.burn(msg.sender, burnAmount);
    }

    function fail() external pure {
        revert("MockScriptedReader: failed");
    }

    function getTokenBalances(ProtectorV2, bytes32)
        external
        view
        returns (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory is_debt)
    {
        tokens = new IERC20Extended[](legTokens.length * 2);
        amounts = new uint256[](legTokens.length * 2);
        is_debt = new bool[](legTokens.length * 2);
        for (uint256 i = 0; i < legTokens.length; i++) {
            tokens[i * 2] = legTokens[i];
            amounts[i * 2] = positions[legTokens[i]];
            tokens[i * 2 + 1] = legTokens[i];
            amounts[i * 2 + 1] = debts[legTokens[i]];
            is_debt[i * 2 + 1] = true;
        }
    }

    function checkReaderData(ProtectorV2, uint8, bytes calldata) external view returns (bool) {
        return isReaderDataAccepted;
    }

    function getActionTypeBySelector(ProtectorV2, uint8, bytes4) external view returns (ActionType, address, address) {
        return (selectorActionType, callee, receiver);
    }

    function getActionTypeByCalldata(ProtectorV2, uint8, bytes calldata)
        external
        view
        returns (ActionType, address, address)
    {
        return (calldataActionType, callee, receiver);
    }

    function getLibraryInfo() external pure returns (string[] memory info) {
        info = new string[](1);
        info[0] = "0: MockScriptedReader";
    }

    function getAuxTokens(bytes32 flags, bool) external view returns (IERC20Extended[] memory tokens) {
        tokens = new IERC20Extended[](auxTokens.length);
        for (uint256 i = 0; i < auxTokens.length; i++) {
            if (uint256(flags) & (1 << i) != 0) tokens[i] = auxTokens[i];
        }
    }

    function getAuxRates(ProtectorV2, bytes32 flags)
        external
        view
        returns (uint8[] memory indexes, uint256[] memory rates)
    {
        indexes = new uint8[](auxTokens.length);
        rates = new uint256[](auxTokens.length);
        for (uint256 i = 0; i < auxTokens.length; i++) {
            indexes[i] = uint8(i);
            if (uint256(flags) & (1 << i) != 0) rates[i] = auxRates[i];
        }
    }

    function getAuxRate(ProtectorV2, uint8 aux_index) external view returns (uint256) {
        return auxRates[aux_index];
    }
}

interface IAaveFlashLoanReceiver {
    function executeOperation(
        address[] calldata assets,
        uint256[] calldata amounts,
        uint256[] calldata premiums,
        address initiator,
        bytes calldata params
    ) external returns (bool);
}

/// Aave V3 Pool.flashLoan flow: transfer, executeOperation with initiator = msg.sender, pull amount + premium back.
contract MockAaveLikeLender {
    function flashLoan(address receiverAddress, MockToken token, uint256 amount, uint256 premium, bytes calldata params)
        external
    {
        address[] memory assets = new address[](1);
        assets[0] = address(token);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = amount;
        uint256[] memory premiums = new uint256[](1);
        premiums[0] = premium;
        token.mint(address(this), amount);
        token.transfer(receiverAddress, amount);
        require(
            IAaveFlashLoanReceiver(receiverAddress).executeOperation(assets, amounts, premiums, msg.sender, params),
            "INVALID_FLASHLOAN_EXECUTOR_RETURN"
        );
        token.transferFrom(receiverAddress, address(this), amount + premium);
    }
}

/// Contract signer in the way of a Safe: valid signatures are those of all current owners, and the owners can be
/// replaced by the wallet itself, which revokes everything they signed before.
contract MockMultiOwnerWallet is IERC1271 {
    address[] public owners;

    constructor(address[] memory walletOwners) {
        owners = walletOwners;
    }

    function isValidSignature(bytes32 hash, bytes calldata signature) external view returns (bytes4) {
        if (signature.length != owners.length * 65) return 0xffffffff;
        for (uint256 i = 0; i < owners.length; i++) {
            (address recovered,,) = ECDSA.tryRecover(hash, signature[i * 65:(i + 1) * 65]);
            if (recovered != owners[i]) return 0xffffffff;
        }
        return IERC1271.isValidSignature.selector;
    }

    function execute(address target, bytes calldata data) external returns (bytes memory result) {
        bool isOwner;
        for (uint256 i = 0; i < owners.length; i++) {
            if (owners[i] == msg.sender) isOwner = true;
        }
        require(isOwner, "MockMultiOwnerWallet: not an owner");
        bool success;
        (success, result) = target.call(data);
        if (!success) {
            assembly {
                revert(add(result, 32), mload(result))
            }
        }
    }

    function changeOwners(address[] calldata newOwners) external {
        require(msg.sender == address(this), "MockMultiOwnerWallet: only self");
        owners = newOwners;
    }
}

/// Exposes the revert helper that every check of the Protector and its extension goes through.
contract RequireHarness is ProtectorStorage {
    function check(bool condition, uint8 errorCode) external pure {
        _require(condition, errorCode);
    }
}
