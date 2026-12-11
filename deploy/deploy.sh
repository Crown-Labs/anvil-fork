#!/usr/bin/env bash
# Deploy Kittycorn onto the prepared fork with the contracts repository's own Base script, check the result, then
# open it for use: liquidity in both pools and a first deposit in each vault. Skips when the fork already has it.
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

wait_rpc
if [ -f "$MANIFEST" ] && [ "$(cast code --rpc-url "$RPC" "$(jq -r .bank "$MANIFEST")")" != 0x ]; then
  log "Kittycorn is already deployed: Bank $(jq -r .bank "$MANIFEST")"; exit 0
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
export TREND_FILE_ETH TREND_FILE_BTC
TREND_FILE_ETH=$(trend_history ETHUSDT)
TREND_FILE_BTC=$(trend_history BTCUSDT)

# The deployer pays the vault seeds, the pool liquidity and the vault deposits from its own balance.
set_eth "$DEPLOYER" 100
set_token "$DEPLOYER" "$USDC" 5000000000000
set_token "$DEPLOYER" "$WETH" 2000000000000000000000
set_token "$DEPLOYER" "$CBBTC" 6000000000
rpc anvil_impersonateAccount "$DEPLOYER"

# Every role and limit the script reads is set here, empty meaning its default, so nothing leaks in from a .env
# file in the contracts checkout. The empty key variables keep Forge from loading a key it has no use for.
export ACCOUNT=$DEPLOYER DEPLOY_OWNER=${OWNER_ADDRESS:-} DEPLOY_KEEPER=$KEEPER_ADDRESS
export DEPLOY_UPGRADE_OWNER= DEPLOY_GUARDIAN= DEPLOY_FEE_RECIPIENT= DEPLOY_MANAGEMENT_FEE_BPS= DEPLOY_PERFORMANCE_FEE_BPS=
export DEPLOY_MAX_DEBT_BPS= DEPLOY_MAX_SLIPPAGE_BPS= DEPLOY_MAX_PRICE_DEVIATION_BPS= DEPLOY_MAX_EXECUTION_LOSS_BPS=
export DEPLOY_LONG_EXPOSURE_BPS=${LONG_EXPOSURE_BPS:-} PRIVATE_KEY= MNEMONIC=
export ANVIL_INSTANCE; ANVIL_INSTANCE=$(cast rpc --rpc-url "$RPC" anvil_metadata | jq -r .instanceId)
export DEPLOYMENT_FILE=.anvil-logs/base-fork.json
export SEED_VALUE SEED_VAULT_DEPOSIT

cd "$CONTRACTS_DIR"
rm -f "$DEPLOYMENT_FILE"
log "deploying Kittycorn from $(cat .commit 2>/dev/null || git rev-parse --short HEAD 2>/dev/null || echo 'an unversioned checkout')"
forge script script/deploy/base/KittycornDeploy.s.sol --rpc-url "$RPC" --unlocked --sender "$DEPLOYER" --broadcast --slow
forge script script/deploy/base/KittycornDeploy.s.sol --sig 'verify()' --rpc-url "$RPC" --sender "$DEPLOYER"
jq '.confirmed = true' "$DEPLOYMENT_FILE" > "$DEPLOYMENT_FILE.tmp" && mv "$DEPLOYMENT_FILE.tmp" "$DEPLOYMENT_FILE"
forge script script/deploy/base/KittycornSeed.s.sol --rpc-url "$RPC" --unlocked --sender "$DEPLOYER" --broadcast --slow
# The manifest the door serves also names the Uniswap pools this stack keeps at its oracle prices.
jq --arg pools "$REFERENCE_POOLS" '.referencePools = ($pools | split(","))' "$DEPLOYMENT_FILE" > "$MANIFEST.tmp"
mv "$MANIFEST.tmp" "$MANIFEST"
log "Kittycorn deployed and seeded: $MANIFEST"
