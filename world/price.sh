#!/usr/bin/env bash
# Bend one asset's price on the fork for a rehearsal, relative to the live price.
#   price.sh WETH -30     30% under the live price until changed
#   price.sh cbBTC 15     15% over
#   price.sh WETH 0       back to the live price
#   price.sh clear        every asset back to the live price
# The feed applies it at its next push, which this asks for at once.
set -euo pipefail
cd "$(dirname "$0")"
. ./lib.sh
DATA_DIR=${DATA_DIR:-../datadir}
file=$DATA_DIR/price-adjust
mkdir -p "$DATA_DIR"; touch "$file"
if [ "${1:-}" = clear ]; then : > "$file"; touch "$DATA_DIR/price-now"; echo "all prices follow the live market again"; exit 0; fi
[ $# = 2 ] && [[ $2 =~ ^-?[0-9]+$ ]] && [ "$2" -gt -100 ] || { sed -n '2,7p' "$0" | sed 's/^# //'; exit 1; }
asset=$1
if [[ ! $asset =~ ^0x[0-9a-fA-F]{40}$ ]]; then
  asset=
  for candidate in $(aave_reserves | tr ',' ' '); do
    [ "$(call "$candidate" 'symbol()(string)' | tr -d '"' | tr '[:upper:]' '[:lower:]')" = "$(tr '[:upper:]' '[:lower:]' <<< "$1")" ] && asset=$candidate
  done
  [ -n "$asset" ] || { echo "Aave on the fork lists no asset named $1" >&2; exit 1; }
fi
grep -vi "^$asset " "$file" > "$file.tmp" || true
[ "$2" = 0 ] || echo "$asset $((10000 + $2 * 100))" >> "$file.tmp"
mv "$file.tmp" "$file"
touch "$DATA_DIR/price-now"
echo "$1: $([ "$2" = 0 ] && echo 'live price' || echo "$2% from the live price") from the next push"
