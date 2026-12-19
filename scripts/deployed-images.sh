#!/usr/bin/env bash
# The images GitOps mode deploys, from deploy/gitops/apps/images.yaml.
#
#   scripts/deployed-images.sh                         # print repository@digest, one per line
#   scripts/deployed-images.sh set PREFIX API GRPC     # rewrite the file (CI's promote job)
#
# PREFIX is the registry path, e.g. ghcr.io/bubunis/token-issuance-service; API and GRPC
# are sha256 digests.
set -euo pipefail
cd "$(dirname "$0")/.."
FILE=deploy/gitops/apps/images.yaml

if [[ "${1:-}" == set ]]; then
  prefix=$2 api=$3 grpc=$4
  for digest in "$api" "$grpc"; do
    [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "not a sha256 digest: '$digest'"; exit 1; }
  done
  cat > "$FILE" <<YAML
# Images Argo CD deploys in GitOps mode, by digest. CI writes this file (the
# promote job in .github/workflows/ci.yml) after the images built from main
# passed the scan and were signed. Built from commit ${GITHUB_SHA:-unknown}.
# Roll back with git revert.
images:
  api:
    repository: $prefix/token-api
    digest: "$api"
  grpc:
    repository: $prefix/token-grpc
    digest: "$grpc"
YAML
  exit 0
fi

# Print the ones that have a digest (none before the first main build)
awk '$1 == "repository:" { repo = $2 }
     $1 == "digest:"     { gsub(/"/, "", $2); if ($2 != "") print repo "@" $2 }' "$FILE"
