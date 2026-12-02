// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, Config, ProtectorV2} from "../../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IComet} from "../../../src/interfaces/compound/IComet.sol";
import {AssetInfo} from "../../../src/interfaces/compound/IAssetList.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {MockProtectorTestBase, ProtectorParams, MainTokenKind} from "../../helpers/MockProtectorTestBase.sol";
import {MockToken} from "../../helpers/MockToken.sol";

/// @dev Comet surface of the health check; balances are those of the Protector, prices in Comet's 8 decimals.
contract MockHealthComet {
    address public baseToken;
    address public baseTokenPriceFeed = address(0xBA5E);
    uint64 public baseScale = 1e6;
    uint256 internal debt;
    uint256 internal supply;
    mapping(address => uint256) internal collateral;
    mapping(address => uint256) internal prices;
    mapping(address => bool) internal brokenFeed;
    AssetInfo[] internal assets;
    IComet.TotalsBasic internal totals;
    uint64 internal borrowRate;

    constructor(address base) {
        baseToken = base;
        prices[baseTokenPriceFeed] = 1e8;
        totals.baseBorrowIndex = 1e15;
        totals.lastAccrualTime = uint40(block.timestamp);
    }

    function addAsset(address asset, address feed, uint64 scale, uint64 liquidateCollateralFactor, uint256 price)
        external
    {
        AssetInfo memory info;
        info.offset = uint8(assets.length);
        info.asset = asset;
        info.priceFeed = feed;
        info.scale = scale;
        info.liquidateCollateralFactor = liquidateCollateralFactor;
        assets.push(info);
        prices[feed] = price;
    }

    function setAccount(uint256 supplied, uint256 borrowed) external {
        supply = supplied;
        debt = borrowed;
    }

    function setCollateral(address asset, uint256 amount) external {
        collateral[asset] = amount;
    }

    function setBrokenFeed(address feed) external {
        brokenFeed[feed] = true;
    }

    function setIndex(uint64 index, uint40 lastAccrualTime, uint64 rate) external {
        totals.baseBorrowIndex = index;
        totals.lastAccrualTime = lastAccrualTime;
        borrowRate = rate;
    }

    function collateralBalanceOf(address, address asset) external view returns (uint128) {
        return uint128(collateral[asset]);
    }

    function borrowBalanceOf(address) external view returns (uint256) {
        return debt;
    }

    function balanceOf(address) external view returns (uint256) {
        return supply;
    }

    function totalsBasic() external view returns (IComet.TotalsBasic memory) {
        return totals;
    }

    function getUtilization() external pure returns (uint256) {
        return 0.9e18;
    }

    function getBorrowRate(uint256 utilization) external view returns (uint64) {
        require(utilization == 0.9e18);
        return borrowRate;
    }

    function numAssets() external view returns (uint8) {
        return uint8(assets.length);
    }

    function getAssetInfo(uint8 i) external view returns (AssetInfo memory) {
        return assets[i];
    }

    function getPrice(address feed) external view returns (uint256) {
        require(!brokenFeed[feed], "feed down");
        return prices[feed];
    }
}

