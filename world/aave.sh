#!/usr/bin/env bash
# Switch how Aave on the fork treats USDC as collateral.
#   pre-incident  75% loan-to-value, as before the freeze of 29 October 2026
#   real          0%, as real Base has it since then
# The liquidation threshold (78%) and bonus stay as they are on real Base in both.
set -euo pipefail
cd "$(dirname "$0")"
. ./lib.sh
case "${1:-}" in
  pre-incident) ltv=7500 ;;
  real) ltv=0 ;;
  *) echo "usage: aave.sh pre-incident|real" >&2; exit 1 ;;
esac
word=$(call "$AAVE_POOL" 'getConfiguration(address)(uint256)' "$USDC" | value)
current=$(( $(cast to-dec "$(cast --to-uint256 "$word" | cut -c63-66 | sed 's/^/0x/')") ))
if [ "$current" != "$ltv" ]; then
  admin=$(aave_admin)
  set_eth "$admin" 10
  send_as "$admin" "$(aave_configurator)" 'configureReserveAsCollateral(address,uint256,uint256,uint256)' "$USDC" "$ltv" 7800 10500
  log "Aave USDC loan-to-value: $((current / 100))% -> $((ltv / 100))% ($1)"
else
  log "Aave USDC loan-to-value already $((ltv / 100))% ($1)"
fi
