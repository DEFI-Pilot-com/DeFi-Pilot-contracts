// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Config, ProtectorV2, ProtectorExtension, ProtocolAction, TokenConfig} from "../../../src/ProtectorV2.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {AuxRateReader} from "../../../src/protocolReaders/AuxRateReader.sol";
import {ProdReader1DeploymentConfig} from "../../../script/deploy/ProdReader1DeploymentConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";
import {ICometAbsorbLike} from "./ICometAbsorbLike.sol";
import {IMerklDistributorLike} from "./IMerklDistributorLike.sol";

interface IAaveDataProviderLike {
    function getReserveTokensAddresses(address asset) external view returns (address, address, address);
}

/// @dev Errors as in aave-dao/aave-v3-origin v3.7.0 src/contracts/protocol/libraries/helpers/Errors.sol: every
///      pinned block runs POOL_REVISION 11 = v3.7.
interface IAavePoolLike {
    error ReserveFrozen();
    error LtvValidationFailed();

    function FLASHLOAN_PREMIUM_TOTAL() external view returns (uint128);
    function getUserAccountData(address user)
        external
        view
        returns (uint256, uint256, uint256, uint256, uint256, uint256);
}

interface ICometLike {
    function baseToken() external view returns (address);
    function balanceOf(address account) external view returns (uint256);
    function borrowBalanceOf(address account) external view returns (uint256);
    function collateralBalanceOf(address account, address asset) external view returns (uint128);
}

interface IAavePoolConfiguratorLike {
    function setReserveFreeze(address asset, bool freeze) external;
}

interface IAaveSupplyLike {
    function supply(address asset, uint256 amount, address onBehalfOf, uint16 referralCode) external;
    function liquidationCall(address collateral, address debt, address user, uint256 debtToCover, bool receiveAToken)
        external;
}

interface ICometRewardsLike {
    function rewardsClaimed(address comet, address account) external view returns (uint256);
}

