#!/usr/bin/env bash
# Turns Terraform outputs into the Secrets expected by the java-service chart.
#   ./infra/terraform/create-k8s-secrets.sh <release> [namespace] [components]
# components: comma-separated list, default "sql,eventhubs". Least privilege:
# give each service only what it uses.
#   sql          -> <release>-sql         (url, username, password)
#   eventhubs    -> <release>-eventhubs   (connection-string)
#   checkpoints  -> <release>-checkpoints (connection-string), for Event Hubs consumers
set -euo pipefail

RELEASE="${1:?usage: $0 <release> [namespace] [sql,eventhubs,checkpoints]}"
NS="${2:-default}"
COMPONENTS="${3:-sql,eventhubs}"
TF="terraform -chdir=$(dirname "$0")"

kubectl get ns "$NS" >/dev/null 2>&1 || kubectl create ns "$NS"

secret() { # secret <name> <key=value>...
  local name=$1
  shift
  local args=()
  for kv in "$@"; do args+=(--from-literal="$kv"); done
  kubectl -n "$NS" create secret generic "$name" "${args[@]}" --dry-run=client -o yaml | kubectl apply -f -
}

IFS=, read -ra wanted <<<"$COMPONENTS"
for c in "${wanted[@]}"; do
  case "$c" in
    sql)
      secret "${RELEASE}-sql" \
        url="$($TF output -raw sql_jdbc_url)" \
        username="$($TF output -raw sql_username)" \
        password="$($TF output -raw sql_password)" ;;
    eventhubs)
      secret "${RELEASE}-eventhubs" connection-string="$($TF output -raw eventhub_connection_string)" ;;
    checkpoints)
      secret "${RELEASE}-checkpoints" connection-string="$($TF output -raw checkpoint_store_connection_string)" ;;
    *)
      echo "unknown component: $c (expected sql, eventhubs or checkpoints)" >&2
      exit 1 ;;
  esac
done

echo "Secrets for ${RELEASE} (${COMPONENTS}) ready in namespace $NS."
