# terraform -chdir=infra/terraform test
# Plans with a mocked azurerm provider: no Azure subscription and no emulator
# needed, so CI runs it. It checks the configuration, not Azure's behaviour.

# Plan only (no provisioner runs, e.g. sqlcmd), with the mocked values already
# known at plan time. Mocked IDs must look like ARM IDs: the provider validates them.
mock_provider "azurerm" {
  override_during = plan

  mock_resource "azurerm_resource_group" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg" }
  }
  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-orders"
      client_id    = "aabbccdd-eeff-1122-3344-556677889900"
      principal_id = "99999999-8888-7777-6666-555555555555"
    }
  }
  mock_resource "azurerm_eventhub_namespace" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg/providers/Microsoft.EventHub/namespaces/ns" }
  }
  mock_resource "azurerm_eventhub" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg/providers/Microsoft.EventHub/namespaces/ns/eventhubs/orders" }
  }
  mock_resource "azurerm_storage_account" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg/providers/Microsoft.Storage/storageAccounts/st" }
  }
  mock_resource "azurerm_storage_container" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg/providers/Microsoft.Storage/storageAccounts/st/blobServices/default/containers/eventhub-checkpoints" }
  }
  mock_resource "azurerm_mssql_server" {
    defaults = {
      id                          = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg/providers/Microsoft.Sql/servers/sql-orders"
      fully_qualified_domain_name = "sql-orders.database.windows.net"
    }
  }
  mock_data "azurerm_client_config" {
    defaults = {
      object_id = "12345678-1234-1234-1234-123456789012"
      tenant_id = "00000000-0000-0000-0000-000000000002"
    }
  }
}

variables {
  target          = "azure"
  subscription_id = "00000000-0000-0000-0000-000000000001"
  oidc_issuer_url = "https://westeurope.oic.prod-aks.azure.com/00000000-0000-0000-0000-000000000002/11111111-2222-3333-4444-555555555555/"
}

run "azure_trusts_each_service_account" {
  command = plan

  assert {
    condition     = azurerm_federated_identity_credential.workload["orders-service"].subject == "system:serviceaccount:orders:orders-service-java-service"
    error_message = "orders-service must trust the chart's ServiceAccount (<release>-java-service) in namespace orders."
  }
  assert {
    condition     = azurerm_federated_identity_credential.workload["shipping-service"].subject == "system:serviceaccount:shipping:shipping-service-java-service"
    error_message = "shipping-service must trust its ServiceAccount in namespace shipping."
  }
  assert {
    condition = alltrue([for c in azurerm_federated_identity_credential.workload :
    c.issuer == var.oidc_issuer_url && c.audience == tolist(["api://AzureADTokenExchange"])])
    error_message = "Federated credentials must use the cluster issuer and the Workload Identity audience."
  }
}

run "azure_grants_least_privilege" {
  command = plan

  assert {
    condition = toset([for k, r in azurerm_role_assignment.workload : "${k}=${r.role_definition_name}"]) == toset([
      "orders-service/eventhubs-send=Azure Event Hubs Data Sender",
      "shipping-service/eventhubs-listen=Azure Event Hubs Data Receiver",
      "shipping-service/checkpoints=Storage Blob Data Contributor",
    ])
    error_message = "Each service must get exactly the roles it uses: orders sends, shipping receives and checkpoints."
  }
  assert {
    condition     = azurerm_role_assignment.workload["orders-service/eventhubs-send"].scope == azurerm_eventhub.this[0].id
    error_message = "Event Hubs roles must be scoped to the event hub, not the namespace or the subscription."
  }
  assert {
    condition     = azurerm_role_assignment.workload["shipping-service/checkpoints"].scope == azurerm_storage_container.checkpoints.id
    error_message = "The Blob role must be scoped to the checkpoint container."
  }
  assert {
    condition     = keys(terraform_data.sql_workload_user) == ["orders-service"]
    error_message = "Only orders-service gets a database user."
  }
}

run "azure_has_no_keys_or_passwords" {
  command = plan

  assert {
    condition     = azurerm_eventhub_namespace.this[0].local_authentication_enabled == false
    error_message = "Event Hubs must not accept SAS keys."
  }
  assert {
    condition     = azurerm_storage_account.checkpoints.shared_access_key_enabled == false
    error_message = "The storage account must not accept its account key."
  }
  assert {
    condition     = azurerm_mssql_server.this.azuread_administrator[0].azuread_authentication_only
    error_message = "Azure SQL must accept Entra ID only."
  }
  assert {
    condition     = azurerm_mssql_server.this.administrator_login_password == null
    error_message = "Azure SQL must have no admin password."
  }
  assert {
    condition     = output.eventhub_connection_string == null && output.checkpoint_store_connection_string == null && output.sql_password == null
    error_message = "No connection string or password may be output on Azure."
  }
}

run "azure_helm_values_are_complete" {
  command = plan

  assert {
    condition     = output.helm_values["orders-service"].azure.workloadIdentity.clientId == "aabbccdd-eeff-1122-3344-556677889900"
    error_message = "helm_values must carry the identity's client ID."
  }
  assert {
    condition     = endswith(output.helm_values["orders-service"].azure.sql.url, "authentication=ActiveDirectoryDefault;")
    error_message = "The JDBC URL must authenticate with Entra ID."
  }
  assert {
    condition = (output.helm_values["shipping-service"].azure.sql.enabled == false
      && output.helm_values["shipping-service"].azure.eventHubs.consumerGroup == "shipping"
    && output.helm_values["shipping-service"].azure.eventHubs.checkpointStore.enabled)
    error_message = "shipping-service: no SQL, its own consumer group, a checkpoint store."
  }
  assert {
    condition = (output.helm_values["orders-service"].azure.eventHubs.consumerGroup == "$Default"
    && output.helm_values["orders-service"].azure.eventHubs.checkpointStore.enabled == false)
    error_message = "orders-service only sends: no consumer group of its own, no checkpoint store."
  }
  assert {
    # GUID aabbccdd-eeff-1122-3344-556677889900 -> bytes ddccbbaa ffee 2211 3344556677889900
    condition     = local.workload_sql_sids["orders-service"] == "0xDDCCBBAAFFEE22113344556677889900"
    error_message = "The SQL SID must be the client ID GUID in its byte order."
  }
}

run "floci_keeps_secrets_mode" {
  command = plan

  variables {
    target          = "floci"
    oidc_issuer_url = "https://kubernetes.default.svc.cluster.local"
  }

  assert {
    condition     = length(azurerm_user_assigned_identity.workload) == 2 && length(azurerm_role_assignment.workload) == 3
    error_message = "Locally the identities and roles are recorded in Floci-AZ too."
  }
  assert {
    condition     = length(terraform_data.sql_workload_user) == 0 && length(azurerm_mssql_server.this.azuread_administrator) == 0
    error_message = "The emulator SQL Server has no Entra ID: no Entra admin, no database users."
  }
  assert {
    condition     = azurerm_storage_account.checkpoints.shared_access_key_enabled
    error_message = "The emulator Blob only speaks Shared Key."
  }
}
