// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {AaveV3Strategy} from "../src/AaveV3Strategy.sol";
import {YieldVault} from "../src/YieldVault.sol";
import {IAaveV3Pool} from "../src/interfaces/IAaveV3Pool.sol";

/// @notice Deploys the vault with an Aave V3 strategy. The deployer ends up with no rights.
contract Deploy is Script {
    function run() external returns (YieldVault vault, AaveV3Strategy strategy) {
        return deploy(
            vm.envAddress("ASSET"),
            vm.envAddress("AAVE_POOL"),
            vm.envAddress("ADMIN"),
            vm.envAddress("MANAGER"),
            vm.envAddress("GUARDIAN")
        );
    }

    function deploy(address asset, address pool, address admin, address manager, address guardian)
        public
        returns (YieldVault vault, AaveV3Strategy strategy)
    {
        vm.startBroadcast();
        (, address deployer,) = vm.readCallers();
        checkRoles(deployer, admin, manager, guardian);

        vault = new YieldVault(IERC20(asset), "Demo Yield Vault", "dyVLT", deployer);
        strategy = new AaveV3Strategy(address(vault), asset, IAaveV3Pool(pool));
        vault.setStrategy(strategy, 0);
        vault.grantRole(vault.MANAGER_ROLE(), manager);
        vault.grantRole(vault.GUARDIAN_ROLE(), guardian);
        vault.grantRole(vault.DEFAULT_ADMIN_ROLE(), admin);
        vault.renounceRole(vault.DEFAULT_ADMIN_ROLE(), deployer);
        vm.stopBroadcast();

        console.log("vault", address(vault));
        console.log("strategy", address(strategy));
    }

    /// @dev A zero admin could never be replaced, and shared addresses would undo the separation of roles.
    function checkRoles(address deployer, address admin, address manager, address guardian) public pure {
        require(admin != address(0) && manager != address(0) && guardian != address(0), "zero role address");
        require(admin != deployer && manager != deployer && guardian != deployer, "deployer keeps a role");
        require(admin != manager && admin != guardian && manager != guardian, "roles share an address");
    }
}
