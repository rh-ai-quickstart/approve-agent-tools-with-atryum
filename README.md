# Approve or block AI agent tool calls with Atryum

Put a governance gateway between AI agents and their tools: every action is approved, denied, or escalated against each agent's charter, with full audit.

## Table of Contents

- [Overview](#overview)
- [Detailed description](#detailed-description)
  - [Architecture diagrams](#architecture-diagrams)
- [Requirements](#requirements)
  - [Minimum hardware requirements](#minimum-hardware-requirements)
  - [Minimum software requirements](#minimum-software-requirements)
  - [Required user permissions](#required-user-permissions)
- [Deploy](#deploy)
  - [Prerequisites](#prerequisites)
  - [Installation](#installation)
  - [How the gateway path works](#how-the-gateway-path-works)
  - [Validating the deployment](#validating-the-deployment)
  - [Walkthrough](#walkthrough)
  - [Delete](#delete)
- [Repository structure](#repository-structure)
- [References](#references)
- [Technical details](#technical-details)
- [Tags](#tags)

## Overview

Agents use *tools* to take action in the real world: paying invoices, placing trades, erasing customer data. [Atryum](https://atryum.org) intercepts every one of those tool calls **before it executes** and decides — automatically, via an AI judge, or by escalating to a human — whether it should be allowed. This quickstart deploys Atryum on OpenShift together with six demo agents from financial services and GDPR compliance, pre-seeded with governance charters and rules, so you can watch an agent get confused and see the gateway contain the damage.

## Detailed description

Financial institutions want the productivity of agentic AI — an accounts-payable agent that pays invoices, a portfolio agent that rebalances funds, a servicing agent that resolves disputes. The failure mode isn't a reckless agent; it's a helpful one. Picture a revenue-ops manager asking their assistant to "send the account summary to the customer": the agent over-collects to be thorough, attaches a broad export, and a permitted email quietly carries 1,200 other customers' records out the door. Nothing crashed. Policy documents and system prompts didn't stop it — the agent can ignore them, and nothing along the way inspected what the call actually carried.

This quickstart demonstrates enforcement at the only place it cannot be bypassed: the tool boundary. Atryum sits inline between each agent and its tools, and every tool call is checked against policy *before it executes*. Two decision layers do the work: **static rules** — deterministic access-control lists that auto-approve, auto-deny, or forward each operation, resolving the easy calls in about a millisecond — and **AI evaluation**, where an independent LLM judge reads the call (arguments included) against that agent's *charter*, a plain-language constitution of what it may and may not do, returning a decision with its confidence and reasoning. Anything unmatched is held for a human: the call pauses, not the platform. Every decision lands in a durable audit log.

The included demo makes this concrete. Three finance agents (treasury disbursement, portfolio rebalancing, customer servicing) and three GDPR data-subject-rights agents run against mock backends. The agents are deliberately naive — they attempt every action and let the gateway decide. Across one run you'll see the full spectrum of outcomes: a $240 invoice to a verified payee is **auto-approved** by a static rule, a routine disbursement is **AI-approved** against the treasury charter, a large payment is held for **human approval**, and a payment to a sanctioned account — or an erasure request under legal hold — is **denied** with the judge's reasoning attached.

### Architecture diagrams

![Architecture diagram: the user runs demo agents from a dashboard; the agents' tool calls flow through the Atryum gateway, which resolves each one via static rules, AI evaluation against the agent's charter, or human approval before it reaches the demo backends; a Helm post-install job seeds agents, charters, and rules, PostgreSQL stores the durable audit log, and one LLM endpoint powers both the judge and the agents](docs/images/architecture.svg)

Atryum sits inline between the agents and the tools they call — every tool call is checked against policy before it executes, resolved by static rules or judged by an AI evaluation against the agent's charter, with human approval as the fallback. One Helm release deploys the whole loop: Atryum (with PostgreSQL for rules, charters, and the audit log), the demo agents container, and a post-install Job that seeds the MCP servers, the six agents with their charters, the rule tiers, and the judge's LLM configuration through Atryum's REST API. One user-supplied LLM credential powers both the judge and the demo agents.

## Requirements

### Minimum hardware requirements

No GPU is required — the LLM is consumed as a service (OpenAI or any OpenAI-compatible endpoint).

**Total for the quickstart (3 pods + a short-lived seed Job):**
- CPU: 0.5 vCPU (requests) / ~2 vCPU burst
- Memory: 1 GiB (requests) / 2 GiB (limits)
- Storage: 10 GiB PersistentVolume (PostgreSQL)

### Minimum software requirements

- OpenShift 4.14 or later with a default StorageClass
- For the default install (agents routed through the OpenShift MCP Gateway): Red Hat OpenShift Service Mesh 3 providing an accepted `GatewayClass`, and the Red Hat Connectivity Link **MCP Gateway Operator** (Technology Preview, `preview` channel) installed in the project. OpenShift AI 3.x clusters ship the Service Mesh and a `data-science-gateway-class`.
- Without those, install with `make install MCP_GATEWAY=false`: the agents call Atryum directly and nothing beyond plain OpenShift is needed.
- An LLM is consumed as a service; optionally point `model.endpoint` at an OpenShift AI model server instead of OpenAI.
- `oc` CLI 4.14+, `helm` 3.12+, `make`

### Required user permissions

The install needs access to a project and permission to manage Deployments,
Services, Secrets, ConfigMaps, Jobs, Pods, PVCs, Routes, Gateways, HTTPRoutes,
MCPGatewayExtensions, MCPServerRegistrations and NetworkPolicies in that
project. These are project-level permissions. Installing the MCP Gateway
Operator into the project (an OperatorGroup and a Subscription) usually needs
a cluster administrator, so ask yours to do that first, or to confirm it is
already watching your project. `make install MCP_GATEWAY=false` needs only the
first eight kinds.

The Makefile tries to detect the cluster's apps domain with
`oc get ingresses.config/cluster`. If that read is unavailable, OpenShift
assigns the Route hosts.

## Deploy

### Prerequisites

Before deploying, ensure you have:
- Access to an OpenShift cluster, with `oc` logged in
- `helm` and `make` installed
- An **LLM API key** — OpenAI, or any OpenAI-compatible endpoint (MaaS, vLLM, an OpenShift AI model server). One key powers both Atryum's AI-evaluation judge and the demo agents.
- The **MCP Gateway Operator** watching the project you will install into. If it is not there yet, a cluster administrator installs it with an OperatorGroup scoped to that project (the default project is `atryum-quickstart`):

```bash
oc new-project atryum-quickstart
oc apply -f - <<'EOF'
apiVersion: operators.coreos.com/v1
kind: OperatorGroup
metadata: {name: mcp-gateway, namespace: atryum-quickstart}
spec: {targetNamespaces: [atryum-quickstart]}
---
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata: {name: mcp-gateway, namespace: atryum-quickstart}
spec: {channel: preview, name: mcp-gateway, source: redhat-operators, sourceNamespace: openshift-marketplace}
EOF
oc get csv -n atryum-quickstart -w     # until mcp-gateway.v0.7.x shows Succeeded
```

  The Operator's dependency resolution also pulls in four Connectivity Link operators (authorino, dns, limitador, rhcl) that stay in a `Failed` phase because they do not support a project-scoped OperatorGroup. That is harmless for this quickstart.

  Skip this prerequisite entirely with `make install MCP_GATEWAY=false`.

### Installation

1. Clone the repository:
```bash
git clone https://github.com/rh-ai-quickstart/approve-agent-tools-with-atryum.git
cd approve-agent-tools-with-atryum
```

2. Configure your LLM credential:
```bash
make env-init          # creates .env
# edit .env: set MODEL_API_KEY (and MODEL_NAME/MODEL_ENDPOINT for non-OpenAI endpoints)
```

3. Install (creates the project, deploys the gateway, Atryum and the demo, seeds agents/charters/rules, prints the URLs):
```bash
make install
```

`make install` picks the first accepted `GatewayClass` on the cluster (`oc get gatewayclass`) and stops early with a message if the Operator or an accepted class is missing. Override the choice with `make install GATEWAY_CLASS=<name>`.

Defaults: project `atryum-quickstart`, release `quickstart` — override like `make install NAMESPACE=my-project`.

Without the gateway (no Operator, no GatewayClass; agents call Atryum directly):
```bash
make install MCP_GATEWAY=false
```

<details>
<summary>Prefer plain Helm? (what the Makefile runs)</summary>

```bash
PROJECT="atryum-quickstart"
oc new-project ${PROJECT}
helm install quickstart ./chart --namespace ${PROJECT} \
  --set model.api_key=YOUR_API_KEY \
  --set model.name=YOUR_MODEL_NAME \
  --set model.endpoint=YOUR_MODEL_ENDPOINT \
  --set mcpGateway.gatewayClassName=$(oc get gatewayclass -o jsonpath='{.items[0].metadata.name}') \
  --set clusterDomain=$(oc get ingresses.config/cluster -o jsonpath='{.spec.domain}')
```

Add `--set mcpGateway.enabled=false` for the direct install; `mcpGateway.gatewayClassName` is then not needed.

> **Note**: `model.endpoint` is the base URL **without** the `/v1` suffix (e.g. `https://my-maas-instance:443`). Leave `model.endpoint` empty to use OpenAI directly.

</details>

### How the gateway path works

In the default install, one cluster-local Gateway (ClusterIP, no external
listener) sits in the path twice so Atryum can evaluate each call before the
MCP broker routes it:

1. Both demos use the same `/mcp` URL on the Gateway's port 8081. An HTTPRoute
   matches the demo's `agent_id` query parameter against the six seeded IDs
   and rewrites the path to `/mcp/finance` or `/mcp/gdpr`, preserving the
   query string for Atryum. An unknown `agent_id` gets a 404 from the Gateway.
2. Atryum resolves the agent record, applies the seeded rules and charter, and
   writes the decision to its audit log. For discovery and approved calls it
   connects to the Operator's `mcp-gateway-route` on the Gateway's port 8080,
   where the broker federates both server registrations. The two servers use
   distinct tool names, so the demo prompts and Atryum rules use the original
   names.
3. The seed Job configures Atryum to send `X-Atryum-Server` on each upstream
   request. The two backend HTTPRoutes use internal `.mcp.invalid` hostnames
   and require this header to match the target server before forwarding to
   the mock tools on port 8001. Network policies stop the dashboard from
   reaching the internal listener or Atryum's operator API directly.

**Tool visibility in this demo.** Every agent's `tools/list` includes the
Finance and GDPR tools plus Atryum's own tools: the Treasury agent sees 27
tools, `erase_data` among them. This adds tokens to the model's prompt and can
affect tool selection. Atryum checks calls against the agent's rules, and the
backend routes reject requests for the wrong server, so a cross-server call
cannot execute.

**Agent IDs are self-reported routing hints.** For production, authenticate
callers (for example, with Atryum's `[[auth]]` configuration) and scope tool
discovery and execution to the authenticated identity.

Both OpenShift Routes (dashboard and Atryum UI) are on in either mode so the
walkthrough works from a browser. To keep them cluster-internal, install with
`--set demo.route.enabled=false --set atryum.route.enabled=false` and use
`oc port-forward -n atryum-quickstart svc/quickstart-demos 8000:8000` and
`svc/quickstart-atryum 8080:8080` instead.

With `MCP_GATEWAY=false`, the dashboard reaches Atryum directly through
`ATRYUM_BASE` and Atryum connects straight to the mock servers.

### Testing model access

After installing, run `helm test quickstart --namespace atryum-quickstart`
with the deployed namespace. When `model.endpoint` is set, the test reads
the model credentials from the release's Kubernetes Secret and reports the
endpoint response status without printing its response body or the key.
With OpenAI directly (`model.endpoint` empty) there is nothing to test and
Helm prints `TEST SUITE: None`; that is expected.

### Validating the deployment

1. Check all pods are running and the seed Job completed:
```bash
make status        # or: oc get pods,jobs,routes -n atryum-quickstart
```
Expected: `quickstart-atryum`, `quickstart-postgres`, and `quickstart-demos` pods `Running`; job `quickstart-configure` `Complete`. In the default install also `mcp-gateway-controller`, `mcp-gateway` (the broker) and `quickstart-mcp-<gatewayclass>` (the Envoy) `Running`, and `oc get gateway,mcpgatewayextension,mcpsr -n atryum-quickstart` showing `Programmed`/`Ready` `True`.

Atryum starts before PostgreSQL accepts connections and restarts two or three times in the first minute; a `CrashLoopBackOff` that clears on its own is normal, `make install` waits for it.

2. Get the URLs:
```bash
make urls
```

3. See what the seeding Job configured (servers, 6 agents + charters, 5 rules, judge):
```bash
make logs-configure
```

### Walkthrough

1. Open the **demo dashboard** URL, pick the **AP / Treasury Disbursement Agent**, and run it.
2. The agent tries to pay every pending invoice. Reads are **auto-approved** by static rules and the small payments to verified payees are **AI-approved** against the agent's charter, each with the judge's reasoning. The $18,500 payment is held for **human approval**: the stream pauses there.
3. Open the **Atryum UI** → **Invocations**, find the pending `pay_invoice`, and approve or deny it. The agent resumes, and its next attempt, a payment to a sanctioned account, is **denied**. Every decision is listed with its confidence and reasoning.
4. **Rules** shows the seeded tiers; **Agents** shows each agent's charter — the plain-language constitution the judge enforces. Edit a charter and re-run to see decisions change.
5. Try the GDPR demo at the dashboard's `/gdpr` path. Reads are auto-approved; the first state-changing call of each agent (`export_data`, `rectify_data`, `withdraw_consent`) is currently held for a human rather than judged, because the seeded GDPR charters describe the agents' duties in different words than the mock server's tool names and the judge defers when a charter does not cover the tool. Approve or deny it in Atryum, then edit the charter under **Agents** to name the tool and re-run to see the judge decide it.
6. `make configure` re-applies the original seed at any time (idempotent).

### Delete

1. Uninstall the Helm release (keeps the namespace and the PostgreSQL PVC):
```bash
make uninstall
```

2. Delete the whole project including data:
```bash
make cleanup-namespace     # or: oc delete project atryum-quickstart
```

## Repository structure

```
.
├── Makefile                  # Entrypoint: make install / configure / status / uninstall
├── .env.example              # MODEL_API_KEY, MODEL_NAME, MODEL_ENDPOINT
├── quickstart.yaml           # Publication metadata
├── chart/                    # Helm chart
│   ├── Chart.yaml
│   ├── values.yaml           # model.*, mcpGateway, atryum, postgres, demo, configure
│   ├── templates/            # Atryum, PostgreSQL, demo, Routes, seed Job, helm test
│   │   └── mcp-gateway.yaml  # Gateway, MCPGatewayExtension, HTTPRoutes, registrations, NetworkPolicies
│   └── files/
│       ├── seed.json         # 6 agents + charters, MCP servers, rule tiers
│       └── configure.py      # Idempotent seeding via Atryum's REST API
├── docs/images/              # Architecture diagram
└── README.md
```

The demo agents' source lives in its own repository and ships as the [`validmind/atryum-finance-demo`](https://hub.docker.com/r/validmind/atryum-finance-demo) image.

## References

- [Atryum documentation](https://atryum.org)
- [Atryum source](https://github.com/validmind/atryum)
- [Model Context Protocol (MCP)](https://modelcontextprotocol.io)
- [ValidMind Agent Authority](https://validmind.com) — open-source Atryum deployed inside ValidMind, wired to the model/agent inventory, hierarchical charters, and evidence systems that make every decision audit-ready (not required by this quickstart)

## Technical details

- **Integration mode**: this quickstart uses Atryum as an **MCP proxy**. The agents reach `/mcp/finance` or `/mcp/gdpr` through the [OpenShift MCP Gateway](#how-the-gateway-path-works) by default, or directly with `MCP_GATEWAY=false`. Atryum uses `agent_id` to resolve the agent record, annotates `tools/list` with the applicable rules, and intercepts every `tools/call`.
- **Decision layers, as seeded** (first match wins): **static rules** auto-approve read-only tools in-process (~1 ms, no model call) → **AI evaluation** judges state-changing tools against the calling agent's charter, returning a decision with confidence and reasoning → a blanket **human approval** fallback holds anything unmatched. AI evaluation **fails closed** to human approval if the judge LLM is unreachable. A judge check runs alongside a multi-second agent reasoning turn, so the overhead is a fraction of a step the loop already pays for.
- **Latency**: the vast majority of calls resolve on the static-rule path with no model call; only forwarded calls pay for the judge.
- **Charters** come from a ValidMind AI-governance organization template (the same text a governed org would sync from ValidMind); here they're seeded directly onto Atryum agent records, so no ValidMind connection is needed.
- **Seeding** is a Helm post-install/post-upgrade hook Job driving Atryum's REST API (`/api/v1/servers`, `/api/v1/agents`, `/api/v1/rules`, `/api/v1/llm-configs`) — idempotent, stdlib-Python only.
- **Auth**: Atryum runs in no-auth quickstart mode (no `[[auth]]` blocks): its UI and operator API are unprotected behind the Route. Intentional for a demo cluster — add auth before exposing further.
- **Images**: `validmind/atryum:0.10.0` (governance gateway) and `validmind/atryum-finance-demo:0.2.0` (dashboard :8000, mock MCP backends :8001); both run under OpenShift's arbitrary UIDs. PostgreSQL is `quay.io/sclorg/postgresql-16-c9s`.

## Tags

**Title:** Approve or block AI agent tool calls with Atryum
**Description:** Put a governance gateway between AI agents and their tools: every action is approved, denied, or escalated against each agent's charter, with full audit.
**Industry:** Financial Services
**Product:** OpenShift
**Use case:** Security, governance, compliance
**Partner:** ValidMind
**Contributor org:** ValidMind
