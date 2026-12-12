#!/usr/bin/env bash
# Renders the four observability charts with our values, without a cluster.
# Catches a wrong value name or a chart schema error in seconds, before
# anything is installed. CI runs it first.
set -euo pipefail
cd "$(dirname "$0")/../.."
source deploy/observability/versions.env
V=deploy/observability/values
OUT="${OUT:-$(mktemp -d)}"

helm repo add prometheus-community "$KPS_REPO" --force-update >/dev/null
helm repo add grafana-community "$GRAFANA_COMMUNITY_REPO" --force-update >/dev/null
helm repo add open-telemetry "$OTEL_REPO" --force-update >/dev/null
helm repo update prometheus-community grafana-community open-telemetry >/dev/null

render() {  # release chart version values
  helm template "$1" "$2" --version "$3" -n observability -f "$4" > "$OUT/$1.yaml"
  echo "ok  $1 $3  ($(grep -c '^kind:' "$OUT/$1.yaml") objects)"
}
render loki           grafana-community/loki                     "$LOKI_VERSION"           "$V/loki.yaml"
render tempo          grafana-community/tempo                    "$TEMPO_VERSION"          "$V/tempo.yaml"
render otel-collector open-telemetry/opentelemetry-collector     "$OTEL_COLLECTOR_VERSION" "$V/otel-collector.yaml"
render kps            prometheus-community/kube-prometheus-stack "$KPS_VERSION"            "$V/kube-prometheus-stack.yaml"

# The Services the rest of the setup expects by name
for svc in loki tempo otel-collector; do
  grep -q "name: $svc$" "$OUT/$svc.yaml" || { echo "expected Service '$svc' not found in $svc chart"; exit 1; }
done
grep -q "name: grafana$" "$OUT/kps.yaml"        || { echo "expected Service 'grafana'"; exit 1; }
grep -q "name: kps-prometheus$" "$OUT/kps.yaml" || { echo "expected Service 'kps-prometheus'"; exit 1; }
# The GitOps apps pin the same chart versions (deploy/gitops/apps/values.yaml)
source deploy/platform/versions.env
apps=deploy/gitops/apps/values.yaml
for v in "$LOKI_VERSION" "$TEMPO_VERSION" "$OTEL_COLLECTOR_VERSION" "$KPS_VERSION" "$METRICS_SERVER_VERSION" "$KYVERNO_VERSION"; do
  grep -q "version: $v }" "$apps" || { echo "version $v is not in $apps; keep the two in step"; exit 1; }
done
# Kyverno (GitOps mode with registry images)
helm repo add kyverno "$KYVERNO_REPO" --force-update >/dev/null
helm repo update kyverno >/dev/null
render kyverno kyverno/kyverno "$KYVERNO_VERSION" deploy/platform/values/kyverno.yaml
# Both image sources; registry only once CI has written digests to images.yaml
render_apps() {  # name, then extra helm args
  local name=$1; shift
  helm template apps deploy/gitops/apps -f deploy/gitops/apps/images.yaml \
    --set repoURL=https://example.com/repo.git "$@" > "$OUT/$name.yaml"
  echo "ok  $name ($(grep -c '^kind: Application$' "$OUT/$name.yaml") applications)"
}
render_apps gitops-apps-local --set imageSource=local --set imageTag=test
if [[ -n "$(bash scripts/deployed-images.sh)" ]]; then
  render_apps gitops-apps-registry --set imageSource=registry
else
  echo "--  gitops apps, registry images: skipped, deploy/gitops/apps/images.yaml has no digests yet"
fi
echo "rendered to $OUT"
