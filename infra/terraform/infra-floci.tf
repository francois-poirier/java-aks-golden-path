###############################################################################
# Golden Path · Data infrastructure for Java (Spring Boot) microservices
#   - Azure Event Hubs  (namespace + least-privilege SAS rule)
#   - Azure SQL         (logical server + database)
#
# Default target: Floci-AZ at https://localhost:4577 (local emulator).
# `target = "azure"` enables the resources the emulator does not support and
# turns off every key and password: services authenticate with Workload Identity
# (workload-identity.tf). Real Azure is validated with `terraform test` only.
#
# Requirements (local):
#   1. docker compose -f infra/floci/compose.yaml up -d
#   2. ./infra/floci/trust-ca.sh && export SSL_CERT_FILE=$PWD/.floci/ca-bundle.pem
#   3. terraform -chdir=infra/terraform init && terraform -chdir=infra/terraform apply
###############################################################################

terraform {
  required_version = ">= 1.6"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

# ----------------------------------------------------------------------------
# Variables (with validation: failing early is cheaper than failing at runtime)
# ----------------------------------------------------------------------------

variable "target" {
  description = "Where to provision: 'floci' (local emulator) or 'azure' (real subscription)."
  type        = string
  default     = "floci"

  validation {
    condition     = contains(["floci", "azure"], var.target)
    error_message = "target must be 'floci' or 'azure'."
  }
}

variable "subscription_id" {
  description = "Azure only: subscription to deploy to. Null: ARM_SUBSCRIPTION_ID."
  type        = string
  default     = null
}

variable "floci_metadata_host" {
  description = "Floci-AZ host:port (no scheme; the provider uses HTTPS)."
  type        = string
  default     = "localhost:4577"
}

variable "data_plane_host" {
  description = "Host the PODS use to reach the emulator data planes. On minikube: host.minikube.internal."
  type        = string
  default     = "host.minikube.internal"
}

variable "floci_eventhub_namespace" {
  description = "Event Hubs namespace in Floci-AZ (the emulator default)."
  type        = string
  default     = "emulatorNs1"
}

variable "eventhub_amqp_port" {
  description = "AMQP port of the Floci-AZ namespace (see GET .../namespaces/{ns}/connection if dynamic)."
  type        = number
  default     = 5672
}

variable "sql_port" {
  description = "TDS port published by Floci-AZ (FLOCI_AZ_SERVICES_SQL_DEFAULT_PORT)."
  type        = number
  default     = 1433
}

variable "service_name" {
  description = "Logical name of the microservice that owns these resources."
  type        = string
  default     = "orders-service"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,30}$", var.service_name))
    error_message = "service_name: lowercase, digits and dashes, 3-31 characters."
  }
}

variable "team" {
  description = "Owning team (required: every piece of the golden path has an owner)."
  type        = string
  default     = "platform"
}

variable "location" {
  type    = string
  default = "westeurope"
}

variable "eventhub_name" {
  description = "Event hub used by the service. In Floci-AZ it must exist in FLOCI_AZ_SERVICES_EVENT_HUB_ENTITIES."
  type        = string
  default     = "orders"
}

variable "eventhub_partitions" {
  type    = number
  default = 4
}

variable "consumer_group" {
  description = "Consumer group of the Event Hubs consumer (shipping-service). In Floci-AZ it must be listed in FLOCI_AZ_SERVICES_EVENT_HUB_CONSUMER_GROUPS."
  type        = string
  default     = "shipping"
}

locals {
  is_emulator = var.target == "floci"

  # Names are global in Azure: random suffix to avoid collisions.
  suffix = random_string.suffix.result
  prefix = "${var.service_name}-${local.suffix}"

  tags = {
    service     = var.service_name
    team        = var.team
    environment = local.is_emulator ? "local" : "azure"
    managed_by  = "terraform"
    golden_path = "java-spring-boot"
  }
}

# ----------------------------------------------------------------------------
# Provider: pointed at Floci-AZ as a "custom cloud" through metadata_host.
# Credentials: the dev app Floci-AZ seeds by default (not secrets).
# ----------------------------------------------------------------------------

provider "azurerm" {
  features {
    storage {
      # Floci-AZ serves Blob on its own port, but the provider would call
      # <account>.blob/queue.core.windows.net (real Azure) to read data-plane
      # properties. ARM only, locally.
      data_plane_available = !local.is_emulator
    }
  }

  # Real Azure: storage accounts have no shared key, so data-plane calls use Entra ID.
  storage_use_azuread = !local.is_emulator

  # Floci-AZ: its dev app (not a secret). Real Azure: az login locally, or the
  # pipeline's OIDC federation through ARM_* variables; never secrets in the repo.
  environment     = local.is_emulator ? "stack" : "public"
  metadata_host   = local.is_emulator ? var.floci_metadata_host : null
  use_cli         = !local.is_emulator
  subscription_id = local.is_emulator ? "00000000-0000-0000-0000-000000000001" : var.subscription_id
  tenant_id       = local.is_emulator ? "00000000-0000-0000-0000-000000000002" : null
  client_id       = local.is_emulator ? "11111111-1111-1111-1111-111111111111" : null
  client_secret   = local.is_emulator ? "floci-az-dev-secret" : null
}

