.DEFAULT_GOAL := help
SHELL := /bin/bash
-include .env
CONTRACTS_DIR ?= ../kittycorn-contracts
# Who deploys Kittycorn: the stack itself (stack), or another machine through the door (outside).
DEPLOY ?= stack
# The images are built from checkouts beside this folder, which newer Docker versions read only when allowed to.
export BUILDX_BAKE_ENTITLEMENTS_FS ?= 0
DOCKER := CONTRACTS_COMMIT=$$(git -C $(CONTRACTS_DIR) rev-parse --short HEAD 2>/dev/null || echo unknown) docker compose
COMPOSE := COMPOSE_PROFILES=$(if $(filter outside,$(DEPLOY)),,deploy) $(DOCKER)
# Stopping covers the deploy job whichever way the fork was started.
EVERY := COMPOSE_PROFILES=deploy $(DOCKER)
# The deploying machine keeps its key and the manifest it writes in ./outside, and needs no fork endpoint.
OUTSIDE := RPC_FORK_URL=unused DATA_DIR=./outside $(COMPOSE)
DOOR := http://localhost:$(or $(ANVIL_RPC_PORT),8545)
GRAPH := http://localhost:$(or $(GRAPH_PORT),8100)/subgraphs/name/kittycorn/base

.PHONY: help up down logs status reset faucet price aave fund manifest key deploy deploy-check

help: ## Show commands
	@awk '/^[a-z-]+:.*## / {split($$0,a,"## "); sub(/:.*/,"",a[1]); printf "  %-8s %s\n",a[1],a[2]}' Makefile

up: ## Build and start the fork: node, prices, Kittycorn (unless DEPLOY=outside), subgraph and the public door
	@$(COMPOSE) up -d --build
	@echo "RPC $(DOOR) | manifest $(DOOR)/deployment.json | faucet $(DOOR)/faucet?address=0x... | subgraph $(GRAPH)"
	@[ "$(DEPLOY)" != outside ] || echo "Kittycorn is deployed from another machine: make fund a=<its deployer>, then make manifest f=<its deployment.json>"

down: ## Stop the fork, keeping its state for the next start
	@$(EVERY) down

logs: ## Follow the logs; s=<service> for one service
	@$(COMPOSE) logs -f --tail 50 $(s)

status: ## Show the services, the chain head and the subgraph's block
	@$(COMPOSE) ps -a --format '{{.Service}}: {{.State}} {{.Status}}'
	@curl -fsS $(DOOR)/health && echo
	@curl -fsS -H 'content-type: application/json' -d '{"query":"{ _meta { block { number } hasIndexingErrors } }"}' $(GRAPH) && echo

reset: ## Throw the fork away (chain state, deployment, subgraph); the next start forks the latest block again
	@$(EVERY) down -v
	@$(COMPOSE) run --rm --no-deps anvil bash -c 'cd /data && for f in anvil-state.json fork-block ready world-ready deployment.json subgraph-deployed price-adjust price-now; do unlink "$$f" 2>/dev/null; done; true'
	@echo "The fork is gone. make up starts a new one with the same contract addresses."

faucet: ## Fund a wallet with test ETH, USDC, WETH and cbBTC: make faucet a=0x...
	@curl -fsS "$(DOOR)/faucet?address=$(a)" && echo

price: ## Bend a price for a rehearsal: make price a=WETH p=-30 (p=0 restores it; a=clear restores all)
	@$(COMPOSE) exec world /fork/world/price.sh $(a) $(p)

aave: ## Switch Aave's USDC collateral setting: make aave m=real or m=pre-incident
	@$(COMPOSE) exec world /fork/world/aave.sh $(m)

fund: ## DEPLOY=outside: give the other machine's deployer what a deployment spends: make fund a=0x...
	@$(COMPOSE) exec -T world bash -c '. /fork/world/lib.sh && fund_deployer "$$1" && echo "funded $$1"' _ "$(a)"

manifest: ## DEPLOY=outside: publish the manifest the other machine wrote and start the subgraph: make manifest f=deployment.json
	@[ -f "$(f)" ] || { echo "make manifest f=<deployment.json>"; exit 1; }
	@$(COMPOSE) exec -T world bash -c '. /fork/world/lib.sh && publish_manifest' < "$(f)"
	@# Only the subgraph job: a restarted node has lost the old state the subgraph is about to read.
	@$(COMPOSE) up -d --no-deps --no-recreate subgraph

key: ## On the deploying machine: write a deployer key for forks only (outside/deployer.key) and print its account
	@mkdir -p outside
	@$(OUTSIDE) run --rm --no-deps -T anvil bash -c 'umask 077; [ -s /data/deployer.key ] || cast wallet new --json | jq -r ".[0].private_key" > /data/deployer.key; echo "The deployer account, for forks only:"; cast wallet address --private-key "$$(cat /data/deployer.key)"'

deploy: ## On the deploying machine: deploy Kittycorn through a fork's door: make deploy door=http://host:8545 keeper=0x...
	@[ -n "$(door)" ] || { echo "make deploy door=http://<fork host>:8545 keeper=0x... [owner=0x...]"; exit 1; }
	@$(OUTSIDE) build -q deployer
	@$(OUTSIDE) run --rm --no-deps -e RPC="$(door)" -e DEPLOYER_KEY_FILE=/data/deployer.key -e KEEPER_ADDRESS="$(keeper)" -e OWNER_ADDRESS="$(owner)" deployer /fork/deploy/deploy.sh
	@echo "The manifest: outside/deployment.json"

deploy-check: ## On the deploying machine: check the deployment of outside/deployment.json and print every address: make deploy-check door=http://host:8545
	@[ -n "$(door)" ] || { echo "make deploy-check door=http://<fork host>:8545"; exit 1; }
	@$(OUTSIDE) build -q deployer
	@$(OUTSIDE) run --rm --no-deps -e RPC="$(door)" -e CHECK_ONLY=true deployer /fork/deploy/deploy.sh
