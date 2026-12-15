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
  - [OpenShift MCP Gateway](#openshift-mcp-gateway)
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

The demo runs three Finance agents and three GDPR agents against mock
backends. By default, they call Atryum through the OpenShift MCP Gateway.
For example, when the Treasury agent processes invoices, a static rule
allows it to look up payees. The judge evaluates payment requests against
the charter, approving routine payments, holding large ones for review,
and denying payments to sanctioned accounts.

### Architecture diagrams

![Architecture diagram: the user runs demo agents from a dashboard; the agents' tool calls flow through the Atryum gateway, which resolves each one via static rules, AI evaluation against the agent's charter, or human approval before it reaches the demo backends; a Helm post-install job seeds agents, charters, and rules, PostgreSQL stores the durable audit log, and one LLM endpoint powers both the judge and the agents](docs/images/architecture.svg)

Atryum sits inline between the agents and the tools they call — every tool call is checked against policy before it executes, resolved by static rules or judged by an AI evaluation against the agent's charter, with human approval as the fallback. One Helm release deploys the whole loop: Atryum (with PostgreSQL for rules, charters, and the audit log), the demo agents container, and a post-install Job that seeds the MCP servers, the six agents with their charters, the rule tiers, and the judge's LLM configuration through Atryum's REST API. One user-supplied LLM credential powers both the judge and the demo agents.

## Requirements

### Minimum hardware requirements

No GPU is required — the LLM is consumed as a service (OpenAI or any OpenAI-compatible endpoint).

**Application resources (Atryum, PostgreSQL, and the demo):**
- CPU: 0.5 vCPU (requests) / ~2 vCPU burst
- Memory: 1 GiB (requests) / 2 GiB (limits)
- Storage: 10 GiB PersistentVolume (PostgreSQL)

Allow additional capacity for the seed Job and, in the default installation,
the Gateway proxy and MCP broker.

### Minimum software requirements

- OpenShift 4.14 or later with a default StorageClass
- The default install requires a project watched by the [MCP Gateway Operator](#openshift-mcp-gateway) and a compatible GatewayClass provided by Red Hat OpenShift Service Mesh 3 with EnvoyFilter support. OpenShift AI clusters can provide the `data-science-gateway-class`.
- Direct mode uses the base OpenShift and storage requirements above. Either mode can use an OpenShift AI model server by setting `model.endpoint`.
- The OpenShift Route API is required for optional public URLs in either mode
- `oc` CLI 4.14+, `helm` 3.12+, `make`

### Required user permissions

Both modes need access to a project and permission to manage Deployments,
Services, Secrets, ConfigMaps, Jobs, Pods, and PVCs. Exposing a dashboard or
the Atryum UI also requires permission to manage Routes.

The default [MCP Gateway mode](#openshift-mcp-gateway) also requires permission
to manage Gateways, HTTPRoutes, MCPGatewayExtensions, MCPServerRegistrations,
and NetworkPolicies in the project. Automatic class selection requires
permission to list GatewayClasses. You can specify the class explicitly if
your account lacks this permission.

The Makefile tries to detect the cluster's apps domain with
`oc get ingresses.config/cluster`. If that read is unavailable, OpenShift
assigns the Route hosts.

## Deploy

### Prerequisites

Before deploying, ensure you have:
- Access to an OpenShift cluster, with `oc` logged in
- `helm` and `make` installed
- An **LLM API key** — OpenAI, or any OpenAI-compatible endpoint (MaaS, vLLM, an OpenShift AI model server). One key powers both Atryum's AI-evaluation judge and the demo agents.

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

3. Install in a dedicated project watched by the MCP Gateway Operator.
The [gateway prerequisites and class selection](#openshift-mcp-gateway)
apply by default.

```bash
NS=atryum-quickstart
make install NAMESPACE="$NS"
```

The default release is `quickstart`. Both UIs are private by default in
Gateway and direct mode. Run the two port-forward commands printed by
`make install` in separate terminals.

**Direct mode.** If the cluster lacks the gateway prerequisites, connect
the agents directly to Atryum by opting out explicitly.

```bash
make install NAMESPACE="$NS" HELM_ARGS='--set mcpGateway.enabled=false'
```

For a demo cluster with trusted users, set `demo.route.enabled=true` in
`HELM_ARGS` to publish the dashboard in either mode. In direct mode you
can set `atryum.route.enabled=true` to publish Atryum, including its
unauthenticated operator API. `make urls` prints Route URLs for the
services you expose and port-forward commands for the private services.
Include your mode and Route settings when rerunning `make install`.

<details>
<summary>Prefer plain Helm? (what the Makefile runs)</summary>

```bash
NS=atryum-quickstart
helm install quickstart ./chart --namespace "$NS" --create-namespace \
  --set model.api_key=YOUR_API_KEY \
  --set model.name=YOUR_MODEL_NAME \
  --set model.endpoint=YOUR_MODEL_ENDPOINT
make wait NAMESPACE="$NS"
make urls NAMESPACE="$NS"
```

> **Note**: `model.endpoint` is the base URL **without** the `/v1` suffix (e.g. `https://my-maas-instance:443`). Leave `model.endpoint` empty to use OpenAI directly.

</details>

### OpenShift MCP Gateway

Use a dedicated OpenShift project watched by the Red Hat Connectivity Link MCP
Gateway Operator (preview channel, 0.7.x API). Each project supports one
`MCPGatewayExtension`. The GatewayClass must support HTTPRoute query parameter
matching and URL rewrites. See the [Red Hat installation guide](https://docs.redhat.com/en/documentation/red_hat_connectivity_link/1.4/html/install_the_mcp_gateway/mcp-gateway-install).

For a new project, a cluster administrator can install the Operator through
Operator Lifecycle Manager. Use this project name when installing the chart.

```bash
NS=atryum-quickstart
oc new-project "$NS"
oc apply -f - <<EOF
apiVersion: operators.coreos.com/v1
kind: OperatorGroup
metadata:
  name: mcp-gateway
  namespace: $NS
spec:
  targetNamespaces:
    - $NS
---
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: mcp-gateway
  namespace: $NS
spec:
  channel: preview
  name: mcp-gateway
  source: redhat-operators
  sourceNamespace: openshift-marketplace
EOF
oc get csv -n "$NS" -w
```

Wait for the MCP Gateway ClusterServiceVersion (CSV) to reach `Succeeded`.
The Authorino, DNS, Limitador, and RHCL dependency CSVs can show `Failed`
because they require a wider OperatorGroup scope. Those scope failures are
expected for this project-scoped demo.

During a live install, Helm checks for the Gateway and MCP APIs and selects
an accepted class managed by `openshift.io/gateway-controller/v1`. It prefers
`openshift-default`. Otherwise it uses the sole accepted OpenShift class.
If there are several alternatives, choose one explicitly. To see your options,
run the following command.

```bash
oc get gatewayclass
```

If you can't list classes, ask your administrator for the name. To skip
discovery, pass the class at install time. For example, on OpenShift AI
clusters with `data-science-gateway-class`, use the following command.

```bash
NS=atryum-quickstart
GATEWAY_CLASS=data-science-gateway-class
make install NAMESPACE="$NS" HELM_ARGS="--set mcpGateway.gatewayClassName=$GATEWAY_CLASS"
```

The class determines both the Gateway and the Service hostname in the MCP
URLs. Keep the same class on upgrades. When no override is set, Helm reuses
the class on the existing Gateway.
Offline `helm template` uses `openshift-default` unless you supply a class.
`make install` waits for the Gateway, both server registrations, and the
broker. If readiness stalls, check the class and whether the Operator
watches the project with your administrator.

Both modes use `validmind/atryum-finance-demo:0.2.0`. To pin a custom image
by digest, clear `demo.image.tag` and set `demo.image.digest`. When upgrading
with `--reuse-values`, explicitly set `demo.image.tag=0.2.0` and
`mcpGateway.enabled=true` to replace older saved defaults. To keep both UIs
private, also set `demo.route.enabled=false` and `atryum.route.enabled=false`.

Both applications run with their published entrypoints. One ClusterIP Gateway
has two listeners so Atryum can evaluate each call before the broker routes it.

1. Both demos use the same `/mcp` URL on port 8081. The agent HTTPRoute matches
   the demo's `agent_id` against the six seeded IDs and rewrites the path to
   `/mcp/finance` or `/mcp/gdpr`, preserving the query string for Atryum.
2. Atryum applies the agent's charter and rules. For discovery and approved
   calls, it connects to the operator's `mcp-gateway-route` at `:8080/mcp`.
   The two servers use distinct tool names, so the demo prompts and Atryum
   rules can use the original names.
3. The seed Job configures Atryum to send `X-Atryum-Server` on each upstream
   request. The two backend HTTPRoutes use internal `.mcp.invalid` hostnames
   and require this header to match the target server before forwarding to
   the mock tools on port 8001. Network policies block direct access from
   the dashboard to the internal listener and Atryum's operator API.

**Tool visibility in this demo.** Every agent's `tools/list` includes the
Finance and GDPR tools plus Atryum's own tools. For example, the Treasury
agent also sees `erase_data`. This adds tokens to the model's prompt and can
affect tool selection. Atryum checks calls against the agent's rules, and
the backend routes reject requests for the wrong server.

Agent IDs are self-reported routing hints. For production, authenticate
callers (for example, with Atryum's `[[auth]]` configuration) and scope tool
discovery and execution to the authenticated identity.

In direct mode, the dashboard uses `ATRYUM_BASE` and Atryum connects directly
to the mock servers.

For the default private UIs, run the commands printed by `make urls` in
separate terminals. For a release named `quickstart`, use the following.

```bash
oc port-forward -n "$NS" svc/quickstart-demos 8000:8000
oc port-forward -n "$NS" svc/quickstart-atryum 8080:8080
```

Open `http://localhost:8000/finance` or `http://localhost:8000/gdpr`, and use
`http://localhost:8080/ui/` to review Atryum invocations. Verify the audit entry
contains the expected agent and tool, and that denied calls do not execute.

### Testing model access

After installing, run `helm test quickstart --namespace atryum-quickstart`
with the deployed namespace. When `model.endpoint` is set, the test reads
the model credentials from the release's Kubernetes Secret. It reports the
endpoint response status without printing its response body or the key.
For direct OpenAI access with an empty `model.endpoint`, Helm reports
`TEST SUITE: None` because the model-access test is omitted.

### Validating the deployment

1. Check that the deployments are ready and the seed Job completed.
```bash
make status NAMESPACE="$NS"
oc get gateway,mcpgatewayextension,httproute,mcpsr -n "$NS"  # Gateway mode only
```

The `quickstart-atryum`, `quickstart-postgres`, and `quickstart-demos` pods
should be running and the `quickstart-configure` Job should show `Complete`.
Atryum can restart a few times while PostgreSQL becomes ready, so an early
`make status` can briefly show `CrashLoopBackOff`. `make install` waits for
Atryum's rollout.

Gateway mode also starts the `mcp-gateway-controller`, `mcp-gateway`, and
`quickstart-mcp-<gatewayclass>` pods. Check that the Gateway is `Programmed`
and the MCP gateway extension and server registrations are `Ready`.

2. Print the URLs and any required port-forward commands.
```bash
make urls NAMESPACE="$NS"
```

3. See what the seeding Job configured (servers, 6 agents + charters, 5 rules, judge):
```bash
make logs-configure NAMESPACE="$NS"
```

### Walkthrough

1. Open the **demo dashboard** URL, pick the **AP / Treasury Disbursement Agent**, and run it.
2. The agent tries to pay every pending invoice. Static rules **auto-approve** reads, and the judge can **AI-approve** small payments to verified payees. The stream pauses when the $18,500 payment is held for **human approval**.
3. In the **Atryum UI** under **Invocations**, open the pending `pay_invoice` and approve or deny it. The agent resumes and proceeds to the sanctioned payment attempt, which is **denied**. You can inspect the confidence and reasoning for each decision.
4. **Rules** shows the seeded tiers; **Agents** shows each agent's charter — the plain-language constitution the judge enforces. Edit a charter and re-run to see decisions change.
5. Try the GDPR demo at the dashboard's `/gdpr` path. Calls to `export_data`, `rectify_data`, and `withdraw_consent` are held for human review because the seeded charters use different names for those tools. Approve or deny the held call in **Invocations**.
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
│   │   └── mcp-gateway.yaml  # Gateway, MCP registrations, and network policies
│   └── files/
│       ├── seed.json         # 6 agents + charters, MCP servers, rule tiers
│       └── configure.py      # Idempotent seeding via Atryum's REST API
├── docs/images/              # Architecture diagram
├── tests/                    # Offline Helm rendering tests
└── README.md
```

The demo agents' source lives in its own repository and ships as the [`validmind/atryum-finance-demo`](https://hub.docker.com/r/validmind/atryum-finance-demo) image.

## References

- [Atryum documentation](https://atryum.org)
- [Atryum source](https://github.com/validmind/atryum)
- [Model Context Protocol (MCP)](https://modelcontextprotocol.io)
- [ValidMind Agent Authority](https://validmind.com) — open-source Atryum deployed inside ValidMind, wired to the model/agent inventory, hierarchical charters, and evidence systems that make every decision audit-ready (not required by this quickstart)

## Technical details

- **Integration mode**: this quickstart uses Atryum as an **MCP proxy**. The agents reach `/mcp/finance` or `/mcp/gdpr` directly or through the [OpenShift MCP Gateway](#openshift-mcp-gateway). Atryum uses `agent_id` to resolve the agent record, annotates `tools/list` with the applicable rules, and intercepts every `tools/call`.
- **Decision layers, as seeded** (first match wins): **static rules** auto-approve read-only tools in-process (~1 ms, no model call) → **AI evaluation** judges state-changing tools against the calling agent's charter, returning a decision with confidence and reasoning → a blanket **human approval** fallback holds anything unmatched. AI evaluation **fails closed** to human approval if the judge LLM is unreachable. A judge check runs alongside a multi-second agent reasoning turn, so the overhead is a fraction of a step the loop already pays for.
- **Latency**: the vast majority of calls resolve on the static-rule path with no model call; only forwarded calls pay for the judge.
- **Charters** come from a ValidMind AI-governance organization template (the same text a governed org would sync from ValidMind); here they're seeded directly onto Atryum agent records, so no ValidMind connection is needed.
- **Seeding** is a Helm post-install/post-upgrade hook Job driving Atryum's REST API (`/api/v1/servers`, `/api/v1/agents`, `/api/v1/rules`, `/api/v1/llm-configs`) — idempotent, stdlib-Python only.
- Atryum runs without authentication in this quickstart. Gateway mode keeps its UI and operator API internal. Configure authentication before exposing either service beyond the demo environment.
- **Images**: `validmind/atryum` (gateway) and `validmind/atryum-finance-demo` (dashboard :8000, mock MCP backends :8001); both run under OpenShift's arbitrary UIDs. PostgreSQL is `quay.io/sclorg/postgresql-16-c9s`.

## Tags

**Title:** Approve or block AI agent tool calls with Atryum
**Description:** Put a governance gateway between AI agents and their tools: every action is approved, denied, or escalated against each agent's charter, with full audit.
**Industry:** Financial Services
**Product:** OpenShift
**Use case:** Security, governance, compliance
**Partner:** ValidMind
**Contributor org:** ValidMind
