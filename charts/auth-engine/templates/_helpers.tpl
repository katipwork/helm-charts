{{- define "auth-engine.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "auth-engine.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{/*
The name of the Service of the public listener. The full name is cut before the
suffix is added, which a long name would otherwise lose.
*/}}
{{- define "auth-engine.publicServiceName" -}}
{{- printf "%s-public" (include "auth-engine.fullname" . | trunc 56 | trimSuffix "-") }}
{{- end }}

{{- define "auth-engine.selectorLabels" -}}
app.kubernetes.io/name: {{ include "auth-engine.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "auth-engine.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{ include "auth-engine.selectorLabels" . }}
app.kubernetes.io/version: {{ include "auth-engine.tag" . | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "auth-engine.tag" -}}
{{- default .Chart.AppVersion .Values.image.tag }}
{{- end }}

{{- define "auth-engine.image" -}}
{{- printf "%s:%s" .Values.image.repository (include "auth-engine.tag" .) }}
{{- end }}

{{- define "auth-engine.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "auth-engine.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{- define "auth-engine.secretName" -}}
{{- default (include "auth-engine.fullname" .) .Values.secret.existingSecret }}
{{- end }}

{{/*
The values that depend on the cluster have no default: a chart that guessed
them would run, and be wrong in a way nobody sees until it matters.
*/}}
{{- define "auth-engine.validate" -}}
{{- if kindIs "invalid" .Values.config.publicURL }}
{{- fail "config.publicURL is required: the address the service is reached at, such as https://auth.example.com (set it to \"\" to run with no OAuth2 issuer and no Sign-in Providers, but for Tenants with a public_url of their own)" }}
{{- end }}
{{- if kindIs "invalid" .Values.config.trustedProxies }}
{{- fail "config.trustedProxies is required: the networks of the proxies in front of the service, such as [\"10.42.0.0/16\"] (set it to [] when nothing proxies the service)" }}
{{- end }}
{{- if not (kindIs "slice" .Values.config.trustedProxies) }}
{{- fail "config.trustedProxies must be a list of networks or addresses" }}
{{- end }}
{{- if and (not .Values.tenants.existingConfigMap) (not (kindIs "invalid" .Values.tenants.file)) (not (kindIs "map" .Values.tenants.file)) }}
{{- fail "tenants.file must be a map: the file that `auth-engine apply` reads, such as {tenants: [...]}" }}
{{- end }}
{{- if not .Values.secret.existingSecret }}
{{- $v := .Values.secret.values }}
{{- if or (not $v.databaseURL) (not $v.masterKeys) (not $v.instanceCredential) }}
{{- fail "name an existing Secret in secret.existingSecret, or give secret.values.databaseURL, masterKeys and instanceCredential" }}
{{- end }}
{{- end }}
{{- if .Values.publicListener.enabled }}
{{- $port := int .Values.publicListener.port }}
{{- if eq $port 8080 }}
{{- fail "publicListener.port is 8080, the port of the API: choose another" }}
{{- end }}
{{- if and .Values.metrics.enabled (eq $port (int .Values.metrics.port)) }}
{{- fail (printf "publicListener.port and metrics.port are both %d: choose another for one of them" $port) }}
{{- end }}
{{/* With metrics off, auth-engine still serves them at 127.0.0.1:9090, whatever metrics.port says. */}}
{{- if and (not .Values.metrics.enabled) (eq $port 9090) }}
{{- fail "publicListener.port is 9090, where auth-engine still serves its metrics, on 127.0.0.1, while metrics.enabled is false: choose another" }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Not empty when apply has a file to run with: a ConfigMap made outside the
chart, or a tenants.file that says anything, `tenants: []` included.
*/}}
{{- define "auth-engine.declaresTenants" -}}
{{- if or .Values.tenants.existingConfigMap .Values.tenants.file }}true{{ end }}
{{- end }}

{{/*
The text of tenants.file as the ConfigMap holds it, but for the newline that
ends it there. toYaml drops the file's last newline: the comment ends the last
value, so that a text that ends in empty lines keeps all of them.
*/}}
{{- define "auth-engine.tenantsFile" -}}
{{ toYaml .Values.tenants.file }}
# The end of tenants.file.
{{- end }}

{{/*
The labels of the pod of a Job, given the Job's name and component. The name is
one of its own, so that the selectors of the Service and of the
PodDisruptionBudget do not take the pod for one of the service's. It is cut
before the suffix is added, which a long name would otherwise lose.
*/}}
{{- define "auth-engine.jobPodLabels" -}}
app.kubernetes.io/name: {{ printf "%s-%s" (include "auth-engine.name" .root | trunc 55 | trimSuffix "-") .job }}
app.kubernetes.io/instance: {{ .root.Release.Name }}
app.kubernetes.io/component: {{ .component }}
{{- end }}

{{/*
The annotations of the hooks of apply, given its wave and weight.
*/}}
{{- define "auth-engine.applyHook" -}}
argocd.argoproj.io/hook: PreSync
argocd.argoproj.io/hook-delete-policy: BeforeHookCreation
argocd.argoproj.io/sync-wave: {{ . | quote }}
helm.sh/hook: pre-install,pre-upgrade
helm.sh/hook-weight: {{ . | quote }}
helm.sh/hook-delete-policy: before-hook-creation
{{- end }}

{{- define "auth-engine.secretEnv" -}}
- name: {{ .name }}
  valueFrom:
    secretKeyRef:
      name: {{ include "auth-engine.secretName" .root }}
      key: {{ .key }}
      {{- if .optional }}
      optional: true
      {{- end }}
{{- end }}

{{- define "auth-engine.plainEnv" -}}
{{- if ne (toString .value) "" }}
- name: {{ .name }}
  value: {{ toString .value | quote }}
{{- end }}
{{- end }}

{{/* The environment of the serving container. */}}
{{- define "auth-engine.env" -}}
{{- $keys := .Values.secret.keys }}
{{- include "auth-engine.secretEnv" (dict "root" . "name" "AUTH_ENGINE_DATABASE_URL" "key" $keys.databaseURL) }}
{{ include "auth-engine.secretEnv" (dict "root" . "name" "AUTH_ENGINE_MASTER_KEYS" "key" $keys.masterKeys) }}
{{ include "auth-engine.secretEnv" (dict "root" . "name" "AUTH_ENGINE_INSTANCE_CREDENTIAL" "key" $keys.instanceCredential) }}
{{ include "auth-engine.secretEnv" (dict "root" . "name" "AUTH_ENGINE_SYSTEM_SMTP_PASSWORD" "key" $keys.systemSMTPPassword "optional" true) }}
- name: AUTH_ENGINE_PUBLIC_URL
  value: {{ .Values.config.publicURL | quote }}
- name: AUTH_ENGINE_TRUSTED_PROXIES
  value: {{ join "," .Values.config.trustedProxies | quote }}
{{- if .Values.publicListener.enabled }}
- name: AUTH_ENGINE_PUBLIC_LISTEN_ADDR
  value: {{ printf ":%d" (int .Values.publicListener.port) | quote }}
{{- end }}
{{- if .Values.metrics.enabled }}
- name: AUTH_ENGINE_OPS_LISTEN_ADDR
  value: {{ printf ":%d" (int .Values.metrics.port) | quote }}
{{- end }}
{{- $c := .Values.config }}
{{- include "auth-engine.plainEnv" (dict "name" "AUTH_ENGINE_LOG_LEVEL" "value" $c.logLevel) }}
{{- include "auth-engine.plainEnv" (dict "name" "AUTH_ENGINE_PWNED_PASSWORDS_URL" "value" $c.pwnedPasswordsURL) }}
{{- include "auth-engine.plainEnv" (dict "name" "AUTH_ENGINE_DELIVERY_INTERVAL" "value" $c.deliveryInterval) }}
{{- include "auth-engine.plainEnv" (dict "name" "AUTH_ENGINE_CLEANUP_INTERVAL" "value" $c.cleanupInterval) }}
{{- include "auth-engine.plainEnv" (dict "name" "AUTH_ENGINE_CLEANUP_BATCH_SIZE" "value" $c.cleanupBatchSize) }}
{{- include "auth-engine.plainEnv" (dict "name" "AUTH_ENGINE_SCHEDULER_INTERVAL" "value" $c.schedulerInterval) }}
{{- include "auth-engine.plainEnv" (dict "name" "AUTH_ENGINE_SYSTEM_SMTP_HOST" "value" $c.systemSMTP.host) }}
{{- include "auth-engine.plainEnv" (dict "name" "AUTH_ENGINE_SYSTEM_SMTP_PORT" "value" $c.systemSMTP.port) }}
{{- include "auth-engine.plainEnv" (dict "name" "AUTH_ENGINE_SYSTEM_SMTP_USERNAME" "value" $c.systemSMTP.username) }}
{{- include "auth-engine.plainEnv" (dict "name" "AUTH_ENGINE_SYSTEM_SMTP_FROM_ADDRESS" "value" $c.systemSMTP.fromAddress) }}
{{- include "auth-engine.plainEnv" (dict "name" "AUTH_ENGINE_SYSTEM_SMTP_TLS_MODE" "value" $c.systemSMTP.tlsMode) }}
{{- if dig "limits" "memory" "" .Values.resources }}
- name: GOMEMLIMIT
  valueFrom:
    resourceFieldRef:
      resource: limits.memory
{{- end }}
{{- with .Values.extraEnv }}
{{ toYaml . }}
{{- end }}
{{- end }}
