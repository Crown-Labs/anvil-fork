#!/usr/bin/env bash
# Keep the fork's prices moving. Every FEED_INTERVAL seconds the Aave oracle prices of real Base are copied onto the
# fork's price board in one transaction, so the fork follows the live market, and the Uniswap reference pools are
# traded to the new prices. An operator can bend a price for a rehearsal with price.sh; that adjustment is applied
# on top until it is cleared.
# When real Base cannot be read, the last prices are written again so that they do not go stale on the fork.
set -uo pipefail
cd "$(dirname "$0")"
. ./lib.sh
: "${UPSTREAM:?Set UPSTREAM to the real Base endpoint prices are read from}"
FEED_INTERVAL=${FEED_INTERVAL:-60}
DATA_DIR=${DATA_DIR:-../datadir}
wait_rpc
board=$(board_address); oracle=$(aave_oracle); reserves=$(aave_reserves)
set_eth "$WORLD" 1000
last=$(call "$oracle" 'getAssetsPrices(address[])(uint256[])' "[$reserves]" | list)
log "price feed: $(tr ',' '\n' <<< "$reserves" | wc -l | tr -d ' ') reserves every ${FEED_INTERVAL}s"

# Apply the operator's adjustments (lines of "<asset address> <basis points of the live price>").
adjust() {
  local file=$DATA_DIR/price-adjust i=0 out= asset price bps
  local prices=(${1//,/ })
  for asset in ${reserves//,/ }; do
    price=${prices[$i]}
    if [ -s "$file" ]; then
      bps=$(awk -v a="$(tr '[:upper:]' '[:lower:]' <<< "$asset")" 'tolower($1) == a {print $2}' "$file" | tail -1)
      [ -z "$bps" ] || price=$(echo "$price * $bps / 10000" | bc)
    fi
    out=${out:+$out,}$price; i=$((i + 1))
  done
  echo "$out"
}

while :; do
  if live=$(cast call --rpc-url "$UPSTREAM" "$oracle" 'getAssetsPrices(address[])(uint256[])' "[$reserves]" 2>/dev/null | list) \
      && [ -n "$live" ]; then
    last=$live; state=live
  else
    state="real Base unreachable, repeating the last prices"
  fi
  if GAS_LIMIT=1500000 send_as "$WORLD" "$board" 'push(address[],int256[])' "[$reserves]" "[$(adjust "$last")]" 2>/dev/null; then
    log "prices pushed ($state)$([ -s "$DATA_DIR/price-adjust" ] && echo ', with adjustments')"
    # The Uniswap reference pools follow at once, so that what trades against them sees the same market.
    move_pools >/dev/null 2>&1 || log "the Uniswap reference pools could not be moved to the new prices"
  else
    log "price push failed"
  fi
  # A request from price.sh ends the wait early.
  for _ in $(seq 1 "$FEED_INTERVAL"); do
    [ -e "$DATA_DIR/price-now" ] && { rm -f "$DATA_DIR/price-now"; break; }
    sleep 1
  done
done
