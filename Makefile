# kruzer-platform entry point. Two layers (specs/phase-0/plan.md §1):
#   infra    → creates the cluster for ENV and writes the contract in ~/.kruzer/<env>/
#   platform → bootstraps Argo CD; Argo CD deploys everything else from Git
# Usage: make up [ENV=local]

ENV         ?= local
KRUZER_HOME ?= $(HOME)/.kruzer
CLUSTER_DIR := clusters/$(ENV)
PROVIDER     = $(shell yq -e '.provider' $(CLUSTER_DIR)/infra.yaml 2>/dev/null)
# Common tools; each provider adds its own in infra/<provider>/tools (one per line).
TOOLS       := kubectl helm yq jq gh gitleaks kubeconform shellcheck openssl age

export ENV KRUZER_HOME CONFIRM

.DEFAULT_GOAL := help
.PHONY: help up down verify verify-pr verify-e2e check-tools hooks config lint scan protect-main secret-load home-backup home-restore-test home-restore portal-bump mcp-setup infra-up infra-down infra-destroy sleep wake platform-up unseal urls argocd-password grafana-password openbao-token dns-check status

help: ## Show available targets
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F ':.*## ' '{printf "  %-16s %s\n", $$1, $$2}'
	@echo ""
	@echo "  ENV=$(ENV)   (environments: $$(ls clusters | tr '\n' ' '))"

# ---- Whole environment ---------------------------------------------------------

up: check-tools infra-up platform-up ## Create/start the whole environment of ENV (infra + platform); idempotent
	@git config core.hooksPath | grep -qx .githooks || echo "! gitleaks pre-commit hook not enabled: run 'make hooks'"
	@$(MAKE) --no-print-directory dns-check
	@$(MAKE) --no-print-directory urls

down: infra-down ## Destroy the whole environment of ENV

verify: ## Run the acceptance checks against the running environment of ENV (✔/✘)
	@./scripts/verify.sh

verify-e2e: ## Create a real service through the MCP, wait at its bump PR for approval, follow it to production, archive it (~10 min + approval; WITH_MCP=false, KEEP=1)
	@./scripts/verify-e2e.sh

# ---- Tools and repo hygiene ------------------------------------------------------

check-tools: ## Check that the required local tools of ENV are installed (common + infra/<provider>/tools)
	@tools="$(TOOLS) $$(cat infra/$(PROVIDER)/tools 2>/dev/null | tr '\n' ' ')"; missing=""; \
	for t in $$tools; do command -v $$t >/dev/null 2>&1 || missing="$$missing $$t"; done; \
	if [ -n "$$missing" ]; then echo "Missing tools:$$missing (see README → Requirements)"; exit 1; fi; \
	echo "All tools present: $$tools"

hooks: ## Enable the git hooks (gitleaks on commit, no direct push to main)
	@git config core.hooksPath .githooks
	@echo "hooks enabled: .githooks/pre-commit (gitleaks), .githooks/pre-push (no push to main)"

config: ## Show the resolved (non-sensitive) config of ENV
	@test -d $(CLUSTER_DIR) || { echo "environment '$(ENV)' not found ($(CLUSTER_DIR))"; exit 1; }
	@echo "# $(CLUSTER_DIR)/infra.yaml"; yq '.' $(CLUSTER_DIR)/infra.yaml
	@echo ""; echo "# $(CLUSTER_DIR)/values.yaml"; yq '.' $(CLUSTER_DIR)/values.yaml
	@echo ""; echo "# local material: $(KRUZER_HOME)/$(ENV)/"

lint: ## Static checks: YAML, shellcheck, pinned versions, manifests, portability
	@./scripts/lint.sh

verify-pr: ## Every check before a PR, one line each (OK|SKIP|FAIL); the verifier runs it
	@./scripts/verify-pr.sh

mcp-setup: ## Register the platform MCP in Claude Code (user scope; the token is read on each connection, never stored)
	@./scripts/mcp-setup.sh

portal-bump: ## Point the portal to a published image: latest from main, or SHA=<full sha>; verified in GHCR
	@./scripts/portal-bump.sh $(SHA)

secret-load: ## Save a value on the Mac and load it into ENV's backend: NAME=<name> [FILE=<path>] (never printed)
	@./scripts/secret-load.sh "$(NAME)" "$(FILE)"

home-backup: ## Encrypted backup of ~/.kruzer/ with age (passphrase): FILE=<path outside the Mac>
	@./scripts/home-backup.sh backup "$(FILE)"

home-restore-test: ## Check a backup against ~/.kruzer/ (names only): FILE=<path>
	@./scripts/home-backup.sh restore-test "$(FILE)"

home-restore: ## Restore ~/.kruzer/ from a backup, only when it does not exist: FILE=<path>
	@./scripts/home-backup.sh restore "$(FILE)"

protect-main: ## Protect main of REPO (default: this repo) with a ruleset: PR + CI required, squash only
	@./scripts/protect-main.sh "$$(yq -e '.github.owner' $(CLUSTER_DIR)/values.yaml)/$${REPO:-$$(yq -e '.repo.name' $(CLUSTER_DIR)/values.yaml)}"

scan: ## Scan the whole Git history and the working tree for secrets (gitleaks)
	@gitleaks git --redact --no-banner --config .gitleaks.toml --exit-code 1 .
	@gitleaks dir --redact --no-banner --config .gitleaks.toml --exit-code 1 .

