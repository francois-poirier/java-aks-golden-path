# Informe de la PoC · Golden Path para microservicios Java (Spring Boot) en AKS

> Documento de referencia de todo lo realizado: arquitectura, configuración, parametrización,
> pruebas, problemas encontrados y limitaciones. Versión francesa: [rapport-poc.fr.md](rapport-poc.fr.md).
> Fecha: 7 de diciembre de 2026.

## Índice

1. [Objetivo y resultado](#1-objetivo-y-resultado)
2. [Arquitectura](#2-arquitectura)
3. [Herramientas y versiones](#3-herramientas-y-versiones)
4. [Fases del trabajo](#4-fases-del-trabajo)
5. [Configuración y parametrización](#5-configuración-y-parametrización)
6. [Pruebas](#6-pruebas)
7. [Problemas encontrados y soluciones](#7-problemas-encontrados-y-soluciones)
8. [Limitaciones y lo que no se ha probado](#8-limitaciones-y-lo-que-no-se-ha-probado)
9. [Guía de uso rápida](#9-guía-de-uso-rápida)
10. [Próximos pasos](#10-próximos-pasos)

---

## 1. Objetivo y resultado

**Objetivo.** Demostrar un *golden path* (camino pavimentado) para que un equipo despliegue un
microservicio Spring Boot que usa **Azure SQL** y **Event Hubs** en **AKS**, con observabilidad,
SLOs, alertas y seguridad incluidos **sin trabajo del equipo**. Todo se ejecuta en local:

- **Azure** se emula con [Floci-AZ](https://floci.io/floci-az/) 0.18.0.
- **Kubernetes** se emula con minikube (perfil `golden-path`).

**Resultado.** Un equipo escribe un fichero de valores de 5 líneas (imagen, etiqueta, equipo) y obtiene:

| Capacidad | Cómo |
|---|---|
| Despliegue seguro por defecto | Chart Helm común `java-service` con guardarraíles en `values.schema.json` |
| Trazas, métricas y logs sin código | Agente OpenTelemetry Java inyectado por el chart (initContainer + `JAVA_TOOL_OPTIONS`) |
| Una traza de punta a punta | HTTP → SQL → Event Hubs → consumidor, visible como **una sola traza** en Tempo |
| Dashboard | Dashboard RED (Rate, Errors, Duration) por servicio, como código |
| SLOs y alertas | 4 SLOs por servicio y alertas multi-ventana y multi-burn-rate (SRE Workbook) con runbook |
| Simulacro de incidente | `make slo-drill` provoca un incidente real y comprueba que llega la alerta |
| Sin secretos en AKS | Workload Identity: una identidad gestionada por servicio, con roles mínimos |
| Reproducible | `make up` / `make down` / `make test` y CI en GitHub Actions |

---

## 2. Arquitectura

```mermaid
flowchart LR
  subgraph host["Equipo local (Docker)"]
    floci["Floci-AZ :4577<br/>ARM + Blob + Entra (emulado)"]
    sql["SQL Server<br/>(contenedor gestionado por Floci)"]
    eh["Event Hubs<br/>(broker Artemis :5672)"]
  end
  subgraph mk["minikube (perfil golden-path)"]
    subgraph orders["namespace orders"]
      app["orders-service<br/>Spring Boot + agente OTel"]
    end
    subgraph shipping["namespace shipping"]
      cons["shipping-service<br/>Spring Boot + agente OTel"]
    end
    subgraph obs["namespace observability"]
      col["OpenTelemetry Collector"]
      tempo["Tempo"]
      prom["Prometheus"]
      loki["Loki"]
      graf["Grafana"]
      am["Alertmanager<br/>page / ticket"]
    end
  end
  tf["Terraform"] -- aprovisiona --> floci
  app -- JDBC --> sql
  app -- AMQP send --> eh
  eh -- "AMQP receive<br/>consumer group shipping" --> cons
  cons -- checkpoints (Blob) --> floci
  app & cons -- "OTLP :4318" --> col
  col -- trazas --> tempo
  col -- métricas --> prom
  col -- logs --> loki
  tempo -- "span metrics (remote write)" --> prom
  graf --> tempo & prom & loki
  prom -- alertas de burn rate --> am
```

**Flujo de una petición.** `GET /order` en `orders-service` hace una consulta SQL, publica un evento en
el event hub `orders` y responde. `shipping-service` lo consume con un `EventProcessorClient` (consumer
group `shipping`, checkpoints en Blob). El agente OTel propaga el contexto en el evento, así que Tempo
muestra una sola traza: `GET /order` → `SELECT` → `send orders` → `process orders` → `checkpoint orders`.

**Quién es responsable de qué.**

| Componente | Ruta | Responsable |
|---|---|---|
| Emulador de Azure | `infra/floci/` | plataforma |
| Infraestructura de datos y Workload Identity (Terraform) | `infra/terraform/` | plataforma |
| Chart base | `charts/java-service/` | plataforma |
| Stack de observabilidad y dashboards | `platform/observability/` | plataforma |
| SLOs, alertas y runbook | `platform/observability/slo/`, `docs/runbooks/` | plataforma |
| Valores de cada servicio | `charts/java-service/examples/*.yaml` | equipo del servicio |
| Apps de ejemplo | `examples/orders-service/`, `examples/shipping-service/` | ejemplo |

---

## 3. Herramientas y versiones

Todas las versiones están fijadas: el stack debe ser reproducible.

| Pieza | Versión |
|---|---|
| Floci-AZ | `floci/floci-az:0.18.0` |
| Terraform / provider azurerm | 1.17.3 (CI) / `~> 4.0` (lockfile 4.81.0), random `~> 3.6` |
| Helm | 3.17.3 |
| Spring Boot / Spring Cloud Azure | 3.4.1 / 5.19.0 (Java 21) |
| Agente OpenTelemetry Java | 2.11.0 (imagen `autoinstrumentation-java`) |
| Prometheus | chart `prometheus-community/prometheus` 31.0.2 (Prometheus v3.16.0, con Alertmanager) |
| Loki | chart `grafana/loki` 7.7.0 (Loki 3.6.20) |
| Tempo | chart `grafana-community/tempo` 3.2.1 (Tempo 3.1.1) |
| Grafana | chart `grafana-community/grafana` 14.7.1 (Grafana 13.3.2) |
| OpenTelemetry Collector | chart `open-telemetry/opentelemetry-collector` 0.184.3 (Collector 0.166.0, imagen contrib) |
| Pruebas | kubeconform v0.6.7, promtool (prom/prometheus v3.16.0), shellcheck, Playwright 1.65.3 |

---

## 4. Fases del trabajo

| # | Commit | Fase | Contenido |
|---|---|---|---|
| 0 | `49f1be4` … `c6107e2` | Base | Chart, Terraform contra Floci-AZ, app de ejemplo, CI, README |
| 1 | `1f114da` | Correcciones | Guardarraíl de `env` reforzado, charts de observabilidad fijados, `trust-ca.sh` portable |
| 2 | `6ebb3ff` | `make up` / `make down` | Toda la PoC con un comando, pasos idempotentes |
| 3 | `55a0815` | Consumidor de Event Hubs | `shipping-service`, checkpoints en Blob, traza única de punta a punta |
| 4 | `cbe710d` | Dashboard RED | Rate, Errors, Duration para HTTP y consumidor, con exemplars hacia Tempo |
| 5 | `05d9ac5` | SLOs y alertas | 4 SLOs, alertas multi-burn-rate, Alertmanager, runbook, simulacros |
| 6 | (este commit) | Workload Identity | Identidad por servicio, sin claves en Azure, apps sin cadenas de conexión en el código |

Regla aplicada en todas las fases: **ningún cambio se propone para commit sin haberlo probado de
verdad** (de punta a punta cuando afecta al tiempo de ejecución).

---

## 5. Configuración y parametrización

### 5.1 Makefile

| Variable | Valor por defecto | Uso |
|---|---|---|
| `PROFILE` | `golden-path` | Perfil de minikube |
| `CPUS` / `MEMORY` | `6` / `8g` | Recursos de minikube |
| `SERVICES` | `orders-service:orders:sql,eventhubs` y `shipping-service:shipping:eventhubs,checkpoints` | `<release>:<namespace>:<secrets>`; el productor primero |
| `CA_BUNDLE` | `.floci/ca-bundle.pem` | CA de Floci-AZ que necesita Terraform (`SSL_CERT_FILE`) |

| Objetivo | Qué hace |
|---|---|
| `make up` | `tools` → `cluster` → `azure` → `observability` → `app` → `smoke` |
| `make tools` | Comprueba que existen docker, minikube, kubectl, helm, terraform, curl |
| `make cluster` | Arranca minikube (no lo reinicia si ya está en marcha) |
| `make azure` | Floci-AZ + CA + `terraform apply` |
| `make observability` | `platform/observability/install.sh` |
| `make app` | Construye las imágenes dentro de minikube, crea los Secrets y despliega con Helm |
| `make smoke` | `scripts/smoke-test.sh` (12 comprobaciones de punta a punta) |
| `make test` | Pruebas estáticas, las mismas que el CI: chart, `terraform test`, reglas SLO |
| `make slo-drill [MODE=http\|event]` | Simulacro de incidente que debe disparar una página |
| `make down` | Borra el clúster, el emulador y el state de Terraform |

### 5.2 Floci-AZ (`infra/floci/compose.yaml`)

| Variable | Valor | Motivo |
|---|---|---|
| `FLOCI_AZ_TLS_ENABLED` | `true` | El provider azurerm exige TLS |
| `FLOCI_AZ_SERVICES_EVENT_HUB_ENTITIES` | `orders:4` | Event hub `orders` con 4 particiones (no existe por ARM en el emulador) |
| `FLOCI_AZ_SERVICES_EVENT_HUB_CONSUMER_GROUPS` | `shipping` | Consumer group del consumidor, **en minúsculas** (ver §7) |
| `FLOCI_AZ_SERVICES_SQL_PROVIDER` | `managed` | SQL Server real en un contenedor |
| `FLOCI_AZ_DOCKER_ENDPOINT_MODE` / `..._SQL_DEFAULT_PORT` | `published` / `1433` | Puerto TDS accesible desde minikube (`host.minikube.internal:1433`) |

El directorio `infra/floci/data` persiste la CA entre reinicios.

### 5.3 Terraform (`infra/terraform/`)

**Ficheros.** `infra-floci.tf` (datos: Event Hubs, Blob, SQL), `workload-identity.tf` (identidades),
`tests/workload_identity.tftest.hcl` (pruebas), `create-k8s-secrets.sh` (outputs → Secrets).

**Variables.**

| Variable | Defecto | Descripción |
|---|---|---|
| `target` | `floci` | `floci` (emulador) o `azure` (suscripción real) |
| `subscription_id` | `null` | Solo Azure; si es null, `ARM_SUBSCRIPTION_ID` |
| `floci_metadata_host` | `localhost:4577` | Endpoint ARM de Floci-AZ |
| `data_plane_host` | `host.minikube.internal` | Host con el que los pods llegan al emulador |
| `floci_eventhub_namespace` | `emulatorNs1` | Namespace de Event Hubs del emulador |
| `eventhub_amqp_port` / `sql_port` | `5672` / `1433` | Puertos del emulador |
| `service_name` / `team` | `orders-service` / `platform` | Nombres y etiquetas de los recursos |
| `location` | `westeurope` | Región |
| `eventhub_name` / `eventhub_partitions` | `orders` / `4` | Event hub |
| `consumer_group` | `shipping` | Consumer group del consumidor |
| `oidc_issuer_url` | `https://kubernetes.default.svc.cluster.local` | Issuer OIDC del clúster (AKS: `oidcIssuerProfile.issuerUrl`) |
| `workloads` | `orders-service` (SQL, send) y `shipping-service` (listen, checkpoints) | Servicios con identidad y lo que puede usar cada uno |
| `sql_deployer_ip` | `null` | Solo Azure: IP permitida en el firewall de SQL para crear los usuarios |

**Diferencias por target.**

| Recurso / ajuste | `floci` | `azure` |
|---|---|---|
| Provider | `environment = "stack"`, credenciales de desarrollo de Floci | `public`, `az login` u OIDC del pipeline (`ARM_*`) |
| Namespace / event hub / consumer group | API del emulador + `compose.yaml` | Recursos ARM (Standard, TLS 1.2) |
| Claves SAS de Event Hubs | no aplica (el emulador no las comprueba) | **desactivadas** (`local_authentication_enabled = false`) |
| Clave de la cuenta de almacenamiento | activada (el Blob del emulador solo habla Shared Key) | **desactivada**, OAuth por defecto |
| Azure SQL | login `sqladmin` con contraseña aleatoria + bootstrap con `sqlcmd` | **solo Entra ID**; admin = quien ejecuta Terraform; sin contraseña |
| Identidades, credenciales federadas, roles | se registran en Floci (no se aplican) | reales |
| Usuarios de SQL por identidad | no (el SQL Server del emulador no tiene Entra ID) | `CREATE USER ... WITH SID` con go-sqlcmd |
| Outputs de cadenas de conexión y contraseña | sí (para los Secrets) | `null` |

**Workload Identity: roles mínimos.**

| Servicio | Event Hubs (scope: el event hub) | Blob (scope: el contenedor de checkpoints) | SQL (su base de datos) |
|---|---|---|---|
| `orders-service` | Azure Event Hubs Data Sender | — | `db_datareader`, `db_datawriter` |
| `shipping-service` | Azure Event Hubs Data Receiver | Storage Blob Data Contributor | — |

Credencial federada por servicio: `issuer = var.oidc_issuer_url`, `audience = api://AzureADTokenExchange`,
`subject = system:serviceaccount:<namespace>:<release>-java-service` (el nombre de la ServiceAccount del chart).

El SID del usuario de SQL se calcula a partir del client ID (bytes del GUID, los tres primeros grupos en
little-endian), así que el servidor SQL no necesita permisos de Microsoft Graph.

**Outputs.**

| Output | Contenido |
|---|---|
| `eventhub_connection_string`, `checkpoint_store_connection_string`, `sql_password` | Solo Floci (sensibles); `null` en Azure |
| `checkpoint_store_account_name`, `checkpoint_store_endpoint`, `checkpoint_store_container` | Checkpoint store |
| `sql_jdbc_url`, `sql_username` | JDBC con usuario y contraseña (Floci) |
| `workload_identity_client_ids` | Client ID de cada identidad |
| `helm_values` | Valores del chart en modo Workload Identity, por servicio (sin secretos) |

**`create-k8s-secrets.sh <release> [namespace] [componentes]`.** Crea solo los Secrets que usa cada servicio:

| Componente | Secret | Claves |
|---|---|---|
| `sql` | `<release>-sql` | `url`, `username`, `password` |
| `eventhubs` | `<release>-eventhubs` | `connection-string` |
| `checkpoints` | `<release>-checkpoints` | `connection-string`, `account-name`, `endpoint` |

Lee todos los outputs antes de crear el Secret y **aborta si alguno está vacío o falla** (ver §7).

### 5.4 Chart `java-service` (versión 0.2.0)

**Lo único que escribe un equipo** (`charts/java-service/examples/orders-service-local.yaml`):

```yaml
owner:
  team: orders
image:
  repository: localhost/orders-service
  tag: "0.3.0"
environment: local
```

**Valores principales.**

| Valor | Defecto | Descripción |
|---|---|---|
| `owner.team`, `image.repository`, `image.tag` | — | **Obligatorios**; `latest` prohibido |
| `replicaCount`, `containerPort`, `service.port` | `1`, `8080`, `80` | |
| `resources` | requests 250m/512Mi, **limits.memory 1Gi obligatorio** | La JVM calcula el heap a partir del límite |
| `jvm.maxRamPercentage` / `jvm.extraOptions` | `75` / `""` | Heap y opciones JVM del equipo |
| `probes.*` | `/actuator/health/{liveness,readiness}` | startup 30×5 s |
| `env` | `{}` | Variables del equipo (las de plataforma están prohibidas) |
| `azure.workloadIdentity.enabled` / `clientId` | `false` / `""` | Modo Workload Identity (AKS) |
| `azure.sql.enabled` / `existingSecret` / `url` | `true` / `<release>-sql` / `""` | `url` solo en Workload Identity |
| `azure.eventHubs.enabled` / `existingSecret` / `namespace` | `true` / `<release>-eventhubs` / `""` | `namespace` solo en Workload Identity |
| `azure.eventHubs.eventHubName` / `consumerGroup` | `orders` / `$Default` | |
| `azure.eventHubs.checkpointStore.*` | `enabled: false`, `containerName: eventhub-checkpoints`, `accountName: ""` | Solo consumidores |
| `observability.enabled` | `true` | Interruptor: `false` arranca sin agente |
| `observability.agent.tag` | `2.11.0` | Versión fijada (semver exacto) |
| `observability.exporter.endpoint` / `protocol` | `http://otel-collector.observability.svc.cluster.local:4318` / `http/protobuf` | |
| `observability.traces.sampler` / `samplerArg` | `parentbased_traceidratio` / `"1.0"` | 100 % en local |
| `observability.metrics.exportIntervalMillis` | `30000` | |
| `observability.logs.enabled` | `true` | Logback/Log4j con `trace_id`/`span_id` hacia Loki |

**Dos modos de autenticación.**

| | Secrets (local, por defecto) | Workload Identity (AKS) |
|---|---|---|
| SQL | `SPRING_DATASOURCE_URL/USERNAME/PASSWORD` desde el Secret | `SPRING_DATASOURCE_URL` con `authentication=ActiveDirectoryDefault` |
| Event Hubs | `SPRING_CLOUD_AZURE_EVENTHUBS_CONNECTIONSTRING` | `SPRING_CLOUD_AZURE_EVENTHUBS_NAMESPACE` |
| Checkpoints | cadena de conexión + `ACCOUNTNAME` + `ENDPOINT` desde el Secret | `ACCOUNTNAME` |
| Kubernetes | — | ServiceAccount `<release>-java-service` con `azure.workload.identity/client-id` y el label del pod `azure.workload.identity/use: "true"` |

En los dos modos el pod tiene `automountServiceAccountToken: false`: no necesita el token de la API de
Kubernetes. Workload Identity monta su propio token, solo válido para Entra ID.

**Seguridad del pod.** `runAsNonRoot` (UID 10001), `seccompProfile: RuntimeDefault`,
`readOnlyRootFilesystem`, `allowPrivilegeEscalation: false`, `capabilities: drop ALL`, `/tmp` como `emptyDir`.

**Guardarraíles (`values.schema.json`).** Se rechaza en `helm install`:

- falta de `owner.team`, etiqueta `latest`, versión flotante del agente, falta de `limits.memory`;
- nombre de contenedor de checkpoints inválido;
- en `env`: `JAVA_TOOL_OPTIONS`, `K8S_*_NAME`, cualquier `OTEL_*`, las credenciales del datasource,
  todo el cableado de Event Hubs y checkpoints, `SPRING_CLOUD_AZURE_CREDENTIAL_*`, `AZURE_CLIENT_ID`,
  `AZURE_TENANT_ID`, `AZURE_FEDERATED_TOKEN_FILE`, `AZURE_AUTHORITY_HOST`;
- en Workload Identity: client ID que no sea un GUID, JDBC sin `authentication=ActiveDirectoryDefault`,
  namespace ausente o con dominio (FQDN), cuenta de almacenamiento ausente.

### 5.5 Apps de ejemplo y contrato con los equipos

- **Sin código de autenticación.** Spring Cloud Azure construye los clientes: `orders-service` inyecta
  `EventHubProducerClient`; `shipping-service` declara un `EventHubsRecordMessageListener` y un
  `EventHubsErrorHandler` y arranca el `EventProcessorClient` con un `SmartLifecycle`. El mismo jar
  funciona con Secrets en local y con Workload Identity en AKS.
- **Sin código de telemetría**, salvo una línea en el consumidor: si el procesamiento de un evento falla,
  se **captura la excepción** (si escapa, el SDK cierra la partición) y se marca el span:
  `Span.current().setStatus(StatusCode.ERROR, ...)` y `recordException(e)`. Así el SLO
  `events-availability` cuenta el fallo. El checkpoint se hace en `finally`.
- **Inyección de fallos para los simulacros:** `GET /order?fail=http` responde 500;
  `GET /order?fail=event` envía un evento que el consumidor no consigue procesar.
- Imágenes de ejemplo: `0.3.0`.

Requisitos del contrato: `spring-boot-starter-actuator`, `mssql-jdbc` y `spring-cloud-azure-starter-eventhubs`;
no añadir otro exportador OTLP; los consumidores usan su **propio consumer group** (nunca `$Default`)
y un checkpoint store en Blob.

### 5.6 Observabilidad (`platform/observability/`)

| Componente | Configuración relevante |
|---|---|
| OpenTelemetry Collector | Punto de entrada único OTLP (4317 gRPC / 4318 HTTP). Procesadores `memory_limiter` (80 %/20 %), `k8s_attributes`, `batch`. Trazas → Tempo (OTLP gRPC); métricas → Prometheus (`/api/v1/otlp`); logs → Loki (`/otlp`) |
| Prometheus | `web.enable-otlp-receiver`, `web.enable-remote-write-receiver`, `enable-feature=exemplar-storage,created-timestamp-zero-ingestion`; retención 7 d; promueve `service.namespace`, `service.version`, `deployment.environment.name`, `k8s.namespace.name`, `k8s.deployment.name` como labels |
| Alertmanager | Rutas por `severity`: `page` y `ticket` (por defecto). `group_by [alertname, service, slo]`, `group_wait 10s`, `group_interval 1m`, `repeat_interval 4h`. Receptores vacíos a propósito |
| Tempo | Monolítico, retención 72 h, metrics-generator con `span-metrics` y `service-graphs`, remote write a Prometheus con `send_exemplars: true` |
| Loki | SingleBinary, filesystem, esquema v13 (tsdb), `allow_structured_metadata` (necesario para OTLP) |
| Grafana | Datasources Prometheus (exemplars `trace_id` y `traceID` → Tempo), Loki (campo derivado `trace_id` → Tempo), Tempo (trazas → logs y métricas, mapa de servicios), Alertmanager. Dashboards como código, solo lectura en la UI |

**Dashboard RED** (`dashboards/java-service-red.json`, variable `service`): filas *HTTP server* y
*Event Hubs consumer*, cada una con Rate, Errors y Duration; los puntos (exemplars) del panel Duration
abren la traza en Tempo.

### 5.7 SLOs y alertas (`platform/observability/slo/`)

Todo se genera con `generate.py` a partir de una sola tabla; los ficheros `rules.yaml` y
`prometheus-slo-values.yaml` son generados (62 reglas). Ventana de cumplimiento: 30 días.

| SLO | Objetivo | Evento malo | Fuente |
|---|---|---|---|
| `http-availability` | 99,5 % | respuesta 5xx (sin `/actuator`) | métricas del agente |
| `http-latency` | 99 % | más de 500 ms (bucket `le="0.5"`) | métricas del agente |
| `events-availability` | 99,5 % | span `process` en error | span metrics de Tempo |
| `events-latency` | 99 % | más de 512 ms (bucket `le="0.512"`) | span metrics de Tempo |

| Alerta | Severidad | Condición (las dos ventanas) | Presupuesto consumido |
|---|---|---|---|
| `SLOErrorBudgetBurnFast` | `page` | burn > 14,4 en 1h y 5m, o > 6 en 6h y 30m; y ≥ 100 eventos en la ventana larga | 2 % en 1 h / 5 % en 6 h |
| `SLOErrorBudgetBurnSlow` | `ticket` | burn > 3 en 1d y 2h, o > 1 en 3d y 6h | 10 % en 1 día / 10 % en 3 días |

Las alertas llevan `summary`, `description`, `runbook_url` (`docs/runbooks/slo-burn.md`) y el enlace al
dashboard con el servicio seleccionado. Una página se apaga entre 5 y 30 minutos después del problema;
un ticket entre 2 y 6 horas después. Un ticket no tiene umbral de volumen: un solo fallo en un servicio con
muy poco tráfico abre un ticket (decisión consciente).

**Simulacro** (`scripts/slo-drill.sh`): 100 peticiones fallidas + 100 correctas desde un pod `curl`, y
espera hasta 6 minutos a que Alertmanager reciba `SLOErrorBudgetBurnFast` en la ruta `page`. No se
ejecuta si esa página ya está activa (no probaría nada).

---

## 6. Pruebas

### 6.1 Pruebas estáticas (`make test`, también en CI)

| Suite | Contenido | Resultado |
|---|---|---|
| `scripts/test-chart.sh` | `helm lint --strict`, validación kubeconform en los dos modos y para productor y consumidor, inyección del agente e interruptor, cableado productor/consumidor, Workload Identity (ServiceAccount, label, ningún `secretKeyRef`), 19 rechazos del schema, aceptación de variables del equipo | **32/32** |
| `terraform test` | Plan de `target=azure` con provider simulado (`override_during = plan`): subjects federados, roles y scopes exactos, ninguna clave ni contraseña, `helm_values` completo, SID de SQL; y `target=floci` | **5/5** |
| Mutaciones de Terraform | 17 cambios deliberados en el código (subject, audience, roles, scopes, SID, claves, outputs...) | **17/17 detectadas** |
| `generate.py --check` | Las reglas generadas están al día | OK |
| `promtool test rules` | 8 escenarios: sano, caída brusca, consumo moderado, fuga lenta, dos días y fuga, poco tráfico, latencia, consumidor | **SUCCESS** |
| Mutaciones de las reglas SLO | 11 cambios (4 burn rates, umbral de volumen, 2 objetivos, bucket `le`, `or`→`and`, `STATUS_CODE`, filtro de actuator) | **11/11 detectadas** |
| shellcheck | Todos los scripts | sin avisos nuevos |
| CI (`.github/workflows/ci.yml`) | Jobs Helm chart, Terraform (`fmt`, `validate`, `test`), SLO rules, JSON de dashboards | — |

### 6.2 Prueba de punta a punta (`scripts/smoke-test.sh`, 12 comprobaciones)

1. App: consulta SQL y envío a Event Hubs.
2. Tempo: traza de esta ejecución.
3. Prometheus: métricas HTTP.
4. Loki: log de la aplicación de esta ejecución.
5. Loki: `shipping-service` consumió el evento.
6. Tempo: **una sola traza** `orders-service → Event Hubs → shipping-service`.
7. Prometheus: alertas de burn rate cargadas.
8. Prometheus: SLI `http-availability` calculado para `orders-service`.
9. Prometheus: SLI `events-availability` calculado para `shipping-service`.
10. Prometheus: Alertmanager conectado.
11. Grafana: dashboard RED aprovisionado.
12. Grafana: el dashboard lista `orders-service`.

### 6.3 Ciclo completo final (entorno recreado desde cero)

Ejecutado con todo el código final (`make down` previo, imágenes `0.3.0`, chart 0.2.0):

| Paso | Resultado |
|---|---|
| `make up` desde cero | **OK en 358 s**: `terraform apply` de 16 recursos y smoke test **12/12** |
| `make slo-drill` (HTTP) | **PASS**: página de `orders-service` / `http-availability` en ~55 s, ruta `page` |
| `make slo-drill MODE=event` | **PASS**: página de `shipping-service` / `events-availability` en ~60 s, ruta `page` |
| Smoke test después de los incidentes | **12/12** |
| Consumidor | 202 eventos procesados, **100/100 fallidos contabilizados**, 0 avisos además de esos 100 errores esperados, 0 pérdidas de partición, **4/4 particiones** con consumidor |
| Secrets en el clúster | Solo los necesarios: `orders-service-sql`, `orders-service-eventhubs`, `shipping-service-eventhubs`, `shipping-service-checkpoints` (el consumidor no tiene credenciales de SQL) |
| `make test` | chart **32/32**, `terraform test` **5/5**, reglas SLO al día, promtool **SUCCESS** |
| `make down` | Sin restos (ni contenedores ni perfil de minikube) |

### 6.4 Otras verificaciones realizadas

- **Simulacro con la página ya activa** (ciclo de la fase de SLOs): **SKIP**, se niega a ejecutarse, como se espera.
- **Navegador** (Playwright 1.65.3 contra Grafana 13): el dashboard RED se muestra con datos, y en
  *Alerting → Active notifications* (Alertmanager `Alertmanager`) aparecen las alertas de los dos servicios
  enrutadas a `page` y `ticket`.
- **Patrón del consumidor**: 100 de 100 eventos fallidos contabilizados, las 4 particiones con
  consumidor, 0 excepciones escapadas al SDK y 0 pérdidas de propiedad de partición. En Tempo, el span
  `process orders` lleva el estado ERROR con el mensaje de la aplicación y la excepción registrada.
- **Primer pico de errores**: con `created-timestamp-zero-ingestion`, `increase()` cuenta la primera
  ráfaga de una serie nueva (≈51 de 50 por la extrapolación; antes, 0).
- **Terraform contra Floci**: `apply` real de 16 recursos, incluidas 2 identidades, 2 credenciales
  federadas y 3 asignaciones de rol resueltas por nombre; el `helm_values` real renderiza en el chart sin
  ningún `secretKeyRef`.
- **`create-k8s-secrets.sh`**: sin state y con un output inexistente, aborta y no crea el Secret
  (la versión anterior lo creaba vacío).

---

## 7. Problemas encontrados y soluciones

| Problema | Causa | Solución |
|---|---|---|
| Un test del schema fallaba con `--set` y el número 5 | Helm lo convierte en entero | `--set-string` |
| Charts `grafana/grafana` y `grafana/tempo` obsoletos | Movidos a `grafana-community` | Nuevo repositorio; componentes del Collector renombrados (`otlp_grpc`, `otlp_http`, `k8s_attributes`) |
| El smoke test fallaba tras `make up` repetido | `minikube start` reiniciaba todos los pods | No arrancar si `minikube status` es correcto; `kubectl wait` de pods Ready |
| El consumidor no recibía nada en `$Default` | Floci distingue mayúsculas y el SDK pasa el grupo a minúsculas | Consumer group propio en minúsculas (`shipping`) |
| azurerm llamaba a `*.core.windows.net` | Lectura del plano de datos del almacenamiento | `data_plane_available = !local.is_emulator` |
| Patrón regex no admitido | El regex de Go no admite lookahead | Patrón simplificado |
| Grafana 13 no cargaba plugins en las pruebas de navegador | Playwright 1.49 demasiado antiguo (falsa alarma) | Playwright 1.65.3 |
| Tests de SLO que no detectaban mutaciones | Un escenario activaba varias parejas de ventanas | Un escenario aislado por pareja |
| Particiones atascadas tras un fallo en el consumidor | Una excepción que escapa de `processEvent` cierra la partición; en Floci entraba en bucle de `LOST_PARTITION_OWNERSHIP` | Capturar la excepción, marcar el span en error y hacer checkpoint en `finally` |
| El primer simulacro HTTP no paginaba | `rate()` ignora el primer incremento de una serie OTLP nueva | `created-timestamp-zero-ingestion` en Prometheus |
| El runbook decía que una página se apaga en 5 min | Con la pareja 6h/30m puede tardar 30 min | Texto corregido |
| Test intermitente en `test-chart.sh` | Carrera entre `pipefail` y `grep -q` (SC2337) | Entrada sin tubería |
| El consumidor autoconfigurado no consumía | Con `account-name`, Spring Cloud Azure usa `<cuenta>.blob.core.windows.net` | Endpoint del emulador en el Secret (`endpoint`) |
| Secrets creados vacíos | `terraform output` sin state termina con éxito y no imprime nada | Leer los outputs antes y rechazar valores vacíos |
| SID de SQL con prefijo `0X` | `upper()` aplicado también al prefijo | `0x` + hexadecimal en mayúsculas |
| `terraform test` ejecutaba `sqlcmd` | Con mocks, `apply` ejecuta los provisioners | Pruebas en `plan` con `override_during = plan` e IDs simulados con formato ARM |

---

## 8. Limitaciones y lo que no se ha probado

- **Azure real no se ha probado.** `target=azure` se valida con un provider simulado. No se han probado ni
  el intercambio de tokens de Workload Identity ni los usuarios de SQL (`CREATE USER ... WITH SID`). En una
  primera ejecución en Azure cabe esperar algunas correcciones.
- **No se ha probado la mutación del pod por el webhook de Workload Identity en local.** Instalar el webhook
  (admisión a nivel de clúster) en minikube requiere una autorización explícita.
- **El clúster AKS no está en Terraform.** Se espera un AKS existente con
  `--enable-oidc-issuer --enable-workload-identity`.
- **Limitaciones de Floci-AZ:**
  - Event Hubs no se expone por ARM.
  - Los consumer groups distinguen mayúsculas.
  - Blob se sirve por path en el puerto 4577.
  - Los roles se guardan, pero no se aplican.
  - No hay intercambio de tokens federados.
- **Ajustes solo para local:** una réplica por componente, `admin/admin` en Grafana, 100 % de muestreo,
  Alertmanager sin persistencia y receptores sin conectar.
- **SLOs calibrados con tráfico de laboratorio**: los objetivos son razonables, pero hay que ajustarlos con
  datos reales.

---

## 9. Guía de uso rápida

```bash
make up                    # todo desde cero (~6 min) y smoke test
make smoke                 # solo la prueba de punta a punta
make slo-drill             # incidente HTTP → página en ~1 min
make slo-drill MODE=event  # incidente en el consumidor
make test                  # pruebas estáticas (lo mismo que el CI)
make down                  # borrarlo todo

kubectl -n observability port-forward svc/grafana 3000:80                   # Grafana (admin/admin)
kubectl -n observability port-forward svc/prometheus-alertmanager 9093:9093 # Alertmanager

# Cambiar un SLO: editar la tabla y regenerar
python3 platform/observability/slo/generate.py && make test && make observability

# Azure real (no probado): ver README, sección "Workload Identity (AKS)"
terraform -chdir=infra/terraform apply -var target=azure -var oidc_issuer_url="$ISSUER"
terraform -chdir=infra/terraform output -json helm_values | jq '."orders-service"' > orders-azure.json
```

---

## 10. Próximos pasos

1. **Prueba en una suscripción de Azure con AKS**, el siguiente paso de más valor: valida Workload
   Identity, los usuarios de SQL y el provider real.
2. Conectar los receptores de Alertmanager (PagerDuty u Opsgenie para `page`; Jira, Teams o Slack para `ticket`).
3. Ajustar los objetivos de los SLOs con tráfico real.
4. Opcional: scaffolding para crear un servicio nuevo y CI de imágenes.
