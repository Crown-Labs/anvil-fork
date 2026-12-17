# syntax=docker/dockerfile:1.7
ARG FOUNDRY_TAG=v1.4.4

# The fork's own tools: the node's start script, the world scripts with their price board, and the deploy job.
FROM ghcr.io/foundry-rs/foundry:${FOUNDRY_TAG} AS tools
USER root
RUN apt-get update \
 && apt-get install -y --no-install-recommends bash bc ca-certificates curl git jq \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /fork
COPY world world
COPY anvil anvil
COPY deploy deploy
RUN cd world/contracts && forge build
ENV DATA_DIR=/data
ENTRYPOINT []

# The deploy job: the tools plus a kittycorn-contracts checkout with its Base scripts compiled. Only the source
# folders are copied, so a .env file in that checkout never enters the build.
FROM tools AS deployer
ARG CONTRACTS_COMMIT=unknown
COPY --from=contracts foundry.toml remappings.txt /contracts/
COPY --from=contracts lib /contracts/lib
COPY --from=contracts src /contracts/src
COPY --from=contracts script /contracts/script
RUN cd /contracts \
 && forge build script/deploy/base/KittycornDeploy.s.sol script/deploy/base/KittycornSeed.s.sol \
 && echo "$CONTRACTS_COMMIT" > /contracts/.commit
ENV CONTRACTS_DIR=/contracts

# The subgraph job: a v4-subgraph checkout with its dependencies, built for this fork's deployment at run time.
FROM node:22-bookworm-slim AS subgraph
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl git && rm -rf /var/lib/apt/lists/*
WORKDIR /subgraph
COPY --from=subgraph-src package.json yarn.lock ./
RUN yarn install --frozen-lockfile --ignore-scripts && yarn cache clean
COPY --from=subgraph-src schema.graphql subgraph.yaml ./
COPY --from=subgraph-src abis abis
COPY --from=subgraph-src src src
COPY --from=subgraph-src scripts scripts
COPY subgraph/deploy.sh /deploy.sh
