// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtectorV2} from "../ProtectorV2.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {BalanceReport, newReport, findPriceSlot} from "./libraries/BalanceAccumulator.sol";
import {IMorphoStaticTyping, Id, MarketParams, Market} from "../interfaces/morpho/IMorphoMarket.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IMorphoOracle} from "../interfaces/morpho/IMorphoOracle.sol";
import {IIrm} from "../interfaces/morpho/IIrm.sol";

/// @notice Library that classifies Protector lending and borrowing on Morpho Blue markets and Morpho flash loans, and
///         reports the Protector's supply, collateral and debt.
/// @dev reader_data of a market slot is abi.encode(bytes32 market_id). Both sides of a market are allowed: supply and
///      withdraw of the loan token as a lender, and supply and withdraw collateral, borrow and repay as a borrower.
///      The flash loan slot allows only flashLoan.
library MorphoMarketLibrary {
    uint256 internal constant MIN_HEALTH_FACTOR_WAD = 1.05e18;

    /// @dev Morpho fixed-point unit. Rates and `wTaylorCompounded` work in WAD scale.
    uint256 internal constant WAD = 1e18;
    /// @dev `SharesMathLib.VIRTUAL_ASSETS` — additive offset on assets side of share conversions.
    uint256 internal constant VIRTUAL_ASSETS = 1;
    /// @dev `SharesMathLib.VIRTUAL_SHARES` — additive offset on shares side, anti-inflation buffer.
    uint256 internal constant VIRTUAL_SHARES = 1e6;
    /// @dev Factorial denominators in the three-term Taylor expansion of `e^(rate*elapsed) - 1`:
    ///      x^2 / 2! contributes the second term, x^3 / 3! the third.
    uint256 internal constant TAYLOR_SECOND_FACTORIAL = 2;
    uint256 internal constant TAYLOR_THIRD_FACTORIAL = 3;

    /// @notice Morpho Blue calls allowed: loan token supply and withdrawal, collateral supply and withdrawal, borrow and
    ///         repay on a market slot, and flashLoan on the flash loan slot.
    bytes4 internal constant MORPHO_MARKET_SUPPLY =
        bytes4(keccak256("supply((address,address,address,address,uint256),uint256,uint256,address,bytes)"));
    bytes4 internal constant MORPHO_MARKET_WITHDRAW =
        bytes4(keccak256("withdraw((address,address,address,address,uint256),uint256,uint256,address,address)"));
    bytes4 internal constant MORPHO_MARKET_SUPPLY_COLLATERAL =
        bytes4(keccak256("supplyCollateral((address,address,address,address,uint256),uint256,address,bytes)"));
    bytes4 internal constant MORPHO_MARKET_BORROW =
        bytes4(keccak256("borrow((address,address,address,address,uint256),uint256,uint256,address,address)"));
    bytes4 internal constant MORPHO_MARKET_REPAY =
        bytes4(keccak256("repay((address,address,address,address,uint256),uint256,uint256,address,bytes)"));
    bytes4 internal constant MORPHO_MARKET_WITHDRAW_COLLATERAL =
        bytes4(keccak256("withdrawCollateral((address,address,address,address,uint256),uint256,address,address)"));
    bytes4 internal constant MORPHO_MARKET_FLASH_LOAN = bytes4(keccak256("flashLoan(address,uint256,bytes)"));

    /// @notice Sends flashLoan on the flash loan slot, and the two lender and four borrower calls on a market slot, to
    ///         calldata verification; anything else is NOT_ALLOWED.
    /// @param protector Protector executing the action.
    /// @param selector First 4 bytes of the action calldata.
    /// @param morpho Morpho Blue singleton.
    /// @param contract_index Reader slot of the action.
    /// @param is_flash_loan_slot True for the dedicated flash loan slot.
    /// @return Action type.
    /// @return Callee, Morpho; zero when not allowed.
    /// @return Approval receiver, Morpho; zero when not allowed.
    function getActionTypeBySelector(
        ProtectorV2 protector,
        bytes4 selector,
        address morpho,
        uint8 contract_index,
        bool is_flash_loan_slot
    ) external view returns (ActionType, address, address) {
        if (selector == MORPHO_MARKET_FLASH_LOAN) {
            if (!is_flash_loan_slot || morpho == address(0)) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
            return (ActionType.CALLDATA_VERIFICATION_NEEDED, morpho, morpho);
        }
        if (is_flash_loan_slot) return (ActionType.NOT_ALLOWED, address(0), address(0));

        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (abi.decode(protocol_data, (bytes32)) == bytes32(0)) {
            return (ActionType.NOT_ALLOWED, address(0), address(0));
        }
        if (
            selector == MORPHO_MARKET_SUPPLY || selector == MORPHO_MARKET_WITHDRAW
                || selector == MORPHO_MARKET_SUPPLY_COLLATERAL || selector == MORPHO_MARKET_BORROW
                || selector == MORPHO_MARKET_REPAY || selector == MORPHO_MARKET_WITHDRAW_COLLATERAL
        ) {
            return (ActionType.CALLDATA_VERIFICATION_NEEDED, morpho, morpho);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Validates Morpho calls. flashLoan: non-zero amount of an accounted token, and the callback runs only
    ///         performCallbackActions. Market calls: the market params must hash to the slot's market id, the position
    ///         is the Protector's, withdrawn and borrowed funds go to the Protector, and no callback data is passed.
    /// @dev Morpho pulls the flash loan back after the callback, so approvals go to Morpho.
    /// @param protector Protector executing the action.
    /// @param data Full action calldata, selector included.
    /// @param morpho Morpho Blue singleton.
    /// @param contract_index Reader slot of the action.
    /// @param is_flash_loan_slot True for the dedicated flash loan slot.
    /// @return ALLOWED_WITH_CALLBACK_AND_BALANCE_DELTA_LIMIT for flashLoan, ALLOWED_WITH_BALANCE_ROUNDING for market
    ///         calls, NOT_ALLOWED otherwise.
    /// @return Callee, Morpho; zero when not allowed.
    /// @return Approval receiver, Morpho; zero when not allowed.
    function getActionTypeByCalldata(
        ProtectorV2 protector,
        bytes calldata data,
        address morpho,
        uint8 contract_index,
        bool is_flash_loan_slot
    ) external view returns (ActionType, address, address) {
        if (data.length < 4) return (ActionType.NOT_ALLOWED, address(0), address(0));
        bytes4 selector = bytes4(data[0:4]);

        if (selector == MORPHO_MARKET_FLASH_LOAN) {
            if (!is_flash_loan_slot || morpho == address(0)) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }

            (address flash_token, uint256 assets, bytes memory callback_data) =
                abi.decode(data[4:], (address, uint256, bytes));
            if (assets == 0 || flash_token == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));

            if (callback_data.length < 4 || bytes4(callback_data) != ProtectorV2.performCallbackActions.selector) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }

            // An untracked token would be invisible to the balance check that bounds the whole callback
            if (!_isAccountedToken(protector, flash_token)) return (ActionType.NOT_ALLOWED, address(0), address(0));

            return (ActionType.ALLOWED_WITH_CALLBACK_AND_BALANCE_DELTA_LIMIT, morpho, morpho);
        }
        if (is_flash_loan_slot) return (ActionType.NOT_ALLOWED, address(0), address(0));

        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
        Id expectedMarketId = Id.wrap(abi.decode(protocol_data, (bytes32)));
        if (Id.unwrap(expectedMarketId) == bytes32(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));

        if (selector == MORPHO_MARKET_SUPPLY) {
            (MarketParams memory mp,,, address onBehalf, bytes memory callbackData) =
                abi.decode(data[4:], (MarketParams, uint256, uint256, address, bytes));
            if (!(keccak256(abi.encode(mp)) == Id.unwrap(expectedMarketId))) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
            if (onBehalf != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (callbackData.length != 0) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, morpho, morpho);
        }

        if (selector == MORPHO_MARKET_WITHDRAW) {
            (MarketParams memory mp,,, address onBehalf, address receiver) =
                abi.decode(data[4:], (MarketParams, uint256, uint256, address, address));
            if (!(keccak256(abi.encode(mp)) == Id.unwrap(expectedMarketId))) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
            if (onBehalf != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (receiver != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, morpho, morpho);
        }

        if (selector == MORPHO_MARKET_SUPPLY_COLLATERAL) {
            (MarketParams memory mp,, address onBehalf, bytes memory callbackData) =
                abi.decode(data[4:], (MarketParams, uint256, address, bytes));
            if (!(keccak256(abi.encode(mp)) == Id.unwrap(expectedMarketId))) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
            if (onBehalf != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (callbackData.length != 0) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, morpho, morpho);
        }

        if (selector == MORPHO_MARKET_BORROW) {
            (MarketParams memory mp, uint256 assets, uint256 shares, address onBehalf, address receiver) =
                abi.decode(data[4:], (MarketParams, uint256, uint256, address, address));
            if (!(keccak256(abi.encode(mp)) == Id.unwrap(expectedMarketId))) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
            if (onBehalf != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (receiver != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (!_isHealthyAfter(protector, IMorphoStaticTyping(morpho), expectedMarketId, mp, assets, shares, 0)) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, morpho, morpho);
        }

        if (selector == MORPHO_MARKET_REPAY) {
            (MarketParams memory mp,,, address onBehalf, bytes memory callbackData) =
                abi.decode(data[4:], (MarketParams, uint256, uint256, address, bytes));
            if (!(keccak256(abi.encode(mp)) == Id.unwrap(expectedMarketId))) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
            if (onBehalf != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (callbackData.length != 0) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, morpho, morpho);
        }

        if (selector == MORPHO_MARKET_WITHDRAW_COLLATERAL) {
            (MarketParams memory mp, uint256 assets, address onBehalf, address receiver) =
                abi.decode(data[4:], (MarketParams, uint256, address, address));
            if (!(keccak256(abi.encode(mp)) == Id.unwrap(expectedMarketId))) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
            if (onBehalf != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (receiver != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (!_isHealthyAfter(protector, IMorphoStaticTyping(morpho), expectedMarketId, mp, 0, 0, assets)) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, morpho, morpho);
        }

        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    function _accruedTotals(MarketParams memory mp, Market memory market)
        internal
        view
        returns (
            uint256 accrued_total_supply_assets,
            uint256 accrued_total_supply_shares,
            uint256 accrued_total_borrow_assets
        )
    {
        accrued_total_supply_assets = uint256(market.totalSupplyAssets);
        accrued_total_supply_shares = uint256(market.totalSupplyShares);
        accrued_total_borrow_assets = uint256(market.totalBorrowAssets);
        uint256 elapsed = block.timestamp - uint256(market.lastUpdate);
        if (elapsed > 0 && mp.irm != address(0)) {
            uint256 borrow_rate = IIrm(mp.irm).borrowRateView(mp, market);
            uint256 rate_n = borrow_rate * elapsed;
            uint256 second_term = (rate_n * rate_n) / (TAYLOR_SECOND_FACTORIAL * WAD);
            uint256 third_term = (second_term * rate_n) / (TAYLOR_THIRD_FACTORIAL * WAD);
            uint256 compounded = rate_n + second_term + third_term;

            uint256 interest = (accrued_total_borrow_assets * compounded) / WAD;
            accrued_total_borrow_assets += interest;
            accrued_total_supply_assets += interest;

            // Morpho pays its fee by minting supply shares to the fee recipient, priced before the fee is added
            if (market.fee != 0) {
                uint256 fee_amount = (interest * uint256(market.fee)) / WAD;
                accrued_total_supply_shares += (fee_amount * (accrued_total_supply_shares + VIRTUAL_SHARES))
                    / (accrued_total_supply_assets - fee_amount + VIRTUAL_ASSETS);
            }
        }
    }

    function _isHealthyAfter(
        ProtectorV2 protector,
        IMorphoStaticTyping morpho,
        Id id,
        MarketParams memory mp,
        uint256 assets,
        uint256 shares,
        uint256 withdrawn
    ) internal view returns (bool) {
        (, uint128 borrow_shares, uint128 collateral) = morpho.position(id, address(protector));
        if (borrow_shares == 0 && assets == 0 && shares == 0) return true;
        if (withdrawn > collateral) return false;
        (
            uint128 supply_assets,
            uint128 supply_shares,
            uint128 borrow_assets,
            uint128 total_borrow_shares,
            uint128 last_update,
            uint128 fee
        ) = morpho.market(id);
        (,, uint256 accrued_borrow) = _accruedTotals(
            mp, Market(supply_assets, supply_shares, borrow_assets, total_borrow_shares, last_update, fee)
        );
        if (assets != 0) {
            shares = Math.mulDiv(
                assets,
                uint256(total_borrow_shares) + VIRTUAL_SHARES,
                accrued_borrow + VIRTUAL_ASSETS,
                Math.Rounding.Ceil
            );
        } else if (shares != 0) {
            assets = Math.mulDiv(
                shares,
                accrued_borrow + VIRTUAL_ASSETS,
                uint256(total_borrow_shares) + VIRTUAL_SHARES,
                Math.Rounding.Floor
            );
        }
        uint256 debt = Math.mulDiv(
            uint256(borrow_shares) + shares,
            accrued_borrow + assets + VIRTUAL_ASSETS,
            uint256(total_borrow_shares) + shares + VIRTUAL_SHARES,
            Math.Rounding.Ceil
        );
        uint256 max_borrow = Math.mulDiv(
            Math.mulDiv(uint256(collateral) - withdrawn, IMorphoOracle(mp.oracle).price(), 1e36), mp.lltv, WAD
        );
        return debt <= Math.mulDiv(max_borrow, 1e18, MIN_HEALTH_FACTOR_WAD);
    }

    /// @notice Reports the Protector's supply, collateral and debt in the slot's market; an empty slot reports nothing.
    /// @dev Supply and debt include interest up to now: the market's borrow rate is compounded over the time since the
    ///      last update the same way Morpho does (three-term Taylor), the interest is added to both supply and borrow
    ///      totals, and the market fee is minted to the fee recipient as supply shares. Supply shares are converted to
    ///      assets rounding down, borrow shares rounding up. Supply or collateral in a token that is not accounted
    ///      is skipped; debt in a loan token that is not accounted makes the whole market report nothing.
    /// @param protector Protector whose position is reported.
    /// @param morpho Morpho Blue singleton.
    /// @param contract_index Reader slot of the market, in the Morpho market range.
    /// @return report Up to three entries in token units: supply, collateral and debt.
    function addTokenBalances(ProtectorV2 protector, IMorphoStaticTyping morpho, uint8 contract_index)
        external
        view
        returns (BalanceReport memory report)
    {
        report = newReport(3);

        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length == 0) return report;
        require(protocol_data.length == 32, "MRPM: data");
        Id id = Id.wrap(abi.decode(protocol_data, (bytes32)));
        require(Id.unwrap(id) != bytes32(0), "MRPM: market");

        (address loan_token, address collateral_token, address oracle, address irm_addr, uint256 lltv) =
            morpho.idToMarketParams(id);

        (uint256 supply_shares, uint128 borrow_shares, uint128 collateral) = morpho.position(id, address(protector));
        (
            uint128 total_supply_assets,
            uint128 total_supply_shares,
            uint128 total_borrow_assets,
            uint128 total_borrow_shares,
            uint128 last_update,
            uint128 fee
        ) = morpho.market(id);

        (IERC20Extended[] memory tokens,,) = protector.getTokensInfo(false, false, true);

        bool collateral_found = true;
        if (collateral > 0) {
            (collateral_found,) = findPriceSlot(protector, tokens, IERC20Extended(collateral_token));
        }

        uint256 supply_assets;
        uint256 borrow_assets;
        if (supply_shares > 0 || borrow_shares > 0) {
            (
                uint256 accrued_total_supply_assets,
                uint256 accrued_total_supply_shares,
                uint256 accrued_total_borrow_assets
            ) = _accruedTotals(
                MarketParams(loan_token, collateral_token, oracle, irm_addr, lltv),
                Market(
                    total_supply_assets, total_supply_shares, total_borrow_assets, total_borrow_shares, last_update, fee
                )
            );

            supply_assets = (supply_shares * (accrued_total_supply_assets + VIRTUAL_ASSETS))
                / (accrued_total_supply_shares + VIRTUAL_SHARES);

            uint256 shares_denominator = uint256(total_borrow_shares) + VIRTUAL_SHARES;
            uint256 numerator =
                uint256(borrow_shares) * (accrued_total_borrow_assets + VIRTUAL_ASSETS) + (shares_denominator - 1);
            borrow_assets = numerator / shares_denominator;
        }

        bool loan_found = true;
        if (supply_assets > 0 || borrow_assets > 0) {
            (loan_found,) = findPriceSlot(protector, tokens, IERC20Extended(loan_token));
        }
        if (borrow_assets > 0 && !loan_found) return report;

        if (loan_found) report.reportBalance(IERC20Extended(loan_token), supply_assets, false);
        if (collateral_found) report.reportBalance(IERC20Extended(collateral_token), uint256(collateral), false);
        report.reportBalance(IERC20Extended(loan_token), borrow_assets, true);
    }

    /// @notice Accepts a slot payload naming a market that is in this chain's allow-list, has accounted loan and
    ///         collateral tokens, has been created on Morpho, and that no other slot of the range already stores.
    /// @param protector Protector storing the payload.
    /// @param morpho Morpho Blue singleton.
    /// @param contract_index Reader slot being written.
    /// @param range_start First slot of the Morpho market range.
    /// @param range_length Number of slots in the Morpho market range.
    /// @param data Payload to store, abi.encode(bytes32 market_id).
    /// @return True if the payload may be stored.
    function isMarketAllowed(
        ProtectorV2 protector,
        IMorphoStaticTyping morpho,
        uint8 contract_index,
        uint8 range_start,
        uint8 range_length,
        bytes calldata data
    ) external view returns (bool) {
        if (data.length != 32) return false;
        if (!_isUniqueInRange(protector, contract_index, range_start, range_length, data)) return false;

        Id id = Id.wrap(abi.decode(data, (bytes32)));
        if (Id.unwrap(id) == bytes32(0)) return false;
        if (!_isAllowedMarket(id)) return false;

        (address loan_token, address collateral_token, , , ) = morpho.idToMarketParams(id);
        if (!_isAccountedToken(protector, loan_token) || !_isAccountedToken(protector, collateral_token)) return false;

        (, , , , uint128 last_update,) = morpho.market(id);
        return last_update != 0;
    }

    /// @notice Returns the Morpho Blue market ids allowed on a chain.
    /// @param chainId Chain to list the markets for.
    /// @return Allowed market ids.
    function getAllowedMarkets(uint256 chainId) external pure returns (bytes32[] memory) {
        return _allowedMarkets(chainId);
    }

    /// @notice True if the market id is in this chain's allow-list.
    /// @param id Market id to check.
    /// @return True if the market is allowed.
    function _isAllowedMarket(Id id) private view returns (bool) {
        bytes32 raw = Id.unwrap(id);
        bytes32[] memory list = _allowedMarkets(block.chainid);
        for (uint256 i; i < list.length; i++) {
            if (list[i] == raw) return true;
        }
        return false;
    }

    /// @notice Allow-list of Morpho Blue market ids by chain id: 1, 8453, 137, 42161, 10 and 4663; empty elsewhere.
    /// @param chainId Chain to list the markets for.
    /// @return list Allowed market ids.
    function _allowedMarkets(uint256 chainId) private pure returns (bytes32[] memory list) {
        if (chainId == 1) {
            list = new bytes32[](43);
            list[0] = 0x64d65c9a2d91c36d56fbc42d69e979335320169b3df63bf92789e2c8883fcc64;
            list[1] = 0xe7e9694b754c4d4f7e21faf7223f6fa71abaeb10296a4c43a54a7977149687d2;
            list[2] = 0x3a85e619751152991742810df6ec69ce473daef99e28a64ab2340d7b7ccfee49;
            list[3] = 0x88a18b2f4d94e7ad27a381b15531c06abf05a7c99dd5d3c3679875fed6f7e742;
            list[4] = 0x3274643db77a064abd3bc851de77556a4ad2e2f502f4f0c80845fa8f909ecf0b;
            list[5] = 0x15bb2a6af0c909eed19fb1f2ceeead34ecbdcba626de752c6b09389ee14eec32;
            list[6] = 0xb8fc70e82bc5bb53e773626fcc6a23f7eefa036918d7ef216ecfb1950a94a85e;
            list[7] = 0xa921ef34e2fc7a27ccc50ae7e4b154e16c9799d3387076c421423ef52ac4df99;
            list[8] = 0xc9629945524f3fde56c7e8854a6c3d48e76b9d97236abbe73c750fcc7aeb8501;
            list[9] = 0xe51f9aaad25d0e755429cf77076b3c2d37cb1228ed81f8a5482f2102c220eef5;
            list[10] = 0x7e585a933ffe8443c371b4f8cfeb4430f5f6a14c2f32a898c26662c67a1cb8b8;
            list[11] = 0x09dc9e7eb5d8fc54b2bc41d1135fd4e99057a580f680321faeb90c7a21e631c1;
            list[12] = 0xbc99de6a88904cd0e69042ad6f266e63182801f030c636507c3caf590ffd84fe;
            list[13] = 0x85d59152eeeab7ca024804895b358868d8dd1e134171be400d7792d5604a212c;
            list[14] = 0xea4bfb18df0ee6bffb7b3f0270899a8adb92ab6b684709634c8276128813cfd4;
            list[15] = 0x6a7e36eb088bd501d73f7ab4c5b8671358559341a78ce521c9e499dc0bc642b9;
            list[16] = 0x4fe72543c5c95cd6b5f3cb516cd235ba882e2e705fe3424db6f99dfe5811d0d3;
            list[17] = 0xb323495f7e4148be5643a4ea4a8221eef163e4bccfdedc2a6f4696baacbc86cc;
            list[18] = 0x90ef0c5a0dc7c4de4ad4585002d44e9d411d212d2f6258e94948beecf8b4c0d5;
            list[19] = 0xc0ae375fd761ff19b3f04de5534c0f1ec110f80e1c2ede27c42c1c43c3040394;
            list[20] = 0x6a57d77b9a173c5ed10d432e7009dd1ee9a97fac62a7bc970b4bd715e2fff5c8;
            list[21] = 0x37e7484d642d90f14451f1910ba4b7b8e4c3ccdd0ec28f8b2bdb35479e472ba7;
            list[22] = 0x3c5a244b778095e1e1b2e44b7c2ecc9bf4fda9cd85cc22740e09205a7a4bf510;
            list[23] = 0xd0e50cdac92fe2172043f5e0c36532c6369d24947e40968f34a5e8819ca9ec5d;
            list[24] = 0x34377fc4f617c51818e92c79df31ff270c6a91bc94ad32e367fdf59b9f4ac5dd;
            list[25] = 0x94b823e6bd8ea533b4e33fbc307faea0b307301bc48763acc4d4aa4def7636cd;
            list[26] = 0xba5bb3ccec8df00a56ac1f4d97ae0fd1461f262b6d4f29631bdec717fa6017fd;
            list[27] = 0xab3196447663a41382ba4b4d55eab3fa702ee2cf071db224fd72492953040056;
            list[28] = 0xffd010618ed3cb39bb2c5de0e3e58d3d2ec9f52187a180f29723c31756a939bc;
            list[29] = 0x2cbfb38723a8d9a2ad1607015591a78cfe3a5949561b39bde42c242b22874ec0;
            list[30] = 0xf5c5df23559b0fb56560a7578ea17d81e245153ba64b8132df026c9358864d27;
            list[31] = 0x85c7f4374f3a403b36d54cc284983b2b02bbd8581ee0f3c36494447b87d9fcab;
            list[32] = 0x12dbf4937132ff2c6445212519295ce9afbee3c765ba626af5b197fe6c3941a0;
            list[33] = 0x62aad0b7cfadc9d66eafe559ecd2a084f74062f396c193973b124db9fee481c4;
            list[34] = 0xd8a8e6667f58aa9229e8979bd619742b1660ee856c200a93e407dbccb7222323;
            list[35] = 0x45671fb8d5dea1c4fbca0b8548ad742f6643300eeb8dbd34ad64a658b2b05bca;
            list[36] = 0xa4774e3e693fff2ebd1dcbbd69b1b0a5b9bb0ccc753bfda5dd07bdac97c4818a;
            list[37] = 0xc2c53d2b868e163da71de14a5113cc2743fc9b5ad7488334720ed2846566a8f6;
            list[38] = 0xb7843fe78e7e7fd3106a1b939645367967d1f986c2e45edb8932ad1896450877;
            list[39] = 0xbe50eed784490d6c32f398902b55eb5e1bd5af89e1f554993ad5fea899be090b;
            list[40] = 0xb374528d44b6ab6e0cecc87e0481f45d892f38baec90c1d318851969ec14ea5f;
            list[41] = 0x2f4ea313fb7df23a82c19d95e8b90acc8179bd053e0d9ef745cdf28d6a49499c;
            list[42] = 0xbf02d6c6852fa0b8247d5514d0c91e6c1fbde9a168ac3fd2033028b5ee5ce6d0;
        } else if (chainId == 8453) {
            list = new bytes32[](8);
            list[0] = 0x9103c3b4e834476c9a62ea009ba2c884ee42e94e6e314a26f04d312434191836;
            list[1] = 0x8793cf302b8ffd655ab97bd1c695dbd967807e8367a65cb2f4edaf1380ba1bda;
            list[2] = 0x54cf9be57fdfa6457a660991907434ff9d295c465a603a50126ff647d50b7354;
            list[3] = 0x0ca10126f6c94cbd9cf0a48cc9516ae5e3dec5aa68303e6d988ee37c5149bf0d;
            list[4] = 0x13c42741a359ac4a8aa8287d2be109dcf28344484f91185f9a79bd5a805a55ae;
            list[5] = 0x1c21c59df9db44bf6f645d854ee710a8ca17b479451447e9f56758aee10a2fad;
            list[6] = 0x3a4048c64ba1b375330d376b1ce40e4047d03b47ab4d48af484edec9fec801ba;
            list[7] = 0x84662b4f95b85d6b082b68d32cf71bb565b3f22f216a65509cc2ede7dccdfe8c;
        } else if (chainId == 137) {
            list = new bytes32[](1);
            list[0] = 0x1cfe584af3db05c7f39d60e458a87a8b2f6b5d8c6125631984ec489f1d13553b;
        } else if (chainId == 42161) {
            list = new bytes32[](11);
            list[0] = 0x33e0c8ab132390822b07e5dc95033cf250c963153320b7ffca73220664da2ea0;
            list[1] = 0xe6392ff19d10454b099d692b58c361ef93e31af34ed1ef78232e07c78fe99169;
            list[2] = 0xd09404e9512e1341321c8ae3bd663fab7087582142ac61486635a6c072c2af12;
            list[3] = 0xde895fd4a9d1ca693485fcfc2ee47d8c3b47f810bbce3c965c60d97b855d4ed2;
            list[4] = 0xe0432ceb599fbe41defbd62fe8e914824af9d891a0a92c39de7063176c8e480b;
            list[5] = 0xca83d02be579485cc10945c9597a6141e772f1cf0e0aa28d09a327b6cbd8642c;
            list[6] = 0x571cb3ac535d61d92026c071ef1df4794d0bbbe1755f916ff640746f81b52af4;
            list[7] = 0x77fe2f7c2dd6f4da6bc5f445b06052ff8df55cb70cfce9afc16ec3c69a5fd3a3;
            list[8] = 0xac6a118134cc4208a22534b041a83f4ac5ca42e2ab9ea732ee53c44b7deebc62;
            list[9] = 0xed06d9e82d7c35ca80d3983194e15462a96202bd875800af18183321f4611868;
            list[10] = 0x209fa1520640f664f59f7c1f955d52e8b81ead826edf439b48254d21d24b97a9;
        } else if (chainId == 10) {
            list = new bytes32[](5);
            list[0] = 0x8e77af0efaf4a3d59f37126c77f6f0ee7b56bcb1363c0986b8f6087b93ba833e;
            list[1] = 0xba3c3f6e38c5767a2c288fe5d8bb2bd493a8de3b573e7f0d3c17eddd6b6ac861;
            list[2] = 0x80aa1cba2c5907533b5f4e454786c9628ffe8e4ed1a9edcf139325c0fcf09d01;
            list[3] = 0x173b66359f0741b1c7f1963075cd271c739b6dc73b658e108a54ce6febeb279b;
            list[4] = 0xc7ae57c1998c67a4c21804df606db1309b68a518ba5acc8b1dc3ffcb1b26b071;
        } else if (chainId == 4663) {
            list = new bytes32[](3);
            list[0] = 0xc845da65a020ddca5f132efa8fea79676d8edfdea504226a4c01e7a9e34cddd6;
            list[1] = 0x919a9b6b94dae7c86620eaf7a08e597aae8a4c3a9e9c7671771fbaf62b6b61c7;
            list[2] = 0x0309c02dabf0be02682af1a2bde9a457f4df0f0b6bc889cde3f948e5315e4114;
        } else {
            list = new bytes32[](0);
        }
    }

    /// @notice True if no other slot of the range stores the same payload.
    /// @dev Two slots with the same market would report the same position twice.
    /// @param protector Protector storing the payload.
    /// @param currentIndex Reader slot being written, skipped in the comparison.
    /// @param rangeStart First slot of the Morpho market range.
    /// @param rangeLength Number of slots in the Morpho market range.
    /// @param data Payload to store.
    /// @return True if the payload is unique within the range.
    function _isUniqueInRange(
        ProtectorV2 protector,
        uint8 currentIndex,
        uint8 rangeStart,
        uint8 rangeLength,
        bytes calldata data
    ) internal view returns (bool) {
        bytes32 needle = bytes32(data);
        for (uint8 i = rangeStart; i < rangeStart + rangeLength; i++) {
            if (i == currentIndex) continue;
            bytes memory existing = protector.reader_data(IProtocolReaderV2(address(this)), i);
            if (existing.length == 0) continue;
            if (bytes32(existing) == needle) return false;
        }
        return true;
    }

    /// @notice Checks that the token is visible to balance accounting.
    /// @param protector Protector whose basket and aux registry are checked.
    /// @param token Token to check.
    /// @return found True if the token is a non-synthetic basket token or an active non-synthetic aux registry token.
    function _isAccountedToken(ProtectorV2 protector, address token) internal view returns (bool found) {
        if (token == address(0)) return false;
        (IERC20Extended[] memory _basket, , ) = protector.getTokensInfo(false, false, true);
        (found, ) = findPriceSlot(protector, _basket, IERC20Extended(token));
    }
}
