# Golden Path · Java (Spring Boot) microservices on AKS

A paved path for Spring Boot services that use **Azure SQL** and **Azure Event Hubs**, with observability
**without code changes**. Azure is emulated by [Floci-AZ](https://floci.io/floci-az/) (`localhost:4577`) and AKS
by minikube. `orders-service` handles an HTTP request, queries SQL and publishes an event; `shipping-service`
consumes it. Tempo shows the whole flow as one trace. Every service gets a RED dashboard, four SLOs and
burn-rate alerts with no work from its team, and no secret at all on AKS (Workload Identity).

**Full reference, step by step:** [Español](docs/informe-poc.es.md) · [Français](docs/rapport-poc.fr.md).
The reference is also a training guide: a learning path (section 0), file-by-file explanations,
12 hands-on exercises (section 15) and self-assessment questions (section 16).

- [Architecture](#architecture)
- [Prerequisites](#prerequisites)
- [Quick start](#quick-start)
- [Explore the telemetry](#explore-the-telemetry)
- [Identity: local and AKS](#identity-local-and-aks)
- [Contract with development teams](#contract-with-development-teams)
- [Guardrails](#guardrails-valuesschemajson)
- [SLOs and alerts](#slos-and-alerts)
- [CI](#ci)
- [Troubleshooting](#troubleshooting)
- [Limitations](#limitations)

## Architecture

```mermaid
flowchart LR
  subgraph host["Your machine (Docker)"]
    floci["Floci-AZ :4577<br/>ARM + Blob"]
    sql[("SQL Server :1433")]
    eh[["Event Hubs (Artemis) :5672"]]
  end
  subgraph k8s["minikube (profile golden-path)"]
    app["orders-service<br/>+ OTel agent"]
    cons["shipping-service<br/>+ OTel agent"]
    col["OTel Collector"]
    prom["Prometheus"]
    tempo["Tempo"]
    loki["Loki"]
    graf["Grafana"]
    am["Alertmanager"]
  end
  tf["Terraform"] --> floci
  floci --> sql
  floci --> eh
  app -- JDBC --> sql
  app -- send --> eh
  eh -- "receive<br/>group shipping" --> cons
  cons -- checkpoints --> floci
  app --> col
  cons --> col
  col --> tempo
  col --> prom
  col --> loki
  tempo -- span metrics --> prom
  prom --> am
  graf --> prom
  graf --> tempo
  graf --> loki
```

| Path | Content | Owner |
|---|---|---|
| `infra/floci/` | local Azure emulator and its CA | platform |
| `infra/terraform/` | Event Hubs, Blob checkpoint store, Azure SQL, Workload Identity | platform |
| `charts/java-service/` | base chart and guardrails | platform |
| `platform/observability/` | LGTM stack, RED dashboard, SLO rules | platform |
| `charts/java-service/examples/*.yaml` | per-service values | service team |
| `examples/` | sample apps, no credentials and no telemetry code (except marking a failed event) | example |
| `scripts/` | smoke and chart tests, SLO drills | platform |
| `docs/runbooks/` | what to do when an alert fires | platform |

### How one request becomes one trace

1. `GET /order` reaches `orders-service`; the OTel agent (loaded through `JAVA_TOOL_OPTIONS`) opens a server span.
2. The SQL query and the Event Hubs send become child spans; the Azure SDK, bridged by the agent, stores the
   trace context in the event properties.
3. In `shipping-service` the `EventProcessorClient` reads that context, so `process orders` and
   `checkpoint orders` join the same trace.
4. Logs written inside a span carry its `trace_id`: Grafana jumps from the trace to its logs and back.

No line of tracing code exists in `orders-service`. `shipping-service` has one: it marks the `process` span as
failed when it catches an exception (see the [contract](#contract-with-development-teams)).

## Prerequisites

`docker` (with compose), `minikube`, `kubectl`, `helm` 3, `terraform` >= 1.6 and `curl`; `python3` for
`make test`. On Fedora:

```bash
sudo dnf install helm jq make
sudo dnf install dnf-plugins-core
sudo dnf config-manager addrepo --from-repofile=https://rpm.releases.hashicorp.com/fedora/hashicorp.repo
sudo dnf install terraform
```

Ports `4577`, `1433`, `5671` and `5672` must be free. The cluster is given 6 CPUs and 8 GB of RAM.
Tested with Terraform 1.17.3 and Helm 3.17.3.

## Quick start

```bash
make up      # everything below, in order (about 6 minutes the first time)
make down    # removes the cluster, the emulator, its containers and the Terraform state
```

| Step | Command | What it does |
|---|---|---|
| 1 | `make cluster` | minikube profile `golden-path` |
| 2-3 | `make azure` | Floci-AZ, trust its CA, then `terraform apply`: Event Hubs, Blob, SQL, identities (16 resources) |
| 4 | `make observability` | Prometheus + Alertmanager, Loki, Tempo, Grafana, OTel Collector |
| 5-6 | `make app` | builds the images in minikube, creates each service's Secrets, deploys with the chart |
| 7 | `make smoke` | 12 end-to-end checks |

`make up` can be re-run safely: it skips what already exists. Other targets: `make test` (static tests, what CI
runs), `make slo-drill` (`MODE=http` or `event`), `make help`.

Terraform requires TLS: to run it by hand, `./infra/floci/trust-ca.sh` then
`export SSL_CERT_FILE=$PWD/.floci/ca-bundle.pem` in that terminal.

**Floci-AZ keeps its resources in memory.** After restarting it or your machine: `make down && make up`.

## Explore the telemetry

Each `port-forward` keeps its terminal busy.

```bash
kubectl -n observability port-forward svc/grafana 3000:80          # http://localhost:3000  admin/admin
kubectl -n orders port-forward svc/orders-service-java-service 8080:80
for i in $(seq 20); do curl -s http://localhost:8080/order; echo; done
```

- **Dashboards → Golden Path → Java service · RED**: rate, errors and duration for HTTP and for the Event Hubs
  consumer. Hover a dot on a Duration panel and pick *Query with Tempo* to open that request's trace.
- Explore → Tempo: `{name="GET /order"} >> {resource.service.name="shipping-service"}` (the trace continued in
  the consumer)
- Explore → Loki: `{service_name=~"orders-service|shipping-service"}`
- Explore → Prometheus: `slo:sli_error:ratio_rate5m` (error ratio of every SLO)
- Alertmanager: `kubectl -n observability port-forward svc/prometheus-alertmanager 9093:9093`

The dashboard is code (`platform/observability/dashboards/*.json`), read-only in the UI: edit the JSON and run
`make observability`.

## Identity: local and AKS

| Mode | Where | Credentials |
|---|---|---|
| Secrets (chart default) | Floci-AZ | one Secret per component the service uses: `sql`, `eventhubs`, `checkpoints` |
| Workload Identity | AKS | a user-assigned managed identity per service, trusted for its ServiceAccount; **no Secret** |

| Service | Event Hubs (scope: the event hub) | Blob (scope: checkpoint container) | Azure SQL (its database) |
|---|---|---|---|
| `orders-service` | Azure Event Hubs Data Sender | none | `db_datareader`, `db_datawriter` |
| `shipping-service` | Azure Event Hubs Data Receiver | Storage Blob Data Contributor | none |

With `target=azure`, Terraform also turns every key off: no SAS on Event Hubs, no account key on the storage
account, Entra ID only on SQL (whoever runs Terraform is the SQL admin). Database users are created
`WITH SID` (computed from the client ID), so SQL needs no Microsoft Graph permission. No connection string or
password is output.

Deploying on an existing AKS cluster (`--enable-oidc-issuer --enable-workload-identity`; needs `az`, `jq` and
go-sqlcmd):

```bash
export ARM_SUBSCRIPTION_ID=<subscription>          # and az login
ISSUER=$(az aks show -g <rg> -n <cluster> --query oidcIssuerProfile.issuerUrl -o tsv)
terraform -chdir=infra/terraform workspace new azure
terraform -chdir=infra/terraform apply -var target=azure -var oidc_issuer_url="$ISSUER" \
  -var sql_deployer_ip="$(curl -s https://ifconfig.me)"   # to create the database users

terraform -chdir=infra/terraform output -json helm_values | jq '."orders-service"' > orders-azure.json
helm upgrade --install orders-service charts/java-service -n orders --create-namespace \
  -f charts/java-service/examples/orders-service-local.yaml -f orders-azure.json \
  --set environment=azure --set image.repository=<registry>/orders-service

terraform -chdir=infra/terraform workspace select default   # back to local
```

The chart then creates the ServiceAccount `<release>-java-service` with the identity's client ID and labels the
pod `azure.workload.identity/use: "true"`. The AKS webhook injects `AZURE_CLIENT_ID`, `AZURE_TENANT_ID` and a
token, which Spring Cloud Azure and the SQL driver (`authentication=ActiveDirectoryDefault`) pick up.

> **Not yet run on real Azure.** `target=azure` is only planned with a mocked provider (`terraform test`) and the
> chart is only rendered in Workload Identity mode. The token exchange and the SQL users are untested: expect a
> first run on Azure to need fixes.

## Contract with development teams

A team provides `image.repository`, `image.tag` and `owner.team`. In the application:

- `spring-boot-starter-actuator` (probes), `mssql-jdbc` for a database, `spring-cloud-azure-starter-eventhubs`
  for Event Hubs.
- **Let Spring Cloud Azure build the clients**: inject `EventHubProducerClient`; consumers declare an
  `EventHubsRecordMessageListener` and an `EventHubsErrorHandler` and start the `EventProcessorClient`. Never
  call `connectionString(...)`: the same jar then runs with Secrets locally and Workload Identity on AKS.
- No other OTel or Micrometer OTLP exporter.
- Consumers use a Blob checkpoint store and their **own lowercase consumer group**, never `$Default`.
- In the event listener, **catch every exception** (one that escapes makes the SDK close the partition), mark
  the span so the `events-availability` SLO counts the failure, and checkpoint in `finally`:

  ```java
  } catch (RuntimeException e) {
    Span.current().setStatus(StatusCode.ERROR, e.getMessage());   // io.opentelemetry:opentelemetry-api
    Span.current().recordException(e);
    log.error("event not processed", e);
  } finally {
    ctx.updateCheckpoint();
  }
  ```

## Guardrails (values.schema.json)

- `owner.team`, `image.*` and `resources.limits.memory` are required; `latest` is rejected.
- The agent version is an exact semver.
- `env` cannot override `JAVA_TOOL_OPTIONS`, `OTEL_*`, `K8S_*_NAME`, the datasource credentials, the Event Hubs
  and checkpoint store wiring, `SPRING_CLOUD_AZURE_CREDENTIAL_*` or the Workload Identity variables
  (`AZURE_CLIENT_ID`...).
- Workload Identity requires a GUID client ID, an Entra JDBC URL (`authentication=ActiveDirectoryDefault`), a
  namespace name without domain and, for consumers, a storage account name.
- Kill switch: `observability.enabled=false`.

## SLOs and alerts

Four SLOs over 30 days for every service, defined once in `platform/observability/slo/generate.py`:

| SLO | Objective | Bad event |
|---|---|---|
| `http-availability` | 99.5% | HTTP 5xx |
| `http-latency` | 99% | slower than 500 ms |
| `events-availability` | 99.5% | event whose `process` span failed |
| `events-latency` | 99% | processed in more than 512 ms |

Multi-window, multi-burn-rate alerts ([SRE Workbook](https://sre.google/workbook/alerting-on-slos/)):
`SLOErrorBudgetBurnFast` pages (2% of the budget in 1 hour, or 5% in 6 hours, with at least 100 events),
`SLOErrorBudgetBurnSlow` opens a ticket (10% in 1 or 3 days). Both link to the dashboard and to the
[runbook](docs/runbooks/slo-burn.md).

**Rehearse an incident.** `make slo-drill` makes `orders-service` fail half of 200 requests and waits until
Alertmanager pages (about 1 minute). `make slo-drill MODE=event` makes `shipping-service` fail half of the events
instead. The page clears 5 to 30 minutes later; the ticket stays for hours.

The Alertmanager receivers are empty on purpose: wire PagerDuty or Opsgenie into `page` and Jira, Teams or Slack
into `ticket` in `platform/observability/prometheus-values.yaml`. After changing an SLO, run the generator,
`make test`, then `make observability`.

## CI

`.github/workflows/ci.yml` runs on every pull request and on pushes to `main`:

- **Helm chart:** `./scripts/test-chart.sh` (lint, kubeconform in both modes, agent injection, Workload
  Identity, 19 guardrail rejections) and dashboard JSON.
- **SLO rules:** generated rules up to date, `promtool check rules` and the promtool unit tests.
- **Terraform:** `fmt -check`, `init -lockfile=readonly`, `validate` and `terraform test` (`target=azure` with a
  mocked provider).

CI does not start Floci-AZ or a cluster: `make smoke` is the end-to-end check.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `x509: certificate signed by unknown authority` in Terraform | `./infra/floci/trust-ca.sh` and `export SSL_CERT_FILE=$PWD/.floci/ca-bundle.pem` |
| `port is already allocated` for 4577, 1433 or 5672 | another process or an old `floci-az-*` container: `make down` |
| Terraform cannot find its resources | Floci-AZ restarted: `make down && make up` |
| `Login failed for user 'sqladmin'` | the SQL container was recreated: `terraform -chdir=infra/terraform apply -replace='terraform_data.floci_sql_bootstrap[0]'` |
| `CreateContainerConfigError` or `ImagePullBackOff` | `make app` |
| `shipping-service` logs no `order shipped` | its consumer group must be lowercase and listed in `FLOCI_AZ_SERVICES_EVENT_HUB_CONSUMER_GROUPS` |
| Collector logs `connection refused` just after install | Tempo is still starting; the collector retries |

```bash
kubectl -n orders logs deploy/orders-service-java-service -c app
kubectl -n shipping logs deploy/shipping-service-java-service -c app
kubectl -n observability logs deploy/otel-collector
docker logs floci-az
```

## Limitations

- Only the local emulator is tested end to end; `target=azure` and the Workload Identity webhook are not.
- Floci-AZ does not serve Event Hubs through ARM (Terraform uses the emulator API, hubs are declared in
  `compose.yaml`), records role assignments without enforcing them, and has case-sensitive consumer groups.
- Locally the app logs in to SQL as `sqladmin` (`db_owner`) with `trustServerCertificate=true`.
- Consumer group lag is not measured: a stopped consumer burns no budget and fires no alert.
- Consumer SLIs come from traces: exact at 100% sampling, an undercount below it.
- The schema does not reject unknown keys: a typo in a value is silently ignored.
- Ports 4577, 1433 and 5672 listen on all host interfaces. Do not use this on an untrusted network.
- Observability settings (single replicas, `admin/admin`, 100% sampling) are for local use only.

The complete list is in the reference documents (section 18).

## License

[MIT](LICENSE)
