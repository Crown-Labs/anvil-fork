#!/usr/bin/env bash
# Start the fork, or resume it from its saved state, with its clock right before the first new block.
#
# A fork that loads a saved state restarts its clock at the fork block's time, so its next block would carry a time
# earlier than the last saved one, and every contract that subtracts times (Aave's interest, for one) would revert.
# The time of the next block is therefore set before anything can be mined, and only then is the node reported
# ready.
set -euo pipefail
: "${RPC_FORK_URL:?Set RPC_FORK_URL to an archive Base endpoint}"
DATA_DIR=${DATA_DIR:-/data}
PORT=${PORT:-8545}
BLOCK_TIME=${BLOCK_TIME:-12}          # seconds between blocks when nothing happens
INSTANT=${INSTANT:-true}              # also mine at once when a transaction arrives
HISTORY_BLOCKS=${HISTORY_BLOCKS:-1000} # how many blocks back old state stays readable (about 0.8 MB of memory each)
STATE_INTERVAL=${STATE_INTERVAL:-60} # seconds between saves of the state file
rpc=http://127.0.0.1:$PORT
mkdir -p "$DATA_DIR"
rm -f "$DATA_DIR/ready"

[ "$(cast chain-id --rpc-url "$RPC_FORK_URL")" = 8453 ] || { echo "RPC_FORK_URL is not Base (chain id 8453)" >&2; exit 1; }
# The fork block is chosen once and kept: a saved state belongs to the block it was forked at.
if [ ! -s "$DATA_DIR/fork-block" ] && [ -e "$DATA_DIR/anvil-state.json" ]; then
  echo "$DATA_DIR holds a state file of another fork (no fork-block beside it). Move it away or empty the folder." >&2
  exit 1
fi
if [ ! -s "$DATA_DIR/fork-block" ]; then
  block=${RPC_FORK_BLOCK:-}
  [ -n "$block" ] || block=$(( $(cast block-number --rpc-url "$RPC_FORK_URL") - 20 ))
  echo "$block" > "$DATA_DIR/fork-block"
fi
fork_block=$(cat "$DATA_DIR/fork-block")

mining=(--no-mining)
[ "$INSTANT" != true ] || mining=(--block-time "$BLOCK_TIME" --mixed-mining)
anvil --host 0.0.0.0 --port "$PORT" --fork-url "$RPC_FORK_URL" --fork-block-number "$fork_block" \
  --state "$DATA_DIR/anvil-state.json" --state-interval "$STATE_INTERVAL" --prune-history "$HISTORY_BLOCKS" \
  --gas-limit 300000000 "${mining[@]}" &
pid=$!
trap 'kill -TERM "$pid" 2>/dev/null; wait "$pid"; exit 0' TERM INT

for _ in $(seq 1 600); do
  kill -0 "$pid" 2>/dev/null || { echo "anvil exited while starting" >&2; exit 1; }
  cast block-number --rpc-url "$rpc" >/dev/null 2>&1 && break
  sleep 0.2
done
last=$(cast block latest --field timestamp --rpc-url "$rpc")
now=$(date +%s)
next=$(( now > last ? now : last + 1 ))
cast rpc --rpc-url "$rpc" evm_setNextBlockTimestamp "$next" >/dev/null
[ "$INSTANT" = true ] || cast rpc --rpc-url "$rpc" evm_setIntervalMining "$BLOCK_TIME" >/dev/null
echo "fork of Base at block $fork_block: head $(cast block-number --rpc-url "$rpc"), next block time $next (last $last)"
touch "$DATA_DIR/ready"

# A node that stops answering is killed, and the script ends with it: Docker starts the container again and the node
# resumes from the state it last saved. Three checks in a row must fail, about half a minute.
misses=0
while kill -0 "$pid" 2>/dev/null; do
  sleep 10 &
  wait $! || true
  if timeout 5 cast block-number --rpc-url "$rpc" >/dev/null 2>&1; then misses=0; else misses=$((misses + 1)); fi
  if [ "$misses" -ge 3 ]; then
    echo "anvil stopped answering: killing it so that the container restarts" >&2
    kill -KILL "$pid" 2>/dev/null || true
    exit 1
  fi
done
wait "$pid"
