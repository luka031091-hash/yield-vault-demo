# Yield Vault Demo

An ERC-4626 vault with one replaceable yield strategy and a working Aave V3 integration.
Built with Solidity, OpenZeppelin 5.7 and Foundry.

**This is a demo project. It has not been audited and has not been deployed to mainnet. Do not put real funds in it.**

## How it works

Users deposit an ERC-20 asset and receive shares. A manager moves idle assets into the strategy, the strategy
supplies them to Aave V3, and the growing balance raises the value of every share. On withdrawal the vault uses idle
assets first and pulls the rest from the strategy.

| Contract | Role |
|---|---|
| `YieldVault` | shares, deposits, withdrawals, roles, emergency exit |
| `AaveV3Strategy` | supplies the asset to Aave V3, obeys only its vault |
| `IStrategy` | the interface for adding another protocol without touching the vault |

## Design decisions

- **Inflation attack.** The vault uses 10^6 virtual shares. A fuzz test checks that every unit the victim loses costs
  the attacker at least 100,000 units.
- **Honest limits.** `maxWithdraw` and `maxRedeem` account for the liquidity Aave has right now, including a paused
  reserve.
- **Withdrawals are never paused.** An emergency stops deposits and pulls liquid funds back; users can still take
  whatever is liquid.
- **Separate roles.** The manager moves funds but cannot choose the strategy. The guardian can stop the vault but
  cannot resume it. The deploy script requires three different addresses and leaves the deployer with no rights.
- **Tokens that take a fee on deposit are rejected**, because they would mint unbacked shares.
- **A deposit too small to buy a share is rejected** instead of becoming a gift to the other holders.

## Known limitations

- The admin can install any strategy, so the admin has to be trusted. In production it should be a timelock behind a
  multisig.
- If a strategy stops reporting its balance altogether, withdrawals stop too, and the strategy cannot be replaced:
  there is no fair price to pay at.
- If a strategy reports liquidity it cannot deliver, `maxWithdraw` is too high. Idle assets can still be withdrawn.
- When Aave is short of liquidity, users who withdraw first get the liquid part. There is no withdrawal queue.
- When the strategy is replaced, the admin sets how much may be left behind. It should stay 0 unless the protocol is halted.
- `deposit` and `redeem` have no slippage limit; that belongs in a router.
- No performance fee, no reward tokens, no upgradeability.

## Tests

```bash
git submodule update --init --recursive
forge test                                                   # unit, fuzz and invariant tests
ETH_RPC_URL=https://ethereum-rpc.publicnode.com forge test   # adds tests on a mainnet fork
```

- 29 unit and fuzz tests, 4 tests of the deploy script
- 3 invariants on a mock strategy, under random deposits, withdrawals, yield, losses and liquidity
  shortages: the vault is solvent, no money appears or disappears, no user action lowers the share price
- 12 fork tests against the real Aave V3 pool, for USDC and for USDT

## Deployment

```bash
ASSET=0x... AAVE_POOL=0x... ADMIN=0x... MANAGER=0x... GUARDIAN=0x... \
forge script script/Deploy.s.sol --rpc-url $RPC_URL --account deployer --broadcast --verify
```
