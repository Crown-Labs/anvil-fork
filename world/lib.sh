#!/usr/bin/env bash
# Shared by the world scripts. They talk to the fork over its own RPC and act through accounts the fork lets them
# use without a key, so no private key exists anywhere in this stack.

RPC=${RPC:-http://127.0.0.1:8545}

# Aave V3 on Base. Everything else (oracle, configurator, admin) is read from it on chain.
AAVE_POOL=0xA238Dd80C259a72e81d7e4664a9801593F98d1c5
USDC=0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913
WETH=0x4200000000000000000000000000000000000006
CBBTC=0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf

# Accounts that exist only on the fork: each is the last 20 bytes of keccak256("kittycorn-fork <role>"), so
# nobody holds a key for them. The fork is told to accept their transactions unsigned.
WORLD=0x6C4cB047FB8e665906388f44898FAEF795097096     # pushes prices, owns the price board
DEPLOYER=0x58e677449Ac6713e36466084bc092709AEdEA099  # deploys Kittycorn; the same address on every reset
FAUCET=0xd6AF5b549393dF9791F94f0694Dc3e68073165bb    # hands test funds to wallets
MOVER_CREATOR=0xB4c017e770849C3354A7029B6b6CAD5C055070d8  # creates the pool mover, and nothing else

# Uniswap v3 pools of Base that are kept at the fork's oracle prices, one for each Kittycorn pool in the order the
# deployment lists them: WETH/USDC and cbBTC/USDC, both at the 0.05% fee. The deployment manifest names them as
# referencePools, and the keeper's arbitrage trades the Kittycorn pools against them.
REFERENCE_POOLS=${REFERENCE_POOLS:-0xd0b53D9277642d899DF5C87A3966A349A798F224,0xfBB6Eed8e7aa03B138556eeDaF5D271A5E1e43ef}

log() { printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*"; }

call() { cast call --rpc-url "$RPC" "$@"; }

# The first word of a `cast call` line: the value without cast's "[1.2e3]" hint.
value() { awk 'NR==1 {print $1}'; }

# A `cast call` list result as "a,b,c".
list() { sed -E 's/ \[[^]]*\]//g' | tr -d '[] \n'; }

rpc() { cast rpc --rpc-url "$RPC" "$@" >/dev/null; }

# Send a transaction as an account the fork accepts unsigned. A fixed gas limit: the fork estimates with the
# previous block's time, which comes out short for calls that store the block time.
send_as() {
  local from=$1; shift
  rpc anvil_impersonateAccount "$from"
  cast send --rpc-url "$RPC" --unlocked --from "$from" --gas-limit "${GAS_LIMIT:-3000000}" "$@" >/dev/null
}

set_eth() { rpc anvil_setBalance "$1" "$(cast to-hex "$(cast to-wei "$2" ether)")"; }

# Set an ERC-20 balance outright: set_token <holder> <token> <amount in the token's raw units>.
set_token() { rpc anvil_dealERC20 "$1" "$2" "$(cast to-hex "$3")"; }

# What a deployment spends: the vault seeds, the liquidity of both pools and a first deposit in each vault.
DEPLOY_ETH=100
DEPLOY_USDC=5000000000000
DEPLOY_WETH=2000000000000000000000
DEPLOY_CBBTC=6000000000
# Give an account those balances outright.
fund_deployer() {
  [[ ${1:-} =~ ^0x[0-9a-fA-F]{40}$ ]] || { echo "Give the deployer's address" >&2; return 1; }
  set_eth "$1" "$DEPLOY_ETH" && set_token "$1" "$USDC" "$DEPLOY_USDC" && set_token "$1" "$WETH" "$DEPLOY_WETH" \
    && set_token "$1" "$CBBTC" "$DEPLOY_CBBTC"
}

# Publish the deployment manifest given on standard input: the door serves it and the subgraph is built from it.
# It must be a confirmed Base deployment whose Bank exists on this fork and whose first block the node still
# keeps the state of. The Uniswap pools this stack keeps at its oracle prices are added to it.
publish_manifest() {
  local file=${DATA_DIR:-/data}/deployment.json bank block head
  refuse() { rm -f "$file.new"; echo "$1 Nothing was published." >&2; }
  jq --arg pools "$REFERENCE_POOLS" '.referencePools = ($pools | split(","))' > "$file.new" 2>/dev/null \
    || { refuse "The manifest is not JSON."; return 1; }
  jq -e '.chainId == 8453 and .confirmed == true' "$file.new" >/dev/null \
    || { refuse "The manifest is not a confirmed Base deployment."; return 1; }
  bank=$(jq -r .bank "$file.new"); block=$(jq -r .sourceBlock "$file.new")
  [ "$(cast code --rpc-url "$RPC" "$bank" 2>/dev/null)" != 0x ] || { refuse "This fork has no Bank at $bank."; return 1; }
  head=$(cast block-number --rpc-url "$RPC")
  if [ $((head - block)) -ge $((${HISTORY_BLOCKS:-1000} - 50)) ]; then
    refuse "The deployment is $((head - block)) blocks old and the node keeps the state of ${HISTORY_BLOCKS:-1000}, so the subgraph can no longer read it: make reset, then deploy again."
    return 1
  fi
  mv "$file.new" "$file"
  log "manifest published: Bank $bank, deployed $((head - block)) blocks ago"
}

wait_rpc() {
  for _ in $(seq 1 240); do cast block-number --rpc-url "$RPC" >/dev/null 2>&1 && return 0; sleep 0.5; done
  echo "The fork at $RPC did not answer" >&2; return 1
}

aave_provider() { call "$AAVE_POOL" 'ADDRESSES_PROVIDER()(address)' | value; }
aave_oracle() { call "$(aave_provider)" 'getPriceOracle()(address)' | value; }
aave_admin() { call "$(aave_provider)" 'getACLAdmin()(address)' | value; }
aave_configurator() { call "$(aave_provider)" 'getPoolConfigurator()(address)' | value; }
aave_reserves() { call "$AAVE_POOL" 'getReservesList()(address[])' | list; }

# The price board is the first contract the world account creates, so its address never changes.
board_address() { cast compute-address "$WORLD" --nonce 0 | awk '{print $NF}'; }
# The pool mover is the only contract its creator makes.
mover_address() { cast compute-address "$MOVER_CREATOR" --nonce 0 | awk '{print $NF}'; }
# Trade every reference pool to the fork's oracle price. The mover pays from balances the node sets for it.
move_pools() {
  local mover pool token moved=0
  mover=$(mover_address)
  for token in "$USDC" "$WETH" "$CBBTC"; do
    set_token "$mover" "$token" 1000000000000000000000000000 || return 1
  done
  for pool in ${REFERENCE_POOLS//,/ }; do
    GAS_LIMIT=25000000 send_as "$WORLD" "$mover" 'sync(address)' "$pool" || return 1
    moved=$((moved + 1))
  done
  echo "$moved"
}
