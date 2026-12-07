#!/usr/bin/env bash
# End-to-end check of the golden path, run from a temporary pod in the cluster.
#   ./scripts/smoke-test.sh [release] [namespace] [consumer release] [consumer namespace]
# The consumer reads the events the producer sends; pass "" to skip its checks.
set -euo pipefail
RELEASE="${1:-orders-service}"
NS="${2:-orders}"
CONSUMER="${3-shipping-service}"
CONSUMER_NS="${4:-shipping}"

kubectl -n "$NS" rollout status "deploy/${RELEASE}-java-service" --timeout=240s
if [[ -n "$CONSUMER" ]]; then
  kubectl -n "$CONSUMER_NS" rollout status "deploy/${CONSUMER}-java-service" --timeout=240s
fi

kubectl -n "$NS" run "smoke-$$" -i --rm --quiet --restart=Never --image=curlimages/curl:8.11.1 \
  --env="SVC=$RELEASE" --env="CONSUMER=$CONSUMER" --env="URL=http://${RELEASE}-java-service/order" -- sh -s <<'EOF'
O=observability.svc.cluster.local
START=$(date +%s)
failed=0

# check <name> <expected text> <curl args...>: retries for about 2 minutes
check() {
  name=$1; expected=$2; shift 2
  for i in $(seq 1 24); do
    if curl -s -m 30 "$@" | grep -q "$expected"; then echo "PASS  $name"; return; fi
    sleep 5
  done
  echo "FAIL  $name"; failed=1
}

check "app: SQL query + Event Hubs send" '^ok ' "$URL"
check "Tempo: trace from this run" '"traceID"' -G "http://tempo.$O:3200/api/search" \
  --data-urlencode "q={resource.service.name=\"$SVC\" && name=\"GET /order\" && status!=error}" \
  -d "start=$START" -d "end=$((START + 600))"
check "Prometheus: HTTP server metrics" '"value"' -G "http://prometheus-server.$O/api/v1/query" \
  --data-urlencode "query=http_server_request_duration_seconds_count{job=~\".*/$SVC\",http_route=\"/order\"}"
check "Loki: application log from this run" '"values"' -G "http://loki.$O:3100/loki/api/v1/query_range" \
  --data-urlencode "query={service_name=\"$SVC\"} |= \"order processed\"" -d "start=${START}000000000"

if [ -n "$CONSUMER" ]; then
  check "Loki: $CONSUMER consumed the event" '"values"' -G "http://loki.$O:3100/loki/api/v1/query_range" \
    --data-urlencode "query={service_name=\"$CONSUMER\"} |= \"order shipped\"" -d "start=${START}000000000"
  # One trace from the HTTP request to the consumer, with no tracing code in either app.
  check "Tempo: one trace $SVC -> Event Hubs -> $CONSUMER" '"traceID"' -G "http://tempo.$O:3200/api/search" \
    --data-urlencode "q={resource.service.name=\"$SVC\" && name=\"GET /order\"} >> {resource.service.name=\"$CONSUMER\" && kind=consumer && status!=error}" \
    -d "start=$START" -d "end=$((START + 600))"
fi

# RED dashboard: provisioned from Git, and its service list (through Grafana) has this service.
check "Grafana: RED dashboard provisioned" '"provisioned":true' -u admin:admin \
  "http://grafana.$O/api/dashboards/uid/java-service-red"
check "Grafana: RED dashboard lists $SVC" "/$SVC\"" -u admin:admin -G \
  "http://grafana.$O/api/datasources/uid/prometheus/resources/api/v1/label/job/values" \
  --data-urlencode "match[]=target_info"
exit $failed
EOF