/// @notice Health check of Comet withdraw calldata (minimum liquidation HF 1.05) on a mocked Comet. Expected verdicts
///         follow Comet.isLiquidatable: sum(collateral x price / scale x liquidateCollateralFactor) against
///         borrowBalanceOf x base price / baseScale; a base withdrawal beyond the supply opens a borrow whose
///         principal Comet rounds up at the index accrued to the block (Comet.principalValueBorrow).
///         USDC is the base token at 1 USD; WETH is collateral at 2 000 USD with a factor of 0.85.
contract CompoundCometHealthFactorTest is MockProtectorTestBase {
    uint8 internal constant COMET_INDEX = 13;

    MockHealthComet internal comet;
    ProdReader1 internal reader;
    address internal wethFeed2 = address(0xE7);

    function setUp() public {
        ProtectorParams memory params;
        params.main_token_kind = MainTokenKind.USDC;
        params.max_mt_total_tvl = type(uint128).max;
        _deployTokens(params);
        reader = new ProdReader1(
            address(0), address(0), address(0), address(0), address(0), address(0), address(0), address(0),
            address(0), address(0), address(0), address(0), address(0), address(0), address(0), address(0),
            address(0), address(0), address(0), address(0), address(0), address(0), address(0), address(0),
            address(0), address(0), address(0), address(0), address(0)
        );
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(reader));
        bytes32[] memory permissions = new bytes32[](1);
        permissions[0] = bytes32(type(uint256).max);
        Config memory config = _buildConfig(params, readers, permissions);
        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);

        comet = new MockHealthComet(address(usdc));
        comet.addAsset(address(weth), wethFeed2, 1e18, 0.85e18, 2000e8);
        vm.mockCall(
            address(protector),
            abi.encodeCall(protector.reader_data, (IProtocolReaderV2(address(reader)), COMET_INDEX)),
            abi.encode(abi.encode(address(comet)))
        );
    }

    /// @dev 10 WETH back 17 000 USD at the liquidation factor: HF 1.05 allows 16 190.4762 USDC of debt.
    function test_WithdrawBase_BorrowAllowedDownToHealthFactor105() external {
        comet.setCollateral(address(weth), 10 ether);

        _assertAllowed(_withdraw(address(usdc), 16_190.47e6));
        _assertRefused(_withdraw(address(usdc), 16_190.48e6));
    }

    function test_WithdrawBase_OnlyTheAmountBeyondTheSupplyIsBorrowed() external {
        comet.setCollateral(address(weth), 10 ether);
        comet.setAccount(1000e6, 0);

        _assertAllowed(_withdraw(address(usdc), 17_190.47e6));
        _assertRefused(_withdraw(address(usdc), 17_190.48e6));
    }

    function test_WithdrawBase_WithinTheSupplyAllowedWithoutCollateral() external {
        comet.setAccount(1000e6, 0);

        _assertAllowed(_withdraw(address(usdc), 1000e6));
        _assertAllowed(_withdraw(address(usdc), type(uint256).max));
        _assertRefused(_withdraw(address(usdc), 1000e6 + 1));
    }

    function test_WithdrawBase_ExistingDebtCountsAgainstTheLimit() external {
        comet.setCollateral(address(weth), 10 ether);
        comet.setAccount(0, 10_000e6);

        _assertAllowed(_withdraw(address(usdc), 6190.47e6));
        _assertRefused(_withdraw(address(usdc), 6190.48e6));
    }

    /// @dev 10 WETH at 1 250 USD and factor 0.84 back exactly 10 500 USD, so HF 1.05 allows exactly 10 000 USDC.
    ///      At index 3 Comet stores ceil(10 000 USDC / 3) of principal, worth 2 wei more than asked.
    function test_WithdrawBase_PrincipalRoundedUpAtTheBorrowIndex() external {
        comet = new MockHealthComet(address(usdc));
        comet.addAsset(address(weth), wethFeed2, 1e18, 0.84e18, 1250e8);
        comet.setCollateral(address(weth), 10 ether);
        _mockSlot(address(comet));
        _assertAllowed(_withdraw(address(usdc), 10_000e6));

        comet.setIndex(3e15, uint40(block.timestamp), 0);
        _assertRefused(_withdraw(address(usdc), 10_000e6));
        _assertAllowed(_withdraw(address(usdc), 10_000e6 - 1));
    }

    /// @dev Stored index 1, rate 2e15 per second over 1 000 seconds: Comet accrues the index to 3 before the
    ///      withdrawal, and the principal is rounded at 3.
    function test_WithdrawBase_IndexAccruedToTheBlockBeforeRounding() external {
        comet = new MockHealthComet(address(usdc));
        comet.addAsset(address(weth), wethFeed2, 1e18, 0.84e18, 1250e8);
        comet.setCollateral(address(weth), 10 ether);
        _mockSlot(address(comet));
        vm.warp(block.timestamp + 1000);
        comet.setIndex(1e15, uint40(block.timestamp - 1000), 2e15);

        _assertRefused(_withdraw(address(usdc), 10_000e6));
        _assertAllowed(_withdraw(address(usdc), 10_000e6 - 1));
    }

    /// @dev Debt 10 000 USDC needs 10 500 / (2 000 x 0.85) = 6.17647 WETH, so at most 3.82353 WETH can leave.
    function test_WithdrawCollateral_AllowedDownToHealthFactor105() external {
        comet.setCollateral(address(weth), 10 ether);
        comet.setAccount(0, 10_000e6);

        _assertAllowed(_withdraw(address(weth), 3.8235 ether));
        _assertRefused(_withdraw(address(weth), 3.8236 ether));
        _assertRefused(_withdraw(address(weth), 10 ether + 1));
    }

    function test_WithdrawCollateral_WithoutDebtAllowedInFull() external {
        comet.setCollateral(address(weth), 10 ether);

        _assertAllowed(_withdraw(address(weth), 10 ether));
    }

    function test_Supply_NotHealthChecked() external {
        comet.setAccount(0, 1_000_000e6);

        _assertAllowed(abi.encodeWithSignature("supply(address,uint256)", address(weth), 1 ether));
    }

    /// @dev Collateral with a zero factor, or with no balance left, backs nothing, and its feed is not read.
    function test_WithdrawBase_UnusedCollateralFeedsAreNotRead() external {
        MockToken arb = new MockToken("Arbitrum", "ARB", 18, false);
        MockToken wbtc = new MockToken("Wrapped BTC", "WBTC", 8, false);
        comet.addAsset(address(arb), address(0xA4B), 1e18, 0, 1e8);
        comet.addAsset(address(wbtc), address(0xB7C), 1e8, 0.8e18, 60_000e8);
        comet.setBrokenFeed(address(0xA4B));
        comet.setBrokenFeed(address(0xB7C));
        comet.setCollateral(address(arb), 1_000_000 ether);
        comet.setCollateral(address(weth), 10 ether);

        _assertAllowed(_withdraw(address(usdc), 16_190.47e6));
        _assertRefused(_withdraw(address(usdc), 16_190.48e6));
    }

    /// @dev All of the WETH leaves, so its broken feed is not read; 1 WBTC at 60 000 USD and factor 0.8 backs
    ///      48 000 USD, enough for 45 714.29 USDC of debt.
    function test_WithdrawCollateral_WholeBalanceLeavesItsFeedUnread() external {
        MockToken wbtc = new MockToken("Wrapped BTC", "WBTC", 8, false);
        comet.addAsset(address(wbtc), address(0xB7C), 1e8, 0.8e18, 60_000e8);
        comet.setCollateral(address(wbtc), 1e8);
        comet.setCollateral(address(weth), 10 ether);
        comet.setBrokenFeed(wethFeed2);

        comet.setAccount(0, 45_714e6);
        _assertAllowed(_withdraw(address(weth), 10 ether));

        comet.setAccount(0, 45_715e6);
        _assertRefused(_withdraw(address(weth), 10 ether));
    }

    function _mockSlot(address target) internal {
        vm.mockCall(
            address(protector),
            abi.encodeCall(protector.reader_data, (IProtocolReaderV2(address(reader)), COMET_INDEX)),
            abi.encode(abi.encode(target))
        );
    }

    function _withdraw(address asset, uint256 amount) internal pure returns (bytes memory) {
        return abi.encodeWithSignature("withdraw(address,uint256)", asset, amount);
    }

    function _assertAllowed(bytes memory data) internal view {
        (ActionType actionType, address callee,) = reader.getActionTypeByCalldata(protector, COMET_INDEX, data);
        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING), "allowed");
        assertEq(callee, address(comet), "callee is the comet");
    }

    function _assertRefused(bytes memory data) internal view {
        (ActionType actionType,,) = reader.getActionTypeByCalldata(protector, COMET_INDEX, data);
        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), "refused");
    }
}
