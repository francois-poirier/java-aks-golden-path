# Golden Path · Java (Spring Boot) microservices on AKS

A proof of concept of a paved path for Spring Boot services that use **Azure SQL** and **Event Hubs**,
with observability **without code changes**. Two sample services share one Helm chart: `orders-service`
handles an HTTP request, queries SQL and publishes an event; `shipping-service` consumes it. Tempo shows the
whole flow as a single trace. Every service gets a RED dashboard, four SLOs and burn-rate alerts with no work
from its team. Everything runs locally: Azure is emulated by
[Floci-AZ](https://floci.io/floci-az/) and Kubernetes by minikube.

Full report of what was built, configured and tested: [Spanish](docs/informe-poc.es.md) · [French](docs/rapport-poc.fr.md).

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
      am["Alertmanager<br/>page / ticket"]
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
  prom -- SLO burn alerts --> am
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
| Data infrastructure and Workload Identity (Terraform) | `infra/terraform/` | platform |
| Base service chart | `charts/java-service/` | platform |
| Observability stack and dashboards | `platform/observability/` | platform |
| Service values | `charts/java-service/examples/*.yaml` | service team |
| SLOs, burn-rate alerts and runbook | `platform/observability/slo/`, `docs/runbooks/` | platform |
| Sample apps (no telemetry code except marking a failed event) | `examples/orders-service/` (producer), `examples/shipping-service/` (consumer) | example |

## Quick start

With the [prerequisites](#0-prerequisites) installed:

```bash
make up      # every step below + smoke test (about 5 minutes the first time)
make down    # removes the cluster, the emulator and the Terraform state
```

`make up` can be re-run safely: it skips what already exists (about 20 seconds when everything is up).
Each step is also a target (`make cluster`, `azure`, `observability`, `app`, `smoke`); `make help` lists them.
`make test` runs the static tests (what CI runs) and `make slo-drill` rehearses an incident (see [SLOs and alerts](#slos-and-alerts)).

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

Expected: `Apply complete! Resources: 16 added`. `docker ps` now shows three containers:
the emulator, SQL Server (`floci-az-sql-...`) and the broker (`floci-az-artemis-...`).
The apply also records one managed identity per service, with its federated credential and roles
(see [Workload Identity](#workload-identity-aks)); locally the pods still use Secrets.

### 4. Install the observability stack

```bash
./platform/observability/install.sh
kubectl -n observability get pods
```

Wait until every pod is `Running` and ready.

### 5. Build the sample apps inside the cluster

```bash
minikube -p golden-path image build -t localhost/orders-service:0.3.0 examples/orders-service
minikube -p golden-path image build -t localhost/shipping-service:0.3.0 examples/shipping-service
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
PASS  Prometheus: SLO burn alerts loaded
PASS  Prometheus: SLO http-availability computed for orders-service
PASS  Prometheus: SLO events-availability computed for shipping-service
PASS  Prometheus: Alertmanager connected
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

### SLOs and alerts

Every service deployed with the chart gets four SLOs over 30 days, with no work from its team:

| SLO | Objective | Bad event | Source |
|---|---|---|---|
| `http-availability` | 99.5% | HTTP request answered with a 5xx | OTel agent metrics |
| `http-latency` | 99% | HTTP request slower than 500 ms | OTel agent metrics |
| `events-availability` | 99.5% | event whose `process` span ended in error | Tempo span metrics |
| `events-latency` | 99% | event processed in more than 512 ms | Tempo span metrics |

Alerts follow the multi-window, multi-burn-rate method of the
[Google SRE Workbook](https://sre.google/workbook/alerting-on-slos/):

- `SLOErrorBudgetBurnFast` → Alertmanager receiver **page**. Fires when 2% of the monthly budget goes in 1 hour
  (or 5% in 6 hours), confirmed by a short window, and only with at least 100 events in the long window.
- `SLOErrorBudgetBurnSlow` → receiver **ticket**. Fires when 10% of the budget goes in 1 or 3 days.
- Both link to the dashboard and to the [runbook](docs/runbooks/slo-burn.md).

The receivers are empty on purpose: wire PagerDuty or Opsgenie into `page` and Jira, Teams or Slack into
`ticket` in `platform/observability/prometheus-values.yaml`. Firing alerts appear in Grafana
(**Alerting → Alert rules**, and **Alerting → Active notifications** with *Choose Alertmanager* set to
`Alertmanager`, which shows where each one was routed) and in the Alertmanager UI
(`kubectl -n observability port-forward svc/prometheus-alertmanager 9093:9093`).

**Rehearse an incident.** `make slo-drill` makes `orders-service` fail half of 200 requests and waits until
Alertmanager pages (about 2 minutes). `make slo-drill MODE=event` makes `shipping-service` fail half of the
events instead. The page clears 5 to 30 minutes later; the ticket stays for hours, as after a real incident.

**Change an SLO.** The objectives, windows and burn rates are one table in
`platform/observability/slo/generate.py`. Edit it, run the script (it regenerates `rules.yaml` and
`prometheus-slo-values.yaml`), run `make test` (the promtool unit tests replay outages, slow leaks and low
traffic), then `make observability`.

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
- The driver `com.microsoft.sqlserver:mssql-jdbc` and `spring-cloud-azure-starter-eventhubs`.
  **Let Spring Cloud Azure build the clients** (inject `EventHubProducerClient`, or for consumers declare
  an `EventHubsRecordMessageListener` and an `EventHubsErrorHandler` and start the `EventProcessorClient`):
  never call `connectionString(...)` yourself. The same jar then runs with Secrets locally and with
  Workload Identity on AKS; configuration arrives through environment variables.
- **Do not** add another OTel or Micrometer OTLP exporter: it would duplicate metrics.
- Event Hubs consumers use `EventProcessorClient` with a Blob checkpoint store
  (`azure.eventHubs.checkpointStore.enabled=true`) and their **own consumer group**, never `$Default`.
  The agent continues the producer's trace in the `process` span: no tracing code is needed.
- In the event listener, **catch every exception**: one that escapes makes the SDK close the partition (in the
  emulator it then stayed stuck). To count the failed event in the `events-availability` SLO, mark the
  span, the only telemetry line the golden path asks for (dependency `io.opentelemetry:opentelemetry-api`,
  implemented by the agent):

  ```java
  } catch (RuntimeException e) {
    Span.current().setStatus(StatusCode.ERROR, e.getMessage());
    Span.current().recordException(e);
    log.error("event not processed", e);
  } finally {
    ctx.updateCheckpoint();
  }
  ```

## Workload Identity (AKS)

Locally the pods read credentials from Secrets, because Floci-AZ has no Entra ID token exchange.
On AKS there is **no secret at all**: each service has a user-assigned managed identity, Entra ID trusts
the tokens of its Kubernetes ServiceAccount, and the identity only gets the roles it uses.

| Service | Event Hubs (scope: the event hub) | Blob (scope: checkpoint container) | Azure SQL (its database) |
|---|---|---|---|
| `orders-service` | Azure Event Hubs Data Sender | none | `db_datareader`, `db_datawriter` |
| `shipping-service` | Azure Event Hubs Data Receiver | Storage Blob Data Contributor | none |

With `target = "azure"`, Terraform also turns every key off: no SAS on Event Hubs, no account key on the
storage account, Entra ID only on SQL (whoever runs Terraform is the SQL admin). No connection string or
password is output.

```bash
# The cluster needs --enable-oidc-issuer --enable-workload-identity.
export ARM_SUBSCRIPTION_ID=<subscription>          # and az login
ISSUER=$(az aks show -g <rg> -n <cluster> --query oidcIssuerProfile.issuerUrl -o tsv)
terraform -chdir=infra/terraform apply -var target=azure -var oidc_issuer_url="$ISSUER" \
  -var sql_deployer_ip="$(curl -s https://ifconfig.me)"   # to create the database users (go-sqlcmd)

# Per service: the chart values for Workload Identity (client ID, namespace, account, JDBC URL).
terraform -chdir=infra/terraform output -json helm_values | jq '."orders-service"' > orders-azure.json
helm upgrade --install orders-service charts/java-service -n orders \
  -f charts/java-service/examples/orders-service-local.yaml -f orders-azure.json --set environment=azure
```

The chart then creates the ServiceAccount `<release>-java-service` with the identity's client ID and labels
the pod `azure.workload.identity/use: "true"`. The AKS webhook injects `AZURE_CLIENT_ID`,
`AZURE_TENANT_ID` and a token, which Spring Cloud Azure and the SQL driver (`authentication=ActiveDirectoryDefault`)
pick up. `values.schema.json` rejects the mode if a client ID, namespace, account or Entra JDBC URL is missing.

**What is tested.** Locally: the apply against Floci-AZ (identities, federated credentials and roles are
recorded, not enforced), the chart in both modes (`scripts/test-chart.sh`, including rendering the real
`helm_values`), and `terraform test`, which plans `target=azure` with a mocked provider (subjects, roles
and scopes, no keys, SID of the SQL users) and is checked by mutation. **Not tested:** a real AKS cluster,
the token exchange and the SQL users (`CREATE USER ... WITH SID`). Expect a first run on Azure to need fixes.

## Guardrails (values.schema.json)

- `owner.team`, `image.repository`, and `image.tag` are required; `latest` is rejected.
- The OTel agent version is pinned to an exact semver — changing it is a production change.
- `env` cannot override `JAVA_TOOL_OPTIONS`, any `OTEL_*` variable, the `K8S_*_NAME` pod identity,
  the datasource credentials, the Event Hubs and checkpoint store wiring, `SPRING_CLOUD_AZURE_CREDENTIAL_*` or the
  Workload Identity variables (`AZURE_CLIENT_ID`...). Agent settings go in `observability.extraAgentOptions`.
- Credentials come only from Secrets or Workload Identity; `limits.memory` is required (the JVM sizes its heap from it).
- Workload Identity requires a GUID client ID and every connection value (see above).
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
- After an exception escaped `processEvent`, the SDK closed the partition and then kept claiming and losing it
  (`LOST_PARTITION_OWNERSHIP`), so its events piled up unprocessed until the pod restarted. Not checked on
  Azure; the contract above avoids the situation anywhere.

## CI

`.github/workflows/ci.yml` runs on every pull request and on pushes to `main`:

- **Helm chart:** `./scripts/test-chart.sh` (lint, manifest validation, agent injection and guardrail tests).
- **Terraform:** `fmt -check`, `init -lockfile=readonly`, `validate` and `terraform test` (`target=azure` with a mocked provider).
- **SLO rules:** generated rules up to date with `generate.py`, `promtool check rules` and the promtool unit tests.

CI does not start Floci-AZ or a cluster; use `./scripts/smoke-test.sh` locally for the end-to-end check.

## Scope of this PoC

- Only the local emulator is tested end to end. `target=azure` is validated with a mocked provider, not
  against a subscription; it also expects an existing AKS cluster (the cluster itself is not in Terraform).
- Observability settings (single replicas, `admin/admin`, 100% sampling) are for local use only.

## License

[MIT](LICENSE)
