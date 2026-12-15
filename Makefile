# Approve agent tools with Atryum — OpenShift / Helm deployment targets.
# See README.md for prerequisites, install, demo walkthrough, and uninstall.

SHELL := /bin/bash
.DEFAULT_GOAL := help

CHART_DIR ?= ./chart
RELEASE   ?= quickstart
NAMESPACE ?= atryum-quickstart
HELM_ARGS ?=

ATRYUM_IMAGE ?= validmind/atryum
ATRYUM_TAG   ?= 0.10.0
DEMO_IMAGE   ?= validmind/atryum-finance-demo
DEMO_TAG     ?= 0.2.0

# Route the agents through the OpenShift MCP Gateway (default). MCP_GATEWAY=false
# installs without it: no operator, no GatewayClass, agents talk to Atryum directly.
MCP_GATEWAY  ?= true

# OpenShift apps wildcard domain, used to compute stable Route hosts and
# Atryum's public_base_url. Auto-detected; override if detection fails.
# Deferred (?=) and only expanded by targets that talk to the cluster, so
# offline targets (env-init, lint, …) never wait on oc; the request itself
# is capped at 5s.
CLUSTER_DOMAIN ?= $(shell oc get ingresses.config/cluster -o jsonpath='{.spec.domain}' --request-timeout=5s 2>/dev/null)

# First GatewayClass the cluster has accepted (e.g. data-science-gateway-class on
# OpenShift AI). Override with GATEWAY_CLASS=<name> if detection picks the wrong
# one or the user cannot list classes. Same deferred-expansion rules as above.
GATEWAY_CLASS ?= $(shell oc get gatewayclass -o jsonpath='{range .items[*]}{.metadata.name}{" "}{range .status.conditions[?(@.type=="Accepted")]}{.status}{end}{"\n"}{end}' --request-timeout=5s 2>/dev/null | awk '$$2=="True"{print $$1; exit}')

# Source .env for helm/oc recipes (MODEL_API_KEY, MODEL_NAME, MODEL_ENDPOINT).
define with_env
	set -a; \
	if [[ -f .env ]]; then source .env; else echo "Warning: .env not found — run: make env-init" >&2; fi; \
	set +a; \
	$(1)
endef

# The user-supplied LLM credential (OpenAI or compatible) drives both Atryum's
# AI-evaluation judge and the demo agents.
# Recursive (=), NOT :=, so CLUSTER_DOMAIN's oc call only runs when a target
# actually expands these.
HELM_MODEL_SETS = \
	--set-string model.api_key="$${MODEL_API_KEY}" \
	--set-string model.name="$${MODEL_NAME:-gpt-4o}" \
	--set-string model.endpoint="$${MODEL_ENDPOINT}"

HELM_SETS = \
	--set-string clusterDomain="$(CLUSTER_DOMAIN)" \
	--set mcpGateway.enabled=$(MCP_GATEWAY) \
	--set-string mcpGateway.gatewayClassName="$(GATEWAY_CLASS)" \
	--set-string atryum.image.repository="$(ATRYUM_IMAGE)" \
	--set-string atryum.image.tag="$(ATRYUM_TAG)" \
	--set-string demo.image.repository="$(DEMO_IMAGE)" \
	--set-string demo.image.tag="$(DEMO_TAG)" \
	$(HELM_MODEL_SETS)

.PHONY: help env-init env-check env-verify namespace lint template \
	gateway-check install configure wait status urls logs logs-configure uninstall cleanup-namespace

help: ## Show available targets
	@awk 'BEGIN {FS = ":.*##"; printf "Usage: make [target]\n\nTargets:\n"} \
		/^[a-zA-Z0-9_.-]+:.*##/ {printf "  %-20s %s\n", $$1, $$2} \
		/^##@/ {printf "\n%s\n", substr($$0, 5)}' $(MAKEFILE_LIST)
	@echo ""
	@echo "Common variables (override on the command line):"
	@echo "  NAMESPACE=$(NAMESPACE)"
	@echo "  RELEASE=$(RELEASE)"
	@echo "  ATRYUM_IMAGE=$(ATRYUM_IMAGE):$(ATRYUM_TAG)"
	@echo "  DEMO_IMAGE=$(DEMO_IMAGE):$(DEMO_TAG)"
	@echo "  CLUSTER_DOMAIN   (auto-detected from the cluster at install time; override if detection fails)"
	@echo "  MCP_GATEWAY=$(MCP_GATEWAY)   (false: install without the OpenShift MCP Gateway)"
	@echo "  GATEWAY_CLASS    (auto-detected: first accepted GatewayClass; override if detection fails)"

##@ Setup

env-init: ## Copy .env.example to .env
	@test -f .env || cp .env.example .env
	@echo "Created .env — set MODEL_API_KEY (OpenAI or compatible) before installing."

env-check: ## Ensure .env exists (creates from .env.example when missing)
	@test -f .env || cp .env.example .env

