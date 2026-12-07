# Golden Path · Java (Spring Boot) microservices on AKS

A paved path for Spring Boot services that use **Azure SQL** and **Event Hubs**,
with observability **without code changes** (OpenTelemetry Java Agent → Tempo / Prometheus / Loki).

| Component | Path | Owner |
|---|---|---|
| Local Azure emulator (Floci-AZ) | `infra/floci/` | platform |
| Data infrastructure (Terraform) | `infra/terraform/infra-floci.tf` | platform (template) |
| Base service chart | `charts/java-service/` | platform |
| Observability stack | `platform/observability/` | platform |
| Service values | `charts/java-service/examples/*.yaml` | service team |

## Local flow (Fedora + minikube)

```bash
# 0. Cluster
minikube start -p golden-path --cpus 6 --memory 8g

# 1. Azure emulator with TLS, the "orders" event hub, and SQL with a data plane
docker compose -f infra/floci/compose.yaml up -d
./infra/floci/trust-ca.sh && export SSL_CERT_FILE=$PWD/.floci/ca-bundle.pem

# 2. Infrastructure
terraform -chdir=infra/terraform init
terraform -chdir=infra/terraform apply

# 3. Platform observability
./platform/observability/install.sh

# 4. Sample app image
minikube -p golden-path image build -t localhost/orders-service:0.1.1 examples/orders-service

# 5. Secrets + service
./infra/terraform/create-k8s-secrets.sh orders-service orders
helm upgrade --install orders-service charts/java-service -n orders \
  -f charts/java-service/examples/orders-service-local.yaml

# 6. End-to-end check (SQL, Event Hubs, Tempo, Prometheus, Loki)
./scripts/smoke-test.sh
```

Prerequisites: `docker`, `minikube`, `kubectl`, `terraform` (>= 1.6), `helm` and `curl`.

`examples/orders-service` is a minimal Spring Boot app with no telemetry code, used to verify the path.

## Contract with development teams

A team only provides the image (`image.repository`, `image.tag`) and `owner.team`.
Minimum requirements in the application:

- `spring-boot-starter-actuator` (probes at `/actuator/health/{liveness,readiness}`).
- The driver `com.microsoft.sqlserver:mssql-jdbc` and `spring-cloud-azure-starter-eventhubs`
  (or the `azure-messaging-eventhubs` SDK); configuration arrives through environment variables.
- **Do not** add another OTel or Micrometer OTLP exporter: it would duplicate metrics.

## Guardrails (values.schema.json)

- `owner.team`, `image.repository`, and `image.tag` are required; `latest` is rejected.
- The OTel agent version is pinned to an exact semver — changing it is a production change.
- `env` cannot override `JAVA_TOOL_OPTIONS`, the platform's `OTEL_*` variables, or credentials.
- Credentials come only from Secrets; `limits.memory` is required (the JVM sizes its heap from it).
- Kill switch: `observability.enabled=false`.

## Known Floci-AZ limitations

- `Microsoft.EventHub` is **not** served through ARM (404). Locally, Terraform creates the namespace with the
  emulator's own API (needs `curl`) and the hubs are declared in `compose.yaml`
  (`FLOCI_AZ_SERVICES_EVENT_HUB_ENTITIES`). The `azurerm` Event Hubs resources apply only with `target=azure`.
- Do not publish port 5672 on the Floci-AZ container: the Event Hubs broker needs it.
- The emulator does not create the database or the admin login inside SQL Server; Terraform does it with
  `docker exec` (`terraform_data.floci_sql_bootstrap`). Re-run it with `-replace` if the SQL container is recreated.
- The SQL firewall is metadata only, so that resource is skipped locally.
- The emulator's SQL database does not persist across restarts of its container.
