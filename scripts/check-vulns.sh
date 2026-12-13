#!/usr/bin/env bash
# Known vulnerabilities in the code's dependencies. Same check on a laptop and in CI.
#
#   Go      govulncheck compares golang-service's modules and the Go standard
#           library against the Go vulnerability database, and fails only for
#           code the service can actually reach (it follows the call graph).
#           Standard library findings are fixed by a newer Go: raise the
#           toolchain line in golang-service/go.mod and the golang image tag
#           in golang-service/Dockerfile together.
#   Python  pip-audit checks every runtime package pinned in uv.lock (dev
#           tools left out) against the PyPI advisory database. Fix: raise the
#           package with `uv lock --upgrade-package NAME` in python-service.
#
# The built images get a third check, scripts/scan-image.sh (Trivy), which also
# covers the OS packages in the base images.
#
# Usage: scripts/check-vulns.sh [go|python]     (default: both)
# Needs: go, uv
set -euo pipefail
cd "$(dirname "$0")/.."
GOVULNCHECK=golang.org/x/vuln/cmd/govulncheck@v1.1.4
PIP_AUDIT=pip-audit==2.7.3
what=${1:-all}
fail=0

if [[ $what == all || $what == go ]]; then
  # Check the Go version the service is built with (the toolchain line in
  # go.mod, same as the Dockerfile), not whatever Go this machine has:
  # standard-library findings depend on the exact version
  GOTOOLCHAIN=$(awk '$1 == "toolchain" { print $2 }' golang-service/go.mod)
  export GOTOOLCHAIN
  echo "== Go: govulncheck ($(cd golang-service && go env GOVERSION))"
  (cd golang-service && go run "$GOVULNCHECK" ./...) || fail=1
fi

if [[ $what == all || $what == python ]]; then
  echo "== Python: pip-audit (runtime packages from uv.lock)"
  requirements=$(mktemp)
  (cd python-service && uv export --frozen --no-dev --no-hashes --format requirements-txt) > "$requirements"
  uvx "$PIP_AUDIT" -r "$requirements" --disable-pip --no-deps || fail=1
  rm -f "$requirements"
fi

exit $fail
