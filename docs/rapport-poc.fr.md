# Rapport de la PoC · Golden Path pour microservices Java (Spring Boot) sur AKS

> Document de référence de tout ce qui a été réalisé : architecture, configuration, paramétrage,
> tests, problèmes rencontrés et limites. Version espagnole : [informe-poc.es.md](informe-poc.es.md).
> Date : 7 décembre 2026.

## Sommaire

1. [Objectif et résultat](#1-objectif-et-résultat)
2. [Architecture](#2-architecture)
3. [Outils et versions](#3-outils-et-versions)
4. [Étapes du travail](#4-étapes-du-travail)
5. [Configuration et paramétrage](#5-configuration-et-paramétrage)
6. [Tests](#6-tests)
7. [Problèmes rencontrés et solutions](#7-problèmes-rencontrés-et-solutions)
8. [Limites et ce qui n'a pas été testé](#8-limites-et-ce-qui-na-pas-été-testé)
9. [Guide d'utilisation rapide](#9-guide-dutilisation-rapide)
10. [Prochaines étapes](#10-prochaines-étapes)

---

## 1. Objectif et résultat

**Objectif.** Démontrer un *golden path* (chemin balisé) permettant à une équipe de déployer un
microservice Spring Boot qui utilise **Azure SQL** et **Event Hubs** sur **AKS**, avec observabilité,
SLO, alertes et sécurité inclus **sans travail de l'équipe**. Tout s'exécute en local :

- **Azure** est émulé par [Floci-AZ](https://floci.io/floci-az/) 0.18.0.
- **Kubernetes** est émulé par minikube (profil `golden-path`).

**Résultat.** Une équipe écrit un fichier de valeurs de 5 lignes (image, tag, équipe) et obtient :

| Capacité | Comment |
|---|---|
| Déploiement sécurisé par défaut | Chart Helm commun `java-service` avec garde-fous dans `values.schema.json` |
| Traces, métriques et logs sans code | Agent OpenTelemetry Java injecté par le chart (initContainer + `JAVA_TOOL_OPTIONS`) |
| Une trace de bout en bout | HTTP → SQL → Event Hubs → consommateur, visible comme **une seule trace** dans Tempo |
| Tableau de bord | Dashboard RED (Rate, Errors, Duration) par service, sous forme de code |
| SLO et alertes | 4 SLO par service et alertes multi-fenêtres, multi-burn-rate (SRE Workbook) avec runbook |
| Exercice d'incident | `make slo-drill` provoque un vrai incident et vérifie que l'alerte arrive |
| Aucun secret sur AKS | Workload Identity : une identité managée par service, avec des rôles minimaux |
| Reproductible | `make up` / `make down` / `make test` et CI sur GitHub Actions |

---

## 2. Architecture

```mermaid
flowchart LR
  subgraph host["Poste local (Docker)"]
    floci["Floci-AZ :4577<br/>ARM + Blob + Entra (émulé)"]
    sql["SQL Server<br/>(conteneur géré par Floci)"]
    eh["Event Hubs<br/>(broker Artemis :5672)"]
  end
  subgraph mk["minikube (profil golden-path)"]
    subgraph orders["namespace orders"]
      app["orders-service<br/>Spring Boot + agent OTel"]
    end
    subgraph shipping["namespace shipping"]
      cons["shipping-service<br/>Spring Boot + agent OTel"]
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
  tf["Terraform"] -- provisionne --> floci
  app -- JDBC --> sql
  app -- AMQP send --> eh
  eh -- "AMQP receive<br/>consumer group shipping" --> cons
  cons -- checkpoints (Blob) --> floci
  app & cons -- "OTLP :4318" --> col
  col -- traces --> tempo
  col -- métriques --> prom
  col -- logs --> loki
  tempo -- "span metrics (remote write)" --> prom
  graf --> tempo & prom & loki
  prom -- alertes de burn rate --> am
```

**Parcours d'une requête.** `GET /order` sur `orders-service` exécute une requête SQL, publie un événement
dans l'event hub `orders` et répond. `shipping-service` le consomme avec un `EventProcessorClient` (consumer
group `shipping`, checkpoints dans Blob). L'agent OTel propage le contexte dans l'événement, donc Tempo
affiche une seule trace : `GET /order` → `SELECT` → `send orders` → `process orders` → `checkpoint orders`.

**Qui est responsable de quoi.**

| Composant | Chemin | Responsable |
|---|---|---|
| Émulateur Azure | `infra/floci/` | plateforme |
| Infrastructure de données et Workload Identity (Terraform) | `infra/terraform/` | plateforme |
| Chart de base | `charts/java-service/` | plateforme |
| Stack d'observabilité et dashboards | `platform/observability/` | plateforme |
| SLO, alertes et runbook | `platform/observability/slo/`, `docs/runbooks/` | plateforme |
| Valeurs de chaque service | `charts/java-service/examples/*.yaml` | équipe du service |
| Applications d'exemple | `examples/orders-service/`, `examples/shipping-service/` | exemple |

---

## 3. Outils et versions

Toutes les versions sont figées : la stack doit être reproductible.

| Élément | Version |
|---|---|
| Floci-AZ | `floci/floci-az:0.18.0` |
| Terraform / provider azurerm | 1.17.3 (CI) / `~> 4.0` (lockfile 4.81.0), random `~> 3.6` |
| Helm | 3.17.3 |
| Spring Boot / Spring Cloud Azure | 3.4.1 / 5.19.0 (Java 21) |
| Agent OpenTelemetry Java | 2.11.0 (image `autoinstrumentation-java`) |
| Prometheus | chart `prometheus-community/prometheus` 31.0.2 (Prometheus v3.16.0, avec Alertmanager) |
| Loki | chart `grafana/loki` 7.7.0 (Loki 3.6.20) |
| Tempo | chart `grafana-community/tempo` 3.2.1 (Tempo 3.1.1) |
| Grafana | chart `grafana-community/grafana` 14.7.1 (Grafana 13.3.2) |
| OpenTelemetry Collector | chart `open-telemetry/opentelemetry-collector` 0.184.3 (Collector 0.166.0, image contrib) |
| Tests | kubeconform v0.6.7, promtool (prom/prometheus v3.16.0), shellcheck, Playwright 1.65.3 |

---

## 4. Étapes du travail

| # | Commit | Étape | Contenu |
|---|---|---|---|
| 0 | `49f1be4` … `c6107e2` | Base | Chart, Terraform vers Floci-AZ, application d'exemple, CI, README |
| 1 | `1f114da` | Corrections | Garde-fou `env` renforcé, charts d'observabilité figés, `trust-ca.sh` portable |
| 2 | `6ebb3ff` | `make up` / `make down` | Toute la PoC en une commande, étapes idempotentes |
| 3 | `55a0815` | Consommateur Event Hubs | `shipping-service`, checkpoints dans Blob, trace unique de bout en bout |
| 4 | `cbe710d` | Dashboard RED | Rate, Errors, Duration pour HTTP et le consommateur, avec exemplars vers Tempo |
| 5 | `05d9ac5` | SLO et alertes | 4 SLO, alertes multi-burn-rate, Alertmanager, runbook, exercices |
| 6 | (ce commit) | Workload Identity | Une identité par service, aucune clé sur Azure, applications sans chaîne de connexion dans le code |

Règle appliquée à chaque étape : **aucun changement n'est proposé au commit sans avoir été réellement
testé** (de bout en bout lorsqu'il touche l'exécution).

---

## 5. Configuration et paramétrage

### 5.1 Makefile

| Variable | Valeur par défaut | Usage |
|---|---|---|
| `PROFILE` | `golden-path` | Profil minikube |
| `CPUS` / `MEMORY` | `6` / `8g` | Ressources de minikube |
| `SERVICES` | `orders-service:orders:sql,eventhubs` et `shipping-service:shipping:eventhubs,checkpoints` | `<release>:<namespace>:<secrets>` ; le producteur d'abord |
| `CA_BUNDLE` | `.floci/ca-bundle.pem` | CA de Floci-AZ nécessaire à Terraform (`SSL_CERT_FILE`) |

| Cible | Rôle |
|---|---|
| `make up` | `tools` → `cluster` → `azure` → `observability` → `app` → `smoke` |
| `make tools` | Vérifie la présence de docker, minikube, kubectl, helm, terraform, curl |
| `make cluster` | Démarre minikube (ne le redémarre pas s'il tourne déjà) |
| `make azure` | Floci-AZ + CA + `terraform apply` |
| `make observability` | `platform/observability/install.sh` |
| `make app` | Construit les images dans minikube, crée les Secrets et déploie avec Helm |
| `make smoke` | `scripts/smoke-test.sh` (12 vérifications de bout en bout) |
| `make test` | Tests statiques, les mêmes que la CI : chart, `terraform test`, règles SLO |
| `make slo-drill [MODE=http\|event]` | Exercice d'incident qui doit déclencher une page |
| `make down` | Supprime le cluster, l'émulateur et le state Terraform |

### 5.2 Floci-AZ (`infra/floci/compose.yaml`)

| Variable | Valeur | Raison |
|---|---|---|
| `FLOCI_AZ_TLS_ENABLED` | `true` | Le provider azurerm exige TLS |
| `FLOCI_AZ_SERVICES_EVENT_HUB_ENTITIES` | `orders:4` | Event hub `orders` à 4 partitions (pas exposé via ARM par l'émulateur) |
| `FLOCI_AZ_SERVICES_EVENT_HUB_CONSUMER_GROUPS` | `shipping` | Consumer group du consommateur, **en minuscules** (voir §7) |
| `FLOCI_AZ_SERVICES_SQL_PROVIDER` | `managed` | Vrai SQL Server dans un conteneur |
| `FLOCI_AZ_DOCKER_ENDPOINT_MODE` / `..._SQL_DEFAULT_PORT` | `published` / `1433` | Port TDS accessible depuis minikube (`host.minikube.internal:1433`) |

Le répertoire `infra/floci/data` conserve la CA entre les redémarrages.

### 5.3 Terraform (`infra/terraform/`)

**Fichiers.** `infra-floci.tf` (données : Event Hubs, Blob, SQL), `workload-identity.tf` (identités),
`tests/workload_identity.tftest.hcl` (tests), `create-k8s-secrets.sh` (outputs → Secrets).

**Variables.**

| Variable | Défaut | Description |
|---|---|---|
| `target` | `floci` | `floci` (émulateur) ou `azure` (vraie souscription) |
| `subscription_id` | `null` | Azure uniquement ; si null, `ARM_SUBSCRIPTION_ID` |
| `floci_metadata_host` | `localhost:4577` | Endpoint ARM de Floci-AZ |
| `data_plane_host` | `host.minikube.internal` | Hôte par lequel les pods joignent l'émulateur |
| `floci_eventhub_namespace` | `emulatorNs1` | Namespace Event Hubs de l'émulateur |
| `eventhub_amqp_port` / `sql_port` | `5672` / `1433` | Ports de l'émulateur |
| `service_name` / `team` | `orders-service` / `platform` | Noms et tags des ressources |
| `location` | `westeurope` | Région |
| `eventhub_name` / `eventhub_partitions` | `orders` / `4` | Event hub |
| `consumer_group` | `shipping` | Consumer group du consommateur |
| `oidc_issuer_url` | `https://kubernetes.default.svc.cluster.local` | Issuer OIDC du cluster (AKS : `oidcIssuerProfile.issuerUrl`) |
| `workloads` | `orders-service` (SQL, send) et `shipping-service` (listen, checkpoints) | Services dotés d'une identité et ce que chacun peut utiliser |
| `sql_deployer_ip` | `null` | Azure uniquement : IP autorisée dans le pare-feu SQL pour créer les utilisateurs |

**Différences selon la cible.**

| Ressource / réglage | `floci` | `azure` |
|---|---|---|
| Provider | `environment = "stack"`, identifiants de développement de Floci | `public`, `az login` ou OIDC du pipeline (`ARM_*`) |
| Namespace / event hub / consumer group | API de l'émulateur + `compose.yaml` | Ressources ARM (Standard, TLS 1.2) |
| Clés SAS Event Hubs | sans objet (l'émulateur ne les vérifie pas) | **désactivées** (`local_authentication_enabled = false`) |
| Clé du compte de stockage | activée (le Blob de l'émulateur ne parle que Shared Key) | **désactivée**, OAuth par défaut |
| Azure SQL | login `sqladmin` avec mot de passe aléatoire + amorçage via `sqlcmd` | **Entra ID uniquement** ; admin = qui exécute Terraform ; aucun mot de passe |
| Identités, identifiants fédérés, rôles | enregistrés dans Floci (non appliqués) | réels |
| Utilisateurs SQL par identité | non (le SQL Server de l'émulateur n'a pas d'Entra ID) | `CREATE USER ... WITH SID` via go-sqlcmd |
| Outputs de chaînes de connexion et de mot de passe | oui (pour les Secrets) | `null` |

**Workload Identity : rôles minimaux.**

| Service | Event Hubs (scope : l'event hub) | Blob (scope : le conteneur de checkpoints) | SQL (sa base) |
|---|---|---|---|
| `orders-service` | Azure Event Hubs Data Sender | — | `db_datareader`, `db_datawriter` |
| `shipping-service` | Azure Event Hubs Data Receiver | Storage Blob Data Contributor | — |

Identifiant fédéré par service : `issuer = var.oidc_issuer_url`, `audience = api://AzureADTokenExchange`,
`subject = system:serviceaccount:<namespace>:<release>-java-service` (le nom de la ServiceAccount du chart).

Le SID de l'utilisateur SQL est calculé à partir du client ID (octets du GUID, les trois premiers groupes
en little-endian) : le serveur SQL n'a donc besoin d'aucune permission Microsoft Graph.

**Outputs.**

| Output | Contenu |
|---|---|
| `eventhub_connection_string`, `checkpoint_store_connection_string`, `sql_password` | Floci uniquement (sensibles) ; `null` sur Azure |
| `checkpoint_store_account_name`, `checkpoint_store_endpoint`, `checkpoint_store_container` | Checkpoint store |
| `sql_jdbc_url`, `sql_username` | JDBC avec utilisateur et mot de passe (Floci) |
| `workload_identity_client_ids` | Client ID de chaque identité |
| `helm_values` | Valeurs du chart en mode Workload Identity, par service (sans secret) |

**`create-k8s-secrets.sh <release> [namespace] [composants]`.** Crée uniquement les Secrets utilisés par chaque service :

| Composant | Secret | Clés |
|---|---|---|
| `sql` | `<release>-sql` | `url`, `username`, `password` |
| `eventhubs` | `<release>-eventhubs` | `connection-string` |
| `checkpoints` | `<release>-checkpoints` | `connection-string`, `account-name`, `endpoint` |

Il lit tous les outputs avant de créer le Secret et **s'arrête si l'un d'eux est vide ou échoue** (voir §7).

### 5.4 Chart `java-service` (version 0.2.0)

**Seul fichier écrit par une équipe** (`charts/java-service/examples/orders-service-local.yaml`) :

```yaml
owner:
  team: orders
image:
  repository: localhost/orders-service
  tag: "0.3.0"
environment: local
```

**Principales valeurs.**

| Valeur | Défaut | Description |
|---|---|---|
| `owner.team`, `image.repository`, `image.tag` | — | **Obligatoires** ; `latest` interdit |
| `replicaCount`, `containerPort`, `service.port` | `1`, `8080`, `80` | |
| `resources` | requests 250m/512Mi, **limits.memory 1Gi obligatoire** | La JVM dimensionne son heap d'après la limite |
| `jvm.maxRamPercentage` / `jvm.extraOptions` | `75` / `""` | Heap et options JVM de l'équipe |
| `probes.*` | `/actuator/health/{liveness,readiness}` | startup 30×5 s |
| `env` | `{}` | Variables de l'équipe (celles de la plateforme sont interdites) |
| `azure.workloadIdentity.enabled` / `clientId` | `false` / `""` | Mode Workload Identity (AKS) |
| `azure.sql.enabled` / `existingSecret` / `url` | `true` / `<release>-sql` / `""` | `url` uniquement en Workload Identity |
| `azure.eventHubs.enabled` / `existingSecret` / `namespace` | `true` / `<release>-eventhubs` / `""` | `namespace` uniquement en Workload Identity |
| `azure.eventHubs.eventHubName` / `consumerGroup` | `orders` / `$Default` | |
| `azure.eventHubs.checkpointStore.*` | `enabled: false`, `containerName: eventhub-checkpoints`, `accountName: ""` | Consommateurs uniquement |
| `observability.enabled` | `true` | Interrupteur : `false` démarre sans agent |
| `observability.agent.tag` | `2.11.0` | Version figée (semver exact) |
| `observability.exporter.endpoint` / `protocol` | `http://otel-collector.observability.svc.cluster.local:4318` / `http/protobuf` | |
| `observability.traces.sampler` / `samplerArg` | `parentbased_traceidratio` / `"1.0"` | 100 % en local |
| `observability.metrics.exportIntervalMillis` | `30000` | |
| `observability.logs.enabled` | `true` | Logback/Log4j avec `trace_id`/`span_id` vers Loki |

**Deux modes d'authentification.**

| | Secrets (local, par défaut) | Workload Identity (AKS) |
|---|---|---|
| SQL | `SPRING_DATASOURCE_URL/USERNAME/PASSWORD` depuis le Secret | `SPRING_DATASOURCE_URL` avec `authentication=ActiveDirectoryDefault` |
| Event Hubs | `SPRING_CLOUD_AZURE_EVENTHUBS_CONNECTIONSTRING` | `SPRING_CLOUD_AZURE_EVENTHUBS_NAMESPACE` |
| Checkpoints | chaîne de connexion + `ACCOUNTNAME` + `ENDPOINT` depuis le Secret | `ACCOUNTNAME` |
| Kubernetes | — | ServiceAccount `<release>-java-service` avec `azure.workload.identity/client-id` et le label de pod `azure.workload.identity/use: "true"` |

Dans les deux modes, le pod a `automountServiceAccountToken: false` : il n'a pas besoin du token de l'API
Kubernetes. Workload Identity monte son propre token, valable uniquement pour Entra ID.

**Sécurité du pod.** `runAsNonRoot` (UID 10001), `seccompProfile: RuntimeDefault`,
`readOnlyRootFilesystem`, `allowPrivilegeEscalation: false`, `capabilities: drop ALL`, `/tmp` en `emptyDir`.

**Garde-fous (`values.schema.json`).** Refusé dès `helm install` :

- absence de `owner.team`, tag `latest`, version flottante de l'agent, absence de `limits.memory` ;
- nom de conteneur de checkpoints invalide ;
- dans `env` : `JAVA_TOOL_OPTIONS`, `K8S_*_NAME`, tout `OTEL_*`, les identifiants du datasource,
  tout le câblage Event Hubs et checkpoints, `SPRING_CLOUD_AZURE_CREDENTIAL_*`, `AZURE_CLIENT_ID`,
  `AZURE_TENANT_ID`, `AZURE_FEDERATED_TOKEN_FILE`, `AZURE_AUTHORITY_HOST` ;
- en Workload Identity : client ID qui n'est pas un GUID, JDBC sans `authentication=ActiveDirectoryDefault`,
  namespace absent ou avec domaine (FQDN), compte de stockage absent.

### 5.5 Applications d'exemple et contrat avec les équipes

- **Aucun code d'authentification.** Spring Cloud Azure construit les clients : `orders-service` injecte
  `EventHubProducerClient` ; `shipping-service` déclare un `EventHubsRecordMessageListener` et un
  `EventHubsErrorHandler` et démarre l'`EventProcessorClient` via un `SmartLifecycle`. Le même jar
  fonctionne avec des Secrets en local et avec Workload Identity sur AKS.
- **Aucun code de télémétrie**, sauf une ligne dans le consommateur : si le traitement d'un événement
  échoue, l'exception est **interceptée** (si elle s'échappe, le SDK ferme la partition) et le span est
  marqué : `Span.current().setStatus(StatusCode.ERROR, ...)` et `recordException(e)`. Le SLO
  `events-availability` compte ainsi l'échec. Le checkpoint est fait dans `finally`.
- **Injection de pannes pour les exercices :** `GET /order?fail=http` répond 500 ;
  `GET /order?fail=event` envoie un événement que le consommateur n'arrive pas à traiter.
- Images d'exemple : `0.3.0`.

Exigences du contrat : `spring-boot-starter-actuator`, `mssql-jdbc` et `spring-cloud-azure-starter-eventhubs` ;
ne pas ajouter d'autre exportateur OTLP ; les consommateurs utilisent leur **propre consumer group**
(jamais `$Default`) et un checkpoint store dans Blob.

### 5.6 Observabilité (`platform/observability/`)

| Composant | Configuration pertinente |
|---|---|
| OpenTelemetry Collector | Point d'entrée OTLP unique (4317 gRPC / 4318 HTTP). Processeurs `memory_limiter` (80 %/20 %), `k8s_attributes`, `batch`. Traces → Tempo (OTLP gRPC) ; métriques → Prometheus (`/api/v1/otlp`) ; logs → Loki (`/otlp`) |
| Prometheus | `web.enable-otlp-receiver`, `web.enable-remote-write-receiver`, `enable-feature=exemplar-storage,created-timestamp-zero-ingestion` ; rétention 7 j ; promeut `service.namespace`, `service.version`, `deployment.environment.name`, `k8s.namespace.name`, `k8s.deployment.name` en labels |
| Alertmanager | Routage par `severity` : `page` et `ticket` (par défaut). `group_by [alertname, service, slo]`, `group_wait 10s`, `group_interval 1m`, `repeat_interval 4h`. Récepteurs volontairement vides |
| Tempo | Monolithique, rétention 72 h, metrics-generator avec `span-metrics` et `service-graphs`, remote write vers Prometheus avec `send_exemplars: true` |
| Loki | SingleBinary, filesystem, schéma v13 (tsdb), `allow_structured_metadata` (nécessaire pour OTLP) |
| Grafana | Datasources Prometheus (exemplars `trace_id` et `traceID` → Tempo), Loki (champ dérivé `trace_id` → Tempo), Tempo (traces → logs et métriques, carte des services), Alertmanager. Dashboards sous forme de code, en lecture seule dans l'UI |

**Dashboard RED** (`dashboards/java-service-red.json`, variable `service`) : lignes *HTTP server* et
*Event Hubs consumer*, chacune avec Rate, Errors et Duration ; les points (exemplars) du panneau Duration
ouvrent la trace dans Tempo.

### 5.7 SLO et alertes (`platform/observability/slo/`)

Tout est généré par `generate.py` à partir d'une seule table ; `rules.yaml` et `prometheus-slo-values.yaml`
sont générés (62 règles). Fenêtre de conformité : 30 jours.

| SLO | Objectif | Événement mauvais | Source |
|---|---|---|---|
| `http-availability` | 99,5 % | réponse 5xx (hors `/actuator`) | métriques de l'agent |
| `http-latency` | 99 % | plus de 500 ms (bucket `le="0.5"`) | métriques de l'agent |
| `events-availability` | 99,5 % | span `process` en erreur | span metrics de Tempo |
| `events-latency` | 99 % | plus de 512 ms (bucket `le="0.512"`) | span metrics de Tempo |

| Alerte | Sévérité | Condition (les deux fenêtres) | Budget consommé |
|---|---|---|---|
| `SLOErrorBudgetBurnFast` | `page` | burn > 14,4 sur 1h et 5m, ou > 6 sur 6h et 30m ; et ≥ 100 événements dans la fenêtre longue | 2 % en 1 h / 5 % en 6 h |
| `SLOErrorBudgetBurnSlow` | `ticket` | burn > 3 sur 1d et 2h, ou > 1 sur 3d et 6h | 10 % en 1 jour / 10 % en 3 jours |

Les alertes portent `summary`, `description`, `runbook_url` (`docs/runbooks/slo-burn.md`) et le lien vers
le dashboard, service présélectionné. Une page s'éteint 5 à 30 minutes après la fin du problème ; un ticket
2 à 6 heures après. Les tickets n'ont pas de seuil de volume : un seul échec sur un service à très faible
trafic ouvre un ticket (choix assumé).

**Exercice** (`scripts/slo-drill.sh`) : 100 requêtes en échec + 100 réussies depuis un pod `curl`, puis
attente (6 minutes maximum) que Alertmanager reçoive `SLOErrorBudgetBurnFast` sur la route `page`. Il refuse
de s'exécuter si cette page est déjà active (il ne prouverait rien).

---

## 6. Tests

### 6.1 Tests statiques (`make test`, également en CI)

| Suite | Contenu | Résultat |
|---|---|---|
| `scripts/test-chart.sh` | `helm lint --strict`, validation kubeconform dans les deux modes pour le producteur et le consommateur, injection de l'agent et interrupteur, câblage producteur/consommateur, Workload Identity (ServiceAccount, label, aucun `secretKeyRef`), 19 refus du schéma, acceptation des variables de l'équipe | **32/32** |
| `terraform test` | Plan de `target=azure` avec provider simulé (`override_during = plan`) : subjects fédérés, rôles et scopes exacts, aucune clé ni mot de passe, `helm_values` complet, SID SQL ; et `target=floci` | **5/5** |
| Mutations Terraform | 17 modifications volontaires du code (subject, audience, rôles, scopes, SID, clés, outputs…) | **17/17 détectées** |
| `generate.py --check` | Les règles générées sont à jour | OK |
| `promtool test rules` | 8 scénarios : sain, panne brutale, consommation modérée, fuite lente, deux jours puis fuite, faible trafic, latence, consommateur | **SUCCESS** |
| Mutations des règles SLO | 11 modifications (4 burn rates, seuil de volume, 2 objectifs, bucket `le`, `or`→`and`, `STATUS_CODE`, filtre actuator) | **11/11 détectées** |
| shellcheck | Tous les scripts | aucun nouvel avertissement |
| CI (`.github/workflows/ci.yml`) | Jobs Helm chart, Terraform (`fmt`, `validate`, `test`), SLO rules, JSON des dashboards | — |

### 6.2 Test de bout en bout (`scripts/smoke-test.sh`, 12 vérifications)

1. Application : requête SQL et envoi vers Event Hubs.
2. Tempo : trace de cette exécution.
3. Prometheus : métriques HTTP.
4. Loki : log applicatif de cette exécution.
5. Loki : `shipping-service` a consommé l'événement.
6. Tempo : **une seule trace** `orders-service → Event Hubs → shipping-service`.
7. Prometheus : alertes de burn rate chargées.
8. Prometheus : SLI `http-availability` calculé pour `orders-service`.
9. Prometheus : SLI `events-availability` calculé pour `shipping-service`.
10. Prometheus : Alertmanager connecté.
11. Grafana : dashboard RED provisionné.
12. Grafana : le dashboard liste `orders-service`.

### 6.3 Cycle complet final (environnement recréé de zéro)

Exécuté avec tout le code final (`make down` préalable, images `0.3.0`, chart 0.2.0) :

| Étape | Résultat |
|---|---|
| `make up` de zéro | **OK en 358 s** : `terraform apply` de 16 ressources et smoke test **12/12** |
| `make slo-drill` (HTTP) | **PASS** : page de `orders-service` / `http-availability` en ~55 s, route `page` |
| `make slo-drill MODE=event` | **PASS** : page de `shipping-service` / `events-availability` en ~60 s, route `page` |
| Smoke test après les incidents | **12/12** |
| Consommateur | 202 événements traités, **100/100 échecs comptabilisés**, aucun avertissement en dehors de ces 100 erreurs attendues, 0 perte de partition, **4/4 partitions** avec un consommateur |
| Secrets dans le cluster | Uniquement ceux nécessaires : `orders-service-sql`, `orders-service-eventhubs`, `shipping-service-eventhubs`, `shipping-service-checkpoints` (le consommateur n'a pas d'identifiants SQL) |
| `make test` | chart **32/32**, `terraform test` **5/5**, règles SLO à jour, promtool **SUCCESS** |
| `make down` | Aucun reste (ni conteneurs ni profil minikube) |

### 6.4 Autres vérifications effectuées

- **Exercice alors que la page est déjà active** (cycle de l'étape SLO) : **SKIP**, il refuse de s'exécuter, comme prévu.
- **Navigateur** (Playwright 1.65.3 sur Grafana 13) : le dashboard RED s'affiche avec des données, et dans
  *Alerting → Active notifications* (Alertmanager `Alertmanager`) apparaissent les alertes des deux services
  routées vers `page` et `ticket`.
- **Modèle du consommateur** : 100 événements en échec sur 100 comptabilisés, les 4 partitions avec un
  consommateur, 0 exception remontée au SDK et 0 perte de propriété de partition. Dans Tempo, le span
  `process orders` porte le statut ERROR avec le message de l'application et l'exception enregistrée.
- **Premier pic d'erreurs** : avec `created-timestamp-zero-ingestion`, `increase()` compte la première
  rafale d'une nouvelle série (≈51 pour 50 du fait de l'extrapolation ; 0 auparavant).
- **Terraform vers Floci** : `apply` réel de 16 ressources, dont 2 identités, 2 identifiants fédérés et
  3 attributions de rôle résolues par nom ; le `helm_values` réel se rend dans le chart sans aucun
  `secretKeyRef`.
- **`create-k8s-secrets.sh`** : sans state et avec un output inexistant, il s'arrête et ne crée pas le Secret
  (la version précédente le créait vide).

---

## 7. Problèmes rencontrés et solutions

| Problème | Cause | Solution |
|---|---|---|
| Un test du schéma échouait avec `--set` et le nombre 5 | Helm le convertit en entier | `--set-string` |
| Charts `grafana/grafana` et `grafana/tempo` obsolètes | Déplacés dans `grafana-community` | Nouveau dépôt ; composants du Collector renommés (`otlp_grpc`, `otlp_http`, `k8s_attributes`) |
| Le smoke test échouait après un `make up` répété | `minikube start` redémarrait tous les pods | Ne pas démarrer si `minikube status` réussit ; `kubectl wait` des pods Ready |
| Le consommateur ne recevait rien sur `$Default` | Floci est sensible à la casse et le SDK met le groupe en minuscules | Consumer group dédié en minuscules (`shipping`) |
| azurerm appelait `*.core.windows.net` | Lecture du plan de données du stockage | `data_plane_available = !local.is_emulator` |
| Motif regex refusé | Le regex Go ne gère pas le lookahead | Motif simplifié |
| Grafana 13 ne chargeait pas ses plugins dans les tests navigateur | Playwright 1.49 trop ancien (fausse alerte) | Playwright 1.65.3 |
| Tests SLO ne détectant pas les mutations | Un scénario déclenchait plusieurs paires de fenêtres | Un scénario isolé par paire |
| Partitions bloquées après un échec du consommateur | Une exception sortie de `processEvent` ferme la partition ; dans Floci, boucle `LOST_PARTITION_OWNERSHIP` | Intercepter l'exception, marquer le span en erreur, checkpoint dans `finally` |
| Le premier exercice HTTP ne déclenchait pas de page | `rate()` ignore le premier incrément d'une nouvelle série OTLP | `created-timestamp-zero-ingestion` dans Prometheus |
| Le runbook indiquait qu'une page s'éteint en 5 min | Avec la paire 6h/30m cela peut prendre 30 min | Texte corrigé |
| Test instable dans `test-chart.sh` | Course entre `pipefail` et `grep -q` (SC2337) | Entrée sans pipe |
| Le consommateur autoconfiguré ne consommait pas | Avec `account-name`, Spring Cloud Azure utilise `<compte>.blob.core.windows.net` | Endpoint de l'émulateur dans le Secret (`endpoint`) |
| Secrets créés vides | `terraform output` sans state réussit sans rien afficher | Lire les outputs d'abord et refuser les valeurs vides |
| SID SQL avec préfixe `0X` | `upper()` appliqué aussi au préfixe | `0x` + hexadécimal en majuscules |
| `terraform test` exécutait `sqlcmd` | Avec des mocks, `apply` exécute les provisioners | Tests en `plan` avec `override_during = plan` et IDs simulés au format ARM |

---

## 8. Limites et ce qui n'a pas été testé

- **Azure réel n'a pas été testé.** `target=azure` est validé avec un provider simulé. Ni l'échange de
  tokens Workload Identity ni les utilisateurs SQL (`CREATE USER ... WITH SID`) n'ont été testés. Une
  première exécution sur Azure demandera probablement quelques corrections.
- **La mutation du pod par le webhook Workload Identity n'a pas été testée en local.** Installer ce webhook
  (admission au niveau du cluster) dans minikube nécessite une autorisation explicite.
- **Le cluster AKS n'est pas dans Terraform.** Un AKS existant est attendu, avec
  `--enable-oidc-issuer --enable-workload-identity`.
- **Limites de Floci-AZ :**
  - Event Hubs n'est pas exposé via ARM.
  - Les consumer groups sont sensibles à la casse.
  - Blob est servi par chemin sur le port 4577.
  - Les rôles sont enregistrés mais pas appliqués.
  - Il n'y a pas d'échange de tokens fédérés.
- **Réglages réservés au local :** une réplique par composant, `admin/admin` pour Grafana, échantillonnage
  à 100 %, Alertmanager sans persistance et récepteurs non branchés.
- **SLO calibrés sur un trafic de laboratoire** : objectifs raisonnables, à ajuster avec des données réelles.

---

## 9. Guide d'utilisation rapide

```bash
make up                    # tout de zéro (~6 min) et smoke test
make smoke                 # uniquement le test de bout en bout
make slo-drill             # incident HTTP → page en ~1 min
make slo-drill MODE=event  # incident côté consommateur
make test                  # tests statiques (identiques à la CI)
make down                  # tout supprimer

kubectl -n observability port-forward svc/grafana 3000:80                   # Grafana (admin/admin)
kubectl -n observability port-forward svc/prometheus-alertmanager 9093:9093 # Alertmanager

# Modifier un SLO : éditer la table puis régénérer
python3 platform/observability/slo/generate.py && make test && make observability

# Azure réel (non testé) : voir le README, section « Workload Identity (AKS) »
terraform -chdir=infra/terraform apply -var target=azure -var oidc_issuer_url="$ISSUER"
terraform -chdir=infra/terraform output -json helm_values | jq '."orders-service"' > orders-azure.json
```

---

## 10. Prochaines étapes

1. **Test sur une souscription Azure avec AKS**, l'étape suivante la plus utile : elle valide Workload
   Identity, les utilisateurs SQL et le vrai provider.
2. Brancher les récepteurs d'Alertmanager (PagerDuty ou Opsgenie pour `page` ; Jira, Teams ou Slack pour `ticket`).
3. Ajuster les objectifs des SLO avec du trafic réel.
4. Optionnel : scaffolding pour créer un nouveau service et CI des images.
