# Golden Path Java en AKS · Documento de referencia y guía de formación

> Estado a 9 de diciembre de 2026. Versión en francés: [rapport-poc.fr.md](rapport-poc.fr.md).
> Resumen rápido en inglés: [README](../README.md). Runbook: [slo-burn](runbooks/slo-burn.md).

Este documento explica **todo** el repositorio: qué hace cada fichero, por qué se hizo así, cómo
comprobarlo con tus propios ojos y qué ejercicios hacer para aprenderlo. Está pensado para leerse con el
código abierto al lado.

## Índice

0. [Cómo estudiar con este documento](#0-cómo-estudiar-con-este-documento)
1. [Qué es esto y para qué sirve](#1-qué-es-esto-y-para-qué-sirve)
2. [Conceptos para principiantes](#2-conceptos-para-principiantes)
3. [Arquitectura](#3-arquitectura)
4. [Estructura del repositorio, fichero a fichero](#4-estructura-del-repositorio-fichero-a-fichero)
5. [Puesta en marcha paso a paso](#5-puesta-en-marcha-paso-a-paso)
6. [El Makefile por dentro](#6-el-makefile-por-dentro)
7. [Infraestructura: Floci-AZ y Terraform](#7-infraestructura-floci-az-y-terraform)
8. [Identidad y permisos (Workload Identity)](#8-identidad-y-permisos-workload-identity)
9. [El chart Helm `java-service`](#9-el-chart-helm-java-service)
10. [Las aplicaciones de ejemplo](#10-las-aplicaciones-de-ejemplo)
11. [Observabilidad](#11-observabilidad)
12. [SLOs y alertas](#12-slos-y-alertas)
13. [Parametrización completa](#13-parametrización-completa)
14. [Pruebas](#14-pruebas)
15. [Ejercicios prácticos](#15-ejercicios-prácticos)
16. [Preguntas de autoevaluación](#16-preguntas-de-autoevaluación)
17. [Problemas encontrados y soluciones](#17-problemas-encontrados-y-soluciones)
18. [Limitaciones](#18-limitaciones)
19. [Cómo evolucionar la plataforma](#19-cómo-evolucionar-la-plataforma)
20. [Resolución de problemas](#20-resolución-de-problemas)
21. [Versiones e historia](#21-versiones-e-historia)

---

## 0. Cómo estudiar con este documento

### 0.1 Ruta de aprendizaje recomendada

Cada etapa se apoya en la anterior. No hace falta terminar una para mirar la siguiente, pero el orden
evita encontrarse términos sin explicar.

| Etapa | Lee | Haz | Sabrás |
|---|---|---|---|
| 1. Visión general | §1, §2, §3 | dibuja de memoria el diagrama de §3.1 | qué piezas hay y cómo se hablan |
| 2. Arrancar | §5, §6 | `make up` y sigue cada paso con las verificaciones | levantar y destruir el entorno |
| 3. Infraestructura | §7 | ejercicios 1 y 4 (§15) | qué crea Terraform y cómo llegan los datos a Kubernetes |
| 4. Seguridad | §8 | ejercicios 2 y 3 | cómo entra un pod en Azure sin ningún secreto |
| 5. Despliegue | §9, §10 | ejercicios 5, 6 y 7 | qué genera el chart y cómo se inyecta el agente |
| 6. Telemetría | §11 | ejercicios 8 y 9 | seguir una petición en trazas, métricas y logs |
| 7. Fiabilidad | §12 | ejercicios 10 y 11 | leer un SLO, calcular un burn rate y provocar una alerta |
| 8. Calidad | §14 | ejercicio 12 | qué prueba cada test y cómo añadir uno |
| 9. Repaso | §16 | responde sin mirar | detectar lo que aún no dominas |

### 0.2 Convenciones

- `make <objetivo>` se ejecuta desde la raíz del repositorio.
- `<release>` es el nombre de la instalación Helm (`orders-service` o `shipping-service`); `<namespace>`
  es `orders` o `shipping`.
- El nombre de los objetos Kubernetes de un servicio es `<release>-java-service` (ver §9.2): por ejemplo
  `deploy/orders-service-java-service`.
- `TF` abrevia `terraform -chdir=infra/terraform`.
- Un bloque «**Compruébalo**» contiene un comando que puedes ejecutar con el entorno levantado para ver
  con tus propios ojos lo que se acaba de explicar.

---

## 1. Qué es esto y para qué sirve

Un **Golden Path** («camino pavimentado») es una forma recomendada y ya preparada de poner un servicio en
producción. El equipo de plataforma resuelve una vez lo que todos los equipos necesitan (despliegue, seguridad,
observabilidad, alertas) y cada equipo de desarrollo solo escribe su código y un fichero de pocas líneas.

La idea no es prohibir otros caminos, sino que el camino recomendado sea **el más cómodo**: si un equipo lo
sigue, obtiene sin esfuerzo seguridad, trazas, dashboard y alertas. Si se sale, tendrá que construir todo eso
por su cuenta.

Esta PoC (prueba de concepto) lo hace para microservicios **Java / Spring Boot** que usan:

- una base de datos **Azure SQL**;
- un bus de eventos **Azure Event Hubs**, con un almacén de checkpoints en **Blob Storage** para los
  consumidores;
- el orquestador **AKS** (Kubernetes gestionado por Azure).

Todo se ejecuta en un portátil Linux (Fedora): **Floci-AZ** imita Azure y **minikube** imita AKS. No hace falta
suscripción de Azure ni se genera ningún coste.

### 1.1 Qué obtiene un equipo sin hacer nada

| Capacidad | Cómo | Dónde se ve |
|---|---|---|
| Trazas, métricas y logs | un agente se inyecta al arrancar el pod; el código no cambia | Grafana → Explore |
| Una traza que cruza servicios y Event Hubs | el SDK de Azure y el agente propagan el contexto en el evento | Tempo |
| Dashboard de peticiones, errores y duración | un dashboard genérico que lista todos los servicios | Grafana → Golden Path |
| 4 SLOs con alertas | reglas Prometheus genéricas: toda serie con el formato esperado entra | Prometheus → Alerts |
| Simulacro de incidente | `make slo-drill` provoca un incidente real y comprueba que llega la página | Alertmanager |
| Configuración segura | un esquema JSON rechaza los errores antes de desplegar | `helm install` falla |
| Credenciales fuera del código | Secrets por componente en local; Workload Identity en AKS, sin ningún secreto | `kubectl get secret` |
| Contenedor endurecido | no root, sistema de ficheros de solo lectura, sin capacidades Linux | `kubectl get pod -o yaml` |

### 1.2 Qué hace el equipo de desarrollo y qué hace la plataforma

```mermaid
flowchart LR
  subgraph dev["Equipo de desarrollo"]
    code["Código Spring Boot<br/>(sin telemetría ni credenciales)"]
    df["Dockerfile"]
    vals["values.yaml<br/>(5 a 15 líneas)"]
  end
  subgraph plat["Equipo de plataforma"]
    chart["chart java-service<br/>+ esquema"]
    tf["Terraform<br/>(SQL, Event Hubs, Blob,<br/>identidades)"]
    obs["Observabilidad<br/>+ SLOs + dashboard"]
  end
  code --> df
  df --> img["imagen"]
  img --> chart
  vals --> chart
  tf --> chart
  chart --> pod["pod con agente,<br/>credenciales y sondas"]
  pod --> obs
```

### 1.3 Qué se ha probado y qué no

- **Probado de verdad:** todo el entorno local, de extremo a extremo (12 comprobaciones de `make smoke` y
  los dos simulacros de incidente), desde cero con `make down && make up`.
- **Solo simulado:** el modo Azure real (`target = "azure"`). Se valida con un proveedor ficticio de
  Terraform (`terraform test`) y renderizando el chart en modo Workload Identity. **Nunca se ha ejecutado
  contra una suscripción de Azure:** ni el intercambio de tokens ni los usuarios de SQL se han probado.

---

## 2. Conceptos para principiantes

Si un término de este documento no te suena, está aquí. Están agrupados por tema.

### 2.1 Contenedores y Kubernetes

| Término | Explicación sencilla |
|---|---|
| Imagen | plantilla de solo lectura con un programa y todo lo que necesita (sistema base, JVM, `.jar`) |
| Contenedor | una imagen en ejecución, aislada del resto del sistema (Docker lo ejecuta) |
| Docker Compose | herramienta para arrancar varios contenedores descritos en un YAML (`compose.yaml`) |
| Kubernetes | sistema que arranca, vigila y reinicia contenedores en un grupo de máquinas |
| minikube | un Kubernetes de una sola máquina para desarrollo; aquí hace de AKS |
| Perfil de minikube | un clúster minikube con nombre; puede haber varios en la misma máquina |
| Pod | la unidad de Kubernetes: uno o varios contenedores que comparten red y volúmenes |
| initContainer | contenedor que se ejecuta y termina **antes** de que arranque la aplicación |
| Deployment | objeto que mantiene N copias idénticas de un pod y gestiona las actualizaciones |
| Service | nombre DNS estable y balanceador interno delante de los pods (`<svc>.<ns>.svc.cluster.local`) |
| Namespace | carpeta lógica dentro del clúster para separar cosas |
| Secret | objeto de Kubernetes para guardar datos sensibles (codificados en base64, no cifrados por defecto) |
| ConfigMap | como un Secret pero para datos no sensibles; aquí lleva el dashboard de Grafana |
| ServiceAccount | la identidad de un pod dentro de Kubernetes; en AKS, también la base de Workload Identity |
| Token proyectado | token de una ServiceAccount que Kubernetes monta en el pod, firmado para una audiencia concreta |
| Webhook de mutación | servicio que Kubernetes llama al crear un pod y que puede modificarlo (añadir variables, volúmenes) |
| Downward API | forma de que un pod lea sus propios datos (nombre, namespace, nodo) como variables de entorno |
| Sonda (probe) | petición periódica de Kubernetes al contenedor: *startup* (¿ha arrancado?), *liveness* (¿sigue vivo?), *readiness* (¿puede recibir tráfico?) |
| `emptyDir` | volumen vacío que vive lo que vive el pod |
| `securityContext` | restricciones de seguridad del pod o del contenedor (usuario, capacidades, etc.) |
| `port-forward` | túnel temporal de un puerto de tu máquina a un Service o pod del clúster |
| Contexto de `kubectl` | a qué clúster habla `kubectl`; minikube crea uno con el nombre del perfil |

### 2.2 Helm

| Término | Explicación sencilla |
|---|---|
| Helm | gestor de paquetes de Kubernetes |
| Chart | plantilla parametrizable de manifiestos Kubernetes |
| Release | una instalación concreta de un chart, con nombre (`orders-service`) |
| Values | los parámetros del chart; `values.yaml` tiene los valores por defecto y `-f fichero` los sobrescribe |
| `values.schema.json` | esquema JSON que Helm comprueba **antes** de renderizar; si falla, no se instala nada |
| Plantilla / `_helpers.tpl` | ficheros con sintaxis Go template (`{{ ... }}`); los helpers son funciones reutilizables |
| `helm template` | renderiza el chart a YAML sin tocar el clúster (útil para aprender y para pruebas) |
| `helm upgrade --install` | instala si no existe, actualiza si existe: idempotente |
| `NOTES.txt` | texto que Helm imprime al terminar la instalación |

### 2.3 Infraestructura y Azure

| Término | Explicación sencilla |
|---|---|
| Terraform | describe la infraestructura en ficheros `.tf` y la crea, modifica o borra |
| Proveedor (provider) | plugin de Terraform para hablar con una API (aquí `azurerm` y `random`) |
| Estado de Terraform | fichero (`terraform.tfstate`) donde Terraform anota lo que ha creado |
| `terraform_data` + `local-exec` | recurso que ejecuta un comando de shell; aquí `curl`, `docker exec` y `sqlcmd` |
| `terraform test` | pruebas escritas en `.tftest.hcl`; aquí hacen un `plan` con un proveedor simulado |
| Emulador | programa que se comporta como un servicio en la nube, pero en local |
| Floci-AZ | emulador de Azure que, para SQL y Event Hubs, arranca contenedores reales (SQL Server, Artemis) |
| Suscripción | la cuenta de facturación de Azure; todo recurso vive en una |
| Grupo de recursos | carpeta de recursos de Azure (`rg-...`) |
| ARM | *Azure Resource Manager*: la API que crea y describe recursos; lo que habla el proveedor `azurerm` |
| Plano de datos | la API para **usar** un recurso (leer un blob, enviar un evento), distinta de ARM |
| Entra ID | el directorio de identidades de Azure (antes «Azure AD»); entrega tokens OAuth |
| Identidad gestionada asignada por el usuario | identidad de Entra ID sin contraseña que se crea como recurso; aquí una por servicio |
| Client ID / principal ID | el ID de la aplicación de la identidad (lo usa el pod) / el ID al que se asignan roles |
| Credencial federada | regla de Entra ID: «acepta los tokens de este emisor OIDC con este *subject* para esta identidad» |
| OIDC / emisor (*issuer*) | estándar de identidad; el clúster AKS firma tokens que Entra ID puede verificar con sus claves públicas |
| Workload Identity | mecanismo de AKS: el pod cambia el token de su ServiceAccount por un token de Entra ID de su identidad |
| Rol RBAC | conjunto de permisos con nombre (*Azure Event Hubs Data Sender*) |
| Asignación de rol / scope | «esta identidad tiene este rol sobre este recurso»; el *scope* es el recurso (cuanto más pequeño, mejor) |
| SAS / Shared Key | claves compartidas de Event Hubs / de una cuenta de almacenamiento; en Azure real se desactivan |
| `DefaultAzureCredential` | cadena de métodos de autenticación del SDK de Azure; en AKS encuentra el token de Workload Identity |
| CA / TLS | autoridad de certificación / cifrado; Floci-AZ usa una CA propia en la que Terraform debe confiar |

### 2.4 Event Hubs

| Término | Explicación sencilla |
|---|---|
| Event Hubs | servicio de Azure para recibir y repartir eventos en orden, parecido a Kafka |
| Namespace | el contenedor de event hubs, con su propio nombre DNS (`<ns>.servicebus.windows.net`) |
| Event hub | canal con nombre donde se publican eventos (aquí `orders`), como un topic de Kafka |
| Partición | trozo de un event hub; el paralelismo máximo de un consumidor es el número de particiones (aquí 4) |
| Consumer group | vista independiente de un event hub para un consumidor; cada servicio consumidor tiene el suyo |
| `$Default` | el consumer group que existe siempre; en esta PoC nadie lo usa para consumir |
| AMQP | el protocolo con el que los clientes hablan con Event Hubs (puerto 5672, o 5671 con TLS) |
| Artemis | broker AMQP de Apache; Floci-AZ lo usa para emular Event Hubs |
| `EventProcessorClient` | cliente del SDK que reparte las particiones entre réplicas y guarda su posición |
| Checkpoint | la posición del último evento procesado en una partición, guardada en Blob |
| Propiedad (*ownership*) | qué réplica procesa qué partición; también se guarda en Blob |
| Checkpoint store | contenedor de Blob Storage donde el `EventProcessorClient` guarda propiedad y checkpoints |
| Spring Cloud Azure | bibliotecas que crean los clientes de Azure a partir de propiedades de Spring |

### 2.5 Observabilidad

| Término | Explicación sencilla |
|---|---|
| Telemetría | datos que un programa emite sobre sí mismo: trazas, métricas y logs |
| OpenTelemetry (OTel) | estándar abierto para emitir telemetría |
| Agente Java de OTel | `.jar` que, con `-javaagent`, modifica el bytecode al cargarlo para medir HTTP, JDBC, el SDK de Azure, etc. |
| OTLP | el protocolo de OpenTelemetry (puertos 4317 gRPC y 4318 HTTP) |
| Colector OTel | servicio que recibe, transforma y reenvía telemetría (*receivers → processors → exporters*) |
| Traza / span | el recorrido de una petición; cada paso es un *span* con inicio, duración y estado |
| Contexto de traza | `trace_id` + `span_id` que viajan entre servicios (formato W3C `traceparent`) |
| Tipo de span (*kind*) | `SERVER`, `CLIENT`, `PRODUCER`, `CONSUMER` o `INTERNAL` |
| Atributos de recurso | etiquetas que describen quién emite (`service.name`, `k8s.pod.name`...) |
| Muestreo (*sampling*) | guardar solo una fracción de las trazas; aquí se guardan todas (100 %) |
| Contador / histograma | métrica que solo crece / métrica que reparte valores en cubos (*buckets*) |
| Bucket `le="0.5"` | cuántas observaciones fueron **menores o iguales** a 0,5 s |
| Exemplar | un `trace_id` pegado a un punto de una métrica: permite saltar de la gráfica a la traza |
| Prometheus | base de datos de métricas y motor de reglas y alertas |
| PromQL | lenguaje de consultas de Prometheus |
| `rate(x[5m])` | velocidad media de crecimiento de un contador en los últimos 5 minutos, por segundo |
| Regla de grabación | consulta que Prometheus calcula periódicamente y guarda como nueva serie |
| Regla de alerta | consulta que, si devuelve resultados, dispara una alerta |
| Alertmanager | recibe alertas de Prometheus, las agrupa y las envía a quien corresponda |
| Tempo | base de datos de trazas; consultas en TraceQL |
| Span metrics | métricas que Tempo calcula a partir de los spans (llamadas, errores, duración) |
| Loki | base de datos de logs; consultas en LogQL |
| Metadatos estructurados | pares clave-valor de una línea de log en Loki que no son etiquetas (aquí `trace_id`) |
| Grafana | interfaz para ver y cruzar métricas, trazas y logs |
| RED | **R**ate (tráfico), **E**rrors (errores), **D**uration (duración): las tres gráficas básicas de un servicio |

### 2.6 Fiabilidad (SRE)

| Término | Explicación sencilla |
|---|---|
| SLI | indicador: proporción de eventos buenos (p. ej. peticiones sin 5xx / todas las peticiones) |
| SLO | objetivo para ese indicador en un periodo (p. ej. 99,5 % en 30 días) |
| Presupuesto de error | lo que el SLO permite fallar: `1 − objetivo` (0,5 % de los eventos) |
| Burn rate | velocidad a la que se gasta ese presupuesto; 1 = se agota justo en 30 días |
| Ventana larga / corta | periodos sobre los que se calcula el burn rate; la alerta exige las dos |
| Página (*page*) | alerta que despierta a la persona de guardia: actuar ya |
| Ticket | alerta que no despierta a nadie: corregir esta semana |
| Runbook | procedimiento escrito para responder a una alerta |
| Silencio | regla temporal de Alertmanager que calla alertas durante un mantenimiento |
| Simulacro (*drill*) | incidente provocado a propósito para comprobar que las alertas funcionan |

---

## 3. Arquitectura

### 3.1 Vista general (local)

```mermaid
flowchart TB
  subgraph host["Tu máquina"]
    tf["Terraform"]
    subgraph docker["Docker"]
      floci["Floci-AZ :4577<br/>ARM + Blob"]
      sql[("SQL Server :1433<br/>floci-az-sql-...")]
      eh[["Event Hubs = Artemis :5672<br/>floci-az-artemis-..."]]
    end
    subgraph mk["minikube, perfil golden-path"]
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
  floci -- arranca --> sql
  floci -- arranca --> eh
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

### 3.2 Redes: quién llega a quién y por qué

Hay **dos mundos de red** distintos y el truco de la PoC es conectarlos:

| Red | Quién vive ahí | Cómo se nombran |
|---|---|---|
| Docker de tu máquina | Floci-AZ y los contenedores que crea (SQL Server, Artemis) | puertos publicados en el anfitrión |
| Red interna de minikube | todos los pods | DNS de Kubernetes (`svc.cluster.local`) |
| Tu máquina (anfitrión) | Terraform, `kubectl`, `curl` | `localhost` |

- Los **pods** no ven la red Docker. Llegan a la máquina anfitriona con el nombre especial
  `host.minikube.internal`, que minikube resuelve a la IP del anfitrión. Por eso SQL Server (`1433`),
  Artemis (`5672`) y el Blob de Floci-AZ (`4577`) se publican en el anfitrión, y los Secrets usan ese nombre
  (variable `data_plane_host` de Terraform).
- **Terraform** corre en tu máquina y habla con la API ARM de Floci-AZ por `https://localhost:4577`. HTTP y
  HTTPS comparten ese puerto: Terraform usa HTTPS (el proveedor lo exige), los pods usan HTTP para el Blob.
- Terraform usa además `curl` (crear el namespace de Event Hubs, §7.3) y `docker exec` (crear la base de datos
  dentro de SQL Server), así que no necesita red hacia los contenedores de datos.

**Compruébalo:**

```bash
docker ps --format '{{.Names}}\t{{.Ports}}'                  # floci-az, floci-az-sql-..., floci-az-artemis-...
minikube -p golden-path ssh -- grep host.minikube.internal /etc/hosts
```

### 3.3 Recorrido de una petición

```mermaid
sequenceDiagram
  participant U as Usuario
  participant O as orders-service
  participant DB as Azure SQL
  participant EH as Event Hubs
  participant S as shipping-service
  participant B as Blob (checkpoints)
  U->>O: GET /order
  O->>DB: SELECT CONVERT(varchar, SYSDATETIME())
  O->>EH: envía "order <hora>" al event hub orders
  EH-->>O: confirmación
  O-->>U: ok <hora>
  EH->>S: entrega el evento (consumer group shipping)
  S->>S: log "order shipped"
  S->>B: checkpoint de la partición
```

Todo ese recorrido aparece como **una sola traza** en Tempo: `GET /order` → la consulta SQL → `send orders` →
`process orders` → `checkpoint orders`.

### 3.4 Cómo se convierte eso en una sola traza

Es la pieza más «mágica» de la PoC, así que conviene entenderla paso a paso. El agente Java de OpenTelemetry
instrumenta Spring MVC y JDBC, y se conecta a la instrumentación que trae el propio SDK de Azure (azure-core):

```mermaid
sequenceDiagram
  participant U as curl
  participant O as orders-service (agente)
  participant EH as Event Hubs
  participant S as shipping-service (agente)
  U->>O: GET /order (sin contexto)
  Note over O: span SERVER "GET /order"<br/>nuevo trace_id = T
  O->>O: span CLIENT de la consulta SQL, padre = GET /order
  O->>EH: span PRODUCER "send orders"<br/>el contexto de T viaja en las propiedades del evento
  EH->>S: evento con su contexto
  Note over S: el SDK lee el contexto:<br/>span CONSUMER "process orders"<br/>mismo trace_id = T
  S->>S: log "order shipped" con trace_id = T
  S->>S: span "checkpoint orders"
```

1. La petición HTTP llega sin contexto: el agente crea un `trace_id` nuevo y el span `GET /order`.
2. La llamada JDBC crea un span hijo (la consulta SQL).
3. Al enviar el evento, el SDK de Azure crea un span *producer* y **guarda el contexto de traza en las
   propiedades del evento**.
4. En `shipping-service`, el `EventProcessorClient` lee ese contexto y crea el span *consumer*
   `process orders` como continuación: mismo `trace_id`.
5. Los logs que se escriben dentro de un span llevan `trace_id` y `span_id`, así que Grafana puede saltar de la
   traza a sus logs.

**Diferencia importante con Kafka.** Aquí el consumidor **captura** las excepciones (si una escapara, el SDK
cerraría la partición, §10.2). Como nada escapa, nadie marcaría el span como fallido: la aplicación lo hace a
mano con `Span.current().setStatus(StatusCode.ERROR, ...)`. Es la única línea de telemetría que el golden path
pide, y es lo que cuenta el SLO `events-availability` (§12).

**Compruébalo:** en Grafana → Explore → Tempo, la consulta
`{name="GET /order"} >> {resource.service.name="shipping-service"}` devuelve trazas que empiezan en
`orders-service` y continúan en `shipping-service`. El operador `>>` significa «descendiente de».

### 3.5 Decisiones de diseño

| Decisión | Alternativa | Motivo |
|---|---|---|
| Agente por initContainer | agente dentro de la imagen | la plataforma actualiza el agente sin reconstruir las aplicaciones |
| `JAVA_TOOL_OPTIONS` | cambiar el `ENTRYPOINT` de la imagen | la JVM lee la variable sola: sirve para cualquier imagen Java |
| Spring Cloud Azure construye los clientes | `connectionString(...)` en el código | el mismo jar funciona con Secrets en local y con Workload Identity en AKS |
| Un único colector OTLP | cada app envía a cada backend | cambiar un backend no afecta a los equipos |
| Prometheus con receptor OTLP | exportador Prometheus en cada pod + *scrape* | sin configuración por servicio, y las métricas llegan con los atributos de recurso |
| Métricas de consumidores desde spans (Tempo) | métricas del SDK | el span `process` lleva el estado de error real del procesamiento |
| Un consumer group propio por consumidor, en minúsculas | `$Default` | aislamiento entre consumidores; y el emulador distingue mayúsculas (§17) |
| Checkpoints en Blob | sin checkpoint store | un consumidor reiniciado o escalado sigue donde lo dejó y reparte particiones |
| Secrets por componente (`sql`, `eventhubs`, `checkpoints`) | un Secret con todo | mínimo privilegio: el consumidor no tiene credenciales de SQL |
| Una identidad gestionada por servicio | una identidad compartida | cada servicio recibe solo sus roles, con el scope más pequeño |
| SID de SQL calculado a partir del client ID | buscar la identidad en Microsoft Graph | el servidor SQL no necesita permisos de Graph |
| SLOs generados por un script | reglas escritas a mano | 4 SLOs × 7 ventanas × 2 reglas + 4 objetivos = 60 reglas de grabación: a mano invita a errores |
| `terraform test` en `plan` con proveedor simulado | probar contra Azure | valida el modo Azure en CI sin suscripción ni coste |

---

## 4. Estructura del repositorio, fichero a fichero

```text
.
├── Makefile                          # un objetivo por paso (§6)
├── README.md                         # resumen en inglés
├── LICENSE                           # MIT
├── .gitignore                        # excluye estado de Terraform, .tfvars, CA, target/, .idea/
├── .gitattributes                    # marca carpetas como "vendored" para las estadísticas de GitHub
├── .github/workflows/ci.yml          # integración continua (§14.5)
├── infra/
│   ├── floci/
│   │   ├── compose.yaml              # el emulador de Azure (§7.1)
│   │   └── trust-ca.sh               # hace que Terraform confíe en la CA del emulador (§7.2)
│   └── terraform/
│       ├── infra-floci.tf            # Event Hubs, Blob, SQL; local y Azure (§7.3)
│       ├── workload-identity.tf      # identidades, credenciales federadas, roles, usuarios SQL (§8)
│       ├── create-k8s-secrets.sh     # salidas de Terraform → Secrets (§7.6)
│       ├── .terraform.lock.hcl       # versiones exactas de los proveedores
│       └── tests/workload_identity.tftest.hcl   # pruebas del modo Azure (§14.1)
├── charts/java-service/
│   ├── Chart.yaml                    # nombre y versión del chart (0.2.0)
│   ├── values.yaml                   # valores por defecto, comentados (§13.3)
│   ├── values.schema.json            # guardrails (§9.7)
│   ├── templates/
│   │   ├── _helpers.tpl              # nombres, etiquetas, JAVA_TOOL_OPTIONS, atributos OTel
│   │   ├── deployment.yaml           # el pod: agente, variables, sondas, seguridad
│   │   ├── service.yaml              # Service ClusterIP
│   │   ├── serviceaccount.yaml       # solo con Workload Identity
│   │   └── NOTES.txt                 # mensaje tras instalar
│   └── examples/                     # LO ÚNICO que escribe un equipo
│       ├── orders-service-local.yaml
│       └── shipping-service-local.yaml
├── examples/                         # dos aplicaciones de muestra (§10)
│   ├── orders-service/               # pom.xml, Dockerfile, App.java (productor)
│   └── shipping-service/             # pom.xml, Dockerfile, App.java (consumidor)
├── platform/observability/
│   ├── install.sh                    # instala todo el stack (§11.2)
│   ├── *-values.yaml                 # configuración de cada componente
│   ├── prometheus-slo-values.yaml    # GENERADO por slo/generate.py
│   ├── dashboards/java-service-red.json   # dashboard RED como código
│   └── slo/
│       ├── generate.py               # define los SLOs y genera las reglas (§12.6)
│       ├── rules.yaml                # GENERADO: reglas en formato Prometheus
│       └── rules.test.yaml           # pruebas unitarias de las reglas
├── scripts/
│   ├── smoke-test.sh                 # 12 comprobaciones de extremo a extremo
│   ├── test-chart.sh                 # 32 pruebas estáticas del chart
│   └── slo-drill.sh                  # simulacros de incidente
└── docs/
    ├── informe-poc.es.md             # este documento
    ├── rapport-poc.fr.md             # versión en francés
    └── runbooks/slo-burn.md          # qué hacer cuando salta una alerta de SLO
```

| Ruta | Responsable | Cuándo se toca |
|---|---|---|
| `charts/java-service/examples/*.yaml` | **equipo del servicio** | al crear o cambiar un servicio |
| `examples/` | equipo del servicio (aquí, muestra) | al cambiar el código |
| todo lo demás | plataforma | al cambiar la plataforma para todos |

`.gitignore` excluye el estado de Terraform porque **contiene secretos** (contraseña del administrador de SQL y
cadenas de conexión del emulador), y también `.floci/` (la CA descargada) e `infra/floci/data/` (datos del
emulador). `.terraform.lock.hcl` sí se versiona: fija el hash exacto de los proveedores para que todos usen el
mismo binario.

---

## 5. Puesta en marcha paso a paso

### 5.0 Requisitos

Se necesitan `docker` (con `docker compose`), `minikube`, `kubectl`, `helm` 3, `terraform` (1.6 o superior) y
`curl`. Para `make test` hace falta también `python3`; para el modo Azure, `jq`, `az` y `sqlcmd` (go-sqlcmd).

En Fedora:

```bash
sudo dnf install helm jq make
sudo dnf install dnf-plugins-core
sudo dnf config-manager addrepo --from-repofile=https://rpm.releases.hashicorp.com/fedora/hashicorp.repo
sudo dnf install terraform
```

| Recurso | Necesario | Por qué |
|---|---|---|
| Puerto `4577` | libre | API ARM y Blob de Floci-AZ |
| Puerto `1433` | libre | SQL Server para los pods |
| Puertos `5671` y `5672` | libres | broker AMQP (Artemis) de Event Hubs |
| CPU / RAM | 6 CPU y 8 GB para minikube, más los contenedores del emulador | el stack de observabilidad es lo que más consume |
| Internet | la primera vez | se descargan imágenes, charts y dependencias Maven |

La PoC se probó con Terraform 1.17.3 y Helm 3.17.3.

**Compruébalo:** `make tools` no debe imprimir ningún `missing`. Para ver si un puerto está ocupado:
`ss -ltnp | grep -E ':(4577|1433|5671|5672) '`.

### 5.1 Todo de una vez

```bash
make up     # crea todo y ejecuta las comprobaciones (unos 6 minutos la primera vez)
make down   # borra todo
```

`make up` ejecuta en orden `tools cluster azure observability app smoke`. Se puede repetir tras un fallo: cada
paso es idempotente (lo que ya existe no se vuelve a crear; unos 20 segundos si todo está levantado).

```mermaid
flowchart LR
  tools --> cluster --> azure --> observability --> app --> smoke
```

### 5.2 Paso 1: el clúster

```bash
make cluster
```

**Qué pasa por dentro:** si el perfil `golden-path` ya está en marcha, solo cambia el contexto de `kubectl`
(volver a ejecutar `minikube start` reiniciaría todos los pods). Si no, ejecuta
`minikube start -p golden-path --cpus 6 --memory 8g`.

**Compruébalo:** `kubectl config current-context` devuelve `golden-path` y `kubectl get nodes` muestra un
nodo `Ready`.

### 5.3 Pasos 2 y 3: «Azure» local

```bash
make azure
```

**Qué pasa por dentro:**

1. `docker compose -f infra/floci/compose.yaml up -d` arranca Floci-AZ.
2. `./infra/floci/trust-ca.sh` descarga la CA del emulador (reintenta hasta que responde) y crea
   `.floci/ca-bundle.pem`: la CA del sistema más la de Floci-AZ.
3. `terraform init` y `terraform apply`, con `SSL_CERT_FILE` apuntando a ese bundle. Terraform crea el grupo de
   recursos, el namespace de Event Hubs (Floci-AZ arranca Artemis), la cuenta de almacenamiento y el contenedor
   de checkpoints, el servidor SQL y su base de datos (Floci-AZ arranca SQL Server), la base y el login dentro
   de SQL Server, y las identidades de Workload Identity con sus credenciales federadas y roles.

Resultado esperado: `Apply complete! Resources: 16 added`.

**Compruébalo:**

```bash
docker ps --format '{{.Names}}'                   # floci-az, floci-az-sql-..., floci-az-artemis-...
terraform -chdir=infra/terraform output           # salidas (las sensibles salen ocultas)
terraform -chdir=infra/terraform state list       # los 16 recursos
```

Si ejecutas Terraform a mano en otra terminal, exporta antes `SSL_CERT_FILE=$PWD/.floci/ca-bundle.pem`.

### 5.4 Paso 4: observabilidad

```bash
make observability
```

**Qué pasa por dentro:**

1. `install.sh` añade cuatro repositorios Helm e instala, con versiones fijas: Prometheus (+ Alertmanager y
   kube-state-metrics), Loki, Tempo, el ConfigMap del dashboard, Grafana y el colector OTel.
2. Espera a que todos los Deployments y StatefulSets terminen de desplegarse y a que todos los pods estén `Ready`
   (hasta 10 minutos cada espera).

**Compruébalo:** `kubectl -n observability get pods`: todos `Running` y `READY` completo.
`helm -n observability list` muestra los cinco releases.

### 5.5 Pasos 5 y 6: las aplicaciones

```bash
make app
```

**Qué pasa por dentro**, para cada servicio de la lista `SERVICES` del `Makefile`:

1. Lee `image.repository` e `image.tag` del fichero de valores del servicio (una sola fuente de verdad).
2. `minikube image build` construye la imagen **dentro** de minikube, así que no hace falta registro.
3. `create-k8s-secrets.sh` crea el namespace y los Secrets que ese servicio necesita (y nada más).
4. `helm upgrade --install` despliega el chart con su fichero de valores.

**Compruébalo:**

```bash
kubectl get pods -A -l app.kubernetes.io/part-of=golden-path-java   # los pods de los dos servicios
kubectl get secrets -n orders; kubectl get secrets -n shipping       # sql+eventhubs / eventhubs+checkpoints
helm -n orders get notes orders-service                              # el mensaje de NOTES.txt
```

### 5.6 Paso 7: comprobar

```bash
make smoke      # 12 comprobaciones de extremo a extremo
```

Cada línea debe empezar por `PASS`. Las comprobaciones se reintentan durante unos 2 minutos: los datos tardan
en llegar (el agente exporta métricas cada 30 s, Tempo agrupa trazas, etc.). El detalle de cada comprobación
está en §14.3.

### 5.7 Mirar los datos

```bash
kubectl -n observability port-forward svc/grafana 3000:80        # http://localhost:3000  admin/admin
kubectl -n orders port-forward svc/orders-service-java-service 8080:80
for i in $(seq 20); do curl -s http://localhost:8080/order; echo; done
```

(Los dos `port-forward` ocupan su terminal: usa terminales distintas.)

| Dónde en Grafana | Consulta | Qué se ve |
|---|---|---|
| Dashboards → Golden Path → Java service · RED | elegir el servicio | tráfico, errores y duración |
| Explore → Tempo | `{resource.service.name="orders-service"}` | la petición con su span SQL y su span Event Hubs |
| Explore → Tempo | `{name="GET /order"} >> {resource.service.name="shipping-service"}` | la misma traza continuada en el consumidor |
| Explore → Prometheus | `slo:sli_error:ratio_rate5m` | proporción de errores de cada SLO |
| Explore → Loki | `{service_name=~"orders-service\|shipping-service"}` | logs de los dos servicios |
| Explore → Loki | `{service_name="orders-service"} \| trace_id="<id>"` | logs de una traza concreta |
| Alerting → Active notifications (Alertmanager `Alertmanager`) | | alertas activas y a qué receptor van |

Otros puertos útiles:

```bash
kubectl -n observability port-forward svc/prometheus-server 9090:80            # http://localhost:9090
kubectl -n observability port-forward svc/prometheus-alertmanager 9093:9093    # http://localhost:9093
```

### 5.8 Destruir

```bash
make down
```

Borra el clúster minikube, Floci-AZ, los contenedores que creó (`floci-az-*`) y el estado de Terraform.
Conserva `.floci/` e `infra/floci/data/` (la CA). Detalle en §6.3.

**Importante:** Floci-AZ guarda sus recursos en memoria y la base de datos de SQL Server no sobrevive a un
reinicio de su contenedor. Tras reiniciar el emulador o el equipo: `make down && make up`.

---

## 6. El Makefile por dentro

El `Makefile` es la interfaz de todo el proyecto. Leerlo es la mejor forma de entender el orden de las cosas.

### 6.1 Cabecera

```make
SHELL := bash
.SHELLFLAGS := -euo pipefail -c
.DEFAULT_GOAL := help
```

- Cada receta se ejecuta con `bash -euo pipefail`: se detiene en el primer error (`-e`), falla si se usa una
  variable no definida (`-u`) y una tubería falla si falla cualquier comando de ella (`pipefail`).
- `make` sin argumentos muestra la ayuda.
- `make help` busca las líneas con `## ` y las formatea: por eso cada objetivo tiene un comentario `## ...`.

### 6.2 La lista de servicios

```make
SERVICES := orders-service:orders:sql,eventhubs \
            shipping-service:shipping:eventhubs,checkpoints
```

Formato `<release>:<namespace>:<componentes>`. El productor va primero. Los componentes dicen qué Secrets crea
`create-k8s-secrets.sh` (§7.6).

### 6.3 Objetivos

| Objetivo | Comandos clave | Detalles a notar |
|---|---|---|
| `tools` | `command -v` por herramienta y `docker compose version` | comprueba `docker minikube kubectl helm terraform curl`; acumula los que faltan y sale con error al final |
| `cluster` | `minikube status` → `minikube start` o `kubectl config use-context` | evita reiniciar un clúster en marcha |
| `azure` | `compose up -d`, `trust-ca.sh`, `terraform init`, `terraform apply -auto-approve` | `SSL_CERT_FILE=$(CA_BUNDLE)` en cada comando de Terraform; `-input=false` para que nunca pregunte |
| `observability` | `install.sh`, `rollout status`, `wait --for=condition=Ready` | |
| `app` | `sed` para leer repo y tag, `minikube image build`, Secrets, `helm upgrade --install` | `IFS=: read` separa los tres campos de cada servicio |
| `smoke` | `scripts/smoke-test.sh` | |
| `test` | `test-chart.sh`, `terraform test`, `generate.py --check`, `promtool test rules` | no necesita clúster; `:Z` en el volumen es para SELinux |
| `slo-drill` | `scripts/slo-drill.sh $(MODE)` | `$(or $(MODE),http)`: `http` por defecto |
| `down` | ver abajo | los `-` delante de un comando ignoran su error |

`make down` en detalle:

1. `minikube delete -p golden-path`.
2. `docker compose down`: para y borra Floci-AZ.
3. `docker ps -aq --filter name=floci-az- | xargs -r docker rm -f`: borra los contenedores que Floci-AZ creó
   (SQL Server, Artemis). `xargs -r` no hace nada si la lista está vacía.
4. Borra el estado de Terraform, porque los recursos que describía ya no existen.

---

## 7. Infraestructura: Floci-AZ y Terraform

### 7.1 Floci-AZ (`infra/floci/compose.yaml`)

```yaml
services:
  floci-az:
    image: floci/floci-az:0.18.0
    container_name: floci-az
    ports:
      - "4577:4577"     # ARM (HTTP y HTTPS comparten el puerto) + CA en /_floci/tls-cert
```

| Ajuste | Valor | Para qué |
|---|---|---|
| `FLOCI_AZ_TLS_ENABLED` | `true` | el proveedor `azurerm` exige TLS y valida la cadena de certificados |
| `FLOCI_AZ_SERVICES_EVENT_HUB_ENTITIES` | `orders:4` | event hub `orders` con 4 particiones (no se puede crear por ARM en el emulador) |
| `FLOCI_AZ_SERVICES_EVENT_HUB_CONSUMER_GROUPS` | `shipping` | consumer group del consumidor, **en minúsculas** (§17) |
| `FLOCI_AZ_SERVICES_SQL_PROVIDER` | `managed` | SQL Server real en un contenedor (si no, solo metadatos) |
| `FLOCI_AZ_SERVICES_SQL_ACCEPT_EULA` | `Y` | licencia de la imagen de SQL Server |
| `FLOCI_AZ_DOCKER_ENDPOINT_MODE` | `published` | publica en el anfitrión los puertos de los contenedores que crea |
| `FLOCI_AZ_SERVICES_SQL_DEFAULT_PORT` | `1433` | puerto fijo (por defecto sería dinámico) para que los pods lo conozcan |
| `/var/run/docker.sock` | | Floci-AZ crea contenedores hablando con el Docker de tu máquina |
| `./data:/app/data:Z` | | conserva la CA entre reinicios (si no, se regeneraría) |
| `security_opt: label=disable` | | necesario con SELinux (Fedora) para poder usar `docker.sock` |

**No publiques el puerto 5672 en el contenedor de Floci-AZ:** lo necesita el broker Artemis que Floci-AZ arranca.

### 7.2 La CA del emulador (`infra/floci/trust-ca.sh`)

Terraform (escrito en Go) solo acepta servidores TLS firmados por una CA de confianza. El script ofrece dos
formas:

| Forma | Qué hace | Ventaja |
|---|---|---|
| `./infra/floci/trust-ca.sh` (por defecto) | descarga la CA de `http://localhost:4577/_floci/tls-cert` y crea `.floci/ca-bundle.pem` = bundle del sistema + CA de Floci-AZ | sin `sudo`; hay que exportar `SSL_CERT_FILE` |
| `./infra/floci/trust-ca.sh --system` | instala la CA en el almacén del sistema (Fedora/RHEL, Debian/Ubuntu, Alpine, openSUSE, macOS) | no hay que exportar nada |

El bundle parte del del sistema para que las CA públicas (registro de Terraform) sigan funcionando. El `curl`
reintenta 30 veces cada 2 s porque, justo después de `compose up`, el emulador aún no escucha.

### 7.3 Terraform (`infra/terraform/`)

Dos ficheros para dos destinos, elegidos con la variable `target`:

| Fichero / bloque | Qué contiene |
|---|---|
| `infra-floci.tf`: `terraform {}` | Terraform ≥ 1.6, proveedores `azurerm ~> 4.0` y `random ~> 3.6` |
| variables | cada una con descripción y, cuando tiene sentido, `validation` (fallar pronto) |
| `locals` | `is_emulator`, sufijo aleatorio (los nombres de Azure son globales), etiquetas comunes |
| `provider "azurerm"` | en local: «nube personalizada» con `environment = "stack"` y `metadata_host = localhost:4577`, credenciales de desarrollo de Floci-AZ (no son secretos) |
| Event Hubs | namespace (API del emulador en local, ARM en Azure), event hub, consumer group |
| Checkpoint store | cuenta de almacenamiento y contenedor `eventhub-checkpoints` |
| Azure SQL | servidor lógico, base de datos `orders_service`, bootstrap dentro de SQL Server (local), firewall (Azure) |
| salidas | exactamente lo que consume el chart en modo Secrets |
| `workload-identity.tf` | identidades, credenciales federadas, asignaciones de rol, usuarios de SQL, `helm_values` (§8) |

Diferencias por destino:

| Recurso / ajuste | Local (`floci`) | Azure (`azure`) |
|---|---|---|
| Proveedor | `environment = "stack"`, app de desarrollo de Floci-AZ | `public`, `az login` u OIDC del pipeline (`ARM_*`) |
| Namespace / event hub / consumer group | API del emulador + `compose.yaml` | recursos ARM (Standard, TLS 1.2) |
| Claves SAS de Event Hubs | no aplica (el emulador no las comprueba) | **desactivadas** (`local_authentication_enabled = false`) |
| Clave de la cuenta de almacenamiento | activada (el Blob del emulador solo habla Shared Key) | **desactivada**, OAuth por defecto |
| Azure SQL | login `sqladmin` con contraseña aleatoria + bootstrap con `sqlcmd` | **solo Entra ID**; administrador = quien ejecuta Terraform; sin contraseña |
| Firewall de SQL | no (en el emulador solo son metadatos) | `AllowAzureServices` y, si se da `sql_deployer_ip`, la IP de quien despliega |
| Identidades, credenciales federadas, roles | se registran en Floci-AZ (no se aplican) | reales |
| Usuarios de SQL por identidad | no (el SQL Server del emulador no tiene Entra ID) | `CREATE USER ... WITH SID` con go-sqlcmd |
| Salidas de cadenas de conexión y contraseña | sí (para los Secrets) | `null` |

#### Detalles que vale la pena leer en el código

**El namespace de Event Hubs en local.** Floci-AZ no sirve `Microsoft.EventHub` por ARM (responde 404). El
recurso `terraform_data.floci_eventhub_namespace` lo crea con la API propia del emulador:

```bash
curl -X PUT http://localhost:4577/devstoreaccount1-eventhub/namespaces/emulatorNs1 -d '{}'
```

Floci-AZ arranca entonces el broker AMQP (Artemis, puerto 5672). Los event hubs y consumer groups no se crean
por API: se declaran en `compose.yaml`.

**La base de datos dentro de SQL Server.** Floci-AZ registra el servidor y la base en ARM, pero dentro del SQL
Server real solo existe `sa`. `terraform_data.floci_sql_bootstrap` entra con `docker exec` y ejecuta, de forma
idempotente:

```sql
IF DB_ID('orders_service') IS NULL CREATE DATABASE [orders_service];
IF SUSER_ID('sqladmin') IS NULL CREATE LOGIN [sqladmin] WITH PASSWORD = '<contraseña aleatoria>';
EXEC('USE [orders_service]; IF USER_ID(''sqladmin'') IS NULL CREATE USER [sqladmin] FOR LOGIN [sqladmin];
      ALTER ROLE db_owner ADD MEMBER [sqladmin];');
```

La contraseña pasa por variables de entorno (`SQLCMDPASSWORD`), no por la línea de comandos. Si el contenedor de
SQL se recrea: `terraform apply -replace='terraform_data.floci_sql_bootstrap[0]'`.

**La contraseña aleatoria** cumple la política de complejidad de SQL Server (2 mayúsculas, 2 minúsculas,
2 números, 2 símbolos); sin eso, el emulador responde `400 PasswordNotComplex`.

**El proveedor y el plano de datos.** Con `features.storage.data_plane_available = false` en local, `azurerm`
no intenta leer propiedades del Blob en `<cuenta>.blob.core.windows.net` (Azure real). En Azure,
`storage_use_azuread = true` hace que use Entra ID, porque la cuenta no tiene clave.

**Nombres.** Todos los recursos llevan el sufijo aleatorio de 5 caracteres: `rg-orders-service-<sufijo>`,
`sql-orders-service-<sufijo>`, `st<servicio sin guiones><sufijo>` (cuenta de almacenamiento: 3-24 minúsculas y
dígitos), `id-<servicio>-<sufijo>` (identidades).

Salidas:

| Salida | Contenido | Quién la usa |
|---|---|---|
| `eventhub_connection_string` (sensible) | cadena del emulador (§7.5); `null` en Azure | `create-k8s-secrets.sh` |
| `eventhub_namespace`, `eventhub_name`, `eventhub_consumer_group` | `emulatorNs1`, `orders`, `shipping` | información |
| `checkpoint_store_connection_string` (sensible), `_account_name`, `_endpoint`, `_container` | almacén de checkpoints | `create-k8s-secrets.sh` |
| `sql_jdbc_url`, `sql_username`, `sql_password` (sensible) | conexión con usuario y contraseña (local) | `create-k8s-secrets.sh` |
| `workload_identity_client_ids` | client ID de cada identidad | información |
| `helm_values` | valores del chart en modo Workload Identity, por servicio, sin secretos | `helm -f` (§19.3) |

El estado local (`terraform.tfstate`) contiene la contraseña de SQL y las claves del emulador. Está en
`.gitignore`.

### 7.4 La URL JDBC, parámetro a parámetro

Local (modo Secrets):

```text
jdbc:sqlserver://host.minikube.internal:1433;databaseName=orders_service;encrypt=true;
  trustServerCertificate=true;loginTimeout=30;
```

Azure (modo Workload Identity, salida `helm_values`):

```text
jdbc:sqlserver://sql-orders-service-<sufijo>.database.windows.net:1433;databaseName=orders_service;
  encrypt=true;loginTimeout=30;authentication=ActiveDirectoryDefault;
```

| Parte | Significado |
|---|---|
| `jdbc:sqlserver://host:puerto` | driver de Microsoft (`mssql-jdbc`) |
| `databaseName` | la base de datos del servicio |
| `encrypt=true` | TLS obligatorio |
| `trustServerCertificate=true` | **solo en local**: acepta el certificado autofirmado del SQL Server del emulador sin verificarlo |
| `loginTimeout=30` | segundos para conectar antes de fallar |
| `authentication=ActiveDirectoryDefault` | **solo en Azure**: sin usuario ni contraseña; el driver pide un token de Entra ID con `DefaultAzureCredential` |

En local, usuario y contraseña van aparte (`SPRING_DATASOURCE_USERNAME/PASSWORD`, desde el Secret).

### 7.5 La cadena de conexión de Event Hubs (solo local)

```text
Endpoint=sb://host.minikube.internal:5672;SharedAccessKeyName=RootManageSharedAccessKey;
SharedAccessKey=devkey;UseDevelopmentEmulator=true;
```

| Parte | Significado |
|---|---|
| `Endpoint=sb://host:5672` | dónde está el broker AMQP |
| `SharedAccessKeyName` / `SharedAccessKey` | clave SAS; el emulador no la comprueba (`devkey` no es un secreto) |
| `UseDevelopmentEmulator=true` | el SDK usa AMQP sin TLS, como con el emulador oficial de Microsoft |

La del almacén de checkpoints sigue la misma idea: `DefaultEndpointsProtocol=http`, el nombre y la clave de la
cuenta, y `BlobEndpoint=http://host.minikube.internal:4577/<cuenta>`: Floci-AZ sirve el Blob por ruta, en su
único puerto, y no en `<cuenta>.blob.core.windows.net`.

### 7.6 Secrets (`create-k8s-secrets.sh`)

```bash
./infra/terraform/create-k8s-secrets.sh <release> <namespace> <componentes>
```

| Componente | Secret | Claves |
|---|---|---|
| `sql` | `<release>-sql` | `url`, `username`, `password` |
| `eventhubs` | `<release>-eventhubs` | `connection-string` |
| `checkpoints` | `<release>-checkpoints` | `connection-string`, `account-name`, `endpoint` |

Detalles de implementación:

- Crea el namespace si no existe.
- Usa `kubectl create secret ... --dry-run=client -o yaml | kubectl apply -f -`: el truco estándar para que
  crear un Secret sea idempotente (`create` falla si ya existe; `apply` lo actualiza).
- La función `out` lee **todas** las salidas antes de crear el Secret y **rechaza valores vacíos**: sin estado,
  `terraform output` no falla, simplemente no imprime nada, y se crearía un Secret vacío que haría fallar al pod
  mucho más tarde y de forma confusa.
- Cada servicio recibe solo lo que usa: `shipping-service` no tiene nada de la base de datos.
- Solo sirve para el emulador: en AKS no hay Secrets (§8).

**Compruébalo:**

```bash
kubectl -n orders get secrets
kubectl -n orders get secret orders-service-sql -o jsonpath='{.data.url}' | base64 -d; echo
```

---

## 8. Identidad y permisos (Workload Identity)

### 8.1 Los dos modos (`azure.workloadIdentity.enabled`)

| Modo | Dónde | Cómo se autentica | Secrets usados |
|---|---|---|---|
| Secrets (`false`, por defecto) | Floci-AZ | contraseña de SQL y cadenas de conexión | `<release>-sql`, `<release>-eventhubs`, `<release>-checkpoints` (los que use) |
| Workload Identity (`true`) | AKS | token de Entra ID de la identidad gestionada del servicio | **ninguno** |

```mermaid
flowchart LR
  subgraph local["Local: Secrets"]
    s["Secrets por componente"] --> p1["pod"]
    p1 -- "usuario + contraseña / SAS" --> r1[("SQL, Event Hubs, Blob<br/>del emulador")]
  end
  subgraph aks["AKS: Workload Identity"]
    sa["ServiceAccount<br/>+ client ID"] --> p2["pod"]
    entra["Entra ID"] -. "token de la identidad" .-> p2
    p2 -- "token OAuth" --> r2[("Azure SQL, Event Hubs, Blob")]
  end
```

¿Por qué en local no se usa Workload Identity? Floci-AZ no puede intercambiar tokens federados de Entra ID. Las
identidades, credenciales federadas y roles **se registran** en Floci-AZ (así se prueba que Terraform es válido
contra una API ARM), pero no se aplican.

### 8.2 Cómo consigue el pod sus credenciales

El código de las aplicaciones es el mismo en los dos modos porque **no construye clientes ni lee credenciales**:
Spring Cloud Azure y el driver de SQL buscan la configuración en el entorno.

| Modo | Qué aparece en el pod | Quién lo pone |
|---|---|---|
| Secrets | `SPRING_DATASOURCE_URL/USERNAME/PASSWORD`, `SPRING_CLOUD_AZURE_EVENTHUBS_CONNECTIONSTRING`, variables del checkpoint store | el chart, desde los Secrets |
| Workload Identity | `SPRING_DATASOURCE_URL` con `authentication=ActiveDirectoryDefault`, `SPRING_CLOUD_AZURE_EVENTHUBS_NAMESPACE`, `..._CHECKPOINTSTORE_ACCOUNTNAME` | el chart, desde los valores de `helm_values` |
| Workload Identity | `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_FEDERATED_TOKEN_FILE`, `AZURE_AUTHORITY_HOST` y un token proyectado | el webhook de AKS, al ver la etiqueta `azure.workload.identity/use: "true"` y la anotación de la ServiceAccount |

Sin cadena de conexión, Spring Cloud Azure usa `DefaultAzureCredential`, que encuentra esas variables y el token.
El driver `mssql-jdbc` con `ActiveDirectoryDefault` usa la misma cadena (biblioteca `azure-identity`, que ya trae
Spring Cloud Azure).

### 8.3 El intercambio de tokens

```mermaid
sequenceDiagram
  participant K as Kubernetes (AKS)
  participant P as Pod (SDK de Azure)
  participant E as Entra ID
  participant R as Event Hubs / SQL / Blob
  K->>P: token proyectado de la ServiceAccount<br/>(audiencia api://AzureADTokenExchange)
  P->>E: cambia ese token por uno de la identidad (AZURE_CLIENT_ID)
  E->>E: ¿emisor y subject coinciden con una credencial federada?
  E-->>P: token de acceso de la identidad gestionada
  P->>R: petición con el token
  R->>R: ¿la identidad tiene el rol sobre este recurso?
  R-->>P: aceptada o 401/403
```

### 8.4 Credenciales federadas (quién puede usar la identidad)

Es el equivalente de una política de confianza: Entra ID solo acepta los tokens de **una** ServiceAccount
concreta para cada identidad.

| Campo | Valor |
|---|---|
| `issuer` | `var.oidc_issuer_url` (AKS: `az aks show ... --query oidcIssuerProfile.issuerUrl`) |
| `audience` | `api://AzureADTokenExchange` |
| `subject` | `system:serviceaccount:<namespace>:<release>-java-service` |

Por eso el nombre de la ServiceAccount que crea el chart (`<release>-java-service`) debe coincidir con el
que calcula Terraform (`local.workload_subjects`). Un `fullnameOverride` en el chart rompería la relación.

### 8.5 Permisos por servicio

| Identidad | Event Hubs (scope: el event hub) | Blob (scope: el contenedor de checkpoints) | Azure SQL (su base de datos) |
|---|---|---|---|
| `orders-service` | Azure Event Hubs Data Sender | ninguno | `db_datareader`, `db_datawriter` |
| `shipping-service` | Azure Event Hubs Data Receiver | Storage Blob Data Contributor | ninguno |

Lo que decide cada línea es la variable `workloads` de Terraform: `sql = true/false`,
`eventhubs = send | listen | none` y `checkpoints = true/false`. `local.workload_roles` crea una asignación por
(servicio, rol, scope), solo donde hace falta. El scope es el event hub o el contenedor, nunca el namespace ni la
suscripción.

### 8.6 Usuarios de SQL con SID

Azure SQL no conoce las identidades de Entra ID hasta que se crea un usuario «contenido» para cada una. Solo en
Azure, `terraform_data.sql_workload_user` ejecuta con go-sqlcmd, como administrador de Entra ID:

```sql
IF USER_ID('id-orders-service-<sufijo>') IS NULL
  CREATE USER [id-orders-service-<sufijo>] WITH SID = 0x..., TYPE = E;
ALTER ROLE db_datareader ADD MEMBER [id-orders-service-<sufijo>];
ALTER ROLE db_datawriter ADD MEMBER [id-orders-service-<sufijo>];
```

`CREATE USER ... FROM EXTERNAL PROVIDER` obligaría al servidor SQL a buscar la identidad en Microsoft Graph (y a
tener permisos para ello). Con `WITH SID` no: el SID de una aplicación de Entra ID son los bytes de su client ID,
con los tres primeros grupos del GUID en *little-endian*:

```text
client ID  aabbccdd-eeff-1122-3344-556677889900
SID        0x DDCCBBAA FFEE 2211 3344556677889900
```

`local.workload_sql_sids` hace ese cálculo en HCL y `terraform test` lo comprueba con este mismo ejemplo.
go-sqlcmd necesita llegar al servidor: pasa `-var sql_deployer_ip=<tu IP pública>` o ejecuta Terraform desde
dentro de Azure.

### 8.7 Qué se aplica de verdad en local

| Control | ¿Se aplica? | Cómo se ve |
|---|---|---|
| Cada servicio recibe solo sus Secrets | sí | `kubectl get secrets -n shipping`: no hay `shipping-service-sql` |
| Contraseña de SQL | sí | sin el Secret, el pod no conecta (`Login failed`) |
| Claves SAS de Event Hubs y Blob | **no** | el emulador acepta `devkey` y su propia clave |
| Roles RBAC | **no** | se registran en Floci-AZ, no se comprueban |
| Intercambio de tokens | **no** | Floci-AZ no lo implementa |
| Permisos mínimos en SQL | **no** | localmente la app entra como `sqladmin` (`db_owner`) |

Lo que no se aplica en local se cubre con `terraform test` (§14.1), que comprueba subjects, roles, scopes,
ausencia de claves y SID sobre un plan del modo Azure.

---

## 9. El chart Helm `java-service`

### 9.1 Lo único que escribe un equipo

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
    enabled: false        # mínimo privilegio: sin credenciales de base de datos
  eventHubs:
    consumerGroup: shipping   # un consumer group por servicio consumidor
    checkpointStore:
      enabled: true
```

Fíjate en que `orders-service` no declara nada de Azure: los valores por defecto (`sql` y `eventHubs` activados,
event hub `orders`) son los de un productor.

### 9.2 Qué genera

| Objeto | Nombre | Cuándo |
|---|---|---|
| `Deployment` | `<release>-java-service` | siempre |
| `Service` (ClusterIP, puerto 80 → `http`) | `<release>-java-service` | siempre |
| `ServiceAccount` (con la anotación `azure.workload.identity/client-id`) | `<release>-java-service` | solo con Workload Identity |

**Cómo se calcula el nombre** (`java-service.fullname` en `_helpers.tpl`): si `fullnameOverride` está
definido, se usa; si el nombre del release ya contiene `java-service`, se usa el release; si no,
`<release>-java-service`. Siempre truncado a 63 caracteres (límite de Kubernetes).

**Etiquetas** que llevan todos los objetos: `app.kubernetes.io/name`, `instance`, `version` (= etiqueta de la
imagen), `managed-by`, `part-of: golden-path-java`, `helm.sh/chart` y `team`. El selector solo usa `name` e
`instance`, que no cambian entre versiones (un selector de Deployment no se puede modificar). Con Workload
Identity, el pod lleva además `azure.workload.identity/use: "true"`.

**Anotación** `golden-path/otel-agent`: versión del agente o `disabled`. Además de informar, cambiar la versión
del agente cambia la plantilla del pod y provoca un despliegue nuevo.

### 9.3 Inyección del agente OpenTelemetry

```mermaid
sequenceDiagram
  participant K as Kubernetes
  participant I as initContainer otel-agent
  participant V as volumen emptyDir /otel-agent
  participant J as contenedor app (JVM)
  K->>I: arranca (imagen autoinstrumentation-java:2.11.0)
  I->>V: cp /javaagent.jar /otel-agent/opentelemetry-javaagent.jar
  I-->>K: termina con código 0
  K->>J: arranca con JAVA_TOOL_OPTIONS y OTEL_*
  J->>V: la JVM carga -javaagent (volumen de solo lectura)
```

La JVM lee sola la variable `JAVA_TOOL_OPTIONS` (verás en los logs `Picked up JAVA_TOOL_OPTIONS: ...`), así que
funciona aunque la imagen solo haga `java -jar app.jar`.

El helper `java-service.javaToolOptions` construye la variable en este orden:

1. `-XX:MaxRAMPercentage=75` (siempre);
2. `-javaagent:/otel-agent/opentelemetry-javaagent.jar` (si `observability.enabled`);
3. cada elemento de `observability.extraAgentOptions` (si `observability.enabled`);
4. `jvm.extraOptions` del equipo (al final).

### 9.4 Variables de entorno que pone el chart

| Variable | Valor | De dónde sale |
|---|---|---|
| `K8S_NAMESPACE_NAME`, `K8S_POD_NAME`, `K8S_NODE_NAME` | datos del propio pod | Downward API |
| `JAVA_TOOL_OPTIONS` | ver §9.3 | helper |
| `OTEL_SERVICE_NAME` | `serviceName` o el nombre del release | helper `java-service.serviceName` |
| `OTEL_RESOURCE_ATTRIBUTES` | ver abajo | helper |
| `OTEL_EXPORTER_OTLP_ENDPOINT` / `_PROTOCOL` | `http://otel-collector.observability.svc.cluster.local:4318`, `http/protobuf` | `observability.exporter` |
| `OTEL_TRACES_EXPORTER`, `OTEL_METRICS_EXPORTER`, `OTEL_LOGS_EXPORTER` | `otlp` o `none` | `observability.*.enabled` |
| `OTEL_TRACES_SAMPLER` / `_ARG` | `parentbased_traceidratio` / `1.0` | `observability.traces` |
| `OTEL_METRIC_EXPORT_INTERVAL` | `30000` (ms) | `observability.metrics` |
| `OTEL_INSTRUMENTATION_LOGBACK_APPENDER_EXPERIMENTAL_*` | copiar atributos del logger y todo el MDC a los logs | fijo |
| `SPRING_DATASOURCE_URL` | Secret `<release>-sql` (local) o `azure.sql.url` (Workload Identity) | `azure.sql` |
| `SPRING_DATASOURCE_USERNAME`, `_PASSWORD` | Secret `<release>-sql` | solo modo Secrets |
| `SPRING_CLOUD_AZURE_EVENTHUBS_CONNECTIONSTRING` | Secret `<release>-eventhubs` | solo modo Secrets |
| `SPRING_CLOUD_AZURE_EVENTHUBS_NAMESPACE` | `azure.eventHubs.namespace` | solo Workload Identity |
| `SPRING_CLOUD_AZURE_EVENTHUBS_EVENTHUBNAME` | `orders` | `azure.eventHubs.eventHubName` |
| `SPRING_CLOUD_AZURE_EVENTHUBS_CONSUMER_CONSUMERGROUP` | `$Default` o el grupo del consumidor | `azure.eventHubs.consumerGroup` |
| `SPRING_CLOUD_AZURE_EVENTHUBS_PROCESSOR_CONSUMERGROUP` | el grupo del consumidor | solo con checkpoint store |
| `..._PROCESSOR_CHECKPOINTSTORE_ACCOUNTNAME` | Secret (local) o `accountName` (Workload Identity) | solo con checkpoint store |
| `..._PROCESSOR_CHECKPOINTSTORE_ENDPOINT`, `_CONNECTIONSTRING` | Secret `<release>-checkpoints` | checkpoint store, solo modo Secrets |
| `..._PROCESSOR_CHECKPOINTSTORE_CONTAINERNAME` | `eventhub-checkpoints` | solo con checkpoint store |
| lo que haya en `env` | valores del equipo | `env` (al final) |

Spring Boot convierte las variables en propiedades con su *relaxed binding*:
`SPRING_CLOUD_AZURE_EVENTHUBS_EVENTHUBNAME` equivale a `spring.cloud.azure.eventhubs.event-hub-name`. Por eso
la aplicación no necesita ninguna configuración propia.

¿Por qué `..._CHECKPOINTSTORE_ENDPOINT` en local? Con solo el nombre de la cuenta, Spring Cloud Azure construye
`https://<cuenta>.blob.core.windows.net` (Azure real); el Secret lleva el endpoint del emulador (§17).

`OTEL_RESOURCE_ATTRIBUTES` queda así para `orders-service`:

```text
k8s.namespace.name=$(K8S_NAMESPACE_NAME),k8s.pod.name=$(K8S_POD_NAME),k8s.node.name=$(K8S_NODE_NAME),
k8s.deployment.name=orders-service-java-service,service.namespace=orders,service.version=0.3.0,
deployment.environment.name=local
```

La sintaxis `$(VAR)` la expande **Kubernetes** (no el shell) con variables definidas antes en la misma lista:
por eso las tres `K8S_*` van primero. `service.namespace` es el equipo, y eso tiene una consecuencia importante
en Prometheus (§11.3).

**Compruébalo:**

```bash
kubectl -n shipping exec deploy/shipping-service-java-service -c app -- env | grep -E '^(OTEL|SPRING|JAVA)' | sort
```

### 9.5 Sondas

Spring Boot Actuator activa solo `/actuator/health/liveness` y `/actuator/health/readiness` cuando detecta
Kubernetes.

| Sonda | Ruta | Periodo | Efecto si falla |
|---|---|---|---|
| startup | `/actuator/health/liveness` | 5 s, hasta 30 fallos (150 s) | tras 150 s, Kubernetes reinicia el contenedor |
| liveness | `/actuator/health/liveness` | 10 s | reinicio del contenedor |
| readiness | `/actuator/health/readiness` | 5 s | el pod sale del Service (no recibe tráfico) |

Mientras la sonda *startup* no tiene éxito, las otras dos no se ejecutan: una JVM lenta en arrancar no se
reinicia por error.

### 9.6 Seguridad por defecto

| Ajuste | Dónde | Qué evita |
|---|---|---|
| `runAsNonRoot: true`, usuario y grupo 10001 | pod | ejecutar como root aunque la imagen lo pida |
| `fsGroup: 10001` | pod | problemas de permisos en los volúmenes |
| `seccompProfile: RuntimeDefault` | pod | llamadas al sistema peligrosas |
| `automountServiceAccountToken: false` | pod y ServiceAccount | que un atacante use la API de Kubernetes |
| `allowPrivilegeEscalation: false` | contenedores | `setuid` y similares |
| `readOnlyRootFilesystem: true` | contenedores | modificar binarios o dejar ficheros |
| `capabilities.drop: [ALL]` | contenedores | cualquier privilegio de Linux |
| `/tmp` como `emptyDir` de 256 Mi | app | la JVM y Tomcat necesitan escribir en `/tmp` |
| volumen del agente de 64 Mi, montado en solo lectura en la app | app | que la app modifique el agente |
| `limits.memory` obligatorio + `MaxRAMPercentage=75` | app | que la JVM supere el límite y la mate el kernel |

Con Workload Identity, el webhook de AKS monta su **propio** token proyectado (audiencia
`api://AzureADTokenExchange`, solo válido para Entra ID), independiente de `automountServiceAccountToken`.

¿Por qué el 75 %? El 25 % restante es para lo que no es *heap*: metaspace, hilos, buffers directos y el propio
agente OTel (unos 50-100 MiB).

### 9.7 Guardrails (`values.schema.json`)

Helm valida este esquema (JSON Schema draft-07) **antes** de renderizar. Si falla, no se crea nada y el error
dice `values don't meet the specifications of the schema`.

| Regla | Cómo está escrita | Ejemplo rechazado |
|---|---|---|
| `owner.team` obligatorio, minúsculas y guiones | `required` + `pattern: ^[a-z][a-z0-9-]{1,40}$` | `--set owner.team=` |
| imagen obligatoria, sin `latest` | `required` + `not: {enum: [latest]}` | `--set image.tag=latest` |
| `resources.limits.memory` obligatorio | `required: [memory]` | `--set resources.limits.memory=null` |
| agente con versión exacta | `pattern: ^[0-9]+\.[0-9]+\.[0-9]+$` | `--set observability.agent.tag=latest` |
| `env` no toca lo de la plataforma | `propertyNames.not.pattern` con la lista prohibida | `--set env.OTEL_TRACES_SAMPLER=always_on` |
| nombre de contenedor de Blob válido | `pattern` (3-63 minúsculas, dígitos y guiones) | `--set azure.eventHubs.checkpointStore.containerName=Bad_Name` |
| Workload Identity: client ID GUID | `if enabled then required clientId` + `pattern` | `--set azure.workloadIdentity.clientId=orders` |
| Workload Identity: JDBC con Entra ID | `pattern: ^jdbc:sqlserver://.*;authentication=ActiveDirectoryDefault` | URL con `user=...;password=...` |
| Workload Identity: namespace sin dominio | `pattern` sin puntos | `evhns-x.servicebus.windows.net` |
| Workload Identity: cuenta de checkpoints | `required accountName` + `pattern: ^[a-z0-9]{3,24}$` | `accountName` vacío |
| `jvm.maxRamPercentage` entre 25 y 85 | `minimum` / `maximum` | `90` |
| muestreo entre 0 y 1 como texto | `pattern` | `"1.5"` |
| intervalo de métricas ≥ 5 s | `minimum: 5000` | `1000` |
| `extraAgentOptions` solo `-Dclave=valor` | `pattern: ^-D...=.*$` | `-Xmx2g` |

La lista prohibida en `env` cubre `JAVA_TOOL_OPTIONS`, `K8S_*_NAME`, cualquier `OTEL_*`, las credenciales del
datasource, todo el cableado de Event Hubs y del checkpoint store, `SPRING_CLOUD_AZURE_CREDENTIAL_*` y las
variables de Workload Identity (`AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_FEDERATED_TOKEN_FILE`,
`AZURE_AUTHORITY_HOST`). En cambio, `SPRING_DATASOURCE_HIKARI_MAXIMUMPOOLSIZE` sí está permitida: es ajuste del
equipo.

**Un detalle técnico instructivo.** Helm valida con expresiones regulares RE2 (Go), que no admiten
*lookahead* (`(?!...)`). Para decir «cualquier nombre **excepto** estos», el esquema combina dos reglas:

```json
"propertyNames": {
  "pattern": "^[A-Za-z_][A-Za-z0-9_.-]*$",
  "not": { "pattern": "^(JAVA_TOOL_OPTIONS|K8S_(NAMESPACE|POD|NODE)_NAME|OTEL_.*|SPRING_DATASOURCE_(URL|USERNAME|PASSWORD)|...)$" }
}
```

**Lo que el esquema no hace:** no rechaza claves desconocidas (no hay `additionalProperties: false`). Una errata
como `observabilty.enabled=false` se ignora en silencio (ejercicio 6, §18).

**Botón de emergencia:** `observability.enabled=false` arranca la aplicación sin initContainer, sin
`-javaagent` y sin variables `OTEL_*`. `NOTES.txt` avisa con un `WARNING`. Útil si una versión del agente rompe
algo en producción.

### 9.8 `NOTES.txt`

Tras instalar, Helm imprime: el equipo, la versión del agente y adónde envía, cómo encontrar trazas, métricas y
logs de ese servicio en Grafana, y qué Secrets necesita (o, con Workload Identity, qué identidad usa y que no
necesita ningún Secret). Es documentación viva: siempre coincide con lo desplegado.

---

## 10. Las aplicaciones de ejemplo

Java 21, Spring Boot 3.4.1, Spring Cloud Azure 5.19.0. No tienen **ninguna línea de credenciales**, y la única
línea de telemetría es marcar un evento fallido en el consumidor.

### 10.1 `orders-service` (productor)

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

- `JdbcTemplate` lo configura Spring Boot a partir de las variables `SPRING_DATASOURCE_*` del chart.
- `EventHubProducerClient` lo **inyecta** Spring Cloud Azure, ya configurado con el namespace (o la cadena de
  conexión) y el event hub. La aplicación nunca llama a `connectionString(...)`.
- `producer.send(...)` es síncrono: si el envío falla, la petición falla con 500 y el SLO lo ve.
- Inyección de fallos para los simulacros: `?fail=http` responde 500 (después de consultar la base);
  `?fail=event` envía un evento terminado en ` FAIL` que el consumidor no podrá procesar.

Dependencias (`pom.xml`): `web`, `actuator`, `jdbc`, `mssql-jdbc` y `spring-cloud-azure-starter-eventhubs`.

### 10.2 `shipping-service` (consumidor)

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

- Spring Cloud Azure construye el `EventProcessorClient` (y su checkpoint store en Blob) al ver un
  `EventHubsRecordMessageListener` y un `EventHubsErrorHandler`, pero **no lo arranca**: el `SmartLifecycle`
  lo arranca y lo para con la aplicación.
- **Capturar toda excepción.** Si una excepción escapa de `processEvent`, el SDK cierra la partición. En el
  emulador la partición entraba después en un bucle de `LOST_PARTITION_OWNERSHIP` y sus eventos se acumulaban
  sin procesar hasta reiniciar el pod (§17).
- **Marcar el span.** Como la excepción no escapa, el SDK no sabría que el evento falló. `Span.current()` es el
  span `process orders` que creó el SDK; marcarlo en `ERROR` es lo que cuenta el SLO `events-availability`.
  Necesita la dependencia `io.opentelemetry:opentelemetry-api` (la implementa el agente).
- **Checkpoint en `finally`**: un evento fallido no se vuelve a entregar sin fin. Un servicio real lo enviaría
  antes a una cola de errores.
- `EventHubsErrorHandler` registra en `WARN` los errores de partición (conexión, propiedad).
- El consumer group sale de `SPRING_CLOUD_AZURE_EVENTHUBS_PROCESSOR_CONSUMERGROUP` (= `shipping`).
- Incluye `spring-boot-starter-web` aunque no tiene endpoints propios: Actuator necesita un servidor HTTP para
  las sondas.

Dependencias: `web`, `actuator`, `spring-cloud-azure-starter-eventhubs`,
`azure-messaging-eventhubs-checkpointstore-blob` y `opentelemetry-api`.

### 10.3 El `Dockerfile`

```dockerfile
FROM maven:3.9-eclipse-temurin-21 AS b        # etapa de compilación
WORKDIR /s
COPY . .
RUN mvn -q -B package -DskipTests
FROM eclipse-temurin:21-jre                   # etapa final: solo JRE
COPY --from=b /s/target/app.jar /app.jar
ENTRYPOINT ["java","-jar","/app.jar"]
```

*Multi-stage build*: Maven y el código fuente no llegan a la imagen final. El `ENTRYPOINT` no menciona el
agente: lo añade `JAVA_TOOL_OPTIONS`. La imagen no define usuario, pero el chart la ejecuta como 10001; funciona
porque `/app.jar` es legible por todos. `.dockerignore` excluye `target/`.

### 10.4 Contrato con los equipos

- `spring-boot-starter-actuator` (sondas en `/actuator/health/{liveness,readiness}`).
- `mssql-jdbc` si usan base de datos y `spring-cloud-azure-starter-eventhubs` si usan Event Hubs.
- **Dejar que Spring Cloud Azure construya los clientes:** inyectar `EventHubProducerClient`; para consumir,
  declarar un `EventHubsRecordMessageListener` y un `EventHubsErrorHandler` y arrancar el
  `EventProcessorClient`. Nunca `connectionString(...)` en el código.
- Consumidores: `EventProcessorClient` con checkpoint store en Blob
  (`azure.eventHubs.checkpointStore.enabled=true`) y su **propio consumer group** en minúsculas, nunca `$Default`.
- En el listener, **capturar toda excepción**, marcar el span en error y hacer checkpoint en `finally`
  (§10.2).
- No añadir otro exportador OTel o Micrometer OTLP (duplicaría métricas).
- Logs con SLF4J/Logback (lo que trae Spring Boot): el agente los captura.
- Usar una etiqueta de imagen nueva en cada versión (`latest` está prohibido).

---

## 11. Observabilidad

### 11.1 Flujo de cada señal

```mermaid
flowchart LR
  subgraph apps["pods de aplicaciones"]
    a["agente OTel"]
  end
  a -- "OTLP http :4318" --> c["otel-collector<br/>memory_limiter → k8s_attributes → batch"]
  c -- "OTLP gRPC :4317" --> t["Tempo"]
  c -- "OTLP http /api/v1/otlp" --> p["Prometheus"]
  c -- "OTLP http /otlp" --> l["Loki"]
  t -- "remote_write<br/>span metrics + service graph" --> p
  p -- alertas --> am["Alertmanager"]
```

| Señal | Camino | Nombre en el destino |
|---|---|---|
| Trazas | agente → colector → Tempo | spans con `service.name` |
| Métricas HTTP | agente → colector → Prometheus (receptor OTLP) | `http_server_request_duration_seconds_*` |
| Logs | agente → colector → Loki (con `trace_id`) | etiqueta `service_name` |
| Métricas de consumidores | Tempo las deriva de los spans → Prometheus | `traces_spanmetrics_*` |

### 11.2 Componentes y versiones (`platform/observability/install.sh`)

| Release | Chart | Versión chart | Versión app | Fichero de valores |
|---|---|---|---|---|
| `prometheus` | `prometheus-community/prometheus` | 31.0.2 | Prometheus v3.16.0 | `prometheus-values.yaml`, `prometheus-slo-values.yaml` (generado) |
| `loki` | `grafana/loki` | 7.7.0 | Loki 3.6.20 | `loki-values.yaml` |
| `tempo` | `grafana-community/tempo` | 3.2.1 | Tempo 3.1.1 | `tempo-values.yaml` |
| `grafana` | `grafana-community/grafana` | 14.7.1 | Grafana 13.3.2 | `grafana-values.yaml` |
| `otel-collector` | `open-telemetry/opentelemetry-collector` | 0.184.3 | Collector 0.166.0 (imagen contrib) | `otel-collector-values.yaml` |

Las versiones de chart están fijadas porque cada chart fija la imagen a su `appVersion`: fijar el chart fija
también la imagen. Los charts de Grafana y Tempo están en `grafana-community` desde el 30 de enero de 2026.
`install.sh` usa `helm upgrade --install`, así que se puede repetir para aplicar cambios.

### 11.3 El colector OTel (`otel-collector-values.yaml`)

| Parte | Valor | Por qué |
|---|---|---|
| receptores | `otlp` en 4317 (gRPC) y 4318 (HTTP) | único punto de entrada para todas las apps |
| `memory_limiter` | 80 % del límite, picos 20 % | rechaza datos antes de que lo mate el kernel |
| `k8s_attributes` (preset `kubernetesAttributes`) | enriquece con metadatos de Kubernetes | el preset crea también los permisos RBAC para leer la API |
| `batch` | agrupa envíos | menos peticiones a los backends |
| exportador `otlp_grpc/tempo` | `tempo:4317` | trazas |
| exportador `otlp_http/prometheus` | `prometheus-server/api/v1/otlp` | métricas |
| exportador `otlp_http/loki` | `loki:3100/otlp` | logs |

**Cómo se llama un servicio en Prometheus.** Al recibir métricas OTLP, Prometheus crea la etiqueta
`job = <service.namespace>/<service.name>`. Como el chart pone `service.namespace = owner.team`, las series de
`orders-service` llevan `job="orders/orders-service"`. Por eso:

- el dashboard filtra con `job=~".+/$service"`;
- las reglas de SLO extraen el servicio con `label_replace(..., "service", "$1", "job", "[^/]+/(.+)")`;
- la variable `service` del dashboard sale de `label_values(target_info, job)` con la regex `^[^/]+/(.+)$`.

### 11.4 Prometheus y Alertmanager (`prometheus-values.yaml`)

| Ajuste | Para qué |
|---|---|
| `web.enable-otlp-receiver` | recibir métricas OTLP en `/api/v1/otlp` |
| `web.enable-remote-write-receiver` | recibir las métricas que genera Tempo |
| `enable-feature=exemplar-storage` | guardar `trace_id` junto a las muestras (saltar a la traza) |
| `enable-feature=created-timestamp-zero-ingestion` | escribe un 0 al inicio de cada contador OTLP: `rate()` cuenta el primer pico de una serie nueva (el primer 5xx, un pod reiniciado) |
| `otlp.promote_resource_attributes` | convierte en etiquetas `service.namespace`, `service.version`, `deployment.environment.name`, `k8s.namespace.name`, `k8s.deployment.name` (las demás quedan en `target_info`) |
| `retention: 7d`, volumen de 8 Gi | local |
| `kube-state-metrics` activado; `node-exporter` y `pushgateway` desactivados | mínimo necesario |

Alertmanager:

```yaml
route:
  receiver: ticket                     # por defecto
  group_by: [alertname, service, slo]
  group_wait: 10s
  group_interval: 1m
  repeat_interval: 4h
  routes:
    - receiver: page
      matchers: ['severity="page"']
receivers:
  - name: page                         # vacío a propósito: conectar PagerDuty/Opsgenie
  - name: ticket                       # vacío a propósito: conectar Jira/Teams/Slack
```

- `group_by`: una notificación por alerta, servicio y SLO.
- `group_wait: 10s`: espera 10 s para agrupar alertas que llegan juntas antes de enviar la primera.
- `repeat_interval: 4h`: recuerda una alerta que sigue activa cada 4 horas.
- Sin persistencia: los silencios se pierden al reiniciar (solo local).

### 11.5 Tempo (`tempo-values.yaml`)

- Monolítico, retención 72 h, volumen de 8 Gi, receptor OTLP.
- `metricsGenerator` con dos procesadores:
  - `span-metrics`: por cada span, incrementa `traces_spanmetrics_calls_total` (con `status_code`) y un
    histograma `traces_spanmetrics_latency_*`, con etiquetas `service`, `span_name`, `span_kind`. Sus buckets
    son potencias de dos: por eso el SLO de latencia de eventos usa **0,512 s** y no 0,5 s.
  - `service-graphs`: el mapa de servicios de Grafana.
- `remote_write` a Prometheus con `send_exemplars: true`.

### 11.6 Loki (`loki-values.yaml`)

- Modo `SingleBinary` (un solo proceso), almacenamiento en disco, una réplica, sin autenticación, sin caché ni
  gateway.
- `allow_structured_metadata: true`: obligatorio para la ingesta OTLP. `trace_id` y `span_id` llegan como
  metadatos estructurados, no como etiquetas (no aumentan la cardinalidad).
- Algunos atributos de recurso se convierten en etiquetas, como `service.name` → `service_name`: por eso se
  consulta `{service_name="..."}`.

### 11.7 Grafana (`grafana-values.yaml`)

Cuatro fuentes de datos con UID fijo, **enlazadas entre sí**:

| Desde | Hacia | Cómo |
|---|---|---|
| Prometheus | Tempo | `exemplarTraceIdDestinations`: `trace_id` (agente) y `traceID` (span metrics de Tempo) |
| Loki | Tempo | `derivedFields`: el metadato `trace_id` se convierte en enlace |
| Tempo | Loki | `tracesToLogsV2`: `{service_name="<servicio del span>"} \| trace_id="<traza>"`, ±5 min |
| Tempo | Prometheus | `tracesToMetrics`, `serviceMap` |

Más Alertmanager como fuente (`handleGrafanaManagedAlerts: false`). La contraseña `admin` es solo para local.

**Dashboards como código.** `install.sh` convierte la carpeta `dashboards/` en el ConfigMap
`grafana-dashboards-golden-path`; Grafana lo carga en la carpeta *Golden Path* con `allowUiUpdates: false` y
`disableDeletion: true`. Para cambiarlo: editar el JSON (o exportarlo desde Grafana) y `make observability`.

### 11.8 El dashboard RED (`dashboards/java-service-red.json`)

Variable `service`: los valores de `job` en `target_info`, sin el equipo. Refresco cada 30 s, últimos 30 minutos.

| Fila | Panel | Consulta (resumida) |
|---|---|---|
| HTTP server | Rate | `sum by (http_route) (rate(http_server_request_duration_seconds_count{job=~".+/$service", http_route!~"/actuator.*"}[$__rate_interval]))` |
| HTTP server | Errors (%) | 5xx / total × 100, con `or vector(0)` para mostrar 0 y no «sin datos» |
| HTTP server | Duration | `histogram_quantile` p50, p95 y p99 sobre los buckets; exemplars en p99 |
| Event Hubs consumer | Rate | `traces_spanmetrics_calls_total{service="$service", span_kind="SPAN_KIND_CONSUMER"}` por `span_name` |
| Event Hubs consumer | Errors (%) | spans consumidores con `STATUS_CODE_ERROR` / total × 100 |
| Event Hubs consumer | Duration | p50, p95, p99 de `traces_spanmetrics_latency_bucket`; exemplars en p99 |

Las sondas `/actuator/*` se excluyen siempre: no son tráfico de usuarios. Las filas que no aplican a un servicio
quedan vacías (`orders-service` no consume, `shipping-service` no sirve HTTP).

Los puntos de los paneles Duration son **exemplars**: pasa el ratón sobre uno y elige *Query with Tempo* para abrir
la traza de esa petición o ese evento.

---

## 12. SLOs y alertas

### 12.1 Los cuatro SLOs (30 días)

| SLO | Objetivo | Evento total | Evento malo | Fuente |
|---|---|---|---|---|
| `http-availability` | 99,5 % | petición HTTP (sin `/actuator`) | respuesta 5xx | métricas del agente |
| `http-latency` | 99 % | petición HTTP | más de 500 ms (bucket `le="0.5"`) | métricas del agente |
| `events-availability` | 99,5 % | span `CONSUMER` | span con estado de error | span metrics de Tempo |
| `events-latency` | 99 % | span `CONSUMER` | procesado en más de 512 ms (bucket `le="0.512"`) | span metrics de Tempo |

Los umbrales de latencia deben ser **límites de bucket** del histograma: 0,5 s existe en los buckets HTTP del
agente; 0,512 s en los de Tempo (potencias de dos). Con un umbral que no sea un límite, la proporción sería una
estimación.

### 12.2 Presupuesto de error en números

Con 99,5 % se permite fallar el 0,5 % de los eventos en 30 días.

| Tráfico | Eventos en 30 días | Presupuesto (0,5 %) |
|---|---|---|
| 1 petición/s | 2 592 000 | 12 960 fallos |
| 10 peticiones/s | 25 920 000 | 129 600 fallos |

Si el tráfico fuera constante y todo fallara a la vez, el presupuesto del 99,5 % equivale a unas 3,6 horas de
caída total al mes (0,5 % de 720 h).

### 12.3 Entender el burn rate

```text
burn rate = proporción de errores observada / (1 − objetivo)
presupuesto gastado = burn rate × duración de la ventana / 30 días
```

Un **burn rate 1** gasta justo el presupuesto en 30 días. Un burn rate 14,4 significa fallar
14,4 × 0,5 % = 7,2 % de las peticiones: en una hora se va 14,4 × 1 h / 720 h = **2 %** del presupuesto del mes.

Cada alerta exige **dos ventanas** a la vez: la larga evita falsas alarmas por un pico breve y la corta hace que
la alerta se apague pronto cuando el problema termina.

| Alerta | Ventanas | Burn rate | Umbral con 99,5 % | Umbral con 99 % | Presupuesto gastado | Acción |
|---|---|---|---|---|---|---|
| `SLOErrorBudgetBurnFast` | 1 h y 5 min | 14,4 | 7,2 % | 14,4 % | 2 % en 1 h | página |
| | 6 h y 30 min | 6 | 3 % | 6 % | 5 % en 6 h | página |
| `SLOErrorBudgetBurnSlow` | 1 d y 2 h | 3 | 1,5 % | 3 % | 10 % en 1 día | ticket |
| | 3 d y 6 h | 1 | 0,5 % | 1 % | 10 % en 3 días | ticket |

Son los valores de la tabla 5-8 del capítulo «Alerting on SLOs» del
[SRE Workbook de Google](https://sre.google/workbook/alerting-on-slos/).

La página exige además **al menos 100 eventos** en la ventana larga, para no despertar a nadie por un único
fallo en un servicio con poco tráfico (con 3 peticiones, 1 error es un 33 %). El ticket no tiene ese mínimo:
un solo fallo en un servicio con muy poco tráfico abre un ticket (decisión consciente).

Una página se apaga entre 5 y 30 minutos después de que termine el problema (según la pareja que saltó); un
ticket, entre 2 y 6 horas después.

### 12.4 Ejemplos resueltos

1. *`orders-service` empieza a devolver 5xx al 23 % de las peticiones tras 5 horas sanas.*
   La ventana de 5 min supera el 7,2 % casi enseguida, pero la de 1 h está diluida por la hora sana anterior:
   a los 5 minutos va por ~2,4 % y hacia el minuto 20 pasa del 7,2 %. Ventana 6 h: diluida (~1,6 %), no llega
   al 3 %. **Página por la pareja 1 h/5 min, unos 20 minutos después del inicio.**
2. *Un 4 % de errores durante 6 horas.* 4 % < 7,2 %: la pareja 1 h no salta. 4 % > 3 %: la pareja 6 h sí, cuando
   la media de 6 h supera el 3 %. **Página por la pareja 6 h/30 min.**
3. *Un 1 % de errores durante 7 horas* (burn rate 2). Ninguna pareja de página (1 % < 3 %). Pareja 1 d/2 h:
   necesita 1,5 %, no salta. Pareja 3 d/6 h: necesita 0,5 % en ambas ventanas y las dos están en ~1 %.
   **Ticket por la pareja 3 d/6 h, nunca página.**
4. *60 peticiones por hora, la mitad fallan.* Proporción enorme, pero 60 < 100 eventos: **no hay página**, sí
   ticket. Con 120 peticiones por hora, sí hay página.
5. *`make slo-drill`: 200 peticiones, la mitad con 500.* Proporción del 50 %, burn rate 100, y 200 eventos en la
   última hora: **página en ~1 minuto** (lo que tarda en llegar la métrica y evaluarse la regla).

Los cuatro primeros casos (y más) están en `rules.test.yaml` y se verifican en cada `make test`.

### 12.5 Cómo están escritas las reglas

Las reglas tienen dos niveles: 60 reglas de grabación y 2 de alerta.

**Reglas de grabación** (cada 30 s), para cada SLO y cada ventana `5m, 30m, 1h, 2h, 6h, 1d, 3d`:

- `slo:objective:ratio{slo="..."}`: el objetivo como serie constante (`vector(0.995)`).
- `slo:sli_error:ratio_rate<ventana>{service, slo}`: proporción de eventos malos.
- `slo:sli_events:rate<ventana>{service, slo}`: eventos por segundo (para el mínimo de 100).

Para SLOs con evento «malo» (disponibilidad):

```promql
(sum by (service) (rate(malos[5m])) or (sum by (service) (rate(total[5m])) * 0))
/ sum by (service) (rate(total[5m]))
```

El `or (total * 0)` es clave: si un servicio nunca ha dado un 5xx, la serie de errores **no existe**, y sin ese
truco la proporción sería «sin datos» en lugar de 0.

Para SLOs con evento «bueno» (latencia): `1 − (bucket{le="0.5"} / total)`.

**Reglas de alerta**, por ejemplo la pareja 1 h/5 min:

```promql
(slo:sli_error:ratio_rate1h > on (slo) group_left () (14.4 * (1 - slo:objective:ratio)))
and
(slo:sli_error:ratio_rate5m > on (slo) group_left () (14.4 * (1 - slo:objective:ratio)))
and
(slo:sli_events:rate1h * 3600 >= 100)
```

`on (slo) group_left ()` empareja cada serie `{service, slo}` con el objetivo de su `slo` (que no tiene
`service`). Así **una sola regla vale para todos los servicios y todos los SLOs**. Cada alerta lleva en sus
anotaciones `summary`, `description`, `runbook_url` y `dashboard` (enlace al dashboard con el servicio ya
elegido).

### 12.6 El generador (`slo/generate.py`)

| Constante | Valor | Para qué |
|---|---|---|
| `SLOS` | 4 entradas con `objective`, `description`, `total` y `bad` o `good` | define los SLOs |
| `PAGE` | `[("1h","5m",14.4), ("6h","30m",6)]` | parejas que despiertan |
| `TICKET` | `[("1d","2h",3), ("3d","6h",1)]` | parejas de ticket |
| `WINDOWS` | las 7 ventanas | reglas de grabación |
| `MIN_EVENTS_TO_PAGE` | 100 | mínimo de tráfico para la página |
| `RUNBOOK` | URL del runbook en GitHub | anotación `runbook_url` |

Escribe **dos** ficheros con el mismo contenido: `slo/rules.yaml` (formato de reglas de Prometheus, para
`promtool`) y `prometheus-slo-values.yaml` (las mismas reglas como valores del chart de Prometheus). Incluye un
escritor YAML mínimo para no depender de PyYAML en CI. Con `--check` no escribe nada y falla si los ficheros no
coinciden: así la CI detecta que alguien cambió `generate.py` sin regenerar, o editó a mano un fichero generado.

### 12.7 Lo que los SLOs no ven

Un consumidor **parado** no procesa nada: no hay spans `CONSUMER`, ni buenos ni malos, así que **no gasta
presupuesto de error** y ninguna alerta salta. Esta PoC no mide el retraso (*lag*) del consumer group en Event
Hubs: es una limitación conocida (§18). Mientras tanto, el panel *Rate* de la fila *Event Hubs consumer* cae a
cero.

Tampoco ven un servicio sin tráfico (no hay SLI) ni la saturación (CPU, memoria, conexiones).

### 12.8 Notificaciones

Alertmanager separa `page` y `ticket`, pero los dos receptores están **vacíos a propósito**: hay que conectar
PagerDuty u Opsgenie a `page` y Jira, Teams o Slack a `ticket` en `prometheus-values.yaml` (sección
`alertmanager.config.receivers`).

Las alertas activas se ven en Grafana (**Alerting → Alert rules**, y **Alerting → Active notifications** con
*Choose Alertmanager* = `Alertmanager`, que muestra a qué receptor fue cada una) y en la interfaz de
Alertmanager.

### 12.9 Cambiar un SLO

1. Editar `platform/observability/slo/generate.py`.
2. `python3 platform/observability/slo/generate.py` (regenera `rules.yaml` y `prometheus-slo-values.yaml`).
3. Ajustar o añadir casos en `rules.test.yaml` si cambian umbrales.
4. `make test`.
5. `make observability` para cargarlo en Prometheus.

**No editar los ficheros generados.**

---

## 13. Parametrización completa

### 13.1 Makefile

| Variable | Defecto | Ejemplo |
|---|---|---|
| `PROFILE` | `golden-path` | `make up PROFILE=otro` |
| `CPUS` | `6` | `make cluster CPUS=4` |
| `MEMORY` | `8g` | `make cluster MEMORY=6g` |
| `MODE` | `http` | `make slo-drill MODE=event` |
| `SERVICES` | los dos ejemplos | `release:namespace:componentes` |
| `CA_BUNDLE` | `.floci/ca-bundle.pem` | CA que Terraform necesita (`SSL_CERT_FILE`) |

Cambiar `PROFILE` no cambia los scripts que usan el contexto actual de `kubectl`. Bajar CPU o memoria puede
dejar pods del stack de observabilidad en `Pending`.

### 13.2 Terraform

| Variable | Defecto | Uso |
|---|---|---|
| `target` | `floci` | `floci` o `azure` (validado) |
| `subscription_id` | `null` | solo Azure; si es `null`, `ARM_SUBSCRIPTION_ID` |
| `floci_metadata_host` | `localhost:4577` | API ARM de Floci-AZ (sin esquema; el proveedor usa HTTPS) |
| `data_plane_host` | `host.minikube.internal` | nombre con el que los pods llegan al emulador |
| `floci_eventhub_namespace` | `emulatorNs1` | namespace de Event Hubs del emulador |
| `eventhub_amqp_port` / `sql_port` | `5672` / `1433` | puertos del emulador |
| `service_name` | `orders-service` | prefijo de recursos y nombre de la base de datos, 3-31 caracteres (validado) |
| `team` | `platform` | etiqueta |
| `location` | `westeurope` | región |
| `eventhub_name` / `eventhub_partitions` | `orders` / `4` | event hub (en local, debe estar en `compose.yaml`) |
| `consumer_group` | `shipping` | consumer group del consumidor (en local, debe estar en `compose.yaml`) |
| `oidc_issuer_url` | `https://kubernetes.default.svc.cluster.local` | emisor OIDC del clúster; debe empezar por `https://` (validado) |
| `workloads` | los dos servicios | `namespace`, `sql` (bool), `eventhubs` (`send`, `listen`, `none`, validado), `checkpoints` (bool) |
| `sql_deployer_ip` | `null` | solo Azure: IP permitida en el firewall de SQL para crear los usuarios |

Todos los recursos llevan las etiquetas `service`, `team`, `environment` (`local` o `azure`),
`managed_by=terraform` y `golden_path=java-spring-boot`.

### 13.3 Chart

| Valor | Defecto | Notas |
|---|---|---|
| `owner.team`, `image.repository`, `image.tag` | **obligatorios** | |
| `image.pullPolicy` | `IfNotPresent` | `Always`, `IfNotPresent` o `Never` |
| `nameOverride`, `fullnameOverride` | vacíos | cuidado: cambian el nombre de la ServiceAccount (§8.4) |
| `serviceName` | nombre del release | `service.name` en OTel |
| `replicaCount`, `containerPort` | 1, 8080 | |
| `service.type`, `service.port` | `ClusterIP`, 80 | |
| `environment` | `local` | `deployment.environment.name` |
| `resources` | 250m CPU, 512Mi / límite 1Gi | sin límite de CPU: la JVM no sufre *throttling* al arrancar |
| `jvm.maxRamPercentage`, `jvm.extraOptions` | 75, vacío | 25-85 |
| `probes.*` | rutas de Actuator | `probes.enabled=false` las desactiva |
| `env` | vacío | variables propias del equipo |
| `azure.workloadIdentity.enabled` / `clientId` | `false` / vacío | modo Workload Identity |
| `azure.sql.enabled` / `existingSecret` / `url` | `true` / `<release>-sql` / vacío | `url` solo con Workload Identity |
| `azure.eventHubs.enabled` / `existingSecret` / `namespace` | `true` / `<release>-eventhubs` / vacío | `namespace` solo con Workload Identity |
| `azure.eventHubs.eventHubName` / `consumerGroup` | `orders` / `$Default` | consumidores: su propio grupo |
| `azure.eventHubs.checkpointStore.enabled` / `existingSecret` / `accountName` / `containerName` | `false` / `<release>-checkpoints` / vacío / `eventhub-checkpoints` | solo consumidores; `accountName` solo con Workload Identity |
| `observability.enabled` | `true` | botón de emergencia |
| `observability.agent.image` / `tag` / `jarPathInImage` | imagen del operador OTel / `2.11.0` / `/javaagent.jar` | |
| `observability.exporter.endpoint` / `protocol` | colector:4318 / `http/protobuf` | `grpc` usaría el 4317 |
| `observability.traces.sampler` / `samplerArg` | `parentbased_traceidratio` / `"1.0"` (100 %) | |
| `observability.metrics.exportIntervalMillis` | 30000 | mínimo 5000 |
| `observability.logs.enabled` | `true` | |
| `observability.resourceAttributes`, `extraAgentOptions` | vacíos | |
| `podAnnotations`, `podLabels`, `nodeSelector`, `tolerations`, `affinity` | vacíos | |

### 13.4 SLOs (`generate.py`)

Ver la tabla de §12.6.

---

## 14. Pruebas

La estrategia tiene cuatro niveles: **estáticas** (rápidas, sin clúster, en CI), **mutaciones** (¿detectan las
pruebas un error de verdad?), **de extremo a extremo** (con el entorno levantado) y **simulacros** (incidentes
reales).

### 14.1 Estáticas (`make test`, sin clúster)

| Prueba | Qué comprueba | Resultado |
|---|---|---|
| `scripts/test-chart.sh` | `helm lint --strict`, manifiestos válidos con `kubeconform`, inyección del agente, cableado, Workload Identity, guardrails | **32/32** |
| `terraform test` | modo Azure simulado: subjects, roles y scopes, sin claves, `helm_values`, SID; y modo local | **5/5** |
| `generate.py --check` | reglas generadas al día | OK |
| `promtool test rules` | incidentes sintéticos contra las reglas reales | **SUCCESS** (8 escenarios) |

**`test-chart.sh` en detalle:**

| Grupo | Casos |
|---|---|
| Lint | los dos ficheros de ejemplo con `--strict` |
| Manifiestos válidos (`kubeconform -strict`) | agente activado y desactivado, consumidor, Workload Identity para productor y consumidor |
| Agente | inyectado por defecto; el botón de emergencia lo quita |
| Cableado | el productor tiene SQL y no checkpoint store; el consumidor tiene checkpoint store y su propio grupo, sin SQL |
| Workload Identity | ServiceAccount `<release>-java-service` con el client ID, etiqueta del webhook, ningún `secretKeyRef`; en modo Secrets, nada de eso |
| Guardrails (19 rechazos) | equipo vacío, `latest`, `JAVA_TOOL_OPTIONS`, dos `OTEL_*`, URL de datasource, cadena de Event Hubs, checkpoint store, nombre de contenedor inválido, agente flotante, sin límite de memoria, Workload Identity sin client ID, con client ID no GUID, con URL con contraseña, sin namespace, con namespace FQDN, `AZURE_CLIENT_ID`, `SPRING_CLOUD_AZURE_CREDENTIAL_*`, namespace de Event Hubs en `env` |
| Aceptación | variables propias del equipo siguen funcionando (con `--set-string`) |

La función `reject` exige que el error sea **del esquema**: si el render falla por otra causa, la prueba falla.

**`terraform test` en detalle** (`tests/workload_identity.tftest.hcl`): un `mock_provider "azurerm"` con
`override_during = plan` devuelve valores ficticios ya conocidos en el `plan` (IDs con formato ARM, porque el
proveedor los valida; client ID `aabbccdd-...`) y cada `run` hace solo un `plan`. Así no se ejecuta ningún
*provisioner* (`sqlcmd`, `curl`).

| Caso | Comprueba |
|---|---|
| `azure_trusts_each_service_account` | subjects exactos `system:serviceaccount:orders:orders-service-java-service` y el de `shipping`; emisor del clúster y audiencia `api://AzureADTokenExchange` |
| `azure_grants_least_privilege` | exactamente tres asignaciones (Sender, Receiver, Blob Data Contributor); scope = event hub y contenedor; solo `orders-service` tiene usuario SQL |
| `azure_has_no_keys_or_passwords` | sin SAS, sin clave de almacenamiento, SQL solo Entra ID y sin contraseña; ninguna cadena ni contraseña en las salidas |
| `azure_helm_values_are_complete` | client ID, JDBC con `ActiveDirectoryDefault`, consumidor con su grupo y checkpoint store, productor sin ellos; SID `0xDDCCBBAAFFEE22113344556677889900` |
| `floci_keeps_secrets_mode` | en local: 2 identidades y 3 roles registrados, sin administrador Entra ni usuarios SQL, Blob con Shared Key |

**`rules.test.yaml` en detalle:** cada escenario alimenta series sintéticas minuto a minuto
(`'0+1000x90'` = +1000 eventos por minuto durante 90 minutos) y comprueba qué alertas existen en un instante.

| Escenario | Resultado esperado |
|---|---|
| servicio sano, sin series 5xx; sondas fallando | proporción 0 (no «sin datos»), ninguna alerta |
| caída brusca del 23 % tras 5 h sanas | página por 1 h/5 min a los ~20 min, no antes |
| 4 % durante 6 h | página por 6 h/30 min |
| fuga lenta del 1 % durante 7 h | nunca página; ticket por 3 d/6 h |
| 2 días sanos y un día con 2 % | solo la pareja 1 d/2 h |
| poco tráfico (60/h, mitad errores) | sin página, con ticket; a 120/h sí página |
| latencia: 60 % por encima de 500 ms 15 min | página de `http-latency` |
| consumidor: un tercio de eventos fallan | página solo del consumidor, no del productor sano |

### 14.2 Mutaciones (¿las pruebas detectan errores reales?)

Una prueba que nunca falla no prueba nada. Se introdujeron errores deliberados en el código y se comprobó que
alguna prueba fallaba:

| Objetivo | Cambios deliberados | Detectados |
|---|---|---|
| Terraform (`terraform test`) | 17: subject, audiencia, roles, scopes, SID, claves activadas, salidas con secretos... | **17/17** |
| Reglas de SLO (`promtool test rules`) | 11: los 4 burn rates, el umbral de volumen, 2 objetivos, el bucket `le`, `or` → `and`, `STATUS_CODE`, filtro de actuator | **11/11** |

Así se encontraron pruebas de SLO que no detectaban nada porque un escenario activaba varias parejas de ventanas
a la vez (§17).

### 14.3 De extremo a extremo (`make smoke`)

`scripts/smoke-test.sh` espera a que los dos Deployments estén listos y lanza un pod temporal
`curlimages/curl:8.11.1` **dentro** del clúster (así usa los nombres DNS internos). Cada comprobación se
reintenta 24 veces cada 5 s.

| # | Comprobación | Cómo |
|---|---|---|
| 1 | app: consulta SQL + envío a Event Hubs | `GET /order` devuelve `ok ...` |
| 2 | Tempo: traza de esta ejecución | TraceQL `GET /order` sin error desde el inicio de la prueba |
| 3 | Prometheus: métricas HTTP | `http_server_request_duration_seconds_count{http_route="/order"}` |
| 4 | Loki: log de la app | `{service_name="orders-service"} \|= "order processed"` |
| 5 | Loki: el consumidor consumió | `{service_name="shipping-service"} \|= "order shipped"` |
| 6 | Tempo: **una** traza productor → Event Hubs → consumidor | TraceQL `{...GET /order} >> {...shipping-service && kind=consumer && status!=error}` |
| 7 | Prometheus: alertas de SLO cargadas | `/api/v1/rules` contiene `SLOErrorBudgetBurnFast` |
| 8 | SLO `http-availability` calculado | `slo:sli_error:ratio_rate5m{service="orders-service"}` |
| 9 | SLO `events-availability` calculado | ídem para `shipping-service` |
| 10 | Alertmanager conectado | `/api/v1/alertmanagers` tiene uno activo |
| 11 | Grafana: dashboard aprovisionado | `"provisioned":true` |
| 12 | Grafana: el dashboard lista el servicio | `label_values(target_info, job)` contiene `/orders-service` |

La comprobación 6 es la prueba de que la traza cruza Event Hubs. El script acepta argumentos
(`[release] [namespace] [consumidor] [namespace del consumidor]`) para probar otro servicio; con `""` como
consumidor, se salta sus comprobaciones.

### 14.4 Simulacros (provocan incidentes reales)

| Comando | Qué hace | Alerta esperada | Tiempo observado |
|---|---|---|---|
| `make slo-drill` | 200 peticiones, una de cada dos con `?fail=http` | `SLOErrorBudgetBurnFast` de `orders-service` / `http-availability` | ~55 s |
| `make slo-drill MODE=event` | 200 peticiones, una de cada dos con `?fail=event` | la de `shipping-service` / `events-availability` | ~60 s |

Cómo funciona: un pod `curl` temporal genera el tráfico y consulta la API de Alertmanager cada 5 s (hasta
6 minutos) hasta ver la alerta **enrutada al receptor `page`** (prueba también el enrutado).

Las alertas de SLO siguen activas un rato después (la página entre 5 y 30 minutos; el ticket, horas). Si la
página ya está activa, el simulacro se niega a ejecutarse (`SKIP`): no probaría nada.

### 14.5 Integración continua (`.github/workflows/ci.yml`)

Se ejecuta en cada *pull request* y en cada *push* a `main`. Tres trabajos en paralelo:

| Trabajo | Pasos |
|---|---|
| `chart` | Helm 3.17.3, `test-chart.sh`, dashboards con JSON válido y `uid` |
| `slo` | `generate.py --check`, `promtool check rules`, `promtool test rules` |
| `terraform` | Terraform 1.17.3, `fmt -check`, `init -lockfile=readonly`, `validate`, `test` |

Buenas prácticas aplicadas: acciones fijadas por **hash de commit** (no por etiqueta, que puede moverse),
`permissions: contents: read`, `persist-credentials: false`, `timeout-minutes` y `concurrency` que cancela
ejecuciones antiguas de la misma rama. La CI no arranca Floci-AZ ni un clúster: el extremo a extremo se prueba en
local.

### 14.6 Ciclo completo final (entorno recreado desde cero)

Ejecutado con el código final (`make down` previo, imágenes `0.3.0`, chart 0.2.0):

| Paso | Resultado |
|---|---|
| `make up` desde cero | **OK en 358 s**: `terraform apply` de 16 recursos y smoke test **12/12** |
| `make slo-drill` (HTTP) | **PASS**: página de `orders-service` / `http-availability` en ~55 s, ruta `page` |
| `make slo-drill MODE=event` | **PASS**: página de `shipping-service` / `events-availability` en ~60 s, ruta `page` |
| Smoke test después de los incidentes | **12/12** |
| Consumidor | 202 eventos procesados, **100/100 fallidos contabilizados**, 0 avisos además de esos 100 errores, 0 pérdidas de partición, **4/4 particiones** con consumidor |
| Secrets en el clúster | solo los necesarios: `orders-service-sql`, `orders-service-eventhubs`, `shipping-service-eventhubs`, `shipping-service-checkpoints` |
| `make test` | chart **32/32**, `terraform test` **5/5**, reglas SLO al día, promtool **SUCCESS** |
| `make down` | sin restos (ni contenedores ni perfil de minikube) |
| Navegador (Playwright 1.65.3 contra Grafana 13) | dashboard RED con datos; en *Active notifications*, las alertas de los dos servicios enrutadas a `page` y `ticket` |

Otras verificaciones: el simulacro con la página ya activa responde `SKIP`; con `created-timestamp-zero-ingestion`,
`increase()` cuenta la primera ráfaga de una serie nueva (≈51 de 50 por la extrapolación; antes, 0);
`create-k8s-secrets.sh` sin estado aborta y no crea el Secret; el `helm_values` real de Floci-AZ renderiza en el
chart sin ningún `secretKeyRef`.

---

## 15. Ejercicios prácticos

Cada ejercicio indica qué necesita y qué debes observar. Hazlos en orden; al terminar, deja el entorno como
estaba.

### Ejercicio 1. Lo que sabe Terraform (necesita `make azure`)

```bash
terraform -chdir=infra/terraform state list
terraform -chdir=infra/terraform state show 'azurerm_federated_identity_credential.workload["shipping-service"]'
terraform -chdir=infra/terraform output -json workload_identity_client_ids
terraform -chdir=infra/terraform output -json helm_values | jq '."shipping-service"'
```

**Observa:** el `subject` de la credencial federada y el nombre de la ServiceAccount que crearía el chart.
**Pregunta:** ¿por qué hay 3 asignaciones de rol y no 4? ¿Qué servicio no tiene rol de Blob y por qué?

### Ejercicio 2. Un plan del modo Azure sin Azure (sin entorno)

```bash
terraform -chdir=infra/terraform init -backend=false
terraform -chdir=infra/terraform test -verbose
```

**Observa:** los planes de cada caso. Cambia temporalmente en `workload-identity.tf` el rol
`"Azure Event Hubs Data Sender"` por `"Azure Event Hubs Data Owner"` y vuelve a ejecutar: debe fallar
`azure_grants_least_privilege`. Deshaz el cambio.

### Ejercicio 3. Calcular un SID a mano (sin entorno)

Con el client ID `aabbccdd-eeff-1122-3344-556677889900`, escribe en papel el SID siguiendo §8.6 (invierte los
bytes de los tres primeros grupos). Luego compruébalo:

```bash
python3 -c "import uuid; print('0x' + uuid.UUID('aabbccdd-eeff-1122-3344-556677889900').bytes_le.hex().upper())"
```

**Observa:** `bytes_le` es exactamente el orden de bytes de un GUID de Windows. Compara con
`local.workload_sql_sids` en `workload-identity.tf` y con el caso `azure_helm_values_are_complete`.

### Ejercicio 4. Entrar en SQL Server a mano (necesita `make azure`)

Repite a mano lo que hace el bootstrap de Terraform:

```bash
sql=$(docker ps --format '{{.Names}}' --filter name=floci-az-sql- | head -1)
docker exec -e SQLCMDPASSWORD="$(terraform -chdir=infra/terraform output -raw sql_password)" "$sql" \
  /opt/mssql-tools18/bin/sqlcmd -C -S localhost -U sqladmin -d orders_service \
  -Q "SELECT SUSER_NAME() AS login, DB_NAME() AS db, IS_ROLEMEMBER('db_owner') AS owner"
```

**Observa:** el login es `sqladmin`, la base `orders_service` y es `db_owner`. **Pregunta:** ¿qué cambia en
Azure (§8.6) y por qué es mejor?

### Ejercicio 5. Renderizar el chart (sin entorno)

```bash
helm template shipping-service charts/java-service \
  -f charts/java-service/examples/shipping-service-local.yaml > /tmp/shipping.yaml
grep -n -A1 -E 'JAVA_TOOL_OPTIONS|OTEL_RESOURCE_ATTRIBUTES|CONSUMERGROUP|CHECKPOINTSTORE' /tmp/shipping.yaml
```

Repite añadiendo los valores de Workload Identity que usa `test-chart.sh` (variable `WI`) y compara: aparece la
`ServiceAccount`, la etiqueta `azure.workload.identity/use`, desaparecen los `secretKeyRef` y aparece
`SPRING_CLOUD_AZURE_EVENTHUBS_NAMESPACE`.

### Ejercicio 6. Romper los guardrails (sin entorno)

```bash
V=charts/java-service/examples/orders-service-local.yaml
helm template x charts/java-service -f $V --set image.tag=latest
helm template x charts/java-service -f $V --set env.OTEL_SERVICE_NAME=otro
helm template x charts/java-service -f $V --set env.AZURE_CLIENT_ID=x
helm template x charts/java-service -f $V --set azure.workloadIdentity.enabled=true
helm template x charts/java-service -f $V --set observabilty.enabled=false | grep -c javaagent
```

**Observa:** cada mensaje indica la ruta del valor y la regla incumplida; búscala en `values.schema.json`. La
última orden **no falla**: la errata `observabilty` se ignora y el agente sigue inyectado. ¿Qué añadirías al
esquema para rechazarla?

### Ejercicio 7. El botón de emergencia (necesita `make app`)

```bash
helm -n orders upgrade orders-service charts/java-service \
  -f charts/java-service/examples/orders-service-local.yaml --set observability.enabled=false
kubectl -n orders get deploy orders-service-java-service -o yaml | grep -E 'otel-agent|javaagent'
```

**Observa:** la anotación pasa a `disabled`, no hay initContainer y las nuevas peticiones no generan trazas.
**Restaura:** `make app`.

### Ejercicio 8. Seguir una petición (necesita `make up`)

1. Port-forward de Grafana y de `orders-service` (§5.7), y envía 5 peticiones.
2. Explore → Tempo → `{resource.service.name="orders-service"}`: abre una traza. Identifica los spans
   `GET /order`, la consulta SQL, `send orders`, `process orders` y `checkpoint orders` (los dos últimos de
   `shipping-service`).
3. Desde el span de `shipping-service`, usa *Logs for this span*: debe aparecer `order shipped`.
4. Mira los atributos de recurso del span: `k8s.pod.name`, `service.namespace`, `service.version`.

### Ejercicio 9. PromQL paso a paso (necesita `make up`)

En Explore → Prometheus, ejecuta y entiende cada una:

```promql
http_server_request_duration_seconds_count                       # contadores en bruto: mira la etiqueta job
rate(http_server_request_duration_seconds_count[5m])             # peticiones por segundo
sum by (job) (rate(http_server_request_duration_seconds_count[5m]))
target_info                                                      # atributos de recurso no promovidos
traces_spanmetrics_calls_total{span_kind="SPAN_KIND_CONSUMER"}   # eventos procesados, por status_code
slo:sli_error:ratio_rate5m                                       # proporción de error por servicio y SLO
slo:sli_error:ratio_rate1h / on (slo) group_left () (1 - slo:objective:ratio)   # ¡burn rate en 1 h!
```

### Ejercicio 10. Provocar una página (necesita `make up`)

```bash
make slo-drill
kubectl -n observability port-forward svc/prometheus-alertmanager 9093:9093   # en otra terminal
```

**Observa** en <http://localhost:9093> la alerta con `severity=page`, `service=orders-service`,
`slo=http-availability`. En Prometheus → Alerts, compara `SLOErrorBudgetBurnFast` (activa) y
`SLOErrorBudgetBurnSlow`. Calcula a mano el burn rate: 50 % de errores / 0,5 % = 100.
Crea un silencio para `service="orders-service"` de 30 minutos y observa cómo la alerta pasa a silenciada.
Luego, con `make slo-drill MODE=event`, busca en Tempo el span `process orders` en error con la excepción
registrada.

### Ejercicio 11. Añadir un caso de prueba de reglas (sin entorno)

En `rules.test.yaml`, copia el escenario del servicio sano y cambia la serie 5xx para que falle el 10 % durante
10 minutos. Antes de ejecutar, **predice**: ¿página? ¿por qué pareja? Luego:

```bash
docker run --rm -v "$PWD/platform/observability/slo:/slo:Z" --entrypoint promtool \
  prom/prometheus:v3.16.0 test rules /slo/rules.test.yaml
```

Ajusta `exp_alerts` hasta que pase y entiende cada diferencia. Deshaz el cambio si no quieres conservarlo.

### Ejercicio 12. Cambiar un SLO correctamente (sin entorno)

Cambia en `generate.py` el objetivo de `http-latency` a `0.995`. Ejecuta `make test` **sin** regenerar:
`generate.py --check` debe fallar. Regenera, vuelve a ejecutar y mira qué pruebas de `rules.test.yaml` fallan
ahora y por qué (el umbral de la página pasa de 14,4 % a 7,2 %). Deshaz con `git checkout -- platform/`.

---

## 16. Preguntas de autoevaluación

Intenta responder sin mirar; luego abre la respuesta.

<details><summary>1. ¿Por qué el agente se copia desde un initContainer en lugar de incluirlo en la imagen?</summary>

Para que la plataforma pueda actualizar o desactivar el agente cambiando un valor del chart, sin que ningún equipo
reconstruya su imagen. La versión queda fijada en un solo sitio (`observability.agent.tag`).
</details>

<details><summary>2. ¿Cómo carga la JVM el agente si el ENTRYPOINT es solo <code>java -jar /app.jar</code>?</summary>

Por la variable `JAVA_TOOL_OPTIONS`, que la JVM lee sola al arrancar e incluye `-javaagent:...`.
</details>

<details><summary>3. ¿Qué permite que una sola traza cruce Event Hubs?</summary>

El SDK de Azure, instrumentado por el agente, guarda el contexto de traza en las propiedades del evento al
enviarlo; el `EventProcessorClient` del consumidor lo lee y crea el span `process orders` con el mismo
`trace_id`.
</details>

<details><summary>4. ¿Por qué el consumidor captura las excepciones y marca el span a mano?</summary>

Una excepción que escapa de `processEvent` hace que el SDK cierre la partición (en el emulador, la partición quedaba
bloqueada). Al capturarla, nadie marcaría el span como fallido, así que la aplicación lo hace con
`Span.current().setStatus(StatusCode.ERROR, ...)`: es lo que cuenta el SLO `events-availability`.
</details>

<details><summary>5. ¿Por qué un consumidor parado no dispara las alertas de SLO?</summary>

Porque no procesa eventos: no hay spans `CONSUMER`, ni buenos ni malos. Sin eventos no hay proporción de error.
Haría falta medir el lag del consumer group, que esta PoC no hace.
</details>

<details><summary>6. Con un objetivo del 99 %, ¿qué proporción de errores en la última hora (y en 5 minutos) dispara la página rápida?</summary>

14,4 × 1 % = 14,4 %, en ambas ventanas, y además al menos 100 eventos en la última hora.
</details>

<details><summary>7. ¿Para qué sirve <code>or (total * 0)</code> en las reglas de disponibilidad?</summary>

Si un servicio nunca ha devuelto un 5xx, la serie de errores no existe y la división daría «sin datos». Con el
`or`, se usa una serie con valor 0 y la proporción es 0.
</details>

<details><summary>8. ¿Por qué el SLO de latencia de eventos usa 512 ms y no 500 ms?</summary>

Porque los buckets del histograma de span metrics de Tempo son potencias de dos; 0,512 s es un límite de bucket y
0,5 s no. El umbral tiene que coincidir con un bucket para que la proporción sea exacta.
</details>

<details><summary>9. ¿Por qué el consumer group se llama <code>shipping</code>, en minúsculas, y no <code>$Default</code>?</summary>

Cada consumidor necesita su propio grupo para leer todos los eventos sin interferir con otros. Además,
`EventProcessorClient` pasa el nombre a minúsculas y el emulador (a diferencia de Azure) distingue mayúsculas: un
procesador en `$Default` no recibía nada.
</details>

<details><summary>10. ¿Por qué el nombre de la ServiceAccount importa tanto en AKS?</summary>

Porque la credencial federada de cada identidad acepta un único *subject*:
`system:serviceaccount:<namespace>:<release>-java-service`. Si el chart creara otro nombre, Entra ID rechazaría
el token y el pod no podría autenticarse.
</details>

<details><summary>11. ¿Por qué los usuarios de SQL se crean <code>WITH SID</code> y no <code>FROM EXTERNAL PROVIDER</code>?</summary>

`FROM EXTERNAL PROVIDER` obliga al servidor SQL a consultar Microsoft Graph, con permisos para ello. El SID se
puede calcular a partir del client ID de la identidad, así que no hace falta ningún permiso de Graph.
</details>

<details><summary>12. En local, ¿qué controles de identidad se aplican de verdad y cuáles no?</summary>

Se aplica el reparto de Secrets (cada servicio recibe solo los suyos) y la contraseña de SQL. No se aplican los
roles RBAC (solo se registran), ni las claves SAS (el emulador no las comprueba), ni el intercambio de tokens.
</details>

<details><summary>13. ¿Qué haría la CI si alguien edita a mano <code>rules.yaml</code>?</summary>

`generate.py --check` fallaría porque el fichero ya no coincide con lo que genera el script.
</details>

<details><summary>14. ¿Por qué <code>job</code> vale <code>orders/orders-service</code>?</summary>

Prometheus construye `job` como `<service.namespace>/<service.name>` al recibir OTLP, y el chart pone
`service.namespace` = equipo (`orders`) y `service.name` = release.
</details>

<details><summary>15. Terraform falla con <code>x509: certificate signed by unknown authority</code>. ¿Por qué y qué haces?</summary>

Floci-AZ usa una CA propia y Terraform no confía en ella. `./infra/floci/trust-ca.sh` y
`export SSL_CERT_FILE=$PWD/.floci/ca-bundle.pem` en esa terminal (o `--system` para instalarla).
</details>

<details><summary>16. ¿Por qué <code>terraform test</code> usa <code>override_during = plan</code>?</summary>

Con mocks, un `apply` ejecuta los *provisioners* (`sqlcmd`, `curl`) de verdad. En `plan` no se ejecutan, pero
los valores simulados deben conocerse ya en el plan para que las aserciones puedan leerlos.
</details>

---

## 17. Problemas encontrados y soluciones

| Síntoma | Causa | Solución | Lección |
|---|---|---|---|
| El consumidor no recibía nada en `$Default` | el emulador distingue mayúsculas y el SDK pasa el grupo a minúsculas | consumer group propio en minúsculas (`shipping`) | un emulador no es Azure: probar el camino completo |
| Particiones atascadas tras un fallo en el consumidor | una excepción que escapa de `processEvent` cierra la partición; en el emulador, bucle de `LOST_PARTITION_OWNERSHIP` | capturar la excepción, marcar el span en error y checkpoint en `finally` | el contrato con los equipos nace de los fallos |
| El consumidor autoconfigurado no consumía | con `account-name`, Spring Cloud Azure usa `<cuenta>.blob.core.windows.net` | endpoint del emulador en el Secret (`endpoint`) | |
| `azurerm` llamaba a `*.core.windows.net` | lectura del plano de datos del almacenamiento | `data_plane_available = !local.is_emulator` | |
| El primer simulacro HTTP no paginaba | `rate()` ignora el primer incremento de una serie OTLP nueva | `created-timestamp-zero-ingestion` en Prometheus | |
| Tests de SLO que no detectaban mutaciones | un escenario activaba varias parejas de ventanas | un escenario aislado por pareja | probar las pruebas con mutaciones |
| Secrets creados vacíos | `terraform output` sin estado termina con éxito y no imprime nada | leer las salidas antes y rechazar valores vacíos | |
| SID de SQL con prefijo `0X` | `upper()` aplicado también al prefijo | `0x` + hexadecimal en mayúsculas | |
| `terraform test` ejecutaba `sqlcmd` | con mocks, `apply` ejecuta los *provisioners* | pruebas en `plan` con `override_during = plan` e IDs simulados con formato ARM | |
| Un test del esquema fallaba con `--set` y el número 5 | Helm lo convierte en entero | `--set-string` | |
| `pattern must be a valid regex` | las expresiones de Helm (Go RE2) no admiten *lookahead* | `pattern` + `not` | probar el esquema con `helm lint` |
| Charts `grafana/grafana` y `grafana/tempo` obsoletos | movidos a `grafana-community` | nuevo repositorio; componentes del colector renombrados (`otlp_grpc`, `otlp_http`, `k8s_attributes`) | |
| El smoke test fallaba tras `make up` repetido | `minikube start` reiniciaba todos los pods | no arrancar si `minikube status` es correcto; esperar pods Ready | |
| Grafana 13 no cargaba plugins en las pruebas de navegador | Playwright 1.49 demasiado antiguo (falsa alarma) | Playwright 1.65.3 | comprobar el navegador antes de culpar al dashboard |
| El runbook decía que una página se apaga en 5 min | con la pareja 6 h/30 min puede tardar 30 min | texto corregido | |
| Test intermitente en `test-chart.sh` | carrera entre `pipefail` y `grep -q` (SC2337) | entrada sin tubería (`<<<`) | |

Al arrancar, el colector puede registrar `connection refused` mientras Tempo todavía inicia. Después se
estabiliza solo.

---

## 18. Limitaciones

**Frente a Azure real**

- `target=azure` nunca se ha ejecutado. El intercambio de tokens de Workload Identity, los roles reales y los
  usuarios de SQL (`CREATE USER ... WITH SID`) están sin probar: cabe esperar alguna corrección en la primera
  ejecución.
- No se ha probado la mutación del pod por el webhook de Workload Identity en local: instalar el webhook (admisión
  a nivel de clúster) en minikube requiere una autorización explícita.
- No se crea el clúster AKS: se espera uno existente con `--enable-oidc-issuer --enable-workload-identity`.
- `AllowAzureServices` (0.0.0.0) abre el firewall de SQL a todo Azure; en producción, endpoint privado.
- No hay backend remoto para el estado de Terraform.
- Una sola base de datos y un solo event hub para todos los servicios.

**Del entorno local**

- Floci-AZ: Event Hubs no se expone por ARM; los consumer groups distinguen mayúsculas; Blob se sirve por ruta en
  el puerto 4577; los roles se guardan pero no se aplican; no hay intercambio de tokens federados.
- La aplicación entra en SQL como `sqladmin` (`db_owner`), con `trustServerCertificate=true`.
- Los puertos 4577, 1433 y 5672 escuchan en todas las interfaces: no usar en redes no confiables.
- Floci-AZ guarda sus recursos en memoria y la base de SQL no sobrevive a un reinicio de su contenedor.
- Grafana `admin/admin`, una réplica de todo, muestreo al 100 %, retención corta, Alertmanager sin persistencia.

**De la observabilidad**

- No se mide el lag del consumer group: un consumidor parado no dispara ninguna alerta (§12.7).
- Las métricas de consumidores salen de las trazas: con muestreo inferior al 100 % quedan por debajo de la realidad.
- Un servicio sin tráfico no genera SLI.
- No hay alertas de saturación (CPU, memoria, conexiones).
- Los receptores de Alertmanager están vacíos.
- SLOs calibrados con tráfico de laboratorio: los objetivos son razonables, pero hay que ajustarlos con datos reales.

**De la plataforma**

- El esquema no rechaza claves desconocidas: una errata en un valor se ignora en silencio.
- Sin autoescalado, `PodDisruptionBudget` ni `NetworkPolicy`.
- `make app` reutiliza la etiqueta de la imagen: tras cambiar el código hay que subir `image.tag`.
- Sin scaffolding para crear un servicio nuevo ni CI de imágenes.

---

## 19. Cómo evolucionar la plataforma

### 19.1 Añadir un servicio

1. Crear la aplicación respetando el [contrato](#104-contrato-con-los-equipos) y su `Dockerfile`, en
   `examples/<release>/`.
2. Añadirlo a `workloads` en Terraform (`namespace`, `sql`, `eventhubs`, `checkpoints`).
3. Si consume eventos: un consumer group propio en minúsculas, en `compose.yaml`
   (`FLOCI_AZ_SERVICES_EVENT_HUB_CONSUMER_GROUPS`) y en Terraform (hoy hay una sola variable `consumer_group`:
   un segundo consumidor exige ampliarla).
4. Crear `charts/java-service/examples/<release>-local.yaml`.
5. Añadir `<release>:<namespace>:<componentes>` a `SERVICES` en el `Makefile`.
6. `make azure app smoke`.

El dashboard y los SLOs aparecen solos.

### 19.2 Actualizar el agente o un componente

El agente instrumenta el código en ejecución: tratar un cambio de versión como un cambio en producción. Cambiar
una versión, `make test`, `make down && make up` y los dos simulacros.

### 19.3 Pasar a Azure real

Requisitos: un clúster AKS con `--enable-oidc-issuer --enable-workload-identity`, `az login`, `jq` y `sqlcmd`
(go-sqlcmd). Usar un estado separado:

```bash
export ARM_SUBSCRIPTION_ID=<suscripción>
ISSUER=$(az aks show -g <rg> -n <clúster> --query oidcIssuerProfile.issuerUrl -o tsv)
terraform -chdir=infra/terraform workspace new azure
terraform -chdir=infra/terraform apply -var target=azure -var oidc_issuer_url="$ISSUER" \
  -var sql_deployer_ip="$(curl -s https://ifconfig.me)"

terraform -chdir=infra/terraform output -json helm_values | jq '."orders-service"' > orders-azure.json
helm upgrade --install orders-service charts/java-service -n orders --create-namespace \
  -f charts/java-service/examples/orders-service-local.yaml -f orders-azure.json \
  --set environment=azure --set image.repository=<registro>/orders-service
```

- El segundo `-f` sobrescribe el bloque `azure` del primero (client ID, URL, namespace, cuenta).
- El chart crea la ServiceAccount `<release>-java-service` con el client ID y la etiqueta del pod; el webhook de
  AKS hace el resto.
- Volver a local con `terraform -chdir=infra/terraform workspace select default`.

### 19.4 Trabajo pendiente, por prioridad

1. Primera ejecución en una suscripción de Azure con AKS: Workload Identity, usuarios de SQL y proveedor real.
2. Medir el lag de los consumer groups y alertar sobre consumidores parados.
3. Conectar los receptores de Alertmanager.
4. Rechazar claves desconocidas en el esquema (`additionalProperties: false`).
5. Ajustar los objetivos de los SLOs con tráfico real.
6. Endpoint privado para SQL y estado remoto de Terraform.
7. Autoescalado, `PodDisruptionBudget`, `NetworkPolicy`, alertas de saturación.
8. Scaffolding de servicios y CI de imágenes.

---

## 20. Resolución de problemas

### 20.1 Método

Cuando algo falla, sigue la cadena de dependencias de abajo arriba:

```mermaid
flowchart LR
  a["Docker / Floci-AZ"] --> b["CA + Terraform (estado)"] --> c["Secrets"] --> d["Pod arranca"] --> e["App responde"] --> f["Telemetría llega"] --> g["Reglas / alertas"]
```

Comandos que responden casi siempre:

```bash
kubectl -n <ns> get pods                                  # ¿estado?
kubectl -n <ns> describe pod <pod>                        # eventos: Secrets, imagen, sondas
kubectl -n <ns> logs deploy/<release>-java-service -c app # la aplicación
kubectl -n <ns> logs deploy/<release>-java-service -c otel-agent   # la copia del agente (vacío si fue bien)
kubectl -n observability logs deploy/otel-collector       # ¿llega la telemetría?
docker ps                                                 # ¿siguen vivos Floci-AZ, SQL Server y Artemis?
docker logs floci-az                                      # el emulador
```

### 20.2 Síntomas conocidos

| Síntoma | Qué hacer |
|---|---|
| `missing: ...` al ejecutar `make up` | instalar la herramienta (§5.0) |
| `port is already allocated` (4577, 1433, 5672) | otro proceso o un contenedor `floci-az-*` antiguo: `make down` o `ss -ltnp` |
| `x509: certificate signed by unknown authority` en Terraform | `./infra/floci/trust-ca.sh` y `export SSL_CERT_FILE=$PWD/.floci/ca-bundle.pem` |
| Terraform falla con recursos «no encontrados» | Floci-AZ se reinició: `make down && make up` |
| `terraform output ... is empty` | no hay estado: `make azure` |
| `Login failed for user 'sqladmin'` | el contenedor de SQL se recreó: `terraform -chdir=infra/terraform apply -replace='terraform_data.floci_sql_bootstrap[0]'` (con `SSL_CERT_FILE`) |
| `make test` falla en `terraform test` en un clon limpio | falta `terraform -chdir=infra/terraform init -backend=false` (o un `make azure` previo) |
| Pod en `CreateContainerConfigError` | faltan los Secrets: `make app` |
| `ImagePullBackOff` | la imagen no está en minikube: `make app` |
| Pod en `Pending` | falta CPU o memoria: `kubectl describe pod`; revisa `CPUS` y `MEMORY` |
| Reinicios por la sonda *startup* | la app no arranca en 150 s: mira sus logs (conexión a SQL o Event Hubs) |
| `OOMKilled` | subir `resources.limits.memory` |
| `shipping-service` no registra `order shipped` | el consumer group debe estar en minúsculas y en `FLOCI_AZ_SERVICES_EVENT_HUB_CONSUMER_GROUPS` |
| `LOST_PARTITION_OWNERSHIP` repetido en el consumidor | una excepción escapó del listener: revisa el contrato (§10.4) y reinicia el pod |
| No hay trazas en Tempo | `-c app` debe mostrar `Picked up JAVA_TOOL_OPTIONS`; mira los logs del colector |
| `make slo-drill` dice `SKIP` | la página anterior sigue activa: espera hasta 30 minutos |
| `DEPRECATED: The legacy builder` | aviso al construir imágenes; no es un error |
| El colector registra `connection refused` al instalar | Tempo aún arranca; se estabiliza solo |

---

## 21. Versiones e historia

### 21.1 Versiones

| Componente | Versión |
|---|---|
| Fedora (kernel) | 44 (7.3.6) |
| Docker | 29.10.1 |
| minikube / kubectl | 1.32.0 / 1.28.4 |
| Terraform / proveedor azurerm / random | 1.17.3 / 4.81.0 (`~> 4.0`) / `~> 3.6` |
| Helm | 3.17.3 |
| Floci-AZ | 0.18.0 |
| SQL Server / Artemis (contenedores creados por Floci-AZ) | 2025 / 2.57.0 |
| Java / Spring Boot / Spring Cloud Azure | 21 / 3.4.1 / 5.19.0 |
| Agente OpenTelemetry | 2.11.0 |
| Prometheus / Loki / Tempo / Grafana / Collector | 3.16.0 / 3.6.20 / 3.1.1 / 13.3.2 / 0.166.0 |
| Imágenes de prueba | `curlimages/curl:8.11.1`, `ghcr.io/yannh/kubeconform:v0.6.7`, `prom/prometheus:v3.16.0` (promtool), Playwright 1.65.3 |

### 21.2 Historia del trabajo

| # | Commit | Fase | Contenido |
|---|---|---|---|
| 0 | `c2c805d` … `5d4ea55` | Base | chart, Terraform contra Floci-AZ, app de ejemplo, CI, README, licencia |
| 1 | `e97ba96` | Correcciones | guardrail de `env` reforzado, charts de observabilidad fijados, `trust-ca.sh` portable |
| 2 | `5a0c61e` | `make up` / `make down` | toda la PoC con un comando, pasos idempotentes |
| 3 | `bfe2bda` | Consumidor de Event Hubs | `shipping-service`, checkpoints en Blob, traza única de punta a punta |
| 4 | `6f2e47b` | Dashboard RED | Rate, Errors, Duration para HTTP y consumidor, con exemplars hacia Tempo |
| 5 | `4622761` | SLOs y alertas | 4 SLOs, alertas multi-burn-rate, Alertmanager, runbook, simulacros |
| 6 | `42dcfd5` | Workload Identity | identidad por servicio, sin claves en Azure, apps sin cadenas de conexión en el código |

Regla aplicada en todas las fases: **ningún cambio se propone para commit sin haberlo probado de verdad** (de
punta a punta cuando afecta al tiempo de ejecución).
