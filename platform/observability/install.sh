#!/usr/bin/env bash
# Installs the platform observability stack in the "observability" namespace.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
NS=observability

# Pinned chart versions: the stack must be reproducible. Each chart pins its
# image to its own appVersion, so the chart version also fixes the image.
# Upgrading one of these is a platform change: run ./scripts/smoke-test.sh after it.
PROMETHEUS_CHART_VERSION=31.0.2        # Prometheus v3.16.0
LOKI_CHART_VERSION=7.7.0               # Loki 3.6.20
TEMPO_CHART_VERSION=3.2.1              # Tempo 3.1.1 (grafana-community)
GRAFANA_CHART_VERSION=14.7.1           # Grafana 13.3.2 (grafana-community)
OTEL_COLLECTOR_CHART_VERSION=0.184.3   # Collector 0.166.0

# grafana/grafana and grafana/tempo are deprecated: since 2026-01-30 they live in grafana-community.
helm repo add grafana https://grafana.github.io/helm-charts
helm repo add grafana-community https://grafana-community.github.io/helm-charts
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo add open-telemetry https://open-telemetry.github.io/opentelemetry-helm-charts
helm repo update

install() { # install <release> <chart> <version> <values file>...
  local release=$1 chart=$2 version=$3
  shift 3
  local files=()
  for f in "$@"; do files+=(-f "$DIR/$f"); done
  helm upgrade --install "$release" "$chart" --version "$version" -n "$NS" --create-namespace "${files[@]}"
}

# prometheus-slo-values.yaml is generated from slo/generate.py (SLO rules for every service).
install prometheus     prometheus-community/prometheus        "$PROMETHEUS_CHART_VERSION"     prometheus-values.yaml prometheus-slo-values.yaml
install loki           grafana/loki                           "$LOKI_CHART_VERSION"           loki-values.yaml
install tempo          grafana-community/tempo                "$TEMPO_CHART_VERSION"          tempo-values.yaml
# Dashboards as code: every JSON file in dashboards/ is provisioned in Grafana.
kubectl -n "$NS" create configmap grafana-dashboards-golden-path --from-file="$DIR/dashboards/" \
  --dry-run=client -o yaml | kubectl apply -f -
install grafana        grafana-community/grafana              "$GRAFANA_CHART_VERSION"        grafana-values.yaml
install otel-collector open-telemetry/opentelemetry-collector "$OTEL_COLLECTOR_CHART_VERSION" otel-collector-values.yaml

echo "Grafana: kubectl -n $NS port-forward svc/grafana 3000:80  (admin/admin)"
