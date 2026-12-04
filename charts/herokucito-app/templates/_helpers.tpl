{{/*
App name - uses .Values.name or release name
*/}}
{{- define "herokucito-app.name" -}}
{{- .Values.name | default .Release.Name | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Fully qualified app name - same as name for simplicity
*/}}
{{- define "herokucito-app.fullname" -}}
{{- include "herokucito-app.name" . }}
{{- end }}

{{/*
Chart name and version
*/}}
{{- define "herokucito-app.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels, present on every resource of the release
*/}}
{{- define "herokucito-app.labels" -}}
helm.sh/chart: {{ include "herokucito-app.chart" . }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- with .Values.vars.slug }}
herokucito.ludat.io/environment: {{ . }}
{{- end }}
{{- end }}

{{/*
Labels for resources of a user-declared service/dependency
Usage: {{ include "herokucito-app.serviceLabels" (dict "root" . "serviceName" "backend" "component" "service" "version" $service.image.tag) }}
*/}}
{{- define "herokucito-app.serviceLabels" -}}
{{ include "herokucito-app.labels" .root }}
app.kubernetes.io/name: {{ .serviceName }}
app.kubernetes.io/component: {{ .component }}
{{- with .version }}
app.kubernetes.io/version: {{ regexReplaceAll "^[^A-Za-z0-9]+|[^A-Za-z0-9]+$" (regexReplaceAll "[^A-Za-z0-9_.-]" (toString .) "-" | trunc 63) "" | quote }}
{{- end }}
{{- end }}

{{/*
Service selector labels (used by K8s Service to select Deployment pods)
Usage: {{ include "herokucito-app.serviceSelectorLabels" (dict "root" . "serviceName" "backend") }}
*/}}
{{- define "herokucito-app.serviceSelectorLabels" -}}
app.kubernetes.io/name: {{ .serviceName }}
app.kubernetes.io/instance: {{ .root.Release.Name }}
app.kubernetes.io/component: service
{{- end }}

{{/*
Service account name
*/}}
{{- define "herokucito-app.serviceAccountName" -}}
{{- include "herokucito-app.fullname" . }}
{{- end }}

{{/*
Get resource preset
Usage: {{ include "herokucito-app.resources" (dict "root" . "preset" "small") }}
*/}}
{{- define "herokucito-app.resources" -}}
{{- $preset := .preset | default "small" }}
{{- $platform := include "herokucito-app.platform" .root | fromYaml }}
{{- $presets := $platform.resourcePresets }}
{{- if hasKey $presets $preset }}
{{- toYaml (index $presets $preset) }}
{{- else }}
{{- toYaml (index $presets "small") }}
{{- end }}
{{- end }}

{{/*
Build image string from service config
Usage: {{ include "herokucito-app.image" (dict "service" $serviceConfig) }}
*/}}
{{- define "herokucito-app.image" -}}
{{- printf "%s:%s" (.service.image.repository | required (printf "Repository is missing on service %s" .serviceName)) (.service.image.tag | required (printf "Tag is missing on service %s" .serviceName)) }}
{{- end }}

{{/*
Generate env vars for a service including dependency connections
Usage: {{ include "herokucito-app.env" (dict "root" . "serviceName" "backend" "service" $serviceConfig) }}
*/}}
{{- define "herokucito-app.env" -}}
{{- $root := .root }}
{{- $service := .service }}
{{- $appName := include "herokucito-app.fullname" $root }}
{{- $otlp := (include "herokucito-app.platform" $root | fromYaml).otlp | default dict }}
env:
  - name: PORT
    value: {{ $service.port | default "8080" | quote }}
{{- if $otlp.enabled }}
  - name: OTEL_EXPORTER_OTLP_ENDPOINT
    value: {{ $otlp.endpoint | required "platform otlp.endpoint is required" | quote }}
  - name: OTEL_SERVICE_NAME
    value: {{ .serviceName | quote }}
  - name: OTEL_RESOURCE_ATTRIBUTES
    value: {{ printf "service.namespace=%s,service.version=%s,deployment.environment.name=%s" $root.Release.Namespace (toString $service.image.tag) ($root.Values.vars.slug | default "") | quote }}
{{- end }}
{{- range $key, $value := $service.env }}
  - name: {{ $key }}
{{- if kindIs "map" $value }}
    {{- include "herokucito-app.envFromDependency" (dict "root" $root "service" $service "envName" $key "value" $value) | nindent 4 }}
{{- else }}
    value: {{ $value | quote }}
{{- end }}
{{- end }}
{{- /* Add dependency env vars */ -}}
{{- range $depName := $service.dependencies }}
{{- $dep := index $root.Values.dependencies $depName }}
{{- if eq $dep.type "postgres" }}
  - name: DATABASE_URL
    valueFrom:
      secretKeyRef:
        name: {{ $appName }}-{{ $depName }}-app
        key: uri
  - name: PGHOST
    valueFrom:
      secretKeyRef:
        name: {{ $appName }}-{{ $depName }}-app
        key: host
  - name: PGPORT
    valueFrom:
      secretKeyRef:
        name: {{ $appName }}-{{ $depName }}-app
        key: port
  - name: PGDATABASE
    valueFrom:
      secretKeyRef:
        name: {{ $appName }}-{{ $depName }}-app
        key: dbname
  - name: PGUSER
    valueFrom:
      secretKeyRef:
        name: {{ $appName }}-{{ $depName }}-app
        key: user
  - name: PGPASSWORD
    valueFrom:
      secretKeyRef:
        name: {{ $appName }}-{{ $depName }}-app
        key: password
{{- end }}
{{- end }}
{{- if $service.secrets }}
envFrom:
{{- range $service.secrets }}
  - secretRef:
      name: {{ . | quote }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Resolve a user env var that references a dependency, e.g.
  env:
    MY_DB_URL:
      fromDependency: db.uri
Validates that the dependency exists, is listed in the service's
dependencies and that the key is supported for its type.
Usage: {{ include "herokucito-app.envFromDependency" (dict "root" $root "service" $service "envName" "MY_DB_URL" "value" (dict "fromDependency" "db.uri")) }}
*/}}
{{- define "herokucito-app.envFromDependency" -}}
{{- $envName := .envName }}
{{- $ref := .value.fromDependency | required (printf "env %s: only `fromDependency` is supported for non-string env values" $envName) }}
{{- $extra := omit .value "fromDependency" }}
{{- if $extra }}
{{- fail (printf "env %s: unknown fields %s, only `fromDependency` is supported" $envName (keys $extra | sortAlpha | join ", ")) }}
{{- end }}
{{- $parts := splitList "." (toString $ref) }}
{{- if ne (len $parts) 2 }}
{{- fail (printf "env %s: fromDependency must be `<dependency>.<key>`, got %q" $envName $ref) }}
{{- end }}
{{- $depName := index $parts 0 }}
{{- $depKey := index $parts 1 }}
{{- $dep := index (.root.Values.dependencies | default dict) $depName }}
{{- if not $dep }}
{{- fail (printf "env %s: dependency %q is not declared" $envName $depName) }}
{{- end }}
{{- if not (has $depName (.service.dependencies | default list)) }}
{{- fail (printf "env %s: dependency %q must be listed in the service's dependencies" $envName $depName) }}
{{- end }}
{{- if eq $dep.type "postgres" }}
{{- $allowed := list "uri" "jdbc-uri" "host" "port" "dbname" "user" "username" "password" }}
{{- if not (has $depKey $allowed) }}
{{- fail (printf "env %s: unknown key %q for postgres dependency %q, allowed: %s" $envName $depKey $depName (join ", " $allowed)) }}
{{- end }}
valueFrom:
  secretKeyRef:
    name: {{ include "herokucito-app.fullname" .root }}-{{ $depName }}-app
    key: {{ $depKey }}
{{- else }}
{{- fail (printf "env %s: dependency %q of type %q does not support fromDependency" $envName $depName $dep.type) }}
{{- end }}
{{- end }}

