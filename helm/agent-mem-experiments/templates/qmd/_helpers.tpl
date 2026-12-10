{{/*
qmd helpers. Called with the root context ($).
*/}}

{{/* Fails the render on values qmd or the gateway would refuse. */}}
{{- define "agent-mem.qmd.validate" -}}
{{- $q := .Values.qmd -}}
{{- $_ := required "qmd.git.existingSecret is required (Secret with ssh and known_hosts)" $q.git.existingSecret -}}
{{- $_ := required "qmd.embedding.existingSecret is required (Secret with the embedding API key)" $q.embedding.existingSecret -}}
{{- $_ := required "qmd.kb.remote is required" $q.kb.remote -}}
{{- $_ := required "qmd.kb.branch is required" $q.kb.branch -}}
{{- if not (regexMatch "^[A-Za-z0-9][A-Za-z0-9_-]*$" $q.kb.collection) -}}
{{- fail "qmd.kb.collection must be letters, digits, - and _" -}}
{{- end -}}
{{- if not (regexMatch "^https?://[^?#@\\s]+$" $q.embedding.baseUrl) -}}
{{- fail "qmd.embedding.baseUrl must be an http(s) URL without credentials, query or fragment" -}}
{{- end -}}
{{- if and $q.httpRoute.enabled (not $q.auth.existingSecret) -}}
{{- fail "qmd.auth.existingSecret is required with qmd.httpRoute.enabled: the qmd server has no authentication of its own" -}}
{{- end -}}
{{- end -}}

{{/* The models block of index.yml: the remote embedding model. */}}
{{- define "agent-mem.qmd.models" -}}
{{- $e := .Values.qmd.embedding -}}
models:
  embed: {{ printf "%s#%s" (trimSuffix "/" $e.baseUrl) $e.model | quote }}
  embedOptions:
    apiKeyEnv: QMD_EMBED_KEY
    {{- if $e.dimensions }}
    dimensions: {{ $e.dimensions }}
    {{- end }}
    {{- with $e.revision }}
    revision: {{ . | quote }}
    {{- end }}
{{- end -}}

{{/* Environment of the init and sync containers. */}}
{{- define "agent-mem.qmd.syncEnv" -}}
{{- $q := .Values.qmd -}}
- name: QMD_EMBED_KEY
  valueFrom:
    secretKeyRef:
      name: {{ $q.embedding.existingSecret | quote }}
      key: {{ $q.embedding.secretKey | quote }}
- name: KB_REMOTE
  value: {{ $q.kb.remote | quote }}
- name: KB_BRANCH
  value: {{ $q.kb.branch | quote }}
- name: SYNC_INTERVAL
  value: {{ $q.syncIntervalSeconds | quote }}
{{- end -}}

{{/* Volume mounts of the init and sync containers. */}}
{{- define "agent-mem.qmd.syncMounts" -}}
- name: config
  mountPath: /etc/qmd
  readOnly: true
- name: git
  mountPath: /etc/qmd-git
  readOnly: true
- name: data
  mountPath: /data
- name: tmp
  mountPath: /tmp
{{- end -}}

{{/* Container securityContext: Pod Security Standards "restricted", read-only root. */}}
{{- define "agent-mem.qmd.containerSecurityContext" -}}
allowPrivilegeEscalation: false
capabilities:
  drop:
    - ALL
readOnlyRootFilesystem: true
runAsNonRoot: true
runAsUser: 1000
runAsGroup: 1000
{{- end -}}
