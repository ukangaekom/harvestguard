# HarvestGuard - Uniswap v4 hook for tokenized real-world assets
# Usage: make help

-include .env
export

ANVIL_RPC      ?= http://127.0.0.1:8545
ANVIL_PORT     ?= 8545
SCRIPT         := script/DeployHarvestGuard.s.sol:DeployHarvestGuard
ROUTER_SCRIPT  := script/ConfigureSepoliaRouter.s.sol:ConfigureSepoliaRouter

.PHONY: help install build test test-v gas coverage fmt clean anvil anvil-stop deploy-local local deploy-sepolia configure-sepolia-router deploy-unichain-sepolia deploy-avalanche-fuji frontend

help:
	@echo "make install                 install dependencies (forge-std, v4-periphery + v4-core)"
	@echo "make build                   compile contracts"
	@echo "make test                    run the test suite"
	@echo "make test-v                  run tests with traces (-vvv)"
	@echo "make gas                     gas report"
	@echo "make anvil                   start a local Anvil node in the background"
	@echo "make deploy-local            deploy + demo against a running Anvil node"
	@echo "make local                   start Anvil, deploy, keep node running"
	@echo "make anvil-stop              stop the background Anvil node"
	@echo "make deploy-sepolia          deploy to Sepolia (needs SEPOLIA_RPC_URL, PRIVATE_KEY, POOL_MANAGER)"
	@echo "make configure-sepolia-router trust the existing Sepolia router (needs SEPOLIA_RPC_URL, PRIVATE_KEY, HOOK)"
	@echo "make deploy-unichain-sepolia deploy to Unichain Sepolia (needs UNICHAIN_SEPOLIA_RPC_URL, PRIVATE_KEY, POOL_MANAGER)"
	@echo "make deploy-avalanche-fuji deploy to Avalanche Fuji (needs AVALANCHE_FUJI_RPC_URL, PRIVATE_KEY, POOL_MANAGER, RWA_TOKEN, QUOTE_TOKEN)"
	@echo "make frontend                serve the local operator console on port 4173"

install:
	forge install foundry-rs/forge-std
	forge install uniswap/v4-periphery

build:
	forge build

test:
	forge test

test-v:
	forge test -vvv

gas:
	forge test --gas-report

coverage:
	forge coverage --ir-minimum

fmt:
	forge fmt

clean:
	forge clean
	rm -rf broadcast cache

anvil:
	@if nc -z 127.0.0.1 $(ANVIL_PORT) 2>/dev/null; then \
		echo "Anvil already running on port $(ANVIL_PORT)"; \
	else \
		nohup anvil --port $(ANVIL_PORT) --code-size-limit 40000 > anvil.log 2>&1 & echo $$! > .anvil.pid; \
		sleep 2; echo "Anvil started (pid $$(cat .anvil.pid)), log: anvil.log"; \
	fi

anvil-stop:
	@if [ -f .anvil.pid ]; then kill $$(cat .anvil.pid) 2>/dev/null || true; rm -f .anvil.pid; echo "Anvil stopped"; \
	else echo "No Anvil pid file"; fi

deploy-local:
	RUN_DEMO=true USE_MOCK_TOKENS=true DEPLOY_TEST_ROUTER=true forge script $(SCRIPT) --rpc-url $(ANVIL_RPC) --broadcast -vv

local: anvil deploy-local

deploy-sepolia:
	@test -n "$(SEPOLIA_RPC_URL)" || (echo "SEPOLIA_RPC_URL not set" && exit 1)
	@test -n "$(PRIVATE_KEY)" || (echo "PRIVATE_KEY not set" && exit 1)
	@test -n "$(strip $(POOL_MANAGER))" || (echo "POOL_MANAGER not set" && exit 1)
	@test -n "$(strip $(RWA_TOKEN))" || (echo "RWA_TOKEN not set" && exit 1)
	@test -n "$(strip $(QUOTE_TOKEN))" || (echo "QUOTE_TOKEN not set" && exit 1)
	POOL_MANAGER=$(strip $(POOL_MANAGER)) RWA_TOKEN=$(strip $(RWA_TOKEN)) QUOTE_TOKEN=$(strip $(QUOTE_TOKEN)) RUN_DEMO=false USE_MOCK_TOKENS=false DEPLOY_TEST_ROUTER=false forge script $(SCRIPT) --rpc-url $(subst SEPOLIA_RPC_URL=,,$(strip $(SEPOLIA_RPC_URL))) --broadcast --slow --gas-estimate-multiplier 1000 --gas-limit 30000000 --verify -vv

configure-sepolia-router:
	@test -n "$(SEPOLIA_RPC_URL)" || (echo "SEPOLIA_RPC_URL not set" && exit 1)
	@test -n "$(PRIVATE_KEY)" || (echo "PRIVATE_KEY not set" && exit 1)
	@test -n "$(strip $(HOOK))" || (echo "HOOK not set" && exit 1)
	HOOK=$(strip $(HOOK)) forge script $(ROUTER_SCRIPT) --rpc-url $(subst SEPOLIA_RPC_URL=,,$(strip $(SEPOLIA_RPC_URL))) --broadcast --slow --gas-estimate-multiplier 1000 --gas-limit 30000000 -vv

deploy-unichain-sepolia:
	@test -n "$(UNICHAIN_SEPOLIA_RPC_URL)" || (echo "UNICHAIN_SEPOLIA_RPC_URL not set" && exit 1)
	@test -n "$(PRIVATE_KEY)" || (echo "PRIVATE_KEY not set" && exit 1)
	@test -n "$(strip $(POOL_MANAGER))" || (echo "POOL_MANAGER not set" && exit 1)
	@test -n "$(strip $(RWA_TOKEN))" || (echo "RWA_TOKEN not set" && exit 1)
	@test -n "$(strip $(QUOTE_TOKEN))" || (echo "QUOTE_TOKEN not set" && exit 1)
	POOL_MANAGER=$(strip $(POOL_MANAGER)) RWA_TOKEN=$(strip $(RWA_TOKEN)) QUOTE_TOKEN=$(strip $(QUOTE_TOKEN)) RUN_DEMO=false USE_MOCK_TOKENS=false DEPLOY_TEST_ROUTER=false forge script $(SCRIPT) --rpc-url $(UNICHAIN_SEPOLIA_RPC_URL) --broadcast --slow --gas-limit 30000000 -vv

deploy-avalanche-fuji:
	@test -n "$(AVALANCHE_FUJI_RPC_URL)" || (echo "AVALANCHE_FUJI_RPC_URL not set" && exit 1)
	@test -n "$(PRIVATE_KEY)" || (echo "PRIVATE_KEY not set" && exit 1)
	@test -n "$(strip $(POOL_MANAGER))" || (echo "POOL_MANAGER not set" && exit 1)
	@test -n "$(strip $(RWA_TOKEN))" || (echo "RWA_TOKEN not set" && exit 1)
	@test -n "$(strip $(QUOTE_TOKEN))" || (echo "QUOTE_TOKEN not set" && exit 1)
	POOL_MANAGER=$(strip $(POOL_MANAGER)) RWA_TOKEN=$(strip $(RWA_TOKEN)) QUOTE_TOKEN=$(strip $(QUOTE_TOKEN)) RUN_DEMO=false USE_MOCK_TOKENS=false DEPLOY_TEST_ROUTER=false forge script $(SCRIPT) --rpc-url $(AVALANCHE_FUJI_RPC_URL) --broadcast --slow --gas-limit 30000000 -vv

frontend:
	python3 frontend/serve.py --port 4173
