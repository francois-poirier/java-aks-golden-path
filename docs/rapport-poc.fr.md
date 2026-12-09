# Golden Path Java sur AKS · Document de référence et guide de formation

> État au 9 décembre 2026. Version espagnole : [informe-poc.es.md](informe-poc.es.md).
> Résumé rapide en anglais : [README](../README.md). Runbook : [slo-burn](runbooks/slo-burn.md).

Ce document explique **tout** le dépôt : ce que fait chaque fichier, pourquoi il a été conçu ainsi, comment
le vérifier de ses propres yeux et quels exercices faire pour l'apprendre. Il est pensé pour être lu avec le
code ouvert à côté.

## Sommaire

0. [Comment étudier avec ce document](#0-comment-étudier-avec-ce-document)
1. [De quoi s'agit-il et à quoi cela sert](#1-de-quoi-sagit-il-et-à-quoi-cela-sert)
2. [Notions pour débutants](#2-notions-pour-débutants)
3. [Architecture](#3-architecture)
4. [Structure du dépôt, fichier par fichier](#4-structure-du-dépôt-fichier-par-fichier)
5. [Mise en route pas à pas](#5-mise-en-route-pas-à-pas)
6. [Le Makefile de l'intérieur](#6-le-makefile-de-lintérieur)
7. [Infrastructure : Floci-AZ et Terraform](#7-infrastructure--floci-az-et-terraform)
8. [Identité et permissions (Workload Identity)](#8-identité-et-permissions-workload-identity)
9. [Le chart Helm `java-service`](#9-le-chart-helm-java-service)
10. [Les applications d'exemple](#10-les-applications-dexemple)
11. [Observabilité](#11-observabilité)
12. [SLO et alertes](#12-slo-et-alertes)
13. [Paramétrage complet](#13-paramétrage-complet)
14. [Tests](#14-tests)
15. [Exercices pratiques](#15-exercices-pratiques)
16. [Questions d'auto-évaluation](#16-questions-dauto-évaluation)
17. [Problèmes rencontrés et solutions](#17-problèmes-rencontrés-et-solutions)
18. [Limites](#18-limites)
19. [Faire évoluer la plateforme](#19-faire-évoluer-la-plateforme)
20. [Dépannage](#20-dépannage)
21. [Versions et historique](#21-versions-et-historique)

---

## 0. Comment étudier avec ce document

### 0.1 Parcours d'apprentissage recommandé

Chaque étape s'appuie sur la précédente. Il n'est pas nécessaire d'en finir une pour regarder la suivante, mais
l'ordre évite de rencontrer des termes non expliqués.

| Étape | Lire | Faire | Vous saurez |
|---|---|---|---|
| 1. Vue d'ensemble | §1, §2, §3 | redessiner de mémoire le schéma du §3.1 | quelles pièces existent et comment elles se parlent |
| 2. Démarrer | §5, §6 | `make up` en suivant chaque étape avec ses vérifications | monter et détruire l'environnement |
| 3. Infrastructure | §7 | exercices 1 et 4 (§15) | ce que crée Terraform et comment les données arrivent dans Kubernetes |
| 4. Sécurité | §8 | exercices 2 et 3 | comment un pod accède à Azure sans aucun secret |
| 5. Déploiement | §9, §10 | exercices 5, 6 et 7 | ce que génère le chart et comment l'agent est injecté |
| 6. Télémétrie | §11 | exercices 8 et 9 | suivre une requête dans les traces, les métriques et les logs |
| 7. Fiabilité | §12 | exercices 10 et 11 | lire un SLO, calculer un burn rate et provoquer une alerte |
| 8. Qualité | §14 | exercice 12 | ce que vérifie chaque test et comment en ajouter un |
| 9. Révision | §16 | répondre sans regarder | repérer ce que vous ne maîtrisez pas encore |

### 0.2 Conventions

- `make <cible>` s'exécute depuis la racine du dépôt.
- `<release>` est le nom de l'installation Helm (`orders-service` ou `shipping-service`) ; `<namespace>`
  est `orders` ou `shipping`.
- Les objets Kubernetes d'un service s'appellent `<release>-java-service` (voir §9.2) : par exemple
  `deploy/orders-service-java-service`.
- `TF` abrège `terraform -chdir=infra/terraform`.
- Un bloc « **Vérifiez** » contient une commande à lancer avec l'environnement démarré pour voir de vos propres
  yeux ce qui vient d'être expliqué.

---

## 1. De quoi s'agit-il et à quoi cela sert

Un **Golden Path** (« chemin pavé ») est une façon recommandée et déjà préparée de mettre un service en
production. L'équipe plateforme résout une fois ce dont toutes les équipes ont besoin (déploiement, sécurité,
observabilité, alertes) et chaque équipe de développement n'écrit que son code et un fichier de quelques lignes.

L'idée n'est pas d'interdire les autres chemins, mais de rendre le chemin recommandé **le plus confortable** : une
équipe qui le suit obtient sans effort sécurité, traces, tableau de bord et alertes. Si elle en sort, elle devra
construire tout cela elle-même.

Cette PoC (preuve de concept) le fait pour des microservices **Java / Spring Boot** qui utilisent :

- une base de données **Azure SQL** ;
- un bus d'événements **Azure Event Hubs**, avec un magasin de checkpoints dans **Blob Storage** pour les
  consommateurs ;
- l'orchestrateur **AKS** (Kubernetes géré par Azure).

Tout tourne sur un portable Linux (Fedora) : **Floci-AZ** imite Azure et **minikube** imite AKS. Aucun
abonnement Azure n'est nécessaire et aucun coût n'est engagé.

### 1.1 Ce qu'une équipe obtient sans rien faire

| Capacité | Comment | Où la voir |
|---|---|---|
| Traces, métriques et logs | un agent est injecté au démarrage du pod ; le code ne change pas | Grafana → Explore |
| Une trace qui traverse les services et Event Hubs | le SDK Azure et l'agent propagent le contexte dans l'événement | Tempo |
| Tableau de bord requêtes, erreurs et durée | un tableau de bord générique qui liste tous les services | Grafana → Golden Path |
| 4 SLO avec alertes | règles Prometheus génériques : toute série au format attendu est prise en compte | Prometheus → Alerts |
| Exercice d'incident | `make slo-drill` provoque un vrai incident et vérifie que la page arrive | Alertmanager |
| Configuration sûre | un schéma JSON rejette les erreurs avant le déploiement | `helm install` échoue |
| Identifiants hors du code | Secrets par composant en local ; Workload Identity sur AKS, sans aucun secret | `kubectl get secret` |
| Conteneur durci | pas de root, système de fichiers en lecture seule, aucune capacité Linux | `kubectl get pod -o yaml` |

### 1.2 Ce que fait l'équipe de développement et ce que fait la plateforme

```mermaid
flowchart LR
  subgraph dev["Équipe de développement"]
    code["Code Spring Boot<br/>(sans télémétrie ni identifiants)"]
    df["Dockerfile"]
    vals["values.yaml<br/>(5 à 15 lignes)"]
  end
  subgraph plat["Équipe plateforme"]
    chart["chart java-service<br/>+ schéma"]
    tf["Terraform<br/>(SQL, Event Hubs, Blob,<br/>identités)"]
    obs["Observabilité<br/>+ SLO + tableau de bord"]
  end
  code --> df
  df --> img["image"]
  img --> chart
  vals --> chart
  tf --> chart
  chart --> pod["pod avec agent,<br/>identifiants et sondes"]
  pod --> obs
```

### 1.3 Ce qui a été testé et ce qui ne l'a pas été

- **Testé pour de vrai :** tout l'environnement local, de bout en bout (12 vérifications de `make smoke` et les
  deux exercices d'incident), depuis zéro avec `make down && make up`.
- **Seulement simulé :** le mode Azure réel (`target = "azure"`). Il est validé avec un fournisseur Terraform
  simulé (`terraform test`) et en générant le chart en mode Workload Identity. **Il n'a jamais été exécuté sur un
  abonnement Azure :** ni l'échange de jetons ni les utilisateurs SQL n'ont été testés.

---

## 2. Notions pour débutants

Si un terme de ce document ne vous dit rien, il est ici. Les termes sont regroupés par thème.

### 2.1 Conteneurs et Kubernetes

| Terme | Explication simple |
|---|---|
| Image | modèle en lecture seule avec un programme et tout ce dont il a besoin (système de base, JVM, `.jar`) |
| Conteneur | une image en exécution, isolée du reste du système (Docker l'exécute) |
| Docker Compose | outil pour démarrer plusieurs conteneurs décrits dans un YAML (`compose.yaml`) |
| Kubernetes | système qui démarre, surveille et redémarre des conteneurs sur un groupe de machines |
| minikube | un Kubernetes à une seule machine pour le développement ; ici, il joue le rôle d'AKS |
| Profil minikube | un cluster minikube nommé ; il peut y en avoir plusieurs sur la même machine |
| Pod | l'unité de Kubernetes : un ou plusieurs conteneurs qui partagent réseau et volumes |
| initContainer | conteneur qui s'exécute et se termine **avant** le démarrage de l'application |
| Deployment | objet qui maintient N copies identiques d'un pod et gère les mises à jour |
| Service | nom DNS stable et répartiteur interne devant les pods (`<svc>.<ns>.svc.cluster.local`) |
| Namespace | dossier logique dans le cluster pour séparer les choses |
| Secret | objet Kubernetes pour stocker des données sensibles (encodées en base64, non chiffrées par défaut) |
| ConfigMap | comme un Secret mais pour des données non sensibles ; ici, il porte le tableau de bord Grafana |
| ServiceAccount | l'identité d'un pod dans Kubernetes ; sur AKS, aussi la base de Workload Identity |
| Jeton projeté | jeton d'un ServiceAccount que Kubernetes monte dans le pod, signé pour une audience précise |
| Webhook de mutation | service que Kubernetes appelle à la création d'un pod et qui peut le modifier (variables, volumes) |
| Downward API | moyen pour un pod de lire ses propres données (nom, namespace, nœud) en variables d'environnement |
| Sonde (probe) | requête périodique de Kubernetes au conteneur : *startup* (a-t-il démarré ?), *liveness* (est-il vivant ?), *readiness* (peut-il recevoir du trafic ?) |
| `emptyDir` | volume vide qui vit aussi longtemps que le pod |
| `securityContext` | restrictions de sécurité du pod ou du conteneur (utilisateur, capacités, etc.) |
| `port-forward` | tunnel temporaire d'un port de votre machine vers un Service ou un pod du cluster |
| Contexte `kubectl` | le cluster auquel parle `kubectl` ; minikube en crée un au nom du profil |

### 2.2 Helm

| Terme | Explication simple |
|---|---|
| Helm | gestionnaire de paquets de Kubernetes |
| Chart | modèle paramétrable de manifestes Kubernetes |
| Release | une installation précise d'un chart, avec un nom (`orders-service`) |
| Values | les paramètres du chart ; `values.yaml` porte les valeurs par défaut et `-f fichier` les remplace |
| `values.schema.json` | schéma JSON que Helm vérifie **avant** le rendu ; en cas d'échec, rien n'est installé |
| Modèle / `_helpers.tpl` | fichiers en syntaxe Go template (`{{ ... }}`) ; les helpers sont des fonctions réutilisables |
| `helm template` | génère le YAML du chart sans toucher au cluster (utile pour apprendre et pour les tests) |
| `helm upgrade --install` | installe s'il n'existe pas, met à jour sinon : idempotent |
| `NOTES.txt` | texte que Helm affiche à la fin de l'installation |

### 2.3 Infrastructure et Azure

| Terme | Explication simple |
|---|---|
| Terraform | décrit l'infrastructure dans des fichiers `.tf` et la crée, la modifie ou la supprime |
| Fournisseur (provider) | plugin Terraform pour parler à une API (ici `azurerm` et `random`) |
| État Terraform | fichier (`terraform.tfstate`) où Terraform note ce qu'il a créé |
| `terraform_data` + `local-exec` | ressource qui exécute une commande shell ; ici `curl`, `docker exec` et `sqlcmd` |
| `terraform test` | tests écrits en `.tftest.hcl` ; ici, ils font un `plan` avec un fournisseur simulé |
| Émulateur | programme qui se comporte comme un service cloud, mais en local |
| Floci-AZ | émulateur d'Azure qui, pour SQL et Event Hubs, démarre de vrais conteneurs (SQL Server, Artemis) |
| Abonnement | le compte de facturation Azure ; toute ressource y appartient |
| Groupe de ressources | dossier de ressources Azure (`rg-...`) |
| ARM | *Azure Resource Manager* : l'API qui crée et décrit les ressources ; celle que parle le fournisseur `azurerm` |
| Plan de données | l'API pour **utiliser** une ressource (lire un blob, envoyer un événement), distincte d'ARM |
| Entra ID | l'annuaire d'identités d'Azure (anciennement « Azure AD ») ; délivre des jetons OAuth |
| Identité managée affectée par l'utilisateur | identité Entra ID sans mot de passe créée comme une ressource ; ici, une par service |
| Client ID / principal ID | l'ID d'application de l'identité (utilisé par le pod) / l'ID auquel on attribue des rôles |
| Identifiant fédéré | règle Entra ID : « accepte les jetons de cet émetteur OIDC avec ce *subject* pour cette identité » |
| OIDC / émetteur (*issuer*) | standard d'identité ; le cluster AKS signe des jetons qu'Entra ID peut vérifier avec ses clés publiques |
| Workload Identity | mécanisme d'AKS : le pod échange le jeton de son ServiceAccount contre un jeton Entra ID de son identité |
| Rôle RBAC | ensemble nommé de permissions (*Azure Event Hubs Data Sender*) |
| Attribution de rôle / scope | « cette identité a ce rôle sur cette ressource » ; le *scope* est la ressource (plus il est petit, mieux c'est) |
| SAS / Shared Key | clés partagées d'Event Hubs / d'un compte de stockage ; désactivées sur Azure réel |
| `DefaultAzureCredential` | chaîne de méthodes d'authentification du SDK Azure ; sur AKS, elle trouve le jeton Workload Identity |
| AC / TLS | autorité de certification / chiffrement ; Floci-AZ utilise sa propre AC, que Terraform doit approuver |

### 2.4 Event Hubs

| Terme | Explication simple |
|---|---|
| Event Hubs | service Azure pour recevoir et distribuer des événements dans l'ordre, proche de Kafka |
| Namespace | le conteneur des event hubs, avec son propre nom DNS (`<ns>.servicebus.windows.net`) |
| Event hub | canal nommé où l'on publie des événements (ici `orders`), comme un topic Kafka |
| Partition | morceau d'un event hub ; le parallélisme maximal d'un consommateur est le nombre de partitions (ici 4) |
| Consumer group | vue indépendante d'un event hub pour un consommateur ; chaque service consommateur a le sien |
| `$Default` | le consumer group qui existe toujours ; personne ne l'utilise pour consommer dans cette PoC |
| AMQP | le protocole des clients Event Hubs (port 5672, ou 5671 avec TLS) |
| Artemis | broker AMQP d'Apache ; Floci-AZ l'utilise pour émuler Event Hubs |
| `EventProcessorClient` | client du SDK qui répartit les partitions entre les réplicas et enregistre leur position |
| Checkpoint | la position du dernier événement traité dans une partition, enregistrée dans Blob |
| Propriété (*ownership*) | quel réplica traite quelle partition ; également enregistrée dans Blob |
| Magasin de checkpoints | conteneur Blob Storage où l'`EventProcessorClient` enregistre propriété et checkpoints |
| Spring Cloud Azure | bibliothèques qui créent les clients Azure à partir de propriétés Spring |

### 2.5 Observabilité

| Terme | Explication simple |
|---|---|
| Télémétrie | données qu'un programme émet sur lui-même : traces, métriques et logs |
| OpenTelemetry (OTel) | standard ouvert pour émettre de la télémétrie |
| Agent Java OTel | `.jar` qui, avec `-javaagent`, modifie le bytecode au chargement pour mesurer HTTP, JDBC, le SDK Azure, etc. |
| OTLP | le protocole d'OpenTelemetry (ports 4317 gRPC et 4318 HTTP) |
| Collecteur OTel | service qui reçoit, transforme et réexpédie la télémétrie (*receivers → processors → exporters*) |
| Trace / span | le parcours d'une requête ; chaque étape est un *span* avec début, durée et statut |
| Contexte de trace | `trace_id` + `span_id` qui voyagent entre services (format W3C `traceparent`) |
| Type de span (*kind*) | `SERVER`, `CLIENT`, `PRODUCER`, `CONSUMER` ou `INTERNAL` |
| Attributs de ressource | étiquettes qui décrivent l'émetteur (`service.name`, `k8s.pod.name`...) |
| Échantillonnage (*sampling*) | ne garder qu'une fraction des traces ; ici, toutes sont gardées (100 %) |
| Compteur / histogramme | métrique qui ne fait que croître / métrique qui répartit les valeurs en seaux (*buckets*) |
| Bucket `le="0.5"` | combien d'observations ont été **inférieures ou égales** à 0,5 s |
| Exemplar | un `trace_id` attaché à un point de métrique : permet de sauter du graphique à la trace |
| Prometheus | base de métriques et moteur de règles et d'alertes |
| PromQL | langage de requête de Prometheus |
| `rate(x[5m])` | vitesse moyenne de croissance d'un compteur sur les 5 dernières minutes, par seconde |
| Règle d'enregistrement | requête que Prometheus calcule périodiquement et enregistre comme nouvelle série |
| Règle d'alerte | requête qui, si elle renvoie des résultats, déclenche une alerte |
| Alertmanager | reçoit les alertes de Prometheus, les regroupe et les envoie au bon destinataire |
| Tempo | base de traces ; requêtes en TraceQL |
| Span metrics | métriques que Tempo calcule à partir des spans (appels, erreurs, durée) |
| Loki | base de logs ; requêtes en LogQL |
| Métadonnées structurées | paires clé-valeur d'une ligne de log dans Loki qui ne sont pas des étiquettes (ici `trace_id`) |
| Grafana | interface pour voir et croiser métriques, traces et logs |
| RED | **R**ate (trafic), **E**rrors (erreurs), **D**uration (durée) : les trois graphiques de base d'un service |

### 2.6 Fiabilité (SRE)

| Terme | Explication simple |
|---|---|
| SLI | indicateur : proportion d'événements bons (p. ex. requêtes sans 5xx / toutes les requêtes) |
| SLO | objectif pour cet indicateur sur une période (p. ex. 99,5 % sur 30 jours) |
| Budget d'erreur | ce que le SLO autorise à échouer : `1 − objectif` (0,5 % des événements) |
| Burn rate | vitesse à laquelle ce budget est consommé ; 1 = épuisé exactement en 30 jours |
| Fenêtre longue / courte | périodes sur lesquelles on calcule le burn rate ; l'alerte exige les deux |
| Page | alerte qui réveille la personne d'astreinte : agir maintenant |
| Ticket | alerte qui ne réveille personne : corriger cette semaine |
| Runbook | procédure écrite pour répondre à une alerte |
| Silence | règle temporaire d'Alertmanager qui fait taire des alertes pendant une maintenance |
| Exercice (*drill*) | incident provoqué exprès pour vérifier que les alertes fonctionnent |

---

## 3. Architecture

### 3.1 Vue d'ensemble (local)

```mermaid
flowchart TB
  subgraph host["Votre machine"]
    tf["Terraform"]
    subgraph docker["Docker"]
      floci["Floci-AZ :4577<br/>ARM + Blob"]
      sql[("SQL Server :1433<br/>floci-az-sql-...")]
      eh[["Event Hubs = Artemis :5672<br/>floci-az-artemis-..."]]
    end
    subgraph mk["minikube, profil golden-path"]
      subgraph ns1["namespace orders"]
        orders["orders-service"]
      end
      subgraph ns2["namespace shipping"]
        ship["shipping-service"]
      end
      subgraph obs["namespace observability"]
        col["OTel Collector"]
        tempo["Tempo"]
        prom["Prometheus"]
        loki["Loki"]
        graf["Grafana"]
        am["Alertmanager"]
      end
    end
  end
  tf -- "ARM (HTTPS)" --> floci
  floci -- démarre --> sql
  floci -- démarre --> eh
  orders -- JDBC --> sql
  orders -- "AMQP send" --> eh
  eh -- "AMQP receive<br/>consumer group shipping" --> ship
  ship -- "checkpoints (Blob)" --> floci
  orders -- OTLP --> col
  ship -- OTLP --> col
  col --> tempo
  col --> prom
  col --> loki
  tempo -- "span metrics" --> prom
  prom --> am
  graf --> prom
  graf --> tempo
  graf --> loki
```

### 3.2 Réseaux : qui atteint qui et pourquoi

Il y a **deux mondes réseau** distincts, et l'astuce de la PoC est de les relier :

| Réseau | Qui y vit | Comment on les nomme |
|---|---|---|
| Docker de votre machine | Floci-AZ et les conteneurs qu'il crée (SQL Server, Artemis) | ports publiés sur l'hôte |
| Réseau interne de minikube | tous les pods | DNS Kubernetes (`svc.cluster.local`) |
| Votre machine (hôte) | Terraform, `kubectl`, `curl` | `localhost` |

- Les **pods** ne voient pas le réseau Docker. Ils atteignent la machine hôte par le nom spécial
  `host.minikube.internal`, que minikube résout vers l'IP de l'hôte. C'est pourquoi SQL Server (`1433`),
  Artemis (`5672`) et le Blob de Floci-AZ (`4577`) sont publiés sur l'hôte, et que les Secrets utilisent ce nom
  (variable Terraform `data_plane_host`).
- **Terraform** tourne sur votre machine et parle à l'API ARM de Floci-AZ via `https://localhost:4577`. HTTP et
  HTTPS partagent ce port : Terraform utilise HTTPS (le fournisseur l'exige), les pods utilisent HTTP pour le
  Blob.
- Terraform utilise aussi `curl` (créer le namespace Event Hubs, §7.3) et `docker exec` (créer la base de données
  dans SQL Server) : il n'a pas besoin de réseau vers les conteneurs de données.

**Vérifiez :**

```bash
docker ps --format '{{.Names}}\t{{.Ports}}'                  # floci-az, floci-az-sql-..., floci-az-artemis-...
minikube -p golden-path ssh -- grep host.minikube.internal /etc/hosts
```

### 3.3 Parcours d'une requête

```mermaid
sequenceDiagram
  participant U as Utilisateur
  participant O as orders-service
  participant DB as Azure SQL
  participant EH as Event Hubs
  participant S as shipping-service
  participant B as Blob (checkpoints)
  U->>O: GET /order
  O->>DB: SELECT CONVERT(varchar, SYSDATETIME())
  O->>EH: envoie "order <heure>" à l'event hub orders
  EH-->>O: accusé de réception
  O-->>U: ok <heure>
  EH->>S: livre l'événement (consumer group shipping)
  S->>S: log "order shipped"
  S->>B: checkpoint de la partition
```

Tout ce parcours apparaît comme **une seule trace** dans Tempo : `GET /order` → la requête SQL → `send orders` →
`process orders` → `checkpoint orders`.

### 3.4 Comment tout cela devient une seule trace

C'est la pièce la plus « magique » de la PoC ; il vaut la peine de la comprendre pas à pas. L'agent Java
OpenTelemetry instrumente Spring MVC et JDBC, et se branche sur l'instrumentation fournie par le SDK Azure
lui-même (azure-core) :

```mermaid
sequenceDiagram
  participant U as curl
  participant O as orders-service (agent)
  participant EH as Event Hubs
  participant S as shipping-service (agent)
  U->>O: GET /order (sans contexte)
  Note over O: span SERVER "GET /order"<br/>nouveau trace_id = T
  O->>O: span CLIENT de la requête SQL, parent = GET /order
  O->>EH: span PRODUCER "send orders"<br/>le contexte de T voyage dans les propriétés de l'événement
  EH->>S: événement avec son contexte
  Note over S: le SDK lit le contexte :<br/>span CONSUMER "process orders"<br/>même trace_id = T
  S->>S: log "order shipped" avec trace_id = T
  S->>S: span "checkpoint orders"
```

1. La requête HTTP arrive sans contexte : l'agent crée un nouveau `trace_id` et le span `GET /order`.
2. L'appel JDBC crée un span enfant (la requête SQL).
3. À l'envoi de l'événement, le SDK Azure crée un span *producer* et **enregistre le contexte de trace dans les
   propriétés de l'événement**.
4. Dans `shipping-service`, l'`EventProcessorClient` lit ce contexte et crée le span *consumer*
   `process orders` en continuation : même `trace_id`.
5. Les logs écrits pendant un span portent `trace_id` et `span_id` : Grafana peut donc sauter de la trace à ses
   logs.

**Différence importante avec Kafka.** Ici le consommateur **intercepte** les exceptions (si l'une s'échappait, le
SDK fermerait la partition, §10.2). Comme rien ne s'échappe, personne ne marquerait le span en échec :
l'application le fait elle-même avec `Span.current().setStatus(StatusCode.ERROR, ...)`. C'est la seule ligne de
télémétrie que demande le golden path, et c'est ce que compte le SLO `events-availability` (§12).

**Vérifiez :** dans Grafana → Explore → Tempo, la requête
`{name="GET /order"} >> {resource.service.name="shipping-service"}` renvoie des traces qui commencent dans
`orders-service` et continuent dans `shipping-service`. L'opérateur `>>` signifie « descendant de ».

### 3.5 Choix de conception

| Choix | Alternative | Raison |
|---|---|---|
| Agent par initContainer | agent dans l'image | la plateforme met l'agent à jour sans reconstruire les applications |
| `JAVA_TOOL_OPTIONS` | modifier l'`ENTRYPOINT` de l'image | la JVM lit la variable seule : cela marche pour toute image Java |
| Spring Cloud Azure construit les clients | `connectionString(...)` dans le code | le même jar fonctionne avec des Secrets en local et Workload Identity sur AKS |
| Un collecteur OTLP unique | chaque application envoie à chaque backend | changer de backend ne touche pas les équipes |
| Prometheus avec récepteur OTLP | exportateur Prometheus dans chaque pod + *scrape* | aucune configuration par service, et les métriques arrivent avec les attributs de ressource |
| Métriques des consommateurs issues des spans (Tempo) | métriques du SDK | le span `process` porte le vrai statut d'erreur du traitement |
| Un consumer group par consommateur, en minuscules | `$Default` | isolement entre consommateurs ; et l'émulateur est sensible à la casse (§17) |
| Checkpoints dans Blob | pas de magasin de checkpoints | un consommateur redémarré ou mis à l'échelle reprend là où il s'était arrêté et se répartit les partitions |
| Secrets par composant (`sql`, `eventhubs`, `checkpoints`) | un Secret avec tout | moindre privilège : le consommateur n'a pas d'identifiants SQL |
| Une identité managée par service | une identité partagée | chaque service ne reçoit que ses rôles, avec le plus petit scope |
| SID SQL calculé à partir du client ID | chercher l'identité dans Microsoft Graph | le serveur SQL n'a besoin d'aucune permission Graph |
| SLO générés par un script | règles écrites à la main | 4 SLO × 7 fenêtres × 2 règles + 4 objectifs = 60 règles d'enregistrement : à la main, les erreurs arrivent vite |
| `terraform test` en `plan` avec fournisseur simulé | tester contre Azure | valide le mode Azure en CI sans abonnement ni coût |

---

## 4. Structure du dépôt, fichier par fichier

```text
.
├── Makefile                          # une cible par étape (§6)
├── README.md                         # résumé en anglais
├── LICENSE                           # MIT
├── .gitignore                        # exclut l'état Terraform, les .tfvars, l'AC, target/, .idea/
├── .gitattributes                    # marque des dossiers comme "vendored" pour les statistiques GitHub
├── .github/workflows/ci.yml          # intégration continue (§14.5)
├── infra/
│   ├── floci/
│   │   ├── compose.yaml              # l'émulateur Azure (§7.1)
│   │   └── trust-ca.sh               # fait approuver l'AC de l'émulateur par Terraform (§7.2)
│   └── terraform/
│       ├── infra-floci.tf            # Event Hubs, Blob, SQL ; local et Azure (§7.3)
│       ├── workload-identity.tf      # identités, identifiants fédérés, rôles, utilisateurs SQL (§8)
│       ├── create-k8s-secrets.sh     # sorties Terraform → Secrets (§7.6)
│       ├── .terraform.lock.hcl       # versions exactes des fournisseurs
│       └── tests/workload_identity.tftest.hcl   # tests du mode Azure (§14.1)
├── charts/java-service/
│   ├── Chart.yaml                    # nom et version du chart (0.2.0)
│   ├── values.yaml                   # valeurs par défaut, commentées (§13.3)
│   ├── values.schema.json            # garde-fous (§9.7)
│   ├── templates/
│   │   ├── _helpers.tpl              # noms, étiquettes, JAVA_TOOL_OPTIONS, attributs OTel
│   │   ├── deployment.yaml           # le pod : agent, variables, sondes, sécurité
│   │   ├── service.yaml              # Service ClusterIP
│   │   ├── serviceaccount.yaml       # uniquement avec Workload Identity
│   │   └── NOTES.txt                 # message après installation
│   └── examples/                     # LA SEULE CHOSE qu'écrit une équipe
│       ├── orders-service-local.yaml
│       └── shipping-service-local.yaml
├── examples/                         # deux applications d'exemple (§10)
│   ├── orders-service/               # pom.xml, Dockerfile, App.java (producteur)
│   └── shipping-service/             # pom.xml, Dockerfile, App.java (consommateur)
├── platform/observability/
│   ├── install.sh                    # installe toute la pile (§11.2)
│   ├── *-values.yaml                 # configuration de chaque composant
│   ├── prometheus-slo-values.yaml    # GÉNÉRÉ par slo/generate.py
│   ├── dashboards/java-service-red.json   # tableau de bord RED en tant que code
│   └── slo/
│       ├── generate.py               # définit les SLO et génère les règles (§12.6)
│       ├── rules.yaml                # GÉNÉRÉ : règles au format Prometheus
│       └── rules.test.yaml           # tests unitaires des règles
├── scripts/
│   ├── smoke-test.sh                 # 12 vérifications de bout en bout
│   ├── test-chart.sh                 # 32 tests statiques du chart
│   └── slo-drill.sh                  # exercices d'incident
└── docs/
    ├── informe-poc.es.md             # version espagnole
    ├── rapport-poc.fr.md             # ce document
    └── runbooks/slo-burn.md          # que faire quand une alerte de SLO se déclenche
```

| Chemin | Responsable | Quand on le modifie |
|---|---|---|
| `charts/java-service/examples/*.yaml` | **équipe du service** | à la création ou à la modification d'un service |
| `examples/` | équipe du service (ici, exemple) | quand le code change |
| tout le reste | plateforme | quand la plateforme change pour tous |

`.gitignore` exclut l'état Terraform parce qu'il **contient des secrets** (mot de passe de l'administrateur SQL et
chaînes de connexion de l'émulateur), ainsi que `.floci/` (l'AC téléchargée) et `infra/floci/data/` (données de
l'émulateur). `.terraform.lock.hcl` est versionné : il fixe l'empreinte exacte des fournisseurs pour que tout le
monde utilise le même binaire.

---

## 5. Mise en route pas à pas

### 5.0 Prérequis

Il faut `docker` (avec `docker compose`), `minikube`, `kubectl`, `helm` 3, `terraform` (1.6 ou plus) et `curl`.
`make test` demande aussi `python3` ; le mode Azure, `jq`, `az` et `sqlcmd` (go-sqlcmd).

Sur Fedora :

```bash
sudo dnf install helm jq make
sudo dnf install dnf-plugins-core
sudo dnf config-manager addrepo --from-repofile=https://rpm.releases.hashicorp.com/fedora/hashicorp.repo
sudo dnf install terraform
```

| Ressource | Nécessaire | Pourquoi |
|---|---|---|
| Port `4577` | libre | API ARM et Blob de Floci-AZ |
| Port `1433` | libre | SQL Server pour les pods |
| Ports `5671` et `5672` | libres | broker AMQP (Artemis) d'Event Hubs |
| CPU / RAM | 6 CPU et 8 Go pour minikube, plus les conteneurs de l'émulateur | la pile d'observabilité est la plus gourmande |
| Internet | la première fois | téléchargement des images, charts et dépendances Maven |

La PoC a été testée avec Terraform 1.17.3 et Helm 3.17.3.

**Vérifiez :** `make tools` ne doit afficher aucun `missing`. Pour savoir si un port est occupé :
`ss -ltnp | grep -E ':(4577|1433|5671|5672) '`.

### 5.1 Tout d'un coup

```bash
make up     # crée tout et lance les vérifications (environ 6 minutes la première fois)
make down   # supprime tout
```

`make up` exécute dans l'ordre `tools cluster azure observability app smoke`. On peut le relancer après un
échec : chaque étape est idempotente (ce qui existe n'est pas recréé ; environ 20 secondes si tout tourne).

```mermaid
flowchart LR
  tools --> cluster --> azure --> observability --> app --> smoke
```

### 5.2 Étape 1 : le cluster

```bash
make cluster
```

**Ce qui se passe :** si le profil `golden-path` tourne déjà, seul le contexte `kubectl` change (relancer
`minikube start` redémarrerait tous les pods). Sinon : `minikube start -p golden-path --cpus 6 --memory 8g`.

**Vérifiez :** `kubectl config current-context` renvoie `golden-path` et `kubectl get nodes` montre un nœud
`Ready`.

### 5.3 Étapes 2 et 3 : « Azure » en local

```bash
make azure
```

**Ce qui se passe :**

1. `docker compose -f infra/floci/compose.yaml up -d` démarre Floci-AZ.
2. `./infra/floci/trust-ca.sh` télécharge l'AC de l'émulateur (en réessayant jusqu'à ce qu'il réponde) et crée
   `.floci/ca-bundle.pem` : les AC du système plus celle de Floci-AZ.
3. `terraform init` et `terraform apply`, avec `SSL_CERT_FILE` pointant vers ce bundle. Terraform crée le groupe
   de ressources, le namespace Event Hubs (Floci-AZ démarre Artemis), le compte de stockage et le conteneur de
   checkpoints, le serveur SQL et sa base (Floci-AZ démarre SQL Server), la base et le login dans SQL Server, et
   les identités Workload Identity avec leurs identifiants fédérés et leurs rôles.

Résultat attendu : `Apply complete! Resources: 16 added`.

**Vérifiez :**

```bash
docker ps --format '{{.Names}}'                   # floci-az, floci-az-sql-..., floci-az-artemis-...
terraform -chdir=infra/terraform output           # sorties (les sensibles restent masquées)
terraform -chdir=infra/terraform state list       # les 16 ressources
```

Pour lancer Terraform à la main dans un autre terminal, exportez d'abord
`SSL_CERT_FILE=$PWD/.floci/ca-bundle.pem`.

### 5.4 Étape 4 : observabilité

```bash
make observability
```

**Ce qui se passe :**

1. `install.sh` ajoute quatre dépôts Helm et installe, en versions figées : Prometheus (+ Alertmanager et
   kube-state-metrics), Loki, Tempo, le ConfigMap du tableau de bord, Grafana et le collecteur OTel.
2. Attend que tous les Deployments et StatefulSets soient déployés et que tous les pods soient `Ready`
   (jusqu'à 10 minutes par attente).

**Vérifiez :** `kubectl -n observability get pods` : tous `Running` et `READY` complet.
`helm -n observability list` montre les cinq releases.

### 5.5 Étapes 5 et 6 : les applications

```bash
make app
```

**Ce qui se passe**, pour chaque service de la liste `SERVICES` du `Makefile` :

1. Lit `image.repository` et `image.tag` dans le fichier de valeurs du service (une seule source de vérité).
2. `minikube image build` construit l'image **dans** minikube : pas besoin de registre.
3. `create-k8s-secrets.sh` crée le namespace et les Secrets dont ce service a besoin (et rien de plus).
4. `helm upgrade --install` déploie le chart avec son fichier de valeurs.

**Vérifiez :**

```bash
kubectl get pods -A -l app.kubernetes.io/part-of=golden-path-java   # les pods des deux services
kubectl get secrets -n orders; kubectl get secrets -n shipping       # sql+eventhubs / eventhubs+checkpoints
helm -n orders get notes orders-service                              # le message de NOTES.txt
```

### 5.6 Étape 7 : vérifier

```bash
make smoke      # 12 vérifications de bout en bout
```

Chaque ligne doit commencer par `PASS`. Les vérifications sont réessayées pendant environ 2 minutes : les
données mettent du temps à arriver (l'agent exporte les métriques toutes les 30 s, Tempo regroupe les traces,
etc.). Le détail de chaque vérification est au §14.3.

### 5.7 Regarder les données

```bash
kubectl -n observability port-forward svc/grafana 3000:80        # http://localhost:3000  admin/admin
kubectl -n orders port-forward svc/orders-service-java-service 8080:80
for i in $(seq 20); do curl -s http://localhost:8080/order; echo; done
```

(Chaque `port-forward` occupe son terminal : utilisez des terminaux différents.)

| Où dans Grafana | Requête | Ce qu'on voit |
|---|---|---|
| Dashboards → Golden Path → Java service · RED | choisir le service | trafic, erreurs et durée |
| Explore → Tempo | `{resource.service.name="orders-service"}` | la requête avec son span SQL et son span Event Hubs |
| Explore → Tempo | `{name="GET /order"} >> {resource.service.name="shipping-service"}` | la même trace poursuivie dans le consommateur |
| Explore → Prometheus | `slo:sli_error:ratio_rate5m` | proportion d'erreurs de chaque SLO |
| Explore → Loki | `{service_name=~"orders-service\|shipping-service"}` | logs des deux services |
| Explore → Loki | `{service_name="orders-service"} \| trace_id="<id>"` | logs d'une trace précise |
| Alerting → Active notifications (Alertmanager `Alertmanager`) | | alertes actives et leur destinataire |

Autres ports utiles :

```bash
kubectl -n observability port-forward svc/prometheus-server 9090:80            # http://localhost:9090
kubectl -n observability port-forward svc/prometheus-alertmanager 9093:9093    # http://localhost:9093
```

### 5.8 Détruire

```bash
make down
```

Supprime le cluster minikube, Floci-AZ, les conteneurs qu'il a créés (`floci-az-*`) et l'état Terraform.
Conserve `.floci/` et `infra/floci/data/` (l'AC). Détail au §6.3.

**Important :** Floci-AZ garde ses ressources en mémoire et la base de SQL Server ne survit pas à un redémarrage
de son conteneur. Après un redémarrage de l'émulateur ou de la machine : `make down && make up`.

---

## 6. Le Makefile de l'intérieur

Le `Makefile` est l'interface de tout le projet. Le lire est la meilleure façon de comprendre l'ordre des choses.

### 6.1 En-tête

```make
SHELL := bash
.SHELLFLAGS := -euo pipefail -c
.DEFAULT_GOAL := help
```

- Chaque recette s'exécute avec `bash -euo pipefail` : arrêt à la première erreur (`-e`), échec sur une
  variable non définie (`-u`) et un pipeline échoue si l'une de ses commandes échoue (`pipefail`).
- `make` sans argument affiche l'aide.
- `make help` cherche les lignes avec `## ` et les met en forme : c'est pourquoi chaque cible a un commentaire
  `## ...`.

### 6.2 La liste des services

```make
SERVICES := orders-service:orders:sql,eventhubs \
            shipping-service:shipping:eventhubs,checkpoints
```

Format `<release>:<namespace>:<composants>`. Le producteur passe en premier. Les composants disent quels Secrets
crée `create-k8s-secrets.sh` (§7.6).

### 6.3 Cibles

| Cible | Commandes clés | Détails à remarquer |
|---|---|---|
| `tools` | `command -v` par outil et `docker compose version` | vérifie `docker minikube kubectl helm terraform curl` ; accumule les manquants et échoue à la fin |
| `cluster` | `minikube status` → `minikube start` ou `kubectl config use-context` | évite de redémarrer un cluster qui tourne |
| `azure` | `compose up -d`, `trust-ca.sh`, `terraform init`, `terraform apply -auto-approve` | `SSL_CERT_FILE=$(CA_BUNDLE)` sur chaque commande Terraform ; `-input=false` pour ne jamais poser de question |
| `observability` | `install.sh`, `rollout status`, `wait --for=condition=Ready` | |
| `app` | `sed` pour lire dépôt et tag, `minikube image build`, Secrets, `helm upgrade --install` | `IFS=: read` sépare les trois champs de chaque service |
| `smoke` | `scripts/smoke-test.sh` | |
| `test` | `test-chart.sh`, `terraform test`, `generate.py --check`, `promtool test rules` | pas besoin de cluster ; `:Z` sur le volume est pour SELinux |
| `slo-drill` | `scripts/slo-drill.sh $(MODE)` | `$(or $(MODE),http)` : `http` par défaut |
| `down` | voir ci-dessous | le `-` devant une commande ignore son erreur |

`make down` en détail :

1. `minikube delete -p golden-path`.
2. `docker compose down` : arrête et supprime Floci-AZ.
3. `docker ps -aq --filter name=floci-az- | xargs -r docker rm -f` : supprime les conteneurs créés par Floci-AZ
   (SQL Server, Artemis). `xargs -r` ne fait rien si la liste est vide.
4. Supprime l'état Terraform, car les ressources qu'il décrivait n'existent plus.

---

## 7. Infrastructure : Floci-AZ et Terraform

### 7.1 Floci-AZ (`infra/floci/compose.yaml`)

```yaml
services:
  floci-az:
    image: floci/floci-az:0.18.0
    container_name: floci-az
    ports:
      - "4577:4577"     # ARM (HTTP et HTTPS partagent le port) + AC sur /_floci/tls-cert
```

| Réglage | Valeur | À quoi il sert |
|---|---|---|
| `FLOCI_AZ_TLS_ENABLED` | `true` | le fournisseur `azurerm` exige TLS et valide la chaîne de certificats |
| `FLOCI_AZ_SERVICES_EVENT_HUB_ENTITIES` | `orders:4` | event hub `orders` avec 4 partitions (impossible à créer via ARM dans l'émulateur) |
| `FLOCI_AZ_SERVICES_EVENT_HUB_CONSUMER_GROUPS` | `shipping` | consumer group du consommateur, **en minuscules** (§17) |
| `FLOCI_AZ_SERVICES_SQL_PROVIDER` | `managed` | vrai SQL Server dans un conteneur (sinon, seulement des métadonnées) |
| `FLOCI_AZ_SERVICES_SQL_ACCEPT_EULA` | `Y` | licence de l'image SQL Server |
| `FLOCI_AZ_DOCKER_ENDPOINT_MODE` | `published` | publie sur l'hôte les ports des conteneurs créés |
| `FLOCI_AZ_SERVICES_SQL_DEFAULT_PORT` | `1433` | port fixe (dynamique par défaut) pour que les pods le connaissent |
| `/var/run/docker.sock` | | Floci-AZ crée des conteneurs en parlant au Docker de votre machine |
| `./data:/app/data:Z` | | conserve l'AC entre les redémarrages (sinon elle serait régénérée) |
| `security_opt: label=disable` | | nécessaire avec SELinux (Fedora) pour utiliser `docker.sock` |

**Ne publiez pas le port 5672 sur le conteneur Floci-AZ :** le broker Artemis que démarre Floci-AZ en a besoin.

### 7.2 L'AC de l'émulateur (`infra/floci/trust-ca.sh`)

Terraform (écrit en Go) n'accepte que des serveurs TLS signés par une AC approuvée. Le script propose deux
manières :

| Manière | Ce qu'elle fait | Avantage |
|---|---|---|
| `./infra/floci/trust-ca.sh` (par défaut) | télécharge l'AC depuis `http://localhost:4577/_floci/tls-cert` et crée `.floci/ca-bundle.pem` = bundle du système + AC de Floci-AZ | sans `sudo` ; il faut exporter `SSL_CERT_FILE` |
| `./infra/floci/trust-ca.sh --system` | installe l'AC dans le magasin du système (Fedora/RHEL, Debian/Ubuntu, Alpine, openSUSE, macOS) | rien à exporter |

Le bundle part de celui du système pour que les AC publiques (registre Terraform) continuent de fonctionner. Le
`curl` réessaie 30 fois toutes les 2 s, car juste après `compose up` l'émulateur n'écoute pas encore.

### 7.3 Terraform (`infra/terraform/`)

Deux fichiers pour deux cibles, choisies par la variable `target` :

| Fichier / bloc | Contenu |
|---|---|
| `infra-floci.tf` : `terraform {}` | Terraform ≥ 1.6, fournisseurs `azurerm ~> 4.0` et `random ~> 3.6` |
| variables | chacune avec une description et, quand c'est utile, une `validation` (échouer tôt) |
| `locals` | `is_emulator`, suffixe aléatoire (les noms Azure sont globaux), étiquettes communes |
| `provider "azurerm"` | en local : « cloud personnalisé » avec `environment = "stack"` et `metadata_host = localhost:4577`, identifiants de développement de Floci-AZ (pas des secrets) |
| Event Hubs | namespace (API de l'émulateur en local, ARM sur Azure), event hub, consumer group |
| Magasin de checkpoints | compte de stockage et conteneur `eventhub-checkpoints` |
| Azure SQL | serveur logique, base `orders_service`, initialisation dans SQL Server (local), pare-feu (Azure) |
| sorties | exactement ce que consomme le chart en mode Secrets |
| `workload-identity.tf` | identités, identifiants fédérés, attributions de rôle, utilisateurs SQL, `helm_values` (§8) |

Différences selon la cible :

| Ressource / réglage | Local (`floci`) | Azure (`azure`) |
|---|---|---|
| Fournisseur | `environment = "stack"`, application de développement de Floci-AZ | `public`, `az login` ou OIDC du pipeline (`ARM_*`) |
| Namespace / event hub / consumer group | API de l'émulateur + `compose.yaml` | ressources ARM (Standard, TLS 1.2) |
| Clés SAS d'Event Hubs | sans objet (l'émulateur ne les vérifie pas) | **désactivées** (`local_authentication_enabled = false`) |
| Clé du compte de stockage | activée (le Blob de l'émulateur ne parle que Shared Key) | **désactivée**, OAuth par défaut |
| Azure SQL | login `sqladmin` avec mot de passe aléatoire + initialisation via `sqlcmd` | **Entra ID uniquement** ; administrateur = qui lance Terraform ; aucun mot de passe |
| Pare-feu SQL | non (dans l'émulateur, ce ne sont que des métadonnées) | `AllowAzureServices` et, si `sql_deployer_ip` est fourni, l'IP de qui déploie |
| Identités, identifiants fédérés, rôles | enregistrés dans Floci-AZ (non appliqués) | réels |
| Utilisateurs SQL par identité | non (le SQL Server de l'émulateur n'a pas d'Entra ID) | `CREATE USER ... WITH SID` avec go-sqlcmd |
| Sorties de chaînes de connexion et mot de passe | oui (pour les Secrets) | `null` |

#### Détails qui valent la peine d'être lus dans le code

**Le namespace Event Hubs en local.** Floci-AZ ne sert pas `Microsoft.EventHub` via ARM (il répond 404). La
ressource `terraform_data.floci_eventhub_namespace` le crée avec l'API propre à l'émulateur :

```bash
curl -X PUT http://localhost:4577/devstoreaccount1-eventhub/namespaces/emulatorNs1 -d '{}'
```

Floci-AZ démarre alors le broker AMQP (Artemis, port 5672). Les event hubs et les consumer groups ne se créent pas
par API : ils sont déclarés dans `compose.yaml`.

**La base de données dans SQL Server.** Floci-AZ enregistre le serveur et la base dans ARM, mais dans le vrai SQL
Server seul `sa` existe. `terraform_data.floci_sql_bootstrap` entre avec `docker exec` et exécute, de façon
idempotente :

```sql
IF DB_ID('orders_service') IS NULL CREATE DATABASE [orders_service];
IF SUSER_ID('sqladmin') IS NULL CREATE LOGIN [sqladmin] WITH PASSWORD = '<mot de passe aléatoire>';
EXEC('USE [orders_service]; IF USER_ID(''sqladmin'') IS NULL CREATE USER [sqladmin] FOR LOGIN [sqladmin];
      ALTER ROLE db_owner ADD MEMBER [sqladmin];');
```

Le mot de passe passe par des variables d'environnement (`SQLCMDPASSWORD`), pas par la ligne de commande. Si le
conteneur SQL est recréé : `terraform apply -replace='terraform_data.floci_sql_bootstrap[0]'`.

**Le mot de passe aléatoire** respecte la politique de complexité de SQL Server (2 majuscules, 2 minuscules,
2 chiffres, 2 symboles) ; sans cela, l'émulateur répond `400 PasswordNotComplex`.

**Le fournisseur et le plan de données.** Avec `features.storage.data_plane_available = false` en local,
`azurerm` n'essaie pas de lire les propriétés du Blob sur `<compte>.blob.core.windows.net` (Azure réel). Sur
Azure, `storage_use_azuread = true` lui fait utiliser Entra ID, puisque le compte n'a pas de clé.

**Noms.** Toutes les ressources portent le suffixe aléatoire de 5 caractères : `rg-orders-service-<suffixe>`,
`sql-orders-service-<suffixe>`, `st<service sans tirets><suffixe>` (compte de stockage : 3 à 24 minuscules et
chiffres), `id-<service>-<suffixe>` (identités).

Sorties :

| Sortie | Contenu | Utilisée par |
|---|---|---|
| `eventhub_connection_string` (sensible) | chaîne de l'émulateur (§7.5) ; `null` sur Azure | `create-k8s-secrets.sh` |
| `eventhub_namespace`, `eventhub_name`, `eventhub_consumer_group` | `emulatorNs1`, `orders`, `shipping` | information |
| `checkpoint_store_connection_string` (sensible), `_account_name`, `_endpoint`, `_container` | magasin de checkpoints | `create-k8s-secrets.sh` |
| `sql_jdbc_url`, `sql_username`, `sql_password` (sensible) | connexion avec utilisateur et mot de passe (local) | `create-k8s-secrets.sh` |
| `workload_identity_client_ids` | client ID de chaque identité | information |
| `helm_values` | valeurs du chart en mode Workload Identity, par service, sans secret | `helm -f` (§19.3) |

L'état local (`terraform.tfstate`) contient le mot de passe SQL et les clés de l'émulateur. Il est dans
`.gitignore`.

### 7.4 L'URL JDBC, paramètre par paramètre

Local (mode Secrets) :

```text
jdbc:sqlserver://host.minikube.internal:1433;databaseName=orders_service;encrypt=true;
  trustServerCertificate=true;loginTimeout=30;
```

Azure (mode Workload Identity, sortie `helm_values`) :

```text
jdbc:sqlserver://sql-orders-service-<suffixe>.database.windows.net:1433;databaseName=orders_service;
  encrypt=true;loginTimeout=30;authentication=ActiveDirectoryDefault;
```

| Partie | Signification |
|---|---|
| `jdbc:sqlserver://hôte:port` | pilote Microsoft (`mssql-jdbc`) |
| `databaseName` | la base de données du service |
| `encrypt=true` | TLS obligatoire |
| `trustServerCertificate=true` | **local uniquement** : accepte le certificat auto-signé du SQL Server de l'émulateur sans le vérifier |
| `loginTimeout=30` | secondes pour se connecter avant d'échouer |
| `authentication=ActiveDirectoryDefault` | **Azure uniquement** : ni utilisateur ni mot de passe ; le pilote demande un jeton Entra ID via `DefaultAzureCredential` |

En local, l'utilisateur et le mot de passe sont à part (`SPRING_DATASOURCE_USERNAME/PASSWORD`, depuis le Secret).

### 7.5 La chaîne de connexion Event Hubs (local uniquement)

```text
Endpoint=sb://host.minikube.internal:5672;SharedAccessKeyName=RootManageSharedAccessKey;
SharedAccessKey=devkey;UseDevelopmentEmulator=true;
```

| Partie | Signification |
|---|---|
| `Endpoint=sb://hôte:5672` | où se trouve le broker AMQP |
| `SharedAccessKeyName` / `SharedAccessKey` | clé SAS ; l'émulateur ne la vérifie pas (`devkey` n'est pas un secret) |
| `UseDevelopmentEmulator=true` | le SDK utilise AMQP sans TLS, comme avec l'émulateur officiel de Microsoft |

Celle du magasin de checkpoints suit la même idée : `DefaultEndpointsProtocol=http`, le nom et la clé du compte,
et `BlobEndpoint=http://host.minikube.internal:4577/<compte>` : Floci-AZ sert le Blob par chemin, sur son port
unique, et non sur `<compte>.blob.core.windows.net`.

### 7.6 Secrets (`create-k8s-secrets.sh`)

```bash
./infra/terraform/create-k8s-secrets.sh <release> <namespace> <composants>
```

| Composant | Secret | Clés |
|---|---|---|
| `sql` | `<release>-sql` | `url`, `username`, `password` |
| `eventhubs` | `<release>-eventhubs` | `connection-string` |
| `checkpoints` | `<release>-checkpoints` | `connection-string`, `account-name`, `endpoint` |

Détails d'implémentation :

- Crée le namespace s'il n'existe pas.
- Utilise `kubectl create secret ... --dry-run=client -o yaml | kubectl apply -f -` : l'astuce standard pour
  rendre la création d'un Secret idempotente (`create` échoue s'il existe ; `apply` le met à jour).
- La fonction `out` lit **toutes** les sorties avant de créer le Secret et **refuse les valeurs vides** : sans
  état, `terraform output` n'échoue pas, il n'affiche rien, et on créerait un Secret vide qui ferait échouer le
  pod bien plus tard et de façon confuse.
- Chaque service ne reçoit que ce qu'il utilise : `shipping-service` n'a rien de la base de données.
- Il ne sert qu'à l'émulateur : sur AKS, il n'y a pas de Secrets (§8).

**Vérifiez :**

```bash
kubectl -n orders get secrets
kubectl -n orders get secret orders-service-sql -o jsonpath='{.data.url}' | base64 -d; echo
```

---

## 8. Identité et permissions (Workload Identity)

### 8.1 Les deux modes (`azure.workloadIdentity.enabled`)

| Mode | Où | Comment il s'authentifie | Secrets utilisés |
|---|---|---|---|
| Secrets (`false`, par défaut) | Floci-AZ | mot de passe SQL et chaînes de connexion | `<release>-sql`, `<release>-eventhubs`, `<release>-checkpoints` (ceux qu'il utilise) |
| Workload Identity (`true`) | AKS | jeton Entra ID de l'identité managée du service | **aucun** |

```mermaid
flowchart LR
  subgraph local["Local : Secrets"]
    s["Secrets par composant"] --> p1["pod"]
    p1 -- "utilisateur + mot de passe / SAS" --> r1[("SQL, Event Hubs, Blob<br/>de l'émulateur")]
  end
  subgraph aks["AKS : Workload Identity"]
    sa["ServiceAccount<br/>+ client ID"] --> p2["pod"]
    entra["Entra ID"] -. "jeton de l'identité" .-> p2
    p2 -- "jeton OAuth" --> r2[("Azure SQL, Event Hubs, Blob")]
  end
```

Pourquoi ne pas utiliser Workload Identity en local ? Floci-AZ ne sait pas échanger des jetons fédérés Entra ID.
Les identités, identifiants fédérés et rôles **sont enregistrés** dans Floci-AZ (ce qui prouve que Terraform est
valide contre une API ARM), mais ne sont pas appliqués.

### 8.2 Comment le pod obtient ses identifiants

Le code des applications est le même dans les deux modes parce qu'il **ne construit pas de clients et ne lit pas
d'identifiants** : Spring Cloud Azure et le pilote SQL trouvent leur configuration dans l'environnement.

| Mode | Ce qui apparaît dans le pod | Qui le met |
|---|---|---|
| Secrets | `SPRING_DATASOURCE_URL/USERNAME/PASSWORD`, `SPRING_CLOUD_AZURE_EVENTHUBS_CONNECTIONSTRING`, variables du magasin de checkpoints | le chart, depuis les Secrets |
| Workload Identity | `SPRING_DATASOURCE_URL` avec `authentication=ActiveDirectoryDefault`, `SPRING_CLOUD_AZURE_EVENTHUBS_NAMESPACE`, `..._CHECKPOINTSTORE_ACCOUNTNAME` | le chart, depuis les valeurs de `helm_values` |
| Workload Identity | `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_FEDERATED_TOKEN_FILE`, `AZURE_AUTHORITY_HOST` et un jeton projeté | le webhook d'AKS, en voyant l'étiquette `azure.workload.identity/use: "true"` et l'annotation du ServiceAccount |

Sans chaîne de connexion, Spring Cloud Azure utilise `DefaultAzureCredential`, qui trouve ces variables et le
jeton. Le pilote `mssql-jdbc` avec `ActiveDirectoryDefault` utilise la même chaîne (bibliothèque
`azure-identity`, déjà apportée par Spring Cloud Azure).

### 8.3 L'échange de jetons

```mermaid
sequenceDiagram
  participant K as Kubernetes (AKS)
  participant P as Pod (SDK Azure)
  participant E as Entra ID
  participant R as Event Hubs / SQL / Blob
  K->>P: jeton projeté du ServiceAccount<br/>(audience api://AzureADTokenExchange)
  P->>E: échange ce jeton contre un jeton de l'identité (AZURE_CLIENT_ID)
  E->>E: l'émetteur et le subject correspondent-ils à un identifiant fédéré ?
  E-->>P: jeton d'accès de l'identité managée
  P->>R: requête avec le jeton
  R->>R: l'identité a-t-elle le rôle sur cette ressource ?
  R-->>P: acceptée ou 401/403
```

### 8.4 Identifiants fédérés (qui peut utiliser l'identité)

C'est l'équivalent d'une politique de confiance : Entra ID n'accepte les jetons que d'**un** ServiceAccount précis
pour chaque identité.

| Champ | Valeur |
|---|---|
| `issuer` | `var.oidc_issuer_url` (AKS : `az aks show ... --query oidcIssuerProfile.issuerUrl`) |
| `audience` | `api://AzureADTokenExchange` |
| `subject` | `system:serviceaccount:<namespace>:<release>-java-service` |

C'est pourquoi le nom du ServiceAccount créé par le chart (`<release>-java-service`) doit correspondre à celui que
calcule Terraform (`local.workload_subjects`). Un `fullnameOverride` dans le chart casserait ce lien.

### 8.5 Permissions par service

| Identité | Event Hubs (scope : l'event hub) | Blob (scope : le conteneur de checkpoints) | Azure SQL (sa base) |
|---|---|---|---|
| `orders-service` | Azure Event Hubs Data Sender | aucun | `db_datareader`, `db_datawriter` |
| `shipping-service` | Azure Event Hubs Data Receiver | Storage Blob Data Contributor | aucun |

Chaque ligne est décidée par la variable Terraform `workloads` : `sql = true/false`,
`eventhubs = send | listen | none` et `checkpoints = true/false`. `local.workload_roles` crée une attribution par
(service, rôle, scope), seulement là où c'est nécessaire. Le scope est l'event hub ou le conteneur, jamais le
namespace ni l'abonnement.

### 8.6 Utilisateurs SQL avec SID

Azure SQL ne connaît pas les identités Entra ID tant qu'on n'a pas créé un utilisateur « contenu » pour chacune.
Sur Azure uniquement, `terraform_data.sql_workload_user` exécute avec go-sqlcmd, en tant qu'administrateur
Entra ID :

```sql
IF USER_ID('id-orders-service-<suffixe>') IS NULL
  CREATE USER [id-orders-service-<suffixe>] WITH SID = 0x..., TYPE = E;
ALTER ROLE db_datareader ADD MEMBER [id-orders-service-<suffixe>];
ALTER ROLE db_datawriter ADD MEMBER [id-orders-service-<suffixe>];
```

`CREATE USER ... FROM EXTERNAL PROVIDER` obligerait le serveur SQL à chercher l'identité dans Microsoft Graph (et à
en avoir le droit). Avec `WITH SID`, non : le SID d'une application Entra ID, ce sont les octets de son client
ID, avec les trois premiers groupes du GUID en *little-endian* :

```text
client ID  aabbccdd-eeff-1122-3344-556677889900
SID        0x DDCCBBAA FFEE 2211 3344556677889900
```

`local.workload_sql_sids` fait ce calcul en HCL et `terraform test` le vérifie avec ce même exemple. go-sqlcmd doit
pouvoir joindre le serveur : passez `-var sql_deployer_ip=<votre IP publique>` ou lancez Terraform depuis Azure.

### 8.7 Ce qui est vraiment appliqué en local

| Contrôle | Appliqué ? | Comment on le voit |
|---|---|---|
| Chaque service ne reçoit que ses Secrets | oui | `kubectl get secrets -n shipping` : pas de `shipping-service-sql` |
| Mot de passe SQL | oui | sans le Secret, le pod ne se connecte pas (`Login failed`) |
| Clés SAS d'Event Hubs et de Blob | **non** | l'émulateur accepte `devkey` et sa propre clé |
| Rôles RBAC | **non** | enregistrés dans Floci-AZ, jamais vérifiés |
| Échange de jetons | **non** | Floci-AZ ne l'implémente pas |
| Permissions minimales dans SQL | **non** | en local, l'application se connecte en `sqladmin` (`db_owner`) |

Ce qui n'est pas appliqué en local est couvert par `terraform test` (§14.1), qui vérifie subjects, rôles, scopes,
absence de clés et SID sur un plan du mode Azure.

---

## 9. Le chart Helm `java-service`

### 9.1 La seule chose qu'écrit une équipe

```yaml
# charts/java-service/examples/orders-service-local.yaml
owner:
  team: orders
image:
  repository: localhost/orders-service
  tag: "0.3.0"
environment: local
```

```yaml
# charts/java-service/examples/shipping-service-local.yaml
owner:
  team: shipping
image:
  repository: localhost/shipping-service
  tag: "0.3.0"
environment: local
azure:
  sql:
    enabled: false        # moindre privilège : aucun identifiant de base de données
  eventHubs:
    consumerGroup: shipping   # un consumer group par service consommateur
    checkpointStore:
      enabled: true
```

Remarquez qu'`orders-service` ne déclare rien d'Azure : les valeurs par défaut (`sql` et `eventHubs` activés,
event hub `orders`) sont celles d'un producteur.

### 9.2 Ce qu'il génère

| Objet | Nom | Quand |
|---|---|---|
| `Deployment` | `<release>-java-service` | toujours |
| `Service` (ClusterIP, port 80 → `http`) | `<release>-java-service` | toujours |
| `ServiceAccount` (avec l'annotation `azure.workload.identity/client-id`) | `<release>-java-service` | uniquement avec Workload Identity |

**Calcul du nom** (`java-service.fullname` dans `_helpers.tpl`) : si `fullnameOverride` est défini, il est
utilisé ; si le nom de la release contient déjà `java-service`, la release est utilisée ; sinon,
`<release>-java-service`. Toujours tronqué à 63 caractères (limite de Kubernetes).

**Étiquettes** portées par tous les objets : `app.kubernetes.io/name`, `instance`, `version` (= tag de l'image),
`managed-by`, `part-of: golden-path-java`, `helm.sh/chart` et `team`. Le sélecteur n'utilise que `name` et
`instance`, qui ne changent pas d'une version à l'autre (le sélecteur d'un Deployment n'est pas modifiable). Avec
Workload Identity, le pod porte en plus `azure.workload.identity/use: "true"`.

**Annotation** `golden-path/otel-agent` : version de l'agent ou `disabled`. En plus d'informer, changer la
version de l'agent modifie le modèle du pod et déclenche un nouveau déploiement.

### 9.3 Injection de l'agent OpenTelemetry

```mermaid
sequenceDiagram
  participant K as Kubernetes
  participant I as initContainer otel-agent
  participant V as volume emptyDir /otel-agent
  participant J as conteneur app (JVM)
  K->>I: démarre (image autoinstrumentation-java:2.11.0)
  I->>V: cp /javaagent.jar /otel-agent/opentelemetry-javaagent.jar
  I-->>K: se termine avec le code 0
  K->>J: démarre avec JAVA_TOOL_OPTIONS et OTEL_*
  J->>V: la JVM charge -javaagent (volume en lecture seule)
```

La JVM lit seule la variable `JAVA_TOOL_OPTIONS` (on voit dans les logs `Picked up JAVA_TOOL_OPTIONS: ...`) : cela
fonctionne même si l'image se contente de `java -jar app.jar`.

Le helper `java-service.javaToolOptions` construit la variable dans cet ordre :

1. `-XX:MaxRAMPercentage=75` (toujours) ;
2. `-javaagent:/otel-agent/opentelemetry-javaagent.jar` (si `observability.enabled`) ;
3. chaque élément de `observability.extraAgentOptions` (si `observability.enabled`) ;
4. `jvm.extraOptions` de l'équipe (à la fin).

### 9.4 Variables d'environnement posées par le chart

| Variable | Valeur | Origine |
|---|---|---|
| `K8S_NAMESPACE_NAME`, `K8S_POD_NAME`, `K8S_NODE_NAME` | données du pod lui-même | Downward API |
| `JAVA_TOOL_OPTIONS` | voir §9.3 | helper |
| `OTEL_SERVICE_NAME` | `serviceName` ou le nom de la release | helper `java-service.serviceName` |
| `OTEL_RESOURCE_ATTRIBUTES` | voir ci-dessous | helper |
| `OTEL_EXPORTER_OTLP_ENDPOINT` / `_PROTOCOL` | `http://otel-collector.observability.svc.cluster.local:4318`, `http/protobuf` | `observability.exporter` |
| `OTEL_TRACES_EXPORTER`, `OTEL_METRICS_EXPORTER`, `OTEL_LOGS_EXPORTER` | `otlp` ou `none` | `observability.*.enabled` |
| `OTEL_TRACES_SAMPLER` / `_ARG` | `parentbased_traceidratio` / `1.0` | `observability.traces` |
| `OTEL_METRIC_EXPORT_INTERVAL` | `30000` (ms) | `observability.metrics` |
| `OTEL_INSTRUMENTATION_LOGBACK_APPENDER_EXPERIMENTAL_*` | copier les attributs du logger et tout le MDC dans les logs | fixe |
| `SPRING_DATASOURCE_URL` | Secret `<release>-sql` (local) ou `azure.sql.url` (Workload Identity) | `azure.sql` |
| `SPRING_DATASOURCE_USERNAME`, `_PASSWORD` | Secret `<release>-sql` | mode Secrets uniquement |
| `SPRING_CLOUD_AZURE_EVENTHUBS_CONNECTIONSTRING` | Secret `<release>-eventhubs` | mode Secrets uniquement |
| `SPRING_CLOUD_AZURE_EVENTHUBS_NAMESPACE` | `azure.eventHubs.namespace` | Workload Identity uniquement |
| `SPRING_CLOUD_AZURE_EVENTHUBS_EVENTHUBNAME` | `orders` | `azure.eventHubs.eventHubName` |
| `SPRING_CLOUD_AZURE_EVENTHUBS_CONSUMER_CONSUMERGROUP` | `$Default` ou le groupe du consommateur | `azure.eventHubs.consumerGroup` |
| `SPRING_CLOUD_AZURE_EVENTHUBS_PROCESSOR_CONSUMERGROUP` | le groupe du consommateur | avec magasin de checkpoints uniquement |
| `..._PROCESSOR_CHECKPOINTSTORE_ACCOUNTNAME` | Secret (local) ou `accountName` (Workload Identity) | avec magasin de checkpoints uniquement |
| `..._PROCESSOR_CHECKPOINTSTORE_ENDPOINT`, `_CONNECTIONSTRING` | Secret `<release>-checkpoints` | magasin de checkpoints, mode Secrets uniquement |
| `..._PROCESSOR_CHECKPOINTSTORE_CONTAINERNAME` | `eventhub-checkpoints` | avec magasin de checkpoints uniquement |
| tout ce qui est dans `env` | valeurs de l'équipe | `env` (à la fin) |

Spring Boot convertit les variables en propriétés grâce au *relaxed binding* :
`SPRING_CLOUD_AZURE_EVENTHUBS_EVENTHUBNAME` équivaut à `spring.cloud.azure.eventhubs.event-hub-name`.
L'application n'a donc besoin d'aucune configuration propre.

Pourquoi `..._CHECKPOINTSTORE_ENDPOINT` en local ? Avec le seul nom du compte, Spring Cloud Azure construit
`https://<compte>.blob.core.windows.net` (Azure réel) ; le Secret porte le point de terminaison de l'émulateur
(§17).

`OTEL_RESOURCE_ATTRIBUTES` vaut, pour `orders-service` :

```text
k8s.namespace.name=$(K8S_NAMESPACE_NAME),k8s.pod.name=$(K8S_POD_NAME),k8s.node.name=$(K8S_NODE_NAME),
k8s.deployment.name=orders-service-java-service,service.namespace=orders,service.version=0.3.0,
deployment.environment.name=local
```

La syntaxe `$(VAR)` est développée par **Kubernetes** (pas par le shell) avec des variables définies plus haut
dans la même liste : c'est pourquoi les trois `K8S_*` viennent en premier. `service.namespace` est l'équipe, ce
qui a une conséquence importante dans Prometheus (§11.3).

**Vérifiez :**

```bash
kubectl -n shipping exec deploy/shipping-service-java-service -c app -- env | grep -E '^(OTEL|SPRING|JAVA)' | sort
```

### 9.5 Sondes

Spring Boot Actuator n'active `/actuator/health/liveness` et `/actuator/health/readiness` que lorsqu'il détecte
Kubernetes.

| Sonde | Chemin | Période | Effet en cas d'échec |
|---|---|---|---|
| startup | `/actuator/health/liveness` | 5 s, jusqu'à 30 échecs (150 s) | après 150 s, Kubernetes redémarre le conteneur |
| liveness | `/actuator/health/liveness` | 10 s | redémarrage du conteneur |
| readiness | `/actuator/health/readiness` | 5 s | le pod sort du Service (ne reçoit plus de trafic) |

Tant que la sonde *startup* n'a pas réussi, les deux autres ne s'exécutent pas : une JVM lente à démarrer n'est
pas redémarrée par erreur.

### 9.6 Sécurité par défaut

| Réglage | Où | Ce qu'il empêche |
|---|---|---|
| `runAsNonRoot: true`, utilisateur et groupe 10001 | pod | s'exécuter en root même si l'image le demande |
| `fsGroup: 10001` | pod | les problèmes de permissions sur les volumes |
| `seccompProfile: RuntimeDefault` | pod | les appels système dangereux |
| `automountServiceAccountToken: false` | pod et ServiceAccount | qu'un attaquant utilise l'API Kubernetes |
| `allowPrivilegeEscalation: false` | conteneurs | `setuid` et assimilés |
| `readOnlyRootFilesystem: true` | conteneurs | modifier des binaires ou déposer des fichiers |
| `capabilities.drop: [ALL]` | conteneurs | tout privilège Linux |
| `/tmp` en `emptyDir` de 256 Mi | app | la JVM et Tomcat doivent écrire dans `/tmp` |
| volume de l'agent de 64 Mi, monté en lecture seule dans l'app | app | que l'application modifie l'agent |
| `limits.memory` obligatoire + `MaxRAMPercentage=75` | app | que la JVM dépasse la limite et soit tuée par le noyau |

Avec Workload Identity, le webhook d'AKS monte son **propre** jeton projeté (audience
`api://AzureADTokenExchange`, valable uniquement pour Entra ID), indépendant de `automountServiceAccountToken`.

Pourquoi 75 % ? Les 25 % restants servent à ce qui n'est pas le *heap* : metaspace, threads, buffers directs et
l'agent OTel lui-même (environ 50-100 Mio).

### 9.7 Garde-fous (`values.schema.json`)

Helm valide ce schéma (JSON Schema draft-07) **avant** le rendu. En cas d'échec, rien n'est créé et l'erreur dit
`values don't meet the specifications of the schema`.

| Règle | Comment elle est écrite | Exemple rejeté |
|---|---|---|
| `owner.team` obligatoire, minuscules et tirets | `required` + `pattern: ^[a-z][a-z0-9-]{1,40}$` | `--set owner.team=` |
| image obligatoire, sans `latest` | `required` + `not: {enum: [latest]}` | `--set image.tag=latest` |
| `resources.limits.memory` obligatoire | `required: [memory]` | `--set resources.limits.memory=null` |
| agent en version exacte | `pattern: ^[0-9]+\.[0-9]+\.[0-9]+$` | `--set observability.agent.tag=latest` |
| `env` ne touche pas à ce que gère la plateforme | `propertyNames.not.pattern` avec la liste interdite | `--set env.OTEL_TRACES_SAMPLER=always_on` |
| nom de conteneur Blob valide | `pattern` (3-63 minuscules, chiffres et tirets) | `--set azure.eventHubs.checkpointStore.containerName=Bad_Name` |
| Workload Identity : client ID en GUID | `if enabled then required clientId` + `pattern` | `--set azure.workloadIdentity.clientId=orders` |
| Workload Identity : JDBC avec Entra ID | `pattern: ^jdbc:sqlserver://.*;authentication=ActiveDirectoryDefault` | URL avec `user=...;password=...` |
| Workload Identity : namespace sans domaine | `pattern` sans points | `evhns-x.servicebus.windows.net` |
| Workload Identity : compte de checkpoints | `required accountName` + `pattern: ^[a-z0-9]{3,24}$` | `accountName` vide |
| `jvm.maxRamPercentage` entre 25 et 85 | `minimum` / `maximum` | `90` |
| échantillonnage entre 0 et 1, en texte | `pattern` | `"1.5"` |
| intervalle de métriques ≥ 5 s | `minimum: 5000` | `1000` |
| `extraAgentOptions` uniquement `-Dclé=valeur` | `pattern: ^-D...=.*$` | `-Xmx2g` |

La liste interdite dans `env` couvre `JAVA_TOOL_OPTIONS`, `K8S_*_NAME`, tout `OTEL_*`, les identifiants de la
datasource, tout le câblage d'Event Hubs et du magasin de checkpoints, `SPRING_CLOUD_AZURE_CREDENTIAL_*` et les
variables de Workload Identity (`AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_FEDERATED_TOKEN_FILE`,
`AZURE_AUTHORITY_HOST`). En revanche, `SPRING_DATASOURCE_HIKARI_MAXIMUMPOOLSIZE` est permise : c'est un réglage de
l'équipe.

**Un détail technique instructif.** Helm valide avec des expressions régulières RE2 (Go), qui n'acceptent pas le
*lookahead* (`(?!...)`). Pour dire « n'importe quel nom **sauf** ceux-ci », le schéma combine deux règles :

```json
"propertyNames": {
  "pattern": "^[A-Za-z_][A-Za-z0-9_.-]*$",
  "not": { "pattern": "^(JAVA_TOOL_OPTIONS|K8S_(NAMESPACE|POD|NODE)_NAME|OTEL_.*|SPRING_DATASOURCE_(URL|USERNAME|PASSWORD)|...)$" }
}
```

**Ce que le schéma ne fait pas :** il ne rejette pas les clés inconnues (pas de `additionalProperties: false`).
Une faute de frappe comme `observabilty.enabled=false` est ignorée en silence (exercice 6, §18).

**Bouton d'arrêt d'urgence :** `observability.enabled=false` démarre l'application sans initContainer, sans
`-javaagent` et sans variables `OTEL_*`. `NOTES.txt` prévient avec un `WARNING`. Utile si une version de l'agent
casse quelque chose en production.

### 9.8 `NOTES.txt`

Après l'installation, Helm affiche : l'équipe, la version de l'agent et sa destination, comment trouver traces,
métriques et logs de ce service dans Grafana, et quels Secrets il lui faut (ou, avec Workload Identity, quelle
identité il utilise et qu'il n'a besoin d'aucun Secret). C'est une documentation vivante : elle correspond
toujours à ce qui est déployé.

---

## 10. Les applications d'exemple

Java 21, Spring Boot 3.4.1, Spring Cloud Azure 5.19.0. Elles n'ont **aucune ligne d'identifiants**, et la seule
ligne de télémétrie consiste à marquer un événement en échec dans le consommateur.

### 10.1 `orders-service` (producteur)

```java
@GetMapping("/order")
public String order(@RequestParam(required = false) String fail) {
  String now = jdbc.queryForObject("SELECT CONVERT(varchar, SYSDATETIME())", String.class);
  if ("http".equals(fail)) {
    throw new ResponseStatusException(HttpStatus.INTERNAL_SERVER_ERROR, "simulated failure");
  }
  producer.send(List.of(new EventData("order " + now + ("event".equals(fail) ? " FAIL" : ""))));
  log.info("order processed at {}", now);
  return "ok " + now;
}
```

- `JdbcTemplate` est configuré par Spring Boot à partir des variables `SPRING_DATASOURCE_*` du chart.
- `EventHubProducerClient` est **injecté** par Spring Cloud Azure, déjà configuré avec le namespace (ou la chaîne
  de connexion) et l'event hub. L'application n'appelle jamais `connectionString(...)`.
- `producer.send(...)` est synchrone : si l'envoi échoue, la requête échoue en 500 et le SLO le voit.
- Injection de pannes pour les exercices : `?fail=http` répond 500 (après avoir interrogé la base) ;
  `?fail=event` envoie un événement terminé par ` FAIL` que le consommateur ne pourra pas traiter.

Dépendances (`pom.xml`) : `web`, `actuator`, `jdbc`, `mssql-jdbc` et `spring-cloud-azure-starter-eventhubs`.

### 10.2 `shipping-service` (consommateur)

```java
@Bean
EventHubsRecordMessageListener onEvent() {
  return ctx -> {
    String body = ctx.getEventData().getBodyAsString();
    try {
      if (body.endsWith(" FAIL")) {
        throw new IllegalStateException("simulated processing failure: " + body);
      }
      log.info("order shipped: {}", body);
    } catch (RuntimeException e) {
      Span.current().setStatus(StatusCode.ERROR, e.getMessage());
      Span.current().recordException(e);
      log.error("order not shipped: {}", body, e);
    } finally {
      ctx.updateCheckpoint();
    }
  };
}

@Bean
SmartLifecycle processorLifecycle(EventProcessorClient processor) { ... processor.start() ... }
```

- Spring Cloud Azure construit l'`EventProcessorClient` (et son magasin de checkpoints Blob) en voyant un
  `EventHubsRecordMessageListener` et un `EventHubsErrorHandler`, mais **ne le démarre pas** : le
  `SmartLifecycle` le démarre et l'arrête avec l'application.
- **Intercepter toute exception.** Si une exception s'échappe de `processEvent`, le SDK ferme la partition. Dans
  l'émulateur, la partition entrait ensuite dans une boucle de `LOST_PARTITION_OWNERSHIP` et ses événements
  s'accumulaient sans être traités jusqu'au redémarrage du pod (§17).
- **Marquer le span.** Comme l'exception ne s'échappe pas, le SDK ne saurait pas que l'événement a échoué.
  `Span.current()` est le span `process orders` créé par le SDK ; le marquer en `ERROR` est ce que compte le SLO
  `events-availability`. Il faut la dépendance `io.opentelemetry:opentelemetry-api` (implémentée par l'agent).
- **Checkpoint dans `finally`** : un événement en échec n'est pas relivré sans fin. Un vrai service l'enverrait
  d'abord dans une file d'erreurs.
- `EventHubsErrorHandler` journalise en `WARN` les erreurs de partition (connexion, propriété).
- Le consumer group vient de `SPRING_CLOUD_AZURE_EVENTHUBS_PROCESSOR_CONSUMERGROUP` (= `shipping`).
- Il inclut `spring-boot-starter-web` bien qu'il n'ait pas d'endpoint propre : Actuator a besoin d'un serveur HTTP
  pour les sondes.

Dépendances : `web`, `actuator`, `spring-cloud-azure-starter-eventhubs`,
`azure-messaging-eventhubs-checkpointstore-blob` et `opentelemetry-api`.

### 10.3 Le `Dockerfile`

```dockerfile
FROM maven:3.9-eclipse-temurin-21 AS b        # étape de compilation
WORKDIR /s
COPY . .
RUN mvn -q -B package -DskipTests
FROM eclipse-temurin:21-jre                   # étape finale : JRE seulement
COPY --from=b /s/target/app.jar /app.jar
ENTRYPOINT ["java","-jar","/app.jar"]
```

*Multi-stage build* : Maven et le code source n'arrivent pas dans l'image finale. L'`ENTRYPOINT` ne mentionne pas
l'agent : c'est `JAVA_TOOL_OPTIONS` qui l'ajoute. L'image ne définit pas d'utilisateur, mais le chart l'exécute en
10001 ; cela marche parce que `/app.jar` est lisible par tous. `.dockerignore` exclut `target/`.

### 10.4 Contrat avec les équipes

- `spring-boot-starter-actuator` (sondes sur `/actuator/health/{liveness,readiness}`).
- `mssql-jdbc` pour une base de données et `spring-cloud-azure-starter-eventhubs` pour Event Hubs.
- **Laisser Spring Cloud Azure construire les clients :** injecter `EventHubProducerClient` ; pour consommer,
  déclarer un `EventHubsRecordMessageListener` et un `EventHubsErrorHandler` et démarrer
  l'`EventProcessorClient`. Jamais de `connectionString(...)` dans le code.
- Consommateurs : `EventProcessorClient` avec magasin de checkpoints Blob
  (`azure.eventHubs.checkpointStore.enabled=true`) et leur **propre consumer group** en minuscules, jamais
  `$Default`.
- Dans le listener, **intercepter toute exception**, marquer le span en erreur et faire le checkpoint dans
  `finally` (§10.2).
- Ne pas ajouter d'autre exportateur OTel ou Micrometer OTLP (les métriques seraient en double).
- Logs avec SLF4J/Logback (fourni par Spring Boot) : l'agent les capture.
- Utiliser un nouveau tag d'image à chaque version (`latest` est interdit).

---

## 11. Observabilité

### 11.1 Flux de chaque signal

```mermaid
flowchart LR
  subgraph apps["pods applicatifs"]
    a["agent OTel"]
  end
  a -- "OTLP http :4318" --> c["otel-collector<br/>memory_limiter → k8s_attributes → batch"]
  c -- "OTLP gRPC :4317" --> t["Tempo"]
  c -- "OTLP http /api/v1/otlp" --> p["Prometheus"]
  c -- "OTLP http /otlp" --> l["Loki"]
  t -- "remote_write<br/>span metrics + service graph" --> p
  p -- alertes --> am["Alertmanager"]
```

| Signal | Chemin | Nom à destination |
|---|---|---|
| Traces | agent → collecteur → Tempo | spans avec `service.name` |
| Métriques HTTP | agent → collecteur → Prometheus (récepteur OTLP) | `http_server_request_duration_seconds_*` |
| Logs | agent → collecteur → Loki (avec `trace_id`) | étiquette `service_name` |
| Métriques des consommateurs | Tempo les dérive des spans → Prometheus | `traces_spanmetrics_*` |

### 11.2 Composants et versions (`platform/observability/install.sh`)

| Release | Chart | Version du chart | Version de l'application | Fichier de valeurs |
|---|---|---|---|---|
| `prometheus` | `prometheus-community/prometheus` | 31.0.2 | Prometheus v3.16.0 | `prometheus-values.yaml`, `prometheus-slo-values.yaml` (généré) |
| `loki` | `grafana/loki` | 7.7.0 | Loki 3.6.20 | `loki-values.yaml` |
| `tempo` | `grafana-community/tempo` | 3.2.1 | Tempo 3.1.1 | `tempo-values.yaml` |
| `grafana` | `grafana-community/grafana` | 14.7.1 | Grafana 13.3.2 | `grafana-values.yaml` |
| `otel-collector` | `open-telemetry/opentelemetry-collector` | 0.184.3 | Collector 0.166.0 (image contrib) | `otel-collector-values.yaml` |

Les versions de chart sont figées parce que chaque chart fixe l'image à son `appVersion` : figer le chart fige
aussi l'image. Les charts Grafana et Tempo sont dans `grafana-community` depuis le 30 janvier 2026. `install.sh`
utilise `helm upgrade --install` : on peut le relancer pour appliquer des changements.

### 11.3 Le collecteur OTel (`otel-collector-values.yaml`)

| Partie | Valeur | Pourquoi |
|---|---|---|
| récepteurs | `otlp` sur 4317 (gRPC) et 4318 (HTTP) | point d'entrée unique pour toutes les applications |
| `memory_limiter` | 80 % de la limite, pics 20 % | rejette des données avant d'être tué par le noyau |
| `k8s_attributes` (preset `kubernetesAttributes`) | enrichit avec les métadonnées Kubernetes | le preset crée aussi les permissions RBAC pour lire l'API |
| `batch` | regroupe les envois | moins de requêtes vers les backends |
| exportateur `otlp_grpc/tempo` | `tempo:4317` | traces |
| exportateur `otlp_http/prometheus` | `prometheus-server/api/v1/otlp` | métriques |
| exportateur `otlp_http/loki` | `loki:3100/otlp` | logs |

**Comment s'appelle un service dans Prometheus.** En recevant des métriques OTLP, Prometheus crée l'étiquette
`job = <service.namespace>/<service.name>`. Comme le chart met `service.namespace = owner.team`, les séries
d'`orders-service` portent `job="orders/orders-service"`. D'où :

- le tableau de bord filtre avec `job=~".+/$service"` ;
- les règles de SLO extraient le service avec `label_replace(..., "service", "$1", "job", "[^/]+/(.+)")` ;
- la variable `service` du tableau de bord vient de `label_values(target_info, job)` avec la regex
  `^[^/]+/(.+)$`.

### 11.4 Prometheus et Alertmanager (`prometheus-values.yaml`)

| Réglage | À quoi il sert |
|---|---|
| `web.enable-otlp-receiver` | recevoir les métriques OTLP sur `/api/v1/otlp` |
| `web.enable-remote-write-receiver` | recevoir les métriques générées par Tempo |
| `enable-feature=exemplar-storage` | stocker le `trace_id` avec les échantillons (sauter vers la trace) |
| `enable-feature=created-timestamp-zero-ingestion` | écrit un 0 au début de chaque compteur OTLP : `rate()` compte le premier pic d'une nouvelle série (le premier 5xx, un pod redémarré) |
| `otlp.promote_resource_attributes` | transforme en étiquettes `service.namespace`, `service.version`, `deployment.environment.name`, `k8s.namespace.name`, `k8s.deployment.name` (les autres restent dans `target_info`) |
| `retention: 7d`, volume de 8 Gi | local |
| `kube-state-metrics` activé ; `node-exporter` et `pushgateway` désactivés | le minimum nécessaire |

Alertmanager :

```yaml
route:
  receiver: ticket                     # par défaut
  group_by: [alertname, service, slo]
  group_wait: 10s
  group_interval: 1m
  repeat_interval: 4h
  routes:
    - receiver: page
      matchers: ['severity="page"']
receivers:
  - name: page                         # vide exprès : brancher PagerDuty/Opsgenie
  - name: ticket                       # vide exprès : brancher Jira/Teams/Slack
```

- `group_by` : une notification par alerte, service et SLO.
- `group_wait: 10s` : attend 10 s pour regrouper les alertes qui arrivent ensemble avant d'envoyer la première.
- `repeat_interval: 4h` : rappelle toutes les 4 heures une alerte toujours active.
- Sans persistance : les silences sont perdus au redémarrage (local uniquement).

### 11.5 Tempo (`tempo-values.yaml`)

- Monolithique, rétention 72 h, volume de 8 Gi, récepteur OTLP.
- `metricsGenerator` avec deux processeurs :
  - `span-metrics` : pour chaque span, incrémente `traces_spanmetrics_calls_total` (avec `status_code`) et un
    histogramme `traces_spanmetrics_latency_*`, avec les étiquettes `service`, `span_name`, `span_kind`. Ses
    buckets sont des puissances de deux : c'est pourquoi le SLO de latence des événements utilise **0,512 s** et
    non 0,5 s.
  - `service-graphs` : la carte des services de Grafana.
- `remote_write` vers Prometheus avec `send_exemplars: true`.

### 11.6 Loki (`loki-values.yaml`)

- Mode `SingleBinary` (un seul processus), stockage sur disque, une réplique, sans authentification, sans cache
  ni passerelle.
- `allow_structured_metadata: true` : obligatoire pour l'ingestion OTLP. `trace_id` et `span_id` arrivent comme
  métadonnées structurées, pas comme étiquettes (ils n'augmentent pas la cardinalité).
- Certains attributs de ressource deviennent des étiquettes, comme `service.name` → `service_name` : d'où la
  requête `{service_name="..."}`.

### 11.7 Grafana (`grafana-values.yaml`)

Quatre sources de données à UID fixe, **reliées entre elles** :

| De | Vers | Comment |
|---|---|---|
| Prometheus | Tempo | `exemplarTraceIdDestinations` : `trace_id` (agent) et `traceID` (span metrics de Tempo) |
| Loki | Tempo | `derivedFields` : la métadonnée `trace_id` devient un lien |
| Tempo | Loki | `tracesToLogsV2` : `{service_name="<service du span>"} \| trace_id="<trace>"`, ±5 min |
| Tempo | Prometheus | `tracesToMetrics`, `serviceMap` |

Plus Alertmanager comme source (`handleGrafanaManagedAlerts: false`). Le mot de passe `admin` est réservé au
local.

**Tableaux de bord en tant que code.** `install.sh` transforme le dossier `dashboards/` en ConfigMap
`grafana-dashboards-golden-path` ; Grafana le charge dans le dossier *Golden Path* avec `allowUiUpdates: false` et
`disableDeletion: true`. Pour le modifier : éditer le JSON (ou l'exporter depuis Grafana) puis
`make observability`.

### 11.8 Le tableau de bord RED (`dashboards/java-service-red.json`)

Variable `service` : les valeurs de `job` dans `target_info`, sans l'équipe. Rafraîchissement toutes les 30 s,
30 dernières minutes.

| Ligne | Panneau | Requête (résumée) |
|---|---|---|
| HTTP server | Rate | `sum by (http_route) (rate(http_server_request_duration_seconds_count{job=~".+/$service", http_route!~"/actuator.*"}[$__rate_interval]))` |
| HTTP server | Errors (%) | 5xx / total × 100, avec `or vector(0)` pour afficher 0 et non « pas de données » |
| HTTP server | Duration | `histogram_quantile` p50, p95 et p99 sur les buckets ; exemplars sur p99 |
| Event Hubs consumer | Rate | `traces_spanmetrics_calls_total{service="$service", span_kind="SPAN_KIND_CONSUMER"}` par `span_name` |
| Event Hubs consumer | Errors (%) | spans consommateurs en `STATUS_CODE_ERROR` / total × 100 |
| Event Hubs consumer | Duration | p50, p95, p99 de `traces_spanmetrics_latency_bucket` ; exemplars sur p99 |

Les sondes `/actuator/*` sont toujours exclues : ce n'est pas du trafic utilisateur. Les lignes qui ne concernent
pas un service restent vides (`orders-service` ne consomme pas, `shipping-service` ne sert pas de HTTP).

Les points des panneaux Duration sont des **exemplars** : survolez-en un et choisissez *Query with Tempo* pour
ouvrir la trace de cette requête ou de cet événement.

---

## 12. SLO et alertes

### 12.1 Les quatre SLO (30 jours)

| SLO | Objectif | Événement total | Mauvais événement | Source |
|---|---|---|---|---|
| `http-availability` | 99,5 % | requête HTTP (hors `/actuator`) | réponse 5xx | métriques de l'agent |
| `http-latency` | 99 % | requête HTTP | plus de 500 ms (bucket `le="0.5"`) | métriques de l'agent |
| `events-availability` | 99,5 % | span `CONSUMER` | span en statut d'erreur | span metrics de Tempo |
| `events-latency` | 99 % | span `CONSUMER` | traité en plus de 512 ms (bucket `le="0.512"`) | span metrics de Tempo |

Les seuils de latence doivent être des **bornes de bucket** de l'histogramme : 0,5 s existe dans les buckets HTTP
de l'agent ; 0,512 s dans ceux de Tempo (puissances de deux). Avec un seuil qui n'est pas une borne, la
proportion serait une estimation.

### 12.2 Le budget d'erreur en chiffres

Avec 99,5 %, 0,5 % des événements peuvent échouer en 30 jours.

| Trafic | Événements en 30 jours | Budget (0,5 %) |
|---|---|---|
| 1 requête/s | 2 592 000 | 12 960 échecs |
| 10 requêtes/s | 25 920 000 | 129 600 échecs |

Si le trafic était constant et que tout échouait en même temps, le budget de 99,5 % équivaudrait à environ
3,6 heures de panne totale par mois (0,5 % de 720 h).

### 12.3 Comprendre le burn rate

```text
burn rate = proportion d'erreurs observée / (1 − objectif)
budget consommé = burn rate × durée de la fenêtre / 30 jours
```

Un **burn rate de 1** consomme exactement le budget en 30 jours. Un burn rate de 14,4 signifie un échec de
14,4 × 0,5 % = 7,2 % des requêtes : en une heure, 14,4 × 1 h / 720 h = **2 %** du budget du mois disparaît.

Chaque alerte exige **deux fenêtres** à la fois : la longue évite les fausses alertes dues à un pic bref, la courte
fait s'éteindre l'alerte rapidement une fois le problème terminé.

| Alerte | Fenêtres | Burn rate | Seuil à 99,5 % | Seuil à 99 % | Budget consommé | Action |
|---|---|---|---|---|---|---|
| `SLOErrorBudgetBurnFast` | 1 h et 5 min | 14,4 | 7,2 % | 14,4 % | 2 % en 1 h | page |
| | 6 h et 30 min | 6 | 3 % | 6 % | 5 % en 6 h | page |
| `SLOErrorBudgetBurnSlow` | 1 j et 2 h | 3 | 1,5 % | 3 % | 10 % en 1 jour | ticket |
| | 3 j et 6 h | 1 | 0,5 % | 1 % | 10 % en 3 jours | ticket |

Ce sont les valeurs du tableau 5-8 du chapitre « Alerting on SLOs » du
[SRE Workbook de Google](https://sre.google/workbook/alerting-on-slos/).

La page exige en plus **au moins 100 événements** dans la fenêtre longue, pour ne réveiller personne à cause d'un
seul échec sur un service peu sollicité (avec 3 requêtes, 1 erreur fait 33 %). Le ticket n'a pas ce minimum : un
seul échec sur un service à très faible trafic ouvre un ticket (choix assumé).

Une page s'éteint entre 5 et 30 minutes après la fin du problème (selon la paire qui s'est déclenchée) ; un
ticket, entre 2 et 6 heures après.

### 12.4 Exemples résolus

1. *`orders-service` se met à répondre 5xx à 23 % des requêtes après 5 heures saines.*
   La fenêtre de 5 min dépasse 7,2 % presque tout de suite, mais celle d'1 h est diluée par l'heure saine
   précédente : au bout de 5 minutes elle est à ~2,4 % et vers la 20e minute elle dépasse 7,2 %. Fenêtre de
   6 h : diluée (~1,6 %), n'atteint pas 3 %. **Page via la paire 1 h/5 min, environ 20 minutes après le début.**
2. *4 % d'erreurs pendant 6 heures.* 4 % < 7,2 % : la paire 1 h ne se déclenche pas. 4 % > 3 % : la paire 6 h,
   oui, quand la moyenne sur 6 h dépasse 3 %. **Page via la paire 6 h/30 min.**
3. *1 % d'erreurs pendant 7 heures* (burn rate 2). Aucune paire de page (1 % < 3 %). Paire 1 j/2 h : il faut
   1,5 %, pas de déclenchement. Paire 3 j/6 h : il faut 0,5 % dans les deux fenêtres, et les deux sont à ~1 %.
   **Ticket via la paire 3 j/6 h, jamais de page.**
4. *60 requêtes par heure, dont la moitié échouent.* Proportion énorme, mais 60 < 100 événements : **pas de
   page**, mais un ticket. Avec 120 requêtes par heure, il y a bien une page.
5. *`make slo-drill` : 200 requêtes, la moitié en 500.* Proportion de 50 %, burn rate 100, et 200 événements dans
   la dernière heure : **page en ~1 minute** (le temps que la métrique arrive et que la règle soit évaluée).

Les quatre premiers cas (et d'autres) sont dans `rules.test.yaml` et vérifiés à chaque `make test`.

### 12.5 Comment les règles sont écrites

Les règles ont deux niveaux : 60 règles d'enregistrement et 2 règles d'alerte.

**Règles d'enregistrement** (toutes les 30 s), pour chaque SLO et chaque fenêtre `5m, 30m, 1h, 2h, 6h, 1d, 3d` :

- `slo:objective:ratio{slo="..."}` : l'objectif en série constante (`vector(0.995)`).
- `slo:sli_error:ratio_rate<fenêtre>{service, slo}` : proportion de mauvais événements.
- `slo:sli_events:rate<fenêtre>{service, slo}` : événements par seconde (pour le minimum de 100).

Pour les SLO à « mauvais » événement (disponibilité) :

```promql
(sum by (service) (rate(mauvais[5m])) or (sum by (service) (rate(total[5m])) * 0))
/ sum by (service) (rate(total[5m]))
```

Le `or (total * 0)` est essentiel : si un service n'a jamais renvoyé de 5xx, la série d'erreurs **n'existe pas**,
et sans cette astuce la proportion serait « pas de données » au lieu de 0.

Pour les SLO à « bon » événement (latence) : `1 − (bucket{le="0.5"} / total)`.

**Règles d'alerte**, par exemple la paire 1 h/5 min :

```promql
(slo:sli_error:ratio_rate1h > on (slo) group_left () (14.4 * (1 - slo:objective:ratio)))
and
(slo:sli_error:ratio_rate5m > on (slo) group_left () (14.4 * (1 - slo:objective:ratio)))
and
(slo:sli_events:rate1h * 3600 >= 100)
```

`on (slo) group_left ()` associe chaque série `{service, slo}` à l'objectif de son `slo` (qui n'a pas de
`service`). Ainsi **une seule règle vaut pour tous les services et tous les SLO**. Chaque alerte porte dans ses
annotations `summary`, `description`, `runbook_url` et `dashboard` (lien vers le tableau de bord avec le service
déjà sélectionné).

### 12.6 Le générateur (`slo/generate.py`)

| Constante | Valeur | À quoi elle sert |
|---|---|---|
| `SLOS` | 4 entrées avec `objective`, `description`, `total` et `bad` ou `good` | définit les SLO |
| `PAGE` | `[("1h","5m",14.4), ("6h","30m",6)]` | paires qui réveillent |
| `TICKET` | `[("1d","2h",3), ("3d","6h",1)]` | paires de ticket |
| `WINDOWS` | les 7 fenêtres | règles d'enregistrement |
| `MIN_EVENTS_TO_PAGE` | 100 | trafic minimal pour la page |
| `RUNBOOK` | URL du runbook sur GitHub | annotation `runbook_url` |

Il écrit **deux** fichiers au même contenu : `slo/rules.yaml` (format de règles Prometheus, pour `promtool`) et
`prometheus-slo-values.yaml` (les mêmes règles en valeurs du chart Prometheus). Il contient un mini-écrivain YAML
pour ne pas dépendre de PyYAML en CI. Avec `--check`, il n'écrit rien et échoue si les fichiers diffèrent : la CI
détecte ainsi qu'on a modifié `generate.py` sans régénérer, ou édité à la main un fichier généré.

### 12.7 Ce que les SLO ne voient pas

Un consommateur **arrêté** ne traite rien : il n'y a pas de spans `CONSUMER`, ni bons ni mauvais, donc **aucun
budget d'erreur n'est consommé** et aucune alerte ne se déclenche. Cette PoC ne mesure pas le retard (*lag*) du
consumer group dans Event Hubs : c'est une limite connue (§18). En attendant, le panneau *Rate* de la ligne
*Event Hubs consumer* tombe à zéro.

Ils ne voient pas non plus un service sans trafic (pas de SLI) ni la saturation (CPU, mémoire, connexions).

### 12.8 Notifications

Alertmanager sépare `page` et `ticket`, mais les deux récepteurs sont **vides exprès** : il faut brancher
PagerDuty ou Opsgenie sur `page` et Jira, Teams ou Slack sur `ticket` dans `prometheus-values.yaml` (section
`alertmanager.config.receivers`).

Les alertes actives sont visibles dans Grafana (**Alerting → Alert rules**, et **Alerting → Active notifications**
avec *Choose Alertmanager* = `Alertmanager`, qui montre le récepteur de chacune) et dans l'interface
d'Alertmanager.

### 12.9 Modifier un SLO

1. Éditer `platform/observability/slo/generate.py`.
2. `python3 platform/observability/slo/generate.py` (régénère `rules.yaml` et `prometheus-slo-values.yaml`).
3. Ajuster ou ajouter des cas dans `rules.test.yaml` si les seuils changent.
4. `make test`.
5. `make observability` pour le charger dans Prometheus.

**Ne pas éditer les fichiers générés.**

---

## 13. Paramétrage complet

### 13.1 Makefile

| Variable | Défaut | Exemple |
|---|---|---|
| `PROFILE` | `golden-path` | `make up PROFILE=autre` |
| `CPUS` | `6` | `make cluster CPUS=4` |
| `MEMORY` | `8g` | `make cluster MEMORY=6g` |
| `MODE` | `http` | `make slo-drill MODE=event` |
| `SERVICES` | les deux exemples | `release:namespace:composants` |
| `CA_BUNDLE` | `.floci/ca-bundle.pem` | AC dont Terraform a besoin (`SSL_CERT_FILE`) |

Changer `PROFILE` ne change pas les scripts, qui utilisent le contexte `kubectl` courant. Réduire le CPU ou la
mémoire peut laisser des pods de la pile d'observabilité en `Pending`.

### 13.2 Terraform

| Variable | Défaut | Usage |
|---|---|---|
| `target` | `floci` | `floci` ou `azure` (validé) |
| `subscription_id` | `null` | Azure uniquement ; si `null`, `ARM_SUBSCRIPTION_ID` |
| `floci_metadata_host` | `localhost:4577` | API ARM de Floci-AZ (sans schéma ; le fournisseur utilise HTTPS) |
| `data_plane_host` | `host.minikube.internal` | nom par lequel les pods joignent l'émulateur |
| `floci_eventhub_namespace` | `emulatorNs1` | namespace Event Hubs de l'émulateur |
| `eventhub_amqp_port` / `sql_port` | `5672` / `1433` | ports de l'émulateur |
| `service_name` | `orders-service` | préfixe des ressources et nom de la base, 3 à 31 caractères (validé) |
| `team` | `platform` | étiquette |
| `location` | `westeurope` | région |
| `eventhub_name` / `eventhub_partitions` | `orders` / `4` | event hub (en local, il doit figurer dans `compose.yaml`) |
| `consumer_group` | `shipping` | consumer group du consommateur (en local, il doit figurer dans `compose.yaml`) |
| `oidc_issuer_url` | `https://kubernetes.default.svc.cluster.local` | émetteur OIDC du cluster ; doit commencer par `https://` (validé) |
| `workloads` | les deux services | `namespace`, `sql` (bool), `eventhubs` (`send`, `listen`, `none`, validé), `checkpoints` (bool) |
| `sql_deployer_ip` | `null` | Azure uniquement : IP autorisée dans le pare-feu SQL pour créer les utilisateurs |

Toutes les ressources portent les étiquettes `service`, `team`, `environment` (`local` ou `azure`),
`managed_by=terraform` et `golden_path=java-spring-boot`.

### 13.3 Chart

| Valeur | Défaut | Remarques |
|---|---|---|
| `owner.team`, `image.repository`, `image.tag` | **obligatoires** | |
| `image.pullPolicy` | `IfNotPresent` | `Always`, `IfNotPresent` ou `Never` |
| `nameOverride`, `fullnameOverride` | vides | attention : changent le nom du ServiceAccount (§8.4) |
| `serviceName` | nom de la release | `service.name` dans OTel |
| `replicaCount`, `containerPort` | 1, 8080 | |
| `service.type`, `service.port` | `ClusterIP`, 80 | |
| `environment` | `local` | `deployment.environment.name` |
| `resources` | 250m CPU, 512Mi / limite 1Gi | pas de limite CPU : la JVM ne subit pas de *throttling* au démarrage |
| `jvm.maxRamPercentage`, `jvm.extraOptions` | 75, vide | 25-85 |
| `probes.*` | chemins Actuator | `probes.enabled=false` les désactive |
| `env` | vide | variables propres à l'équipe |
| `azure.workloadIdentity.enabled` / `clientId` | `false` / vide | mode Workload Identity |
| `azure.sql.enabled` / `existingSecret` / `url` | `true` / `<release>-sql` / vide | `url` uniquement avec Workload Identity |
| `azure.eventHubs.enabled` / `existingSecret` / `namespace` | `true` / `<release>-eventhubs` / vide | `namespace` uniquement avec Workload Identity |
| `azure.eventHubs.eventHubName` / `consumerGroup` | `orders` / `$Default` | consommateurs : leur propre groupe |
| `azure.eventHubs.checkpointStore.enabled` / `existingSecret` / `accountName` / `containerName` | `false` / `<release>-checkpoints` / vide / `eventhub-checkpoints` | consommateurs uniquement ; `accountName` uniquement avec Workload Identity |
| `observability.enabled` | `true` | bouton d'arrêt d'urgence |
| `observability.agent.image` / `tag` / `jarPathInImage` | image de l'opérateur OTel / `2.11.0` / `/javaagent.jar` | |
| `observability.exporter.endpoint` / `protocol` | collecteur:4318 / `http/protobuf` | `grpc` utiliserait le 4317 |
| `observability.traces.sampler` / `samplerArg` | `parentbased_traceidratio` / `"1.0"` (100 %) | |
| `observability.metrics.exportIntervalMillis` | 30000 | minimum 5000 |
| `observability.logs.enabled` | `true` | |
| `observability.resourceAttributes`, `extraAgentOptions` | vides | |
| `podAnnotations`, `podLabels`, `nodeSelector`, `tolerations`, `affinity` | vides | |

### 13.4 SLO (`generate.py`)

Voir le tableau du §12.6.

---

## 14. Tests

La stratégie a quatre niveaux : **statiques** (rapides, sans cluster, en CI), **mutations** (les tests
détectent-ils une vraie erreur ?), **de bout en bout** (avec l'environnement démarré) et **exercices** (vrais
incidents).

### 14.1 Statiques (`make test`, sans cluster)

| Test | Ce qu'il vérifie | Résultat |
|---|---|---|
| `scripts/test-chart.sh` | `helm lint --strict`, manifestes valides avec `kubeconform`, injection de l'agent, câblage, Workload Identity, garde-fous | **32/32** |
| `terraform test` | mode Azure simulé : subjects, rôles et scopes, aucune clé, `helm_values`, SID ; et mode local | **5/5** |
| `generate.py --check` | règles générées à jour | OK |
| `promtool test rules` | incidents synthétiques contre les vraies règles | **SUCCESS** (8 scénarios) |

**`test-chart.sh` en détail :**

| Groupe | Cas |
|---|---|
| Lint | les deux fichiers d'exemple avec `--strict` |
| Manifestes valides (`kubeconform -strict`) | agent activé et désactivé, consommateur, Workload Identity pour le producteur et le consommateur |
| Agent | injecté par défaut ; le bouton d'arrêt d'urgence le retire |
| Câblage | le producteur a SQL et pas de magasin de checkpoints ; le consommateur a un magasin de checkpoints et son propre groupe, sans SQL |
| Workload Identity | ServiceAccount `<release>-java-service` avec le client ID, étiquette du webhook, aucun `secretKeyRef` ; en mode Secrets, rien de tout cela |
| Garde-fous (19 rejets) | équipe vide, `latest`, `JAVA_TOOL_OPTIONS`, deux `OTEL_*`, URL de datasource, chaîne Event Hubs, magasin de checkpoints, nom de conteneur invalide, agent flottant, pas de limite mémoire, Workload Identity sans client ID, avec client ID non GUID, avec URL à mot de passe, sans namespace, avec namespace FQDN, `AZURE_CLIENT_ID`, `SPRING_CLOUD_AZURE_CREDENTIAL_*`, namespace Event Hubs dans `env` |
| Acceptation | les variables propres à l'équipe fonctionnent toujours (avec `--set-string`) |

La fonction `reject` exige que l'erreur vienne **du schéma** : si le rendu échoue pour une autre raison, le test
échoue.

**`terraform test` en détail** (`tests/workload_identity.tftest.hcl`) : un `mock_provider "azurerm"` avec
`override_during = plan` renvoie des valeurs fictives déjà connues au `plan` (des ID au format ARM, car le
fournisseur les valide ; client ID `aabbccdd-...`) et chaque `run` ne fait qu'un `plan`. Ainsi aucun
*provisioner* (`sqlcmd`, `curl`) n'est exécuté.

| Cas | Vérifie |
|---|---|
| `azure_trusts_each_service_account` | subjects exacts `system:serviceaccount:orders:orders-service-java-service` et celui de `shipping` ; émetteur du cluster et audience `api://AzureADTokenExchange` |
| `azure_grants_least_privilege` | exactement trois attributions (Sender, Receiver, Blob Data Contributor) ; scope = event hub et conteneur ; seul `orders-service` a un utilisateur SQL |
| `azure_has_no_keys_or_passwords` | pas de SAS, pas de clé de stockage, SQL en Entra ID uniquement et sans mot de passe ; aucune chaîne ni mot de passe dans les sorties |
| `azure_helm_values_are_complete` | client ID, JDBC avec `ActiveDirectoryDefault`, consommateur avec son groupe et son magasin de checkpoints, producteur sans ; SID `0xDDCCBBAAFFEE22113344556677889900` |
| `floci_keeps_secrets_mode` | en local : 2 identités et 3 rôles enregistrés, pas d'administrateur Entra ni d'utilisateurs SQL, Blob en Shared Key |

**`rules.test.yaml` en détail :** chaque scénario alimente des séries synthétiques minute par minute
(`'0+1000x90'` = +1000 événements par minute pendant 90 minutes) et vérifie quelles alertes existent à un instant
donné.

| Scénario | Résultat attendu |
|---|---|
| service sain, sans séries 5xx ; sondes en échec | proportion 0 (et non « pas de données »), aucune alerte |
| panne brutale de 23 % après 5 h saines | page via 1 h/5 min vers ~20 min, pas avant |
| 4 % pendant 6 h | page via 6 h/30 min |
| fuite lente de 1 % pendant 7 h | jamais de page ; ticket via 3 j/6 h |
| 2 jours sains et une journée à 2 % | seulement la paire 1 j/2 h |
| faible trafic (60/h, moitié d'erreurs) | pas de page, un ticket ; à 120/h, page |
| latence : 60 % au-dessus de 500 ms pendant 15 min | page `http-latency` |
| consommateur : un tiers des événements échouent | page du consommateur seulement, pas du producteur sain |

### 14.2 Mutations (les tests détectent-ils de vraies erreurs ?)

Un test qui n'échoue jamais ne prouve rien. Des erreurs délibérées ont été introduites dans le code et on a vérifié
qu'un test échouait :

| Cible | Changements délibérés | Détectés |
|---|---|---|
| Terraform (`terraform test`) | 17 : subject, audience, rôles, scopes, SID, clés activées, sorties avec secrets... | **17/17** |
| Règles de SLO (`promtool test rules`) | 11 : les 4 burn rates, le seuil de volume, 2 objectifs, le bucket `le`, `or` → `and`, `STATUS_CODE`, filtre actuator | **11/11** |

C'est ainsi qu'on a trouvé des tests de SLO qui ne détectaient rien parce qu'un scénario déclenchait plusieurs
paires de fenêtres à la fois (§17).

### 14.3 De bout en bout (`make smoke`)

`scripts/smoke-test.sh` attend que les deux Deployments soient prêts et lance un pod temporaire
`curlimages/curl:8.11.1` **dans** le cluster (il utilise ainsi les noms DNS internes). Chaque vérification est
réessayée 24 fois toutes les 5 s.

| # | Vérification | Comment |
|---|---|---|
| 1 | app : requête SQL + envoi Event Hubs | `GET /order` renvoie `ok ...` |
| 2 | Tempo : trace de cette exécution | TraceQL `GET /order` sans erreur depuis le début du test |
| 3 | Prometheus : métriques HTTP | `http_server_request_duration_seconds_count{http_route="/order"}` |
| 4 | Loki : log de l'app | `{service_name="orders-service"} \|= "order processed"` |
| 5 | Loki : le consommateur a consommé | `{service_name="shipping-service"} \|= "order shipped"` |
| 6 | Tempo : **une** trace producteur → Event Hubs → consommateur | TraceQL `{...GET /order} >> {...shipping-service && kind=consumer && status!=error}` |
| 7 | Prometheus : alertes de SLO chargées | `/api/v1/rules` contient `SLOErrorBudgetBurnFast` |
| 8 | SLO `http-availability` calculé | `slo:sli_error:ratio_rate5m{service="orders-service"}` |
| 9 | SLO `events-availability` calculé | idem pour `shipping-service` |
| 10 | Alertmanager connecté | `/api/v1/alertmanagers` en a un actif |
| 11 | Grafana : tableau de bord provisionné | `"provisioned":true` |
| 12 | Grafana : le tableau de bord liste le service | `label_values(target_info, job)` contient `/orders-service` |

La vérification 6 prouve que la trace traverse Event Hubs. Le script accepte des arguments
(`[release] [namespace] [consommateur] [namespace du consommateur]`) pour tester un autre service ; avec `""`
comme consommateur, ses vérifications sont sautées.

### 14.4 Exercices (ils provoquent de vrais incidents)

| Commande | Ce qu'elle fait | Alerte attendue | Temps observé |
|---|---|---|---|
| `make slo-drill` | 200 requêtes, une sur deux avec `?fail=http` | `SLOErrorBudgetBurnFast` d'`orders-service` / `http-availability` | ~55 s |
| `make slo-drill MODE=event` | 200 requêtes, une sur deux avec `?fail=event` | celle de `shipping-service` / `events-availability` | ~60 s |

Fonctionnement : un pod `curl` temporaire génère le trafic et interroge l'API d'Alertmanager toutes les 5 s
(jusqu'à 6 minutes) jusqu'à voir l'alerte **routée vers le récepteur `page`** (ce qui teste aussi le routage).

Les alertes de SLO restent actives un moment après (la page entre 5 et 30 minutes ; le ticket, des heures). Si la
page est déjà active, l'exercice refuse de s'exécuter (`SKIP`) : il ne prouverait rien.

### 14.5 Intégration continue (`.github/workflows/ci.yml`)

Elle s'exécute à chaque *pull request* et à chaque *push* sur `main`. Trois jobs en parallèle :

| Job | Étapes |
|---|---|
| `chart` | Helm 3.17.3, `test-chart.sh`, tableaux de bord en JSON valide avec `uid` |
| `slo` | `generate.py --check`, `promtool check rules`, `promtool test rules` |
| `terraform` | Terraform 1.17.3, `fmt -check`, `init -lockfile=readonly`, `validate`, `test` |

Bonnes pratiques appliquées : actions figées par **empreinte de commit** (pas par tag, qui peut bouger),
`permissions: contents: read`, `persist-credentials: false`, `timeout-minutes` et une `concurrency` qui annule les
exécutions plus anciennes de la même branche. La CI ne démarre ni Floci-AZ ni cluster : le bout en bout se teste
en local.

### 14.6 Cycle complet final (environnement recréé depuis zéro)

Exécuté avec le code final (`make down` préalable, images `0.3.0`, chart 0.2.0) :

| Étape | Résultat |
|---|---|
| `make up` depuis zéro | **OK en 358 s** : `terraform apply` de 16 ressources et smoke test **12/12** |
| `make slo-drill` (HTTP) | **PASS** : page d'`orders-service` / `http-availability` en ~55 s, route `page` |
| `make slo-drill MODE=event` | **PASS** : page de `shipping-service` / `events-availability` en ~60 s, route `page` |
| Smoke test après les incidents | **12/12** |
| Consommateur | 202 événements traités, **100/100 échecs comptabilisés**, 0 avertissement en dehors de ces 100 erreurs, 0 perte de partition, **4/4 partitions** avec consommateur |
| Secrets dans le cluster | seulement ceux nécessaires : `orders-service-sql`, `orders-service-eventhubs`, `shipping-service-eventhubs`, `shipping-service-checkpoints` |
| `make test` | chart **32/32**, `terraform test` **5/5**, règles SLO à jour, promtool **SUCCESS** |
| `make down` | aucun reste (ni conteneurs ni profil minikube) |
| Navigateur (Playwright 1.65.3 face à Grafana 13) | tableau de bord RED avec données ; dans *Active notifications*, les alertes des deux services routées vers `page` et `ticket` |

Autres vérifications : l'exercice avec la page déjà active répond `SKIP` ; avec
`created-timestamp-zero-ingestion`, `increase()` compte la première rafale d'une nouvelle série (≈51 sur 50 à
cause de l'extrapolation ; avant, 0) ; `create-k8s-secrets.sh` sans état s'arrête sans créer le Secret ; le
`helm_values` réel de Floci-AZ se rend dans le chart sans aucun `secretKeyRef`.

---

## 15. Exercices pratiques

Chaque exercice indique ce qu'il demande et ce qu'il faut observer. Faites-les dans l'ordre ; à la fin, remettez
l'environnement dans son état initial.

### Exercice 1. Ce que sait Terraform (demande `make azure`)

```bash
terraform -chdir=infra/terraform state list
terraform -chdir=infra/terraform state show 'azurerm_federated_identity_credential.workload["shipping-service"]'
terraform -chdir=infra/terraform output -json workload_identity_client_ids
terraform -chdir=infra/terraform output -json helm_values | jq '."shipping-service"'
```

**Observez :** le `subject` de l'identifiant fédéré et le nom du ServiceAccount que créerait le chart.
**Question :** pourquoi y a-t-il 3 attributions de rôle et non 4 ? Quel service n'a pas de rôle Blob, et pourquoi ?

### Exercice 2. Un plan du mode Azure sans Azure (sans environnement)

```bash
terraform -chdir=infra/terraform init -backend=false
terraform -chdir=infra/terraform test -verbose
```

**Observez :** les plans de chaque cas. Remplacez temporairement dans `workload-identity.tf` le rôle
`"Azure Event Hubs Data Sender"` par `"Azure Event Hubs Data Owner"` et relancez : `azure_grants_least_privilege`
doit échouer. Annulez la modification.

### Exercice 3. Calculer un SID à la main (sans environnement)

Avec le client ID `aabbccdd-eeff-1122-3344-556677889900`, écrivez sur papier le SID en suivant le §8.6 (inversez
les octets des trois premiers groupes). Puis vérifiez :

```bash
python3 -c "import uuid; print('0x' + uuid.UUID('aabbccdd-eeff-1122-3344-556677889900').bytes_le.hex().upper())"
```

**Observez :** `bytes_le` est exactement l'ordre des octets d'un GUID Windows. Comparez avec
`local.workload_sql_sids` dans `workload-identity.tf` et avec le cas `azure_helm_values_are_complete`.

### Exercice 4. Entrer dans SQL Server à la main (demande `make azure`)

Refaites à la main ce que fait l'initialisation de Terraform :

```bash
sql=$(docker ps --format '{{.Names}}' --filter name=floci-az-sql- | head -1)
docker exec -e SQLCMDPASSWORD="$(terraform -chdir=infra/terraform output -raw sql_password)" "$sql" \
  /opt/mssql-tools18/bin/sqlcmd -C -S localhost -U sqladmin -d orders_service \
  -Q "SELECT SUSER_NAME() AS login, DB_NAME() AS db, IS_ROLEMEMBER('db_owner') AS owner"
```

**Observez :** le login est `sqladmin`, la base `orders_service`, et il est `db_owner`. **Question :** qu'est-ce
qui change sur Azure (§8.6) et pourquoi est-ce mieux ?

### Exercice 5. Générer le chart (sans environnement)

```bash
helm template shipping-service charts/java-service \
  -f charts/java-service/examples/shipping-service-local.yaml > /tmp/shipping.yaml
grep -n -A1 -E 'JAVA_TOOL_OPTIONS|OTEL_RESOURCE_ATTRIBUTES|CONSUMERGROUP|CHECKPOINTSTORE' /tmp/shipping.yaml
```

Recommencez en ajoutant les valeurs Workload Identity qu'utilise `test-chart.sh` (variable `WI`) et comparez : le
`ServiceAccount` apparaît, ainsi que l'étiquette `azure.workload.identity/use`, les `secretKeyRef` disparaissent et
`SPRING_CLOUD_AZURE_EVENTHUBS_NAMESPACE` apparaît.

### Exercice 6. Casser les garde-fous (sans environnement)

```bash
V=charts/java-service/examples/orders-service-local.yaml
helm template x charts/java-service -f $V --set image.tag=latest
helm template x charts/java-service -f $V --set env.OTEL_SERVICE_NAME=autre
helm template x charts/java-service -f $V --set env.AZURE_CLIENT_ID=x
helm template x charts/java-service -f $V --set azure.workloadIdentity.enabled=true
helm template x charts/java-service -f $V --set observabilty.enabled=false | grep -c javaagent
```

**Observez :** chaque message indique le chemin de la valeur et la règle enfreinte ; cherchez-la dans
`values.schema.json`. La dernière commande **n'échoue pas** : la faute de frappe `observabilty` est ignorée et
l'agent reste injecté. Qu'ajouteriez-vous au schéma pour la rejeter ?

### Exercice 7. Le bouton d'arrêt d'urgence (demande `make app`)

```bash
helm -n orders upgrade orders-service charts/java-service \
  -f charts/java-service/examples/orders-service-local.yaml --set observability.enabled=false
kubectl -n orders get deploy orders-service-java-service -o yaml | grep -E 'otel-agent|javaagent'
```

**Observez :** l'annotation passe à `disabled`, il n'y a plus d'initContainer et les nouvelles requêtes ne
génèrent pas de traces. **Rétablissez :** `make app`.

### Exercice 8. Suivre une requête (demande `make up`)

1. Port-forward de Grafana et d'`orders-service` (§5.7), puis envoyez 5 requêtes.
2. Explore → Tempo → `{resource.service.name="orders-service"}` : ouvrez une trace. Repérez les spans
   `GET /order`, la requête SQL, `send orders`, `process orders` et `checkpoint orders` (les deux derniers venant
   de `shipping-service`).
3. Depuis le span de `shipping-service`, utilisez *Logs for this span* : `order shipped` doit apparaître.
4. Regardez les attributs de ressource du span : `k8s.pod.name`, `service.namespace`, `service.version`.

### Exercice 9. PromQL pas à pas (demande `make up`)

Dans Explore → Prometheus, lancez chaque requête et comprenez-la :

```promql
http_server_request_duration_seconds_count                       # compteurs bruts : regardez l'étiquette job
rate(http_server_request_duration_seconds_count[5m])             # requêtes par seconde
sum by (job) (rate(http_server_request_duration_seconds_count[5m]))
target_info                                                      # attributs de ressource non promus
traces_spanmetrics_calls_total{span_kind="SPAN_KIND_CONSUMER"}   # événements traités, par status_code
slo:sli_error:ratio_rate5m                                       # proportion d'erreurs par service et SLO
slo:sli_error:ratio_rate1h / on (slo) group_left () (1 - slo:objective:ratio)   # le burn rate sur 1 h !
```

### Exercice 10. Provoquer une page (demande `make up`)

```bash
make slo-drill
kubectl -n observability port-forward svc/prometheus-alertmanager 9093:9093   # dans un autre terminal
```

**Observez** sur <http://localhost:9093> l'alerte avec `severity=page`, `service=orders-service`,
`slo=http-availability`. Dans Prometheus → Alerts, comparez `SLOErrorBudgetBurnFast` (active) et
`SLOErrorBudgetBurnSlow`. Calculez le burn rate à la main : 50 % d'erreurs / 0,5 % = 100.
Créez un silence de 30 minutes pour `service="orders-service"` et regardez l'alerte passer en silencieuse.
Ensuite, avec `make slo-drill MODE=event`, cherchez dans Tempo le span `process orders` en erreur, avec
l'exception enregistrée.

### Exercice 11. Ajouter un cas de test de règles (sans environnement)

Dans `rules.test.yaml`, copiez le scénario du service sain et modifiez la série 5xx pour que 10 % des requêtes
échouent pendant 10 minutes. Avant de lancer, **prédisez** : page ? via quelle paire ? Puis :

```bash
docker run --rm -v "$PWD/platform/observability/slo:/slo:Z" --entrypoint promtool \
  prom/prometheus:v3.16.0 test rules /slo/rules.test.yaml
```

Ajustez `exp_alerts` jusqu'à ce que le test passe et comprenez chaque différence. Annulez si vous ne voulez pas le
garder.

### Exercice 12. Modifier un SLO correctement (sans environnement)

Dans `generate.py`, passez l'objectif de `http-latency` à `0.995`. Lancez `make test` **sans** régénérer :
`generate.py --check` doit échouer. Régénérez, relancez et regardez quels tests de `rules.test.yaml` échouent
maintenant et pourquoi (le seuil de la page passe de 14,4 % à 7,2 %). Annulez avec `git checkout -- platform/`.

---

## 16. Questions d'auto-évaluation

Essayez de répondre sans regarder, puis ouvrez la réponse.

<details><summary>1. Pourquoi l'agent est-il copié par un initContainer plutôt qu'inclus dans l'image ?</summary>

Pour que la plateforme puisse mettre à jour ou désactiver l'agent en changeant une valeur du chart, sans
qu'aucune équipe ne reconstruise son image. La version est fixée à un seul endroit (`observability.agent.tag`).
</details>

<details><summary>2. Comment la JVM charge-t-elle l'agent si l'ENTRYPOINT est seulement <code>java -jar /app.jar</code> ?</summary>

Par la variable `JAVA_TOOL_OPTIONS`, que la JVM lit seule au démarrage et qui contient `-javaagent:...`.
</details>

<details><summary>3. Qu'est-ce qui permet à une seule trace de traverser Event Hubs ?</summary>

Le SDK Azure, instrumenté par l'agent, enregistre le contexte de trace dans les propriétés de l'événement à
l'envoi ; l'`EventProcessorClient` du consommateur le lit et crée le span `process orders` avec le même
`trace_id`.
</details>

<details><summary>4. Pourquoi le consommateur intercepte-t-il les exceptions et marque-t-il le span à la main ?</summary>

Une exception qui s'échappe de `processEvent` fait fermer la partition par le SDK (dans l'émulateur, la partition
restait bloquée). En l'interceptant, personne ne marquerait le span en échec : l'application le fait donc avec
`Span.current().setStatus(StatusCode.ERROR, ...)`, et c'est ce que compte le SLO `events-availability`.
</details>

<details><summary>5. Pourquoi un consommateur arrêté ne déclenche-t-il pas les alertes de SLO ?</summary>

Parce qu'il ne traite aucun événement : pas de spans `CONSUMER`, ni bons ni mauvais. Sans événements, pas de
proportion d'erreurs. Il faudrait mesurer le lag du consumer group, ce que cette PoC ne fait pas.
</details>

<details><summary>6. Avec un objectif de 99 %, quelle proportion d'erreurs sur la dernière heure (et sur 5 minutes) déclenche la page rapide ?</summary>

14,4 × 1 % = 14,4 %, dans les deux fenêtres, avec en plus au moins 100 événements dans la dernière heure.
</details>

<details><summary>7. À quoi sert <code>or (total * 0)</code> dans les règles de disponibilité ?</summary>

Si un service n'a jamais renvoyé de 5xx, la série d'erreurs n'existe pas et la division donnerait « pas de
données ». Avec le `or`, on utilise une série à 0 et la proportion vaut 0.
</details>

<details><summary>8. Pourquoi le SLO de latence des événements utilise-t-il 512 ms et non 500 ms ?</summary>

Parce que les buckets de l'histogramme des span metrics de Tempo sont des puissances de deux ; 0,512 s est une
borne de bucket, 0,5 s non. Le seuil doit coïncider avec un bucket pour que la proportion soit exacte.
</details>

<details><summary>9. Pourquoi le consumer group s'appelle-t-il <code>shipping</code>, en minuscules, et non <code>$Default</code> ?</summary>

Chaque consommateur a besoin de son propre groupe pour lire tous les événements sans gêner les autres. De plus,
`EventProcessorClient` met le nom en minuscules et l'émulateur (contrairement à Azure) est sensible à la casse : un
processeur sur `$Default` ne recevait rien.
</details>

<details><summary>10. Pourquoi le nom du ServiceAccount est-il si important sur AKS ?</summary>

Parce que l'identifiant fédéré de chaque identité n'accepte qu'un seul *subject* :
`system:serviceaccount:<namespace>:<release>-java-service`. Si le chart créait un autre nom, Entra ID rejetterait
le jeton et le pod ne pourrait pas s'authentifier.
</details>

<details><summary>11. Pourquoi les utilisateurs SQL sont-ils créés <code>WITH SID</code> et non <code>FROM EXTERNAL PROVIDER</code> ?</summary>

`FROM EXTERNAL PROVIDER` oblige le serveur SQL à interroger Microsoft Graph, avec les droits nécessaires. Le SID
se calcule à partir du client ID de l'identité : aucune permission Graph n'est nécessaire.
</details>

<details><summary>12. En local, quels contrôles d'identité sont vraiment appliqués et lesquels ne le sont pas ?</summary>

La répartition des Secrets (chaque service ne reçoit que les siens) et le mot de passe SQL sont appliqués. Les
rôles RBAC (seulement enregistrés), les clés SAS (l'émulateur ne les vérifie pas) et l'échange de jetons ne le
sont pas.
</details>

<details><summary>13. Que ferait la CI si quelqu'un éditait <code>rules.yaml</code> à la main ?</summary>

`generate.py --check` échouerait, car le fichier ne correspondrait plus à ce que génère le script.
</details>

<details><summary>14. Pourquoi <code>job</code> vaut-il <code>orders/orders-service</code> ?</summary>

Prometheus construit `job` comme `<service.namespace>/<service.name>` en recevant de l'OTLP, et le chart met
`service.namespace` = équipe (`orders`) et `service.name` = release.
</details>

<details><summary>15. Terraform échoue avec <code>x509: certificate signed by unknown authority</code>. Pourquoi, et que faire ?</summary>

Floci-AZ utilise sa propre AC et Terraform ne l'approuve pas. `./infra/floci/trust-ca.sh` puis
`export SSL_CERT_FILE=$PWD/.floci/ca-bundle.pem` dans ce terminal (ou `--system` pour l'installer).
</details>

<details><summary>16. Pourquoi <code>terraform test</code> utilise-t-il <code>override_during = plan</code> ?</summary>

Avec des mocks, un `apply` exécute pour de vrai les *provisioners* (`sqlcmd`, `curl`). En `plan`, ils ne
s'exécutent pas, mais les valeurs simulées doivent être connues dès le plan pour que les assertions puissent les
lire.
</details>

---

## 17. Problèmes rencontrés et solutions

| Symptôme | Cause | Solution | Leçon |
|---|---|---|---|
| Le consommateur ne recevait rien sur `$Default` | l'émulateur est sensible à la casse et le SDK met le groupe en minuscules | consumer group dédié en minuscules (`shipping`) | un émulateur n'est pas Azure : tester le chemin complet |
| Partitions bloquées après un échec dans le consommateur | une exception qui s'échappe de `processEvent` ferme la partition ; dans l'émulateur, boucle de `LOST_PARTITION_OWNERSHIP` | intercepter l'exception, marquer le span en erreur et checkpoint dans `finally` | le contrat avec les équipes naît des pannes |
| Le consommateur autoconfiguré ne consommait pas | avec `account-name`, Spring Cloud Azure utilise `<compte>.blob.core.windows.net` | point de terminaison de l'émulateur dans le Secret (`endpoint`) | |
| `azurerm` appelait `*.core.windows.net` | lecture du plan de données du stockage | `data_plane_available = !local.is_emulator` | |
| Le premier exercice HTTP ne déclenchait pas de page | `rate()` ignore la première hausse d'une nouvelle série OTLP | `created-timestamp-zero-ingestion` dans Prometheus | |
| Tests de SLO qui ne détectaient pas les mutations | un scénario déclenchait plusieurs paires de fenêtres | un scénario isolé par paire | tester les tests par mutation |
| Secrets créés vides | `terraform output` sans état réussit et n'affiche rien | lire les sorties d'abord et refuser les valeurs vides | |
| SID SQL avec le préfixe `0X` | `upper()` appliqué aussi au préfixe | `0x` + hexadécimal en majuscules | |
| `terraform test` exécutait `sqlcmd` | avec des mocks, `apply` exécute les *provisioners* | tests en `plan` avec `override_during = plan` et ID simulés au format ARM | |
| Un test du schéma échouait avec `--set` et le nombre 5 | Helm le convertit en entier | `--set-string` | |
| `pattern must be a valid regex` | les expressions de Helm (Go RE2) n'acceptent pas le *lookahead* | `pattern` + `not` | tester le schéma avec `helm lint` |
| Charts `grafana/grafana` et `grafana/tempo` obsolètes | déplacés vers `grafana-community` | nouveau dépôt ; composants du collecteur renommés (`otlp_grpc`, `otlp_http`, `k8s_attributes`) | |
| Le smoke test échouait après un `make up` répété | `minikube start` redémarrait tous les pods | ne pas démarrer si `minikube status` est bon ; attendre les pods Ready | |
| Grafana 13 ne chargeait pas ses plugins dans les tests navigateur | Playwright 1.49 trop ancien (fausse alerte) | Playwright 1.65.3 | vérifier le navigateur avant d'accuser le tableau de bord |
| Le runbook disait qu'une page s'éteint en 5 min | avec la paire 6 h/30 min, cela peut prendre 30 min | texte corrigé | |
| Test intermittent dans `test-chart.sh` | course entre `pipefail` et `grep -q` (SC2337) | entrée sans pipe (`<<<`) | |

Au démarrage, le collecteur peut journaliser `connection refused` tant que Tempo démarre. Cela se stabilise tout
seul.

---

## 18. Limites

**Par rapport à Azure réel**

- `target=azure` n'a jamais été exécuté. L'échange de jetons Workload Identity, les vrais rôles et les
  utilisateurs SQL (`CREATE USER ... WITH SID`) ne sont pas testés : attendez-vous à quelques corrections lors de
  la première exécution.
- La mutation du pod par le webhook Workload Identity n'a pas été testée en local : installer le webhook
  (admission à l'échelle du cluster) dans minikube demande une autorisation explicite.
- Le cluster AKS n'est pas créé : on attend un cluster existant avec
  `--enable-oidc-issuer --enable-workload-identity`.
- `AllowAzureServices` (0.0.0.0) ouvre le pare-feu SQL à tout Azure ; en production, point de terminaison privé.
- Pas de backend distant pour l'état Terraform.
- Une seule base de données et un seul event hub pour tous les services.

**De l'environnement local**

- Floci-AZ : Event Hubs n'est pas exposé via ARM ; les consumer groups sont sensibles à la casse ; Blob est servi
  par chemin sur le port 4577 ; les rôles sont enregistrés mais pas appliqués ; pas d'échange de jetons fédérés.
- L'application se connecte à SQL en `sqladmin` (`db_owner`), avec `trustServerCertificate=true`.
- Les ports 4577, 1433 et 5672 écoutent sur toutes les interfaces : ne pas utiliser sur un réseau non fiable.
- Floci-AZ garde ses ressources en mémoire et la base SQL ne survit pas à un redémarrage de son conteneur.
- Grafana `admin/admin`, une réplique de tout, échantillonnage à 100 %, rétention courte, Alertmanager sans
  persistance.

**De l'observabilité**

- Le lag du consumer group n'est pas mesuré : un consommateur arrêté ne déclenche aucune alerte (§12.7).
- Les métriques des consommateurs viennent des traces : sous 100 % d'échantillonnage, elles sous-estiment la
  réalité.
- Un service sans trafic ne produit pas de SLI.
- Pas d'alertes de saturation (CPU, mémoire, connexions).
- Les récepteurs d'Alertmanager sont vides.
- SLO calibrés avec du trafic de laboratoire : les objectifs sont raisonnables, mais il faut les ajuster sur des
  données réelles.

**De la plateforme**

- Le schéma ne rejette pas les clés inconnues : une faute de frappe dans une valeur est ignorée en silence.
- Pas d'autoscaling, de `PodDisruptionBudget` ni de `NetworkPolicy`.
- `make app` réutilise le tag de l'image : après un changement de code, il faut incrémenter `image.tag`.
- Pas de scaffolding pour créer un nouveau service ni de CI d'images.

---

## 19. Faire évoluer la plateforme

### 19.1 Ajouter un service

1. Créer l'application en respectant le [contrat](#104-contrat-avec-les-équipes) et son `Dockerfile`, dans
   `examples/<release>/`.
2. L'ajouter à `workloads` dans Terraform (`namespace`, `sql`, `eventhubs`, `checkpoints`).
3. S'il consomme des événements : un consumer group dédié en minuscules, dans `compose.yaml`
   (`FLOCI_AZ_SERVICES_EVENT_HUB_CONSUMER_GROUPS`) et dans Terraform (il n'y a aujourd'hui qu'une variable
   `consumer_group` : un second consommateur oblige à l'étendre).
4. Créer `charts/java-service/examples/<release>-local.yaml`.
5. Ajouter `<release>:<namespace>:<composants>` à `SERVICES` dans le `Makefile`.
6. `make azure app smoke`.

Le tableau de bord et les SLO apparaissent tout seuls.

### 19.2 Mettre à jour l'agent ou un composant

L'agent instrumente le code en cours d'exécution : traitez un changement de version comme un changement en
production. Changer une version, `make test`, `make down && make up` et les deux exercices.

### 19.3 Passer sur Azure réel

Prérequis : un cluster AKS avec `--enable-oidc-issuer --enable-workload-identity`, `az login`, `jq` et `sqlcmd`
(go-sqlcmd). Utiliser un état séparé :

```bash
export ARM_SUBSCRIPTION_ID=<abonnement>
ISSUER=$(az aks show -g <rg> -n <cluster> --query oidcIssuerProfile.issuerUrl -o tsv)
terraform -chdir=infra/terraform workspace new azure
terraform -chdir=infra/terraform apply -var target=azure -var oidc_issuer_url="$ISSUER" \
  -var sql_deployer_ip="$(curl -s https://ifconfig.me)"

terraform -chdir=infra/terraform output -json helm_values | jq '."orders-service"' > orders-azure.json
helm upgrade --install orders-service charts/java-service -n orders --create-namespace \
  -f charts/java-service/examples/orders-service-local.yaml -f orders-azure.json \
  --set environment=azure --set image.repository=<registre>/orders-service
```

- Le second `-f` remplace le bloc `azure` du premier (client ID, URL, namespace, compte).
- Le chart crée le ServiceAccount `<release>-java-service` avec le client ID et l'étiquette du pod ; le webhook
  d'AKS fait le reste.
- Revenir au local avec `terraform -chdir=infra/terraform workspace select default`.

### 19.4 Travail restant, par priorité

1. Première exécution sur un abonnement Azure avec AKS : Workload Identity, utilisateurs SQL et fournisseur réel.
2. Mesurer le lag des consumer groups et alerter sur les consommateurs arrêtés.
3. Brancher les récepteurs d'Alertmanager.
4. Rejeter les clés inconnues dans le schéma (`additionalProperties: false`).
5. Ajuster les objectifs des SLO sur du trafic réel.
6. Point de terminaison privé pour SQL et état Terraform distant.
7. Autoscaling, `PodDisruptionBudget`, `NetworkPolicy`, alertes de saturation.
8. Scaffolding des services et CI d'images.

---

## 20. Dépannage

### 20.1 Méthode

Quand quelque chose échoue, remontez la chaîne de dépendances de bas en haut :

```mermaid
flowchart LR
  a["Docker / Floci-AZ"] --> b["AC + Terraform (état)"] --> c["Secrets"] --> d["Démarrage du pod"] --> e["L'app répond"] --> f["La télémétrie arrive"] --> g["Règles / alertes"]
```

Commandes qui répondent presque toujours :

```bash
kubectl -n <ns> get pods                                  # état ?
kubectl -n <ns> describe pod <pod>                        # événements : Secrets, image, sondes
kubectl -n <ns> logs deploy/<release>-java-service -c app # l'application
kubectl -n <ns> logs deploy/<release>-java-service -c otel-agent   # la copie de l'agent (vide si tout va bien)
kubectl -n observability logs deploy/otel-collector       # la télémétrie arrive-t-elle ?
docker ps                                                 # Floci-AZ, SQL Server et Artemis tournent-ils ?
docker logs floci-az                                      # l'émulateur
```

### 20.2 Symptômes connus

| Symptôme | Que faire |
|---|---|
| `missing: ...` en lançant `make up` | installer l'outil (§5.0) |
| `port is already allocated` (4577, 1433, 5672) | un autre processus ou un ancien conteneur `floci-az-*` : `make down` ou `ss -ltnp` |
| `x509: certificate signed by unknown authority` dans Terraform | `./infra/floci/trust-ca.sh` et `export SSL_CERT_FILE=$PWD/.floci/ca-bundle.pem` |
| Terraform échoue sur des ressources « introuvables » | Floci-AZ a redémarré : `make down && make up` |
| `terraform output ... is empty` | pas d'état : `make azure` |
| `Login failed for user 'sqladmin'` | le conteneur SQL a été recréé : `terraform -chdir=infra/terraform apply -replace='terraform_data.floci_sql_bootstrap[0]'` (avec `SSL_CERT_FILE`) |
| `make test` échoue sur `terraform test` dans un clone propre | il manque `terraform -chdir=infra/terraform init -backend=false` (ou un `make azure` préalable) |
| Pod en `CreateContainerConfigError` | les Secrets manquent : `make app` |
| `ImagePullBackOff` | l'image n'est pas dans minikube : `make app` |
| Pod en `Pending` | manque de CPU ou de mémoire : `kubectl describe pod` ; vérifiez `CPUS` et `MEMORY` |
| Redémarrages par la sonde *startup* | l'app ne démarre pas en 150 s : regardez ses logs (connexion à SQL ou à Event Hubs) |
| `OOMKilled` | augmenter `resources.limits.memory` |
| `shipping-service` ne journalise pas `order shipped` | le consumer group doit être en minuscules et dans `FLOCI_AZ_SERVICES_EVENT_HUB_CONSUMER_GROUPS` |
| `LOST_PARTITION_OWNERSHIP` répété dans le consommateur | une exception s'est échappée du listener : revoir le contrat (§10.4) et redémarrer le pod |
| Pas de traces dans Tempo | `-c app` doit afficher `Picked up JAVA_TOOL_OPTIONS` ; regardez les logs du collecteur |
| `make slo-drill` répond `SKIP` | la page précédente est encore active : attendez jusqu'à 30 minutes |
| `DEPRECATED: The legacy builder` | avertissement à la construction des images ; ce n'est pas une erreur |
| Le collecteur journalise `connection refused` à l'installation | Tempo démarre encore ; cela se stabilise tout seul |

---

## 21. Versions et historique

### 21.1 Versions

| Composant | Version |
|---|---|
| Fedora (noyau) | 44 (7.3.6) |
| Docker | 29.10.1 |
| minikube / kubectl | 1.32.0 / 1.28.4 |
| Terraform / fournisseur azurerm / random | 1.17.3 / 4.81.0 (`~> 4.0`) / `~> 3.6` |
| Helm | 3.17.3 |
| Floci-AZ | 0.18.0 |
| SQL Server / Artemis (conteneurs créés par Floci-AZ) | 2025 / 2.57.0 |
| Java / Spring Boot / Spring Cloud Azure | 21 / 3.4.1 / 5.19.0 |
| Agent OpenTelemetry | 2.11.0 |
| Prometheus / Loki / Tempo / Grafana / Collector | 3.16.0 / 3.6.20 / 3.1.1 / 13.3.2 / 0.166.0 |
| Images de test | `curlimages/curl:8.11.1`, `ghcr.io/yannh/kubeconform:v0.6.7`, `prom/prometheus:v3.16.0` (promtool), Playwright 1.65.3 |

### 21.2 Historique du travail

| # | Commit | Étape | Contenu |
|---|---|---|---|
| 0 | `c2c805d` … `5d4ea55` | Base | chart, Terraform face à Floci-AZ, application d'exemple, CI, README, licence |
| 1 | `e97ba96` | Corrections | garde-fou `env` renforcé, charts d'observabilité figés, `trust-ca.sh` portable |
| 2 | `5a0c61e` | `make up` / `make down` | toute la PoC en une commande, étapes idempotentes |
| 3 | `bfe2bda` | Consommateur Event Hubs | `shipping-service`, checkpoints dans Blob, une seule trace de bout en bout |
| 4 | `6f2e47b` | Tableau de bord RED | Rate, Errors, Duration pour HTTP et le consommateur, avec exemplars vers Tempo |
| 5 | `4622761` | SLO et alertes | 4 SLO, alertes multi-burn-rate, Alertmanager, runbook, exercices |
| 6 | `42dcfd5` | Workload Identity | identité par service, aucune clé sur Azure, applications sans chaîne de connexion dans le code |

Règle appliquée à chaque étape : **aucun changement n'est proposé au commit sans avoir été réellement testé**
(de bout en bout quand il touche à l'exécution).
