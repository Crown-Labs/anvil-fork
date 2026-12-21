#!/usr/bin/env bash
# Deploy Kittycorn onto the prepared fork with the contracts repository's own Base script, check the result, then
# open it for use: liquidity in both pools and a first deposit in each vault. Skips when the fork already has it.
#
# Inside the stack the keyless deployer sends, unsigned, straight to the node. From another machine
# (DEPLOYER_KEY_FILE names a key, RPC the fork's door) the same scripts send signed transactions through the door,
# the way a deployment reaches a public chain, and the manifest stays in DATA_DIR to be handed to the stack.
set -euo pipefail
# Paths given by the caller are relative to where it stands, so they are resolved before moving here.
CONTRACTS_DIR=$(cd "${CONTRACTS_DIR:?Set CONTRACTS_DIR to a kittycorn-contracts checkout}" && pwd)
DATA_DIR=${DATA_DIR:-$(dirname "$0")/../datadir}
mkdir -p "$DATA_DIR"; DATA_DIR=$(cd "$DATA_DIR" && pwd)
cd "$(dirname "$0")"
. ../world/lib.sh
MANIFEST=$DATA_DIR/deployment.json
# The keeper bot's public address. Empty leaves the deployer as keeper, and then nobody can run the vaults.
KEEPER_ADDRESS=${KEEPER_ADDRESS:-}
# Oracle value per side of each pool (8 decimals) and USDC per vault (6 decimals).
SEED_VALUE=${SEED_VALUE:-100000000000000}
SEED_VAULT_DEPOSIT=${SEED_VAULT_DEPOSIT:-20000000000}
# Symbol of a test token that Aave does not hold and no oracle prices. The deployment creates it, opens a pool of
# it against cbBTC at one dollar a token and adds the vault that hedges that pool. Set it empty to leave all three
# out: the deployment is then the six vaults alone.
UNPRICED_MOCK=${UNPRICED_MOCK-RAINBOW}

outside=false
[ -z "${DEPLOYER_KEY_FILE:-}" ] || outside=true
# CHECK_ONLY=true sends nothing: it compares the deployment the manifest names with the settings and prints
# every address.
check=false
[ "${CHECK_ONLY:-}" != true ] || check=true
RPC=${RPC%/}

wait_rpc
if $check; then
  [ -s "$MANIFEST" ] || { echo "No manifest at $MANIFEST: nothing to check" >&2; exit 1; }
  account=$(jq -r .account "$MANIFEST")
elif $outside; then
  # Real Base answers to chain id 8453 too, and a transaction signed for the fork is valid there. Only a fork of
  # this stack has the price board, created by an account nobody holds a key for, so its code is the proof of
  # where these transactions are about to go.
  [ "$(cast code --rpc-url "$RPC" "$(board_address)")" != 0x ] \
    || { echo "$RPC is not a Kittycorn fork (it has no price board). Nothing was sent." >&2; exit 1; }
  health=$(curl -fsS --max-time 10 "$RPC/health") && jq -e '.fork == true and .chainId == 8453' <<<"$health" >/dev/null \
    || { echo "$RPC is not the door of a Kittycorn fork (GET /health). Nothing was sent." >&2; exit 1; }
  [ -s "$DEPLOYER_KEY_FILE" ] || { echo "No deployer key at $DEPLOYER_KEY_FILE: make key writes one" >&2; exit 1; }
  key=$(tr -d '[:space:]' < "$DEPLOYER_KEY_FILE")
  account=$(cast wallet address --private-key "$key")
  sender=(--private-key "$key" --sender "$account")
  [ -n "$KEEPER_ADDRESS" ] || { echo "Give the keeper's address (keeper=0x...): without it nobody can run the vaults" >&2; exit 1; }
else
  account=$DEPLOYER
  sender=(--unlocked --sender "$DEPLOYER")
fi
if ! $check && [ -f "$MANIFEST" ] && [ "$(cast code --rpc-url "$RPC" "$(jq -r .bank "$MANIFEST")")" != 0x ]; then
  log "Kittycorn is already deployed: Bank $(jq -r .bank "$MANIFEST"). Remove the earlier deployment.json to deploy another."; exit 0
fi

# Daily closes that give a market its trend history: ended UTC days only, in the oracle's 8-decimal units.
trend_history() {
  local symbol=$1 file=$CONTRACTS_DIR/.anvil-logs/trend-$1-1d.json
  if curl -fsS --max-time 30 "https://api.binance.com/api/v3/klines?symbol=$symbol&interval=1d&limit=400" \
      | jq --argjson now "$(date +%s)000" --arg symbol "$symbol" '
          map(select(.[6] < $now)) as $rows
          | select(($rows | length) >= 200 and ($rows[-1][0] - $rows[0][0]) / 86400000 == ($rows | length) - 1)
          | {source: "binance", symbol: $symbol, interval: "1d", day: ($rows[-1][0] / 86400000 | floor),
             closes: ($rows | map(.[4] | tonumber * 100000000 | round))}' > "$file.tmp" 2>/dev/null \
      && [ -s "$file.tmp" ]; then
    mv "$file.tmp" "$file"
  else
    rm -f "$file.tmp"
    [ -f "$file" ] || { echo "Trend history of $symbol: download failed and no earlier file exists" >&2; exit 1; }
    log "trend history of $symbol: download failed, using the earlier file"
  fi
  echo ".anvil-logs/trend-$symbol-1d.json"
}

