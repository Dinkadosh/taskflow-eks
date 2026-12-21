{{/*
Shared pieces for the backup CronJob and the restore Job.
*/}}

{{- define "database.backupLabels" -}}
app.kubernetes.io/name: database-backup
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/* How to reach Postgres + its password (from the same Secret the DB uses) */}}
{{- define "database.pgEnv" -}}
- name: PGHOST
  value: {{ .Release.Name }}-postgresql
- name: PGPORT
  value: "5432"
- name: PGUSER
  value: {{ .Values.postgresql.auth.username | quote }}
- name: PGDATABASE
  value: {{ .Values.postgresql.auth.database | quote }}
- name: PGPASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ required "postgresql.auth.existingSecret is required" .Values.postgresql.auth.existingSecret }}
      key: {{ .Values.postgresql.auth.secretKeys.userPasswordKey }}
{{- end }}

{{/* Where S3 is, and (locally only) the keys. On EKS there are no keys: IRSA. */}}
{{- define "database.s3Env" -}}
- name: S3_TARGET
  value: "s3://{{ required "backup.s3.bucket is required" .Values.backup.s3.bucket }}/{{ .Values.backup.s3.prefix }}"
- name: AWS_DEFAULT_REGION
  value: {{ .Values.backup.s3.region | quote }}
- name: HOME                      # aws-cli writes a small cache in $HOME
  value: /tmp
{{- with .Values.backup.s3.endpoint }}
- name: AWS_ENDPOINT_URL          # aws-cli uses this instead of the real AWS S3
  value: {{ . | quote }}
{{- end }}
{{- end }}

{{- define "database.s3EnvFrom" -}}
{{- with .Values.backup.s3.existingSecret }}
envFrom:
  - secretRef:
      name: {{ . }}
{{- end }}
{{- end }}

{{/* Backup/restore pods run on the db nodes, next to the data tier (same toleration + affinity as Postgres) */}}
{{- define "database.backupScheduling" -}}
serviceAccountName: {{ .Release.Name }}-backup
restartPolicy: Never
securityContext:
  runAsNonRoot: true
  runAsUser: 70                   # "postgres" user in the postgres:alpine image
  runAsGroup: 70
  fsGroup: 70
  seccompProfile:
    type: RuntimeDefault
{{- with .Values.postgresql.primary.tolerations }}
tolerations:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .Values.postgresql.primary.affinity }}
affinity:
  {{- toYaml . | nindent 2 }}
{{- end }}
volumes:
  - name: work                    # shared scratch folder between the two containers
    emptyDir: {}
{{- end }}

{{- define "database.containerSecurity" -}}
securityContext:
  allowPrivilegeEscalation: false
  capabilities:
    drop: ["ALL"]
{{- end }}
