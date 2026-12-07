###############################################################################
# Golden Path · Infra de datos para microservicios Java (Spring Boot)
#   - Azure Event Hubs  (namespace + regla SAS de mínimo privilegio)
#   - Azure SQL         (logical server + base de datos)
#
# Objetivo por defecto: Floci-AZ en https://localhost:4577 (emulador local).
# El MISMO código sirve para Azure real cambiando `target = "azure"`: los
# recursos que el emulador no soporta se activan solo en ese caso.
#
# Requisitos (local):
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
# Variables (con validación: fallar pronto es más barato que fallar en runtime)
# ----------------------------------------------------------------------------

variable "target" {
  description = "Dónde se aprovisiona: 'floci' (emulador local) o 'azure' (suscripción real)."
  type        = string
  default     = "floci"

  validation {
    condition     = contains(["floci", "azure"], var.target)
    error_message = "target debe ser 'floci' o 'azure'."
  }
}

variable "floci_metadata_host" {
  description = "host:puerto de Floci-AZ (sin esquema; el provider usa HTTPS)."
  type        = string
  default     = "localhost:4577"
}

variable "data_plane_host" {
  description = "Host con el que los PODS alcanzan los planos de datos del emulador. En minikube: host.minikube.internal."
  type        = string
  default     = "host.minikube.internal"
}

variable "floci_eventhub_namespace" {
  description = "Namespace de Event Hubs en Floci-AZ (el de por defecto del emulador)."
  type        = string
  default     = "emulatorNs1"
}

variable "eventhub_amqp_port" {
  description = "Puerto AMQP del namespace en Floci-AZ (ver GET .../namespaces/{ns}/connection si es dinámico)."
  type        = number
  default     = 5672
}

variable "sql_port" {
  description = "Puerto TDS publicado por Floci-AZ (FLOCI_AZ_SERVICES_SQL_DEFAULT_PORT)."
  type        = number
  default     = 1433
}

variable "service_name" {
  description = "Nombre lógico del microservicio dueño de estos recursos."
  type        = string
  default     = "orders-service"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,30}$", var.service_name))
    error_message = "service_name: minúsculas, dígitos y guiones, 3-31 caracteres."
  }
}

variable "team" {
  description = "Equipo propietario (obligatorio: toda pieza del golden path tiene dueño)."
  type        = string
  default     = "platform"
}

variable "location" {
  type    = string
  default = "westeurope"
}

variable "eventhub_name" {
  description = "Event hub que usa el servicio. En Floci-AZ debe existir en FLOCI_AZ_SERVICES_EVENT_HUB_ENTITIES."
  type        = string
  default     = "orders"
}

variable "eventhub_partitions" {
  type    = number
  default = 4
}

variable "consumer_group" {
  description = "Consumer group del servicio (en Floci-AZ usa '$Default' salvo que lo configures en el emulador)."
  type        = string
  default     = "$Default"
}

locals {
  is_emulator = var.target == "floci"

  # Nombres globales en Azure: sufijo aleatorio para evitar colisiones.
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
# Provider: apuntado a Floci-AZ como "cloud custom" vía metadata_host.
# Credenciales: las del dev app que Floci-AZ siembra por defecto (no son secretos).
# ----------------------------------------------------------------------------

provider "azurerm" {
  features {}

  # Contra Floci-AZ. Para Azure real, quita estas líneas y autentica con
  # OIDC/Managed Identity desde el pipeline (nunca con secretos en el repo).
  environment     = "stack"
  metadata_host   = var.floci_metadata_host
  use_cli         = false
  subscription_id = "00000000-0000-0000-0000-000000000001"
  tenant_id       = "00000000-0000-0000-0000-000000000002"
  client_id       = "11111111-1111-1111-1111-111111111111"
  client_secret   = "floci-az-dev-secret"
}

resource "random_string" "suffix" {
  length  = 5
  upper   = false
  special = false
}

# Cumple la política de complejidad de SQL Server (si no: 400 PasswordNotComplex).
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

# Floci-AZ no sirve Microsoft.EventHub por ARM (404): el namespace se crea con la
# API propia del emulador, que arranca un broker AMQP (puerto 5672). Requiere curl.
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
  tags                = local.tags
}

# Floci-AZ: los event hubs NO existen en ARM (404) -> se crean en compose.yaml.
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

# Mínimo privilegio: el servicio NO usa RootManageSharedAccessKey.
resource "azurerm_eventhub_namespace_authorization_rule" "app" {
  count = local.is_emulator ? 0 : 1

  name                = "${var.service_name}-send-listen"
  namespace_name      = azurerm_eventhub_namespace.this[0].name
  resource_group_name = azurerm_resource_group.this.name
  listen              = true
  send                = true
  manage              = false
}

# ----------------------------------------------------------------------------
# Azure SQL
# ----------------------------------------------------------------------------

resource "azurerm_mssql_server" "this" {
  name                         = "sql-${local.prefix}"
  resource_group_name          = azurerm_resource_group.this.name
  location                     = azurerm_resource_group.this.location
  version                      = "12.0"
  administrator_login          = "sqladmin"
  administrator_login_password = random_password.sql_admin.result
  minimum_tls_version          = "1.2"
  tags                         = local.tags
}

resource "azurerm_mssql_database" "app" {
  name      = replace(var.service_name, "-", "_")
  server_id = azurerm_mssql_server.this.id
  sku_name  = "S0"
  tags      = local.tags
}

# Floci-AZ solo registra el servidor y la BD en ARM: en el SQL Server real únicamente
# existe "sa" (con la contraseña del admin). Se crean la BD y el login a mano.
# Requiere docker. Si el contenedor SQL se recrea:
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

# En Floci-AZ las reglas de firewall son solo metadatos (no filtran) y el
# recurso Terraform no está listado como soportado -> solo en Azure real.
resource "azurerm_mssql_firewall_rule" "allow_azure_services" {
  count = local.is_emulator ? 0 : 1

  name             = "AllowAzureServices"
  server_id        = azurerm_mssql_server.this.id
  start_ip_address = "0.0.0.0"
  end_ip_address   = "0.0.0.0"
}

# ----------------------------------------------------------------------------
# Outputs: exactamente lo que consume el chart de Helm (Secret de Kubernetes)
# ----------------------------------------------------------------------------

locals {
  # El emulador no comprueba las claves; "devkey" no es un secreto.
  eventhub_connection_string = local.is_emulator ? join("", [
    "Endpoint=sb://${var.data_plane_host}:${var.eventhub_amqp_port};",
    "SharedAccessKeyName=RootManageSharedAccessKey;",
    "SharedAccessKey=devkey;",
    "UseDevelopmentEmulator=true;",
  ]) : azurerm_eventhub_namespace_authorization_rule.app[0].primary_connection_string

  sql_host = local.is_emulator ? "${var.data_plane_host}:${var.sql_port}" : "${azurerm_mssql_server.this.fully_qualified_domain_name}:1433"

  # trustServerCertificate solo en local: el SQL del emulador usa cert autofirmado.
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

output "sql_jdbc_url" {
  value = local.jdbc_url
}

output "sql_username" {
  value = azurerm_mssql_server.this.administrator_login
}

output "sql_password" {
  value     = random_password.sql_admin.result
  sensitive = true
}
