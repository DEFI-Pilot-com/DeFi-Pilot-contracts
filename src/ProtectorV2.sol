// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {LpToken} from "./LpToken.sol";
import {IERC20Extended} from "./interfaces/IERC20Extended.sol";
import "@openzeppelin/contracts/utils/Strings.sol";
import {IChainlinkAggregator} from "./interfaces/chainLink/IChainlinkAggregator.sol";
import {TransientSlot} from "@openzeppelin/contracts/utils/TransientSlot.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import {ICCTPTokenMessengerV2, ICCTPMessageTransmitterV2} from "./interfaces/circle/CCTPV2Interfaces.sol";
import {IProtocolReaderV2} from "./interfaces/IProtocolReaderV2.sol";
import {IAuxRateReader} from "./interfaces/IAuxRateReader.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
// --- Events ---

/// @notice Event emitted when user's High Water Mark is updated.
/// @param user Holder whose HWM changed.
/// @param old_HWM Previous HWM, in main token units.
/// @param new_HWM New HWM, in main token units.
event HighWaterMarkUpdated(address indexed user, uint256 old_HWM, uint256 new_HWM);

/// @notice Event emitted when withdrawal request is created.
/// @param user Holder requesting the exit.
/// @param lp_amount Requested share of the user's LP balance, scale = POINTS_SCALE (1e18 = 100%).
event DecreaseRequested(address indexed user, uint256 lp_amount);

/// @notice Event emitted when withdrawal is executed: immediately from the request or later by the pilot/platform.
/// @param user Holder who exited.
/// @param lp_amount Redeemed share of the user's LP balance, scale = POINTS_SCALE (1e18 = 100%).
event DecreaseCompleted(address indexed user, uint256 lp_amount);

/// @notice Event emitted when HWM fee is charged.
/// @param user Holder charged.
/// @param fee_lp_amount LP burned from the holder as the fee, in LP decimals.
/// @param net_asset_value Holder's value before the fee, in main token units; it becomes the new HWM.
event HWMFeeCharged(address indexed user, uint256 fee_lp_amount, uint256 net_asset_value);

/// @notice Event emitted when monthly HWM fees are distributed.
/// @param total_lp_commission LP minted to pilot and platform for the whole batch, in LP decimals.
event RegularHWMFeesDistributed(uint256 total_lp_commission);

/// @notice Event emitted when the pilot or platform address changes.
/// @param is_pilot True if the pilot was replaced, false if the platform was.
/// @param old_address Replaced address.
/// @param new_address Address now holding the role.
event AddressChanged(bool is_pilot, address old_address, address new_address);

/// @notice Emitted when the strategy is activated or paused by the pilot/platform.
/// @param active New activation flag: true if the strategy is now active, false if paused.
event StateChanged(bool active);

/// @notice Emitted when the strategy initiates a cross-chain TVL transfer via Circle CCTP v2.
/// @param destination CCTP destination domain id of the chain the funds are being burned-and-sent to.
event CCTPTransferred(uint32 destination);

// --- Structs and enums ---

/// @notice Tracks cumulative drawdowns to enforce loss limits across actions.
struct AccumulatedTotalDecrease {
    /// @notice Rolling main-token loss in points of total balance used for cumulative loss caps.
    uint256 accumulated_decrease_points;
    /// @notice Timestamp of the last non-emergency performMultipleActions.
    uint40 last_decreased;
}

/// @notice Encapsulates a single protocol interaction executed by the strategy.
struct ProtocolAction {
    /// @notice Index of the protocol configuration array record identifying the target.
    uint8 reader_index;
    /// @notice Index of the action of the protocol to call.
    uint8 contract_index;
    /// @notice ERC20 tokens to approve transfer from
    IERC20Extended[] approved_tokens;
    /// @notice ERC20 Token amounts to approve
    uint256[] approved_amounts;
    /// @notice Additional main-token amount donated to the contract before the call.
    uint256 donation_mt_amount;
    /// @notice Ether value to send with function call.
    uint256 native_value;
    /// @notice Raw calldata forwarded to the protocol.
    bytes data;
    /// @notice Indexes of ABI slots that should be populated with relative balance amounts (slot layout: see _performAction).
    bytes relative_amount_slot_indexes;
}

/// @notice High-Water Mark registry (maximum recorded portfolio value of user).
/// @dev Used for HWM (performance) fee calculation: fee is charged only on growth above HWM.
struct UserHighWaterMark {
    /// @notice Recorded portfolio value of user in main token: increased on entry, decreased on exit, raised to NAV when fees are charged.
    uint256 high_water_mark;
    /// @notice Timestamp of the last regular HWM fee charge, or of the entry into an empty position.
    uint40 last_regular_update;
}

/// @notice Token configuration used to normalise balances into the main token.
struct TokenConfig {
    /// @notice ERC20 token permitted for protocol interactions.
    IERC20Extended token;
    /// @notice Token decimals for balance conversions.
    uint8 token_decimals;
    /// @notice Chainlink feed used to price the token.
    IChainlinkAggregator price_feed;
    /// @notice Maximum allowed staleness (in minutes) for price updates.
    uint16 heartbeat_minutes;
    /// @notice Decimals reported by the price feed.
    uint8 feed_decimals;
    /// @notice True if the feed is denominated in USD, false if denominated in ETH.
    bool is_usd_denominated;
    /// @notice True if the token does not have balanceOf method, only a Chainlink feed.
    bool is_synthetic;
}

/// @dev Contains all parameters needed for contract initialization.
struct Config {
    /// @notice Pilot address.
    address pilot;
    /// @notice Platform address, must differ from the pilot.
    address platform;
    /// @notice Candidate to replace the pilot, keccak256(abi.encode(new_address, salt)); zero means not set (stored in replacement_hashes).
    bytes32 pilot_replacement_hash;
    /// @notice Candidate to replace the platform, keccak256(abi.encode(new_address, salt)), must differ from the pilot's;
    ///         zero means not set (stored in replacement_hashes).
    bytes32 platform_replacement_hash;
    /// @notice Main token, must have its config in the Protector's token list `tokens`.
    IERC20Extended main_token;
    /// @notice Whether only whitelisted users may enter the strategy (stored in WHITELIST_ENABLED).
    bool whitelist_enabled;
    /// @notice Idle time in seconds after which the accumulated loss of actions resets (stored in ACCUMULATED_DECREASE_EXPIRY_SECONDS).
    uint40 accumulated_decrease_expiry_seconds;
    /// @notice Maximum accumulated loss of actions, scale = POINTS_SCALE (1e18 = 100%) (stored in ACCUMULATED_DECREASE_LIMIT).
    uint256 accumulated_decrease_limit;
    /// @notice Maximum balance change of one delta-limit action, scale = 1e18 (stored in ACTION_BALANCE_DELTA_LIMIT).
    uint256 action_balance_delta_limit;
    /// @notice Maximum balance change of one rounding action, scale = 1e18 (stored in ACTION_BALANCE_ROUNDING_LIMIT).
    uint256 action_balance_rounding_limit;
    /// @notice Maximum strategy TVL after an entry, in main token units (stored in MAX_MT_TOTAL_TVL).
    uint256 max_mt_total_tvl;
    /// @notice HWM fee on growth above the high water mark, scale = 1e4 (stored in HWM_FEE).
    uint256 hwm_fee;
    /// @notice Pilot share of HWM and entry fees, scale = 1e4; the rest goes to the platform (stored in HWM_FEE_PROPORTION).
    uint256 hwm_fee_proportion;
    /// @notice Exit fee paid to the platform, scale = 1e4 (stored in EXIT_FEE).
    uint256 exit_fee;
    /// @notice Entry fee paid to pilot and platform, scale = 1e4 (stored in ENTRY_FEE).
    uint256 entry_fee;
    /// @notice Minimum interval in seconds between regular HWM fee charges of a user (stored in REGULAR_HWM_FEE_COOLDOWN).
    uint40 regular_hwm_fee_cooldown_seconds;
    /// @notice Time in seconds after an action batch during which entry, exit and regular HWM fee charges are locked;
    ///         must be greater than zero (stored in ACTION_LOCK_SECONDS).
    uint40 action_lock_seconds;
    /// @notice The Protector's token list: configs of all tokens the strategy holds and prices, at most 16, sorted by
    ///         token address ascending without duplicates.
    TokenConfig[] tokens;
    /// @notice Protocol readers, at most 16, sorted by address ascending without duplicates.
    IProtocolReaderV2[] protocol_readers;
    /// @notice Position of the aux rate reader in `protocol_readers`, counted from one: 1 is
    ///         `protocol_readers[0]`. Zero means aux pricing is off. Counted from one and not from zero
    ///         because every Config here is built by assigning fields onto a zero-initialised struct, so a
    ///         zero-based index would make "field never set" indistinguishable from "use reader 0".
    uint8 aux_reader_index;
    /// @notice contract_permissions bitmap of every reader, fixed at deployment, aligned with protocol_readers.
    bytes32[] contract_permissions;
    /// @notice L2 sequencer uptime feed checked before regular action batches; zero disables the check (stored in SEQUENCER_FEED_ADDRESS).
    IChainlinkAggregator sequencer_feed_address;
    /// @notice Wrapped native token of the chain (WETH on Ethereum/Arbitrum/Base/Optimism, WPOL on Polygon,
    ///         WBNB on BSC); the native balance is counted as this token. Must be in `tokens`, not synthetic.
    IERC20Extended native_wrapper;
    /// @notice WETH with an ETH/USD feed: bridges ETH-denominated feeds to USD. Must be in `tokens`.
    ///         Equals native_wrapper where the native coin is ETH.
    IERC20Extended weth;
    /// @notice USDC used for CCTP transfers, must have its config in the Protector's token list `tokens`.
    IERC20Extended usdc;
    /// @notice CCTP v2 token messenger used to burn USDC for a transfer (stored in CCTP_TOKEN_MESSENGER).
    ICCTPTokenMessengerV2 cctp_token_messenger;
    /// @notice CCTP v2 message transmitter used to send and receive confirmation hashes (stored in CCTP_MESSAGE_TRANSMITTER).
    ICCTPMessageTransmitterV2 cctp_message_transmitter;
    /// @notice CCTP domain of this chain (stored in CCTP_DOMAIN).
    uint32 cctp_domain;
}

/// @notice Action type for allowed actions returned by readers.
enum ActionType {
    /// @notice Action cannot be executed.
    NOT_ALLOWED,
    /// @notice Action must not change balance.
    ALLOWED_WITHOUT_BALANCE_CHANGE,
    /// @notice Action must not decrease total tracked balance (summed in main token).
    ALLOWED_WITHOUT_BALANCE_DECREASE,
    /// @notice Action must not decrease balance or change negative balance. Used in contract_data change validation.
    ALLOWED_WITHOUT_BALANCE_DECREASE_AND_NEGATIVE_BALANCE_CHANGE,
    /// @notice Action must increase total tracked balance (summed in main token).
    ALLOWED_WITH_BALANCE_INCREASE,
    /// @notice Pure decrease is allowed up to the dust floor, pure increase without limit (negative balances must stay unchanged),
    ///         mixed change within the configured limit or the dust floor.
    ALLOWED_WITH_BALANCE_DELTA_LIMIT,
    /// @notice Same as ALLOWED_WITH_BALANCE_DELTA_LIMIT, but the mixed change is bound by the rounding limit.
    ALLOWED_WITH_BALANCE_ROUNDING,
    /// @notice Action calldata needs to be investigated.
    CALLDATA_VERIFICATION_NEEDED,
    /// @notice Action must not decrease tracked balances, otherwise the decrease must fit the delta limit. Negative balances are not checked.
    ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT,
    /// @notice Action may call back into the Protector to run nested actions. New values must be appended: readers return ordinals.
    ALLOWED_WITH_CALLBACK_AND_BALANCE_DELTA_LIMIT
}

