#!/usr/bin/env bash
# Static tests for charts/java-service. Needs helm and docker (kubeconform).
set -euo pipefail
cd "$(dirname "$0")/.."
CHART=charts/java-service
VALUES=$CHART/examples/orders-service-local.yaml
CONSUMER_VALUES=$CHART/examples/shipping-service-local.yaml
KUBECONFORM=ghcr.io/yannh/kubeconform:v0.6.7
failed=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; failed=1; }

helm lint "$CHART" -f "$VALUES" --strict
helm lint "$CHART" -f "$CONSUMER_VALUES" --strict

render() { helm template orders-service "$CHART" -f "$VALUES" "$@"; }
# shellcheck disable=SC2120 # called with arguments through "$svc" below
render_consumer() { helm template shipping-service "$CHART" -f "$CONSUMER_VALUES" "$@"; }
# Workload Identity mode, with what `terraform output -json helm_values` gives.
WI=(--set azure.workloadIdentity.enabled=true --set azure.workloadIdentity.clientId=aabbccdd-eeff-1122-3344-556677889900
  --set 'azure.sql.url=jdbc:sqlserver://sql-x.database.windows.net:1433;databaseName=orders_service;encrypt=true;authentication=ActiveDirectoryDefault;'
  --set azure.eventHubs.namespace=evhns-orders-abcde --set azure.eventHubs.checkpointStore.accountName=stordersabcde)

# Both modes must render valid Kubernetes manifests.
for enabled in true false; do
  if render --set observability.enabled=$enabled | docker run --rm -i "$KUBECONFORM" -strict -summary -; then
    pass "manifests valid (observability=$enabled)"
  else
    fail "manifests valid (observability=$enabled)"
  fi
done

if render_consumer | docker run --rm -i "$KUBECONFORM" -strict -summary -; then
  pass "manifests valid (consumer)"
else
  fail "manifests valid (consumer)"
fi

for svc in render render_consumer; do
  if $svc "${WI[@]}" | docker run --rm -i "$KUBECONFORM" -strict -summary -; then
    pass "manifests valid (Workload Identity, $svc)"
  else
    fail "manifests valid (Workload Identity, $svc)"
  fi
done

agent='-javaagent:/otel-agent/opentelemetry-javaagent.jar'
out=$(render)
grep -q -- "$agent" <<<"$out" && pass "agent injected by default" || fail "agent injected by default"
out=$(render --set observability.enabled=false)
grep -q -- "$agent" <<<"$out" && fail "kill switch removes the agent" || pass "kill switch removes the agent"

# The producer gets SQL and no checkpoint store; the consumer the opposite.
checkpoint=SPRING_CLOUD_AZURE_EVENTHUBS_PROCESSOR_CHECKPOINTSTORE_CONNECTIONSTRING
out=$(render)
if grep -q SPRING_DATASOURCE_PASSWORD <<<"$out" && ! grep -q "$checkpoint" <<<"$out"; then
  pass "producer: SQL wired, no checkpoint store"
else
  fail "producer: SQL wired, no checkpoint store"
fi
out=$(render_consumer)
if ! grep -q SPRING_DATASOURCE <<<"$out" && grep -q "name: shipping-service-checkpoints" <<<"$out" \
  && grep -q '"shipping"' <<<"$(grep -A1 CONSUMER_CONSUMERGROUP <<<"$out")"; then
  pass "consumer: checkpoint store and own consumer group, no SQL"
else
  fail "consumer: checkpoint store and own consumer group, no SQL"
fi

# Workload Identity: the ServiceAccount Terraform trusts, the webhook label, no Secret.
for svc in render render_consumer; do
  out=$($svc "${WI[@]}")
  release=$(grep -m1 -oE 'app.kubernetes.io/instance: [a-z-]+' <<<"$out" | cut -d' ' -f2)
  if grep -q "kind: ServiceAccount" <<<"$out" \
    && grep -q "serviceAccountName: $release-java-service" <<<"$out" \
    && grep -q 'azure.workload.identity/client-id: "aabbccdd-eeff-1122-3344-556677889900"' <<<"$out" \
    && grep -q 'azure.workload.identity/use: "true"' <<<"$out" \
    && ! grep -q secretKeyRef <<<"$out"; then
    pass "Workload Identity ($release): ServiceAccount $release-java-service, no secretKeyRef"
  else
    fail "Workload Identity ($release): ServiceAccount $release-java-service, no secretKeyRef"
  fi
done
out=$(render)
if ! grep -qE "kind: ServiceAccount|serviceAccountName|azure.workload.identity" <<<"$out"; then
  pass "secrets mode: no ServiceAccount, no Workload Identity label"
else
  fail "secrets mode: no ServiceAccount, no Workload Identity label"
fi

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
reject "checkpoint store override" --set env.$checkpoint=x
reject "invalid checkpoint container name" --set azure.eventHubs.checkpointStore.containerName=Bad_Name
reject "floating agent version" --set observability.agent.tag=latest
reject "missing memory limit" --set resources.limits.memory=null
reject "Workload Identity without client ID" "${WI[@]}" --set azure.workloadIdentity.clientId=
reject "Workload Identity with a non-GUID client ID" "${WI[@]}" --set azure.workloadIdentity.clientId=orders
reject "Workload Identity with a password JDBC URL" "${WI[@]}" --set 'azure.sql.url=jdbc:sqlserver://x:1433;user=sa;password=x'
reject "Workload Identity without Event Hubs namespace" "${WI[@]}" --set azure.eventHubs.namespace=
reject "Workload Identity with a namespace FQDN" "${WI[@]}" --set azure.eventHubs.namespace=evhns-x.servicebus.windows.net
reject "Workload Identity override (AZURE_CLIENT_ID)" --set env.AZURE_CLIENT_ID=x
reject "credential override" --set env.SPRING_CLOUD_AZURE_CREDENTIAL_CLIENTSECRET=x
reject "Event Hubs namespace override" --set env.SPRING_CLOUD_AZURE_EVENTHUBS_NAMESPACE=x

# ...while ordinary team settings must still be accepted.
if render --set-string env.SPRING_DATASOURCE_HIKARI_MAXIMUMPOOLSIZE=5,env.LOG_LEVEL=debug >/dev/null; then
  pass "accepts team env variables"
else
  fail "accepts team env variables"
fi

exit $failed