mkdir -p "$CONTRACTS_DIR/.anvil-logs"
if ! $check; then
  export TREND_FILE_ETH TREND_FILE_BTC
  TREND_FILE_ETH=$(trend_history ETHUSDT)
  TREND_FILE_BTC=$(trend_history BTCUSDT)
fi

# The deployer pays the vault seeds, the pool liquidity and the vault deposits from its own balance. The stack
# sets that balance itself; an outside deployer is funded on the fork's host, where the node's cheat methods are.
if $check; then
  ANVIL_INSTANCE=$(jq -r .nodeInstance "$MANIFEST")
elif $outside; then
  enough() { [ "$(echo "$1 >= $2" | bc)" = 1 ]; }
  holds() { call "$1" 'balanceOf(address)(uint256)' "$account" | value; }
  if ! enough "$(cast balance --rpc-url "$RPC" "$account")" "$(cast to-wei 1 ether)" \
    || ! enough "$(holds "$USDC")" "$DEPLOY_USDC" || ! enough "$(holds "$WETH")" "$DEPLOY_WETH" \
    || ! enough "$(holds "$CBBTC")" "$DEPLOY_CBBTC"; then
    echo "The deployer $account does not hold what a deployment spends. On the fork's host: make fund a=$account" >&2
    exit 1
  fi
  ANVIL_INSTANCE=$(jq -r '.instance // ""' <<<"$health")
else
  fund_deployer "$DEPLOYER"
  rpc anvil_impersonateAccount "$DEPLOYER"
  ANVIL_INSTANCE=$(cast rpc --rpc-url "$RPC" anvil_metadata | jq -r .instanceId)
fi
export ANVIL_INSTANCE

# Every role and limit the script reads is set here, so nothing leaks in from a .env file in the contracts
# checkout. The script has no default for a role: the owner is OWNER_ADDRESS or the deployer, the upgrade owner,
# guardian and fee recipient are the owner, and the keeper is KEEPER_ADDRESS or the deployer. An empty limit means
# its default. The empty key variables keep Forge from loading a key it has no use for.
export ACCOUNT=$account DEPLOY_OWNER=${OWNER_ADDRESS:-$account} DEPLOY_KEEPER=${KEEPER_ADDRESS:-$account}
export DEPLOY_UPGRADE_OWNER=$DEPLOY_OWNER DEPLOY_GUARDIAN=$DEPLOY_OWNER DEPLOY_FEE_RECIPIENT=$DEPLOY_OWNER
export DEPLOY_MANAGEMENT_FEE_BPS= DEPLOY_PERFORMANCE_FEE_BPS=
export DEPLOY_MAX_DEBT_BPS= DEPLOY_MAX_SLIPPAGE_BPS= DEPLOY_MAX_PRICE_DEVIATION_BPS= DEPLOY_MAX_EXECUTION_LOSS_BPS=
export DEPLOY_LONG_EXPOSURE_BPS=${LONG_EXPOSURE_BPS:-} PRIVATE_KEY= MNEMONIC=
export DEPLOY_UNPRICED_MOCK=$UNPRICED_MOCK DEPLOY_UNPRICED_TOKEN= DEPLOY_UNPRICED_PRICE= DEPLOY_UNPRICED_MIN_DEPTH=
export DEPLOYMENT_FILE=.anvil-logs/base-fork.json
export SEED_VALUE SEED_VAULT_DEPOSIT

cd "$CONTRACTS_DIR"
if $check; then
  cp "$MANIFEST" "$DEPLOYMENT_FILE"
  forge script script/deploy/base/KittycornDeploy.s.sol --sig 'check()' --rpc-url "$RPC" --sender "$account"
  exit 0
fi
rm -f "$DEPLOYMENT_FILE"
log "deploying Kittycorn from $(cat .commit 2>/dev/null || git rev-parse --short HEAD 2>/dev/null || echo 'an unversioned checkout')"
forge script script/deploy/base/KittycornDeploy.s.sol --rpc-url "$RPC" "${sender[@]}" --broadcast --slow
forge script script/deploy/base/KittycornDeploy.s.sol --sig 'verify()' --rpc-url "$RPC" --sender "$account"
jq '.confirmed = true' "$DEPLOYMENT_FILE" > "$DEPLOYMENT_FILE.tmp" && mv "$DEPLOYMENT_FILE.tmp" "$DEPLOYMENT_FILE"
forge script script/deploy/base/KittycornSeed.s.sol --rpc-url "$RPC" "${sender[@]}" --broadcast --slow
if $outside; then
  cp "$DEPLOYMENT_FILE" "$MANIFEST"
  block=$(jq -r .sourceBlock "$MANIFEST")
  log "Kittycorn deployed and seeded through $RPC by $account, from block $block (head $(cast block-number --rpc-url "$RPC"))"
  log "Next, on the fork's host: make manifest f=<this deployment.json>. The subgraph reads the deployment from its"
  log "first block and the node keeps the state of a limited number of blocks, so do it before anything else."
else
  publish_manifest < "$DEPLOYMENT_FILE"
  log "Kittycorn deployed and seeded: $MANIFEST"
fi
