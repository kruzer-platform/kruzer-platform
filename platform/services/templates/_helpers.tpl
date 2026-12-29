{{/*
The generator of both ApplicationSets: the same repos must enter and leave them together.
- One filter entry with everything (Argo CD reads separate entries as "or"): the topic, this
  environment's overlay, and a name that is a valid namespace name (no dots, so no repo can be
  called project.<another>).
- The selector drops the names of the platform's own Applications (values.yaml).
*/}}
{{- define "services.generators" -}}
- scmProvider:
    github:
      organization: {{ required "owner is required" .Values.owner }}
      appSecretName: {{ .Values.appSecretName }}
      allBranches: false
    filters:
      - labelMatch: ^{{ .Values.topic }}$
        repositoryMatch: ^[a-z]([-a-z0-9]{0,61}[a-z0-9])?$
        pathsExist:
          - deploy/overlays/{{ required "env is required" .Values.env }}
    requeueAfterSeconds: {{ .Values.requeueAfterSeconds }}
  selector:
    matchExpressions:
      - key: repository
        operator: NotIn
        values: {{ required "platformApplications is required" .Values.platformApplications | toJson }}
{{- end -}}
