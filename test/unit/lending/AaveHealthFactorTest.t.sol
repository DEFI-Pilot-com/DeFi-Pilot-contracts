// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, Config, ProtectorV2} from "../../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IAavePool} from "../../../src/interfaces/aave/IAavePool.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {AaveLibrary} from "../../../src/protocolReaders/aaveLibrary.sol";
import {MockProtectorTestBase, ProtectorParams, MainTokenKind} from "../../helpers/MockProtectorTestBase.sol";
import {MockToken} from "../../helpers/MockToken.sol";

/// @dev Aave V3 Pool, its AddressesProvider and its oracle in one contract; the account data and the user
///      configuration are set by the test for the Protector, prices are in the 8-decimal base currency.
contract MockAaveHealthPool {
    mapping(address => IAavePool.ReserveData) internal reserves;
    mapping(address => uint256) public getAssetPrice;
    mapping(address => uint256) public getReserveNormalizedIncome;
    mapping(address => uint256) public getReserveNormalizedVariableDebt;
    address[] internal reservesList;
    uint256 internal revision;
    bool internal hasRevision;
    bool internal legacyEMode;
    uint256 internal userConfig;
    uint256 internal userEMode;
    uint16 internal categoryThreshold;
    uint128 internal categoryBitmap;
    address internal categoryPriceSource;
    uint256[6] internal accountData;

    function setReserve(address asset, uint16 id, uint256 threshold, uint256 decimals, address aToken) external {
        reserves[asset].configuration = (threshold << 16) | (decimals << 48);
        reserves[asset].id = id;
        reserves[asset].aTokenAddress = aToken;
        getReserveNormalizedIncome[asset] = 1e27;
        getReserveNormalizedVariableDebt[asset] = 1e27;
        reservesList.push(asset);
    }

    function setCategory(address asset, uint8 category) external {
        reserves[asset].configuration |= uint256(category) << 168;
    }

    function setPrice(address asset, uint256 price) external {
        getAssetPrice[asset] = price;
    }

    function setIndexes(address asset, uint256 income, uint256 variableDebt) external {
        getReserveNormalizedIncome[asset] = income;
        getReserveNormalizedVariableDebt[asset] = variableDebt;
    }

    function setRevision(bool exists, uint256 value) external {
        hasRevision = exists;
        revision = value;
    }

    function setUser(uint256 config, uint256 collateralBase, uint256 debtBase, uint256 threshold) external {
        userConfig = config;
        accountData = [collateralBase, debtBase, 0, threshold, 0, 0];
    }

    function setEMode(uint256 category, uint16 threshold, uint128 bitmap, bool legacy, address priceSource) external {
        userEMode = category;
        categoryThreshold = threshold;
        categoryBitmap = bitmap;
        legacyEMode = legacy;
        categoryPriceSource = priceSource;
    }

    function ADDRESSES_PROVIDER() external view returns (address) {
        return address(this);
    }

    function getPriceOracle() external view returns (address) {
        return address(this);
    }

    function POOL_REVISION() external view returns (uint256) {
        require(hasRevision);
        return revision;
    }

    function getUserEMode(address) external view returns (uint256) {
        return userEMode;
    }

    function getEModeCategoryCollateralConfig(uint8) external view returns (uint16, uint16, uint16) {
        require(!legacyEMode);
        return (0, categoryThreshold, 0);
    }

    function getEModeCategoryCollateralBitmap(uint8) external view returns (uint128) {
        return categoryBitmap;
    }

    function getEModeCategoryData(uint8) external view returns (IAavePool.EModeCategory memory category) {
        category.liquidationThreshold = categoryThreshold;
        category.priceSource = categoryPriceSource;
    }

    function getUserAccountData(address) external view returns (uint256, uint256, uint256, uint256, uint256, uint256) {
        return (accountData[0], accountData[1], accountData[2], accountData[3], accountData[4], accountData[5]);
    }

    function getUserConfiguration(address) external view returns (uint256) {
        return userConfig;
    }

    function getReserveData(address asset) external view returns (IAavePool.ReserveData memory) {
        return reserves[asset];
    }

    function getReservesList() external view returns (address[] memory) {
        return reservesList;
    }
}

