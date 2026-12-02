// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, Config, ProtectorV2} from "../../../src/ProtectorV2.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IEVC} from "../../../src/interfaces/euler/IEVC.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {EulerLendLibrary} from "../../../src/protocolReaders/eulerLendLibrary.sol";
import {MockProtectorTestBase, ProtectorParams, MainTokenKind} from "../../helpers/MockProtectorTestBase.sol";
import {MockToken} from "../../helpers/MockToken.sol";

/// @dev EVK vault surface of the health check; etched at allow-listed addresses, so its state is set per address.
contract MockHealthEVault {
    address public asset;
    address public oracle;
    address public unitOfAccount;
    uint256 public totalAssets;
    uint256 public totalSupply;
    uint256 public cash;
    mapping(address => uint256) public debtOf;
    mapping(address => uint256) public balanceOf;
    mapping(address => uint16) public LTVLiquidation;

    function setUp(address asset_, address oracle_, address unit, uint256 assets, uint256 shares, uint256 cash_)
        external
    {
        asset = asset_;
        oracle = oracle_;
        unitOfAccount = unit;
        totalAssets = assets;
        totalSupply = shares;
        cash = cash_;
    }

    function setAccount(address account, uint256 shares, uint256 debt) external {
        balanceOf[account] = shares;
        debtOf[account] = debt;
    }

    function setLtv(address collateral, uint16 ltv) external {
        LTVLiquidation[collateral] = ltv;
    }
}

contract MockHealthEVC {
    address[] internal controllers;
    address[] internal collaterals;

    function setAccount(address[] memory controllers_, address[] memory collaterals_) external {
        controllers = controllers_;
        collaterals = collaterals_;
    }

    function getControllers(address) external view returns (address[] memory) {
        return controllers;
    }

    function getCollaterals(address) external view returns (address[] memory) {
        return collaterals;
    }
}

/// @dev getQuote(amount, base, quote) = amount x rate(base) / 1e18, whatever the quote.
contract MockHealthOracle {
    mapping(address => uint256) internal rates;
    bool internal broken;

    function setRate(address base, uint256 rate) external {
        rates[base] = rate;
    }

    function setBroken() external {
        broken = true;
    }

    function getQuote(uint256 amount, address base, address) external view returns (uint256) {
        require(!broken, "oracle down");
        return amount * rates[base] / 1e18;
    }
}