{{/*
Dependency name helper
Usage: {{ include "herokucito-app.dependencyName" (dict "root" . "depName" "db") }}
*/}}
{{- define "herokucito-app.dependencyName" -}}
{{- $appName := include "herokucito-app.fullname" .root }}
{{- printf "%s-%s" $appName .depName }}
{{- end }}

{{/*
Get platform config (protected by platformKey)
Usage: {{ $platform := include "herokucito-app.platform" . | fromYaml }}
*/}}
{{- define "herokucito-app.platform" -}}
{{- $key := .Values.platformKey | required "platformKey is required" }}
{{- $platform := index .Values.platform $key | required (printf "platform.%s is required" $key) }}
{{- toYaml $platform }}
{{- end }}

{{/*
Substitute variables in a string
Built-in variables (always available):
  $(name) - the app name (from .Values.name or release name)
  $(namespace) - the release namespace
Custom variables from .Values.vars:
  $(slug) - if vars.slug is set (injected by platform)
  $(branch) - if vars.branch is set (injected by platform on review apps)
  $(branch_slug) - if vars.branch_slug is set (injected by platform on review apps)
  $(foo) - if vars.foo is set, etc.
Usage: {{ include "herokucito-app.substituteVars" (dict "root" . "value" "myvalue") }}
*/}}
{{- define "herokucito-app.substituteVars" -}}
{{- $result := .value }}
{{- range $key, $val := .root.Values.vars }}
{{- $result = $result | replace (printf "$(%s)" $key) $val }}
{{- end }}
{{- $result }}
{{- end }}

{{/*
Gateway API RequestRedirect fields for a route, as YAML.
- redirect.host:   only swap the host (https), keep the original path and query
- redirect.target: send everything to that exact URL (original path is dropped)
Usage: include "herokucito-app.redirect" (dict "root" $ "redirect" $route.redirect "ctx" "services.x.routes") | fromYaml
*/}}
{{- define "herokucito-app.redirect" -}}
{{- $r := .redirect -}}
{{- $out := dict "statusCode" 302 -}}
{{- if and $r.host $r.target -}}
{{- fail (printf "%s: redirect takes either host or target, not both" .ctx) -}}
{{- else if $r.host -}}
{{- $_ := set $out "scheme" "https" -}}
{{- $_ := set $out "hostname" (include "herokucito-app.substituteVars" (dict "root" .root "value" $r.host)) -}}
{{- else if $r.target -}}
{{- $u := urlParse (include "herokucito-app.substituteVars" (dict "root" .root "value" $r.target)) -}}
{{- if not (and (has $u.scheme (list "http" "https")) $u.host) -}}
{{- fail (printf "%s: redirect.target must be an absolute http(s) URL, got %q" .ctx $r.target) -}}
{{- end -}}
{{- $hostPort := splitList ":" $u.host -}}
{{- $_ := set $out "scheme" $u.scheme -}}
{{- $_ := set $out "hostname" (first $hostPort) -}}
{{- if gt (len $hostPort) 1 -}}
{{- $_ := set $out "port" (last $hostPort | atoi) -}}
{{- end -}}
{{- $_ := set $out "path" (dict "type" "ReplaceFullPath" "replaceFullPath" ($u.path | default "/")) -}}
{{- else -}}
{{- fail (printf "%s: redirect needs either host or target" .ctx) -}}
{{- end -}}
{{- toYaml $out -}}
{{- end -}}
