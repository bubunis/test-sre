#!/usr/bin/env bash
# Image-pull drill: a node no longer has the API image and a new API pod has
# to start there. Needs a cluster from ./deploy/kind/up.sh.
#
#   images built here (plain mode, or GitOps with IMAGE_SOURCE=local): they
#     exist only on this machine, so the new pod can't pull its image:
#     ErrImagePull, then ImagePullBackOff. The other replica keeps serving.
#     The drill then recovers with `kind load` and checks the pod starts.
#   signed registry images (GitOps default): the node pulls the same digest
#     from ghcr.io again and the pod starts on its own.
#
# The runbook for a real pull failure is in docs/IMAGES.md.
set -euo pipefail
cd "$(dirname "$0")/../.."
CLUSTER=token-service
NS=token-service
API=http://127.0.0.1:8080
k() { kubectl -n "$NS" "$@"; }
api_ready() { test "$(curl -s -o /dev/null -w '%{http_code}' "$API/readyz")" = 200; }
reasons() {  # why each API container is waiting, if it is
  k get pod -l app.kubernetes.io/name=api \
    -o jsonpath='{range .items[*]}{.metadata.name} {.status.containerStatuses[0].state.waiting.reason}{"\n"}{end}'
}

image=$(k get deploy token-service-api -o jsonpath='{.spec.template.spec.containers[0].image}')
echo "API image: $image"

# 1. Remove the image from the worker nodes (kind nodes are containers;
#    crictl talks to their containerd). Running containers keep going.
for node in $(kind get nodes --name "$CLUSTER"); do
  [[ $node == *control-plane* ]] && continue
  docker exec "$node" crictl rmi "$image" >/dev/null
  if docker exec "$node" crictl inspecti "$image" >/dev/null 2>&1; then
    echo "could not remove the image from $node"; exit 1
  fi
  echo "removed from $node"
done

# 2. Replace one API pod: its successor needs the image again
victim=$(k get pod -l app.kubernetes.io/name=api -o jsonpath='{.items[0].metadata.name}')
k delete pod "$victim" --wait=false >/dev/null
echo "deleted pod $victim"

if [[ $image == *@sha256:* ]]; then
  # 3a. Registry image: pulled again by digest
  k rollout status deploy/token-service-api --timeout=180s
  k get events --field-selector reason=Pulled --sort-by=.lastTimestamp | tail -2
  api_ready || { echo "API not ready"; exit 1; }
  echo "ok: the node pulled the image again from the registry"
  exit 0
fi

# 3b. Local image: the pull must fail, and the API must keep serving
for i in {1..40}; do
  stuck=$(reasons | awk '$2 == "ErrImagePull" || $2 == "ImagePullBackOff" { print $1; exit }')
  [[ -n "$stuck" ]] && break
  sleep 3
done
[[ -n "$stuck" ]] || { echo "expected a pod stuck in ErrImagePull/ImagePullBackOff"; reasons; exit 1; }
echo "pod $stuck: $(reasons | awk -v p="$stuck" '$1 == p { print $2 }')"
k get events --field-selector involvedObject.name="$stuck",reason=Failed -o jsonpath='{.items[*].message}' | cut -c1-160; echo
api_ready || { echo "API stopped answering with one replica down"; exit 1; }
echo "API still answers (the other replica)"

# 4. Recover: load the image into kind again, then replace the stuck pod
#    instead of waiting out the pull back-off (up to 5 minutes)
docker image inspect "$image" >/dev/null 2>&1 || { echo "$image isn't in local Docker either: run ./deploy/kind/up.sh"; exit 1; }
kind load docker-image "$image" --name "$CLUSTER"
k delete pod "$stuck" --wait=false >/dev/null
k rollout status deploy/token-service-api --timeout=180s
api_ready || { echo "API not ready"; exit 1; }
echo "ok: recovered with kind load"
