# Kittycorn on a fork of Base

One Docker Compose stack that gives a team a playable copy of Base with Kittycorn deployed on it: real Aave and
Uniswap state, blocks that keep coming, prices that follow the live market, real transactions and a synced subgraph.

| Service | What it does |
|---|---|
| `anvil` | The chain: a fork of Base (chain id 8453) that mines a block every `BLOCK_TIME` seconds and at once when a transaction arrives, and saves its state |
| `world` | Gives every Aave reserve a price feed this stack controls and copies real Base's prices onto it every `FEED_INTERVAL` seconds; trades two Uniswap v3 pools to those prices each time; sets Aave's USDC collateral setting |
| `deployer` | Deploys Kittycorn once per fork with `kittycorn-contracts/script/deploy/base`, then adds pool liquidity and vault deposits. Left out with `DEPLOY=outside`: see [Deploying from another machine](#deploying-from-another-machine) |
| `postgres`, `ipfs`, `graph-node`, `subgraph` | The indexer and the Kittycorn subgraph, built from `v4-subgraph` for this deployment |
| `rpc` | The public door: JSON-RPC, a faucet and the deployment manifest |
| `otterscan` | A block explorer |

The bots (strategy keeper, arbitrage, liquidator, guardian) are not part of this stack. They run from
`kittycorn-bots` against the public door, and the fork depends on them: without it the Kittycorn pools drift from the oracle price,
the strategy vaults stop at their own price check and nothing is liquidated.

## Start

```bash
cp example.env .env   # set RPC_FORK_URL to an archive Base endpoint, and KEEPER_ADDRESS (`make setup` in kittycorn-bots prints it)
make up               # about three minutes the first time, then one
make status
```

`kittycorn-contracts` and `v4-subgraph` must be checked out beside this folder, or `CONTRACTS_DIR` and
`SUBGRAPH_DIR` must point at them. Their `.env` files never enter a build.

| Address | Use |
|---|---|
| `http://localhost:8545` | JSON-RPC for wallets, the app, the API and the bots |
| `http://localhost:8545/deployment.json` | Every deployed address: Bank, router, Tokenize vaults, pools and the strategy vaults (six, and a seventh on the RAINBOW pool), and the two Uniswap reference pools |
| `http://localhost:8545/faucet?address=0x…` | Adds 10 ETH, 100,000 USDC, 50 WETH and 2 cbBTC to a wallet |
| `http://localhost:8100/subgraphs/name/kittycorn/base` | Subgraph queries |
| `http://localhost:8000` | Otterscan |

## On a server

```bash
git clone -b feat/kittycorn-fork https://github.com/Crown-Labs/anvil-fork.git
git clone -b feat/base-fork-network https://github.com/Crown-Labs/v4-subgraph.git
# Only when the stack deploys Kittycorn by itself (DEPLOY=stack):
git clone --recurse-submodules https://github.com/Crown-Labs/kittycorn-contracts.git
cd anvil-fork && cp example.env .env
```

The checkouts sit side by side. `kittycorn-contracts` needs its submodules: the build copies its `lib` folder.

- **Ports.** Set `BIND_ADDRESS=127.0.0.1`, and move `ANVIL_RPC_PORT`, `GRAPH_PORT` or `OTTERSCAN_PORT` if another
  stack on the host holds 8545, 8100 or 8000.
- **Public addresses.** An app served over https reaches only https addresses, so the host's reverse proxy gives
  the door and the subgraph one https address each (the explorer too, if it is wanted) and forwards every path to
  the port: the door serves `/`, `/deployment.json`, `/faucet` and `/health`. Set `PUBLIC_RPC_URL` to the door's
  public address.
- **Who can reach it.** Whoever reaches the door can use the faucet, and every read of state the fork has not
  seen yet is a request to `RPC_FORK_URL`. Keep the address inside the team.
- **Docker.** Compose must know `additional_contexts` (Docker Compose 2.17 or later), and the host must not already
  have a network named `custom_network` from another stack.
- **The bots** run elsewhere (`kittycorn-bots`) and need only the door's public address as their `FORK_URL`.

## Deploying from another machine

With `DEPLOY=outside` in the host's `.env` the stack runs the chain, the prices, the door and the indexer, and
Kittycorn is deployed through the door: the same scripts, sending signed transactions the way a deployment reaches
a public chain. The host then needs `anvil-fork` and `v4-subgraph` only. The deploying machine needs Docker, and
`anvil-fork` and `kittycorn-contracts` side by side.

| Step | Where | Command |
|---|---|---|
| 1 | host | `make up` |
| 2 | deploying machine | `make key`: writes `outside/deployer.key`, a key for forks only, and prints its account |
| 3 | host | `make fund a=<that account>` |
| 4 | deploying machine | `make deploy door=http://<host>:8545 keeper=<the keeper's account>` (`owner=0x…` to name another owner than the deployer) |
| 5 | host | `make manifest f=<outside/deployment.json of step 4, copied to the host>` |

- **The key.** A transaction signed for the fork is valid on real Base, so the deployer's key must never hold
  anything there. `make deploy` reads that key file and no other key, and no `.env` of the contracts checkout.
- **The target.** `make deploy` sends to a door of this stack only: it looks for the fork's price board on chain and
  for the door's `/health`, and stops before sending anything when either is missing.
- **Step 5 follows step 4 at once.** The subgraph reads the deployment from its first block; the node keeps the
  state of `HISTORY_BLOCKS` blocks, and a restarted node keeps none from before its restart. A deployment takes
  about 80 blocks, and every transaction on the fork adds one. `make manifest` refuses a deployment that is too
  old; then it is `make reset` and steps 1 to 5 again. Start the bots (`make bots` in kittycorn-bots) after step 5.
- **Reset.** After `make reset` the fork has no Kittycorn until steps 1 and 3 to 5 are done again. The same
  deployer key gives the same contract addresses.

## Commands

| Command | Effect |
|---|---|
| `make up` / `make down` | Start, or stop keeping the state |
| `make status` | Services, chain head and the subgraph's block |
| `make logs s=world` | Follow one service |
| `make faucet a=0x…` | Fund a wallet |
| `make price a=WETH p=-30` | Hold WETH 30% under the live price; `p=0` restores it, `a=clear` restores all |
| `make aave m=real` | Put Aave's USDC loan-to-value at 0%, as real Base has it; `m=pre-incident` puts 75% back |
| `make reset` | Throw the fork away; the next `make up` forks the latest block with the same contract addresses |
| `make fund a=0x…`, `make manifest f=…` | With `DEPLOY=outside`: fund the outside deployer, publish its manifest |
| `make key`, `make deploy door=… keeper=0x…` | On the deploying machine: make the fork-only key, deploy through a door |
| `make deploy-check door=…` | On the deploying machine: compare the deployment of `outside/deployment.json` with the settings and print every address; sends nothing |

## What differs from real Base

- **Prices.** Aave reads every reserve from a price board on the fork. Real Base's Aave prices are copied onto it,
  so the fork follows the market, and `make price` can bend one. The simulated feeds all carry round data; on
  real Base the USDC source has none, which is why the Base deployment sets no price-age limit for USDC.
- **Aave's USDC setting.** Since 29 October 2026 Aave lends nothing against USDC on Base (loan-to-value 0%). The
  fork starts with the earlier 75%, because the Bank refuses a collateral pool whose asset Aave lends nothing
  against. `make aave m=real` rehearses today's Base.
- **A test token and a seventh vault.** The deployment creates RAINBOW, a token Aave does not hold and no oracle
  prices, opens a RAINBOW/tcbBTC pool at one dollar a token and adds a vault that hedges it (policy
  `single-collateral-hedge` in the manifest, with the token under `unpricedToken`). Anyone can mint RAINBOW: it
  is a mock. Nothing holds that pool to a market price, so RAINBOW is worth what the pool says: the vault values
  it at the pool's 30-minute average, which the pool's hook records (`oracleHook` in the manifest; the other
  pools have no hook). The strategy keeper can open the vault's position once the pool is 30 minutes old. For this vault
  the deployment also raises the Bank's margin haircut for USDC from 20% to 25%, what Aave takes off USDC as
  collateral, and that setting counts for USDC margin in every pool. `UNPRICED_MOCK=` in `.env` leaves the
  token, the pool, the vault and the haircut out; another symbol renames the token. It cannot be deployed with
  `make aave m=real`: the vault's margin is USDC.
- **Accounts without keys.** The deployer, the price pusher and the faucet are addresses nobody holds a key for;
  the node accepts their transactions unsigned, and only from inside the stack. The door refuses the node's cheat
  methods and unsigned sends.
- **Two Uniswap pools follow the oracle; the rest stand still.** Nobody trades on a fork, so Uniswap's pools keep
  their price from the fork block. The stack trades two of them, WETH/USDC and cbBTC/USDC at the 0.05% fee on
  Uniswap v3, to the fork's oracle price after every price push, `make price` included. The manifest lists them
  as `referencePools`, and the arbitrage bot trades the Kittycorn pools against them. Every other Uniswap
  pool, v4 included, stays where the fork block left it.

## Using it with a wallet

The fork answers as chain id 8453, so a wallet treats it as Base. Point the wallet's Base network at the door's URL,
and use a wallet that holds nothing on real Base: a transaction signed for the fork is also valid on real Base, and
a wallet whose RPC was not changed sends it there.

## Limits worth knowing

- **Old state.** The node answers reads of old state for `HISTORY_BLOCKS` blocks, and after a restart for none
  from before it. The subgraph reads contracts at the block of each event, so it is deployed with the contracts
  and has to stay within that distance of the head.
  Changing the subgraph's mappings later means `make reset`.
- **Gas estimates.** The node estimates with the previous block's time, which comes out short for calls that store
  the block time. The door raises every estimate by `GAS_PAD_PERCENT` (30).
- **The state file grows** by about 1.5 kB a block and is rewritten whole every `STATE_INTERVAL` seconds. A fork
  that has run for months is worth resetting.
- **Restart.** A node resumed from its state would restart its clock at the fork block; `anvil/start.sh` sets the
  next block's time first. After a crash the last `STATE_INTERVAL` seconds of blocks are gone, and graph-node rolls
  back to match.
- **A node that hangs.** The node has stopped answering twice, each time seconds after an `eth_call` that named
  no contract overflowed its stack. The door refuses such calls, and `anvil/start.sh` kills a node that fails
  three checks in a row (about half a minute): the container restarts and the node resumes as after a crash.

## Blockscout

```bash
cd blockscout && docker compose up -d   # http://localhost
```

It joins this stack's network and reads the node directly.