uint8 constant AUX_RATE_SCALE_EXPONENT = 45;
uint256 constant AUX_RATE_SCALE = 10 ** AUX_RATE_SCALE_EXPONENT;

// Transient layout: token prices occupy the top-byte slots `i << 248` for i < TOKEN_COUNT. The slots below are
// hashes of their own names, so they collide neither with a price slot nor with each other at any token count
// or aux index. Aux rates take the 256 slots from AUX_RATE_SLOT upwards, one per uint8 index.
bytes32 constant AUX_RATE_SLOT = keccak256("AUX_RATE_SLOT");
bytes32 constant AUX_FLOOR_SLOT = keccak256("AUX_FLOOR_SLOT");
uint8 constant MAX_AUX_TOKENS = 255;

// Start of the aux window in slot arithmetic: below it a slot is a basket token index, at or above it an aux
// registry index.
uint8 constant AUX_BALANCE_OFFSET = 32;

bytes32 constant CALLBACK_CALLER_SLOT = keccak256("CALLBACK_CALLER_SLOT");

// EIP-712 struct the confirmer signs: Confirmation(bytes32 digest), where digest is built by the checked function.
bytes32 constant CONFIRMATION_TYPEHASH = keccak256("Confirmation(bytes32 digest)");

/// @notice Storage and helpers shared by ProtectorV2 and ProtectorExtension.
/// @dev Both contracts inherit it so that the extension, run by delegatecall, sees the same storage layout.
abstract contract ProtectorStorage {
    using ECDSA for bytes32;
    using MessageHashUtils for bytes32;

    /// @notice Normalization multiplier for fees (1e4 = 100%).
    uint256 constant FEE_SCALE = 1e4;

    /// @notice EIP-712 domain of confirmer signatures: {name: "ProtectorV2", version: "1"}.
    /// @dev No chainId or verifyingContract: functions that need the binding put it into the digest. Immutable so the
    ///      hash is computed once at deployment.
    bytes32 immutable CONFIRMATION_DOMAIN_SEPARATOR = keccak256(
        abi.encode(keccak256("EIP712Domain(string name,string version)"), keccak256("ProtectorV2"), keccak256("1"))
    );

    /// @notice Protector state. Layout: [Is active - 1 bit; zeros - 7 bits; State changed timestamp - 5 bytes; Nonce - 26 bytes]
    uint256 public state;
    /// @notice Active bit of state: state >= FLAG_ACTIVE means the strategy is active.
    uint256 constant FLAG_ACTIVE = 1 << 255;
    /// @notice Platform address. Recipient of platform fee share.
    address public platform;
    /// @notice Pilot address. Recipient of pilot fee share.
    address public pilot;

    /// @notice When WHITELIST_ENABLED is true, whether user is whitelisted.
    mapping(address => bool) is_whitelisted;

    /// @notice Registry of user HWM values and last update timestamp.
    mapping(address => UserHighWaterMark) public hwm_registry;

    /// @notice Crosschain data sent from Protector instance on another chain via CCTP.
    mapping(bytes32 => bytes32) cctp_data;

    /// @notice Replacement candidates: keccak256(abi.encode(new_address, salt)) => pilot or platform address that the
    ///         candidate may replace. Written once, by the constructor or by setReplacementHash, used by replaceCounterpart.
    mapping(bytes32 => address) replacement_hashes;

    /// @notice Time from which entry, exit and regular HWM fee charges are open again. Set by every performMultipleActions,
    ///         cleared by liftActionLock.
    uint40 action_unlock_timestamp;
    /// @notice Whether the last performMultipleActions was sent by the pilot; false if by the platform or before any batch.
    ///         Decides who may call liftActionLock.
    bool last_action_by_pilot;

    // --- Modifiers and helper functions ---

    /// @notice Allows the call only while the strategy is active.
    modifier onlyActive() { _onlyActive(); _; }
    /// @notice Body of onlyActive: reverts with E_01 if the strategy is not active.
    function _onlyActive() internal view { _require(state >= FLAG_ACTIVE, 1); }

    /// @notice Allows the call only while the strategy is not active.
    modifier onlyNonActive() { _onlyNonActive(); _; }
    /// @notice Body of onlyNonActive: reverts with E_02 if the strategy is active.
    function _onlyNonActive() internal view { _require(state < FLAG_ACTIVE, 2); }

    /// @notice Counterpart of the caller whose signature confirms the caller's request.
    /// @return The platform for a pilot call, the pilot for a platform call, zero for anyone else.
    function _confirmer() internal view returns (address) {
        if (msg.sender == pilot) return platform;
        if (msg.sender == platform) return pilot;
        return address(0);
    }
    /// @notice Checks that the signature over data was made by the caller's counterpart.
    /// @dev The signed message is the EIP-712 hash of Confirmation(bytes32 digest = data) under the domain
    ///      {name: "ProtectorV2", version: "1"}. Checked by ECDSA first, so a wallet, including an EIP-7702 delegated
    ///      one, signs with its key, then by the confirmer's ERC-1271 isValidSignature (e.g. a Safe).
    ///      For a wallet without code the ERC-1271 call returns no data and counts as false.
    /// @param data Digest of the confirmed call, put into the Confirmation struct.
    /// @param signature ECDSA signature of a wallet, or a signature in the contract's own format
    ///        (for a Safe: its owners' signatures concatenated).
    /// @return True if the confirmer signed it. Never reverts: a malformed signature returns false.
    function _signedByConfirmer(bytes32 data, bytes calldata signature) internal view returns (bool) {
        address _signer = _confirmer();
        bytes32 _hash = CONFIRMATION_DOMAIN_SEPARATOR.toTypedDataHash(keccak256(abi.encode(CONFIRMATION_TYPEHASH, data)));
        (address _recovered, , ) = _hash.tryRecoverCalldata(signature);
        if (_recovered == _signer) return true;
        return SignatureChecker.isValidERC1271SignatureNowCalldata(_signer, _hash, signature);
    }

    /// @notice Checks the confirmer signature over the current call, bound to the chain, this contract and the nonce.
    /// @dev Digest: keccak256(chainid, this, state, hash of ABI-encoded selector and arguments without signature). Increments the nonce in
    ///      state before the check: a signature that is not the confirmer's, malformed included, returns false with the
    ///      nonce consumed.
    /// @param signature Signature argument of the current call.
    /// @return True if the confirmer signed it.
    function _verifyConfirmerWithNonce(bytes32 call_hash, bytes calldata signature) internal returns (bool) {
        return _signedByConfirmer(keccak256(abi.encode(block.chainid, this, state++, call_hash)), signature);
    }

    /// @notice Allows the call only from the pilot or the platform.
    modifier onlyPilotOrPlatform() { _onlyPilotOrPlatform(); _; }
    /// @notice Body of onlyPilotOrPlatform: reverts with E_03 for any other caller.
    function _onlyPilotOrPlatform() internal view { _require(_confirmer() != address(0), 3); }

    /// @notice Reverts with the string "E_NN" when the condition is false.
    /// @param condition Condition that must hold.
    /// @param error_code Two-digit error code, below 100.
    function _require(bool condition, uint8 error_code) internal pure {
        unchecked {
            if (!condition) revert(string(bytes.concat(bytes4(0x455F3030 + error_code / 10 * 256 + error_code % 10))));
        }
    }

    /// @notice Casts to int256, reverting with E_04 if the value does not fit.
    /// @param value Value to cast.
    /// @return result The same value as int256.
    function _toInt256(uint256 value) internal pure returns (int256 result) {
        _require((result = int256(value)) >= 0, 4);
    }

    function _isNavGapWithinExitFee(int256 nav, int256 liquid_value, uint256 exit_fee) internal pure returns (bool) {
        if (nav < liquid_value) return false;
        uint256 _gap;
        unchecked { _gap = uint256(nav - liquid_value); }
        (uint256 _gap_high, uint256 _gap_low) = Math.mul512(_gap, FEE_SCALE);
        (uint256 _limit_high, uint256 _limit_low) = Math.mul512(uint256(nav), exit_fee);
        return _gap_high == _limit_high ? _gap_low <= _limit_low : _gap_high < _limit_high;
    }
}

