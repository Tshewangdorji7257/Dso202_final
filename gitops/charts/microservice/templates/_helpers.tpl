{{- define "microservice.selector" -}}
app.kubernetes.io/name: {{ .Values.name }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}
{{- define "microservice.databaseSecret" -}}
{{- default (printf "%s-db" .Values.name) .Values.databaseSecret -}}
{{- end -}}
