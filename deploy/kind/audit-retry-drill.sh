#!/usr/bin/env bash
# Audit-event retry drill: events that a worker received but never
# acknowledged (its pod died mid-event) are taken over and processed, and an
# event that has failed too often goes to the dead-letter stream.
#
# Instead of killing a pod at just the right moment, it fakes a dead worker in
# Redis: two new events are handed to a consumer called "gone-pod", which
# never acknowledges anything, and the second is marked as already delivered
# 5 times. Within about 1.5 minutes (an event is claimed after 60 s idle, and
# the Go pods look every 30 s):
#   - the first is processed by a Go pod (its audit log line appears)
#   - the second is moved to the stream token-events-dead
#   - nothing is left pending under "gone-pod"
#
# Usage: ./deploy/kind/audit-retry-drill.sh   (needs a cluster from up.sh)
set -euo pipefail
NS=token-service
redis() {  # redis-cli in the Redis pod; commands on stdin
  kubectl -n "$NS" exec -i sts/token-service-redis -- \
    sh -c 'REDISCLI_AUTH="$(cat /etc/secrets/redis/password)" redis-cli'
}

# Add two events and deliver them to "gone-pod" in one transaction, so a real
# worker (blocked on new events) never sees them first
now=$(date +%s)000000000
out=$(printf '%s\n' "MULTI" \
  "XADD token-events * event token_minted user drill client_id audit-drill ttl_seconds 60 enqueued_at $now" \
  "XADD token-events * event token_minted user drill client_id audit-drill ttl_seconds 60 enqueued_at $now" \
  "XREADGROUP GROUP audit gone-pod COUNT 2 STREAMS token-events >" \
  "EXEC" | redis)
ids=$(grep -E '^[0-9]+-[0-9]+$' <<<"$out" | head -2)
retried=$(sed -n 1p <<<"$ids")
doomed=$(sed -n 2p <<<"$ids")
[[ -n "$retried" && -n "$doomed" ]] || { echo "could not create the test events:"; echo "$out"; exit 1; }
echo "XCLAIM token-events audit gone-pod 0 $doomed RETRYCOUNT 5 JUSTID" | redis >/dev/null
echo "event $retried: pending under gone-pod, delivered once"
echo "event $doomed: pending under gone-pod, delivered 5 times"

pending_for_gone_pod() { echo "XPENDING token-events audit - + 10 gone-pod" | redis | grep -cE '^[0-9]+-[0-9]+$' || true; }
in_dead_letters() { echo "XRANGE token-events-dead - +" | redis | grep -qx "$doomed"; }
audit_logged() { kubectl -n "$NS" logs -l app.kubernetes.io/name=grpc --since=10m --tail=-1 2>/dev/null \
                   | grep 'audit: token minted' | grep -q "$retried"; }

for i in {1..40}; do
  [[ "$(pending_for_gone_pod)" == 0 ]] && break
  sleep 5
done

fail=0
check() { if "${@:2}"; then echo "  ok    $1"; else echo "  FAIL  $1"; fail=1; fi; }
check "nothing left pending under gone-pod"        test "$(pending_for_gone_pod)" = 0
check "the first event was processed again"         audit_logged
check "the second went to token-events-dead"        in_dead_letters
exit $fail