/// @notice Rarely used functions of ProtectorV2: CCTP transfer, state toggle, whitelist, pilot/platform replacement and
///         lifting the action lock.
/// @dev Deployed by the ProtectorV2 constructor. Stateful functions run on ProtectorV2 storage through its fallback
///      by delegatecall; getActionsHash is called directly. Immutables are read by calling ProtectorV2(address(this)).
contract ProtectorExtension is ReentrancyGuardTransient, ProtectorStorage {
    function getActionsHash(bytes calldata call_data) external pure returns (bytes32) {
        (ProtocolAction[] memory actions,) = abi.decode(call_data[4:], (ProtocolAction[], bytes));
        return keccak256(abi.encode(bytes4(call_data[:4]), actions));
    }

    using SafeERC20 for IERC20Extended;

    /// @notice CCTP v2 finality threshold of a standard (finalized) transfer.
    uint32 constant CCTP_STANDARD_TRANSFER_FINALITY = 2000;

    // --- CCTP transfer ---

    /// @notice Prepares the cross-chain TVL transfer: sets LP balances of users to lps (mint/burn) and their HWMs to hwms,
    ///         then sends a confirmation hash of this data to the source domain, where the TVL is transferred from.
    /// @dev users must be sorted ascending without duplicates. Needs the confirmer signature over the digest of all arguments.
    /// @param source CCTP domain of the chain the TVL is transferred from.
    /// @param users LP holders to set, sorted ascending.
    /// @param lps LP balance to set for each user, in LP decimals.
    /// @param hwms HWM record to set for each user.
    /// @param signature Confirmer signature over the digest of _cctpInitDigest.
    function initForCCTPTransfer(uint32 source, address[] calldata users, uint256[] calldata lps, UserHighWaterMark[] calldata hwms,
        bytes calldata signature)
        external onlyPilotOrPlatform onlyNonActive
    {
        ProtectorV2 _protector = ProtectorV2(payable(address(this)));
        bytes32 _digest = _cctpInitDigest(source, users, lps, hwms);
        _require(_signedByConfirmer(_digest, signature), 82);
        ICCTPMessageTransmitterV2 _message_transmitter = _protector.CCTP_MESSAGE_TRANSMITTER();
        LpToken _lp_token = _protector.LP_TOKEN();
        bytes32 _confirmation_hash = keccak256(abi.encode(_protector.CCTP_DOMAIN(), this, this.transferTVLViaCCTPv2AndClearData.selector));
        uint256 _total_lp_balance = 0;
        address _user;
        for (uint256 i = 0; i < users.length; i++) {
            address _prev_user = _user;
            _user = users[i];
            _require(_prev_user < _user, 81);
            hwm_registry[_user] = hwms[i];
            uint256 _user_lp_current = _lp_token.balanceOf(_user);
            if (_user_lp_current > lps[i]) {
                _lp_token.burnFrom(_user, _user_lp_current - lps[i]);
            } else if (_user_lp_current < lps[i]) {
                _lp_token.mint(_user, lps[i] - _user_lp_current);
            }
            _total_lp_balance += lps[i];
            _confirmation_hash = keccak256(abi.encode(_confirmation_hash, _user, lps[i], hwms[i]));
        }
        _require(_lp_token.totalSupply() == _total_lp_balance, 83);
        _message_transmitter.sendMessage(
            source,
            bytes32(uint256(uint160(address(this)))),
            bytes32(0),
            CCTP_STANDARD_TRANSFER_FINALITY,
            bytes.concat(_confirmation_hash)
        );
    }

    /// @notice Digest the confirmer signs for initForCCTPTransfer.
    /// @dev keccak256(chainid, this, state, source, users, lps, hwms). Increments the nonce in state.
    /// @param source CCTP domain of the chain the TVL is transferred from.
    /// @param users LP holders to set.
    /// @param lps LP balance to set for each user.
    /// @param hwms HWM record to set for each user.
    /// @return Digest to sign.
    function _cctpInitDigest(uint32 source, address[] calldata users, uint256[] calldata lps, UserHighWaterMark[] calldata hwms)
        internal returns (bytes32)
    {
        return keccak256(abi.encode(block.chainid, this, state++, source, users, lps, hwms));
    }

    /// @notice Sends the whole local USDC balance to this Protector's address on the destination chain via CCTP v2
    ///         and burns the LP of every listed user.
    /// @dev Requires the strategy to be paused. NAV minus the value of local USDC must be between zero and
    ///      EXIT_FEE / FEE_SCALE of NAV, inclusive. Users must be every LP holder sorted ascending, and their LP
    ///      and HWM data must match the confirmation hash received from the destination by
    ///      handleReceiveFinalizedMessage (not needed when no LP is burned). The confirmer signs destination, this,
    ///      the selector, max_fee and deadline, without a nonce.
    /// @param destination CCTP domain of the destination chain.
    /// @param users All LP holders, sorted ascending.
    /// @param max_fee Maximum CCTP fee, in USDC units.
    /// @param deadline Last timestamp at which the transfer may be sent.
    /// @param signature Confirmer signature.
    function transferTVLViaCCTPv2AndClearData(uint32 destination, address[] calldata users, uint max_fee, uint deadline,
        bytes calldata signature)
        external onlyPilotOrPlatform onlyNonActive
    {
        ProtectorV2 _protector = ProtectorV2(payable(address(this)));
        uint8 _usdc_index = _protector.USDC_INDEX();
        TokenConfig memory _usdc = _protector.getToken(_usdc_index);
        uint256 _balance = _usdc.token.balanceOf(address(this));

        LpToken _lp_token = _protector.LP_TOKEN();
        uint256 _total_lp_balance = 0;
        bytes32 _confirmation_hash = keccak256(abi.encode(destination, this, this.transferTVLViaCCTPv2AndClearData.selector));
        address _user;
        for (uint256 i = 0; i < users.length; i++) {
            address _prev_user = _user;
            _user = users[i];
            _require(_prev_user < _user, 90);
            uint256 _user_lp_balance = _lp_token.balanceOf(_user);
            _total_lp_balance += _user_lp_balance;
            _confirmation_hash = keccak256(abi.encode(_confirmation_hash, _user, _user_lp_balance, hwm_registry[_user]));
            _lp_token.burnFrom(_user, _user_lp_balance);
        }

        int256 _usdc_value = _toInt256(_protector.getMainTokenValue(_usdc_index, _balance));
        int256 _nav = _protector.getMainTokenTotalBalance();
        _require(_isNavGapWithinExitFee(_nav, _usdc_value, _protector.EXIT_FEE()), 91);
        _require(_lp_token.totalSupply() == 0, 92); // All LP holders are listed and burned
        // LP and HWM data is consistent or no LP tokens initialized (when transferring incentives to main network)
        _require(_confirmation_hash == cctp_data[keccak256(abi.encode(state, destination))] || _total_lp_balance == 0, 93);
        _require(block.timestamp <= deadline, 95);
        _require(_signedByConfirmer(
            keccak256(abi.encode(destination, this, this.transferTVLViaCCTPv2AndClearData.selector, max_fee, deadline)),
            signature), 94); // Signed by confirming address (pilot or platform)
        ICCTPTokenMessengerV2 _token_messenger = _protector.CCTP_TOKEN_MESSENGER();
        _usdc.token.forceApprove(address(_token_messenger), _balance);
        _token_messenger.depositForBurn(
            _balance,
            destination,
            bytes32(uint256(uint160(address(this)))),
            address(_usdc.token),
            bytes32(0),
            max_fee,
            CCTP_STANDARD_TRANSFER_FINALITY
        );
        emit CCTPTransferred(destination);
    }

    /// @notice CCTP v2 receive hook: stores the confirmation hash sent by this Protector's instance on another chain.
    /// @dev Returns false without reverting unless the caller is the message transmitter, the sender is this same address
    ///      and the message is finalized. The hash is keyed by the current state and the source domain, so any later nonce change drops it.
    /// @param source CCTP domain the message came from.
    /// @param sender Sender of the message on the source chain.
    /// @param finalityThresholdExecuted Finality threshold the message was attested with.
    /// @param data Message body: the 32-byte confirmation hash.
    /// @return ok True if the hash was stored.
    function handleReceiveFinalizedMessage(uint32 source, bytes32 sender, uint32 finalityThresholdExecuted, bytes calldata data) external returns (bool ok) {
        ok = (msg.sender == address(ProtectorV2(payable(address(this))).CCTP_MESSAGE_TRANSMITTER()))
            && (sender == bytes32(uint256(uint160(address(this)))))
            && (finalityThresholdExecuted >= CCTP_STANDARD_TRANSFER_FINALITY);
        if (ok) cctp_data[keccak256(abi.encode(state, source))] = abi.decode(data, (bytes32));
    }

    /// @notice Freezes (without need of confirmation) or activates (confirmation signature needed if not new) contract
    /// @param signature Confirmer signature with nonce; checked only when activating while LP supply is not zero.
    function toggleActiveState(bytes calldata signature) external onlyPilotOrPlatform {
        bool _activating = state < FLAG_ACTIVE;
        if(_activating) _require( ProtectorV2(payable(address(this))).LP_TOKEN().totalSupply() == 0 || _verifyConfirmerWithNonce(keccak256(abi.encode(msg.sig)), signature), 5);

        state = (_activating ? FLAG_ACTIVE : 0) + (block.timestamp << (26 * 8)) + (state & type(uint208).max);
        emit StateChanged(_activating);
    }

    /// @notice Adds the user to the whitelist or removes them from it.
    /// @param user Address whose whitelist flag is flipped.
    /// @param signature Confirmer signature with nonce.
    function toggleWhitelisted(address user, bytes calldata signature) external onlyPilotOrPlatform {
        _require(_verifyConfirmerWithNonce(keccak256(abi.encode(msg.sig, user)), signature), 6);
        is_whitelisted[user] = !is_whitelisted[user];
    }

    /// @notice Lifts the action lock: entry, exit and regular HWM fee charges are open again until the next action batch.
    /// @dev Callable only by the counterpart of the role that sent the last batch, emergency batches included: the
    ///      platform after a pilot batch, the pilot after a platform batch, so nobody lifts the lock of its own action.
    ///      No confirmation is needed. Reverts with E_72 for any other caller.
    function liftActionLock() external {
        _require(msg.sender == (last_action_by_pilot ? platform : pilot), 72);
        action_unlock_timestamp = 0;
    }

        /// @notice Registers a candidate to replace the caller: keccak256(abi.encode(new_address, salt)).
    /// @dev No signature: the write is the caller's consent to be replaced by the candidate, and the counterpart consents
    ///      by choosing it in replaceCounterpart, so it must check (new_address, salt) against the hash off-chain before
    ///      relying on it. A candidate is written once: it can be neither overwritten nor deleted, so the consent can not
    ///      be revoked, by a contract signer (e.g. a Safe) included. Reverts with E_73 if the hash is already registered
    ///      by anyone. A holder may register any number of candidates. The salt hides the new address until replaceCounterpart.
    /// @param replacement_hash Hash of the new address and the salt.
    function setReplacementHash(bytes32 replacement_hash) external onlyPilotOrPlatform {
        _require(replacement_hashes[replacement_hash] == address(0), 73);
        replacement_hashes[replacement_hash] = msg.sender;
    }

    /// @notice Puts new_address into the counterpart's role: the platform replaces the pilot, the pilot replaces the platform.
    /// @dev keccak256(abi.encode(new_address, salt)) must be registered as a candidate of the replaced holder, otherwise
    ///      E_63. No signature is checked here, so the replaced side can not block the replacement. Candidates are kept
    ///      per holder address, not per role: the new holder has none until it registers them, and the candidates of the
    ///      replaced holder, the used one included, work again against it if it ever holds the pilot or platform role again.
    /// @param new_address Address to put in the counterpart's role; must not be zero, the pilot or the platform (E_59).
    /// @param salt Salt the candidate was registered with.
    function replaceCounterpart(address new_address, bytes32 salt) external onlyPilotOrPlatform {
        _require(new_address != pilot && new_address != platform && new_address != address(0), 59);
        _require(replacement_hashes[keccak256(abi.encode(new_address, salt))] == _confirmer(), 63);
        if (msg.sender == platform) {
            emit AddressChanged(true, pilot, new_address);
            pilot = new_address;
        } else {
            emit AddressChanged(false, platform, new_address);
            platform = new_address;
        }
    }
}

