{{/* Keep selectors stable across image and configuration changes. */}}
{{- define "enterprise-demo.selectorLabels" -}}
app.kubernetes.io/name: {{ .Chart.Name | quote }}
app.kubernetes.io/instance: {{ .Release.Name | quote }}
{{- end -}}