# ---- Infra layer: dispatched to infra/<provider>/ ----------------------------

define infra_dispatch
	@test -d $(CLUSTER_DIR) || { echo "environment '$(ENV)' not found ($(CLUSTER_DIR)): provider not implemented"; exit 1; }
	@test -x infra/$(PROVIDER)/$(1).sh || { echo "provider '$(PROVIDER)' not implemented (infra/$(PROVIDER)/$(1).sh)"; exit 1; }
	@./infra/$(PROVIDER)/$(1).sh
endef

infra-up: ## Create or start the cluster of ENV and write the contract
	$(call infra_dispatch,up)

infra-down: ## Destroy the cluster of ENV
	$(call infra_dispatch,down)

infra-destroy: ## Destroy the cluster of ENV and what outlives it (backups, budget): CONFIRM=<ENV>
	@test "$(origin CONFIRM)" = "command line" && test "$(CONFIRM)" = "$(ENV)" || { echo "this deletes the backups of '$(ENV)': run it as make infra-destroy ENV=$(ENV) CONFIRM=$(ENV) (on the command line)"; exit 1; }
	$(call infra_dispatch,destroy)

sleep: ## Stop the nodes of ENV (the cluster and its disks stay); make wake brings them back
	$(call infra_dispatch,sleep)

wake: ## Start the nodes of ENV again and wait for them
	$(call infra_dispatch,wake)

# ---- Platform layer: provider-agnostic, reads only the infra contract ---------

platform-up: ## Bootstrap the platform on the cluster of ENV (Argo CD + GitOps)
	@./bootstrap/bootstrap.sh

unseal: ## Unseal OpenBao of ENV (after a VM restart); make up also does it
	@KUBECONFIG=$(KRUZER_HOME)/$(ENV)/kubeconfig ./scripts/openbao-init.sh unseal

urls: ## Print the URLs of the platform UIs of ENV
	@d=$$(yq -e '.domain' $(KRUZER_HOME)/$(ENV)/cluster.yaml) || exit 1; \
	s=http; [ "$$(yq -r '.tls // false' $(KRUZER_HOME)/$(ENV)/cluster.yaml)" != true ] || s=https; \
	echo ""; \
	echo "  Argo CD:      $$s://argocd.$$d/        user admin, password: make argocd-password"; \
	echo "  Grafana:      $$s://grafana.$$d/       user admin, password: make grafana-password"; \
	echo "  Prometheus:   $$s://prometheus.$$d/"; \
	echo "  Alertmanager: $$s://alertmanager.$$d/"; \
	[ "$$(yq -r '.components.openbao.enabled // false' $(CLUSTER_DIR)/values.yaml)" != true ] || \
	echo "  OpenBao:      $$s://bao.$$d/ui/        root token: make openbao-token"; \
	echo "  Portal:       $$s://portal.$$d/        sign-in with GitHub (from T14)"; \
	echo ""; \
	echo "  GitHub sign-in callback (OAuth App): $$s://portal.$$d/api/auth/github/handler/frame"; \
	echo ""

# Credentials go to the clipboard, never to the terminal (CLAUDE.md, security rule 4).
define to_clipboard
	@command -v pbcopy >/dev/null || { echo "pbcopy not available: read it yourself with the command in the Makefile"; exit 1; }
	@$(1) | tr -d '\n' | pbcopy && echo "$(2) copied to the clipboard"
endef

argocd-password: ## Copy the Argo CD admin password to the clipboard
	$(call to_clipboard,KUBECONFIG=$(KRUZER_HOME)/$(ENV)/kubeconfig kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d,Argo CD admin password)

grafana-password: ## Copy the Grafana admin password to the clipboard
	$(call to_clipboard,KUBECONFIG=$(KRUZER_HOME)/$(ENV)/kubeconfig kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d,Grafana admin password)

openbao-token: ## Copy the OpenBao root token to the clipboard (local only)
	$(call to_clipboard,jq -r '.root_token' $(KRUZER_HOME)/$(ENV)/openbao-init.json,OpenBao root token)

# Some routers drop public DNS answers that point to private IPs ("DNS rebinding
# protection"), which breaks nip.io. Detect it and print the one-time fix.
dns-check: ## Check that *.nip.io names of ENV resolve on this machine
	@d=$$(yq -e '.domain' $(KRUZER_HOME)/$(ENV)/cluster.yaml) || exit 1; \
	case "$$d" in *.nip.io) ;; *) echo "domain $$d is not nip.io: nothing to check"; exit 0;; esac; \
	curl -s -o /dev/null --connect-timeout 5 "http://argocd.$$d/"; \
	if [ $$? -eq 6 ]; then \
		echo ""; \
		echo "WARNING: nip.io names don't resolve here (likely your router's DNS rebinding protection)."; \
		echo "One-time fix on macOS (only *.nip.io lookups go to 1.1.1.1):"; \
		echo "  sudo mkdir -p /etc/resolver && echo 'nameserver 1.1.1.1' | sudo tee /etc/resolver/nip.io"; \
		echo ""; \
	else \
		echo "nip.io resolves OK"; \
	fi

status: ## Show nodes and pods of ENV (uses the infra contract)
	@KUBECONFIG=$(KRUZER_HOME)/$(ENV)/kubeconfig kubectl get nodes -o wide
	@KUBECONFIG=$(KRUZER_HOME)/$(ENV)/kubeconfig kubectl get pods -A