/// @notice One strategy: users deposit the main token for LP, the pilot runs DeFi actions through protocol readers
///         under balance-change limits, and HWM, entry and exit fees are charged in LP.
/// @dev Functions not found here are forwarded by fallback to ProtectorExtension.
contract ProtectorV2 is ReentrancyGuardTransient, ProtectorStorage {
    using SafeERC20 for IERC20Extended;
    using TransientSlot for *;

    /// @notice Main strategy token accepted for deposits and redemptions.
    IERC20Extended public immutable MAIN_TOKEN;

    /// @notice ERC20 LP token minted and burned to represent user shares.
    LpToken public immutable LP_TOKEN;

    /// @notice Auxiliary storage for protocol-specific payloads.
    /// @dev Readers pull this context when validating actions and quoting balances.
    ///      Slot type(uint8).max of every reader holds its contract activation flags.
    mapping(IProtocolReaderV2 => mapping(uint8 => bytes)) public reader_data;

    /// @notice Protocol action permissions stored as bitmap per reader index: bit N allows contract_index N.
    ///         Index 255 is reserved for activation, so bit 255 is unused.
    mapping(uint8 => bytes32) public contract_permissions;

    /// @notice Current accumulated decrease data.
    AccumulatedTotalDecrease public accumulated_total_decrease;

    /// @notice Normalization multiplier for discount factor (1e27 for high precision calculations).
    uint256 constant DISCOUNT_FACTOR_SCALE = 1e27;

    // -- Limits and security --
    /// @notice Whether whitelist for increaseUserLiquidity is enabled
    bool immutable WHITELIST_ENABLED;
    /// @notice Maximum balance change of delta-limit actions: |increase - decrease| relative to max(increase, decrease), scale = 1e18.
    uint256 public immutable ACTION_BALANCE_DELTA_LIMIT;
    /// @notice Maximum balance change of rounding actions, measured like ACTION_BALANCE_DELTA_LIMIT, scale = 1e18.
    uint256 public immutable ACTION_BALANCE_ROUNDING_LIMIT;
    /// @notice Normalization multiplier for points nominated values, e.g. transaction slippage limit (1e18 = 100%).
    uint256 constant POINTS_SCALE = 1e18;
    /// @notice Maximum total main token TVL in main token equivalent.
    uint256 public immutable MAX_MT_TOTAL_TVL;

    /// @notice Optional sequencer feed to detect L2 sequencer downtime.
    IChainlinkAggregator public immutable SEQUENCER_FEED_ADDRESS;

    /// @notice Idle time after which accumulated decrease expires. Every non-emergency performMultipleActions restarts it.
    uint40 public immutable ACCUMULATED_DECREASE_EXPIRY_SECONDS;
    /// @notice Accumulated decrease limit. Scaled by POINTS_SCALE.
    uint256 public immutable ACCUMULATED_DECREASE_LIMIT;

    // -- Commissions and Fees--

    /// @notice Pilot share of HWM and entry fees in base points, scale = 1e4; remainder goes to the platform.
    uint256 public immutable HWM_FEE_PROPORTION;
    /// @notice HWM fee rate in base points, scale = 1e4. Charged on growth above HWM. Paid to pilot and platform.
    uint256 public immutable HWM_FEE;
    /// @notice Exit fee rate in base points, scale = 1e4. Charged on user exit. Paid to platform.
    uint256 public immutable EXIT_FEE;
    /// @notice Entry fee rate in base points, scale = 1e4. Charged on user entry and paid to pilot and platform.
    uint256 public immutable ENTRY_FEE;
    /// @notice Minimum enforced interval between HWM fee charges, in seconds.
    uint40 public immutable REGULAR_HWM_FEE_COOLDOWN;
    /// @notice Time in seconds after an action batch during which entry, exit and regular HWM fee charges are locked.
    uint40 immutable ACTION_LOCK_SECONDS;

    // -- Token and Protocol configuration --

    /// @notice Number of configured tokens (max 16).
    uint8 public immutable TOKEN_COUNT;
    /// @notice Number of configured protocols (max 16).
    uint8 public immutable READER_COUNT;

    // Immutable slots for efficient storage of token and protocol configurations.
    bytes32 immutable A0; bytes32 immutable A1; bytes32 immutable A2; bytes32 immutable A3;
    bytes32 immutable A4; bytes32 immutable A5; bytes32 immutable A6; bytes32 immutable A7;
    bytes32 immutable A8; bytes32 immutable A9; bytes32 immutable Aa; bytes32 immutable Ab;
    bytes32 immutable Ac; bytes32 immutable Ad; bytes32 immutable Ae; bytes32 immutable Af;
    bytes32 immutable B0; bytes32 immutable B1; bytes32 immutable B2; bytes32 immutable B3;
    bytes32 immutable B4; bytes32 immutable B5; bytes32 immutable B6; bytes32 immutable B7;
    bytes32 immutable B8; bytes32 immutable B9; bytes32 immutable Ba; bytes32 immutable Bb;
    bytes32 immutable Bc; bytes32 immutable Bd; bytes32 immutable Be; bytes32 immutable Bf;

    // Native accounting and cached metadata used for ETH-denominated price conversions.
    /// @notice Index of the wrapped native token in the token list.
    uint8 public immutable NATIVE_INDEX;
    /// @notice Index of WETH (ETH/USD bridge) in the token list.
    uint8 public immutable WETH_INDEX;
    /// @notice WETH price feed, assumed USD-denominated.
    IChainlinkAggregator immutable WETH_PRICE_FEED;
    /// @notice Decimals of the WETH price feed.
    int256 immutable WETH_FEED_DECIMALS;
    /// @notice Maximum staleness of the WETH price, in minutes.
    uint16 immutable WETH_HEARTBEAT;

    // Cached metadata that assists main-token conversions and heartbeat checks.
    /// @notice Index of the main token in the Protector's token list.
    uint8 public immutable MAIN_TOKEN_INDEX;
    /// @notice Sum of main token and main token feed decimals.
    int256 immutable MAIN_TOKEN_SCALE_EXPONENT;
    /// @notice Main token price feed.
    IChainlinkAggregator immutable MAIN_TOKEN_PRICE_FEED;
    /// @notice Maximum staleness of the main token price, in minutes.
    uint16 immutable MAIN_TOKEN_HEARTBEAT;
    /// @notice True if the main token feed is denominated in USD, false if in ETH.
    bool immutable MAIN_TOKEN_FEED_IS_USD_DENOMINATED;

    /// @notice Aux rate reader, one of the protocol readers; zero if aux pricing is off.
    address public immutable AUX_READER;

    /// @notice ProtectorExtension deployed by the constructor; fallback delegatecalls into it.
    address immutable EXTENSION;

    // CCTP params for USDC cross-chain transfers
    /// @notice Index of USDC in the Protector's token list.
    uint8 public immutable USDC_INDEX;
    /// @notice CCTP v2 token messenger used to burn USDC for a transfer.
    ICCTPTokenMessengerV2 public immutable CCTP_TOKEN_MESSENGER;
    /// @notice CCTP v2 message transmitter used to send and receive confirmation hashes.
    ICCTPMessageTransmitterV2 public immutable CCTP_MESSAGE_TRANSMITTER;
    /// @notice CCTP domain of this chain.
    uint32 public immutable CCTP_DOMAIN;

    /// @notice Activation bitmap of a reader: bit N set means contract_index N is active.
    /// @param reader Reader whose flags are read.
    /// @return Flags stored in reader_data slot type(uint8).max, zero if never set.
    function _activeFlags(IProtocolReaderV2 reader) internal view returns (bytes32) {
        return bytes32(reader_data[reader][type(uint8).max]);
    }

    /// @notice Total LP supply.
    /// @return LP total supply, in LP decimals.
    function _lpTokenTotalSupply() internal view returns (uint256) { return LP_TOKEN.totalSupply(); }

    /// @notice Allows the call only while the action lock is off; reverts with E_26 otherwise.
    modifier onlyUnlocked() { _require(_isUnlocked(), 26); _; }
    /// @notice Whether the action lock is off: ACTION_LOCK_SECONDS have passed since the last action batch, or the
    ///         counterpart of its sender lifted the lock.
    /// @return True if entry, exit and regular HWM fee charges are open.
    function _isUnlocked() internal view returns (bool) { return block.timestamp >= action_unlock_timestamp; }

    /// @notice Strategy constructor.
    /// @param config Configuration structure containing all initialization parameters.
    constructor (Config memory config) {
        TOKEN_COUNT = uint8(config.tokens.length);
        READER_COUNT = uint8(config.protocol_readers.length);

        _require(TOKEN_COUNT <= 16, 10);
        _require(READER_COUNT <= 16, 11);

        for (uint8 i = 0; i < TOKEN_COUNT; i++) {
            if (i > 0) _require(config.tokens[i].token > config.tokens[i - 1].token, 12);
            if (config.tokens[i].token == config.main_token) MAIN_TOKEN_INDEX = i;
            if (config.tokens[i].token == config.native_wrapper) NATIVE_INDEX = i;
            if (config.tokens[i].token == config.weth) WETH_INDEX = i;
            if (config.tokens[i].token == config.usdc) USDC_INDEX = i;
        }
        _require(TOKEN_COUNT > 0
            && config.tokens[MAIN_TOKEN_INDEX].token == config.main_token
            && config.tokens[NATIVE_INDEX].token == config.native_wrapper
            && config.tokens[WETH_INDEX].token == config.weth
            && config.tokens[USDC_INDEX].token == config.usdc, 19);
        for (uint8 i = 0; i < READER_COUNT; i++) {
            if (i > 0) _require(config.protocol_readers[i] > config.protocol_readers[i - 1], 13);
            contract_permissions[i] = config.contract_permissions[i];
        }

        if (config.aux_reader_index != 0) {
            _require(config.aux_reader_index <= READER_COUNT, 18);
            AUX_READER = address(config.protocol_readers[config.aux_reader_index - 1]);
        }

        _require(config.pilot != config.platform, 14);
        platform = config.platform;
        pilot = config.pilot;
        if (config.pilot_replacement_hash != 0) replacement_hashes[config.pilot_replacement_hash] = config.pilot;
        if (config.platform_replacement_hash != 0) {
            _require(config.platform_replacement_hash != config.pilot_replacement_hash, 73);
            replacement_hashes[config.platform_replacement_hash] = config.platform;
        }

        WHITELIST_ENABLED = config.whitelist_enabled;
        MAX_MT_TOTAL_TVL = config.max_mt_total_tvl;
        ENTRY_FEE = config.entry_fee;
        HWM_FEE = config.hwm_fee;
        HWM_FEE_PROPORTION = config.hwm_fee_proportion;
        EXIT_FEE = config.exit_fee;
        REGULAR_HWM_FEE_COOLDOWN = config.regular_hwm_fee_cooldown_seconds;
        ACTION_LOCK_SECONDS = config.action_lock_seconds;
        require(ACTION_LOCK_SECONDS > 0);

        ACCUMULATED_DECREASE_EXPIRY_SECONDS = config.accumulated_decrease_expiry_seconds;
        ACCUMULATED_DECREASE_LIMIT = config.accumulated_decrease_limit;
        ACTION_BALANCE_DELTA_LIMIT = config.action_balance_delta_limit;
        ACTION_BALANCE_ROUNDING_LIMIT = config.action_balance_rounding_limit;
        SEQUENCER_FEED_ADDRESS = config.sequencer_feed_address;

        MAIN_TOKEN = config.main_token;
        bytes memory _name_postfix = abi.encodePacked(MAIN_TOKEN.symbol(), "-", Strings.toString(block.timestamp));
        string memory _lp_token_name = string(abi.encodePacked("DeFi Pilot Token ", _name_postfix));
        string memory _lp_token_symbol = string(abi.encodePacked("dfp", _name_postfix));
        LP_TOKEN = new LpToken(_lp_token_name, _lp_token_symbol, MAIN_TOKEN.decimals(), address(this));

        bytes32[16] memory _first_config_words;
        bytes32[16] memory _second_config_words;
        for (uint8 i = 0; i < 16; i++) {
            (_first_config_words[i], _second_config_words[i]) = _enc(config, i);
        }
        A0 = _first_config_words[0]; B0 = _second_config_words[0];
        A1 = _first_config_words[1]; B1 = _second_config_words[1];
        A2 = _first_config_words[2]; B2 = _second_config_words[2];
        A3 = _first_config_words[3]; B3 = _second_config_words[3];
        A4 = _first_config_words[4]; B4 = _second_config_words[4];
        A5 = _first_config_words[5]; B5 = _second_config_words[5];
        A6 = _first_config_words[6]; B6 = _second_config_words[6];
        A7 = _first_config_words[7]; B7 = _second_config_words[7];
        A8 = _first_config_words[8]; B8 = _second_config_words[8];
        A9 = _first_config_words[9]; B9 = _second_config_words[9];
        Aa = _first_config_words[10]; Ba = _second_config_words[10];
        Ab = _first_config_words[11]; Bb = _second_config_words[11];
        Ac = _first_config_words[12]; Bc = _second_config_words[12];
        Ad = _first_config_words[13]; Bd = _second_config_words[13];
        Ae = _first_config_words[14]; Be = _second_config_words[14];
        Af = _first_config_words[15]; Bf = _second_config_words[15];

        TokenConfig memory _main_token_config = config.tokens[MAIN_TOKEN_INDEX];
        MAIN_TOKEN_SCALE_EXPONENT = int256(uint256(MAIN_TOKEN.decimals()) + uint256(_main_token_config.price_feed.decimals()));
        MAIN_TOKEN_FEED_IS_USD_DENOMINATED = _main_token_config.is_usd_denominated;
        MAIN_TOKEN_PRICE_FEED = _main_token_config.price_feed;
        MAIN_TOKEN_HEARTBEAT = _main_token_config.heartbeat_minutes;
        _require(!_main_token_config.is_synthetic, 15);

        TokenConfig memory _weth_config = config.tokens[WETH_INDEX];
        WETH_FEED_DECIMALS = int256(uint256(_weth_config.price_feed.decimals()));
        WETH_PRICE_FEED = _weth_config.price_feed;
        WETH_HEARTBEAT = _weth_config.heartbeat_minutes;
        _require(!config.tokens[NATIVE_INDEX].is_synthetic, 16);

        CCTP_TOKEN_MESSENGER = config.cctp_token_messenger;
        CCTP_MESSAGE_TRANSMITTER = config.cctp_message_transmitter;
        CCTP_DOMAIN = config.cctp_domain;
        EXTENSION = address(new ProtectorExtension());
        _require(!config.tokens[USDC_INDEX].is_synthetic, 17);
    }

    /// @notice User entry into strategy: depositing main token in exchange for LP tokens.
    /// @dev LP minted at current discount factor. User's HWM is increased by the value of the net LP minted
    ///      (entry fee excluded), or set to it if the user held no LP.
    ///      Called by the pilot or platform: main token is pulled from the user by allowance.
    ///      Reverts with E_26 during the action lock.
    /// @param user Depositor: pays main token and receives LP.
    /// @param signature Confirmer signature, needed only when LP supply is zero while the strategy already holds balance.
    /// @param lp_amount Gross amount of LP tokens to mint, entry fee included.
    function increaseUserLiquidity(uint256 lp_amount, address user, bytes calldata signature)
        external nonReentrant onlyActive onlyPilotOrPlatform onlyUnlocked
    {
        _require(user != address(this) && (!WHITELIST_ENABLED || is_whitelisted[user]), 21);
        int256 _mt_balance_before = getMainTokenTotalBalance();

        if (_lpTokenTotalSupply() == 0 && _mt_balance_before > 0) {
            _require(_verifyConfirmerWithNonce(keccak256(abi.encode(msg.sig, lp_amount, user)), signature), 23);
        }

        uint256 _mt_amount = Math.mulDiv(lp_amount, getDiscountFactor(), DISCOUNT_FACTOR_SCALE, Math.Rounding.Ceil);
        _require(_mt_amount > 0, 25);
        _require(uint256(_mt_balance_before) + _mt_amount <= MAX_MT_TOTAL_TVL, 22);
        MAIN_TOKEN.safeTransferFrom(user, address(this), _mt_amount);

        bool _is_empty_position = LP_TOKEN.balanceOf(user) == 0;
        uint256 _initialHWM = _is_empty_position ? 0 : hwm_registry[user].high_water_mark;
        if (_is_empty_position) hwm_registry[user].last_regular_update = uint40(block.timestamp);

        uint256 _user_lp_amount = (user == platform) ? lp_amount : lp_amount - lp_amount * ENTRY_FEE / FEE_SCALE;
        _require(_user_lp_amount > 0, 24);
        LP_TOKEN.mint(user, _user_lp_amount);
        _distributeFees(lp_amount - _user_lp_amount);

        uint256 _minted_value = Math.mulDiv(uint256(_mt_balance_before) + _mt_amount, _user_lp_amount, _lpTokenTotalSupply());
        hwm_registry[user].high_water_mark = _initialHWM + _minted_value;
        emit HighWaterMarkUpdated(user, _initialHWM, _initialHWM + _minted_value);
    }

    /// @notice User exit request. A full exit can execute immediately with the action lock off and a nonnegative
    ///         difference between NAV and the wallet's main-token balance of at most EXIT_FEE / FEE_SCALE of NAV.
    ///         Requests outside these conditions emit DecreaseRequested for pilot or platform execution.
    /// @dev Reverts with 31 on zero points or points above 100%, and with 30 when the caller holds no LP.
    /// @param lp_amount_points Share of the caller's LP balance, scale = POINTS_SCALE (1e18 = 100%).
    function requestUserLiquidityDecrease(uint256 lp_amount_points) external onlyActive {
        _require(lp_amount_points > 0 && lp_amount_points <= POINTS_SCALE, 31);
        _require(LP_TOKEN.balanceOf(msg.sender) > 0, 30);
        if (_isUnlocked()) {
            int256 _main_token_balance = _toInt256(MAIN_TOKEN.balanceOf(address(this)));
            int256 _nav = getMainTokenTotalBalance();
            if (lp_amount_points == POINTS_SCALE && _isNavGapWithinExitFee(_nav, _main_token_balance, EXIT_FEE)) {
                _decreaseUserLiquidity(lp_amount_points, msg.sender);
                return;
            }
        }
        emit DecreaseRequested(msg.sender, lp_amount_points);
    }

    /// @notice Executes a user exit on behalf of the pilot or platform, for example a request left by DecreaseRequested.
    /// @dev Reverts with E_26 during the action lock.
    /// @param lp_amount_points Share of the user's LP balance to redeem, scale = POINTS_SCALE (1e18 = 100%).
    /// @param user Holder who exits and receives the main token.
    function decreaseUserLiquidity(uint256 lp_amount_points, address user) external nonReentrant onlyActive onlyPilotOrPlatform onlyUnlocked {
        _decreaseUserLiquidity(lp_amount_points, user);
    }

    /// @notice User exit from strategy by a share of the user's LP balance.
    /// @dev Reverts if the contract holds less main token than the exit needs; queueing is done by requestUserLiquidityDecrease.
    /// @param lp_amount_points Share of the user's LP balance to redeem, scale = POINTS_SCALE (1e18 = 100%).
    /// @param user Holder who exits and receives the main token.
    function _decreaseUserLiquidity(uint256 lp_amount_points, address user) internal {
        LpToken _lp_token = LP_TOKEN;
        _require(lp_amount_points > 0, 31);
        // Charging HWM before the exit is executed
        uint256 _discount_factor = getDiscountFactor();
        _distributeFees(_chargeHWMFeeAndUpdateHWM(user, _discount_factor));

        uint256 _lp_balance = _lp_token.balanceOf(user);
        _require(_lp_balance > 0, 30);
        uint256 _lp_amount = _lp_balance * lp_amount_points / POINTS_SCALE;

        uint256 _exit_fee = (user == platform) ? 0 : _lp_amount * EXIT_FEE / FEE_SCALE;
        uint256 _lp_amount_after_exit_fee = _lp_amount - _exit_fee;
        uint256 _mt_amount_to_transfer = _lp_amount_after_exit_fee * _discount_factor / DISCOUNT_FACTOR_SCALE;
        _require(_mt_amount_to_transfer <= MAIN_TOKEN.balanceOf(address(this)), 32);

        _lp_token.burnFrom(user, _lp_amount);
        MAIN_TOKEN.safeTransfer(user, _mt_amount_to_transfer);
        uint256 _currentHWM = hwm_registry[user].high_water_mark;
        uint256 _newHWM = Math.mulDiv(_currentHWM, _lp_balance - _lp_amount, _lp_balance);
        hwm_registry[user].high_water_mark = _newHWM;
        emit HighWaterMarkUpdated(user, _currentHWM, _newHWM);
        emit DecreaseCompleted(user, lp_amount_points);

        if (_exit_fee > 0) _lp_token.mint(platform, _exit_fee);
    }

    // -- Functions for interactions with DeFi protocols --

    /// @notice Activates a contract index of a reader and stores its reader_data: the first byte of action.data is the
    ///         contract index, the rest is the data.
    /// @dev Empty data deactivates the index and deletes the stored data. A single 0x00 byte activates the index and
    ///      leaves the stored data untouched. checkReaderData runs for non-empty data and, for AUX_READER, for the 0x00 byte too.
    /// @param reader Reader whose slot is written.
    /// @param action Activation action: contract_index is type(uint8).max, data is the slot index followed by the data.
    function _activateContractAndStoreReaderData(IProtocolReaderV2 reader, ProtocolAction calldata action) internal {
            // storing contract index of data in first byte; index 255 is reserved for the activation flags slot
            uint8 contract_index_of_data = uint8(action.data[0]);
            _require(contract_index_of_data < type(uint8).max, 44);
            bytes calldata _data = action.data[1:action.data.length];
            bool _is_empty_data = (_data.length == 0) || (_data.length == 1 && _data[0] == 0);
            if (!_is_empty_data || (_data.length > 0 && address(reader) == AUX_READER)) {
                _require(reader.checkReaderData(this, contract_index_of_data, _data), 43);
            }
            if (!_is_empty_data) {
                reader_data[reader][contract_index_of_data] = _data;
            } else if (_data.length == 0) {
                delete reader_data[reader][contract_index_of_data];
            }

            // setting and resetting contract_active flag based on whether data is present or empty
            bytes32 _active_flags = _activeFlags(reader);
            bytes32 _mask = bytes32(1 << contract_index_of_data);
            bytes32 _new_flags = bytes32(_data.length > 0 ? (_active_flags | _mask) : (_active_flags & ~_mask));
            if (_new_flags != _active_flags) reader_data[reader][type(uint8).max] = bytes.concat(_new_flags);
    }

    /// @notice Executes a single protocol interaction validated by the protocol reader.
    /// @dev Relative amount slots are replaced with current token balances before forwarding the call.
    /// @param action Action to execute.
    /// @param cache Price and balance cache of the batch; supplies balances for relative amount slots.
    /// @return Action type returned by the reader, used for the balance check.
    function _performAction(ProtocolAction calldata action, int256[] memory cache, bool is_emergency_action)
        internal returns (ActionType)
    {
        uint8 _reader_index = action.reader_index;
        IProtocolReaderV2 _reader = getProtocolReader(_reader_index);
        uint8 _contract_index = action.contract_index;

        // activating contract_indexes in reader and storing reader_data if necessary
        if (_contract_index == type(uint8).max) {
            _activateContractAndStoreReaderData(_reader, action);
            return ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE_AND_NEGATIVE_BALANCE_CHANGE;
        }

        _require(uint256(contract_permissions[_reader_index]) & (1 << _contract_index) > 0, 40);
        _require(uint256(_activeFlags(_reader)) & (1 << _contract_index) > 0, 46);

        bytes calldata _action_data = action.data;
        bytes memory _calldata_bytes_substituted = _action_data;
        bytes calldata _relative_amount_slot_indexes = action.relative_amount_slot_indexes;
        uint256 _relative_amount_slots_count = _relative_amount_slot_indexes.length;

        for (uint256 _rel_index = 0; _rel_index < _relative_amount_slots_count; _rel_index++) {
            // slot layout (bytes counted from zero): cache index is stored in the 23rd byte, points are stored in the 24-31st bytes
            // cache index of token i: TOKEN_COUNT + i for its on-contract balance, 2 * TOKEN_COUNT + i for its protocol-held balance
            uint256 _slot_offset = 4 + uint256(uint8(_relative_amount_slot_indexes[_rel_index])) * 32;
            // mload and mstore below are unchecked, so the whole word must be proven to be inside the calldata
            _require(_slot_offset + 32 <= _calldata_bytes_substituted.length, 47);
            uint256 _token_index;
            uint256 _token_amount_points;
            assembly {
                let _slot_value := mload(add(_calldata_bytes_substituted, add(_slot_offset, 32)))
                _token_index := byte(23, _slot_value)
                _token_amount_points := and(_slot_value, 0xffffffffffffffff)
            }
            _require(cache[_token_index] >= 0, 42);
            _require(_token_amount_points <= POINTS_SCALE, 45);
            uint256 _token_amount = uint256(cache[_token_index]) * _token_amount_points / POINTS_SCALE;
            assembly {
                mstore(add(_calldata_bytes_substituted, add(_slot_offset, 32)), _token_amount)
            }
        }

        bytes4 _selector = bytes4(_action_data[0:4]);
        (ActionType _type, address _callee, address _receiver) = _reader.getActionTypeBySelector(this, _contract_index, _selector);
        // In rare cases we should verify the protocol calldata
        if (_type == ActionType.CALLDATA_VERIFICATION_NEEDED) {
            (_type, _callee, _receiver) = _reader.getActionTypeByCalldata(this, _contract_index, _calldata_bytes_substituted);
        }

         _require(_type != ActionType.NOT_ALLOWED && _type != ActionType.CALLDATA_VERIFICATION_NEEDED, 41);

        // For actions like opening GMX positions the "lost" amount has to be donated
        if(action.donation_mt_amount > 0) {
            MAIN_TOKEN.safeTransferFrom(msg.sender, address(this), action.donation_mt_amount);
        }

        // Setting approvals
        IERC20Extended[] calldata _approved_tokens = action.approved_tokens;
        for (uint256 i = 0; i < _approved_tokens.length; i++) {
            _approved_tokens[i].forceApprove(_receiver, action.approved_amounts[i]);
        }

        bool _has_callback = _type == ActionType.ALLOWED_WITH_CALLBACK_AND_BALANCE_DELTA_LIMIT;
        if (_has_callback) {
            uint256 _callback_context = uint256(uint160(_callee)) | (is_emergency_action ? 1 << 160 : 0);
            TransientSlot.Uint256Slot.wrap(CALLBACK_CALLER_SLOT).tstore(_callback_context);
        }

        (bool _success, bytes memory _result) = _callee.call{value: action.native_value}(_calldata_bytes_substituted);

        if (!_success) revert(string(_result));

        if (_has_callback) {
            TransientSlot.Uint256Slot.wrap(CALLBACK_CALLER_SLOT).tstore(0);
        }

        // Resetting approvals
        for (uint256 i = 0; i < _approved_tokens.length; i++) {
            _approved_tokens[i].forceApprove(_receiver, 0);
        }

        return _type;
    }

    function _newActionBalanceCache() private view returns (int256[] memory) {
        return new int256[](uint256(TOKEN_COUNT) * 3 + getAuxTokensInfo(false).length);
    }

    /// @notice Performs batched protocol interactions while enforcing configured loss limits.
    /// @dev Executes actions and checks loss thresholds after each of them; approvals are reset inside every action.
    ///      A valid confirmer signature switches the batch to the emergency mode without balance checks.
    ///      Every batch, emergency and empty ones included, starts the action lock for ACTION_LOCK_SECONDS.
    /// @param actions Actions to execute in order.
    /// @param signature Confirmer signature with nonce for the emergency mode; empty for a regular batch.
    function performMultipleActions(ProtocolAction[] calldata actions, bytes calldata signature) 
        external payable nonReentrant onlyPilotOrPlatform
    {
        // checking contract state is active or not initialized (for incentive collection via CCTP)
        _require(state > FLAG_ACTIVE || _lpTokenTotalSupply() == 0, 50); 
        // locking entry, exit and regular HWM fee charges until ACTION_LOCK_SECONDS pass or the counterpart of the sender lifts the lock
        action_unlock_timestamp = uint40(block.timestamp + ACTION_LOCK_SECONDS);
        last_action_by_pilot = msg.sender == pilot;

        // a valid confirmer signature enables the emergency action: no balance checks and no cache, so relative amount slots resolve to 0.
        // a signature that is not the confirmer's, malformed included, does not revert: the call runs with regular checks and the nonce is consumed
        bool _is_emergency_action = (signature.length > 0) && _verifyConfirmerWithNonce(ProtectorExtension(EXTENSION).getActionsHash(msg.data), signature);

        int256[] memory _cache = _newActionBalanceCache(); // Layout: [token prices | on-contract balances | protocol-held balances | aux balances]

        uint256 _accumulated_decrease_points = 0;
        bytes32 _negative_balance_hash_initial;
        if (!_is_emergency_action) {
            // Reading accumulated total decrease value if not expired
            if (block.timestamp < accumulated_total_decrease.last_decreased + ACCUMULATED_DECREASE_EXPIRY_SECONDS) {
                _accumulated_decrease_points = accumulated_total_decrease.accumulated_decrease_points;
            }

            // Checking sequencer is up
            if (SEQUENCER_FEED_ADDRESS != IChainlinkAggregator(address(0))) {
                _require(SEQUENCER_FEED_ADDRESS.latestAnswer() == 0, 51);
            }

            _loadAuxRates();

            // Taking snapshot of balances/asset values before operation
            (,,, _negative_balance_hash_initial) = _getMainTokenTotalBalanceWithTracking(false, _cache);
            _savePriceCacheToTransientStorage(_cache);
        }
        
        for (uint256 i = 0; i < actions.length; i++) {
            // Performing following action
            ActionType _action_type = _performAction(actions[i], _cache, _is_emergency_action);

            // If this is emergency action, skip balance checks
            if (_is_emergency_action) continue;

            (uint256 _decrease_points, bytes32 _negative_balance_hash) =
                _requireAllowedBalanceChange(_action_type, _cache, _negative_balance_hash_initial);
            _accumulated_decrease_points += _decrease_points;
            _negative_balance_hash_initial = _negative_balance_hash;
        }

        // Storing accumulated total decrease data
        if (!_is_emergency_action) {
            _require(_accumulated_decrease_points <= ACCUMULATED_DECREASE_LIMIT, 58);
            accumulated_total_decrease.last_decreased = uint40(block.timestamp);
            accumulated_total_decrease.accumulated_decrease_points = _accumulated_decrease_points;
        }
    }

    /// @notice Re-collects balances after an action and reverts if their change breaks the rule of the action type.
    /// @param action_type Action type returned by the reader.
    /// @param cache Price cache and balance snapshot from before the action; updated to the new balances.
    /// @param negative_balance_hash_initial Hash of debts from before the action.
    /// @return decrease_points Net loss of the action relative to the total balance after the action,
    ///         scale = POINTS_SCALE; zero without a net loss.
    /// @return negative_balance_hash Hash of debts after the action, the baseline for the next action.
    function _requireAllowedBalanceChange(ActionType action_type, int256[] memory cache, bytes32 negative_balance_hash_initial)
        internal returns (uint256 decrease_points, bytes32 negative_balance_hash)
    {
        // Re-collect balances after operation and get increase and decrease against the snapshot
        int256 _total_balance;
        uint256 _increase;
        uint256 _decrease;
        (_total_balance, _increase, _decrease, negative_balance_hash) = _getMainTokenTotalBalanceWithTracking(true, cache);
        _savePriceCacheToTransientStorage(cache);

        uint256 _balance_delta = uint256(_increase < _decrease ? _decrease - _increase : _increase - _decrease);

        // Checking allowed balance change
        uint8 _not_allowed_reason = 0;
        if (action_type == ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE) {
            if (_increase != 0 || _decrease != 0) _not_allowed_reason = 52;

        } else if (action_type == ActionType.ALLOWED_WITH_BALANCE_INCREASE) {
            if (_increase <= _decrease) _not_allowed_reason = 53;

        } else if (action_type == ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE) {
            if (_increase < _decrease) _not_allowed_reason = 54;

        } else if (action_type == ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE_AND_NEGATIVE_BALANCE_CHANGE) {
            if (_increase < _decrease || negative_balance_hash_initial != negative_balance_hash) _not_allowed_reason = 55;

        } else if (action_type == ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT ||
                   action_type == ActionType.ALLOWED_WITH_BALANCE_ROUNDING ||
                   action_type == ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT ||
                   action_type == ActionType.ALLOWED_WITH_CALLBACK_AND_BALANCE_DELTA_LIMIT)
        {
            if (action_type != ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT || _increase < _decrease) {
                if (_increase == 0) {
                    if (_decrease > _deltaFloor(cache)) _not_allowed_reason = 56;

                } else if (_decrease == 0) {
                    if (negative_balance_hash_initial != negative_balance_hash) _not_allowed_reason = 56;

                } else {
                    uint256 _max_relative_delta_points = action_type == ActionType.ALLOWED_WITH_BALANCE_ROUNDING ?
                                                            ACTION_BALANCE_ROUNDING_LIMIT : ACTION_BALANCE_DELTA_LIMIT;
                    uint256 _relative_delta_base = _increase > _decrease ? _increase : _decrease;
                    uint256 _max_relative_delta = _relative_delta_base * _max_relative_delta_points / POINTS_SCALE;

                    if (_balance_delta > _max_relative_delta && _balance_delta > _deltaFloor(cache)) {
                        _not_allowed_reason = 56;
                    }
                }
            }

        } else _require(false, 57); // action not allowed

        _require(_not_allowed_reason == 0, _not_allowed_reason);

        // Calculating decrease in points of total balance
        if (_increase < _decrease) decrease_points = _balance_delta * POINTS_SCALE / uint256(_total_balance);
    }

    /// @notice Common body of flash loan callbacks: runs performCallbackActions by a self-call.
    /// @dev Accepts only the callee armed by the current ALLOWED_WITH_CALLBACK_AND_BALANCE_DELTA_LIMIT action, and only
    ///      calldata of performCallbackActions.
    /// @param data Calldata of performCallbackActions.
    function _runFlashLoanCallback(bytes calldata data) private {
        address _callback_caller = address(uint160(TransientSlot.Uint256Slot.wrap(CALLBACK_CALLER_SLOT).tload()));
        _require(msg.sender == _callback_caller, 66); // caller is the pool armed for the current action
        _require(data.length >= 4 && bytes4(data[0:4]) == this.performCallbackActions.selector, 67);

        (bool _success, bytes memory _result) = address(this).call(data);
        if (!_success) revert(string(_result));
    }

    /// @notice Morpho flash loan callback: forwards data to performCallbackActions.
    /// @param data Calldata of performCallbackActions.
    function onMorphoFlashLoan(uint256, bytes calldata data) external {
        _runFlashLoanCallback(data);
    }

    /// @notice Aave flash loan callback: forwards params to performCallbackActions.
    /// @dev Accepts only loans initiated by the Protector itself.
    /// @param initiator Account that requested the loan, must be the Protector.
    /// @param params Calldata of performCallbackActions.
    /// @return Always true; a failure reverts.
    function executeOperation(
        address[] calldata,
        uint256[] calldata,
        uint256[] calldata,
        address initiator,
        bytes calldata params
    ) external returns (bool) {
        _require(initiator == address(this), 71); // a third party can name the Protector as receiver of its own loan while our slot is still armed to the same pool
        _runFlashLoanCallback(params);
        return true;
    }

    /// @notice Runs nested flash loan actions with a fresh balance snapshot and per-action checks in regular batches.
    /// @dev Callable only by the Protector itself. Nested actions can not set reader data or donate. Loss points of nested
    ///      actions are not added to the accumulated decrease.
    /// @param actions Nested actions to execute in order.
    function performCallbackActions(ProtocolAction[] calldata actions) external {
        _require(msg.sender == address(this), 68);

        bool _is_emergency_action = TransientSlot.Uint256Slot.wrap(CALLBACK_CALLER_SLOT).tload() >> 160 != 0;
        int256[] memory _cache = _newActionBalanceCache();
        bytes32 _negative_balance_hash;
        if (!_is_emergency_action) {
            (,,, _negative_balance_hash) = _getMainTokenTotalBalanceWithTracking(false, _cache);
        }

        for (uint256 i = 0; i < actions.length; i++) {
            _require(actions[i].contract_index != type(uint8).max && actions[i].donation_mt_amount == 0, 69);

            ActionType _action_type = _performAction(actions[i], _cache, _is_emergency_action);
            if (!_is_emergency_action) {
                (, _negative_balance_hash) = _requireAllowedBalanceChange(_action_type, _cache, _negative_balance_hash);
            }
        }
    }

    // --- Balance-related functions ---

    /// @notice Returns total strategy balance in main token equivalent.
    /// @dev Sums token balances of the contract (native token counted as WETH) and positions of active reader contracts,
    ///      minus their debts, plus aux tokens.
    /// @return total_mt_balance Sum in main token units.
    function getMainTokenTotalBalance() public view returns (int256 total_mt_balance) {
        (total_mt_balance,,,) = _getMainTokenTotalBalanceWithTracking(false, new int256[](TOKEN_COUNT));
    }

    /// @notice Returns total strategy balance in main token equivalent with tracking information.
    /// @param comparing True if balances are calculated and we are comparing them in second run.
    /// @param cache Token prices and, when comparing, the snapshot of balances taken before the operation. Prices read
    ///        here are written into this array; when it has the full batch layout (TOKEN_COUNT * 3 + aux count) the new
    ///        balances are written too and become the next snapshot. The caller sees both after the call.
    /// @return mt_balance Balance in main token units.
    /// @return increase Sum of per-token increases after operation in main token units.
    /// @return decrease Sum of per-token decreases after operation in main token units.
    /// @return negative_balance_hash hash of negative balances, used when comparing balances after actions
    function _getMainTokenTotalBalanceWithTracking(bool comparing, int256[] memory cache)
        internal view returns (int256 mt_balance, uint256 increase, uint256 decrease, bytes32 negative_balance_hash) 
    {
        uint256 _token_count = TOKEN_COUNT;
        // aggregating protocol-held amounts in native units: slots [0, TOKEN_COUNT) are strategy tokens,
        // slots [TOKEN_COUNT, TOKEN_COUNT + aux registry length) are aux tokens priced through the aux reader
        IERC20Extended[] memory _aux_tokens = getAuxTokensInfo(false);
        int256[] memory _temp_balances = new int256[](_token_count + _aux_tokens.length);

        for (uint8 i; i < READER_COUNT; i++) {
            IProtocolReaderV2 _reader = getProtocolReader(i);
            bytes32 _flags = _activeFlags(_reader);
            if (_flags == 0) continue;

            (IERC20Extended[] memory _tokens, uint256[] memory _amounts, bool[] memory _is_debt) =
                _reader.getTokenBalances(this, _flags);
            for (uint256 j = 0; j < _tokens.length; j++) {
                if (_amounts[j] == 0) continue;
                uint16 _slot = _resolveSlot(_tokens[j], _aux_tokens);
                int256 _amount = _toInt256(_amounts[j]);
                if (_is_debt[j]) {
                    negative_balance_hash = keccak256(abi.encodePacked(negative_balance_hash, _slot, _amount));
                    _amount = -_amount;
                }
                _temp_balances[_slot] += _amount;
            }
        }

        for (uint8 i; i < _token_count; i++) {
            TokenConfig memory _token = getToken(i);

            int256 _token_balance = _token.is_synthetic ? int256(0) : _toInt256(_token.token.balanceOf(address(this)));

            // native balance is counted as config.native_wrapper
            if (i == NATIVE_INDEX) _token_balance += _toInt256(address(this).balance);

            int256 _protocol_balance = _temp_balances[i];
            
            int256 _token_and_protocol_balance = _token_balance + _protocol_balance;
            bool _is_debt_balance = _token_and_protocol_balance < 0;
            uint256 _absolute_balance = uint256(_is_debt_balance ? -_token_and_protocol_balance : _token_and_protocol_balance);
            int256 _value = _toInt256(_convertToMainToken(i, _absolute_balance, _token, cache));
            mt_balance += _is_debt_balance ? -_value : _value;

            if (comparing) {
                int256 _previous_token_balance = cache[_token_count + i];
                if (_token_balance > _previous_token_balance) {
                    increase += _convertToMainToken(i, uint256(_token_balance - _previous_token_balance), _token, cache);
                } else if (_token_balance < _previous_token_balance) {
                    decrease += _convertToMainToken(i, uint256(_previous_token_balance - _token_balance), _token, cache);
                }

                int256 _prev_protocol_balance = cache[_token_count * 2 + i];
                if (_protocol_balance > _prev_protocol_balance) {
                    increase += uint256(_convertToMainToken(i, uint256(_protocol_balance - _prev_protocol_balance), _token, cache));
                } else if (_protocol_balance < _prev_protocol_balance) {
                    decrease += uint256(_convertToMainToken(i, uint256(_prev_protocol_balance - _protocol_balance), _token, cache));
                }
            }

            // caching amounts if needed
            if(cache.length == _token_count * 2 + _temp_balances.length) {
                cache[_token_count + i] = _token_balance;
                cache[_token_count * 2 + i] = _protocol_balance;
            }
        }

        for (uint256 i; i < _aux_tokens.length; i++) {
            int256 _aux_balance = _temp_balances[_token_count + i];
            int256 _prev_aux_balance = comparing ? cache[_token_count * 3 + i] : int256(0);
            if (_aux_balance != 0 || _prev_aux_balance != 0) {
                uint256 _aux_rate = getAuxRate(uint8(i));
                _require(_aux_rate != 0, 62);

                bool _is_debt_balance = _aux_balance < 0;
                uint256 _absolute_balance = uint256(_is_debt_balance ? -_aux_balance : _aux_balance);
                int256 _value = _toInt256(Math.mulDiv(_absolute_balance, _aux_rate, AUX_RATE_SCALE));
                mt_balance += _is_debt_balance ? -_value : _value;

                if (comparing) {
                    if (_aux_balance > _prev_aux_balance) {
                        increase += Math.mulDiv(uint256(_aux_balance - _prev_aux_balance), _aux_rate, AUX_RATE_SCALE);
                    } else if (_aux_balance < _prev_aux_balance) {
                        decrease += Math.mulDiv(uint256(_prev_aux_balance - _aux_balance), _aux_rate, AUX_RATE_SCALE);
                    }
                }
            }

            if(cache.length == _token_count * 2 + _temp_balances.length) {
                cache[_token_count * 3 + i] = _aux_balance;
            }
        }
    }

    /// @notice Maps a token address onto its accounting slot: a strategy token index, or TOKEN_COUNT plus
    ///         the aux registry index. Reverts when the reader reports a token the strategy cannot price.
    /// @param token Token reported by a reader.
    /// @param aux_tokens Aux tokens by aux index, from getAuxTokensInfo(false).
    /// @return Accounting slot of the token.
    function _resolveSlot(IERC20Extended token, IERC20Extended[] memory aux_tokens)
        internal view returns (uint16)
    {
        uint256 _token_count = TOKEN_COUNT;
        for (uint8 i; i < _token_count; i++) if (getToken(i).token == token) return i;
        for (uint256 i; i < aux_tokens.length; i++) {
            if (aux_tokens[i] == token) return uint16(_token_count + i);
        }
        _require(false, 64);
        return 0;
    }

    // --- Token conversion ---

    /// @notice Dust floor in main token units: the balance decrease that delta-limit actions tolerate regardless of the relative limit.
    /// @dev 1 unit, plus 2 units and the value of 1 unit for every non-main token with a loaded price, plus the aux floor pinned by _loadAuxRates.
    /// @param cache Price cache of the batch.
    /// @return floor Dust floor, in main token units.
    function _deltaFloor(int256[] memory cache) internal view returns (uint256 floor) {
        uint256 _token_count = TOKEN_COUNT;
        floor = 1;
        for (uint8 i; i < _token_count; i++) {
            if (i != MAIN_TOKEN_INDEX && cache[i] != 0) floor += 2 + _convertToMainToken(i, 1, getToken(i), cache);
        }
        floor += TransientSlot.Uint256Slot.wrap(AUX_FLOOR_SLOT).tload();
    }

    /// @notice Converts token amount into main-token units using cached price feeds.
    /// @dev The config.weth basket entry must have an ETH/USD feed to bridge ETH and USD prices. This is not checked on-chain.
    /// @param index Index of the token being converted.
    /// @param amount Token amount to convert.
    /// @param config Token configuration reference.
    /// @param cache Price cache: entry i holds the price of token i. Prices read from feeds are written into this
    ///        array, so the caller sees them after the call.
    /// @return Main-token denominated value.
    function _convertToMainToken(uint8 index, uint256 amount, TokenConfig memory config, int256[] memory cache)
        internal view returns (uint256) 
    {
        // cached: each immutable read is a separate PUSH32 in bytecode
        uint8 _main_token_index = MAIN_TOKEN_INDEX;
        bool _main_token_is_usd = MAIN_TOKEN_FEED_IS_USD_DENOMINATED;

        // skip converting from MAIN_TOKEN or 0 amount
        if (index == _main_token_index) return amount;
        if (amount == 0) return 0;

        // getting price from cache
        uint256 _token_price = _getCachedPrice(index, config.price_feed, config.heartbeat_minutes, cache);
        uint256 _main_token_price = _getCachedPrice(_main_token_index, MAIN_TOKEN_PRICE_FEED, MAIN_TOKEN_HEARTBEAT, cache);

        // calculating converted token amount
        uint256 _numerator = amount * _token_price;
        uint256 _denominator = _main_token_price;
        int256 _exponent = MAIN_TOKEN_SCALE_EXPONENT - int(uint(config.token_decimals + config.feed_decimals));

        // one denomination is USD and the other is ETH: bridge through the WETH price, direction depends on which side
        if (config.is_usd_denominated != _main_token_is_usd) {
            uint256 _weth_price = _getCachedPrice(WETH_INDEX, WETH_PRICE_FEED, WETH_HEARTBEAT, cache);
            int256 _weth_feed_decimals = WETH_FEED_DECIMALS;
            if (config.is_usd_denominated) {
                _denominator *= _weth_price;
                unchecked { _exponent += _weth_feed_decimals; }
            } else {
                _numerator *= _weth_price;
                unchecked { _exponent -= _weth_feed_decimals; }
            }
        }

        if (_exponent >= 0) {
            _numerator *= 10 ** uint256(_exponent);
        } else {
            _denominator *= 10 ** uint256(-_exponent);
        }

        return _numerator / _denominator;
    }

    /// @notice Retrieves a price from the memory cache, then from transient storage, and only then from a Chainlink feed.
    /// @dev Only positive prices are allowed as we are dealing only with ERC20 tokens; a non-positive or stale feed price reverts.
    /// @param token_index Index of the token whose price is read.
    /// @param feed Chainlink feed of the token.
    /// @param heartbeat_minutes Maximum staleness of the feed price, in minutes.
    /// @param cache Price cache: entry i holds the price of token i, negative once saved to transient storage. A price
    ///        read from the feed or transient storage is written into this array, so the caller sees it after the call.
    /// @return Price scaled by feed decimals, always positive.
    function _getCachedPrice(uint8 token_index, IChainlinkAggregator feed, uint16 heartbeat_minutes, int256[] memory cache) 
        internal view returns (uint256) 
    {
        int256 _cached_price = cache[token_index];
        if (_cached_price == 0) _cached_price = TransientSlot.Int256Slot.wrap(bytes1(token_index)).tload();
        if (_cached_price == 0) {
            (, int256 _price,, uint256 _updated_at,) = feed.latestRoundData();
            _require(_price > 0, 60);
            _require(block.timestamp < (_updated_at + uint256(heartbeat_minutes) * 60), 61);
            _cached_price = _price;
        }
        cache[token_index] = _cached_price;
        return uint256(_cached_price < 0 ? -_cached_price : _cached_price);
    }

    /// @notice Helper function to save Chainlink feed price to TransientStorage
    /// @dev We use minus sign to tell price was saved to Transient storage
    /// @param cache Price cache: positive entries are saved and negated.
    function _savePriceCacheToTransientStorage(int256[] memory cache) internal {
        uint8 _token_count = TOKEN_COUNT;
        for (uint8 i = 0; i < _token_count; i++) {
            if (cache[i] > 0) TransientSlot.Int256Slot.wrap(bytes1(i)).tstore(cache[i] = -cache[i]);
        }
    }

    /// @notice Loads rates of active aux indexes from the aux reader and pins them in transient storage for the transaction.
    /// @dev A rate pinned earlier is kept, zero rates are skipped. The aux floor (sum of 2 + rate / AUX_RATE_SCALE over pinned rates)
    ///      is pinned once per transaction.
    function _loadAuxRates() internal {
        if (AUX_READER == address(0)) return;
        bytes32 _flags = _activeFlags(IProtocolReaderV2(AUX_READER));
        if (_flags == 0) return;

        (uint8[] memory _indexes, uint256[] memory _rates) = IAuxRateReader(AUX_READER).getAuxRates(this, _flags);
        uint256 _floor;
        for (uint256 i = 0; i < _rates.length; i++) {
            uint8 _aux_index = _indexes[i];
            if (_rates[i] == 0) continue;
            TransientSlot.Uint256Slot _slot =
                TransientSlot.Uint256Slot.wrap(bytes32(uint256(AUX_RATE_SLOT) + _aux_index));
            uint256 _pinned = _slot.tload();
            if (_pinned == 0) _slot.tstore(_pinned = _rates[i]);
            _floor += 2 + _pinned / AUX_RATE_SCALE;
        }
        TransientSlot.Uint256Slot _floor_slot = TransientSlot.Uint256Slot.wrap(AUX_FLOOR_SLOT);
        if (_floor_slot.tload() == 0) _floor_slot.tstore(_floor);
    }

    /// @notice Returns the main token rate of an aux index, scale = AUX_RATE_SCALE: the pinned value, otherwise read from the
    ///         aux reader if the index is active, otherwise zero.
    /// @param aux_index Index in the aux registry.
    /// @return rate Main token base units per one aux token base unit, scale = AUX_RATE_SCALE.
    function getAuxRate(uint8 aux_index) public view returns (uint256 rate) {
        if (AUX_READER == address(0)) return 0;
        rate = TransientSlot.Uint256Slot.wrap(bytes32(uint256(AUX_RATE_SLOT) + aux_index)).tload();
        if (rate != 0) return rate;
        bytes32 _flags = _activeFlags(IProtocolReaderV2(AUX_READER));
        if (uint256(_flags) & (1 << aux_index) == 0) return 0;
        rate = IAuxRateReader(AUX_READER).getAuxRate(this, aux_index);
    }

    /// @notice Returns aux registry tokens by aux index: address(0) for inactive indexes; empty if aux pricing is off.
    /// @param with_synthetic Include synthetic aux tokens; otherwise their entries stay zero.
    /// @return Aux tokens by aux index.
    function getAuxTokensInfo(bool with_synthetic) public view returns (IERC20Extended[] memory) {
        if (AUX_READER == address(0)) return new IERC20Extended[](0);
        return IAuxRateReader(AUX_READER).getAuxTokens(_activeFlags(IProtocolReaderV2(AUX_READER)), with_synthetic);
    }

    /// @notice Returns current discount factor: how much main token per 1 LP token.
    /// @dev If LP supply = 0, returns 1.0 in `DISCOUNT_FACTOR_SCALE` scale.
    /// @return Discount factor value, scaled by `DISCOUNT_FACTOR_SCALE`.
    function getDiscountFactor() public view returns (uint256) {
        uint256 _lp_amount = _lpTokenTotalSupply();
        if (_lp_amount == 0) return DISCOUNT_FACTOR_SCALE; // no LP tokens => discount factor is 1
        int256 _mt_balance = getMainTokenTotalBalance();
        if (_mt_balance <= 0) return 0; // non-positive balance => discount factor is 0
        return uint256(_mt_balance) * DISCOUNT_FACTOR_SCALE / _lp_amount;
    }

    // --- Fee operations ---

    /// @notice Batch calculation and distribution of periodic HWM fees to users.
    /// @dev Charging is allowed no earlier than REGULAR_HWM_FEE_COOLDOWN after the user's last regular charge or entry.
    ///      A user still in cooldown reverts the whole batch. Usually run once a month. Reverts with E_26 during the action lock.
    /// @param user_addresses List of user addresses for recalculation.
    function chargeRegularHWMFees(address[] calldata user_addresses)
        external onlyPilotOrPlatform nonReentrant onlyActive onlyUnlocked
    {
        uint256 _total_lp_fees = 0;
        uint256 _discount_factor = getDiscountFactor();

        for (uint256 i = 0; i < user_addresses.length; i++) {
            address _user = user_addresses[i];
            _require(block.timestamp >= hwm_registry[_user].last_regular_update + REGULAR_HWM_FEE_COOLDOWN, 70);
            hwm_registry[_user].last_regular_update = uint40(block.timestamp);
            _total_lp_fees += _chargeHWMFeeAndUpdateHWM(_user, _discount_factor);
        }
        _distributeFees(_total_lp_fees);
        emit RegularHWMFeesDistributed(_total_lp_fees);
    }

    /// @notice Internal function for charging HWM fee to user.
    /// @dev Updates user's HWM if NAV exceeds HWM, burns LP tokens and returns fee amount.
    /// @param user Holder to charge.
    /// @param discount_factor Current discount factor, scale = DISCOUNT_FACTOR_SCALE.
    /// @return fee_lp_amount Amount of LP tokens charged as HWM fee.
    function _chargeHWMFeeAndUpdateHWM(address user, uint256 discount_factor) internal returns (uint256 fee_lp_amount) 
    {
        LpToken _lp_token = LP_TOKEN;
        uint256 _user_lp_balance = _lp_token.balanceOf(user);
        uint256 _nav = (_user_lp_balance * discount_factor) / DISCOUNT_FACTOR_SCALE;
        uint256 _hwm = hwm_registry[user].high_water_mark;

        if (_nav > _hwm) {
            fee_lp_amount = (user == pilot || user == platform) ? 0 : (_nav - _hwm) * HWM_FEE * DISCOUNT_FACTOR_SCALE / FEE_SCALE / discount_factor;
            if (fee_lp_amount > 0) {
                _lp_token.burnFrom(user, fee_lp_amount);
                emit HWMFeeCharged(user, fee_lp_amount, _nav);
            }
            hwm_registry[user].high_water_mark = _nav;
            emit HighWaterMarkUpdated(user, _hwm, _nav);
        }
    }

    /// @notice Distributes HWM and entry fees between Pilot and Platform according to HWM_FEE_PROPORTION.
    /// @param lp_fees LP to mint as fees, in LP decimals.
    function _distributeFees(uint256 lp_fees) internal {
        LpToken _lp_token = LP_TOKEN;
        uint256 _pilot_share = (lp_fees * HWM_FEE_PROPORTION) / FEE_SCALE;
        if (_pilot_share > 0) _lp_token.mint(pilot, _pilot_share);
        if (lp_fees > _pilot_share) _lp_token.mint(platform, lp_fees - _pilot_share);
    }

    // --- Helper functions ---

    /// @notice Encodes token and protocol configurations of one index into two bytes32 words for gas efficient storage in immutable slots
    /// @dev Layout: a = token (20 bytes) | token_decimals * 2 + is_synthetic | feed_decimals * 2 + is_usd_denominated |
    ///      high 10 bytes of the reader; b = price feed (20 bytes) | heartbeat_minutes (2 bytes) | low 10 bytes of the reader.
    ///      Token or reader fields stay zero when the index is beyond TOKEN_COUNT or READER_COUNT.
    /// @param config Constructor configuration.
    /// @param index Token and reader index, 0..15.
    /// @return a First word.
    /// @return b Second word.
    function _enc(Config memory config, uint8 index) internal view returns (bytes32 a, bytes32 b) {
        if(index < TOKEN_COUNT) {
            TokenConfig memory t = config.tokens[index];
            a = bytes32(abi.encodePacked(t.token, t.token_decimals * 2 + (t.is_synthetic ? 1 : 0), 
                            t.feed_decimals * 2 + (t.is_usd_denominated ? 1 : 0), bytes10(0)));
            b = bytes32(abi.encodePacked(t.price_feed, t.heartbeat_minutes, bytes10(0)));
        }
        if(index < READER_COUNT) {
            uint160 p = uint160(address(config.protocol_readers[index]));
            a |= bytes32(uint256(p >> 80));        // high 10 bytes -> low 10 bytes of a
            b |= bytes32(uint256(uint80(p)));      // low 10 bytes  -> low 10 bytes of b
        }
    }

    /// @notice Gets the two bytes32 words of an index from immutable slots
    /// @param i Index, 0..15; any larger index returns zero words.
    /// @return a First word, layout as in _enc.
    /// @return b Second word, layout as in _enc.
    function _getImmutableBytes(uint8 i) internal view returns (bytes32 a, bytes32 b) {
        (a, b) = i < 8 ? i <  4 ?  i <  2 ?  i == 1  ? (A1, B1) : (A0, B0) :
                                             i == 3  ? (A3, B3) : (A2, B2) :
                                   i <  6 ?  i == 5  ? (A5, B5) : (A4, B4) :
                                             i == 7  ? (A7, B7) : (A6, B6) :
                         i <  12 ? i <  10 ? i == 9  ? (A9, B9) : (A8, B8) :
                                             i == 11 ? (Ab, Bb) : (Aa, Ba) :
                                   i <  14 ? i == 13 ? (Ad, Bd) : (Ac, Bc) :
                                             i == 15 ? (Af, Bf) : i == 14 ? (Ae, Be) : (a, b);
    }

    /// @notice Returns token configuration by index.
    /// @param i Token index, below TOKEN_COUNT.
    /// @return Token configuration.
    function getToken(uint8 i) public view returns (TokenConfig memory) {
        _require(i < TOKEN_COUNT, 8);
        (bytes32 a, bytes32 b) = _getImmutableBytes(i);
        return TokenConfig({
            token: IERC20Extended(address(bytes20(a))),
            price_feed: IChainlinkAggregator(address(bytes20(b))),
            token_decimals: uint8(a[20] >> 1),
            is_synthetic: (a[20] & 0x01) > 0,
            feed_decimals: uint8(a[21] >> 1),
            is_usd_denominated: (a[21] & 0x01) > 0,
            heartbeat_minutes: (uint16(uint8(b[20])) << 8) | uint16(uint8(b[21]))
        });
    }

    /// @notice Returns protocol configuration by index.
    /// @param i Reader index, below READER_COUNT.
    /// @return Protocol reader.
    function getProtocolReader(uint8 i) public view returns (IProtocolReaderV2) {
        _require(i < READER_COUNT, 9);
        (bytes32 a, bytes32 b) = _getImmutableBytes(i);
        return IProtocolReaderV2(address(bytes20((a << 176) | (b << 176 >> 80))));
    }

    /// @notice Returns list of tokens in the strategy, optionally with prices and configs.
    /// @param with_prices Fill prices, scaled by feed decimals.
    /// @param with_config Fill token configs.
    /// @param no_synthetic Skip synthetic tokens: their entries stay zero, arrays keep the TOKEN_COUNT length.
    /// @return Tokens by token index.
    /// @return Prices by token index, empty unless requested.
    /// @return Token configs by token index, empty unless requested.
    function getTokensInfo(bool with_prices, bool with_config, bool no_synthetic) 
        public view returns (IERC20Extended[] memory, uint256[] memory, TokenConfig[] memory) 
    {
        uint256 _token_count = TOKEN_COUNT;
        IERC20Extended[] memory _tokens = new IERC20Extended[](_token_count);
        int256[] memory _cache = new int256[](with_prices ? _token_count : 0);
        uint256[] memory _prices = new uint256[](with_prices ? _tokens.length : 0);
        TokenConfig[] memory _configs = new TokenConfig[](with_config ? _token_count : 0);
        for (uint8 i = 0; i < _tokens.length; i++) {
            TokenConfig memory _config = getToken(i);
            if(no_synthetic && _config.is_synthetic) continue;
            _tokens[i] = _config.token;
            if (with_config) _configs[i] = _config;
            if (with_prices) _prices[i] = _getCachedPrice(i, _config.price_feed, _config.heartbeat_minutes, _cache);
        }
        return (_tokens, _prices, _configs);
    }

    /// @notice Converts an amount of the token with the given index into main token units at current prices.
    /// @param index Token index.
    /// @param amount Token amount, in token decimals.
    /// @return Value in main token units.
    function getMainTokenValue(uint8 index, uint256 amount) external view returns (uint256) {
        return _convertToMainToken(index, amount, getToken(index), new int256[](TOKEN_COUNT));
    }

    /// @notice Forwards unknown selectors by delegatecall to ProtectorExtension.
    fallback() external {
        address _extension = EXTENSION;
        assembly {
            calldatacopy(0, 0, calldatasize())
            let _success := delegatecall(gas(), _extension, 0, calldatasize(), 0, 0)
            returndatacopy(0, 0, returndatasize())
            if iszero(_success) { revert(0, returndatasize()) }
            return(0, returndatasize())
        }
    }

    /// @notice Accept native token transfers, used when interacting with DeFi protocols.
    receive() external payable {}

    /// @notice IERC721 receive callback needed for ERC721#SafeTransferFrom to work 
    /// @return Selector of onERC721Received, accepting any NFT.
    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return IERC721Receiver.onERC721Received.selector;
    }
}
