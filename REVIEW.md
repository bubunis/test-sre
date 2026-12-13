# Reviewing this repo

The repo looks bigger than it is. Most of the lines are generated or config.
This page says what to read, in what order, and what to skip.

## What was given and what I changed

The assignment came with a working base: the FastAPI service, the Go gRPC
service, `token.proto` and the Postgres schema. I hardened that code,
containerised it, deployed it to Kubernetes, and added the observability.

## How much there is to read

| Part | Lines | Read it? |
| --- | --- | --- |
| App code (Python + Go, without tests) | about 1,600 | Yes |
| Tests | about 800 | Spot-check |
| Helm chart | about 1,000 | values.yaml and three templates |
| Argo CD (GitOps) and image policies | about 450 | Two files |
| Deploy and test scripts | about 1,250 | Skim |
| Grafana dashboards (JSON) | about 5,300 | No. Look at them in Grafana |
| Generated code and lock files | about 2,000 | No |

Generated files are marked in `.gitattributes`, so GitHub folds them in diffs.

## Reading order (about 30 minutes)

1. `python-service/main.py`: the whole request. Input check, JWT, rate
   limit, permission query, gRPC call, and how each failure maps to a status
   code (503 when a dependency is down).
2. `python-service/auth.py`: JWT checks. Asymmetric keys only, issuer,
   audience, expiry, the `token:mint` scope.
3. `golang-service/main.go`, `MintToken`: lifetime check, 32 random bytes,
   Redis `SET` with an expiry.
4. `golang-service/internal/tokenpolicy/`: the lifetime and email rules, with
   their tests. Small on purpose.
5. `golang-service/queue.go`: the audit event on a Redis Stream and the worker
   that reads it.
6. `python-service/db_pool.py` and `ratelimit.py`: bounded pool with
   timeouts, and a per-client token bucket.
7. `deploy/helm/token-service/values.yaml`, then `templates/api.yaml` and
   `templates/networkpolicy.yaml`: how it runs on Kubernetes and who may talk
   to whom.
8. `deploy/helm/token-service/templates/prometheusrule.yaml`: the two SLOs and
   the burn-rate alerts.
9. `deploy/gitops/apps/templates/apps.yaml`: what Argo CD installs, in which
   order.
10. `.github/workflows/ci.yml`: tests, image builds, an end-to-end run, the
    security scans, and on main the publish (push, scan, sign, SBOM) and
    promote jobs.
11. `deploy/gitops/image-policy/`: the two Kyverno policies that let only
    signed images, by digest, run in the app namespace. `docs/IMAGES.md`
    explains the whole image path.

## What you can skip

- `observability/grafana/provisioning/dashboards/json/`: dashboard exports.
- `token_pb2*.py`, `golang-service/proto/*.pb.go`: generated from `token.proto`.
- `uv.lock`, `go.sum`: lock files.
- `docs/guide/index.html`: a step-by-step lab for trying it out, not code.

## How it's checked

On every push, CI runs the lint checks (Ruff, gofmt, YAML and JSON, image
pins: the same pre-commit hooks as on a laptop), the Go and Python unit tests,
builds both images, runs an end-to-end flow on Docker Compose, and scans for
secrets and known vulnerabilities (a fixable HIGH or CRITICAL image finding
fails the build). A second workflow builds a three-node kind cluster on amd64
and arm64, deploys everything through Argo CD, and runs `smoke.sh`,
`check.sh`, `policy-check.sh` and an image-pull drill against it; a third job
checks the Kyverno image policies with allowed and refused images. On main,
the images are pushed to GHCR, signed, and their digests committed for Argo
CD to deploy.

## Known gaps

The biggest ones: traffic between the API and the Go service isn't encrypted
or authenticated (mTLS), the Compose setup isn't hardened like the Kubernetes
one, and client grants are managed in SQL. They're listed with fixes in
[`docs/SECURITY-HARDENING.md`](docs/SECURITY-HARDENING.md).

## How I built it

I used Claude to write much of the code and docs. I made the design calls,
reviewed the changes, and tested them locally and in CI. Ask me about any
file and I'll walk you through it.
