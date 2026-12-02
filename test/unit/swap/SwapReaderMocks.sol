// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ProtectorV2, ActionType} from "../../../src/ProtectorV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IAuxRateReader} from "../../../src/interfaces/IAuxRateReader.sol";
import {MockToken} from "../../helpers/MockToken.sol";

/// @notice WETH9-like wrapper: deposit wraps the sent value, withdraw unwraps.
contract MockWrappedNative is MockToken {
    constructor() MockToken("Wrapped Ether", "WETH", 18, false) {}

    function deposit() external payable {
        _mint(msg.sender, msg.value);
    }

    function withdraw(uint256 amount) external {
        _burn(msg.sender, amount);
        payable(msg.sender).transfer(amount);
    }
}

/// @notice Permit2 AllowanceTransfer semantics: per (owner, token, spender) amount and expiration, expiration 0 means
///         the current block, type(uint160).max is unlimited, tokens move by the owner's ERC20 allowance to Permit2.
contract MockPermit2 {
    struct PackedAllowance {
        uint160 amount;
        uint48 expiration;
    }

    mapping(address => mapping(address => mapping(address => PackedAllowance))) public allowance;

    function approve(address token, address spender, uint160 amount, uint48 expiration) external {
        allowance[msg.sender][token][spender] =
            PackedAllowance(amount, expiration == 0 ? uint48(block.timestamp) : expiration);
    }

    function transferFrom(address from, address to, uint160 amount, address token) external {
        PackedAllowance storage allowed = allowance[from][token][msg.sender];
        require(block.timestamp <= allowed.expiration, "AllowanceExpired");
        if (allowed.amount != type(uint160).max) {
            require(amount <= allowed.amount, "InsufficientAllowance");
            allowed.amount -= amount;
        }
        IERC20(token).transferFrom(from, to, amount);
    }
}

/// @notice Universal Router stand-in for V3_SWAP_EXACT_IN: pulls the input from the caller through Permit2 and mints
///         the preset output amount of the last path token to the recipient.
contract MockUniversalRouter {
    MockPermit2 public immutable permit2;
    uint256 public amountOut;
    uint256 public lastAmountIn;

    constructor(MockPermit2 permit2_) {
        permit2 = permit2_;
    }

    function setAmountOut(uint256 amount) external {
        amountOut = amount;
    }

    function execute(bytes calldata, bytes[] calldata inputs, uint256) external payable {
        (address recipient, uint256 amountIn,, bytes memory path,) =
            abi.decode(inputs[0], (address, uint256, uint256, bytes, bool));
        address tokenIn;
        address tokenOut;
        assembly {
            tokenIn := shr(96, mload(add(path, 32)))
            tokenOut := shr(96, mload(add(add(path, 12), mload(path))))
        }
        lastAmountIn = amountIn;
        permit2.transferFrom(msg.sender, address(this), uint160(amountIn), tokenIn);
        MockToken(tokenOut).mint(recipient, amountOut);
    }
}

/// @notice Reward source for both Merkl claim(users, tokens, amounts, proofs) and CometRewards claim(comet, src,
///         shouldAccrue): pays the configured reward and, when a skim is set, pulls that amount from the caller to the
///         skim receiver.
contract MockRewardsDistributor {
    MockToken public rewardToken;
    uint256 public rewardAmount;
    IERC20 public skimToken;
    uint256 public skimAmount;
    address public skimReceiver;

    function setReward(MockToken token, uint256 amount) external {
        rewardToken = token;
        rewardAmount = amount;
    }

    function setSkim(IERC20 token, uint256 amount, address receiver) external {
        skimToken = token;
        skimAmount = amount;
        skimReceiver = receiver;
    }

    function claim(
        address[] calldata users,
        address[] calldata tokens,
        uint256[] calldata amounts,
        bytes32[][] calldata
    ) external {
        for (uint256 i; i < users.length; i++) {
            MockToken(tokens[i]).mint(users[i], amounts[i]);
        }
        _skim();
    }

    function claim(address, address src, bool) external {
        rewardToken.mint(src, rewardAmount);
        _skim();
    }

    function _skim() internal {
        if (skimAmount > 0) skimToken.transferFrom(msg.sender, skimReceiver, skimAmount);
    }
}

/// @notice Aux registry with one token at aux index 0; the entry is zero until the index is activated.
contract MockAuxRegistry is IProtocolReaderV2, IAuxRateReader {
    IERC20Extended public immutable auxToken;

    constructor(IERC20Extended token) {
        auxToken = token;
    }

    function getAuxTokens(bytes32 flags, bool) external view returns (IERC20Extended[] memory tokens) {
        tokens = new IERC20Extended[](1);
        if (uint256(flags) & 1 != 0) tokens[0] = auxToken;
    }

    function getAuxRate(ProtectorV2, uint8) external pure returns (uint256) {
        return 1;
    }

    function getAuxRates(ProtectorV2, bytes32) external pure returns (uint8[] memory indexes, uint256[] memory rates) {
        indexes = new uint8[](0);
        rates = new uint256[](0);
    }

    function getTokenBalances(ProtectorV2, bytes32)
        external
        pure
        returns (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory is_debt)
    {
        tokens = new IERC20Extended[](0);
        amounts = new uint256[](0);
        is_debt = new bool[](0);
    }

    function getLibraryInfo() external pure returns (string[] memory info) {
        info = new string[](1);
        info[0] = "0 MockAuxRegistry";
    }

    function checkReaderData(ProtectorV2, uint8, bytes calldata) external pure returns (bool) {
        return true;
    }

    function getActionTypeBySelector(ProtectorV2, uint8, bytes4) external pure returns (ActionType, address, address) {
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    function getActionTypeByCalldata(ProtectorV2, uint8, bytes calldata)
        external
        pure
        returns (ActionType, address, address)
    {
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }
}
