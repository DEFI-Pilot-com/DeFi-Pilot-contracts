// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {LpToken} from "../../../src/LpToken.sol";

contract LpTokenTest is Test {
    address internal OWNER = makeAddr("owner");
    address internal HOLDER = makeAddr("holder");
    address internal RECEIVER = makeAddr("receiver");
    address internal OUTSIDER = makeAddr("outsider");

    LpToken internal lpToken;

    function setUp() public {
        lpToken = new LpToken("DeFi Pilot Token WBTC-1700000000", "dfpWBTC-1700000000", 8, OWNER);
        vm.prank(OWNER);
        lpToken.mint(HOLDER, 100e8);
    }

    function test_Constructor_SetsMetadataAndOwner() public view {
        assertEq(lpToken.name(), "DeFi Pilot Token WBTC-1700000000");
        assertEq(lpToken.symbol(), "dfpWBTC-1700000000");
        assertEq(lpToken.decimals(), 8);
        assertEq(lpToken.owner(), OWNER);
    }

    function test_Mint_OnlyOwner() public {
        vm.prank(OWNER);
        lpToken.mint(RECEIVER, 5e8);
        assertEq(lpToken.balanceOf(RECEIVER), 5e8);
        assertEq(lpToken.totalSupply(), 105e8);

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, HOLDER));
        vm.prank(HOLDER);
        lpToken.mint(HOLDER, 1);
    }

    function test_BurnFrom_OwnerBurnsWithoutAllowance() public {
        vm.prank(OWNER);
        lpToken.burnFrom(HOLDER, 40e8);

        assertEq(lpToken.balanceOf(HOLDER), 60e8);
        assertEq(lpToken.totalSupply(), 60e8);
    }

    function test_BurnFrom_RejectsAnyoneButOwner() public {
        vm.prank(HOLDER);
        lpToken.approve(OUTSIDER, 100e8);

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, OUTSIDER));
        vm.prank(OUTSIDER);
        lpToken.burnFrom(HOLDER, 1);

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, HOLDER));
        vm.prank(HOLDER);
        lpToken.burnFrom(HOLDER, 1);
    }

    function test_BurnFrom_RejectsMoreThanBalance() public {
        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, HOLDER, 100e8, 100e8 + 1)
        );
        vm.prank(OWNER);
        lpToken.burnFrom(HOLDER, 100e8 + 1);
    }

    function test_Burn_IsDisabled() public {
        vm.expectRevert(bytes("Burn is disabled"));
        vm.prank(HOLDER);
        lpToken.burn(1);

        vm.expectRevert(bytes("Burn is disabled"));
        vm.prank(OWNER);
        lpToken.burn(0);
        assertEq(lpToken.totalSupply(), 100e8);
    }

    function test_Transfer_IsDisabled() public {
        vm.expectRevert(bytes("Transfers are disabled"));
        vm.prank(HOLDER);
        lpToken.transfer(RECEIVER, 1);

        vm.expectRevert(bytes("Transfers are disabled"));
        vm.prank(OWNER);
        lpToken.transfer(RECEIVER, 0);
        assertEq(lpToken.balanceOf(HOLDER), 100e8);
    }

    function test_TransferFrom_OnlyOwnerAndOnlyWithinAllowance() public {
        vm.prank(HOLDER);
        lpToken.approve(OWNER, 40e8);

        vm.prank(OWNER);
        assertTrue(lpToken.transferFrom(HOLDER, RECEIVER, 40e8));
        assertEq(lpToken.balanceOf(HOLDER), 60e8);
        assertEq(lpToken.balanceOf(RECEIVER), 40e8);

        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, OWNER, 0, 1));
        vm.prank(OWNER);
        lpToken.transferFrom(HOLDER, RECEIVER, 1);
    }

    function test_TransferFrom_RejectsAnyoneButOwner() public {
        vm.prank(HOLDER);
        lpToken.approve(OUTSIDER, 100e8);

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, OUTSIDER));
        vm.prank(OUTSIDER);
        lpToken.transferFrom(HOLDER, OUTSIDER, 1);
    }
}
