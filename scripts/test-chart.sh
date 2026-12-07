#!/usr/bin/env bash
# Static tests for charts/java-service. Needs helm and docker (kubeconform).
set -euo pipefail
cd "$(dirname "$0")/.."
CHART=charts/java-service
VALUES=$CHART/examples/orders-service-local.yaml
KUBECONFORM=ghcr.io/yannh/kubeconform:v0.6.7
failed=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; failed=1; }

helm lint "$CHART" -f "$VALUES" --strict

render() { helm template orders-service "$CHART" -f "$VALUES" "$@"; }

# Both modes must render valid Kubernetes manifests.
for enabled in true false; do
  if render --set observability.enabled=$enabled | docker run --rm -i "$KUBECONFORM" -strict -summary -; then
    pass "manifests valid (observability=$enabled)"
  else
    fail "manifests valid (observability=$enabled)"
  fi
done

agent='-javaagent:/otel-agent/opentelemetry-javaagent.jar'
out=$(render)
grep -q -- "$agent" <<<"$out" && pass "agent injected by default" || fail "agent injected by default"
out=$(render --set observability.enabled=false)
grep -q -- "$agent" <<<"$out" && fail "kill switch removes the agent" || pass "kill switch removes the agent"

# Guardrails: each of these must be rejected by values.schema.json.
reject() {
  local name=$1 out
  shift
  if out=$(render "$@" 2>&1); then
    fail "rejects $name"
  elif grep -q "values don't meet the specifications" <<<"$out"; then
    pass "rejects $name"
  else
    fail "rejects $name (failed for another reason: $out)"
  fi
}
reject "missing team" --set owner.team=
reject "latest image tag" --set image.tag=latest
reject "JAVA_TOOL_OPTIONS override" --set env.JAVA_TOOL_OPTIONS=x
reject "OTEL_* override (sampler)" --set env.OTEL_TRACES_SAMPLER=always_on
reject "OTEL_* override (resource attributes)" --set env.OTEL_RESOURCE_ATTRIBUTES=x
reject "datasource URL override" --set env.SPRING_DATASOURCE_URL=x
reject "Event Hubs connection string override" --set env.SPRING_CLOUD_AZURE_EVENTHUBS_CONNECTIONSTRING=x
reject "floating agent version" --set observability.agent.tag=latest
reject "missing memory limit" --set resources.limits.memory=null

# ...while ordinary team settings must still be accepted.
if render --set-string env.SPRING_DATASOURCE_HIKARI_MAXIMUMPOOLSIZE=5,env.LOG_LEVEL=debug >/dev/null; then
  pass "accepts team env variables"
else
  fail "accepts team env variables"
fi

exit $failed
