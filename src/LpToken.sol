// SPDX-License-Identifier: BUSL-1.1
// Compatible with OpenZeppelin Contracts ^5.0.0
pragma solidity 0.8.30;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Burnable} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Burnable.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @notice Share token of one strategy: a user's LP balance is their claim on the Protector's TVL.
///         Users cannot move or burn it; supply changes only through the owning Protector on entry, exit,
///         fee charging and CCTP migration.
/// @dev Deployed by ProtectorV2 in its constructor with the Protector as owner and the main token's decimals.
///      Transfers are locked because HWM fees are tracked per holder in the Protector: a moved balance would
///      leave its high water mark behind and let fees be skipped.
contract LpToken is ERC20, ERC20Burnable, Ownable {
    /// @notice Decimals of the LP token, equal to the decimals of the strategy's main token.
    uint8 private _decimals;

    /// @notice Creates the LP token of a strategy.
    /// @param _name ERC20 name.
    /// @param _symbol ERC20 symbol.
    /// @param _inheritableDecimals Decimals to report, taken from the main token.
    /// @param _initialOwner Owner allowed to mint and burn, the Protector itself.
    constructor(
        string memory _name,
        string memory _symbol,
        uint8 _inheritableDecimals,
        address _initialOwner
    ) ERC20(_name, _symbol) Ownable(_initialOwner) {
        _decimals = _inheritableDecimals;
    }

    /// @notice Issues LP to a user on entry and on CCTP migration, or to pilot and platform as fees.
    /// @param to Receiver of the new LP.
    /// @param amount LP amount, in LP decimals.
    function mint(address to, uint256 amount) public onlyOwner {
        _mint(to, amount);
    }

    /// @notice Disabled: always reverts.
    /// @dev Burning LP without paying out the underlying lowers the supply while the TVL stays the same, so the
    ///      price of one LP grows out of thin air.
    function burn(uint256) public pure override {
        revert("Burn is disabled");
    }

    /// @notice Burns LP of a user on exit, on HWM fee charging and on CCTP migration.
    /// @dev Owner only and without allowance, so users never approve the Protector. Every burn is driven by
    ///      the Protector's own accounting, never by the holder, for the same reason burn() is disabled.
    /// @param account Holder whose LP is burned.
    /// @param value LP amount, in LP decimals.
    function burnFrom(address account, uint256 value) public override onlyOwner {
        _burn(account, value);
    }

    /// @notice Decimals of the LP token.
    /// @return Decimals of the strategy's main token.
    function decimals() public view virtual override returns (uint8) {
        return _decimals;
    }

    /// @notice Disabled: always reverts, so a holder cannot move LP away from their high water mark.
    /// @return Never returns.
    function transfer(address, uint256) public pure override returns (bool) {
        revert("Transfers are disabled");
    }

    /// @notice Callable by the owner only, so a holder cannot bypass HWM fees with a standard transfer.
    /// @dev Moves LP from from using its allowance to the owner, as the parent transferFrom does. ProtectorV2 does
    ///      not call it.
    /// @param from Holder the LP is taken from.
    /// @param to Receiver of the LP.
    /// @param amount LP amount, in LP decimals.
    /// @return True on success, as in ERC20.
    function transferFrom(address from, address to, uint256 amount) public override onlyOwner returns (bool) {
        return super.transferFrom(from, to, amount);
    }
}
