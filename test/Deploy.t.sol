// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Deploy} from "../script/Deploy.s.sol";
import {AaveV3Strategy} from "../src/AaveV3Strategy.sol";
import {YieldVault} from "../src/YieldVault.sol";
import {MockPool, MockUSDC} from "./mocks/Mocks.sol";

contract DeployTest is Test {
    Deploy script = new Deploy();
    address deployer = makeAddr("deployer");
    address admin = makeAddr("admin");
    address manager = makeAddr("manager");
    address guardian = makeAddr("guardian");

    function test_DeployerEndsUpWithNoRights() public {
        address asset = address(new MockUSDC());
        address pool = address(new MockPool());
        (YieldVault vault, AaveV3Strategy strategy) = script.deploy(asset, pool, admin, manager, guardian);

        assertEq(address(vault.strategy()), address(strategy));
        assertTrue(vault.hasRole(vault.DEFAULT_ADMIN_ROLE(), admin));
        assertTrue(vault.hasRole(vault.MANAGER_ROLE(), manager));
        assertTrue(vault.hasRole(vault.GUARDIAN_ROLE(), guardian));
        assertFalse(vault.hasRole(vault.DEFAULT_ADMIN_ROLE(), DEFAULT_SENDER));
        assertFalse(vault.hasRole(vault.MANAGER_ROLE(), DEFAULT_SENDER));
        assertFalse(vault.hasRole(vault.GUARDIAN_ROLE(), DEFAULT_SENDER));
    }

    function test_ZeroRolesAreRejected() public {
        vm.expectRevert("zero role address");
        script.checkRoles(deployer, address(0), manager, guardian);
        vm.expectRevert("zero role address");
        script.checkRoles(deployer, admin, address(0), guardian);
        vm.expectRevert("zero role address");
        script.checkRoles(deployer, admin, manager, address(0));
    }

    function test_DeployerCannotKeepARole() public {
        vm.expectRevert("deployer keeps a role");
        script.checkRoles(deployer, deployer, manager, guardian);
        vm.expectRevert("deployer keeps a role");
        script.checkRoles(deployer, admin, deployer, guardian);
        vm.expectRevert("deployer keeps a role");
        script.checkRoles(deployer, admin, manager, deployer);
    }

    function test_RolesMustBeDifferentAddresses() public {
        vm.expectRevert("roles share an address");
        script.checkRoles(deployer, admin, admin, guardian);
        vm.expectRevert("roles share an address");
        script.checkRoles(deployer, admin, manager, admin);
        vm.expectRevert("roles share an address");
        script.checkRoles(deployer, admin, manager, manager);
    }
}
