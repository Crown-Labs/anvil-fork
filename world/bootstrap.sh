#!/usr/bin/env bash
# Prepare a fresh fork of Base, once: give every Aave reserve a price feed this stack controls, and put Aave's
# USDC collateral setting where AAVE_USDC asks. Safe to run again; each step first reads what is already there.
set -euo pipefail
cd "$(dirname "$0")"
. ./lib.sh
wait_rpc
[ "$(cast chain-id --rpc-url "$RPC")" = 8453 ] || { echo "The fork is not Base (chain id 8453)" >&2; exit 1; }

oracle=$(aave_oracle); admin=$(aave_admin); reserves=$(aave_reserves); board=$(board_address)
set_eth "$WORLD" 1000
set_eth "$admin" 10

# 1. The price board and one feed per reserve, opened at the prices the fork has now so nothing jumps.
if [ "$(cast code --rpc-url "$RPC" "$board")" = 0x ]; then
  bytecode=$(jq -r .bytecode.object contracts/out/PriceBoard.sol/PriceBoard.json)
  GAS_LIMIT=3000000 send_as "$WORLD" --create "$bytecode$(cast abi-encode 'constructor(address)' "$WORLD" | cut -c3-)"
  [ "$(cast code --rpc-url "$RPC" "$board")" != 0x ] || { echo "The price board was not created at $board" >&2; exit 1; }
  GAS_LIMIT=12000000 send_as "$WORLD" "$board" 'createFeeds(address[])' "[$reserves]"
  prices=$(call "$oracle" 'getAssetsPrices(address[])(uint256[])' "[$reserves]" | list)
  send_as "$WORLD" "$board" 'push(address[],int256[])' "[$reserves]" "[$prices]"
  log "price board created at $board with $(tr ',' '\n' <<< "$reserves" | wc -l | tr -d ' ') feeds"
fi

# 2. Aave reads each reserve's price from its feed.
feeds=; changed=false
for asset in ${reserves//,/ }; do
  feed=$(call "$board" 'feedOf(address)(address)' "$asset" | value)
  [ "$(call "$oracle" 'getSourceOfAsset(address)(address)' "$asset" | value)" = "$feed" ] || changed=true
  feeds=${feeds:+$feeds,}$feed
done
if $changed; then
  send_as "$admin" "$oracle" 'setAssetSources(address[],address[])' "[$reserves]" "[$feeds]"
  log "Aave now prices every reserve from the price board"
fi

# 3. Aave's USDC collateral setting.
./aave.sh "${AAVE_USDC:-pre-incident}"
log "bootstrap done"
