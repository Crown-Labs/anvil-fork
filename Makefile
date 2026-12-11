.DEFAULT_GOAL := help
SHELL := /bin/bash
-include .env
CONTRACTS_DIR ?= ../kittycorn-contracts
COMPOSE := CONTRACTS_COMMIT=$$(git -C $(CONTRACTS_DIR) rev-parse --short HEAD 2>/dev/null || echo unknown) docker compose
DOOR := http://localhost:$(or $(ANVIL_RPC_PORT),8545)
GRAPH := http://localhost:$(or $(GRAPH_PORT),8100)/subgraphs/name/kittycorn/base

.PHONY: help up down logs status reset faucet price aave

help: ## Show commands
	@awk '/^[a-z-]+:.*## / {split($$0,a,"## "); sub(/:.*/,"",a[1]); printf "  %-8s %s\n",a[1],a[2]}' Makefile

up: ## Build and start the fork: node, prices, Kittycorn, subgraph and the public door
	@$(COMPOSE) up -d --build
	@echo "RPC $(DOOR) | manifest $(DOOR)/deployment.json | faucet $(DOOR)/faucet?address=0x... | subgraph $(GRAPH)"

down: ## Stop the fork, keeping its state for the next start
	@$(COMPOSE) down

logs: ## Follow the logs; s=<service> for one service
	@$(COMPOSE) logs -f --tail 50 $(s)

status: ## Show the services, the chain head and the subgraph's block
	@$(COMPOSE) ps -a --format '{{.Service}}: {{.State}} {{.Status}}'
	@curl -fsS $(DOOR)/health && echo
	@curl -fsS -H 'content-type: application/json' -d '{"query":"{ _meta { block { number } hasIndexingErrors } }"}' $(GRAPH) && echo

reset: ## Throw the fork away (chain state, deployment, subgraph); the next start forks the latest block again
	@$(COMPOSE) down -v
	@$(COMPOSE) run --rm --no-deps anvil bash -c 'cd /data && for f in anvil-state.json fork-block ready world-ready deployment.json subgraph-deployed price-adjust price-now; do unlink "$$f" 2>/dev/null; done; true'
	@echo "The fork is gone. make up starts a new one with the same contract addresses."

faucet: ## Fund a wallet with test ETH, USDC, WETH and cbBTC: make faucet a=0x...
	@curl -fsS "$(DOOR)/faucet?address=$(a)" && echo

price: ## Bend a price for a rehearsal: make price a=WETH p=-30 (p=0 restores it; a=clear restores all)
	@$(COMPOSE) exec world /fork/world/price.sh $(a) $(p)

aave: ## Switch Aave's USDC collateral setting: make aave m=real or m=pre-incident
	@$(COMPOSE) exec world /fork/world/aave.sh $(m)
