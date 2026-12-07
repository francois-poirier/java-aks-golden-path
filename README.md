# Golden Path · Java (Spring Boot) microservices on AKS

A proof of concept of a paved path for Spring Boot services that use **Azure SQL** and **Event Hubs**,
with observability **without code changes**. Two sample services share one Helm chart: `orders-service`
handles an HTTP request, queries SQL and publishes an event; `shipping-service` consumes it. Tempo shows the
whole flow as a single trace. Everything runs locally: Azure is emulated by
[Floci-AZ](https://floci.io/floci-az/) and Kubernetes by minikube.

- [Architecture](#architecture)
- [Quick start](#quick-start)
- [Run the PoC step by step](#run-the-poc-step-by-step)
- [Explore the telemetry](#explore-the-telemetry)
- [Troubleshooting](#troubleshooting)

## Architecture

```mermaid
flowchart LR
  subgraph host["Your machine (Docker)"]
    floci["Floci-AZ :4577<br/>Azure management API + Blob"]
    sql[("SQL Server :1433")]
    eh[["Event Hubs broker :5672"]]
    floci -- starts --> sql
    floci -- starts --> eh
  end

  subgraph k8s["minikube (profile golden-path)"]
    subgraph orders["namespace: orders"]
      app["orders-service<br/>Spring Boot + OTel agent"]
    end
    subgraph shipping["namespace: shipping"]
      cons["shipping-service<br/>Spring Boot + OTel agent"]
    end
    subgraph obs["namespace: observability"]
      col["OpenTelemetry Collector"]
      tempo["Tempo"]
      prom["Prometheus"]
      loki["Loki"]
      graf["Grafana"]
    end
  end

  tf["Terraform"] -- provisions --> floci
  app -- JDBC --> sql
  app -- AMQP send --> eh
  eh -- AMQP receive<br/>group shipping --> cons
  cons -- checkpoints --> floci
  app & cons -- OTLP :4318 --> col
  col -- traces --> tempo
  col -- metrics --> prom
  col -- logs --> loki
  graf --> tempo & prom & loki
```

### How the agent is injected

The application image does not change. The chart adds the agent when the pod starts.

```mermaid
sequenceDiagram
  participant K as Kubernetes
  participant I as initContainer otel-agent
  participant V as shared volume /otel-agent
  participant J as app container (JVM)
  participant C as OTel Collector
  K->>I: start
  I->>V: copy opentelemetry-javaagent.jar
  K->>J: start with JAVA_TOOL_OPTIONS and OTEL_* variables
  J->>V: JVM reads -javaagent from JAVA_TOOL_OPTIONS
  J->>C: traces, metrics and logs (OTLP)
```

### Who owns what

| Component | Path | Owner |
|---|---|---|
| Local Azure emulator | `infra/floci/` | platform |
| Data infrastructure (Terraform) | `infra/terraform/` | platform |
| Base service chart | `charts/java-service/` | platform |
| Observability stack and dashboards | `platform/observability/` | platform |
| Service values | `charts/java-service/examples/*.yaml` | service team |
| Sample apps (no telemetry code) | `examples/orders-service/` (producer), `examples/shipping-service/` (consumer) | example |

## Quick start

With the [prerequisites](#0-prerequisites) installed:

```bash
make up      # every step below + smoke test (about 5 minutes the first time)
make down    # removes the cluster, the emulator and the Terraform state
```

`make up` can be re-run safely: it skips what already exists (about 20 seconds when everything is up).
Each step is also a target (`make cluster`, `azure`, `observability`, `app`, `smoke`); `make help` lists them.

## Run the PoC step by step

These are the commands `make up` runs, for when you want to follow or debug each step.

```mermaid
flowchart TD
  s1["1. Start cluster"] --> s2["2. Start Azure emulator<br/>and trust its CA"]
  s2 --> s3["3. terraform apply"]
  s3 --> s4["4. Install observability"]
  s4 --> s5["5. Build the sample apps"]
  s5 --> s6["6. Create Secrets and deploy"]
  s6 --> s7["7. Smoke test"]
```

### 0. Prerequisites

`docker` (with `docker compose`), `minikube`, `kubectl`, `curl`, `terraform` (>= 1.6) and `helm` 3.

On Fedora, the last two can usually be installed with:

```bash
sudo dnf install helm
sudo dnf install dnf-plugins-core
sudo dnf config-manager addrepo --from-repofile=https://rpm.releases.hashicorp.com/fedora/hashicorp.repo
sudo dnf install terraform
```

The PoC was tested with Terraform 1.17.3 and Helm 3.17.3. It needs ports `4577`, `1433`, `5671` and `5672` free,
and about 8 GB of RAM for the cluster plus the emulator containers.

Run every command from the repository root.

### 1. Start the cluster

```bash
minikube start -p golden-path --cpus 6 --memory 8g
```

This also switches your `kubectl` context to `golden-path`.

### 2. Start the Azure emulator and trust its certificate

```bash
docker compose -f infra/floci/compose.yaml up -d
./infra/floci/trust-ca.sh
export SSL_CERT_FILE=$PWD/.floci/ca-bundle.pem
```

Terraform requires TLS. Repeat the `export` in every new terminal where you run Terraform.

### 3. Create Azure SQL, Event Hubs and the checkpoint store

```bash
terraform -chdir=infra/terraform init
terraform -chdir=infra/terraform apply
```

Expected: `Apply complete! Resources: 9 added`. `docker ps` now shows three containers:
the emulator, SQL Server (`floci-az-sql-...`) and the broker (`floci-az-artemis-...`).

### 4. Install the observability stack

```bash
./platform/observability/install.sh
kubectl -n observability get pods
```

Wait until every pod is `Running` and ready.

### 5. Build the sample apps inside the cluster

```bash
minikube -p golden-path image build -t localhost/orders-service:0.1.1 examples/orders-service
minikube -p golden-path image build -t localhost/shipping-service:0.1.0 examples/shipping-service
```

### 6. Create the Secrets and deploy the services

Each service gets only the Secrets it uses: the consumer has no database credentials.

```bash
./infra/terraform/create-k8s-secrets.sh orders-service orders sql,eventhubs
helm upgrade --install orders-service charts/java-service -n orders \
  -f charts/java-service/examples/orders-service-local.yaml

./infra/terraform/create-k8s-secrets.sh shipping-service shipping eventhubs,checkpoints
helm upgrade --install shipping-service charts/java-service -n shipping \
  -f charts/java-service/examples/shipping-service-local.yaml
```

### 7. Verify end to end

```bash
./scripts/smoke-test.sh
```

Expected:

```text
PASS  app: SQL query + Event Hubs send
PASS  Tempo: trace from this run
PASS  Prometheus: HTTP server metrics
PASS  Loki: application log from this run
PASS  Loki: shipping-service consumed the event
PASS  Tempo: one trace orders-service -> Event Hubs -> shipping-service
PASS  Grafana: RED dashboard provisioned
PASS  Grafana: RED dashboard lists orders-service
```

## Explore the telemetry

Generate some traffic. In one terminal:

```bash
kubectl -n orders port-forward svc/orders-service-java-service 8080:80
```

In another:

```bash
for i in $(seq 20); do curl -s http://localhost:8080/order; echo; done
```

Then open Grafana at <http://localhost:3000> (user `admin`, password `admin`):

```bash
kubectl -n observability port-forward svc/grafana 3000:80
```

### RED dashboard

**Dashboards → Golden Path → Java service · RED** shows, for the service picked at the top, the three signals
users feel: **R**ate (requests or events per second), **E**rrors (% failed) and **D**uration (p50/p95/p99).
Every service deployed with the chart appears in the list, with no work from its team.

| Section | Source | Shows data for |
|---|---|---|
| HTTP server | OTel agent metric `http.server.request.duration` (health probes excluded) | services that serve HTTP (`orders-service`) |
| Event Hubs consumer | Tempo span metrics of `process` spans | services that consume events (`shipping-service`) |

The dots on the Duration panels are **exemplars**: hover one and pick *Query with Tempo* to open the trace of that
exact request or event. The consumer panels are derived from traces, so they are exact at 100% sampling and an
undercount below it.

The dashboard is code: `platform/observability/dashboards/*.json`, provisioned by `install.sh` and read-only in
the UI. To change it, edit the JSON (or export it from Grafana) and run `make observability`.

### Explore

In **Explore**, pick a data source and run:

| Data source | Query | What you see |
|---|---|---|
| Tempo (TraceQL) | `{resource.service.name="orders-service"}` | HTTP request with its SQL and Event Hubs spans |
| Tempo (TraceQL) | `{name="GET /order"} >> {resource.service.name="shipping-service"}` | The same trace continued in the consumer (`process orders`, `checkpoint orders`) |
| Prometheus | `rate(http_server_request_duration_seconds_count{job="orders/orders-service"}[5m])` | Request rate |
| Loki | `{service_name=~"orders-service\|shipping-service"}` | Application logs of both services |

## Clean up

`make down`, or by hand:

```bash
minikube delete -p golden-path
docker compose -f infra/floci/compose.yaml down
docker ps -aq --filter name=floci-az- | xargs -r docker rm -f
rm -f infra/terraform/terraform.tfstate*
```

The emulator keeps its resources in memory. If you restart it, clean up and start again from step 1.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `x509: certificate signed by unknown authority` in Terraform | Run step 2 again and `export SSL_CERT_FILE` in this terminal. |
| `port is already allocated` for 5672 or 1433 | Another process or an old `floci-az-*` container holds it. Run **Clean up**. |
| `Login failed for user 'sqladmin'` | The SQL container was recreated. Run `terraform -chdir=infra/terraform apply -replace='terraform_data.floci_sql_bootstrap[0]'`. |
| Pod stuck in `CreateContainerConfigError` | The Secrets are missing. Run step 6. |
| `ImagePullBackOff` | The image is not in the cluster. Run step 5. |
| `shipping-service` logs no `order shipped` | Its consumer group must be lowercase and listed in `FLOCI_AZ_SERVICES_EVENT_HUB_CONSUMER_GROUPS` (see limitations). |
| Collector logs `connection refused` just after install | Tempo is still starting; the collector retries. |

Useful commands:

```bash
kubectl -n orders logs deploy/orders-service-java-service -c app
kubectl -n shipping logs deploy/shipping-service-java-service -c app
kubectl -n observability logs deploy/otel-collector
docker logs floci-az
```

## Contract with development teams

A team only provides the image (`image.repository`, `image.tag`) and `owner.team`.
Minimum requirements in the application:

- `spring-boot-starter-actuator` (probes at `/actuator/health/{liveness,readiness}`).
- The driver `com.microsoft.sqlserver:mssql-jdbc` and `spring-cloud-azure-starter-eventhubs`
  (or the `azure-messaging-eventhubs` SDK); configuration arrives through environment variables.
- **Do not** add another OTel or Micrometer OTLP exporter: it would duplicate metrics.
- Event Hubs consumers use `EventProcessorClient` with a Blob checkpoint store
  (`azure.eventHubs.checkpointStore.enabled=true`) and their **own consumer group**, never `$Default`.
  The agent continues the producer's trace in the `process` span: no tracing code is needed.

## Guardrails (values.schema.json)

- `owner.team`, `image.repository`, and `image.tag` are required; `latest` is rejected.
- The OTel agent version is pinned to an exact semver — changing it is a production change.
- `env` cannot override `JAVA_TOOL_OPTIONS`, any `OTEL_*` variable, the `K8S_*_NAME` pod identity,
  the datasource credentials or the Event Hubs and checkpoint store wiring. Agent settings go in `observability.extraAgentOptions`.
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
- Consumer groups are case-sensitive in the emulator (not in Azure), and `EventProcessorClient` lowercases the
  group name, so a processor on `$Default` never receives anything. Use lowercase groups and declare them in
  `FLOCI_AZ_SERVICES_EVENT_HUB_CONSUMER_GROUPS` (`compose.yaml`).
- Blob is served on the emulator port (`http://host.minikube.internal:4577/<account>`), not on
  `<account>.blob.core.windows.net`. Locally the provider sets `features.storage.data_plane_available = false`,
  otherwise it would call the real Azure endpoints.

## CI

`.github/workflows/ci.yml` runs on every pull request and on pushes to `main`:

- **Helm chart:** `./scripts/test-chart.sh` (lint, manifest validation, agent injection and guardrail tests).
- **Terraform:** `fmt -check`, `init -lockfile=readonly` and `validate`.

CI does not start Floci-AZ or a cluster; use `./scripts/smoke-test.sh` locally for the end-to-end check.

## Scope of this PoC

- Only the local emulator is tested. For real Azure, the `provider "azurerm"` block must be changed and `target=azure` validated.
- Observability settings (single replicas, `admin/admin`, 100% sampling) are for local use only.

## License

[MIT](LICENSE)
