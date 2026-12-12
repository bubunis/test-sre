#!/usr/bin/env bash
# Pins every base and third-party image to the digest its tag points to now:
#
#   FROM python:3.11-slim   ->   FROM python:3.11-slim@sha256:4f1e...
#
# A tag can be moved to different content; a digest can't. The tag stays in
# the line so people (and Dependabot) can still read the version.
# Run it again to move every pin to what its tag points to today, then review
# the diff and run the tests like any other dependency update.
#
# Needs Docker with buildx (Docker Desktop has it) and internet access.
set -euo pipefail
cd "$(dirname "$0")/.."

FILES=(
  python-service/Dockerfile
  golang-service/Dockerfile
  docker-compose.yml
  deploy/helm/token-service/values.yaml
)

# Image references on "FROM ..." and "image: ..." lines that have a tag
refs=$(awk '
  $1 == "FROM"   { for (i = 2; i <= NF; i++) if ($i !~ /^--/) { print $i; break } }
  $1 == "image:" { print $2 }
' "${FILES[@]}" | tr -d '"' | sed 's/@sha256:.*//' | grep ':' | sort -u)

for ref in $refs; do
  # Read docker's whole output first: piping it into an awk that stops at the
  # first match can kill docker mid-write (SIGPIPE) and end the script silently
  if ! out=$(docker buildx imagetools inspect "$ref" 2>&1); then
    echo "docker could not look up $ref:"; echo "$out"; exit 1
  fi
  digest=$(awk '$1 == "Digest:" { print $2; exit }' <<< "$out")
  if [[ ! "$digest" =~ ^sha256:[0-9a-f]{64}$ ]]; then
    echo "could not read a digest for $ref"; exit 1
  fi
  echo "$ref@$digest"
  # Replace "ref" or "ref@sha256:old" on FROM / image: lines only
  REF="$ref" PINNED="$ref@$digest" perl -pi -e '
    s/(?<=[\s"])\Q$ENV{REF}\E(\@sha256:[0-9a-f]{64})?(?=[\s"]|$)/$ENV{PINNED}/
      if /^\s*(FROM|image:)\s/
  ' "${FILES[@]}"
done
