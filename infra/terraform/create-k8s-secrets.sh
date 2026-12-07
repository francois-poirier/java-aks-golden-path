#!/usr/bin/env bash
# Convierte los outputs de Terraform en los Secrets que espera el chart java-service.
#   ./infra/terraform/create-k8s-secrets.sh <release> [namespace]
# Crea:  <release>-sql       (url, username, password)
#        <release>-eventhubs (connection-string)
set -euo pipefail

RELEASE="${1:?uso: $0 <release> [namespace]}"
NS="${2:-default}"
TF="terraform -chdir=$(dirname "$0")"

kubectl get ns "$NS" >/dev/null 2>&1 || kubectl create ns "$NS"

kubectl -n "$NS" create secret generic "${RELEASE}-sql" \
  --from-literal=url="$($TF output -raw sql_jdbc_url)" \
  --from-literal=username="$($TF output -raw sql_username)" \
  --from-literal=password="$($TF output -raw sql_password)" \
  --dry-run=client -o yaml | kubectl apply -f -

kubectl -n "$NS" create secret generic "${RELEASE}-eventhubs" \
  --from-literal=connection-string="$($TF output -raw eventhub_connection_string)" \
  --dry-run=client -o yaml | kubectl apply -f -

echo "Secrets ${RELEASE}-sql y ${RELEASE}-eventhubs listos en el namespace $NS."