# Real Azure: whoever runs Terraform becomes the SQL Entra admin.
data "azurerm_client_config" "current" {
  count = local.is_emulator ? 0 : 1
}

resource "random_string" "suffix" {
  length  = 5
  upper   = false
  special = false
}

# Meets the SQL Server complexity policy (otherwise: 400 PasswordNotComplex).
resource "random_password" "sql_admin" {
  length           = 24
  min_upper        = 2
  min_lower        = 2
  min_numeric      = 2
  min_special      = 2
  override_special = "!#%*-_+="
}

resource "azurerm_resource_group" "this" {
  name     = "rg-${local.prefix}"
  location = var.location
  tags     = local.tags
}

# ----------------------------------------------------------------------------
# Event Hubs
# ----------------------------------------------------------------------------

# Floci-AZ does not serve Microsoft.EventHub through ARM (404): the namespace is created
# with the emulator's own API, which starts an AMQP broker (port 5672). Requires curl.
resource "terraform_data" "floci_eventhub_namespace" {
  count = local.is_emulator ? 1 : 0

  triggers_replace = [var.floci_metadata_host, var.floci_eventhub_namespace]

  provisioner "local-exec" {
    command = "curl -sS --fail-with-body --max-time 300 -X PUT -H 'Content-Type: application/json' -d '{}' http://${var.floci_metadata_host}/devstoreaccount1-eventhub/namespaces/${var.floci_eventhub_namespace}"
  }
}

resource "azurerm_eventhub_namespace" "this" {
  count = local.is_emulator ? 0 : 1

  name                = "evhns-${local.prefix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  sku                 = "Standard"
  capacity            = 1
  minimum_tls_version = "1.2"
  # No SAS keys: senders and receivers use Entra ID (workload-identity.tf).
  local_authentication_enabled = false
  tags                         = local.tags
}

# Floci-AZ: event hubs do NOT exist in ARM (404) -> they are created in compose.yaml.
resource "azurerm_eventhub" "this" {
  count = local.is_emulator ? 0 : 1

  name              = var.eventhub_name
  namespace_id      = azurerm_eventhub_namespace.this[0].id
  partition_count   = var.eventhub_partitions
  message_retention = 1
}

resource "azurerm_eventhub_consumer_group" "this" {
  count = local.is_emulator || var.consumer_group == "$Default" ? 0 : 1

  name                = var.consumer_group
  namespace_name      = azurerm_eventhub_namespace.this[0].name
  eventhub_name       = azurerm_eventhub.this[0].name
  resource_group_name = azurerm_resource_group.this.name
}

# ----------------------------------------------------------------------------
# Checkpoint store for Event Hubs consumers (Blob Storage)
# EventProcessorClient keeps partition ownership and offsets here, so a
# restarted or scaled-out consumer resumes where it left off.
# ----------------------------------------------------------------------------

resource "azurerm_storage_account" "checkpoints" {
  # 3-24 lowercase letters and digits, globally unique.
  name                            = substr("st${replace(var.service_name, "-", "")}${local.suffix}", 0, 24)
  resource_group_name             = azurerm_resource_group.this.name
  location                        = azurerm_resource_group.this.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false
  # Real Azure: no account key, Entra ID only (the emulator's Blob only speaks Shared Key).
  shared_access_key_enabled       = local.is_emulator
  default_to_oauth_authentication = !local.is_emulator
  tags                            = local.tags
}

resource "azurerm_storage_container" "checkpoints" {
  name                  = "eventhub-checkpoints"
  storage_account_id    = azurerm_storage_account.checkpoints.id
  container_access_type = "private"
}

# ----------------------------------------------------------------------------
# Azure SQL
# ----------------------------------------------------------------------------

resource "azurerm_mssql_server" "this" {
  name                = "sql-${local.prefix}"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  version             = "12.0"
  # Floci-AZ: SQL login with a password. Real Azure: Entra ID only, no password.
  administrator_login          = local.is_emulator ? "sqladmin" : null
  administrator_login_password = local.is_emulator ? random_password.sql_admin.result : null
  minimum_tls_version          = "1.2"
  tags                         = local.tags

  dynamic "azuread_administrator" {
    for_each = local.is_emulator ? [] : [data.azurerm_client_config.current[0]]
    content {
      login_username              = "terraform-deployer"
      object_id                   = azuread_administrator.value.object_id
      tenant_id                   = azuread_administrator.value.tenant_id
      azuread_authentication_only = true
    }
  }
}

resource "azurerm_mssql_database" "app" {
  name      = replace(var.service_name, "-", "_")
  server_id = azurerm_mssql_server.this.id
  sku_name  = "S0"
  tags      = local.tags
}

