###############################################################################
# Workload Identity: one user-assigned managed identity per service, trusted for
# the tokens of its Kubernetes ServiceAccount, with only the roles it needs.
# On AKS the pods then reach SQL, Event Hubs and Blob without any secret.
#
# Locally Floci-AZ records identities, federated credentials and role assignments
# through ARM but does not enforce them (and cannot exchange tokens): the pods
# keep using the Secrets of create-k8s-secrets.sh.
###############################################################################

variable "oidc_issuer_url" {
  description = "OIDC issuer of the cluster. AKS: az aks show -g <rg> -n <cluster> --query oidcIssuerProfile.issuerUrl -o tsv. Default: minikube's issuer (local)."
  type        = string
  default     = "https://kubernetes.default.svc.cluster.local"

  validation {
    condition     = startswith(var.oidc_issuer_url, "https://")
    error_message = "oidc_issuer_url must be an https URL."
  }
}

variable "workloads" {
  description = "Services deployed with the java-service chart, and what each may use (least privilege)."
  type = map(object({
    namespace   = string                   # Kubernetes namespace of the release
    sql         = optional(bool, false)    # read and write its database
    eventhubs   = optional(string, "none") # send | listen | none
    checkpoints = optional(bool, false)    # Blob checkpoint store (Event Hubs consumers)
  }))
  default = {
    "orders-service"   = { namespace = "orders", sql = true, eventhubs = "send" }
    "shipping-service" = { namespace = "shipping", eventhubs = "listen", checkpoints = true }
  }

  validation {
    condition     = alltrue([for w in values(var.workloads) : contains(["send", "listen", "none"], w.eventhubs)])
    error_message = "workloads[*].eventhubs must be send, listen or none."
  }
}

locals {
  # The chart names the ServiceAccount after the release: <release>-java-service.
  workload_subjects = { for name, w in var.workloads : name => "system:serviceaccount:${w.namespace}:${name}-java-service" }

  # Floci-AZ has no Event Hubs resources in ARM: the scope is the ID they would have.
  eventhub_scope = local.is_emulator ? join("/", [
    azurerm_resource_group.this.id, "providers/Microsoft.EventHub/namespaces",
    var.floci_eventhub_namespace, "eventhubs", var.eventhub_name,
  ]) : azurerm_eventhub.this[0].id

  # One role assignment per (service, role, scope), only where the service needs it.
  workload_roles = merge(
    { for name, w in var.workloads : "${name}/eventhubs-send" => {
      workload = name, role = "Azure Event Hubs Data Sender", scope = local.eventhub_scope
    } if w.eventhubs == "send" },
    { for name, w in var.workloads : "${name}/eventhubs-listen" => {
      workload = name, role = "Azure Event Hubs Data Receiver", scope = local.eventhub_scope
    } if w.eventhubs == "listen" },
    { for name, w in var.workloads : "${name}/checkpoints" => {
      workload = name, role = "Storage Blob Data Contributor", scope = azurerm_storage_container.checkpoints.id
    } if w.checkpoints },
  )
}

resource "azurerm_user_assigned_identity" "workload" {
  for_each = var.workloads

  name                = "id-${each.key}-${local.suffix}"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  tags                = merge(local.tags, { service = each.key })
}

resource "azurerm_federated_identity_credential" "workload" {
  for_each = var.workloads

  name                      = "k8s-${each.value.namespace}-${each.key}"
  user_assigned_identity_id = azurerm_user_assigned_identity.workload[each.key].id
  audience                  = ["api://AzureADTokenExchange"]
  issuer                    = var.oidc_issuer_url
  subject                   = local.workload_subjects[each.key]
}

resource "azurerm_role_assignment" "workload" {
  for_each = local.workload_roles

  scope                = each.value.scope
  role_definition_name = each.value.role
  principal_id         = azurerm_user_assigned_identity.workload[each.value.workload].principal_id
  principal_type       = "ServicePrincipal"
}

# ----------------------------------------------------------------------------
# Azure SQL: a contained database user per identity. Real Azure only: the
# emulator SQL Server has no Entra ID. Created WITH SID (derived from the client
# ID), so the server needs no Microsoft Graph permission to look the identity up.
# Runs as the Entra admin (whoever runs Terraform) with go-sqlcmd, which needs
# network access to the server: set sql_deployer_ip, or run it from inside Azure.
# ----------------------------------------------------------------------------