/// @notice Health check of Aave borrow and withdraw calldata (minimum liquidation HF 1.05) on a mocked Pool. Expected
///         verdicts follow Aave V3 GenericLogic: HF = sum(collateral value x liquidation threshold) / debt value, the
///         eMode threshold (and, in the legacy eMode of v3.0-3.1, the category price) for assets of the user's
///         category; pools before revision 9 floor the average threshold, as getUserAccountData reports it.
///         Reserves: WETH id 0 at 2 000 USD (threshold 80 %), USDC id 1 at 1 USD (threshold 80.01 %), ZLT id 2 at
///         1 USD with a zero base threshold. The Protector is the pool's only user.
contract AaveHealthFactorTest is MockProtectorTestBase {
    uint8 internal constant AAVE_INDEX = 2;

    MockAaveHealthPool internal pool;
    ProdReader1 internal reader;
    MockToken internal zlt;
    MockToken internal aWeth;
    MockToken internal aUsdc;
    MockToken internal aZlt;

    uint256 internal constant WETH_COLLATERAL = 1 << 1;
    uint256 internal constant USDC_COLLATERAL = 1 << 3;
    uint256 internal constant ZLT_COLLATERAL = 1 << 5;
    uint256 internal constant USDC_BORROWED = 1 << 2;

    function setUp() public {
        ProtectorParams memory params;
        params.main_token_kind = MainTokenKind.USDC;
        params.max_mt_total_tvl = type(uint128).max;
        _deployTokens(params);
        zlt = new MockToken("Zero Threshold", "ZLT", 18, false);
        aWeth = new MockToken("Aave WETH", "aWETH", 18, false);
        aUsdc = new MockToken("Aave USDC", "aUSDC", 6, false);
        aZlt = new MockToken("Aave ZLT", "aZLT", 18, false);

        pool = new MockAaveHealthPool();
        pool.setReserve(address(weth), 0, 8000, 18, address(aWeth));
        pool.setReserve(address(usdc), 1, 8001, 6, address(aUsdc));
        pool.setReserve(address(zlt), 2, 0, 18, address(aZlt));
        pool.setPrice(address(weth), 2000e8);
        pool.setPrice(address(usdc), 1e8);
        pool.setPrice(address(zlt), 1e8);
        pool.setRevision(true, 11);

        reader = new ProdReader1(
            address(0), address(pool), address(0), address(0), address(0), address(0), address(0), address(0),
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
    }

    /// @dev 10 WETH at 2 000 USD, threshold 80 %: weighted collateral 16 000 USD, so HF 1.05 allows 15 238.0952 USDC.
    function test_Borrow_AllowedDownToHealthFactor105() external {
        aWeth.mint(address(protector), 10 ether);
        pool.setUser(WETH_COLLATERAL, 20_000e8, 0, 8000);

        _assertAllowed(_borrow(address(usdc), 15_238.09e6));
        _assertRefused(_borrow(address(usdc), 15_238.1e6));
        _assertRefused(_borrow(address(usdc), 15_600e6));
    }

    function test_Borrow_ExistingDebtCountsAgainstTheLimit() external {
        aWeth.mint(address(protector), 10 ether);
        pool.setUser(WETH_COLLATERAL | USDC_BORROWED, 20_000e8, 10_000e8, 8000);

        _assertAllowed(_borrow(address(usdc), 5238.09e6));
        _assertRefused(_borrow(address(usdc), 5238.1e6));
    }

    function test_Borrow_WithoutCollateralRefused() external {
        _assertRefused(_borrow(address(usdc), 1e6));
    }

    /// @dev Before revision 9 the pool reports the floored average threshold; the borrow check uses that report.
    function test_Borrow_LegacyRevisionUsesTheReportedAverageThreshold() external {
        pool.setRevision(true, 8);
        pool.setUser(WETH_COLLATERAL, 20_000e8, 0, 8000);

        _assertAllowed(_borrow(address(usdc), 15_238.09e6));
        _assertRefused(_borrow(address(usdc), 15_238.1e6));
    }

    function test_Borrow_PoolWithoutRevisionGetterTreatedAsLegacy() external {
        pool.setRevision(false, 0);
        pool.setUser(WETH_COLLATERAL, 20_000e8, 0, 8000);

        _assertAllowed(_borrow(address(usdc), 15_238.09e6));
        _assertRefused(_borrow(address(usdc), 15_238.1e6));
    }

    /// @dev eMode category 1 with threshold 93 %: weighted collateral 18 600 USD, limit 17 714.2857 USDC.
    function test_Borrow_EModeThresholdForCollateralInTheCategoryBitmap() external {
        aWeth.mint(address(protector), 10 ether);
        pool.setUser(WETH_COLLATERAL, 20_000e8, 0, 9300);
        pool.setEMode(1, 9300, 1 << 0, false, address(0));

        _assertAllowed(_borrow(address(usdc), 17_714.28e6));
        _assertRefused(_borrow(address(usdc), 17_714.29e6));
    }

    function test_Borrow_CollateralOutsideTheCategoryBitmapKeepsItsOwnThreshold() external {
        aWeth.mint(address(protector), 10 ether);
        pool.setUser(WETH_COLLATERAL, 20_000e8, 0, 8000);
        pool.setEMode(1, 9300, 1 << 1, false, address(0));

        _assertAllowed(_borrow(address(usdc), 15_238.09e6));
        _assertRefused(_borrow(address(usdc), 15_238.1e6));
    }

    /// @dev Legacy eMode (v3.0-3.1): WETH is in the category by its reserve configuration, so the debt is valued at
    ///      the category price 1 900 USD: 18 600 / 1.05 = 17 714.2857 USD = 9.32330827 WETH (8.857 at 2 000 USD).
    function test_Borrow_LegacyEModeDebtValuedAtTheCategoryPrice() external {
        address priceSource = makeAddr("eth usd source");
        pool.setPrice(priceSource, 1900e8);
        pool.setCategory(address(weth), 1);
        pool.setRevision(true, 3);
        pool.setUser(WETH_COLLATERAL, 20_000e8, 0, 9300);
        pool.setEMode(1, 9300, 0, true, priceSource);

        _assertAllowed(_borrow(address(weth), 9.3233 ether));
        _assertRefused(_borrow(address(weth), 9.3234 ether));
    }

    /// @dev Revision 9 still drops collateral with a zero base threshold, so ZLT backs nothing; from revision 10 the
    ///      eMode threshold 90 % applies to it: 1 000 USD x 0.9 / 1.05 = 857.14 USDC.
    function test_Borrow_ZeroBaseThresholdCollateralCountsOnlyFromRevision10() external {
        aZlt.mint(address(protector), 1000 ether);
        pool.setUser(ZLT_COLLATERAL, 1000e8, 0, 0);
        pool.setEMode(1, 9000, 1 << 2, false, address(0));

        pool.setRevision(true, 9);
        _assertRefused(_borrow(address(usdc), 1e6));

        pool.setRevision(true, 10);
        _assertAllowed(_borrow(address(usdc), 857.14e6));
        _assertRefused(_borrow(address(usdc), 857.15e6));
    }

    /// @dev 10 WETH, debt 10 000 USD: HF 1.05 needs 13 125 USD of collateral, 6.5625 WETH, so at most 3.4375 WETH out.
    function test_Withdraw_AllowedDownToHealthFactor105() external {
        aWeth.mint(address(protector), 10 ether);
        pool.setUser(WETH_COLLATERAL | USDC_BORROWED, 20_000e8, 10_000e8, 8000);

        _assertAllowed(_withdraw(address(weth), 3.4374 ether));
        _assertRefused(_withdraw(address(weth), 3.4376 ether));
        _assertRefused(_withdraw(address(weth), type(uint256).max));
        _assertRefused(_withdraw(address(weth), 11 ether));
    }

    function test_Withdraw_WithoutDebtAllowedInFull() external {
        aWeth.mint(address(protector), 10 ether);
        pool.setUser(WETH_COLLATERAL, 20_000e8, 0, 8000);

        _assertAllowed(_withdraw(address(weth), type(uint256).max));
        _assertAllowed(_withdraw(address(weth), 10 ether));
    }

    function test_Withdraw_SupplyNotUsedAsCollateralAllowedUnderDebt() external {
        aWeth.mint(address(protector), 10 ether);
        aUsdc.mint(address(protector), 1000e6);
        pool.setUser(WETH_COLLATERAL | USDC_BORROWED, 20_000e8, 15_000e8, 8000);

        _assertAllowed(_withdraw(address(usdc), type(uint256).max));
    }

    /// @dev Withdrawing exactly the balance leaves no rounding dust; the remaining USDC 1 000 x 80.01 % backs 762 USD.
    function test_Withdraw_WholeBalanceOfOneCollateralCheckedOnTheOthers() external {
        aWeth.mint(address(protector), 1 ether);
        aUsdc.mint(address(protector), 1000e6);
        pool.setUser(WETH_COLLATERAL | USDC_COLLATERAL | USDC_BORROWED, 3000e8, 762e8, 8000);

        _assertAllowed(_withdraw(address(weth), 1 ether));

        pool.setUser(WETH_COLLATERAL | USDC_COLLATERAL | USDC_BORROWED, 3000e8, 763e8, 8000);
        _assertRefused(_withdraw(address(weth), 1 ether));
    }

    /// @dev With income index 3 a partial withdrawal may burn 3 wei more than asked; the 1 wei left of a 2 wei balance
    ///      is then taken as nothing, and the check does not underflow.
    function test_Withdraw_RoundingLargerThanTheRemainderLeavesZero() external {
        aWeth.mint(address(protector), 2);
        aUsdc.mint(address(protector), 1000e6);
        pool.setIndexes(address(weth), 3e27, 1e27);
        pool.setUser(WETH_COLLATERAL | USDC_COLLATERAL | USDC_BORROWED, 1000e8, 100e8, 8001);
        _assertAllowed(_withdraw(address(weth), 1));

        pool.setUser(WETH_COLLATERAL | USDC_BORROWED, 0, 1, 8000);
        _assertRefused(_withdraw(address(weth), 1));
    }

    /// @dev WETH 2 000 USD at 80 % and USDC 999 USD at 80.01 % after the withdrawal: exact weighted collateral
    ///      2 399.3001 USD allows 2 285.0477 USD of debt; the floored average 80 % of v3.0-3.4 gives 2 399.2 USD and
    ///      2 284.9524. A debt of 2 285 USD therefore passes from revision 9 and fails before it.
    function test_Withdraw_ExactWeightedThresholdFromRevision9() external {
        aWeth.mint(address(protector), 1 ether);
        aUsdc.mint(address(protector), 1000e6);
        pool.setUser(WETH_COLLATERAL | USDC_COLLATERAL | USDC_BORROWED, 3000e8, 2285e8, 8000);

        _assertAllowed(_withdraw(address(usdc), 1e6));

        pool.setRevision(true, 8);
        _assertRefused(_withdraw(address(usdc), 1e6));
    }

    /// @dev Revision 9 skips the zero-threshold ZLT while revision 10 values it at the eMode threshold.
    function test_Withdraw_ZeroBaseThresholdCollateralSkippedBeforeRevision10() external {
        aWeth.mint(address(protector), 1 ether);
        aZlt.mint(address(protector), 1000 ether);
        pool.setUser(WETH_COLLATERAL | ZLT_COLLATERAL | USDC_BORROWED, 3000e8, 1000e8, 8000);
        pool.setEMode(1, 9000, 1 << 2, false, address(0));

        pool.setRevision(true, 9);
        _assertRefused(_withdraw(address(weth), 0.5 ether));

        pool.setRevision(true, 10);
        _assertAllowed(_withdraw(address(weth), 0.5 ether));
    }

    /// @dev Legacy eMode, WETH at the category price 1 900 USD and threshold 93 %: 9 WETH left (minus 1 wei) back
    ///      15 902.99 USD, so a debt of 15 145 USD passes (HF 1.05005) and 15 146 USD fails (HF 1.04998).
    function test_Withdraw_LegacyEModeUsesCategoryPriceAndThreshold() external {
        address priceSource = makeAddr("eth usd source");
        pool.setPrice(priceSource, 1900e8);
        pool.setCategory(address(weth), 1);
        pool.setRevision(true, 3);
        pool.setEMode(1, 9300, 0, true, priceSource);
        aWeth.mint(address(protector), 10 ether);

        pool.setUser(WETH_COLLATERAL | USDC_BORROWED, 19_000e8, 15_145e8, 9300);
        _assertAllowed(_withdraw(address(weth), 1 ether));

        pool.setUser(WETH_COLLATERAL | USDC_BORROWED, 19_000e8, 15_146e8, 9300);
        _assertRefused(_withdraw(address(weth), 1 ether));
    }

    /// @dev Legacy eMode without a price source keeps the oracle price 2 000 USD: 9 x 2 000 x 0.93 / 1.05 = 15 942.86.
    function test_Withdraw_LegacyEModeWithoutPriceSourceUsesTheAssetPrice() external {
        pool.setCategory(address(weth), 1);
        pool.setRevision(true, 3);
        pool.setEMode(1, 9300, 0, true, address(0));
        aWeth.mint(address(protector), 10 ether);

        pool.setUser(WETH_COLLATERAL | USDC_BORROWED, 20_000e8, 15_942e8, 9300);
        _assertAllowed(_withdraw(address(weth), 1 ether));

        pool.setUser(WETH_COLLATERAL | USDC_BORROWED, 20_000e8, 15_943e8, 9300);
        _assertRefused(_withdraw(address(weth), 1 ether));
    }

    /// @dev The reader cuts calldata shorter than a selector before routing; the library refuses it on its own too.
    function test_GetActionTypeByCalldata_CalldataShorterThanASelectorRefusedByTheLibrary() external view {
        (ActionType actionType, address callee,) =
            AaveLibrary.getActionTypeByCalldata(protector, hex"a415bc", address(pool));
        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, address(0));
    }

    function _borrow(address asset, uint256 amount) internal view returns (bytes memory) {
        return abi.encodeWithSignature(
            "borrow(address,uint256,uint256,uint16,address)", asset, amount, uint256(2), uint16(0), address(protector)
        );
    }

    function _withdraw(address asset, uint256 amount) internal view returns (bytes memory) {
        return abi.encodeWithSignature("withdraw(address,uint256,address)", asset, amount, address(protector));
    }

    function _assertAllowed(bytes memory data) internal view {
        (ActionType actionType, address callee,) = reader.getActionTypeByCalldata(protector, AAVE_INDEX, data);
        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING), "allowed");
        assertEq(callee, address(pool), "callee is the pool");
    }

    function _assertRefused(bytes memory data) internal view {
        (ActionType actionType,,) = reader.getActionTypeByCalldata(protector, AAVE_INDEX, data);
        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), "refused");
    }
}
