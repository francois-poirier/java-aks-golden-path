{{- define "java-service.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "java-service.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else if contains (include "java-service.name" .) .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name (include "java-service.name" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{/* Nombre del servicio en OTel (service.name) y en Grafana. */}}
{{- define "java-service.serviceName" -}}
{{- default .Release.Name .Values.serviceName | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "java-service.selectorLabels" -}}
app.kubernetes.io/name: {{ include "java-service.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "java-service.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
{{ include "java-service.selectorLabels" . }}
app.kubernetes.io/version: {{ .Values.image.tag | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: golden-path-java
team: {{ .Values.owner.team }}
{{- end -}}

{{/*
JAVA_TOOL_OPTIONS: la JVM lo lee al arrancar, así que el agente se carga
aunque el ENTRYPOINT de la imagen del equipo sea "java -jar app.jar".
*/}}
{{- define "java-service.javaToolOptions" -}}
{{- $opts := list (printf "-XX:MaxRAMPercentage=%v" .Values.jvm.maxRamPercentage) -}}
{{- if .Values.observability.enabled -}}
{{- $opts = append $opts "-javaagent:/otel-agent/opentelemetry-javaagent.jar" -}}
{{- $opts = concat $opts (.Values.observability.extraAgentOptions | default list) -}}
{{- end -}}
{{- if .Values.jvm.extraOptions -}}
{{- $opts = append $opts .Values.jvm.extraOptions -}}
{{- end -}}
{{- join " " $opts -}}
{{- end -}}

{{- define "java-service.otelResourceAttributes" -}}
{{- $attrs := list
  "k8s.namespace.name=$(K8S_NAMESPACE_NAME)"
  "k8s.pod.name=$(K8S_POD_NAME)"
  "k8s.node.name=$(K8S_NODE_NAME)"
  (printf "k8s.deployment.name=%s" (include "java-service.fullname" .))
  (printf "service.namespace=%s" .Values.owner.team)
  (printf "service.version=%s" .Values.image.tag)
  (printf "deployment.environment.name=%s" .Values.environment)
-}}
{{- range $k, $v := .Values.observability.resourceAttributes -}}
{{- $attrs = append $attrs (printf "%s=%s" $k $v) -}}
{{- end -}}
{{- join "," $attrs -}}
{{- end -}}