variable "sql_deployer_ip" {
  description = "Azure only: public IP of the machine running Terraform, allowed through the SQL firewall to create the database users. Null: no rule."
  type        = string
  default     = null
}

locals {
  # SID of an Entra application = bytes of its client ID GUID (first three groups little-endian).
  workload_sql_sids = { for name, id in azurerm_user_assigned_identity.workload : name => "0x${upper(join("", [
    join("", [for i in [6, 4, 2, 0] : substr(replace(id.client_id, "-", ""), i, 2)]),
    join("", [for i in [10, 8] : substr(replace(id.client_id, "-", ""), i, 2)]),
    join("", [for i in [14, 12] : substr(replace(id.client_id, "-", ""), i, 2)]),
    substr(replace(id.client_id, "-", ""), 16, 16),
  ]))}" }
}

resource "azurerm_mssql_firewall_rule" "deployer" {
  count = local.is_emulator || var.sql_deployer_ip == null ? 0 : 1

  name             = "terraform-deployer"
  server_id        = azurerm_mssql_server.this.id
  start_ip_address = var.sql_deployer_ip
  end_ip_address   = var.sql_deployer_ip
}

resource "terraform_data" "sql_workload_user" {
  for_each = local.is_emulator ? {} : { for name, w in var.workloads : name => w if w.sql }

  triggers_replace = [azurerm_mssql_database.app.id, azurerm_user_assigned_identity.workload[each.key].client_id]

  provisioner "local-exec" {
    command = "sqlcmd -S 'tcp:${azurerm_mssql_server.this.fully_qualified_domain_name},1433' -d '${azurerm_mssql_database.app.name}' --authentication-method ActiveDirectoryDefault -b -Q \"$GRANT_SQL\""

    environment = {
      GRANT_SQL = <<-SQL
        IF USER_ID('${azurerm_user_assigned_identity.workload[each.key].name}') IS NULL
          CREATE USER [${azurerm_user_assigned_identity.workload[each.key].name}] WITH SID = ${local.workload_sql_sids[each.key]}, TYPE = E;
        ALTER ROLE db_datareader ADD MEMBER [${azurerm_user_assigned_identity.workload[each.key].name}];
        ALTER ROLE db_datawriter ADD MEMBER [${azurerm_user_assigned_identity.workload[each.key].name}];
      SQL
    }
  }

  depends_on = [azurerm_mssql_firewall_rule.deployer]
}

# ----------------------------------------------------------------------------
# What the chart needs in Workload Identity mode, per service:
#   terraform output -json helm_values | jq '."orders-service"' > values-azure.json
#   helm upgrade --install orders-service charts/java-service -f <team values> -f values-azure.json
# ----------------------------------------------------------------------------

locals {
  jdbc_url_entra = join("", [
    "jdbc:sqlserver://${azurerm_mssql_server.this.fully_qualified_domain_name}:1433;",
    "databaseName=${azurerm_mssql_database.app.name};",
    "encrypt=true;",
    "loginTimeout=30;",
    "authentication=ActiveDirectoryDefault;",
  ])
}

output "workload_identity_client_ids" {
  description = "Client ID of each service's managed identity."
  value       = { for name, id in azurerm_user_assigned_identity.workload : name => id.client_id }
}

output "helm_values" {
  description = "Values for the java-service chart in Workload Identity mode, per service. No secret in them."
  value = { for name, w in var.workloads : name => {
    azure = {
      workloadIdentity = { enabled = true, clientId = azurerm_user_assigned_identity.workload[name].client_id }
      sql              = w.sql ? { enabled = true, url = local.jdbc_url_entra } : { enabled = false, url = "" }
      eventHubs = {
        enabled       = w.eventhubs != "none"
        namespace     = local.is_emulator ? var.floci_eventhub_namespace : azurerm_eventhub_namespace.this[0].name
        eventHubName  = var.eventhub_name
        consumerGroup = w.eventhubs == "listen" ? var.consumer_group : "$Default"
        checkpointStore = {
          enabled       = w.checkpoints
          accountName   = azurerm_storage_account.checkpoints.name
          containerName = azurerm_storage_container.checkpoints.name
        }
      }
    }
  } }
}
