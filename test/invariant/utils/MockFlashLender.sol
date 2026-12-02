// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {MockToken} from "../../helpers/MockToken.sol";

interface IMorphoFlashLoanCallback {
    function onMorphoFlashLoan(uint256 assets, bytes calldata data) external;
}

contract MockFlashLender {
    function flashLoan(address token, uint256 amount, bytes calldata data) external {
        MockToken(token).mint(address(this), amount);
        MockToken(token).transfer(msg.sender, amount);
        IMorphoFlashLoanCallback(msg.sender).onMorphoFlashLoan(amount, data);
        MockToken(token).transferFrom(msg.sender, address(this), amount);
        MockToken(token).burn(address(this), amount);
    }
}