# Floci-AZ only records the server and database in ARM: the real SQL Server only has
# "sa" (with the admin password). The database and login are created by hand.
# Requires docker. If the SQL container is recreated:
#   terraform apply -replace='terraform_data.floci_sql_bootstrap[0]'
resource "terraform_data" "floci_sql_bootstrap" {
  count = local.is_emulator ? 1 : 0

  triggers_replace = [azurerm_mssql_database.app.id]

  provisioner "local-exec" {
    command = "docker exec -e SQLCMDPASSWORD floci-az-sql-${azurerm_mssql_server.this.name} /opt/mssql-tools18/bin/sqlcmd -C -b -S localhost -U sa -Q \"$BOOTSTRAP_SQL\""

    environment = {
      SQLCMDPASSWORD = random_password.sql_admin.result
      BOOTSTRAP_SQL  = <<-SQL
        IF DB_ID('${azurerm_mssql_database.app.name}') IS NULL CREATE DATABASE [${azurerm_mssql_database.app.name}];
        IF SUSER_ID('${azurerm_mssql_server.this.administrator_login}') IS NULL CREATE LOGIN [${azurerm_mssql_server.this.administrator_login}] WITH PASSWORD = '${random_password.sql_admin.result}';
        EXEC('USE [${azurerm_mssql_database.app.name}]; IF USER_ID(''${azurerm_mssql_server.this.administrator_login}'') IS NULL CREATE USER [${azurerm_mssql_server.this.administrator_login}] FOR LOGIN [${azurerm_mssql_server.this.administrator_login}]; ALTER ROLE db_owner ADD MEMBER [${azurerm_mssql_server.this.administrator_login}];');
      SQL
    }
  }
}

# In Floci-AZ firewall rules are metadata only (no filtering) and the Terraform
# resource is not listed as supported -> real Azure only.
resource "azurerm_mssql_firewall_rule" "allow_azure_services" {
  count = local.is_emulator ? 0 : 1

  name             = "AllowAzureServices"
  server_id        = azurerm_mssql_server.this.id
  start_ip_address = "0.0.0.0"
  end_ip_address   = "0.0.0.0"
}

# ----------------------------------------------------------------------------
# Outputs: exactly what the Helm chart consumes (Kubernetes Secret). Floci-AZ only:
# on real Azure there are no keys or passwords (see helm_values in workload-identity.tf).
# ----------------------------------------------------------------------------

locals {
  # The emulator does not check keys; "devkey" is not a secret.
  eventhub_connection_string = local.is_emulator ? join("", [
    "Endpoint=sb://${var.data_plane_host}:${var.eventhub_amqp_port};",
    "SharedAccessKeyName=RootManageSharedAccessKey;",
    "SharedAccessKey=devkey;",
    "UseDevelopmentEmulator=true;",
  ]) : null

  # Floci-AZ serves Blob path-style on its single port (plain HTTP inside the cluster).
  checkpoint_store_endpoint = local.is_emulator ? "http://${var.data_plane_host}:${split(":", var.floci_metadata_host)[1]}/${azurerm_storage_account.checkpoints.name}" : azurerm_storage_account.checkpoints.primary_blob_endpoint
  checkpoint_store_connection_string = local.is_emulator ? join("", [
    "DefaultEndpointsProtocol=http;",
    "AccountName=${azurerm_storage_account.checkpoints.name};",
    "AccountKey=${azurerm_storage_account.checkpoints.primary_access_key};",
    "BlobEndpoint=${local.checkpoint_store_endpoint};",
  ]) : null

  sql_host = local.is_emulator ? "${var.data_plane_host}:${var.sql_port}" : "${azurerm_mssql_server.this.fully_qualified_domain_name}:1433"

  # trustServerCertificate only locally: the emulator SQL uses a self-signed cert.
  jdbc_url = join("", [
    "jdbc:sqlserver://${local.sql_host};",
    "databaseName=${azurerm_mssql_database.app.name};",
    "encrypt=true;",
    "trustServerCertificate=${local.is_emulator};",
    "loginTimeout=30;",
  ])
}

output "eventhub_namespace" {
  value = local.is_emulator ? var.floci_eventhub_namespace : azurerm_eventhub_namespace.this[0].name
}

output "eventhub_name" {
  value = var.eventhub_name
}

output "eventhub_consumer_group" {
  value = var.consumer_group
}

output "eventhub_connection_string" {
  value     = local.eventhub_connection_string
  sensitive = true
}

output "checkpoint_store_connection_string" {
  value     = local.checkpoint_store_connection_string
  sensitive = true
}

output "checkpoint_store_endpoint" {
  value = local.checkpoint_store_endpoint
}

output "checkpoint_store_account_name" {
  value = azurerm_storage_account.checkpoints.name
}

output "checkpoint_store_container" {
  value = azurerm_storage_container.checkpoints.name
}

output "sql_jdbc_url" {
  value = local.jdbc_url
}

output "sql_username" {
  value = local.is_emulator ? azurerm_mssql_server.this.administrator_login : null
}

output "sql_password" {
  value     = local.is_emulator ? random_password.sql_admin.result : null
  sensitive = true
}