/// @notice Health check of Euler EVC batches (minimum liquidation HF 1.05) on mocked EVK vaults on Ethereum. Expected
///         verdicts follow EVK's liquidation liquidity: sum over enabled collaterals of
///         getQuote(shares, collateral, unitOfAccount) x LTVLiquidation / 1e4 against getQuote(debt, asset,
///         unitOfAccount), the debt taken as is when the asset is the unit of account; the batch is applied first with
///         EVK conversions (virtual deposit 1e6, deposit and redeem round down, withdraw rounds shares up).
///         Collateral vault COLL (supply list, WETH at 2 000 USD a share) and controller vault DEBT (borrow list,
///         USDC) take an 85 % liquidation LTV for COLL.
contract EulerLendHealthFactorTest is MockProtectorTestBase {
    uint8 internal constant EULER_INDEX = 209;
    address internal constant COLL = 0xE1d2a34e34039711a655aC06Bc1dba6F7ab786B3;
    address internal constant COLL2 = 0x4BC68f0CC010A0BedA0E3f63CfBEcDee5Ad55A18;
    address internal constant DEBT = 0xAB2726DAf820Aa9270D14Db9B18c8d187cbF2f30;
    address internal constant DEBT2 = 0xba98fC35C9dfd69178AD5dcE9FA29c64554783b5;
    address internal constant USD = address(840);

    ProdReader2 internal reader;
    MockHealthEVC internal evc;
    MockHealthOracle internal oracle;

    function setUp() public {
        vm.chainId(1);
        ProtectorParams memory params;
        params.main_token_kind = MainTokenKind.USDC;
        params.max_mt_total_tvl = type(uint128).max;
        _deployTokens(params);
        evc = new MockHealthEVC();
        oracle = new MockHealthOracle();
        reader = new ProdReader2(
            address(0), address(0), address(0), address(0), address(0), address(0), address(0), address(0),
            address(0), address(0), address(0), address(0), address(0), address(0), address(0), address(0),
            address(evc), address(0), address(0), address(0), address(0), address(0), address(0)
        );
        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(reader));
        bytes32[] memory permissions = new bytes32[](1);
        permissions[0] = bytes32(type(uint256).max);
        Config memory config = _buildConfig(params, readers, permissions);
        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);

        address vaultCode = address(new MockHealthEVault());
        vm.etch(COLL, vaultCode.code);
        vm.etch(COLL2, vaultCode.code);
        vm.etch(DEBT, vaultCode.code);
        vm.etch(DEBT2, vaultCode.code);
        MockHealthEVault(COLL).setUp(address(weth), address(oracle), USD, 100 ether, 100 ether, 100 ether);
        MockHealthEVault(COLL2).setUp(address(weth), address(oracle), USD, 100 ether, 100 ether, 100 ether);
        MockHealthEVault(DEBT).setUp(address(usdc), address(oracle), USD, 1_000_000e6, 1_000_000e6, 100_000e6);
        MockHealthEVault(DEBT2).setUp(address(usdc), address(oracle), USD, 1_000_000e6, 1_000_000e6, 100_000e6);
        MockHealthEVault(DEBT).setLtv(COLL, 8500);
        MockHealthEVault(DEBT2).setLtv(COLL, 8500);
        oracle.setRate(COLL, 2000e18);
        oracle.setRate(COLL2, 2000e18);
        oracle.setRate(address(usdc), 1e30);
        MockHealthEVault(COLL).setAccount(address(protector), 10 ether, 0);
    }

    function test_AllowLists_NewVaultsListedOnEthereumBaseAndArbitrum() external pure {
        address[] memory ethereum = EulerLendLibrary.getAllowedSupplyVaults(1);
        address[] memory base = EulerLendLibrary.getAllowedSupplyVaults(8453);
        address[] memory arbitrum = EulerLendLibrary.getAllowedSupplyVaults(42161);
        assertEq(ethereum.length, 21);
        assertEq(ethereum[19], 0x313603FA690301b0CaeEf8069c065862f9162162);
        assertEq(ethereum[20], 0xD8b27CF359b7D15710a5BE299AF6e7Bf904984C2);
        assertEq(base.length, 10);
        assertEq(base[9], 0x882018411Bc4A020A879CEE183441fC9fa5D7f8B);
        assertEq(arbitrum.length, 2);
        assertEq(arbitrum[1], 0x44C10DA836d2aBe881b77bbB0b3DCE5f85C0C1Cc);
        assertEq(EulerLendLibrary.getAllowedSupplyVaults(10).length, 0);
    }

    /// @dev 10 COLL shares back 20 000 x 0.85 = 17 000 USD, so HF 1.05 allows 16 190.4762 USDC of debt.
    function test_Borrow_AllowedDownToHealthFactor105() external {
        _slot(DEBT);
        evc.setAccount(_list(DEBT), _list(COLL));

        _assertAllowed(_batch(_borrow(16_190.47e6)));
        _assertRefused(_batch(_borrow(16_190.48e6)));
    }

    function test_Borrow_ControllerAndCollateralEnabledInTheSameBatch() external {
        _slot(DEBT);
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](3);
        items[0] = _evcItem(abi.encodeCall(IEVC.enableCollateral, (address(protector), COLL)));
        items[1] = _evcItem(abi.encodeCall(IEVC.enableController, (address(protector), DEBT)));
        items[2] = _borrow(16_190.47e6);
        _assertAllowed(items);

        items[2] = _borrow(16_190.48e6);
        _assertRefused(items);
    }

    function test_Borrow_CollateralEnabledTwiceCountedOnce() external {
        _slot(DEBT);
        evc.setAccount(_list(DEBT), _list(COLL));
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](2);
        items[0] = _evcItem(abi.encodeCall(IEVC.enableCollateral, (address(protector), COLL)));
        items[1] = _borrow(16_190.48e6);

        _assertRefused(items);
    }

    function test_Borrow_WithoutControllerRefused() external {
        _slot(DEBT);
        evc.setAccount(new address[](0), _list(COLL));

        _assertRefused(_batch(_borrow(1)));
    }

    function test_Borrow_SecondControllerRefused() external {
        _slot(DEBT);
        evc.setAccount(_list(DEBT2), _list(COLL));
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](2);
        items[0] = _evcItem(abi.encodeCall(IEVC.enableController, (address(protector), DEBT)));
        items[1] = _borrow(1);
        _assertRefused(items);

        address[] memory two = new address[](2);
        two[0] = DEBT;
        two[1] = DEBT2;
        evc.setAccount(two, _list(COLL));
        _assertRefused(_batch(_borrow(1)));
    }

    function test_Borrow_MaxTakesTheVaultCashAndMoreThanCashRefused() external {
        _slot(DEBT);
        evc.setAccount(_list(DEBT), _list(COLL));
        MockHealthEVault(DEBT).setUp(address(usdc), address(oracle), USD, 1_000_000e6, 1_000_000e6, 16_190e6);

        _assertAllowed(_batch(_borrow(type(uint256).max)));
        _assertRefused(_batch(_borrow(16_190e6 + 1)));

        MockHealthEVault(DEBT).setUp(address(usdc), address(oracle), USD, 1_000_000e6, 1_000_000e6, 16_191e6);
        _assertRefused(_batch(_borrow(type(uint256).max)));
    }

    /// @dev Borrow 20 000 and repay 4 000 USDC in one batch: 16 000 USDC of debt remain, under the limit.
    function test_Borrow_RepaidInTheSameBatchJudgedOnTheNetDebt() external {
        _slot(DEBT);
        evc.setAccount(_list(DEBT), _list(COLL));
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](2);
        items[0] = _borrow(20_000e6);
        items[1] = _vaultItem(abi.encodeWithSignature("repay(uint256,address)", 4000e6, address(protector)));
        _assertAllowed(items);

        items[1] = _vaultItem(abi.encodeWithSignature("repay(uint256,address)", 3000e6, address(protector)));
        _assertRefused(items);
    }

    function test_Repay_MoreThanTheDebtRefused() external {
        _slot(DEBT);
        evc.setAccount(_list(DEBT), _list(COLL));
        MockHealthEVault(DEBT).setAccount(address(protector), 0, 1000e6);
        usdc.mint(address(protector), 1100e6);
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](2);
        items[0] = _borrow(1);

        items[1] = _vaultItem(abi.encodeWithSignature("repay(uint256,address)", 1000e6 + 2, address(protector)));
        _assertRefused(items);

        items[1] = _vaultItem(abi.encodeWithSignature("repay(uint256,address)", type(uint256).max, address(protector)));
        _assertAllowed(items);
    }

    function test_Repay_MaxBeyondTheWalletRefused() external {
        _slot(DEBT);
        evc.setAccount(_list(DEBT), _list(COLL));
        MockHealthEVault(DEBT).setAccount(address(protector), 0, 1000e6);
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](2);
        items[0] = _borrow(1);
        items[1] = _vaultItem(abi.encodeWithSignature("repay(uint256,address)", type(uint256).max, address(protector)));

        _assertRefused(items);
    }

    /// @dev A batch that ends with the debt it started with is not judged: a broken oracle does not block it.
    function test_Borrow_BatchThatDoesNotRaiseTheDebtNeedsNoOracle() external {
        _slot(DEBT);
        evc.setAccount(_list(DEBT), _list(COLL));
        MockHealthEVault(DEBT).setAccount(address(protector), 0, 100_000e6);
        usdc.mint(address(protector), 1000e6);
        oracle.setBroken();
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](2);
        items[0] = _borrow(1000e6);
        items[1] = _vaultItem(abi.encodeWithSignature("repay(uint256,address)", 1000e6, address(protector)));

        _assertAllowed(items);
    }

    function test_DisableController_UnderDebtRefusedAndAfterFullRepayAllowed() external {
        _slot(DEBT);
        evc.setAccount(_list(DEBT), _list(COLL));
        usdc.mint(address(protector), 10e6);
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](2);
        items[0] = _borrow(1);
        items[1] = _vaultItem(abi.encodeWithSignature("disableController()"));
        _assertRefused(items);

        items = new IEVC.BatchItem[](3);
        items[0] = _borrow(1);
        items[1] = _vaultItem(abi.encodeWithSignature("repay(uint256,address)", type(uint256).max, address(protector)));
        items[2] = _vaultItem(abi.encodeWithSignature("disableController()"));
        _assertAllowed(items);
    }

    /// @dev Debt 10 000 USDC needs 10 500 / (2 000 x 0.85) = 6.17647 COLL shares, so at most 3.82353 can leave.
    ///      COLL2, enabled but without a liquidation LTV at the controller, backs nothing.
    function test_Withdraw_AllowedDownToHealthFactor105() external {
        _slot(COLL);
        evc.setAccount(_list(DEBT), _list2(COLL, COLL2));
        MockHealthEVault(COLL2).setAccount(address(protector), 2 ether, 0);
        MockHealthEVault(DEBT).setAccount(address(protector), 0, 10_000e6);

        _assertAllowed(_batch(_withdraw(3.8235 ether)));
        _assertRefused(_batch(_withdraw(3.8236 ether)));
        _assertRefused(_batch(_withdraw(10 ether + 1)));
    }

    function test_Redeem_AllowedDownToHealthFactor105() external {
        _slot(COLL);
        evc.setAccount(_list(DEBT), _list(COLL));
        MockHealthEVault(DEBT).setAccount(address(protector), 0, 10_000e6);

        _assertAllowed(_batch(_redeem(3.8235 ether)));
        _assertRefused(_batch(_redeem(3.8236 ether)));
        _assertRefused(_batch(_redeem(type(uint256).max)));
    }

    /// @dev Vault cash 3 WETH: a withdrawal or redemption beyond it can not be paid out.
    function test_Withdraw_BeyondTheVaultCashRefused() external {
        _slot(COLL);
        evc.setAccount(new address[](0), _list(COLL));
        MockHealthEVault(COLL).setUp(address(weth), address(oracle), USD, 100 ether, 100 ether, 3 ether);

        _assertAllowed(_batch(_withdraw(3 ether)));
        _assertRefused(_batch(_withdraw(3 ether + 1)));
        _assertRefused(_batch(_redeem(3 ether + 1)));
    }

    /// @dev Disabling the slot vault as a controller does not drop another vault's controllership: the debt of DEBT2
    ///      is still judged, and with none the batch passes.
    function test_DisableController_OfAVaultThatIsNotTheControllerKeepsTheController() external {
        _slot(DEBT);
        evc.setAccount(_list(DEBT2), _list(COLL));
        MockHealthEVault(DEBT).setAccount(address(protector), 1000e6, 0);
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](2);
        items[0] = _vaultItem(
            abi.encodeWithSignature("redeem(uint256,address,address)", 1000e6, address(protector), address(protector))
        );
        items[1] = _vaultItem(abi.encodeWithSignature("disableController()"));
        _assertAllowed(items);

        MockHealthEVault(DEBT2).setAccount(address(protector), 0, 1);
        MockHealthEVault(DEBT2).setLtv(DEBT, 8500);
        evc.setAccount(_list(DEBT2), _list(DEBT));
        _assertRefused(items);
    }

    /// @dev Depositing 2 WETH and withdrawing 5.8235 in one batch leaves 6.1765 shares, under a 10 000 USDC debt.
    function test_Withdraw_DepositInTheSameBatchCounted() external {
        _slot(COLL);
        evc.setAccount(_list(DEBT), _list(COLL));
        MockHealthEVault(DEBT).setAccount(address(protector), 0, 10_000e6);
        weth.mint(address(protector), 2 ether);
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](2);
        items[0] =
            _vaultItem(abi.encodeWithSignature("deposit(uint256,address)", type(uint256).max, address(protector)));
        items[1] = _withdraw(5.8235 ether);
        _assertAllowed(items);

        items[1] = _withdraw(5.8236 ether);
        _assertRefused(items);

        items[0] = _vaultItem(abi.encodeWithSignature("deposit(uint256,address)", 2 ether + 1, address(protector)));
        items[1] = _withdraw(1);
        _assertRefused(items);
    }

    function test_Withdraw_WithoutDebtAllowedInFull() external {
        _slot(COLL);
        evc.setAccount(_list(DEBT), _list(COLL));
        _assertAllowed(_batch(_redeem(type(uint256).max)));

        evc.setAccount(new address[](0), _list(COLL));
        _assertAllowed(_batch(_redeem(type(uint256).max)));
    }

    /// @dev Shares that back nothing for the controller (not enabled, or zero liquidation LTV) can leave under debt.
    function test_Withdraw_SharesThatBackNoDebtAllowedUnderDebt() external {
        _slot(COLL);
        MockHealthEVault(DEBT).setAccount(address(protector), 0, 100_000e6);
        evc.setAccount(_list(DEBT), new address[](0));
        _assertAllowed(_batch(_redeem(type(uint256).max)));

        evc.setAccount(_list(DEBT), _list(COLL));
        MockHealthEVault(DEBT).setLtv(COLL, 0);
        _assertAllowed(_batch(_redeem(type(uint256).max)));
    }

    /// @dev COLL2 adds 2 shares (3 400 USD at 85 %): 6.17647 - 2 = 4.17647 COLL shares must stay.
    function test_Withdraw_OtherCollateralsCountedAtTheirBalance() external {
        _slot(COLL);
        evc.setAccount(_list(DEBT), _list2(COLL, COLL2));
        MockHealthEVault(DEBT).setLtv(COLL2, 8500);
        MockHealthEVault(COLL2).setAccount(address(protector), 2 ether, 0);
        MockHealthEVault(DEBT).setAccount(address(protector), 0, 10_000e6);

        _assertAllowed(_batch(_withdraw(5.8235 ether)));
        _assertRefused(_batch(_withdraw(5.8236 ether)));

        MockHealthEVault(COLL2).setAccount(address(protector), 0, 0);
        oracle.setRate(COLL2, 0);
        _assertRefused(_batch(_withdraw(3.8236 ether)));
    }

    /// @dev Unit of account USDC: the debt is taken without a quote, collateral is quoted in USDC units.
    function test_Withdraw_DebtInTheUnitOfAccountTakenAsIs() external {
        _slot(COLL);
        evc.setAccount(_list(DEBT), _list(COLL));
        MockHealthEVault(DEBT).setUp(address(usdc), address(oracle), address(usdc), 1_000_000e6, 1_000_000e6, 0);
        MockHealthEVault(DEBT).setAccount(address(protector), 0, 10_000e6);
        oracle.setRate(COLL, 2000e6);
        oracle.setRate(address(usdc), 0);

        _assertAllowed(_batch(_withdraw(3.8235 ether)));
        _assertRefused(_batch(_withdraw(3.8236 ether)));
    }

    function test_Deposit_NotHealthChecked() external {
        _slot(COLL);
        evc.setAccount(_list(DEBT), _list(COLL));
        MockHealthEVault(DEBT).setAccount(address(protector), 0, 1_000_000e6);
        oracle.setBroken();

        _assertAllowed(
            _batch(_vaultItem(abi.encodeWithSignature("deposit(uint256,address)", 1 ether, address(protector))))
        );
    }

    /// @dev A slot only stores a vault from the supply or borrow list (isVaultAllowed), and since 9d308b56 every
    ///      borrow-listed vault is also supply-listed on each chain, so this is defensive: a slot payload naming a vault
    ///      outside the supply list gets no deposit, withdrawal or redemption.
    function test_SupplySideCallsOnAVaultOutsideTheSupplyListRefused() external {
        _slot(makeAddr("unlisted vault"));

        _assertRefused(
            _batch(_vaultItem(abi.encodeWithSignature("deposit(uint256,address)", 1 ether, address(protector))))
        );
        _assertRefused(_batch(_withdraw(1 ether)));
        _assertRefused(_batch(_redeem(1 ether)));
    }

    function _slot(address vault) internal {
        vm.mockCall(
            address(protector),
            abi.encodeCall(protector.reader_data, (IProtocolReaderV2(address(reader)), EULER_INDEX)),
            abi.encode(abi.encode(vault))
        );
    }

    function _list(address a) internal pure returns (address[] memory list) {
        list = new address[](1);
        list[0] = a;
    }

    function _list2(address a, address b) internal pure returns (address[] memory list) {
        list = new address[](2);
        list[0] = a;
        list[1] = b;
    }

    function _evcItem(bytes memory data) internal view returns (IEVC.BatchItem memory) {
        return IEVC.BatchItem({targetContract: address(evc), onBehalfOfAccount: address(0), value: 0, data: data});
    }

    function _vaultItem(bytes memory data) internal view returns (IEVC.BatchItem memory) {
        address vault = abi.decode(protector.reader_data(IProtocolReaderV2(address(reader)), EULER_INDEX), (address));
        return IEVC.BatchItem({targetContract: vault, onBehalfOfAccount: address(protector), value: 0, data: data});
    }

    function _borrow(uint256 amount) internal view returns (IEVC.BatchItem memory) {
        return _vaultItem(abi.encodeWithSignature("borrow(uint256,address)", amount, address(protector)));
    }

    function _withdraw(uint256 amount) internal view returns (IEVC.BatchItem memory) {
        return _vaultItem(
            abi.encodeWithSignature("withdraw(uint256,address,address)", amount, address(protector), address(protector))
        );
    }

    function _redeem(uint256 shares) internal view returns (IEVC.BatchItem memory) {
        return _vaultItem(
            abi.encodeWithSignature("redeem(uint256,address,address)", shares, address(protector), address(protector))
        );
    }

    function _batch(IEVC.BatchItem memory item) internal pure returns (IEVC.BatchItem[] memory items) {
        items = new IEVC.BatchItem[](1);
        items[0] = item;
    }

    function _assertAllowed(IEVC.BatchItem[] memory items) internal view {
        (ActionType actionType, address callee,) =
            reader.getActionTypeByCalldata(protector, EULER_INDEX, abi.encodeCall(IEVC.batch, (items)));
        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_ROUNDING), "allowed");
        assertEq(callee, address(evc), "callee is the EVC");
    }

    function _assertRefused(IEVC.BatchItem[] memory items) internal view {
        (ActionType actionType,,) =
            reader.getActionTypeByCalldata(protector, EULER_INDEX, abi.encodeCall(IEVC.batch, (items)));
        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), "refused");
    }
}
