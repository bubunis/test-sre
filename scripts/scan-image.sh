#!/usr/bin/env bash
# Scans images with Trivy. Fails on HIGH or CRITICAL vulnerabilities that have
# a fix, unless .trivyignore lists them (with an owner and an expiry date).
#
#   scripts/scan-image.sh token-api:dev                          # image in local Docker
#   scripts/scan-image.sh ghcr.io/OWNER/REPO/token-api@sha256:...  # image in a registry
#   PLATFORMS="linux/amd64 linux/arm64" scripts/scan-image.sh IMAGE  # each platform of a multi-arch image
#
# Registry login, when needed: TRIVY_USERNAME and TRIVY_PASSWORD (CI sets them).
set -euo pipefail
cd "$(dirname "$0")/.."
TRIVY=aquasec/trivy:0.57.1
(( $# > 0 )) || { echo "usage: $0 IMAGE..."; exit 2; }

read -ra platforms <<< "${PLATFORMS:-}"
(( ${#platforms[@]} > 0 )) || platforms=("")

fail=0
for image in "$@"; do
  for platform in "${platforms[@]}"; do
    echo "== $image ${platform}"
    # trivy-cache: a Docker volume, so the vulnerability database downloads once per machine
    docker run --rm \
      -v /var/run/docker.sock:/var/run/docker.sock \
      -v trivy-cache:/root/.cache/trivy \
      -v "$PWD/.trivyignore:/trivyignore:ro" \
      -e TRIVY_USERNAME -e TRIVY_PASSWORD \
      "$TRIVY" image ${platform:+--platform "$platform"} \
        --severity HIGH,CRITICAL --ignore-unfixed \
        --ignorefile /trivyignore --exit-code 1 "$image" || fail=1
  done
done
exit $fail
