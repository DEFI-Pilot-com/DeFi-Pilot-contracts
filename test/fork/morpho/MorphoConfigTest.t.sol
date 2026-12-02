// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {ProtocolAddressesConfig} from "../../../script/deploy/ProtocolAddressesConfig.sol";

/// @dev The two chains without an RPC in .env: only the configured addresses can be checked, against the registry.
contract MorphoConfigTest is Test {
    // docs.morpho.org/developers/contracts/addresses (BNB Smart Chain, Robinhood Chain)
    address internal constant BSC_MORPHO = 0x01b0Bd309AA75547f7a37Ad7B1219A898E67a83a;
    address internal constant ROBINHOOD_MORPHO = 0x9D53d5E3bd5E8d4Cbfa6DB1ca238AEA02E651010;
    address internal constant ROBINHOOD_VAULT_V2_FACTORY = 0x0FBad98595b0186dA120E41f77C102beb49f803c;

    function test_Config_BscMorphoAddressMatchesOfficialRegistry() external pure {
        assertEq(ProtocolAddressesConfig.getBscMainnetConfig().morphoMarket, BSC_MORPHO);
    }

    function test_Config_RobinhoodMorphoAddressesMatchOfficialRegistry() external pure {
        ProtocolAddressesConfig.Dev1ReaderConfig memory config = ProtocolAddressesConfig.getRobinhoodChainConfig();
        assertEq(config.morphoMarket, ROBINHOOD_MORPHO);
        assertEq(config.morphoVaultV2Factory, ROBINHOOD_VAULT_V2_FACTORY);
    }
}