env-verify: env-check ## Fail if MODEL_API_KEY is missing or a placeholder
	@$(call with_env, \
	if [[ -z "$${MODEL_API_KEY}" || "$${MODEL_API_KEY}" == changeme* ]]; then \
		echo "Set MODEL_API_KEY in .env (OpenAI or compatible API key)"; exit 1; \
	fi; \
	if [[ -n "$${MODEL_ENDPOINT}" && -z "$${MODEL_NAME}" ]]; then \
		echo "MODEL_ENDPOINT is set — also set MODEL_NAME to the served model's name"; exit 1; \
	fi)
	@echo ".env looks good."

namespace: ## Create or select the OpenShift project
	@oc get project "$(NAMESPACE)" >/dev/null 2>&1 || oc new-project "$(NAMESPACE)" >/dev/null
	@oc project "$(NAMESPACE)" >/dev/null
	@echo "Using project $(NAMESPACE)"

##@ Install

gateway-check: ## In gateway mode, fail early if the operator or an accepted GatewayClass is missing
	@if [[ "$(MCP_GATEWAY)" == "true" ]]; then \
		if ! oc get crd mcpgatewayextensions.mcp.kuadrant.io >/dev/null 2>&1; then \
			echo "MCP Gateway Operator not installed (no mcpgatewayextensions CRD). Install it in project $(NAMESPACE) (README: Prerequisites) or run: make install MCP_GATEWAY=false"; exit 1; fi; \
		if [[ -z "$(GATEWAY_CLASS)" ]]; then \
			echo "No accepted GatewayClass found (oc get gatewayclass). Pass GATEWAY_CLASS=<name> or run: make install MCP_GATEWAY=false"; exit 1; fi; \
		echo "Using GatewayClass $(GATEWAY_CLASS)"; \
	fi

install: env-verify namespace gateway-check ## Install Atryum + demo and seed agents, charters, and rules
	@$(call with_env,helm upgrade --install "$(RELEASE)" "$(CHART_DIR)" \
		--namespace "$(NAMESPACE)" \
		--create-namespace \
		$(HELM_SETS) $(HELM_ARGS))
	@$(MAKE) wait
	@$(MAKE) urls

configure: env-verify ## Re-run the configuration Job (re-seeds agents, charters, rules)
	@$(call with_env,helm upgrade "$(RELEASE)" "$(CHART_DIR)" \
		--namespace "$(NAMESPACE)" \
		--reuse-values \
		$(HELM_MODEL_SETS))
	@$(MAKE) logs-configure

wait: ## Wait for Atryum, the demo, and the optional MCP Gateway
	@oc rollout status deploy/$(RELEASE)-atryum -n "$(NAMESPACE)"
	@oc rollout status deploy/$(RELEASE)-demos -n "$(NAMESPACE)" 2>/dev/null || true
	@oc wait --for=condition=complete job/$(RELEASE)-configure -n "$(NAMESPACE)" --timeout=600s 2>/dev/null || true
	@# Check a chart-owned ConfigMap so direct installs don't require the Gateway APIs.
	@# The Operator creates deployment/mcp-gateway. It can become available after the registrations.
	@gateway=$$(oc get configmap/$(RELEASE)-mcp-service -n "$(NAMESPACE)" --ignore-not-found -o name) && \
		if [[ -n "$$gateway" ]]; then \
			oc wait -n "$(NAMESPACE)" --for=condition=Programmed gateway.gateway.networking.k8s.io/$(RELEASE)-mcp --timeout=180s && \
			oc wait -n "$(NAMESPACE)" --for=condition=Ready mcpgatewayextension/$(RELEASE)-mcp --timeout=180s && \
			oc wait -n "$(NAMESPACE)" --for=condition=Ready mcpsr -l app.kubernetes.io/instance=$(RELEASE) --timeout=180s && \
			oc rollout status -n "$(NAMESPACE)" deployment/mcp-gateway --timeout=180s; \
		fi

##@ Operate

urls: ## Print the Atryum and demo dashboard URLs
	@echo "Atryum UI      : https://$$(oc get route $(RELEASE)-atryum -n '$(NAMESPACE)' -o jsonpath='{.spec.host}' 2>/dev/null || echo '<no route>')"
	@echo "Demo dashboard : https://$$(oc get route $(RELEASE)-demos -n '$(NAMESPACE)' -o jsonpath='{.spec.host}' 2>/dev/null || echo '<no route>')"

status: ## Show pods, jobs, and routes in the namespace
	@oc get pods,jobs,routes -n "$(NAMESPACE)"

logs: ## Tail Atryum's logs
	@oc logs -f deploy/$(RELEASE)-atryum -n "$(NAMESPACE)"

logs-configure: ## Show logs from the configuration Job
	@oc logs -f job/$(RELEASE)-configure -n "$(NAMESPACE)"

##@ Development

lint: ## helm lint the chart
	@helm lint "$(CHART_DIR)" --set model.api_key=lint-placeholder

template: env-check ## Render the chart locally for inspection
	@$(call with_env,helm template "$(RELEASE)" "$(CHART_DIR)" \
		--namespace "$(NAMESPACE)" \
		$(HELM_SETS) $(HELM_ARGS))

##@ Uninstall

uninstall: ## Remove the Helm release (keeps the namespace and PVC)
	@helm uninstall "$(RELEASE)" --namespace "$(NAMESPACE)"

cleanup-namespace: ## Delete the entire namespace (removes ALL data)
	@oc delete project "$(NAMESPACE)"
