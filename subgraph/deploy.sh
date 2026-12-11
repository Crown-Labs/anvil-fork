#!/usr/bin/env bash
# Build the Kittycorn subgraph for this fork's deployment and hand it to graph-node. The subgraph has to start
# with the deployment: the node keeps old state for a limited number of blocks, and the mappings read contracts
# at the block of each event.
set -euo pipefail
MANIFEST=${MANIFEST:-/data/deployment.json}
NAME=${SUBGRAPH_NAME:-kittycorn/base}
ADMIN=${GRAPH_ADMIN:-http://graph-node:8020}
IPFS=${GRAPH_IPFS:-http://ipfs:5001}
BLOCK_TIME=${BLOCK_TIME:-12}
[ -f "$MANIFEST" ] || { echo "No deployment manifest at $MANIFEST" >&2; exit 1; }
field() { node -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"))[process.argv[2]])' "$MANIFEST" "$1"; }
stamp="$(field bank)@$(field sourceBlock)"
if [ "$(cat /data/subgraph-deployed 2>/dev/null)" = "$stamp" ]; then
  echo "The subgraph for this deployment ($stamp) is already with graph-node"; exit 0
fi

cd /subgraph
# The two snapshot handlers count blocks: about 12 minutes and 1 hour of quiet blocks.
node scripts/base-deployment.mjs "$MANIFEST" "$((720 / BLOCK_TIME))" "$((3600 / BLOCK_TIME))"
npx graph codegen --output-dir src/types/ subgraph.base.yaml
npx graph build subgraph.base.yaml

for _ in $(seq 1 120); do
  curl -fsS -o /dev/null -X POST -H 'content-type: application/json' \
    -d '{"jsonrpc":"2.0","id":1,"method":"subgraph_create","params":{"name":"'"$NAME"'"}}' "$ADMIN" && break
  sleep 2
done
npx graph deploy --node "$ADMIN" --ipfs "$IPFS" -l "block-$(field sourceBlock)" "$NAME" subgraph.base.yaml
echo "$stamp" > /data/subgraph-deployed
echo "Subgraph $NAME deployed for $stamp"