/// @notice Stand of the LEND fork tests and the tests every chain runs. The stand is the production ProdReader1 of the
///         forked chain, a Protector whose basket is chosen by the test and an independent NAV valuation: balances from
///         the view functions of Aave and Comet, prices from the basket feeds and, for an aux token, from its feed
///         chain. A chain contract forks its pinned block, names its addresses in `_chain` and adds the tests of its
///         own markets.
abstract contract LendForkBase is ProtectorTestBase {
    struct Coin {
        address token;
        address feed;
        bool usd;
    }

    /// @dev Addresses and amounts the tests of every chain need; the chain contract gives the source of each one.
    struct ChainSetup {
        address weth;
        address usdc;
        address ethUsdFeed;
        address usdcUsdFeed;
        address sequencerFeed;
        address aavePoolConfigurator;
        address aaveAclManager;
        address aaveOracle;
        // an Aave reserve with LTV 0: it lends, but never backs a borrow
        address ltvZeroAsset;
        address ltvZeroFeed;
        uint256 ltvZeroAmount;
        address comp;
        address compUsdFeed;
        // the USDC market of Comet; its base is the bridged USDC.e on Polygon
        address cometUsdc;
        // a Merkl reward in a basket token and one in a token outside the basket
        address merklReward;
        address merklRewardFeed;
        uint256 merklRewardAmount;
        address merklForeignReward;
        uint256 merklForeignRewardAmount;
        // fee of the Uniswap V3 USDC/WETH pool the flash-loan leverage swaps through
        uint24 usdcWethFee;
    }

    // slots of ProdReader1: PERMIT2_INDEX, UNIVERSAL_ROUTER_INDEX, AAVE_INDEX, COMPOUND_REWARDS_INDEX,
    // MERKL_DISTRIBUTOR_INDEX and the first slot of the Comet range (COMPOUND_COMET_RANGE_START)
    uint8 internal constant PERMIT2_INDEX = 0;
    uint8 internal constant UNIVERSAL_ROUTER_INDEX = 1;
    uint8 internal constant AAVE_INDEX = 2;
    uint8 internal constant COMPOUND_REWARDS_INDEX = 4;
    uint8 internal constant MERKL_INDEX = 5;
    uint8 internal constant COMET_SLOT = 13;
    uint8 internal constant AUX_READER_INDEX = 1;

    // the fork stands still while the test warps for interest, so every feed of the test basket gets three days
    uint16 internal constant HEARTBEAT_MINUTES = 3 days / 60;
    uint256 internal constant INTEREST_WARP = 6 hours;
    uint64 internal constant FRESH_DEPLOYER_NONCE = 0x4c454e44;

    ProdReader1 internal reader;
    ProdReader1DeploymentConfig.ProdReader1Config internal chainConfig;
    Coin[] internal coins;
    address internal mainToken;
    address internal mainFeed;
    address[] internal comets;
    bool internal aaveOn;
    address internal holder = makeAddr("holder");

    // the aux registry as a second reader, for a test whose position holds a token outside the basket
    bool internal withAuxReader;
    AuxRateReader internal auxReader;
    address internal auxAdmin = makeAddr("aux admin");
    address[] internal auxTokens;
    mapping(address token => AuxRateReader.AuxFeed[]) internal auxFeeds;

    function _chain() internal pure virtual returns (ChainSetup memory);

    /// @dev Wrapped native coin of the chain and its feed; the chain's WETH where the native coin is ETH.
    function _nativeCoin() internal pure virtual returns (Coin memory) {
        ChainSetup memory c = _chain();
        return Coin(c.weth, c.ethUsdFeed, true);
    }

    // --- tests every chain runs ---

    function test_AaveRegularCollateralBorrowsStablecoin() external {
        ChainSetup memory c = _chain();
        _deployProtector(address(0), address(0), true);
        _enter(10 ether);
        _fund(c.usdc, 100e6);

        _aaveCycle(c.weth, 10 ether, c.usdc, 5_000e6);
    }

    /// @dev Aave does not enable an LTV-0 supply as collateral, so nothing backs a borrow. Since 3fed4d0e the reader
    ///      sees no collateral in its HF 1.05 check and refuses the borrow (E_41) before the pool's own LTV check.
    function test_AaveLtvZeroAssetLendsWithoutBorrowingPower() external {
        ChainSetup memory c = _chain();
        _deployProtector(c.ltvZeroAsset, c.ltvZeroFeed, true);
        _fund(c.ltvZeroAsset, 2 * c.ltvZeroAmount);

        _aaveCycle(c.ltvZeroAsset, c.ltvZeroAmount, c.usdc, 0);

        aaveOn = true;
        ProtocolAction[] memory open = new ProtocolAction[](2);
        open[0] = _activateContract(AAVE_INDEX, hex"00");
        open[1] = _aaveSupply(c.ltvZeroAsset, c.ltvZeroAmount);
        _batch(open);
        (uint256 collateralBase,,,,,) = IAavePoolLike(chainConfig.aavePool).getUserAccountData(address(protector));
        assertEq(collateralBase, 0, "LTV0 supply is not collateral");
        _assertNav("LTV0 asset supplied");

        vm.expectRevert(bytes("E_41"));
        _run(_aaveBorrow(c.usdc, 100e6));
    }

    /// @dev Reserves frozen by governance (the ACL risk-admin check is mocked for one test address): Aave refuses a new
    ///      supply, while repay and withdraw still close the position.
    function test_AaveFrozenReservesStillRepayAndWithdraw() external {
        ChainSetup memory c = _chain();
        _deployProtector(address(0), address(0), true);
        _enter(10 ether);
        _fund(c.usdc, 100e6);
        aaveOn = true;
        ProtocolAction[] memory open = new ProtocolAction[](3);
        open[0] = _activateContract(AAVE_INDEX, hex"00");
        open[1] = _aaveSupply(c.weth, 9 ether);
        open[2] = _aaveBorrow(c.usdc, 5_000e6);
        _batch(open);

        address riskAdmin = makeAddr("aave risk admin");
        vm.mockCall(c.aaveAclManager, abi.encodeWithSignature("isRiskAdmin(address)", riskAdmin), abi.encode(true));
        vm.startPrank(riskAdmin);
        IAavePoolConfiguratorLike(c.aavePoolConfigurator).setReserveFreeze(c.weth, true);
        IAavePoolConfiguratorLike(c.aavePoolConfigurator).setReserveFreeze(c.usdc, true);
        vm.stopPrank();
        _assertNav("Aave frozen: reserves frozen");

        vm.expectRevert(abi.encodeWithSelector(IAavePoolLike.ReserveFrozen.selector));
        _run(_aaveSupply(c.weth, 0.9 ether));

        _run(_aaveRepay(c.usdc, 2_500e6, 2_500e6));
        _assertNav("Aave frozen: partial repay");
        _run(_aaveRepay(c.usdc, type(uint256).max, type(uint256).max));
        _run(_aaveWithdraw(c.weth, 4.5 ether));
        _assertNav("Aave frozen: partial withdraw");
        _run(_aaveWithdraw(c.weth, type(uint256).max));

        IAaveDataProviderLike dataProvider = IAaveDataProviderLike(chainConfig.aaveDataProvider);
        (address aWeth,,) = dataProvider.getReserveTokensAddresses(c.weth);
        (,, address usdcDebt) = dataProvider.getReserveTokensAddresses(c.usdc);
        assertEq(IERC20Extended(aWeth).balanceOf(address(protector)), 0, "frozen collateral withdrawn");
        assertEq(IERC20Extended(usdcDebt).balanceOf(address(protector)), 0, "frozen debt repaid");
        _assertNav("Aave frozen: position closed");
        _run(_activateContract(AAVE_INDEX, ""));
        aaveOn = false;
    }

    /// @dev Liquidation by a third party after the Aave oracle price of WETH is mocked 15 % down; the borrow is 78 % of
    ///      the collateral value (WETH has LTV >= 80 % and LT >= 83 % on every chain).
    function test_AaveLiquidatedPositionStaysInNav() external {
        ChainSetup memory c = _chain();
        _deployProtector(address(0), address(0), true);
        _enter(10 ether);
        aaveOn = true;
        uint256 usdcUnit = 10 ** IERC20Extended(c.usdc).decimals();
        uint256 borrowAmount = Math.mulDiv(
            _usdValue18(_coin(c.weth), 10 ether) * 78 / 100, usdcUnit, _usdValue18(_coin(c.usdc), usdcUnit)
        );
        ProtocolAction[] memory open = new ProtocolAction[](3);
        open[0] = _activateContract(AAVE_INDEX, hex"00");
        open[1] = _aaveSupply(c.weth, 10 ether);
        open[2] = _aaveBorrow(c.usdc, borrowAmount);
        _batch(open);

        bytes memory priceCall = abi.encodeWithSignature("getAssetPrice(address)", c.weth);
        (bool ok, bytes memory answer) = c.aaveOracle.staticcall(priceCall);
        assertTrue(ok, "Aave oracle price");
        vm.mockCall(c.aaveOracle, priceCall, abi.encode(abi.decode(answer, (uint256)) * 85 / 100));
        address liquidator = makeAddr("liquidator");
        deal(c.usdc, liquidator, borrowAmount * 2);
        vm.startPrank(liquidator);
        IERC20Extended(c.usdc).approve(chainConfig.aavePool, type(uint256).max);
        IAaveSupplyLike(chainConfig.aavePool)
            .liquidationCall(c.weth, c.usdc, address(protector), type(uint256).max, false);
        vm.stopPrank();
        vm.clearMockedCalls();
        _assertNav("Aave: liquidated position");

        (,, address usdcDebt) = IAaveDataProviderLike(chainConfig.aaveDataProvider).getReserveTokensAddresses(c.usdc);
        if (IERC20Extended(usdcDebt).balanceOf(address(protector)) > 0) {
            _run(_aaveRepay(c.usdc, type(uint256).max, type(uint256).max));
        }
        _run(_aaveWithdraw(c.weth, type(uint256).max));
        _assertNav("Aave: liquidated position closed by the pilot");
        _run(_activateContract(AAVE_INDEX, ""));
        aaveOn = false;
    }

    /// @dev Merit-style reward paid as aUSDC: the distributor holds aUSDC supplied on its behalf, the claim lands it in
    ///      the Protector, the Aave slot values it as USDC and it is withdrawn as a supply. COMP has no Aave reserve:
    ///      the active Aave slot must still read NAV for such a basket token.
    function test_MerklRewardInATokenCountsThroughAaveSlot() external {
        ChainSetup memory c = _chain();
        _deployProtector(c.comp, c.compUsdFeed, true);
        _enter(1 ether);
        uint256 reward = 500e6;
        address distributor = chainConfig.merklDistributor;
        (address aUsdc,,) = IAaveDataProviderLike(chainConfig.aaveDataProvider).getReserveTokensAddresses(c.usdc);
        deal(c.usdc, address(this), 2 * reward);
        IERC20Extended(c.usdc).approve(chainConfig.aavePool, 2 * reward);
        IAaveSupplyLike(chainConfig.aavePool).supply(c.usdc, 2 * reward, distributor, 0);
        _merklSetRoot(keccak256(abi.encode(address(protector), aUsdc, reward)));

        address[] memory tokens = new address[](1);
        tokens[0] = aUsdc;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = reward;
        aaveOn = true;
        int256 navBefore = protector.getMainTokenTotalBalance();
        ProtocolAction[] memory claim = new ProtocolAction[](3);
        claim[0] = _activateContract(AAVE_INDEX, hex"00");
        claim[1] = _activateContract(MERKL_INDEX, hex"00");
        claim[2] = _merklClaim(tokens, amounts, new bytes32[][](1));
        _batch(claim);

        // the aToken transfer rounds the scaled amount up (v3.5), so the Protector may receive one more wei
        uint256 received = IERC20Extended(aUsdc).balanceOf(address(protector));
        assertApproxEqAbs(received, reward, 2, "aToken reward received");
        assertApproxEqAbs(
            protector.getMainTokenTotalBalance() - navBefore,
            int256(_mainValue(_coin(c.usdc), received)),
            3,
            "the aToken reward is valued as its underlying"
        );
        _assertNav("Merkl: reward in aToken");

        _run(_aaveWithdraw(c.usdc, type(uint256).max));
        assertEq(IERC20Extended(aUsdc).balanceOf(address(protector)), 0, "reward withdrawn from Aave");
        _assertNav("Merkl: aToken reward withdrawn");
        _run(_activateContract(AAVE_INDEX, ""));
        aaveOn = false;
    }

    /// @dev One claim of a reward in a basket token and of one outside the basket, a repeated claim of the same
    ///      cumulative total, then a claim of a grown total. Only the basket token adds to NAV.
    function test_MerklClaimsAccountedAndUnaccountedRewards() external {
        ChainSetup memory c = _chain();
        _deployProtector(c.merklReward, c.merklRewardFeed, true);
        _enter(1 ether);
        address distributor = chainConfig.merklDistributor;
        IERC20Extended reward = IERC20Extended(c.merklReward);
        IERC20Extended foreignReward = IERC20Extended(c.merklForeignReward);
        deal(address(reward), distributor, reward.balanceOf(distributor) + 2 * c.merklRewardAmount);
        deal(address(foreignReward), distributor, foreignReward.balanceOf(distributor) + c.merklForeignRewardAmount);
        address[] memory tokens = new address[](2);
        tokens[0] = address(reward);
        tokens[1] = address(foreignReward);
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = c.merklRewardAmount;
        amounts[1] = c.merklForeignRewardAmount;
        bytes32[][] memory proofs = _setTwoLeafRoot(tokens, amounts);

        int256 navBefore = protector.getMainTokenTotalBalance();
        ProtocolAction[] memory claim = new ProtocolAction[](2);
        claim[0] = _activateContract(MERKL_INDEX, hex"00");
        claim[1] = _merklClaim(tokens, amounts, proofs);
        _batch(claim);
        assertEq(reward.balanceOf(address(protector)), c.merklRewardAmount, "accounted reward received");
        assertEq(foreignReward.balanceOf(address(protector)), c.merklForeignRewardAmount, "foreign reward received");
        assertApproxEqAbs(
            protector.getMainTokenTotalBalance() - navBefore,
            int256(_mainValue(_coin(address(reward)), c.merklRewardAmount)),
            2,
            "NAV grows by the accounted reward only"
        );
        _assertNav("Merkl: claim");

        _run(_merklClaim(tokens, amounts, proofs));
        assertEq(reward.balanceOf(address(protector)), c.merklRewardAmount, "repeated claim pays nothing");
        _assertNav("Merkl: repeated claim");

        amounts[0] = 2 * c.merklRewardAmount;
        proofs = _setTwoLeafRoot(tokens, amounts);
        _run(_merklClaim(tokens, amounts, proofs));
        assertEq(reward.balanceOf(address(protector)), 2 * c.merklRewardAmount, "grown total pays the rest");
        (uint208 claimedAmount,,) = IMerklDistributorLike(distributor).claimed(address(protector), address(reward));
        assertEq(claimedAmount, 2 * c.merklRewardAmount, "distributor records the cumulative claim");
        _assertNav("Merkl: claim of the grown total");
    }

    /// @dev CometRewards claim of an accrual earned before the reward speeds were cut to zero (they are zero on every
    ///      pinned block). The accrual is written into the Comet storage (userBasic is slot 5, baseTrackingAccrued sits
    ///      in bits 168..231); the expected payout is the rewards contract's own getRewardOwed.
    function test_CometRewardsClaimPaysAccruedCompIntoNav() external {
        ChainSetup memory c = _chain();
        address base = ICometLike(c.cometUsdc).baseToken();
        // the base of the USDC market is the bridged USDC.e on Polygon, priced by the USDC feed
        Coin[] memory basket = new Coin[](base == c.usdc ? 3 : 4);
        basket[0] = Coin(c.weth, c.ethUsdFeed, true);
        basket[1] = Coin(c.usdc, c.usdcUsdFeed, true);
        basket[2] = Coin(c.comp, c.compUsdFeed, true);
        if (base != c.usdc) basket[3] = Coin(base, c.usdcUsdFeed, true);
        _deployProtector(basket);
        _fund(base, 10_000e6);
        comets.push(c.cometUsdc);
        ProtocolAction[] memory open = new ProtocolAction[](3);
        open[0] = _activateContract(COMET_SLOT, abi.encode(c.cometUsdc));
        open[1] = _activateContract(COMPOUND_REWARDS_INDEX, hex"00");
        open[2] = _cometSupply(base, 10_000e6, 10_000e6);
        _batch(open);

        bytes32 slot = keccak256(abi.encode(address(protector), uint256(5)));
        uint256 word = uint256(vm.load(c.cometUsdc, slot));
        vm.store(c.cometUsdc, slot, bytes32((word & ~(uint256(type(uint64).max) << 168)) | (uint256(10e6) << 168)));
        address rewards = chainConfig.compoundRewards;
        (bool ok, bytes memory owedData) =
            rewards.call(abi.encodeWithSignature("getRewardOwed(address,address)", c.cometUsdc, address(protector)));
        assertTrue(ok, "getRewardOwed");
        (address token, uint256 owed) = abi.decode(owedData, (address, uint256));
        assertEq(token, c.comp, "reward token of the market");
        assertGt(owed, 0, "accrual is owed");
        deal(c.comp, rewards, IERC20Extended(c.comp).balanceOf(rewards) + owed);

        int256 navBefore = protector.getMainTokenTotalBalance();
        _run(_cometRewardsClaim(c.cometUsdc));
        assertEq(IERC20Extended(c.comp).balanceOf(address(protector)), owed, "accrued reward paid to the Protector");
        assertEq(ICometRewardsLike(rewards).rewardsClaimed(c.cometUsdc, address(protector)), owed, "claim recorded");
        assertApproxEqAbs(
            protector.getMainTokenTotalBalance() - navBefore,
            int256(_mainValue(_coin(c.comp), owed)),
            2,
            "NAV grows by the claimed reward"
        );
        _assertNav("CometRewards claim");

        _run(_cometWithdraw(base, type(uint256).max));
        _assertNav("CometRewards: lending withdrawn");
        _cometRemove();
    }

    /// @dev Aave flash loan of USDC, swapped into WETH on the Uniswap V3 pool, all WETH supplied, the loan plus premium
    ///      borrowed back: a leveraged position in one batch. The pilot then brings USDC for the debt and closes the
    ///      position (an unwind through an Aave flash loan needs the recipe of decision 204, see the Comet migration test).
    function test_AaveFlashLoanOpensLeveragedPositionThroughSwap() external {
        ChainSetup memory c = _chain();
        _deployProtector(address(0), address(0), true);
        _enter(1 ether);
        aaveOn = true;
        uint256 usdcUnit = 10 ** IERC20Extended(c.usdc).decimals();
        uint256 flashAmount =
            Math.mulDiv(_usdValue18(_coin(c.weth), 1 ether), usdcUnit, _usdValue18(_coin(c.usdc), usdcUnit));
        uint256 premium = _flashPremium(flashAmount);

        ProtocolAction[] memory nested = new ProtocolAction[](3);
        nested[0] = _v3Swap(c.usdc, c.usdcWethFee, c.weth, flashAmount);
        // relative amount: 100 % of the WETH balance, whatever the swap paid
        uint256 wethSlot = uint256(protector.TOKEN_COUNT()) + protector.MAIN_TOKEN_INDEX();
        nested[1] = _aaveSupply(c.weth, (wethSlot << 64) | 1e18);
        nested[1].approved_amounts[0] = type(uint256).max;
        nested[1].relative_amount_slot_indexes = hex"01";
        nested[2] = _aaveBorrow(c.usdc, flashAmount + premium);
        ProtocolAction[] memory actions = new ProtocolAction[](5);
        actions[0] = _activateContract(AAVE_INDEX, hex"00");
        actions[1] = _activateContract(PERMIT2_INDEX, hex"00");
        actions[2] = _activateContract(UNIVERSAL_ROUTER_INDEX, hex"00");
        actions[3] = _permit2Approve(c.usdc, chainConfig.uniswapUniversalRouter, flashAmount);
        actions[4] = _aaveFlashLoan(c.usdc, flashAmount, flashAmount + premium, nested);
        int256 navBefore = protector.getMainTokenTotalBalance();
        _batch(actions);

        IAaveDataProviderLike dataProvider = IAaveDataProviderLike(chainConfig.aaveDataProvider);
        (address aWeth,,) = dataProvider.getReserveTokensAddresses(c.weth);
        (,, address usdcDebt) = dataProvider.getReserveTokensAddresses(c.usdc);
        assertGt(IERC20Extended(aWeth).balanceOf(address(protector)), 1.9 ether, "two units of collateral");
        assertApproxEqAbs(
            IERC20Extended(usdcDebt).balanceOf(address(protector)), flashAmount + premium, 3, "loan as debt"
        );
        assertEq(IERC20Extended(c.usdc).balanceOf(address(protector)), 0, "flash loan repaid from the borrow");
        assertEq(IERC20Extended(c.usdc).allowance(address(protector), chainConfig.aavePool), 0, "no allowance left");
        // the swap and the premium are the only costs; the guard lets the batch through within its 1 % delta limit
        assertGt(protector.getMainTokenTotalBalance(), navBefore * 99 / 100, "leverage costs less than the limit");
        _assertNav("Aave flash: leveraged position opened");

        _fund(c.usdc, IERC20Extended(usdcDebt).balanceOf(address(protector)) * 101 / 100);
        _run(_aaveRepay(c.usdc, type(uint256).max, type(uint256).max));
        _run(_aaveWithdraw(c.weth, type(uint256).max));
        assertEq(IERC20Extended(aWeth).balanceOf(address(protector)), 0, "collateral withdrawn");
        assertEq(IERC20Extended(usdcDebt).balanceOf(address(protector)), 0, "debt repaid");
        _assertNav("Aave flash: leveraged position closed");
        _run(_activateContract(AAVE_INDEX, ""));
        aaveOn = false;
    }

    /// @dev CHK-FLASH-1 = P-ROLES-7, accepted (decision 203, replaces 88): a flash loan runs in an emergency batch.
    ///      The loan here only costs its premium, paid from the Protector's USDC; since master 5d2a28ec the emergency
    ///      mode checks neither the outer batch nor the nested actions of the loan, so nothing refuses it.
    function test_AaveFlashLoanRunsInEmergencyBatch() external {
        ChainSetup memory c = _chain();
        _deployProtector(address(0), address(0), true);
        _enter(1 ether);
        _fund(c.usdc, 10e6);
        _run(_activateContract(AAVE_INDEX, hex"00"));
        uint256 premium = _flashPremium(1_000e6);
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _aaveFlashLoan(c.usdc, 1_000e6, 1_000e6 + premium, new ProtocolAction[](0));
        bytes memory signature = _emergencySignature(actions);
        uint256 usdcBefore = IERC20Extended(c.usdc).balanceOf(address(protector));

        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);

        assertEq(IERC20Extended(c.usdc).balanceOf(address(protector)), usdcBefore - premium, "only the premium paid");
        assertEq(IERC20Extended(c.usdc).allowance(address(protector), chainConfig.aavePool), 0, "no allowance left");
    }

    // --- stand ---

    function _forkWithProductionReader(string memory rpcEnv, uint256 blockNumber) internal {
        vm.createSelectFork(vm.envString(rpcEnv), blockNumber);
        ProdReader1DeploymentConfig.ProdReader1Config memory c =
            ProdReader1DeploymentConfig.getConfigByChainId(block.chainid);
        chainConfig = c;
        reader = new ProdReader1(
            c.aaveDataProvider,
            c.aavePool,
            c.uniswapUniversalRouter,
            c.permit2,
            c.wrappedNative,
            c.compoundConfigurator,
            c.compoundRewards,
            c.merklDistributor,
            c.morphoMarket,
            c.morphoVaultV2Factory,
            c.uniswapV2Factory,
            c.uniswapV2Router02,
            c.uniswapV3NonfungiblePositionManager,
            c.uniswapV4PositionManager,
            c.uniswapV4PoolManager,
            c.pancakeNonfungiblePositionManager,
            c.pancakeMasterChefV3,
            c.pancakeCake,
            c.pancakeUniversalRouter,
            c.pancakePermit2,
            c.aerodromeNonfungiblePositionManager,
            c.aerodromeClFactory,
            c.aerodromeNonfungiblePositionManagerV2,
            c.aerodromeClFactoryV2,
            c.aerodromeNonfungiblePositionManagerV3,
            c.aerodromeClFactoryV3,
            c.aerodromeUniversalRouter,
            c.aerodromeUniversalRouterPermit2,
            c.lifiDiamond
        );
    }

    /// @dev Basket of the chain's WETH (the main token) and USDC, plus `token` priced by `feed` unless it is zero.
    function _deployProtector(address token, address feed, bool usd) internal {
        ChainSetup memory c = _chain();
        Coin[] memory basket = new Coin[](token == address(0) ? 2 : 3);
        basket[0] = Coin(c.weth, c.ethUsdFeed, true);
        basket[1] = Coin(c.usdc, c.usdcUsdFeed, true);
        if (token != address(0)) basket[2] = Coin(token, feed, usd);
        _deployProtector(basket);
    }

    /// @dev Limits and fees are the values of the DeploymentConfigV2 templates (42161, 8453, 10).
    function _deployProtector(Coin[] memory basket) internal {
        ChainSetup memory c = _chain();
        Coin memory native = _nativeCoin();
        bool nativeListed;
        for (uint256 i; i < basket.length; i++) {
            if (basket[i].token == native.token) nativeListed = true;
        }
        if (!nativeListed) {
            Coin[] memory extended = new Coin[](basket.length + 1);
            for (uint256 i; i < basket.length; i++) {
                extended[i] = basket[i];
            }
            extended[basket.length] = native;
            basket = extended;
        }
        for (uint256 i = 1; i < basket.length; i++) {
            for (uint256 j = i; j > 0 && basket[j].token < basket[j - 1].token; j--) {
                (basket[j], basket[j - 1]) = (basket[j - 1], basket[j]);
            }
        }
        Config memory config;
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(c.weth);
        config.accumulated_decrease_expiry_seconds = 1 days;
        config.accumulated_decrease_limit = 5e16;
        config.action_balance_delta_limit = 1e16;
        config.action_balance_rounding_limit = 1e15;
        config.max_mt_total_tvl = 100_000 ether;
        config.hwm_fee_proportion = 5000;
        config.hwm_fee = 1500;
        config.exit_fee = 10;
        config.regular_hwm_fee_cooldown_seconds = 30 days;
        config.tokens = new TokenConfig[](basket.length);
        delete coins;
        for (uint256 i; i < basket.length; i++) {
            config.tokens[i] = TokenConfig({
                token: IERC20Extended(basket[i].token),
                token_decimals: IERC20Extended(basket[i].token).decimals(),
                price_feed: IChainlinkAggregator(basket[i].feed),
                heartbeat_minutes: HEARTBEAT_MINUTES,
                feed_decimals: IChainlinkAggregator(basket[i].feed).decimals(),
                is_usd_denominated: basket[i].usd,
                is_synthetic: false
            });
            coins.push(basket[i]);
            if (basket[i].token == c.weth) mainFeed = basket[i].feed;
        }
        config.native_wrapper = IERC20Extended(native.token);
        config.weth = IERC20Extended(c.weth);
        config.usdc = IERC20Extended(c.usdc);
        config.sequencer_feed_address = IChainlinkAggregator(c.sequencerFeed);
        uint256 readerCount = withAuxReader ? 2 : 1;
        config.protocol_readers = new IProtocolReaderV2[](readerCount);
        config.protocol_readers[READER_INDEX] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](readerCount);
        config.contract_permissions[READER_INDEX] = bytes32(type(uint256).max);
        mainToken = c.weth;
        delete comets;
        aaveOn = false;

        // the default CREATE addresses of the test contract hold foreign dust on mainnet forks
        vm.setNonce(address(this), FRESH_DEPLOYER_NONCE);
        if (withAuxReader) {
            // readers are sorted by address: redeploy until the registry lands after ProdReader1
            do {
                auxReader = new AuxRateReader(auxAdmin);
            } while (address(auxReader) < address(reader));
            config.protocol_readers[AUX_READER_INDEX] = IProtocolReaderV2(address(auxReader));
            config.contract_permissions[AUX_READER_INDEX] = bytes32(type(uint256).max);
            config.aux_reader_index = AUX_READER_INDEX + 1;
        }
        config.action_lock_seconds = 1;
        protector = new ProtectorV2(config);
        assertEq(protector.getMainTokenTotalBalance(), 0, "fresh Protector holds nothing");
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState(new bytes(0));
    }

    /// @dev Lists `token` in the aux registry with a USD feed chain and a wide price gate, and activates its aux slot.
    function _listAux(address token, AuxRateReader.AuxFeed[] memory feeds) internal {
        uint8 decimals = IERC20Extended(token).decimals();
        vm.prank(auxAdmin);
        auxReader.addAuxToken(IERC20Extended(token), false, decimals, true, 1, 1e30, feeds);
        for (uint256 i; i < feeds.length; i++) {
            auxFeeds[token].push(feeds[i]);
        }
        ProtocolAction memory activate = _activateContract(uint8(auxTokens.length), hex"00");
        activate.reader_index = AUX_READER_INDEX;
        auxTokens.push(token);
        _run(activate);
    }

    function _enter(uint256 amount) internal {
        deal(mainToken, holder, amount);
        vm.prank(holder);
        IERC20Extended(mainToken).approve(address(protector), amount);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(amount, holder, new bytes(0));
    }

    /// @dev Stands for tokens the pilot already bought with the deposit: the guard and NAV see a plain balance.
    function _fund(address token, uint256 amount) internal {
        deal(token, address(protector), IERC20Extended(token).balanceOf(address(protector)) + amount);
    }

    // --- independent valuation: balances from protocol view functions, prices from the basket and aux feeds ---

    function _positionOf(address token) internal view returns (int256 amount) {
        amount = int256(IERC20Extended(token).balanceOf(address(protector)));
        if (token == mainToken) amount += int256(address(protector).balance);
        if (aaveOn) {
            (address aToken,, address debtToken) =
                IAaveDataProviderLike(chainConfig.aaveDataProvider).getReserveTokensAddresses(token);
            if (aToken != address(0)) amount += int256(IERC20Extended(aToken).balanceOf(address(protector)));
            if (debtToken != address(0)) amount -= int256(IERC20Extended(debtToken).balanceOf(address(protector)));
        }
        for (uint256 i; i < comets.length; i++) {
            ICometLike comet = ICometLike(comets[i]);
            amount += int256(uint256(comet.collateralBalanceOf(address(protector), token)));
            if (comet.baseToken() == token) {
                amount += int256(comet.balanceOf(address(protector)));
                amount -= int256(comet.borrowBalanceOf(address(protector)));
            }
        }
    }

    function _usdValue18(Coin memory coin, uint256 amount) internal view returns (uint256) {
        (, int256 price,,,) = IChainlinkAggregator(coin.feed).latestRoundData();
        uint256 scale =
            10 ** (uint256(IERC20Extended(coin.token).decimals()) + IChainlinkAggregator(coin.feed).decimals());
        uint256 value = Math.mulDiv(amount, uint256(price) * 1e18, scale);
        if (coin.usd) return value;
        (, int256 ethUsd,,,) = IChainlinkAggregator(mainFeed).latestRoundData();
        return Math.mulDiv(value, uint256(ethUsd), 10 ** IChainlinkAggregator(mainFeed).decimals());
    }

    function _mainValue(Coin memory coin, uint256 amount) internal view returns (uint256) {
        return _mainValueOfUsd18(_usdValue18(coin, amount));
    }

    /// @dev Aux token: the feed chain multiplied in order gives the USD price of one whole token.
    function _auxMainValue(address token, uint256 amount) internal view returns (uint256) {
        uint256 usd18 = Math.mulDiv(amount, 1e18, 10 ** IERC20Extended(token).decimals());
        AuxRateReader.AuxFeed[] storage feeds = auxFeeds[token];
        for (uint256 i; i < feeds.length; i++) {
            (, int256 price,,,) = feeds[i].feed.latestRoundData();
            usd18 = Math.mulDiv(usd18, uint256(price), 10 ** feeds[i].feed.decimals());
        }
        return _mainValueOfUsd18(usd18);
    }

    function _mainValueOfUsd18(uint256 usd18) internal view returns (uint256) {
        (, int256 mainUsd,,,) = IChainlinkAggregator(mainFeed).latestRoundData();
        uint256 mainUnitUsd18 = uint256(mainUsd) * 1e18 / 10 ** IChainlinkAggregator(mainFeed).decimals();
        return Math.mulDiv(usd18, 10 ** IERC20Extended(mainToken).decimals(), mainUnitUsd18);
    }

    function _expectedNav() internal view returns (int256 nav) {
        for (uint256 i; i < coins.length; i++) {
            int256 amount = _positionOf(coins[i].token);
            if (coins[i].token == mainToken) nav += amount;
            else if (amount >= 0) nav += int256(_mainValue(coins[i], uint256(amount)));
            else nav -= int256(_mainValue(coins[i], uint256(-amount)));
        }
        for (uint256 i; i < auxTokens.length; i++) {
            int256 amount = _positionOf(auxTokens[i]);
            if (amount >= 0) nav += int256(_auxMainValue(auxTokens[i], uint256(amount)));
            else nav -= int256(_auxMainValue(auxTokens[i], uint256(-amount)));
        }
    }

    function _assertNav(string memory step) internal view {
        // every token is converted by its own floor division, so the two sums differ by at most 2 wei a token
        uint256 tolerance = 2 * (coins.length + auxTokens.length) + 1;
        assertApproxEqAbs(protector.getMainTokenTotalBalance(), _expectedNav(), tolerance, step);
    }

    function _coin(address token) internal view returns (Coin memory) {
        for (uint256 i; i < coins.length; i++) {
            if (coins[i].token == token) return coins[i];
        }
        revert("token is not in the basket");
    }

    // --- batches ---

    function _run(ProtocolAction memory action) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = action;
        _batch(actions);
    }

    function _batch(ProtocolAction[] memory actions) internal {
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    /// @dev Platform confirmation of an emergency batch sent by the pilot.
    function _emergencySignature(ProtocolAction[] memory actions) internal returns (bytes memory) {
        (, uint256 platformKey) = makeAddrAndKey("platform");
        return ConfirmationSignatures.signConfirmationWithNonce(
            platformKey, protector, keccak256(abi.encode(ProtectorV2.performMultipleActions.selector, actions))
        );
    }

    function _action(uint8 contractIndex, bytes memory data, address approveToken, uint256 approveAmount)
        internal
        pure
        returns (ProtocolAction memory action)
    {
        action.reader_index = READER_INDEX;
        action.contract_index = contractIndex;
        action.data = data;
        action.relative_amount_slot_indexes = new bytes(0);
        action.approved_tokens = new IERC20Extended[](approveToken == address(0) ? 0 : 1);
        action.approved_amounts = new uint256[](approveToken == address(0) ? 0 : 1);
        if (approveToken != address(0)) {
            action.approved_tokens[0] = IERC20Extended(approveToken);
            action.approved_amounts[0] = approveAmount;
        }
    }

    function _aaveSupply(address token, uint256 amount) internal view returns (ProtocolAction memory) {
        bytes memory data = abi.encodeWithSignature(
            "supply(address,uint256,address,uint16)", token, amount, address(protector), uint16(0)
        );
        return _action(AAVE_INDEX, data, token, amount);
    }

    function _aaveWithdraw(address token, uint256 amount) internal view returns (ProtocolAction memory) {
        bytes memory data =
            abi.encodeWithSignature("withdraw(address,uint256,address)", token, amount, address(protector));
        return _action(AAVE_INDEX, data, address(0), 0);
    }

    function _aaveBorrow(address token, uint256 amount) internal view returns (ProtocolAction memory) {
        bytes memory data = abi.encodeWithSignature(
            "borrow(address,uint256,uint256,uint16,address)", token, amount, uint256(2), uint16(0), address(protector)
        );
        return _action(AAVE_INDEX, data, address(0), 0);
    }

    function _aaveRepay(address token, uint256 amount, uint256 approveAmount)
        internal
        view
        returns (ProtocolAction memory)
    {
        bytes memory data = abi.encodeWithSignature(
            "repay(address,uint256,uint256,address)", token, amount, uint256(2), address(protector)
        );
        return _action(AAVE_INDEX, data, token, approveAmount);
    }

    function _aaveFlashLoan(address token, uint256 amount, uint256 approveAmount, ProtocolAction[] memory nested)
        internal
        view
        returns (ProtocolAction memory)
    {
        address[] memory assets = new address[](1);
        assets[0] = token;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = amount;
        bytes memory data = abi.encodeWithSignature(
            "flashLoan(address,address[],uint256[],uint256[],address,bytes,uint16)",
            address(protector),
            assets,
            amounts,
            new uint256[](1),
            address(protector),
            abi.encodeCall(ProtectorV2.performCallbackActions, (nested)),
            uint16(0)
        );
        return _action(AAVE_INDEX, data, token, approveAmount);
    }

    function _cometSupply(address token, uint256 amount, uint256 approveAmount)
        internal
        pure
        returns (ProtocolAction memory)
    {
        return _action(
            COMET_SLOT, abi.encodeWithSignature("supply(address,uint256)", token, amount), token, approveAmount
        );
    }

    function _cometWithdraw(address token, uint256 amount) internal pure returns (ProtocolAction memory) {
        return _action(COMET_SLOT, abi.encodeWithSignature("withdraw(address,uint256)", token, amount), address(0), 0);
    }

    function _cometRewardsClaim(address comet) internal view returns (ProtocolAction memory) {
        bytes memory data = abi.encodeWithSignature("claim(address,address,bool)", comet, address(protector), true);
        return _action(COMPOUND_REWARDS_INDEX, data, address(0), 0);
    }

    function _merklClaim(address[] memory tokens, uint256[] memory amounts, bytes32[][] memory proofs)
        internal
        view
        returns (ProtocolAction memory)
    {
        address[] memory users = new address[](tokens.length);
        for (uint256 i; i < tokens.length; i++) {
            users[i] = address(protector);
        }
        bytes memory data =
            abi.encodeWithSignature("claim(address[],address[],uint256[],bytes32[][])", users, tokens, amounts, proofs);
        return _action(MERKL_INDEX, data, address(0), 0);
    }

    function _permit2Approve(address token, address spender, uint256 amount)
        internal
        view
        returns (ProtocolAction memory)
    {
        bytes memory data = abi.encodeWithSignature(
            "approve(address,address,uint160,uint48)",
            token,
            spender,
            uint160(amount),
            uint48(vm.getBlockTimestamp() + 1 days)
        );
        return _action(PERMIT2_INDEX, data, address(0), 0);
    }

    function _v3Swap(address tokenIn, uint24 fee, address tokenOut, uint256 amountIn)
        internal
        view
        returns (ProtocolAction memory)
    {
        bytes[] memory inputs = new bytes[](1);
        bytes memory path = abi.encodePacked(tokenIn, fee, tokenOut);
        inputs[0] = abi.encode(address(protector), amountIn, uint256(0), path, true);
        bytes memory data = abi.encodeWithSignature(
            "execute(bytes,bytes[],uint256)", hex"00", inputs, vm.getBlockTimestamp() + 30 minutes
        );
        return _action(UNIVERSAL_ROUTER_INDEX, data, tokenIn, amountIn);
    }

    function _flashPremium(uint256 amount) internal view returns (uint256) {
        uint256 premiumBps = IAavePoolLike(chainConfig.aavePool).FLASHLOAN_PREMIUM_TOTAL();
        return Math.mulDiv(amount, premiumBps, 1e4, Math.Rounding.Ceil);
    }

    // --- life cycles shared by the markets of a chain ---

    /// @notice Aave: supply, top-up, borrow, interest, partial and full repay, partial and full withdraw, slot removal.
    function _aaveCycle(address collateral, uint256 amount, address debt, uint256 borrowAmount) internal {
        IAaveDataProviderLike dataProvider = IAaveDataProviderLike(chainConfig.aaveDataProvider);
        (address aCollateral,,) = dataProvider.getReserveTokensAddresses(collateral);
        (,, address debtToken) = dataProvider.getReserveTokensAddresses(debt);
        aaveOn = true;

        ProtocolAction[] memory open = new ProtocolAction[](2);
        open[0] = _activateContract(AAVE_INDEX, hex"00");
        open[1] = _aaveSupply(collateral, amount * 2 / 3);
        _batch(open);
        // v3.5 rounds the scaled amount and balanceOf each in favour of the pool: up to ceil(index / RAY) + 1 wei
        assertApproxEqAbs(IERC20Extended(aCollateral).balanceOf(address(protector)), amount * 2 / 3, 3, "aToken");
        _assertNav("Aave: supply");

        _run(_aaveSupply(collateral, amount - amount * 2 / 3));
        assertApproxEqAbs(IERC20Extended(aCollateral).balanceOf(address(protector)), amount, 3, "aToken after top-up");
        _assertNav("Aave: top-up");

        if (borrowAmount > 0) {
            uint256 walletBefore = IERC20Extended(debt).balanceOf(address(protector));
            _run(_aaveBorrow(debt, borrowAmount));
            assertEq(IERC20Extended(debt).balanceOf(address(protector)) - walletBefore, borrowAmount, "borrowed");
            assertApproxEqAbs(IERC20Extended(debtToken).balanceOf(address(protector)), borrowAmount, 3, "debt opened");
            _assertNav("Aave: borrow");
        }

        vm.warp(vm.getBlockTimestamp() + INTEREST_WARP);
        _assertNav("Aave: interest accrued");

        if (borrowAmount > 0) {
            assertGt(IERC20Extended(debtToken).balanceOf(address(protector)), borrowAmount, "debt accrues interest");
            _run(_aaveRepay(debt, borrowAmount / 2, borrowAmount / 2));
            _assertNav("Aave: partial repay");
            _run(_aaveRepay(debt, type(uint256).max, type(uint256).max));
            assertEq(IERC20Extended(debtToken).balanceOf(address(protector)), 0, "debt closed by repay(max)");
            _assertNav("Aave: full repay");
        }

        _run(_aaveWithdraw(collateral, IERC20Extended(aCollateral).balanceOf(address(protector)) / 2));
        _assertNav("Aave: partial withdraw");

        uint256 rest = IERC20Extended(aCollateral).balanceOf(address(protector));
        uint256 walletCollateral = IERC20Extended(collateral).balanceOf(address(protector));
        _run(_aaveWithdraw(collateral, type(uint256).max));
        assertEq(
            IERC20Extended(collateral).balanceOf(address(protector)) - walletCollateral, rest, "full exit pays aToken"
        );
        assertEq(IERC20Extended(aCollateral).balanceOf(address(protector)), 0, "aToken burned");
        _assertNav("Aave: full withdraw");

        int256 navBeforeRemoval = protector.getMainTokenTotalBalance();
        _run(_activateContract(AAVE_INDEX, ""));
        aaveOn = false;
        assertEq(uint256(_getActiveContractFlags()) & (1 << AAVE_INDEX), 0, "Aave slot removed");
        assertEq(protector.getMainTokenTotalBalance(), navBeforeRemoval, "slot removal keeps NAV");
    }

    /// @notice Comet base lending: supply, top-up, interest, partial and full (max) withdraw; the slot stays active.
    function _cometLendCycle(address comet, uint256 amount) internal {
        ICometLike market = ICometLike(comet);
        address base = market.baseToken();
        if (comets.length == 0) comets.push(comet);

        ProtocolAction[] memory open = new ProtocolAction[](2);
        open[0] = _activateContract(COMET_SLOT, abi.encode(comet));
        open[1] = _cometSupply(base, amount * 2 / 3, amount * 2 / 3);
        _batch(open);
        assertApproxEqAbs(market.balanceOf(address(protector)), amount * 2 / 3, 2, "base supplied");
        _assertNav("Comet: supply base");

        _run(_cometSupply(base, amount - amount * 2 / 3, amount - amount * 2 / 3));
        assertApproxEqAbs(market.balanceOf(address(protector)), amount, 3, "base topped up");
        _assertNav("Comet: top-up base");

        vm.warp(vm.getBlockTimestamp() + INTEREST_WARP);
        _assertNav("Comet: interest on supply");

        _run(_cometWithdraw(base, market.balanceOf(address(protector)) / 3));
        _assertNav("Comet: partial withdraw base");

        uint256 rest = market.balanceOf(address(protector));
        uint256 wallet = IERC20Extended(base).balanceOf(address(protector));
        _run(_cometWithdraw(base, type(uint256).max));
        assertEq(IERC20Extended(base).balanceOf(address(protector)) - wallet, rest, "full exit pays balanceOf");
        assertEq(market.balanceOf(address(protector)), 0, "base supply closed");
        _assertNav("Comet: full withdraw base");
    }

    /// @notice Comet borrowing: collateral in, top-up, borrow, interest, partial and full (max) repay, collateral out,
    ///         CometRewards claim, slot removal. Activates the slot when the lend cycle did not.
    function _cometBorrowCycle(address comet, address collateral, uint256 amount, uint256 borrowAmount) internal {
        ICometLike market = ICometLike(comet);
        address base = market.baseToken();
        bool fresh = comets.length == 0;
        if (fresh) comets.push(comet);

        ProtocolAction[] memory open = new ProtocolAction[](fresh ? 2 : 1);
        if (fresh) open[0] = _activateContract(COMET_SLOT, abi.encode(comet));
        open[open.length - 1] = _cometSupply(collateral, amount * 2 / 3, amount * 2 / 3);
        _batch(open);
        assertEq(market.collateralBalanceOf(address(protector), collateral), amount * 2 / 3, "collateral supplied");
        _assertNav("Comet: supply collateral");

        _run(_cometSupply(collateral, amount - amount * 2 / 3, amount - amount * 2 / 3));
        assertEq(market.collateralBalanceOf(address(protector), collateral), amount, "collateral topped up");
        _assertNav("Comet: top-up collateral");

        uint256 walletBefore = IERC20Extended(base).balanceOf(address(protector));
        _run(_cometWithdraw(base, borrowAmount));
        assertEq(IERC20Extended(base).balanceOf(address(protector)) - walletBefore, borrowAmount, "borrow paid out");
        assertApproxEqAbs(market.borrowBalanceOf(address(protector)), borrowAmount, 2, "debt opened");
        _assertNav("Comet: borrow");

        vm.warp(vm.getBlockTimestamp() + INTEREST_WARP);
        assertGt(market.borrowBalanceOf(address(protector)), borrowAmount, "debt accrues interest");
        _assertNav("Comet: interest on debt");

        _run(_cometSupply(base, borrowAmount / 2, borrowAmount / 2));
        _assertNav("Comet: partial repay");

        _run(_cometSupply(base, type(uint256).max, type(uint256).max));
        assertEq(market.borrowBalanceOf(address(protector)), 0, "debt closed by supply(max)");
        assertEq(market.balanceOf(address(protector)), 0, "repay(max) leaves no supply");
        _assertNav("Comet: full repay");

        _run(_cometWithdraw(collateral, amount / 2));
        _assertNav("Comet: partial collateral withdraw");

        uint256 rest = market.collateralBalanceOf(address(protector), collateral);
        _run(_cometWithdraw(collateral, rest));
        assertEq(market.collateralBalanceOf(address(protector), collateral), 0, "collateral closed");
        _assertNav("Comet: full collateral withdraw");

        _cometRemove();
    }

    /// @notice CometRewards claim on the live rewards contract (reward speeds are zero on the pinned blocks),
    ///         then removal of the Comet slot.
    function _cometRemove() internal {
        int256 navBefore = protector.getMainTokenTotalBalance();
        ProtocolAction[] memory close = new ProtocolAction[](3);
        close[0] = _activateContract(COMPOUND_REWARDS_INDEX, hex"00");
        close[1] = _cometRewardsClaim(comets[0]);
        close[2] = _activateContract(COMET_SLOT, "");
        _batch(close);
        assertEq(protector.getMainTokenTotalBalance(), navBefore, "zero-speed claim and slot removal keep NAV");
        assertEq(uint256(_getActiveContractFlags()) & (1 << COMET_SLOT), 0, "Comet slot removed");
        delete comets;
    }

    /// @dev A Merkl tree with the given root goes live: the governor check is mocked for one test address.
    function _merklSetRoot(bytes32 root) internal {
        IMerklDistributorLike distributor = IMerklDistributorLike(chainConfig.merklDistributor);
        address updater = makeAddr("merkl updater");
        vm.mockCall(
            distributor.accessControlManager(),
            abi.encodeWithSignature("isGovernor(address)", updater),
            abi.encode(true)
        );
        vm.prank(updater);
        distributor.updateTree(IMerklDistributorLike.MerkleTree(root, bytes32(0)));
        vm.warp(distributor.endOfDisputePeriod());
        assertEq(distributor.getMerkleRoot(), root, "tree is live after the dispute period");
    }

    function _setTwoLeafRoot(address[] memory tokens, uint256[] memory amounts)
        internal
        returns (bytes32[][] memory proofs)
    {
        bytes32 leaf0 = keccak256(abi.encode(address(protector), tokens[0], amounts[0]));
        bytes32 leaf1 = keccak256(abi.encode(address(protector), tokens[1], amounts[1]));
        _merklSetRoot(leaf0 < leaf1 ? keccak256(abi.encode(leaf0, leaf1)) : keccak256(abi.encode(leaf1, leaf0)));
        proofs = new bytes32[][](2);
        proofs[0] = new bytes32[](1);
        proofs[0][0] = leaf1;
        proofs[1] = new bytes32[](1);
        proofs[1][0] = leaf0;
    }

    function _assertReaderConfig(address aavePool, address aaveDataProvider, address configurator, address rewards)
        internal
        view
    {
        assertEq(chainConfig.aavePool, aavePool, "Aave pool of the chain config");
        assertEq(chainConfig.aaveDataProvider, aaveDataProvider, "Aave data provider of the chain config");
        assertEq(chainConfig.compoundConfigurator, configurator, "Compound configurator of the chain config");
        assertEq(chainConfig.compoundRewards, rewards, "CometRewards of the chain config");
        assertEq(reader.AAVE_CONTRACT(), aavePool, "reader Aave pool");
        assertEq(address(reader.COMPOUND_CONFIGURATOR()), configurator, "reader Compound configurator");
        assertEq(reader.COMPOUND_REWARDS(), rewards, "reader CometRewards");
    }
}

