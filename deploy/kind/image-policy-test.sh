#!/usr/bin/env bash
# Tests the image policies (deploy/gitops/image-policy) on a small, separate
# kind cluster. Installs Kyverno and the policies, then asks the API server
# whether each of these would be admitted in token-service (a server-side dry
# run: the admission webhooks run, nothing is created):
#
#   admitted  the Helm chart with the signed digests from images.yaml
#   refused   our image by tag                     (no digest)
#   refused   a locally built image                (not from our registry, not signed)
#   refused   Postgres by tag                      (third-party image not pinned)
#   refused   a Deployment with a tag              (refused before any pod exists)
#   refused   our signed image, when the policy expects a different signer
#             (the check looks at who signed, not only that something did)
#
# Usage: ./deploy/kind/image-policy-test.sh     (KEEP=1 keeps the cluster afterwards)
set -euo pipefail
cd "$(dirname "$0")/../.."
source deploy/platform/versions.env
CLUSTER=image-policy
NS=token-service
k() { kubectl --context "kind-$CLUSTER" "$@"; }

# kind switches kubectl to the new cluster; switch back when done
previous=$(kubectl config current-context 2>/dev/null || true)
cleanup() {
  [[ "${KEEP:-0}" == 1 ]] || kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
  [[ -n "$previous" ]] && kubectl config use-context "$previous" >/dev/null 2>&1 || true
}
trap cleanup EXIT
kind get clusters 2>/dev/null | grep -qx "$CLUSTER" || kind create cluster --name "$CLUSTER" --wait 120s

echo "installing Kyverno ($KYVERNO_VERSION) and the policies"
helm repo add kyverno "$KYVERNO_REPO" --force-update >/dev/null
helm repo update kyverno >/dev/null
helm --kube-context "kind-$CLUSTER" upgrade --install kyverno kyverno/kyverno --version "$KYVERNO_VERSION" \
  -n kyverno --create-namespace -f deploy/platform/values/kyverno.yaml --wait --timeout 5m
k create namespace "$NS" --dry-run=client -o yaml | k apply -f - >/dev/null
k apply -f deploy/gitops/image-policy/ >/dev/null

loaded() {  # Kyverno has put the policy in its webhook
  [[ "$(k get "$1" -o jsonpath='{.status.conditionStatus.conditions[?(@.type=="WebhookConfigured")].status}')" == True ]]
}
wait_loaded() {
  for i in {1..40}; do loaded "$1" && return 0; sleep 3; done
  echo "Kyverno did not load $1:"; k get "$1" -o yaml; exit 1
}
wait_loaded imagevalidatingpolicy/token-service-signed-images
wait_loaded validatingpolicy/token-service-image-sources

pod() {  # pod IMAGE -> a Pod manifest
  printf 'apiVersion: v1\nkind: Pod\nmetadata: { name: policy-test }\nspec:\n  containers: [{ name: app, image: "%s" }]\n' "$1"
}
passed=0 failed=0
# The manifest is an argument, not piped in: the right side of a pipe runs in
# a subshell, so the counters below would never reach the final check
expect() {  # expect admitted|refused NAMESPACE DESCRIPTION MANIFEST
  local want=$1 ns=$2 what=$3 manifest=$4 out got
  if out=$(k -n "$ns" apply --dry-run=server -f - <<<"$manifest" 2>&1); then got=admitted; else got=refused; fi
  # a refusal must come from one of our policies, not from a typo in the manifest
  if [[ $got == "$want" ]] && { [[ $want == admitted ]] || grep -Eq 'token-service-(signed-images|image-sources)' <<<"$out"; }; then
    echo "  ok    $what: $got"; passed=$((passed + 1))
  else
    echo "  FAIL  $what: expected $want, got $got"; sed 's/^/        /' <<<"$out"; failed=$((failed + 1))
  fi
}

# The webhook can lag the policy status by a few seconds: wait until a
# tag-only image is refused before trusting any result
for i in {1..20}; do
  pod ghcr.io/bubunis/token-issuance-service/token-api:latest | k -n "$NS" apply --dry-run=server -f - >/dev/null 2>&1 || break
  sleep 3
done

echo "Image policy"
expect refused "$NS" "our image by tag"      "$(pod ghcr.io/bubunis/token-issuance-service/token-api:latest)"
expect refused "$NS" "locally built image"   "$(pod token-api:dev)"
expect refused "$NS" "Postgres by tag"       "$(pod postgres:15-alpine)"
expect refused "$NS" "Deployment with a tag" \
  "$(k create deployment policy-test --image=ghcr.io/bubunis/token-issuance-service/token-grpc:latest --dry-run=client -o yaml)"

images=$(bash scripts/deployed-images.sh)
if [[ -z "$images" ]]; then
  echo "  skip  signed images: deploy/gitops/apps/images.yaml has no digests yet (first main build)"
else
  api=$(grep '/token-api@' <<<"$images"); grpc=$(grep '/token-grpc@' <<<"$images")
  chart=$(helm template token-service deploy/helm/token-service -n "$NS" \
    --set api.image.repository="${api%@*}" --set api.image.digest="${api#*@}" \
    --set grpc.image.repository="${grpc%@*}" --set grpc.image.digest="${grpc#*@}")
  expect admitted "$NS" "the chart with the signed digests" "$chart"

  # Same policy, but expecting a signature from another branch: our image must fail
  k create namespace wrong-signer --dry-run=client -o yaml | k apply -f - >/dev/null
  sed -e 's/name: token-service-signed-images$/name: token-service-signed-images-wrong-signer/' \
      -e 's#kubernetes.io/metadata.name: token-service$#kubernetes.io/metadata.name: wrong-signer#' \
      -e 's#@refs/heads/main$#@refs/heads/not-main#' \
      deploy/gitops/image-policy/signed-images.yaml | k apply -f - >/dev/null
  wait_loaded imagevalidatingpolicy/token-service-signed-images-wrong-signer
  expect refused wrong-signer "our image, signed by someone else" "$(pod "$api")"
fi

echo "$passed passed, $failed failed"
(( failed == 0 ))
