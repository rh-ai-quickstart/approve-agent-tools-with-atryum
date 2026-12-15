{{/* Component names, derived from the release. */}}
{{- define "quickstart.atryum" -}}{{ .Release.Name }}-atryum{{- end -}}
{{- define "quickstart.postgres" -}}{{ .Release.Name }}-postgres{{- end -}}
{{- define "quickstart.demo" -}}{{ .Release.Name }}-demos{{- end -}}
{{- define "quickstart.gateway" -}}{{ .Release.Name }}-mcp{{- end -}}

{{/* Resolve once so the Gateway and every Service URL use the same class. */}}
{{- define "quickstart.gatewayClass" -}}
{{- if not .Values._gatewayClass -}}
  {{- $name := .Values.mcpGateway.gatewayClassName -}}
  {{- /* Offline helm template and lint have no discovered Kubernetes kinds. */ -}}
  {{- if .Capabilities.APIVersions.Has "v1/Service" -}}
    {{- $apis := list "gateway.networking.k8s.io/v1/GatewayClass" "gateway.networking.k8s.io/v1/Gateway" "gateway.networking.k8s.io/v1/HTTPRoute"
                      "mcp.kuadrant.io/v1alpha1/MCPGatewayExtension" "mcp.kuadrant.io/v1alpha1/MCPServerRegistration" -}}
    {{- range $api := $apis -}}
      {{- if not ($.Capabilities.APIVersions.Has $api) -}}
        {{- fail (printf "Missing %s. Check Gateway API and the MCP Gateway Operator, or set mcpGateway.enabled=false for direct mode." $api) -}}
      {{- end -}}
    {{- end -}}
    {{- if and (not $name) .Release.IsUpgrade -}}
      {{- /* gatewayClassName is immutable. Reuse the installed class on upgrades. */ -}}
      {{- with lookup "gateway.networking.k8s.io/v1" "Gateway" .Release.Namespace (include "quickstart.gateway" .) -}}
        {{- $name = .spec.gatewayClassName -}}
      {{- end -}}
    {{- end -}}
    {{- if not $name -}}
      {{- $classes := lookup "gateway.networking.k8s.io/v1" "GatewayClass" "" "" -}}
      {{- $name = include "quickstart.selectGatewayClass" $classes.items -}}
    {{- end -}}
  {{- end -}}
  {{- $_ := set .Values "_gatewayClass" (default "openshift-default" $name) -}}
{{- end -}}
{{- .Values._gatewayClass -}}
{{- end -}}

{{- define "quickstart.selectGatewayClass" -}}
{{- $accepted := list -}}
{{- range $class := . -}}
  {{- if eq $class.spec.controllerName "openshift.io/gateway-controller/v1" -}}
    {{- range ($class.status | default dict).conditions -}}
      {{- if and (eq .type "Accepted") (eq .status "True") -}}
        {{- $accepted = append $accepted $class.metadata.name -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- if has "openshift-default" $accepted -}}
  openshift-default
{{- else if eq (len $accepted) 1 -}}
  {{- first $accepted -}}
{{- else -}}
  {{- fail "Cannot select an accepted OpenShift GatewayClass. Run 'oc get gatewayclass' and set mcpGateway.gatewayClassName, or set mcpGateway.enabled=false for direct mode." -}}
{{- end -}}
{{- end -}}

{{- define "quickstart.gatewayHost" -}}
{{- printf "%s-%s.%s.svc.cluster.local" (include "quickstart.gateway" .) (include "quickstart.gatewayClass" .) .Release.Namespace -}}
{{- end -}}

{{/* Common labels */}}
{{- define "quickstart.labels" -}}
app.kubernetes.io/part-of: approve-agent-tools-with-atryum
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/*
Model endpoint, normalized: no trailing slash and no trailing /v1 (Atryum's
judge and the chart's model-access test both append /v1/... themselves).
Empty when using OpenAI directly.
*/}}
{{- define "quickstart.modelEndpoint" -}}
{{- .Values.model.endpoint | trimSuffix "/" | trimSuffix "/v1" | trimSuffix "/" -}}
{{- end -}}

{{/* Judge provider: explicit override, else derived from the endpoint. */}}
{{- define "quickstart.modelProvider" -}}
{{- if .Values.model.provider -}}
{{- .Values.model.provider -}}
{{- else if (include "quickstart.modelEndpoint" .) -}}
openai_compatible
{{- else -}}
openai
{{- end -}}
{{- end -}}

{{/*
Postgres password: reuse the existing secret's value across upgrades so the
database keeps working; generate a fresh one on first install unless pinned
via .Values.postgres.password.

The generated value is memoized in .Values for the duration of the render —
randAlphaNum returns a DIFFERENT value on every call, and this helper is
included from both the postgres Secret and Atryum's config; without the memo
the two get different passwords and Atryum can never authenticate.
*/}}
{{- define "quickstart.postgresPassword" -}}
{{- if .Values.postgres.password -}}
{{- .Values.postgres.password -}}
{{- else -}}
{{- $existing := lookup "v1" "Secret" .Release.Namespace (include "quickstart.postgres" .) -}}
{{- if and $existing $existing.data (hasKey $existing.data "database-password") -}}
{{- index $existing.data "database-password" | b64dec -}}
{{- else -}}
{{- $gen := get .Values "_generatedPostgresPassword" | default (randAlphaNum 24) -}}
{{- $_ := set .Values "_generatedPostgresPassword" $gen -}}
{{- $gen -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Route host for a component ("" lets OpenShift assign one). */}}
{{- define "quickstart.atryumHost" -}}
{{- if .Values.atryum.route.host -}}
{{- .Values.atryum.route.host -}}
{{- else if .Values.clusterDomain -}}
{{- printf "%s-%s.%s" (include "quickstart.atryum" .) .Release.Namespace .Values.clusterDomain -}}
{{- end -}}
{{- end -}}

{{- define "quickstart.demoHost" -}}
{{- if .Values.demo.route.host -}}
{{- .Values.demo.route.host -}}
{{- else if .Values.clusterDomain -}}
{{- printf "%s-%s.%s" (include "quickstart.demo" .) .Release.Namespace .Values.clusterDomain -}}
{{- end -}}
{{- end -}}

{{/* Atryum's operator API stays internal in Gateway mode. */}}
{{- define "quickstart.atryumRouteEnabled" -}}
{{- if and .Values.atryum.route.enabled (not .Values.mcpGateway.enabled) -}}true{{- end -}}
{{- end -}}

{{/* Default the demo Route by deployment mode. Honor explicit true or false. */}}
{{- define "quickstart.demoRouteEnabled" -}}
{{- $enabled := .Values.demo.route.enabled -}}
{{- if or $enabled (and (kindIs "invalid" $enabled) (not .Values.mcpGateway.enabled)) -}}true{{- end -}}
{{- end -}}

{{/* Atryum's public base URL: explicit value > computed route host > in-cluster service. */}}
{{- define "quickstart.atryumPublicURL" -}}
{{- if .Values.atryum.publicBaseUrl -}}
{{- .Values.atryum.publicBaseUrl -}}
{{- else if and (include "quickstart.atryumRouteEnabled" .) (include "quickstart.atryumHost" .) -}}
{{- printf "https://%s" (include "quickstart.atryumHost" .) -}}
{{- else -}}
{{- printf "http://%s:8080" (include "quickstart.atryum" .) -}}
{{- end -}}
{{- end -}}