/// @notice Tests of the chains whose Comet USDC market takes collateral: every chain but Polygon, where the market is
///         wound down (all collateral caps are zero).
abstract contract LendCometBorrowForkBase is LendForkBase {
    // a Comet borrow this much above the loan makes the migration batch a mixed change (see the Aave-to-Comet test)
    uint256 internal constant MIGRATION_TOP_UP = 500e6;

    /// @dev Absorb by a third party after the Comet price of WETH is mocked 20 % down; the borrow is 95 % of the borrow
    ///      capacity, so 0.95 * borrowCF > 0.8 * liquidateCF holds on every chain.
    function test_CometAbsorbedPositionStaysInNav() external {
        ChainSetup memory c = _chain();
        _deployProtector(address(0), address(0), true);
        _fund(c.weth, 5 ether);
        ICometAbsorbLike market = ICometAbsorbLike(c.cometUsdc);
        address base = ICometLike(c.cometUsdc).baseToken();
        ICometAbsorbLike.AssetInfo memory info = market.getAssetInfoByAddress(c.weth);
        uint256 baseUnit = 10 ** IERC20Extended(base).decimals();
        uint256 capacityUsd18 = Math.mulDiv(_usdValue18(_coin(c.weth), 5 ether), info.borrowCollateralFactor, 1e18);
        uint256 borrowAmount = Math.mulDiv(capacityUsd18 * 95 / 100, baseUnit, _usdValue18(_coin(base), baseUnit));
        comets.push(c.cometUsdc);
        ProtocolAction[] memory open = new ProtocolAction[](3);
        open[0] = _activateContract(COMET_SLOT, abi.encode(c.cometUsdc));
        open[1] = _cometSupply(c.weth, 5 ether, 5 ether);
        open[2] = _cometWithdraw(base, borrowAmount);
        _batch(open);

        (uint80 round, int256 price,,, uint80 answered) = IChainlinkAggregator(info.priceFeed).latestRoundData();
        vm.mockCall(
            info.priceFeed,
            abi.encodeWithSignature("latestRoundData()"),
            abi.encode(round, price * 80 / 100, vm.getBlockTimestamp(), vm.getBlockTimestamp(), answered)
        );
        assertTrue(market.isLiquidatable(address(protector)), "position is liquidatable");
        address[] memory accounts = new address[](1);
        accounts[0] = address(protector);
        address absorber = makeAddr("absorber");
        vm.prank(absorber);
        market.absorb(absorber, accounts);

        assertEq(ICometLike(c.cometUsdc).collateralBalanceOf(address(protector), c.weth), 0, "collateral seized");
        assertEq(ICometLike(c.cometUsdc).borrowBalanceOf(address(protector)), 0, "debt absorbed");
        // the Protector keeps the batch prices in transient storage for the whole test transaction, so NAV is compared
        // after the mock is lifted (the Comet feed of the collateral may be the basket feed itself)
        vm.clearMockedCalls();
        _assertNav("Comet: absorbed position");

        if (ICometLike(c.cometUsdc).balanceOf(address(protector)) > 0) {
            _run(_cometWithdraw(base, type(uint256).max));
        }
        _assertNav("Comet: leftover of the absorbed position withdrawn");
        _cometRemove();
    }

    /// @dev LEND K-1, accepted (decision 134, accepted-findings "A flash loan whose only net effect is the premium is
    ///      rejected"): debt moved from Comet to Aave by an Aave flash loan. The nested actions repay the Comet debt,
    ///      move the collateral and borrow the loan plus premium on Aave; the action grows no token, its only effect is
    ///      the premium, so the guard refuses it with E_56 and both positions stay where they were.
    function test_AaveFlashLoanMigratingCometBorrowToAaveRefusedAsPremiumOnly() external {
        ChainSetup memory c = _chain();
        _deployProtector(address(0), address(0), true);
        _enter(10 ether);
        comets.push(c.cometUsdc);
        aaveOn = true;
        ProtocolAction[] memory open = new ProtocolAction[](4);
        open[0] = _activateContract(COMET_SLOT, abi.encode(c.cometUsdc));
        open[1] = _activateContract(AAVE_INDEX, hex"00");
        open[2] = _cometSupply(c.weth, 10 ether, 10 ether);
        open[3] = _cometWithdraw(c.usdc, 5_000e6);
        _batch(open);
        _assertNav("Comet borrow opened");

        uint256 owed = ICometLike(c.cometUsdc).borrowBalanceOf(address(protector));
        uint256 premium = _flashPremium(owed);
        ProtocolAction[] memory nested = new ProtocolAction[](4);
        nested[0] = _cometSupply(c.usdc, type(uint256).max, type(uint256).max);
        nested[1] = _cometWithdraw(c.weth, 10 ether);
        nested[2] = _aaveSupply(c.weth, 10 ether);
        nested[3] = _aaveBorrow(c.usdc, owed + premium);
        ProtocolAction[] memory flash = new ProtocolAction[](1);
        flash[0] = _aaveFlashLoan(c.usdc, owed, owed + premium, nested);
        vm.prank(PILOT);
        vm.expectRevert(bytes("E_56"));
        protector.performMultipleActions(flash, new bytes(0));

        assertEq(ICometLike(c.cometUsdc).borrowBalanceOf(address(protector)), owed, "Comet debt stays");
        assertEq(ICometLike(c.cometUsdc).collateralBalanceOf(address(protector), c.weth), 10 ether, "collateral stays");
        _assertNav("nothing moved");
    }

    /// @dev R-LEND-2 = K-03 = CHK-FLASH-2, accepted (decision 204): debt moved from Aave to Comet by an Aave flash
    ///      loan. A nested Aave repay with its own USDC approval would reset the pool's allowance for the loan to zero;
    ///      by the recipe it carries no approved_tokens and spends the outer allowance of loan + premium + repay.
    ///      The Comet borrow is MIGRATION_TOP_UP above the loan plus premium: the
    ///      batch is then a mixed change within the 1 % limit, and the premium-only rule of LEND K-1 is not what is
    ///      tested here.
    function test_AaveFlashLoanMigratesAaveBorrowToComet() external {
        ChainSetup memory c = _chain();
        _deployProtector(address(0), address(0), true);
        _enter(10 ether);
        comets.push(c.cometUsdc);
        aaveOn = true;
        ProtocolAction[] memory open = new ProtocolAction[](4);
        open[0] = _activateContract(COMET_SLOT, abi.encode(c.cometUsdc));
        open[1] = _activateContract(AAVE_INDEX, hex"00");
        open[2] = _aaveSupply(c.weth, 10 ether);
        open[3] = _aaveBorrow(c.usdc, 5_000e6);
        _batch(open);

        (,, address usdcDebt) = IAaveDataProviderLike(chainConfig.aaveDataProvider).getReserveTokensAddresses(c.usdc);
        uint256 owed = IERC20Extended(usdcDebt).balanceOf(address(protector));
        uint256 premium = _flashPremium(owed);
        ProtocolAction[] memory nested = new ProtocolAction[](4);
        nested[0] = _aaveRepay(c.usdc, type(uint256).max, 0);
        nested[0].approved_tokens = new IERC20Extended[](0);
        nested[0].approved_amounts = new uint256[](0);
        nested[1] = _aaveWithdraw(c.weth, type(uint256).max);
        nested[2] = _cometSupply(c.weth, 10 ether - 2, 10 ether - 2);
        nested[3] = _cometWithdraw(c.usdc, owed + premium + MIGRATION_TOP_UP);
        int256 navBefore = protector.getMainTokenTotalBalance();
        _run(_aaveFlashLoan(c.usdc, owed, owed + premium + owed, nested));

        assertEq(IERC20Extended(usdcDebt).balanceOf(address(protector)), 0, "Aave debt repaid");
        assertApproxEqAbs(
            ICometLike(c.cometUsdc).borrowBalanceOf(address(protector)),
            owed + premium + MIGRATION_TOP_UP,
            2,
            "debt on Comet"
        );
        assertEq(IERC20Extended(c.usdc).allowance(address(protector), chainConfig.aavePool), 0, "no allowance left");
        assertApproxEqAbs(
            navBefore - protector.getMainTokenTotalBalance(),
            int256(_mainValue(_coin(c.usdc), premium)),
            3,
            "migration costs the flash-loan premium"
        );
        _assertNav("debt migrated to Comet");
    }
}
