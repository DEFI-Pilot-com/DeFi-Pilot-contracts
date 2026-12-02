// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";

contract MockToken is ERC20, IERC20Extended {
    uint8 private immutable tokenDecimals;
    bool public immutable isUsdtLike;

    constructor(string memory tokenName, string memory tokenSymbol, uint8 decimalsOfToken, bool usdtLikeApprove)
        ERC20(tokenName, tokenSymbol)
    {
        tokenDecimals = decimalsOfToken;
        isUsdtLike = usdtLikeApprove;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function burn(address from, uint256 amount) external {
        _burn(from, amount);
    }

    function approve(address spender, uint256 value) public override(ERC20, IERC20) returns (bool) {
        if (isUsdtLike && value != 0 && allowance(msg.sender, spender) != 0) revert("USDT: approve from non-zero");
        return super.approve(spender, value);
    }

    function decimals() public view override(ERC20, IERC20Extended) returns (uint8) {
        return tokenDecimals;
    }

    function symbol() public view override(ERC20, IERC20Extended) returns (string memory) {
        return super.symbol();
    }

    function UNDERLYING_ASSET_ADDRESS() external view returns (address) {
        return address(this);
    }
}
