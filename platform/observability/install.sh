#!/usr/bin/env bash
# Instala el stack de observabilidad de la plataforma en el namespace "observability".
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
NS=observability

helm repo add grafana https://grafana.github.io/helm-charts
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo add open-telemetry https://open-telemetry.github.io/opentelemetry-helm-charts
helm repo update

helm upgrade --install prometheus prometheus-community/prometheus -n $NS --create-namespace -f "$DIR/prometheus-values.yaml"
helm upgrade --install loki       grafana/loki                    -n $NS -f "$DIR/loki-values.yaml"
helm upgrade --install tempo      grafana/tempo                   -n $NS -f "$DIR/tempo-values.yaml"
helm upgrade --install grafana    grafana/grafana                 -n $NS -f "$DIR/grafana-values.yaml"
helm upgrade --install otel-collector open-telemetry/opentelemetry-collector -n $NS -f "$DIR/otel-collector-values.yaml"

echo "Grafana: kubectl -n $NS port-forward svc/grafana 3000:80  (admin/admin)"
