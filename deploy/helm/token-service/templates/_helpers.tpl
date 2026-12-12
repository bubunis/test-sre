{{/* Name of each component: <release>-api, <release>-grpc, ... */}}
{{- define "ts.name" -}}
{{- printf "%s-%s" .root.Release.Name .component | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "ts.labels" -}}
app.kubernetes.io/name: {{ .component }}
app.kubernetes.io/instance: {{ .root.Release.Name }}
app.kubernetes.io/part-of: token-service
app.kubernetes.io/managed-by: {{ .root.Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .root.Chart.Name .root.Chart.Version }}
{{- end -}}

{{- define "ts.selector" -}}
app.kubernetes.io/name: {{ .component }}
app.kubernetes.io/instance: {{ .root.Release.Name }}
{{- end -}}

{{/* Image reference: repository@digest when a digest is set (what GitOps
     deploys), else repository:tag (images built and loaded locally) */}}
{{- define "ts.image" -}}
{{- if .digest -}}
{{- if not (regexMatch "^sha256:[a-f0-9]{64}$" .digest) -}}
{{- fail (printf "image digest %q is not sha256:<64 hex characters>" .digest) -}}
{{- end -}}
{{- printf "%s@%s" .repository .digest -}}
{{- else -}}
{{- printf "%s:%s" .repository .tag -}}
{{- end -}}
{{- end -}}

{{/* Pod-level security: non-root, fixed uid, default seccomp */}}
{{- define "ts.podSecurity" -}}
runAsNonRoot: true
runAsUser: {{ .uid }}
runAsGroup: {{ .gid | default .uid }}
fsGroup: {{ .gid | default .uid }}
seccompProfile:
  type: {{ .root.Values.podSecurity.seccompProfile }}
{{- end -}}

{{/* Container-level security: read-only root, no privilege escalation, no capabilities */}}
{{- define "ts.containerSecurity" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
privileged: false
capabilities:
  drop: ["ALL"]
{{- end -}}

{{/* Spread replicas: hard across zones, best effort across nodes.
     nodeTaintsPolicy Honor: a cordoned/drained node's zone is ignored, so
     replacements can still start in the remaining zone during maintenance. */}}
{{- define "ts.spread" -}}
{{- if .root.Values.topologySpread.enabled }}
topologySpreadConstraints:
  - maxSkew: 1
    topologyKey: topology.kubernetes.io/zone
    whenUnsatisfiable: {{ .root.Values.topologySpread.whenUnsatisfiable }}
    nodeTaintsPolicy: Honor
    matchLabelKeys: ["pod-template-hash"]   # count only pods of the same rollout
    labelSelector:
      matchLabels:
        {{- include "ts.selector" . | nindent 8 }}
  - maxSkew: 1
    topologyKey: kubernetes.io/hostname
    whenUnsatisfiable: ScheduleAnyway
    nodeTaintsPolicy: Honor
    labelSelector:
      matchLabels:
        {{- include "ts.selector" . | nindent 8 }}
{{- end }}
{{- end -}}

{{/* NetworkPolicy building blocks (templates/networkpolicy.yaml) */}}
{{- define "ts.np.pod" -}}
podSelector:
  matchLabels:
    app.kubernetes.io/name: {{ .component }}
    app.kubernetes.io/instance: {{ .root.Release.Name }}
{{- end -}}
{{- define "ts.np.dns" -}}
- to:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: kube-system
      podSelector:
        matchLabels:
          k8s-app: kube-dns
  ports:
    - { port: 53, protocol: UDP }
    - { port: 53, protocol: TCP }
{{- end -}}
{{- define "ts.np.collector" -}}
- to:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: {{ .Values.networkPolicy.observabilityNamespace }}
      podSelector:
        matchLabels:
          app.kubernetes.io/name: opentelemetry-collector
  ports:
    - { port: 4317, protocol: TCP }
{{- end -}}
{{- define "ts.np.extraCIDRs" -}}
{{- range .Values.networkPolicy.extraIngressCIDRs }}
- from:
    - ipBlock: { cidr: {{ . }} }
{{- end }}
{{- end -}}
