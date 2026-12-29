{{/* The labels that find this release's Pods. They must never change after the first installation. */}}
{{- define "booking.selector" -}}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/* All labels: the selector plus facts that may change with a release. */}}
{{- define "booking.labels" -}}
{{ include "booking.selector" . }}
app.kubernetes.io/version: {{ .Values.image.tag | default .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}
