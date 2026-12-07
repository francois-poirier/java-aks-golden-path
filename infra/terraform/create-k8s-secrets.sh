#!/usr/bin/env bash
# Turns Terraform outputs into the Secrets expected by the java-service chart.
#   ./infra/terraform/create-k8s-secrets.sh <release> [namespace] [components]
# components: comma-separated list, default "sql,eventhubs". Least privilege:
# give each service only what it uses.
#   sql          -> <release>-sql         (url, username, password)
#   eventhubs    -> <release>-eventhubs   (connection-string)
#   checkpoints  -> <release>-checkpoints (connection-string, account-name, endpoint), for Event Hubs consumers
# Local emulator only: on AKS the chart uses Workload Identity and no Secret.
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

# Read every output before creating the Secret, and refuse empty values: without a
# state, `terraform output` succeeds and prints nothing, and a failure inside the
# kubectl arguments would not stop the script. Either way the Secret would be empty.
out() {
  local value
  value=$($TF output -raw "$1")
  if [ -z "$value" ]; then
    echo "terraform output $1 is empty: run terraform apply first (target floci)" >&2
    return 1
  fi
  printf '%s' "$value"
}

IFS=, read -ra wanted <<<"$COMPONENTS"
for c in "${wanted[@]}"; do
  case "$c" in
    sql)
      url=$(out sql_jdbc_url)
      username=$(out sql_username)
      password=$(out sql_password)
      secret "${RELEASE}-sql" url="$url" username="$username" password="$password" ;;
    eventhubs)
      cs=$(out eventhub_connection_string)
      secret "${RELEASE}-eventhubs" connection-string="$cs" ;;
    checkpoints)
      cs=$(out checkpoint_store_connection_string)
      account=$(out checkpoint_store_account_name)
      endpoint=$(out checkpoint_store_endpoint)
      secret "${RELEASE}-checkpoints" connection-string="$cs" account-name="$account" endpoint="$endpoint" ;;
    *)
      echo "unknown component: $c (expected sql, eventhubs or checkpoints)" >&2
      exit 1 ;;
  esac
done

echo "Secrets for ${RELEASE} (${COMPONENTS}) ready in namespace $NS."
