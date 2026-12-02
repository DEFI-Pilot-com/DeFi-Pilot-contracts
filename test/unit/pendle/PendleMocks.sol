// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {
    ApproxParams,
    LimitOrderData,
    TokenInput,
    TokenOutput
} from "../../../src/interfaces/pendle/IPActionSwapPTV3.sol";
import {ISYToken} from "../../../src/interfaces/pendle/ISYToken.sol";
import {MockToken} from "../../helpers/MockToken.sol";

contract MockPendleMarket {
    address public factory;
    uint256 public expiry = type(uint64).max;
    address internal sy;
    address internal pt;
    address internal yt;

    constructor(address marketFactory, address syToken, address ptToken, address ytToken) {
        factory = marketFactory;
        sy = syToken;
        pt = ptToken;
        yt = ytToken;
    }

    function setFactory(address marketFactory) external {
        factory = marketFactory;
    }

    function setTokens(address syToken, address ptToken, address ytToken) external {
        sy = syToken;
        pt = ptToken;
        yt = ytToken;
    }

    function readTokens() external view returns (address, address, address) {
        return (sy, pt, yt);
    }

    function setExpiry(uint256 marketExpiry) external {
        expiry = marketExpiry;
    }

    /// @dev PendleMarket: expired from the expiry timestamp on, MiniHelpers.isCurrentlyExpired.
    function isExpired() external view returns (bool) {
        return expiry <= block.timestamp;
    }
}

/// @dev EIP-5115 view surface: assetInfo, yieldToken, and previewDeposit / previewRedeem at a fixed ratio, the yield
///      token at yieldTokenPerShare and any other token as the asset at assetPerShare.
contract MockPendleSY {
    ISYToken.AssetType internal assetType;
    address internal asset;
    uint8 internal assetDecimals;
    address public yieldToken;
    uint256 public yieldTokenPerShare;
    uint256 public assetPerShare = 1e18;

    constructor(address assetToken, uint8 decimalsOfAsset, address yieldBearingToken, uint256 yieldPerShare) {
        asset = assetToken;
        assetDecimals = decimalsOfAsset;
        yieldToken = yieldBearingToken;
        yieldTokenPerShare = yieldPerShare;
    }

    function setAssetInfo(ISYToken.AssetType newAssetType, address assetToken) external {
        assetType = newAssetType;
        asset = assetToken;
    }

    function setYieldToken(address yieldBearingToken) external {
        yieldToken = yieldBearingToken;
    }

    function setYieldTokenPerShare(uint256 yieldPerShare) external {
        yieldTokenPerShare = yieldPerShare;
    }

    function setAssetPerShare(uint256 assetPerOneShare) external {
        assetPerShare = assetPerOneShare;
    }

    function assetInfo() external view returns (ISYToken.AssetType, address, uint8) {
        return (assetType, asset, assetDecimals);
    }

    function previewDeposit(address tokenIn, uint256 amountTokenToDeposit) external view returns (uint256) {
        return amountTokenToDeposit * 1e18 / (tokenIn == yieldToken ? yieldTokenPerShare : assetPerShare);
    }

    function previewRedeem(address tokenOut, uint256 amountSharesToRedeem) external view returns (uint256) {
        return amountSharesToRedeem * (tokenOut == yieldToken ? yieldTokenPerShare : assetPerShare) / 1e18;
    }
}

/// @dev Rates per (market, duration), 1e18 scale, as PendlePYLpOracle returns them; duration 0 is the spot rate.
contract MockPendleOracle {
    mapping(address => mapping(uint32 => uint256)) public ptToAssetRate;
    mapping(address => mapping(uint32 => uint256)) public ptToSyRate;
    bool internal increaseCardinalityRequired;
    bool internal oldestObservationSatisfied = true;

    function setPtToAssetRates(address market, uint256 spotRate, uint256 twapRate) external {
        ptToAssetRate[market][0] = spotRate;
        ptToAssetRate[market][900] = twapRate;
    }

    function setPtToSyRates(address market, uint256 spotRate, uint256 twapRate) external {
        ptToSyRate[market][0] = spotRate;
        ptToSyRate[market][900] = twapRate;
    }

    function setOracleState(bool cardinalityIncreaseRequired, bool oldestSatisfied) external {
        increaseCardinalityRequired = cardinalityIncreaseRequired;
        oldestObservationSatisfied = oldestSatisfied;
    }

    function getPtToAssetRate(address market, uint32 duration) external view returns (uint256) {
        return ptToAssetRate[market][duration];
    }

    function getPtToSyRate(address market, uint32 duration) external view returns (uint256) {
        return ptToSyRate[market][duration];
    }

    function getOracleState(address, uint32) external view returns (bool, uint16, bool) {
        return (increaseCardinalityRequired, 83, oldestObservationSatisfied);
    }
}

contract MockPendleMarketFactory {
    mapping(address => bool) public isValidMarket;

    function setValidMarket(address market, bool isValid) external {
        isValidMarket[market] = isValid;
    }
}

contract MockPendleGaugeController {
    mapping(address => bool) public isWhitelisted;

    function setWhitelisted(address market, bool whitelisted) external {
        isWhitelisted[market] = whitelisted;
    }
}

/// @dev Fills PT swaps and the PT redemption at a fixed price in token units per PT, 1e18 scale, minting the output
///      like the market or the YT would pay it, and reverts below the minimum output as the Pendle router does.
contract MockPendleRouter {
    uint256 public ptPrice;

    function setPtPrice(uint256 price) external {
        ptPrice = price;
    }

    function swapExactTokenForPt(
        address receiver,
        address market,
        uint256 minPtOut,
        ApproxParams calldata,
        TokenInput calldata input,
        LimitOrderData calldata
    ) external payable returns (uint256 netPtOut, uint256, uint256) {
        IERC20(input.tokenIn).transferFrom(msg.sender, address(this), input.netTokenIn);
        (, address pt,) = MockPendleMarket(market).readTokens();
        netPtOut = input.netTokenIn * 1e18 / ptPrice;
        require(netPtOut >= minPtOut, "Slippage: INSUFFICIENT_PT_OUT");
        MockToken(pt).mint(receiver, netPtOut);
    }

    function swapExactPtForToken(
        address receiver,
        address market,
        uint256 exactPtIn,
        TokenOutput calldata output,
        LimitOrderData calldata
    ) external returns (uint256 netTokenOut, uint256, uint256) {
        (, address pt,) = MockPendleMarket(market).readTokens();
        IERC20(pt).transferFrom(msg.sender, address(this), exactPtIn);
        netTokenOut = exactPtIn * ptPrice / 1e18;
        require(netTokenOut >= output.minTokenOut, "Slippage: INSUFFICIENT_TOKEN_OUT");
        MockToken(output.tokenOut).mint(receiver, netTokenOut);
    }

    /// @dev After expiry the router burns only PT (ActionBase._redeemPyToSy), taken here from the caller.
    function redeemPyToToken(address receiver, address yt, uint256 netPyIn, TokenOutput calldata output)
        external
        returns (uint256 netTokenOut, uint256)
    {
        IERC20(MockPendleYt(yt).PT()).transferFrom(msg.sender, address(this), netPyIn);
        netTokenOut = netPyIn * ptPrice / 1e18;
        require(netTokenOut >= output.minTokenOut, "Slippage: INSUFFICIENT_TOKEN_OUT");
        MockToken(output.tokenOut).mint(receiver, netTokenOut);
    }
}

contract MockPendleYt {
    address public PT;

    constructor(address principalToken) {
        PT = principalToken;
    }
}
